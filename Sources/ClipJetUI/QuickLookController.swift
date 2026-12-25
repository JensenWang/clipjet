import AppKit
import ClipJetCore
import ClipJetSystem
import QuickLookUI

/// Presents native macOS Quick Look previews for files and images on disk,
/// and a flagship floating inspector panel powered by `RichPreviewRenderer` for code,
/// Markdown, HTML/RTF rich text, plain text, links, and colors.
@MainActor
public final class QuickLookController: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private static let candidateImageExtensions = ["png", "jpg", "jpeg", "tiff", "tif", "gif", "heic", "webp"]
    private static let inlineHTMLSyncByteLimit = 64 * 1024
    /// Maximum UTF-8 byte length for synchronous JSON pretty-printing on the main thread (512 KB).
    private nonisolated static let jsonSyncPrettyByteLimit = 512 * 1024
    /// Maximum UTF-8 byte length for asynchronous background JSON pretty-printing (4 MB); larger payloads render immediately with preview truncation.
    private nonisolated static let jsonAsyncPrettyByteLimit = 4 * 1024 * 1024
    /// Maximum UTF-8 byte length shown in the initial placeholder preview while large JSON formats off the main thread (16 KB).
    private nonisolated static let asyncJSONPlaceholderByteLimit = 16 * 1024
    /// Maximum UTF-8 byte length allowed for a single unbroken line before truncating the preview to prevent CoreText soft-wrap stalls (64 KB).
    private nonisolated static let longSingleLineByteThreshold = 64 * 1024
    /// Maximum UTF-8 byte length rendered in full in `NSTextView` before truncating the preview for UI responsiveness (4 MB).
    private nonisolated static let fullPreviewByteLimit = 4 * 1024 * 1024
    /// Maximum UTF-8 byte length rendered in the truncated preview fallback for oversized or ultra-long single-line payloads (16 KB).
    private nonisolated static let truncatedPreviewByteLimit = 16 * 1024
    /// Maximum UTF-8 byte prefix sampled for synchronous code-language and Markdown heuristics on large payloads (32 KB).
    private nonisolated static let classificationSampleByteLimit = 32 * 1024
    private static let jsonFormatQueue = DispatchQueue(
        label: "com.clipjet.ui.quicklook-json-format",
        qos: .userInitiated
    )

    /// Invoked after the user manually closes the preview (via Esc, Space, Close button, ⌘W, or the window close button)
    /// so the caller can return focus to the Shelf. Not invoked when switching items or closing programmatically.
    public var onDismiss: (() -> Void)?

    /// Invoked when the user triggers Paste directly from Quick Look (Paste button, `Return`, `⇧Return`, or `⌘↩`).
    /// The second parameter is `true` when plain-text-only pasting was requested.
    public var onPasteItem: ((ClipboardItem, Bool) -> Void)?

    /// Invoked when the user steps to an adjacent card (`-1` for previous, `+1` for next) using `←`/`→` or `⌘←`/`⌘→`.
    /// Returning a `ClipboardItem` refreshes the active preview in place.
    public var onStepSelection: ((Int) -> ClipboardItem?)?

    private let store: ClipJetStore
    private let watcher: PasteboardWatcher?
    private let pasteboard: NSPasteboard
    private var previewURLs: [URL] = []
    private var customPanel: PreviewFloatingPanel?
    private var currentItem: ClipboardItem?
    private var currentPayload: MaterializedPayload?
    private var currentContentMode: PreviewContentMode?
    private var currentCopyText: String?
    private var currentLinkURL: URL?
    private var currentTextView: NSTextView?
    private var currentTextScrollView: NSScrollView?
    private var currentIsCodeSurface: Bool = false
    private var pendingAsyncJSONRawText: String?
    private var headerBadgeLabel: NSTextField?
    private var copyButtonRef: NSButton?
    private var copyResetWorkItem: DispatchWorkItem?
    private var renderGeneration: UInt64 = 0
    private var isPresentingPreview: Bool = false
    private var isNativePreviewActive: Bool = false
    private var lastAvoidingShelfFrame: NSRect?
    private var lastTargetScreen: NSScreen?
    private var lastCustomPanelFrame: NSRect?
    nonisolated(unsafe) private var windowCloseObserver: NSObjectProtocol?

    /// Creates a Quick Look preview controller bound to the local store.
    /// - Parameters:
    ///   - store: Store used to resolve full text payloads and blob URLs.
    ///   - watcher: Optional pasteboard watcher synchronized on internal copies so Quick Look copies do not re-enter history.
    ///   - pasteboard: Pasteboard written to when the user clicks Copy in Quick Look; defaults to `NSPasteboard.general`.
    public init(
        store: ClipJetStore,
        watcher: PasteboardWatcher? = nil,
        pasteboard: NSPasteboard = .general
    ) {
        self.store = store
        self.watcher = watcher
        self.pasteboard = pasteboard
        super.init()
        installWindowCloseObserver()
    }

    deinit {
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Opens a preview for the given clipboard item using native `QLPreviewPanel` when possible
    /// and falling back to the custom floating inspector panel otherwise.
    /// Switching items does not fire `onDismiss`.
    /// - Parameters:
    ///   - item: Clipboard item to preview.
    ///   - avoidingShelfFrame: Optional visible shelf frame so the inspector opens unobstructed on the same screen.
    ///   - targetScreen: Optional screen hosting the shelf (defaults to the screen under the cursor or `NSScreen.main`).
    public func preview(
        item: ClipboardItem,
        avoidingShelfFrame: NSRect? = nil,
        targetScreen: NSScreen? = nil
    ) {
        lastAvoidingShelfFrame = avoidingShelfFrame
        lastTargetScreen = targetScreen
        present(
            item: item,
            preservingCustomPanelFrame: false,
            avoidingShelfFrame: avoidingShelfFrame,
            targetScreen: targetScreen
        )
    }

    /// Closes whichever preview window (native Quick Look or custom inspector) is currently open
    /// without firing the user-dismissal `onDismiss` callback.
    public func close() {
        finishClose(notifyDismiss: false, orderOutWindows: true)
    }

    private func dismissByUser() {
        finishClose(notifyDismiss: true, orderOutWindows: true)
    }

    private func finishClose(notifyDismiss: Bool, orderOutWindows: Bool) {
        let wasPresenting = isPresentingPreview
        isPresentingPreview = false
        isNativePreviewActive = false

        renderGeneration &+= 1
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil

        if QLPreviewPanel.sharedPreviewPanelExists(),
           let sharedPanel = QLPreviewPanel.shared(),
           sharedPanel.dataSource === self {
            if orderOutWindows && sharedPanel.isVisible {
                sharedPanel.orderOut(nil)
            }
            sharedPanel.dataSource = nil
            sharedPanel.delegate = nil
        }

        if let panel = customPanel {
            if panel.isVisible {
                lastCustomPanelFrame = panel.frame
                if orderOutWindows {
                    panel.orderOut(nil)
                }
            }
        }

        previewURLs = []
        currentItem = nil
        currentPayload = nil
        currentContentMode = nil
        currentCopyText = nil
        currentLinkURL = nil
        currentTextView = nil
        currentTextScrollView = nil
        currentIsCodeSurface = false
        pendingAsyncJSONRawText = nil
        headerBadgeLabel = nil
        copyButtonRef = nil

        if notifyDismiss && wasPresenting {
            onDismiss?()
        }
    }

    private func installWindowCloseObserver() {
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let closedWindow = notification.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let closedWindow, self.isPresentingPreview else { return }
                if !self.isNativePreviewActive, closedWindow === self.customPanel {
                    self.finishClose(notifyDismiss: true, orderOutWindows: false)
                } else if self.isNativePreviewActive,
                          QLPreviewPanel.sharedPreviewPanelExists(),
                          closedWindow === QLPreviewPanel.shared() {
                    self.finishClose(notifyDismiss: true, orderOutWindows: false)
                }
            }
        }
    }

    private func present(
        item: ClipboardItem,
        preservingCustomPanelFrame: Bool,
        avoidingShelfFrame: NSRect?,
        targetScreen: NSScreen?
    ) {
        let urls = resolveNativePreviewURLs(for: item)
        if !urls.isEmpty {
            // If switching from the custom inspector, hide it silently without triggering `onDismiss`.
            if let panel = customPanel, panel.isVisible {
                lastCustomPanelFrame = panel.frame
                panel.orderOut(nil)
            }
            resetCustomContentState()

            if isNativePreviewActive,
               QLPreviewPanel.sharedPreviewPanelExists(),
               let sharedPanel = QLPreviewPanel.shared(),
               sharedPanel.dataSource === self,
               sharedPanel.isVisible {
                // Refresh native Quick Look in place to avoid window flicker while stepping across images/files.
                currentItem = item
                previewURLs = urls
                sharedPanel.reloadData()
                sharedPanel.currentPreviewItemIndex = 0
                isPresentingPreview = true
                isNativePreviewActive = true
                return
            }

            if presentNativeQuickLook(urls: urls) {
                currentItem = item
                isPresentingPreview = true
                isNativePreviewActive = true
                return
            }
        }

        // Hide native Quick Look silently when transitioning to the custom inspector.
        if QLPreviewPanel.sharedPreviewPanelExists(),
           let sharedPanel = QLPreviewPanel.shared(),
           sharedPanel.dataSource === self {
            if sharedPanel.isVisible {
                sharedPanel.orderOut(nil)
            }
            sharedPanel.dataSource = nil
            sharedPanel.delegate = nil
        }
        previewURLs = []
        isNativePreviewActive = false

        presentCustomPanel(
            for: item,
            preservingFrame: preservingCustomPanelFrame,
            avoidingShelfFrame: avoidingShelfFrame,
            targetScreen: targetScreen
        )
    }

    private func resetCustomContentState() {
        renderGeneration &+= 1
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil
        currentPayload = nil
        currentContentMode = nil
        currentCopyText = nil
        currentLinkURL = nil
        currentTextView = nil
        currentTextScrollView = nil
        currentIsCodeSurface = false
        pendingAsyncJSONRawText = nil
        headerBadgeLabel = nil
        copyButtonRef = nil
    }

    @discardableResult
    private func stepSelection(delta: Int) -> Bool {
        guard let onStepSelection else { return false }
        guard let nextItem = onStepSelection(delta) else { return true }
        if nextItem.id == currentItem?.id {
            return true
        }
        present(
            item: nextItem,
            preservingCustomPanelFrame: true,
            avoidingShelfFrame: lastAvoidingShelfFrame,
            targetScreen: lastTargetScreen
        )
        return true
    }

    private func triggerPaste(plainTextOnly: Bool) {
        guard let item = currentItem else { return }
        // Close without firing `onDismiss` so the caller can paste directly without re-focusing the Shelf.
        finishClose(notifyDismiss: false, orderOutWindows: true)
        onPasteItem?(item, plainTextOnly)
    }

    // MARK: - QLPreviewPanelDataSource

    /// Returns the number of local files currently queued in Quick Look.
    public func numberOfPreviewItems(in panel: QLPreviewPanel?) -> Int {
        previewURLs.count
    }

    /// Supplies the file URL for the requested Quick Look item index.
    public func previewPanel(_ panel: QLPreviewPanel?, previewItemAt index: Int) -> (any QLPreviewItem)? {
        guard previewURLs.indices.contains(index) else { return nil }
        return previewURLs[index] as NSURL
    }

    // MARK: - QLPreviewPanelDelegate

    /// Handles keyboard dismissal (Space/Esc), immediate paste (Return/⇧Return/⌘Return),
    /// and card stepping (`←`/`→`, `⌘←`/`⌘→`) inside native Quick Look.
    public func previewPanel(_ panel: QLPreviewPanel?, handle event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])

        switch event.keyCode {
        case 49, 53: // Space / Escape
            if mods.isEmpty {
                dismissByUser()
                return true
            }
        case 36, 76: // Return / Keypad Enter
            if mods.isEmpty || mods == .shift || mods == .command || mods == [.command, .shift] {
                triggerPaste(plainTextOnly: mods.contains(.shift))
                return true
            }
        case 123, 124: // Left / Right arrow
            let delta = (event.keyCode == 123) ? -1 : 1
            if mods == .command {
                return stepSelection(delta: delta)
            }
            if mods.isEmpty {
                // When previewing a multi-file item, let Quick Look cycle internal files until reaching an edge.
                if previewURLs.count > 1, let panel {
                    let index = panel.currentPreviewItemIndex
                    if (delta < 0 && index > 0) || (delta > 0 && index < previewURLs.count - 1) {
                        return false
                    }
                }
                return stepSelection(delta: delta)
            }
        default:
            break
        }
        return false
    }

    // MARK: - Native Quick Look

    private func resolveNativePreviewURLs(for item: ClipboardItem) -> [URL] {
        let fm = FileManager.default
        switch item.type {
        case .file:
            return item.filePaths
                .filter { fm.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }

        case .image:
            guard let hash = item.imageBlobHash else { return [] }
            for ext in Self.candidateImageExtensions {
                let candidate = store.blobStore.blobURL(hash: hash, fileExtension: ext)
                if fm.fileExists(atPath: candidate.path) {
                    return [candidate]
                }
            }
            return []

        default:
            return []
        }
    }

    private func presentNativeQuickLook(urls: [URL]) -> Bool {
        guard let panel = QLPreviewPanel.shared() else { return false }
        previewURLs = urls
        panel.dataSource = self
        panel.delegate = self
        panel.level = Theme.auxiliaryPanelWindowLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
        // If another responder immediately took over the shared panel, fall back to our custom panel.
        guard panel.dataSource === self, panel.isVisible else {
            previewURLs = []
            return false
        }
        return true
    }

    // MARK: - Custom Floating Inspector Panel

    private enum PreviewContentMode {
        case code(text: String, language: String?)
        case markdown(text: String)
        case richText(rtfData: Data?, htmlData: Data?, fallbackText: String)
        case plainText(text: String)
    }

    private enum SafeTextRenderStyle {
        case code(language: String?)
        case markdown
        case plainText
    }

    private struct ResolvedContentMode {
        let mode: PreviewContentMode
        let needsAsyncJSONPrettyPrint: Bool
    }

    private func presentCustomPanel(
        for item: ClipboardItem,
        preservingFrame: Bool,
        avoidingShelfFrame: NSRect?,
        targetScreen: NSScreen?
    ) {
        resetCustomContentState()
        currentItem = item

        let payload = store.materialize(itemID: item.id)
        let fullText = payload?.plainText ?? item.preview
        currentPayload = payload
        currentCopyText = fullText

        if item.type == .link,
           let candidateURL = URL(string: fullText.trimmingCharacters(in: .whitespacesAndNewlines)),
           let scheme = candidateURL.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            currentLinkURL = candidateURL
        } else {
            currentLinkURL = nil
        }

        // Reuse the existing inspector panel in place when stepping items so its frame never flickers.
        let panel: PreviewFloatingPanel
        let wasAlreadyVisible: Bool
        if let existing = customPanel {
            panel = existing
            wasAlreadyVisible = existing.isVisible
        } else {
            let created = PreviewFloatingPanel(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 470),
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            created.titleVisibility = .hidden
            created.titlebarAppearsTransparent = true
            created.isFloatingPanel = true
            created.level = Theme.auxiliaryPanelWindowLevel
            created.isReleasedWhenClosed = false
            created.minSize = NSSize(width: 440, height: 320)
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            created.onDismissRequested = { [weak self] in
                self?.dismissByUser()
            }
            created.onPasteRequested = { [weak self] plainTextOnly in
                self?.triggerPaste(plainTextOnly: plainTextOnly)
            }
            created.onStepRequested = { [weak self] delta in
                self?.stepSelection(delta: delta) ?? false
            }
            customPanel = created
            panel = created
            wasAlreadyVisible = false
        }

        panel.title = item.displayTitle
        panel.level = Theme.auxiliaryPanelWindowLevel
        Theme.applyAppearance(store.settings().appearanceMode, to: panel)

        let isDark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let resolved = resolveContentMode(for: item, payload: payload, fullText: fullText)
        let contentMode = resolved.mode
        currentContentMode = contentMode
        pendingAsyncJSONRawText = resolved.needsAsyncJSONPrettyPrint ? fullText : nil

        let effectView = AppearanceAwareVisualEffectView(initialIsDark: isDark)
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 14
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.masksToBounds = true
        panel.contentView = effectView

        let headerView = buildHeaderView(item: item, contentMode: contentMode)
        let topSeparator = makeDivider()
        let bodyView = buildBodyView(
            item: item,
            payload: payload,
            fullText: fullText,
            contentMode: contentMode,
            isDark: isDark,
            needsAsyncJSONPrettyPrint: resolved.needsAsyncJSONPrettyPrint
        )
        let bottomSeparator = makeDivider()
        let footerView = buildFooterView()

        effectView.onAppearanceChanged = { [weak self] effectiveAppearance in
            // Guard against stale appearance callbacks arriving after stepping to another card.
            guard let self,
                  self.currentItem?.id == item.id,
                  let activeMode = self.currentContentMode else { return }
            let nowDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            self.refreshDynamicAppearance(for: item, contentMode: activeMode, isDark: nowDark, appearance: effectiveAppearance)
        }

        headerView.translatesAutoresizingMaskIntoConstraints = false
        topSeparator.translatesAutoresizingMaskIntoConstraints = false
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        bottomSeparator.translatesAutoresizingMaskIntoConstraints = false
        footerView.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(headerView)
        effectView.addSubview(topSeparator)
        effectView.addSubview(bodyView)
        effectView.addSubview(bottomSeparator)
        effectView.addSubview(footerView)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 32),
            headerView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 20),
            headerView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -20),

            topSeparator.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 14),
            topSeparator.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 20),
            topSeparator.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -20),
            topSeparator.heightAnchor.constraint(equalToConstant: 1),

            bodyView.topAnchor.constraint(equalTo: topSeparator.bottomAnchor, constant: 14),
            bodyView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 20),
            bodyView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -20),
            bodyView.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor, constant: -14),

            bottomSeparator.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 20),
            bottomSeparator.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -20),
            bottomSeparator.heightAnchor.constraint(equalToConstant: 1),
            bottomSeparator.bottomAnchor.constraint(equalTo: footerView.topAnchor, constant: -12),

            footerView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 20),
            footerView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -20),
            footerView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -14)
        ])

        // Reset responder so stale selections from a prior item never block Space/arrow shortcuts.
        panel.makeFirstResponder(nil)

        if preservingFrame && wasAlreadyVisible {
            // Keep the current on-screen panel frame intact.
        } else if preservingFrame,
                  let savedFrame = lastCustomPanelFrame,
                  Self.isFrameOnAnyScreen(savedFrame) {
            panel.setFrame(savedFrame, display: false)
        } else {
            let resolvedScreen = targetScreen
                ?? NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            if let resolvedScreen {
                let targetFrame = Self.preferredPanelFrame(
                    panelSize: panel.frame.size,
                    minSize: panel.minSize,
                    visibleFrame: resolvedScreen.visibleFrame,
                    shelfFrame: avoidingShelfFrame
                )
                panel.setFrame(targetFrame, display: false)
            } else {
                panel.center()
            }
        }

        isPresentingPreview = true
        isNativePreviewActive = false
        if !wasAlreadyVisible || !panel.isKeyWindow {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private static func isFrameOnAnyScreen(_ frame: NSRect) -> Bool {
        NSScreen.screens.contains { screen in
            let intersection = screen.visibleFrame.intersection(frame)
            return !intersection.isNull && intersection.width >= 80 && intersection.height >= 80
        }
    }

    /// Computes an unobstructed screen frame for the custom preview inspector on the shelf's display,
    /// placing it cleanly above a bottom shelf or below a top shelf whenever vertical space permits.
    /// - Parameters:
    ///   - panelSize: Preferred preview panel dimensions.
    ///   - minSize: Minimum allowed preview dimensions.
    ///   - visibleFrame: Target display's `visibleFrame`.
    ///   - shelfFrame: Optional currently visible shelf frame on the same screen.
    /// - Returns: Clamped frame positioned cleanly within `visibleFrame`.
    public static func preferredPanelFrame(
        panelSize: NSSize,
        minSize: NSSize,
        visibleFrame: NSRect,
        shelfFrame: NSRect?
    ) -> NSRect {
        let margin: CGFloat = 14
        let width = min(panelSize.width, max(minSize.width, visibleFrame.width - margin * 2))
        let x = floor(visibleFrame.midX - width * 0.5)

        if let shelf = shelfFrame, shelf.intersects(visibleFrame) {
            let spaceAbove = visibleFrame.maxY - shelf.maxY - margin * 2
            let spaceBelow = shelf.minY - visibleFrame.minY - margin * 2

            // Prefer whichever side of the shelf has more clear vertical room.
            if spaceAbove >= spaceBelow && spaceAbove >= minSize.height {
                let height = min(panelSize.height, spaceAbove)
                let y = floor(shelf.maxY + margin + (spaceAbove - height) * 0.5)
                return NSRect(x: x, y: y, width: width, height: height)
            }
            if spaceBelow > spaceAbove && spaceBelow >= minSize.height {
                let height = min(panelSize.height, spaceBelow)
                let y = floor(visibleFrame.minY + margin + (spaceBelow - height) * 0.5)
                return NSRect(x: x, y: y, width: width, height: height)
            }
        }

        let height = min(panelSize.height, max(minSize.height, visibleFrame.height - margin * 2))
        let y = floor(visibleFrame.midY - height * 0.5)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func resolveContentMode(
        for item: ClipboardItem,
        payload: MaterializedPayload?,
        fullText: String
    ) -> ResolvedContentMode {
        let byteCount = fullText.utf8.count

        // Synchronously pretty-print JSON only up to 512 KB to guarantee sub-frame preview opening.
        if byteCount <= Self.jsonSyncPrettyByteLimit {
            let formatted = Self.prettyPrintedJSONIfValid(fullText, maxBytes: Self.jsonSyncPrettyByteLimit)
            if formatted.didPrettyPrint {
                return ResolvedContentMode(
                    mode: .code(text: formatted.text, language: "json"),
                    needsAsyncJSONPrettyPrint: false
                )
            }
        }

        // Between 512 KB and 4 MB, show a bounded placeholder immediately and pretty-print JSON candidates off the main thread.
        let canAsyncPrettyJSON = byteCount > Self.jsonSyncPrettyByteLimit
            && byteCount <= Self.jsonAsyncPrettyByteLimit
            && Self.looksLikeJSONContainer(fullText)

        if item.type == .code {
            let detectedLanguage: String?
            if canAsyncPrettyJSON
                || (byteCount > Self.jsonAsyncPrettyByteLimit && Self.looksLikeJSONContainer(fullText)) {
                detectedLanguage = "json"
            } else {
                // Sample only a bounded prefix so multi-megabyte code never triggers full-buffer regex/JSON scans on the main thread.
                let sample = Self.safeUTF8Prefix(fullText, maxBytes: Self.classificationSampleByteLimit)
                detectedLanguage = ContentClassifier.detectCodeLanguage(sample)
            }
            return ResolvedContentMode(
                mode: .code(text: fullText, language: detectedLanguage),
                needsAsyncJSONPrettyPrint: canAsyncPrettyJSON
            )
        }

        if item.type == .richText {
            let hasRTF = payload?.rtfData?.isEmpty == false
            let hasHTML = payload?.htmlData?.isEmpty == false
            if hasRTF || hasHTML {
                return ResolvedContentMode(
                    mode: .richText(
                        rtfData: payload?.rtfData,
                        htmlData: payload?.htmlData,
                        fallbackText: fullText
                    ),
                    needsAsyncJSONPrettyPrint: false
                )
            }
            if canAsyncPrettyJSON {
                return ResolvedContentMode(mode: .plainText(text: fullText), needsAsyncJSONPrettyPrint: true)
            }
            if byteCount <= Self.jsonAsyncPrettyByteLimit {
                let sample = Self.safeUTF8Prefix(fullText, maxBytes: Self.classificationSampleByteLimit)
                if ContentClassifier.looksLikeMarkdown(sample) {
                    return ResolvedContentMode(mode: .markdown(text: fullText), needsAsyncJSONPrettyPrint: false)
                }
            }
            return ResolvedContentMode(mode: .plainText(text: fullText), needsAsyncJSONPrettyPrint: false)
        }

        if item.type == .text {
            if canAsyncPrettyJSON {
                return ResolvedContentMode(mode: .plainText(text: fullText), needsAsyncJSONPrettyPrint: true)
            }
            if byteCount <= Self.jsonAsyncPrettyByteLimit {
                let sample = Self.safeUTF8Prefix(fullText, maxBytes: Self.classificationSampleByteLimit)
                if ContentClassifier.looksLikeMarkdown(sample) {
                    return ResolvedContentMode(mode: .markdown(text: fullText), needsAsyncJSONPrettyPrint: false)
                }
            }
        }

        return ResolvedContentMode(mode: .plainText(text: fullText), needsAsyncJSONPrettyPrint: false)
    }

    private func buildHeaderView(item: ClipboardItem, contentMode: PreviewContentMode) -> NSView {
        let iconView = NSImageView()
        iconView.image = AppIconCache.shared.icon(forBundleID: item.sourceBundleID, size: 30)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 7
        iconView.layer?.cornerCurve = .continuous
        iconView.layer?.masksToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 30),
            iconView.heightAnchor.constraint(equalToConstant: 30)
        ])

        let titleLabel = NSTextField(labelWithString: item.displayTitle)
        titleLabel.font = .systemFont(ofSize: 14.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        var metaParts: [String] = []
        if item.type == .image, let w = item.imageWidth, let h = item.imageHeight {
            metaParts.append("\(w)×\(h) px")
        } else if item.charCount > 0 {
            metaParts.append(L10n.text("\(item.charCount) chars", zh: "\(item.charCount) 字符"))
        }
        metaParts.append(Theme.formatBytes(item.byteSize))
        metaParts.append(L10n.text("copied \(item.copyCount)×", zh: "已复制 \(item.copyCount) 次"))

        let metaLabel = NSTextField(labelWithString: metaParts.joined(separator: " · "))
        metaLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        metaLabel.textColor = .secondaryLabelColor

        let titleStack = NSStackView(views: [titleLabel, metaLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2.5

        let pillColor = Theme.color(for: item.type)
        let badgeTitle = headerBadgeTitle(for: item, contentMode: contentMode)

        let pillIcon = NSImageView()
        if let symbol = NSImage(systemSymbolName: item.type.symbolName, accessibilityDescription: badgeTitle)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold)) {
            pillIcon.image = symbol
            pillIcon.contentTintColor = pillColor
        }
        pillIcon.translatesAutoresizingMaskIntoConstraints = false

        let pillLabel = NSTextField(labelWithString: badgeTitle)
        pillLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        pillLabel.textColor = pillColor
        pillLabel.translatesAutoresizingMaskIntoConstraints = false
        headerBadgeLabel = pillLabel

        let pillRow = NSStackView(views: [pillIcon, pillLabel])
        pillRow.orientation = .horizontal
        pillRow.alignment = .centerY
        pillRow.spacing = 4.5
        pillRow.translatesAutoresizingMaskIntoConstraints = false

        let pillContainer = NSView()
        pillContainer.wantsLayer = true
        pillContainer.layer?.backgroundColor = pillColor.withAlphaComponent(0.13).cgColor
        pillContainer.layer?.borderWidth = 0.75
        pillContainer.layer?.borderColor = pillColor.withAlphaComponent(0.24).cgColor
        pillContainer.layer?.cornerRadius = 11
        pillContainer.layer?.cornerCurve = .continuous
        pillContainer.addSubview(pillRow)
        NSLayoutConstraint.activate([
            pillRow.leadingAnchor.constraint(equalTo: pillContainer.leadingAnchor, constant: 10),
            pillRow.trailingAnchor.constraint(equalTo: pillContainer.trailingAnchor, constant: -10),
            pillRow.topAnchor.constraint(equalTo: pillContainer.topAnchor, constant: 4),
            pillRow.bottomAnchor.constraint(equalTo: pillContainer.bottomAnchor, constant: -4)
        ])

        let row = NSStackView(views: [iconView, titleStack, NSView(), pillContainer])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    private func headerBadgeTitle(for item: ClipboardItem, contentMode: PreviewContentMode) -> String {
        switch contentMode {
        case .code(_, let language):
            if let language, !language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return displayLanguageLabel(language)
            }
            return L10n.label(for: .code)
        case .markdown:
            return "Markdown"
        case .richText(let rtfData, let htmlData, _):
            if rtfData?.isEmpty == false {
                return "RTF"
            }
            if htmlData?.isEmpty == false {
                return "HTML"
            }
            return L10n.label(for: .richText)
        case .plainText:
            return L10n.label(for: item.type)
        }
    }

    private func displayLanguageLabel(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "sql": return "SQL"
        case "json", "jsonc": return "JSON"
        case "xml": return "XML"
        case "html": return "HTML"
        case "js", "javascript": return "JavaScript"
        case "ts", "typescript": return "TypeScript"
        case "py", "python": return "Python"
        case "sh", "bash", "zsh", "shell": return "Shell"
        case "go", "golang": return "Go"
        case "rust", "rs": return "Rust"
        case "swift": return "Swift"
        case "java": return "Java"
        case "yaml", "yml": return "YAML"
        case "md", "markdown": return "Markdown"
        case "table", "markdown-table", "markdown_table", "md-table": return "Table"
        default: return raw
        }
    }

    private func buildBodyView(
        item: ClipboardItem,
        payload: MaterializedPayload?,
        fullText: String,
        contentMode: PreviewContentMode,
        isDark: Bool,
        needsAsyncJSONPrettyPrint: Bool
    ) -> NSView {
        if item.type == .color, let colorInfo = resolveColorInfo(item: item, text: fullText) {
            return buildColorInspectorView(colorInfo: colorInfo)
        }

        if item.type == .image {
            return buildImageFallbackView(item: item, payload: payload)
        }

        if item.type == .file {
            let paths = item.filePaths.isEmpty ? fullText : item.filePaths.joined(separator: "\n")
            let notice = L10n.text("File(s) unavailable for Quick Look:\n\n\(paths)", zh: "文件无法用于快速预览：\n\n\(paths)")
            let rendered = RichPreviewRenderer.shared.renderCode(notice, language: nil, isDark: isDark, fontSize: 12)
            let scroll = buildRichTextScrollView(attributed: rendered, isCodeSurface: true, isDark: isDark)
            return scroll
        }

        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 10

        if item.type == .link,
           let domain = ContentClassifier.domain(from: fullText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            let domainPill = buildDomainPillView(domain: domain)
            container.addArrangedSubview(domainPill)
        }

        let isCodeSurface: Bool
        let initialAttributed: NSAttributedString
        let needsAsyncRichRender: Bool

        if needsAsyncJSONPrettyPrint {
            if case .code = contentMode {
                isCodeSurface = true
            } else {
                isCodeSurface = false
            }
            // Show only a bounded prefix while background JSON formatting runs so CoreText never wraps a megabyte single line on frame 1.
            initialAttributed = buildAsyncJSONPlaceholderAttributedString(
                rawText: fullText,
                isCodeSurface: isCodeSurface,
                isDark: isDark
            )
            needsAsyncRichRender = false
        } else {
            switch contentMode {
            case .code(let codeText, let language):
                isCodeSurface = true
                initialAttributed = renderSafeTextPreview(
                    codeText,
                    style: .code(language: language),
                    isDark: isDark
                )
                needsAsyncRichRender = false

            case .markdown(let mdText):
                isCodeSurface = false
                initialAttributed = renderSafeTextPreview(
                    mdText,
                    style: .markdown,
                    isDark: isDark
                )
                needsAsyncRichRender = false

            case .richText(let rtfData, let htmlData, let fallbackText):
                isCodeSurface = false
                if rtfData?.isEmpty == false {
                    // Render readable plain text immediately and decode RTF on the background queue to prevent UI hitches.
                    initialAttributed = renderSafeTextPreview(
                        fallbackText,
                        style: .plainText,
                        isDark: isDark
                    )
                    needsAsyncRichRender = true
                } else if let htmlData, !htmlData.isEmpty, htmlData.count <= Self.inlineHTMLSyncByteLimit {
                    initialAttributed = RichPreviewRenderer.shared.renderHTML(
                        htmlData,
                        fallbackText: fallbackText,
                        isDark: isDark,
                        fontSize: 13
                    )
                    needsAsyncRichRender = false
                } else {
                    initialAttributed = renderSafeTextPreview(
                        fallbackText,
                        style: .plainText,
                        isDark: isDark
                    )
                    needsAsyncRichRender = (htmlData?.isEmpty == false)
                }

            case .plainText(let plain):
                isCodeSurface = false
                initialAttributed = renderSafeTextPreview(
                    plain,
                    style: .plainText,
                    isDark: isDark
                )
                needsAsyncRichRender = false
            }
        }

        currentIsCodeSurface = isCodeSurface
        let textScroll = buildRichTextScrollView(
            attributed: initialAttributed,
            isCodeSurface: isCodeSurface,
            isDark: isDark
        )
        textScroll.translatesAutoresizingMaskIntoConstraints = false
        container.addArrangedSubview(textScroll)
        NSLayoutConstraint.activate([
            textScroll.widthAnchor.constraint(equalTo: container.widthAnchor),
            textScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 210)
        ])
        textScroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        if needsAsyncRichRender, case .richText(let rtfData, let htmlData, let fallbackText) = contentMode {
            scheduleAsyncRichRender(
                rtfData: rtfData,
                htmlData: htmlData,
                fallbackText: fallbackText,
                isDark: isDark
            )
        } else if needsAsyncJSONPrettyPrint {
            scheduleAsyncJSONPrettyPrint(item: item, rawText: fullText, originalMode: contentMode)
        }

        return container
    }

    /// Formats a large JSON candidate on `jsonFormatQueue` and applies the highlighted result on `@MainActor`
    /// only when `renderGeneration` still matches the active preview item.
    /// When parsing fails on a non-JSON payload, cleanly replaces the formatting placeholder with a safe raw preview.
    /// - Parameters:
    ///   - item: Active clipboard item used to refresh header badge labels on fallback.
    ///   - rawText: Complete unformatted original text.
    ///   - originalMode: Content mode resolved prior to background JSON validation.
    private func scheduleAsyncJSONPrettyPrint(
        item: ClipboardItem,
        rawText: String,
        originalMode: PreviewContentMode
    ) {
        renderGeneration &+= 1
        let expectedGeneration = renderGeneration
        Self.jsonFormatQueue.async { [weak self] in
            let formatted = Self.prettyPrintedJSONIfValid(rawText, maxBytes: Self.jsonAsyncPrettyByteLimit)
            let fallbackLanguage: String?
            if !formatted.didPrettyPrint, case .code = originalMode {
                let sample = Self.safeUTF8Prefix(rawText, maxBytes: Self.classificationSampleByteLimit)
                fallbackLanguage = ContentClassifier.detectCodeLanguage(sample)
            } else {
                fallbackLanguage = nil
            }

            Task { @MainActor [weak self] in
                guard let self, self.renderGeneration == expectedGeneration else { return }
                self.pendingAsyncJSONRawText = nil
                guard let textView = self.currentTextView, let panel = self.customPanel else { return }
                let nowDark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

                if formatted.didPrettyPrint {
                    let prettyText = formatted.text
                    self.currentContentMode = .code(text: prettyText, language: "json")
                    self.currentIsCodeSurface = true
                    self.headerBadgeLabel?.stringValue = "JSON"
                    panel.effectiveAppearance.performAsCurrentDrawingAppearance {
                        self.applySurfaceStyling(to: textView, isCodeSurface: true, isDark: nowDark)
                    }
                    let rendered = self.renderSafeTextPreview(
                        prettyText,
                        style: .code(language: "json"),
                        isDark: nowDark
                    )
                    textView.textStorage?.setAttributedString(rendered)
                    return
                }

                // Candidate looked like `{...}` / `[...]` but was not valid JSON; replace the placeholder with a safe raw view.
                let resolvedFallbackMode: PreviewContentMode
                let fallbackStyle: SafeTextRenderStyle
                if case .code = originalMode {
                    resolvedFallbackMode = .code(text: rawText, language: fallbackLanguage)
                    fallbackStyle = .code(language: fallbackLanguage)
                } else {
                    resolvedFallbackMode = originalMode
                    fallbackStyle = .plainText
                }
                self.currentContentMode = resolvedFallbackMode
                self.headerBadgeLabel?.stringValue = self.headerBadgeTitle(for: item, contentMode: resolvedFallbackMode)
                let rendered = self.renderSafeTextPreview(rawText, style: fallbackStyle, isDark: nowDark)
                textView.textStorage?.setAttributedString(rendered)
            }
        }
    }

    private func scheduleAsyncRichRender(
        rtfData: Data?,
        htmlData: Data?,
        fallbackText: String,
        isDark: Bool
    ) {
        renderGeneration &+= 1
        let expectedGeneration = renderGeneration
        RichPreviewRenderer.shared.renderFullRichAsync(
            rtfData: rtfData,
            htmlData: htmlData,
            fallbackText: fallbackText,
            isDark: isDark,
            fontSize: 13
        ) { [weak self] rendered in
            guard let self, self.renderGeneration == expectedGeneration else { return }
            self.currentTextView?.textStorage?.setAttributedString(rendered)
        }
    }

    private func refreshDynamicAppearance(
        for item: ClipboardItem,
        contentMode: PreviewContentMode,
        isDark: Bool,
        appearance: NSAppearance
    ) {
        appearance.performAsCurrentDrawingAppearance {
            if let scrollView = currentTextScrollView {
                scrollView.layer?.borderColor = Theme.cardBorderColor.cgColor
            }
            if let textView = currentTextView {
                applySurfaceStyling(to: textView, isCodeSurface: currentIsCodeSurface, isDark: isDark)
            }
        }

        guard let textView = currentTextView else { return }
        if let pendingRaw = pendingAsyncJSONRawText {
            // Re-tint only the bounded placeholder without touching `renderGeneration` so the in-flight JSON format completes normally.
            let placeholder = buildAsyncJSONPlaceholderAttributedString(
                rawText: pendingRaw,
                isCodeSurface: currentIsCodeSurface,
                isDark: isDark
            )
            textView.textStorage?.setAttributedString(placeholder)
            return
        }

        switch contentMode {
        case .code(let codeText, let language):
            let rendered = renderSafeTextPreview(codeText, style: .code(language: language), isDark: isDark)
            textView.textStorage?.setAttributedString(rendered)
        case .markdown(let mdText):
            let rendered = renderSafeTextPreview(mdText, style: .markdown, isDark: isDark)
            textView.textStorage?.setAttributedString(rendered)
        case .richText(let rtfData, let htmlData, let fallbackText):
            scheduleAsyncRichRender(rtfData: rtfData, htmlData: htmlData, fallbackText: fallbackText, isDark: isDark)
        case .plainText(let plain):
            let rendered = renderSafeTextPreview(plain, style: .plainText, isDark: isDark)
            textView.textStorage?.setAttributedString(rendered)
        }
    }

    /// Builds a bounded 16 KB placeholder preview with a bilingual status line while large JSON formats off the main thread.
    /// - Parameters:
    ///   - rawText: Original full text awaiting background JSON pretty-printing.
    ///   - isCodeSurface: Whether to style the prefix using monospaced JSON syntax highlighting or plain body text.
    ///   - isDark: Active appearance polarity.
    /// - Returns: Styled attributed placeholder safe for immediate soft-wrapping in `NSTextView`.
    private func buildAsyncJSONPlaceholderAttributedString(
        rawText: String,
        isCodeSurface: Bool,
        isDark: Bool
    ) -> NSAttributedString {
        let snippet = Self.safeUTF8Prefix(rawText, maxBytes: Self.asyncJSONPlaceholderByteLimit)
        let prefix: NSAttributedString
        if isCodeSurface {
            prefix = RichPreviewRenderer.shared.renderCode(snippet, language: "json", isDark: isDark, fontSize: 12.5)
        } else {
            prefix = RichPreviewRenderer.shared.renderPlainText(snippet, isDark: isDark, fontSize: 13)
        }
        let sizeLabel = Theme.formatBytes(Int64(rawText.utf8.count))
        let notice = L10n.text(
            "… Formatting JSON (\(sizeLabel))…",
            zh: "… 正在后台格式化 JSON（\(sizeLabel)）…"
        )
        return Self.appendingPreviewNotice(to: prefix, notice: notice, isDark: isDark)
    }

    /// Renders text for `NSTextView`, automatically truncating oversized payloads or texts containing
    /// ultra-long unbroken lines (`> 64 KB`) to a safe 16 KB prefix with a bilingual notice.
    /// Never alters `currentCopyText`; Copy and Paste always preserve the 100% full original payload.
    /// - Parameters:
    ///   - text: Full text candidate to preview.
    ///   - style: Rendering style (`.code`, `.markdown`, or `.plainText`).
    ///   - isDark: Active appearance polarity.
    /// - Returns: Styled attributed string guaranteed safe against CoreText single-line soft-wrap stalls.
    private func renderSafeTextPreview(
        _ text: String,
        style: SafeTextRenderStyle,
        isDark: Bool
    ) -> NSAttributedString {
        guard Self.requiresPreviewTruncation(text) else {
            return renderStyledText(text, style: style, isDark: isDark)
        }

        let snippet = Self.safeUTF8Prefix(text, maxBytes: Self.truncatedPreviewByteLimit)
        let prefix = renderStyledText(snippet, style: style, isDark: isDark)
        let sizeLabel = Theme.formatBytes(Int64(text.utf8.count))
        let notice = L10n.text(
            "… Content is too long (\(sizeLabel)); previewing the beginning only. Copy and Paste still preserve the full original text.",
            zh: "… 内容过长（\(sizeLabel)），仅预览前段；复制/粘贴仍保留完整原文。"
        )
        return Self.appendingPreviewNotice(to: prefix, notice: notice, isDark: isDark)
    }

    /// Dispatches a text string to the appropriate `RichPreviewRenderer` method for `style`.
    /// - Parameters:
    ///   - text: Text to render.
    ///   - style: Target rendering style.
    ///   - isDark: Active appearance polarity.
    /// - Returns: Rendered attributed string.
    private func renderStyledText(
        _ text: String,
        style: SafeTextRenderStyle,
        isDark: Bool
    ) -> NSAttributedString {
        switch style {
        case .code(let language):
            return RichPreviewRenderer.shared.renderCode(text, language: language, isDark: isDark, fontSize: 12.5)
        case .markdown:
            return RichPreviewRenderer.shared.renderMarkdown(text, isDark: isDark, fontSize: 13)
        case .plainText:
            return RichPreviewRenderer.shared.renderPlainText(text, isDark: isDark, fontSize: 13)
        }
    }

    /// Appends a muted bilingual status or truncation notice line beneath a rendered preview prefix.
    /// - Parameters:
    ///   - prefix: Rendered attributed prefix snippet.
    ///   - notice: Localized notice line to append.
    ///   - isDark: Active appearance polarity.
    /// - Returns: Combined attributed string with `notice` on a separate paragraph.
    private static func appendingPreviewNotice(
        to prefix: NSAttributedString,
        notice: String,
        isDark: Bool
    ) -> NSAttributedString {
        let combined = NSMutableAttributedString(attributedString: prefix)
        let noticeParagraph = NSMutableParagraphStyle()
        noticeParagraph.lineSpacing = 3
        noticeParagraph.paragraphSpacingBefore = 8
        noticeParagraph.lineBreakMode = .byWordWrapping

        let noticeColor = isDark
            ? NSColor(srgbRed: 0.655, green: 0.690, blue: 0.745, alpha: 1.0)
            : NSColor(srgbRed: 0.361, green: 0.392, blue: 0.435, alpha: 1.0)

        let suffix = NSAttributedString(
            string: "\n\n\(notice)",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: noticeColor,
                .paragraphStyle: noticeParagraph
            ]
        )
        combined.append(suffix)
        return combined
    }

    private func buildDomainPillView(domain: String) -> NSView {
        let linkColor = Theme.color(for: .link)
        let globeIcon = NSImageView()
        globeIcon.image = NSImage(systemSymbolName: "globe", accessibilityDescription: "Domain")?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .medium))
        globeIcon.contentTintColor = linkColor

        let domainLabel = NSTextField(labelWithString: domain)
        domainLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        domainLabel.textColor = linkColor
        domainLabel.lineBreakMode = .byTruncatingMiddle

        let row = NSStackView(views: [globeIcon, domainLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let pill = NSView()
        pill.wantsLayer = true
        pill.layer?.backgroundColor = linkColor.withAlphaComponent(0.12).cgColor
        pill.layer?.cornerRadius = 8
        pill.layer?.cornerCurve = .continuous
        pill.addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            row.topAnchor.constraint(equalTo: pill.topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -5)
        ])
        return pill
    }

    private func buildColorInspectorView(colorInfo: ColorInfo) -> NSView {
        let swatch = CheckerboardSwatchView(color: colorInfo)
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 12
        swatch.layer?.cornerCurve = .continuous
        swatch.layer?.borderWidth = 0.75
        swatch.layer?.borderColor = Theme.cardBorderColor.cgColor
        swatch.layer?.masksToBounds = true
        swatch.translatesAutoresizingMaskIntoConstraints = false
        swatch.heightAnchor.constraint(equalToConstant: 124).isActive = true

        let formats: [(String, String)] = [
            ("HEX", colorInfo.hexString),
            ("RGB", colorInfo.cssRGBString),
            ("HSL", colorInfo.cssHSLString),
            ("SwiftUI", colorInfo.swiftUIString)
        ]

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.addArrangedSubview(swatch)
        swatch.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        for (label, value) in formats {
            let row = ColorFormatRowView(title: label, value: value) { [weak self] copiedValue in
                self?.copyStringToPasteboard(copiedValue)
            }
            row.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        return stack
    }

    private func buildImageFallbackView(item: ClipboardItem, payload: MaterializedPayload?) -> NSView {
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        imageView.layer?.backgroundColor = Theme.imagePlaceholderColor.cgColor
        imageView.layer?.cornerRadius = 10
        imageView.layer?.cornerCurve = .continuous
        imageView.layer?.masksToBounds = true
        imageView.layer?.borderWidth = 0.75
        imageView.layer?.borderColor = Theme.cardBorderColor.cgColor

        if let data = payload?.imageData, let image = NSImage(data: data) {
            imageView.image = image
        } else if let thumbHash = item.thumbnailHash,
                  let image = NSImage(contentsOf: store.blobStore.thumbnailURL(hash: thumbHash)) {
            imageView.image = image
        } else {
            imageView.image = NSImage(systemSymbolName: "photo", accessibilityDescription: "Image unavailable")
        }
        return imageView
    }

    private func buildRichTextScrollView(
        attributed: NSAttributedString,
        isCodeSurface: Bool,
        isDark: Bool
    ) -> NSScrollView {
        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = true
        textView.textContainerInset = NSSize(width: 16, height: 14)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)

        applySurfaceStyling(to: textView, isCodeSurface: isCodeSurface, isDark: isDark)
        textView.textStorage?.setAttributedString(attributed)

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 10
        scrollView.layer?.cornerCurve = .continuous
        scrollView.layer?.masksToBounds = true
        scrollView.layer?.borderWidth = 0.75
        scrollView.layer?.borderColor = Theme.cardBorderColor.cgColor

        currentTextView = textView
        currentTextScrollView = scrollView
        return scrollView
    }

    private func applySurfaceStyling(to textView: NSTextView, isCodeSurface: Bool, isDark: Bool) {
        if isCodeSurface {
            textView.backgroundColor = Theme.codeWellColor
        } else {
            textView.backgroundColor = isDark
                ? NSColor(srgbRed: 0.115, green: 0.122, blue: 0.140, alpha: 0.82)
                : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.78)
        }

        let linkColor = isDark
            ? NSColor(srgbRed: 0.345, green: 0.651, blue: 1.0, alpha: 1.0)
            : NSColor(srgbRed: 0.035, green: 0.412, blue: 0.855, alpha: 1.0)
        textView.linkTextAttributes = [
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand
        ]
    }

    private func buildFooterView() -> NSView {
        let pasteButton = NSButton(title: L10n.text("Paste", zh: "粘贴"), target: self, action: #selector(handlePasteClicked))
        pasteButton.bezelStyle = .rounded
        pasteButton.keyEquivalent = "\r"
        pasteButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let copyButton = NSButton(title: L10n.text("Copy", zh: "复制"), target: self, action: #selector(handleCopyClicked))
        copyButton.bezelStyle = .rounded
        copyButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        copyButtonRef = copyButton

        var leadingViews: [NSView] = [pasteButton, copyButton]
        if currentLinkURL != nil {
            let openButton = NSButton(title: L10n.text("Open URL", zh: "打开链接"), target: self, action: #selector(handleOpenURLClicked))
            openButton.bezelStyle = .rounded
            openButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            leadingViews.append(openButton)
        }

        let hintLabel = NSTextField(labelWithString: L10n.text("←/→ Step · ↩ Paste · Space/Esc Close", zh: "←/→ 切换 · ↩ 粘贴 · 空格/Esc 关闭"))
        hintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let closeButton = NSButton(title: L10n.text("Close", zh: "关闭"), target: self, action: #selector(handleCloseClicked))
        closeButton.bezelStyle = .rounded
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: leadingViews + [NSView(), hintLabel, closeButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func resolveColorInfo(item: ClipboardItem, text: String) -> ColorInfo? {
        if let hex = item.colorHex, let parsed = ContentClassifier.parseColor(hex) {
            return parsed
        }
        return ContentClassifier.parseColor(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Returns a prefix of `text` whose UTF-8 byte length does not exceed `maxBytes`,
    /// aligned cleanly on a Swift `Character` (extended grapheme cluster) boundary without scanning the full string.
    /// - Parameters:
    ///   - text: Source string to truncate.
    ///   - maxBytes: Maximum UTF-8 byte budget for the returned prefix.
    /// - Returns: Prefix string guaranteed valid UTF-8 and <= `maxBytes` bytes, or `text` unchanged when already within limit.
    private nonisolated static func safeUTF8Prefix(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let utf8 = text.utf8
        guard utf8.count > maxBytes else { return text }

        var boundary = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        // Step back until `boundary` aligns on a valid `Character` boundary so multi-byte UTF-8 and grapheme clusters stay intact.
        while boundary > text.startIndex, boundary.samePosition(in: text) == nil {
            boundary = utf8.index(before: boundary)
        }
        return String(text[..<boundary])
    }

    /// Detects whether rendering `text` in full inside a soft-wrapping `NSTextView` would stall CoreText layout,
    /// either because total UTF-8 size exceeds `fullPreviewByteLimit` or because any unbroken line exceeds `longSingleLineByteThreshold`.
    /// - Parameter text: Candidate string to display in the preview text view.
    /// - Returns: `true` when the text should be truncated to a safe preview prefix with a bilingual notice.
    private nonisolated static func requiresPreviewTruncation(_ text: String) -> Bool {
        let utf8 = text.utf8
        if utf8.count > fullPreviewByteLimit {
            return true
        }
        var currentLineBytes = 0
        for byte in utf8 {
            if byte == 0x0A || byte == 0x0D { // '\n' or '\r' starts a new CoreText paragraph.
                currentLineBytes = 0
            } else {
                currentLineBytes &+= 1
                if currentLineBytes > longSingleLineByteThreshold {
                    return true
                }
            }
        }
        return false
    }

    /// Scans leading and trailing UTF-8 bytes without allocating a trimmed copy to check whether
    /// `raw` is enclosed by matching `{...}` or `[...]` JSON container delimiters.
    /// - Parameter raw: Raw text candidate.
    /// - Returns: `true` when the first and last non-whitespace UTF-8 bytes form a matching JSON container pair.
    private nonisolated static func looksLikeJSONContainer(_ raw: String) -> Bool {
        let utf8 = raw.utf8
        var opening: UInt8?
        for byte in utf8 {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D:
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                opening = byte
            default:
                return false
            }
            break
        }
        guard let opening else { return false }
        let expectedClosing: UInt8 = (opening == UInt8(ascii: "{")) ? UInt8(ascii: "}") : UInt8(ascii: "]")
        for byte in utf8.reversed() {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D:
                continue
            default:
                return byte == expectedClosing
            }
        }
        return false
    }

    /// Pretty-prints `raw` when it is valid JSON whose UTF-8 byte length does not exceed `maxBytes`.
    /// - Parameters:
    ///   - raw: Raw text candidate.
    ///   - maxBytes: Upper UTF-8 byte limit before skipping JSON parsing.
    /// - Returns: Tuple of output text and whether JSON formatting was performed.
    private nonisolated static func prettyPrintedJSONIfValid(
        _ raw: String,
        maxBytes: Int = jsonSyncPrettyByteLimit
    ) -> (text: String, didPrettyPrint: Bool) {
        guard raw.utf8.count <= maxBytes, looksLikeJSONContainer(raw) else {
            return (raw, false)
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              JSONSerialization.isValidJSONObject(object),
              let prettyData = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let prettyText = String(data: prettyData, encoding: .utf8) else {
            return (raw, false)
        }
        return (prettyText, true)
    }

    private func copyStringToPasteboard(_ value: String) {
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        // Synchronize the watcher immediately so internal copies and color conversions never re-enter history.
        watcher?.recordExpectedChangeCount(pasteboard.changeCount)
    }

    private func makeDivider() -> NSView {
        let divider = DynamicDividerView()
        return divider
    }

    // MARK: - Actions

    @objc private func handlePasteClicked() {
        let plainTextOnly = NSEvent.modifierFlags.contains(.shift)
        triggerPaste(plainTextOnly: plainTextOnly)
    }

    @objc private func handleCopyClicked() {
        guard let text = currentCopyText else { return }
        copyStringToPasteboard(text)
        copyButtonRef?.title = L10n.text("Copied", zh: "已复制")
        copyResetWorkItem?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            self?.copyButtonRef?.title = L10n.text("Copy", zh: "复制")
        }
        copyResetWorkItem = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: reset)
    }

    @objc private func handleOpenURLClicked() {
        guard let url = currentLinkURL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func handleCloseClicked() {
        dismissByUser()
    }
}

/// Floating inspector panel intercepting Quick Look navigation, paste, and dismissal shortcuts
/// ahead of `NSTextView` scrolling while preserving standard Command editing shortcuts (`⌘C`/`⌘A`/`⌘W`).
private final class PreviewFloatingPanel: NSPanel {
    var onDismissRequested: (() -> Void)?
    var onPasteRequested: ((Bool) -> Void)?
    var onStepRequested: ((Int) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleInterceptedKeyDown(event) {
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) {
            return true
        }
        return StandardMainMenu.forwardKeyEquivalentIfInactive(event)
    }

    override func cancelOperation(_ sender: Any?) {
        onDismissRequested?()
    }

    private var isFirstResponderEditableText: Bool {
        guard let text = firstResponder as? NSText else { return false }
        return text.isEditable
    }

    private var hasActiveTextSelection: Bool {
        if let textView = firstResponder as? NSTextView {
            return textView.selectedRanges.contains { $0.rangeValue.length > 0 }
        }
        if let text = firstResponder as? NSText {
            return text.selectedRange.length > 0
        }
        return false
    }

    private func handleInterceptedKeyDown(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])

        switch event.keyCode {
        case 53: // Escape always dismisses the preview panel.
            if mods.isEmpty {
                onDismissRequested?()
                return true
            }

        case 49: // Space dismisses whenever no text range is actively selected and no editable field is focused.
            if mods.isEmpty && !hasActiveTextSelection && !isFirstResponderEditableText {
                onDismissRequested?()
                return true
            }

        case 36, 76: // Return / ⇧Return / ⌘Return / ⌘⇧Return pastes directly and closes preview.
            let allowedMods = mods.isEmpty || mods == .shift || mods == .command || mods == [.command, .shift]
            if allowedMods && (!isFirstResponderEditableText || mods.contains(.command)) {
                onPasteRequested?(mods.contains(.shift))
                return true
            }

        case 123, 124: // Left / Right arrows step selection when no text is selected, or anytime with ⌘.
            let delta = (event.keyCode == 123) ? -1 : 1
            if mods == .command {
                return onStepRequested?(delta) ?? false
            }
            if mods.isEmpty && !hasActiveTextSelection && !isFirstResponderEditableText {
                return onStepRequested?(delta) ?? false
            }

        default:
            break
        }

        return false
    }
}

/// Visual effect backdrop forwarding live light/dark appearance changes so attributed previews re-tint immediately.
private final class AppearanceAwareVisualEffectView: NSVisualEffectView {
    var onAppearanceChanged: ((NSAppearance) -> Void)?
    private var lastIsDark: Bool?

    /// Creates a visual effect view pre-seeded with the initial appearance polarity to avoid redundant initial re-renders.
    /// - Parameter initialIsDark: Initial dark-mode polarity already used to build subviews.
    init(initialIsDark: Bool) {
        self.lastIsDark = initialIsDark
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let nowDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if lastIsDark != nowDark {
            lastIsDark = nowDark
            onAppearanceChanged?(effectiveAppearance)
        }
    }
}

/// Hairline horizontal divider that tracks `Theme.shelfDividerColor` across appearance changes.
private final class DynamicDividerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.shelfDividerColor.cgColor
        }
    }
}

