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

    private let store: ClipJetStore
    private var previewURLs: [URL] = []
    private var customPanel: PreviewFloatingPanel?
    private var currentItem: ClipboardItem?
    private var currentPayload: MaterializedPayload?
    private var currentCopyText: String?
    private var currentLinkURL: URL?
    private var currentTextView: NSTextView?
    private var currentTextScrollView: NSScrollView?
    private var currentIsCodeSurface: Bool = false
    private var copyButtonRef: NSButton?
    private var copyResetWorkItem: DispatchWorkItem?
    private var renderGeneration: UInt64 = 0

    /// Creates a Quick Look preview controller bound to the local store.
    /// - Parameter store: Store used to resolve full text payloads and blob URLs.
    public init(store: ClipJetStore) {
        self.store = store
        super.init()
    }

    /// Opens a preview for the given clipboard item using native `QLPreviewPanel` when possible
    /// and falling back to the custom floating inspector panel otherwise.
    /// - Parameter item: Clipboard item to preview.
    public func preview(item: ClipboardItem) {
        close()
        currentItem = item

        let urls = resolveNativePreviewURLs(for: item)
        if !urls.isEmpty, presentNativeQuickLook(urls: urls) {
            return
        }

        presentCustomPanel(for: item)
    }

    /// Closes whichever preview window (native Quick Look or custom inspector) is currently open.
    public func close() {
        renderGeneration &+= 1
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil

        if QLPreviewPanel.sharedPreviewPanelExists(),
           let sharedPanel = QLPreviewPanel.shared(),
           sharedPanel.dataSource === self,
           sharedPanel.isVisible {
            sharedPanel.orderOut(nil)
            sharedPanel.dataSource = nil
            sharedPanel.delegate = nil
        }

        customPanel?.orderOut(nil)
        previewURLs = []
        currentItem = nil
        currentPayload = nil
        currentCopyText = nil
        currentLinkURL = nil
        currentTextView = nil
        currentTextScrollView = nil
        currentIsCodeSurface = false
        copyButtonRef = nil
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

    /// Allows Space or Escape inside Quick Look to dismiss the panel cleanly.
    public func previewPanel(_ panel: QLPreviewPanel?, handle event: NSEvent?) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        if event.keyCode == 49 || event.keyCode == 53 {
            close()
            return true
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

    private func presentCustomPanel(for item: ClipboardItem) {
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

        let panel = PreviewFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 470),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = item.displayTitle
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 440, height: 320)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onDismissRequested = { [weak self] in
            self?.close()
        }
        Theme.applyAppearance(store.settings().appearanceMode, to: panel)

        let isDark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let contentMode = resolveContentMode(for: item, payload: payload, fullText: fullText)

        let effectView = AppearanceAwareVisualEffectView()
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
            isDark: isDark
        )
        let bottomSeparator = makeDivider()
        let footerView = buildFooterView()

        effectView.onAppearanceChanged = { [weak self] effectiveAppearance in
            guard let self else { return }
            let nowDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            self.refreshDynamicAppearance(for: item, contentMode: contentMode, isDark: nowDark, appearance: effectiveAppearance)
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

        customPanel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    private func resolveContentMode(
        for item: ClipboardItem,
        payload: MaterializedPayload?,
        fullText: String
    ) -> PreviewContentMode {
        let formatted = prettyPrintedJSONIfValid(fullText)
        if item.type == .code || formatted.didPrettyPrint {
            let detectedLanguage = formatted.didPrettyPrint
                ? "json"
                : ContentClassifier.detectCodeLanguage(formatted.text)
            return .code(text: formatted.text, language: detectedLanguage)
        }

        if item.type == .richText {
            let hasRTF = payload?.rtfData?.isEmpty == false
            let hasHTML = payload?.htmlData?.isEmpty == false
            if hasRTF || hasHTML {
                return .richText(
                    rtfData: payload?.rtfData,
                    htmlData: payload?.htmlData,
                    fallbackText: fullText
                )
            }
            if ContentClassifier.looksLikeMarkdown(fullText) {
                return .markdown(text: fullText)
            }
            return .plainText(text: fullText)
        }

        if item.type == .text, ContentClassifier.looksLikeMarkdown(fullText) {
            return .markdown(text: fullText)
        }

        return .plainText(text: fullText)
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
        isDark: Bool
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

        switch contentMode {
        case .code(let codeText, let language):
            isCodeSurface = true
            initialAttributed = RichPreviewRenderer.shared.renderCode(
                codeText,
                language: language,
                isDark: isDark,
                fontSize: 12.5
            )
            needsAsyncRichRender = false

        case .markdown(let mdText):
            isCodeSurface = false
            initialAttributed = RichPreviewRenderer.shared.renderMarkdown(
                mdText,
                isDark: isDark,
                fontSize: 13
            )
            needsAsyncRichRender = false

        case .richText(let rtfData, let htmlData, let fallbackText):
            isCodeSurface = false
            if rtfData?.isEmpty == false {
                // Render readable plain text immediately and decode RTF on the background queue to prevent UI hitches.
                initialAttributed = RichPreviewRenderer.shared.renderPlainText(
                    fallbackText,
                    isDark: isDark,
                    fontSize: 13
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
                initialAttributed = RichPreviewRenderer.shared.renderPlainText(
                    fallbackText,
                    isDark: isDark,
                    fontSize: 13
                )
                needsAsyncRichRender = (htmlData?.isEmpty == false)
            }

        case .plainText(let plain):
            isCodeSurface = false
            initialAttributed = RichPreviewRenderer.shared.renderPlainText(
                plain,
                isDark: isDark,
                fontSize: 13
            )
            needsAsyncRichRender = false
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
        }

        return container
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
        switch contentMode {
        case .code(let codeText, let language):
            let rendered = RichPreviewRenderer.shared.renderCode(codeText, language: language, isDark: isDark, fontSize: 12.5)
            textView.textStorage?.setAttributedString(rendered)
        case .markdown(let mdText):
            let rendered = RichPreviewRenderer.shared.renderMarkdown(mdText, isDark: isDark, fontSize: 13)
            textView.textStorage?.setAttributedString(rendered)
        case .richText(let rtfData, let htmlData, let fallbackText):
            scheduleAsyncRichRender(rtfData: rtfData, htmlData: htmlData, fallbackText: fallbackText, isDark: isDark)
        case .plainText(let plain):
            let rendered = RichPreviewRenderer.shared.renderPlainText(plain, isDark: isDark, fontSize: 13)
            textView.textStorage?.setAttributedString(rendered)
        }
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
        let copyButton = NSButton(title: L10n.text("Copy", zh: "复制"), target: self, action: #selector(handleCopyClicked))
        copyButton.bezelStyle = .rounded
        copyButtonRef = copyButton

        var leadingViews: [NSView] = [copyButton]
        if currentLinkURL != nil {
            let openButton = NSButton(title: L10n.text("Open URL", zh: "打开链接"), target: self, action: #selector(handleOpenURLClicked))
            openButton.bezelStyle = .rounded
            leadingViews.append(openButton)
        }

        let hintLabel = NSTextField(labelWithString: L10n.text("Space / Esc to close", zh: "空格 / Esc 关闭"))
        hintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        hintLabel.textColor = .tertiaryLabelColor

        let closeButton = NSButton(title: L10n.text("Close", zh: "关闭"), target: self, action: #selector(handleCloseClicked))
        closeButton.bezelStyle = .rounded
        closeButton.keyEquivalent = "\u{1b}"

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

    private func prettyPrintedJSONIfValid(_ raw: String) -> (text: String, didPrettyPrint: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              JSONSerialization.isValidJSONObject(object),
              let prettyData = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let prettyText = String(data: prettyData, encoding: .utf8) else {
            return (raw, false)
        }
        return (prettyText, true)
    }

    private func copyStringToPasteboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }

    private func makeDivider() -> NSView {
        let divider = DynamicDividerView()
        return divider
    }

    // MARK: - Actions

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
        close()
    }
}

/// Floating inspector panel closing cleanly on Escape or Space.
private final class PreviewFloatingPanel: NSPanel {
    var onDismissRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onDismissRequested?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || event.keyCode == 49 {
            onDismissRequested?()
            return
        }
        super.keyDown(with: event)
    }
}

/// Visual effect backdrop forwarding live light/dark appearance changes so attributed previews re-tint immediately.
private final class AppearanceAwareVisualEffectView: NSVisualEffectView {
    var onAppearanceChanged: ((NSAppearance) -> Void)?
    private var lastIsDark: Bool?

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