/// Renders a live color fill over a subtle checkerboard so translucent colors remain distinguishable.
private final class CheckerboardSwatchView: NSView {
    private let color: NSColor

    init(color: ColorInfo) {
        self.color = NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.checkerboardPatternColor(tileSize: 10).setFill()
        dirtyRect.fill()

        color.setFill()
        dirtyRect.fill()
    }
}

/// Clickable copy row presenting a single converted color representation with continuous squircle styling.
private final class ColorFormatRowView: NSView {
    private let value: String
    private let onCopy: (String) -> Void
    private let copyButton = NSButton(title: L10n.text("Copy", zh: "复制"), target: nil, action: nil)
    private var resetWorkItem: DispatchWorkItem?

    init(title: String, value: String, onCopy: @escaping (String) -> Void) {
        self.value = value
        self.onCopy = onCopy
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        updateDynamicColors()

        let keyLabel = NSTextField(labelWithString: title)
        keyLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        keyLabel.textColor = .secondaryLabelColor
        keyLabel.translatesAutoresizingMaskIntoConstraints = false
        keyLabel.widthAnchor.constraint(equalToConstant: 56).isActive = true

        let valueLabel = NSTextField(labelWithString: value)
        valueLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        valueLabel.textColor = .labelColor
        valueLabel.isSelectable = true
        valueLabel.lineBreakMode = .byTruncatingTail

        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.target = self
        copyButton.action = #selector(handleCopy)

        let stack = NSStackView(views: [keyLabel, valueLabel, NSView(), copyButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateDynamicColors()
    }

    private func updateDynamicColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.pillBackgroundColor.cgColor
            layer?.borderColor = Theme.cardDividerColor.cgColor
        }
    }

    @objc private func handleCopy() {
        onCopy(value)
        copyButton.title = L10n.text("Copied", zh: "已复制")
        resetWorkItem?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            self?.copyButton.title = L10n.text("Copy", zh: "复制")
        }
        resetWorkItem = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: reset)
    }
}
