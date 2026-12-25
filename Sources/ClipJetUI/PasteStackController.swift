import AppKit
import ClipJetCore
import ClipJetSystem

/// Keyboard actions supported when the Paste Stack table has focus.
enum StackKeyAction: Equatable, Sendable {
    case moveSelection(delta: Int)
    case deleteSelected
    case pasteSelectedOrNext(plainText: Bool)
    case quickLookSelected
    case escape
}

/// Partition of Paste Stack entries evaluated for a combined Paste All operation.
struct PasteAllPlan {
    /// Entries whose payloads can be merged into combined plain text, in execution order.
    let mergeableEntries: [PasteStackEntry]
    /// Materialized payloads matching `mergeableEntries` 1:1.
    let mergeablePayloads: [MaterializedPayload]
    /// Entries excluded from combined pasting (such as images, missing blobs, or missing files).
    let skippedEntries: [PasteStackEntry]
}

/// Priority-ordered persistent warning state rendered in the Paste Stack panel's single warning banner slot.
enum StackWarningBannerMode: Equatable {
    case hidden
    case capturePaused
    case accessibilityRequired(afterPasteFailure: Bool)
}

/// Floating always-on-top panel managing the ordered Paste Stack queue.
/// Supports recording mode, FIFO/LIFO top-down execution order, conditional key focus,
/// drag-and-drop reordering and Shelf drops, serialized single-item pasting, and safe mixed-media Paste All.
@MainActor
public final class PasteStackController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    /// Unified transient HUD notification channel routed to the global non-activating `FloatingToastController`.
    public var onHUDNotification: ((_ message: String, _ style: FloatingToastStyle) -> Void)?
    /// Invoked when direct paste falls back to clipboard-only due to missing Accessibility permission.
    public var onAccessibilityRequired: (() -> Void)?
    /// Invoked whenever queue depth, recording state, or capture pause changes so menu bar and Shelf stay in sync.
    public var onStackStateChanged: ((_ count: Int, _ isRecording: Bool) -> Void)?
    /// Invoked when the user presses Space on a queued entry to inspect it in Quick Look.
    public var onRequestQuickLook: ((ClipboardItem) -> Void)?
    /// Invoked when the Paste Stack hides or closes and any preview opened from it should close.
    public var onRequestCloseQuickLook: (() -> Void)?
    /// Invoked immediately before any Paste Stack paste dispatches so sibling ClipJet panels can hide and release focus.
    public var onWillPaste: (() -> Void)?
    /// Synchronous pasteboard poll hook invoked before stopping recording (ON -> OFF) or pasting while recording.
    public var flushPasteboardPoll: (() -> Void)?

    /// Window level assigned to the Paste Stack floating panel.
    public var windowLevel: NSWindow.Level { panel.level }
    /// Screen currently hosting the Paste Stack floating panel.
    public var panelScreen: NSScreen? { panel.screen }
    /// Current screen-space frame of the Paste Stack floating panel.
    public var panelFrame: NSRect { panel.frame }
    /// Backing floating panel window (exposed for coordinate/click-exemption checks and tests).
    public var window: NSWindow { panel }
    /// Whether the Paste Stack floating panel is currently on screen.
    public var isVisible: Bool { panel.isVisible }
    /// Currently selected row index in the queue table, or `-1` when no row is selected.
    public var selectedRowIndex: Int { tableView.selectedRow }
    /// Local Plain Text override checkbox state (follows global `alwaysPastePlainText` only when that setting changes).
    public var isPlainTextEnabled: Bool {
        get { plainCheckbox.state == .on }
        set { plainCheckbox.state = newValue ? .on : .off }
    }

    /// Post-paste settle delay (in milliseconds) before draining the next serialized `⌘⌥V` paste.
    var postPasteSettleDelayMs: Int = 60
    /// Optional system-boundary override for `resolveTargetApp(explicit:)` used by headless tests.
    var targetAppResolverOverride: ((NSRunningApplication?) -> NSRunningApplication?)?
    /// Total number of full table reloads performed (exposed for reload-fingerprint tests).
    private(set) var tableReloadCount: Int = 0
    /// Current priority-resolved persistent warning banner mode (`capturePaused` > `accessibilityRequired` > `hidden`).
    private(set) var activeWarningBannerMode: StackWarningBannerMode = .hidden
    /// Active visual emphasis state rendered on the header recording indicator pill.
    var recordingVisualState: RecordingIndicatorPillView.VisualState { recordingPillView.visualState }
    /// Localized tooltip currently configured on the Plain Text checkbox.
    var plainTextToolTip: String? { plainCheckbox.toolTip }
    /// Single persistent warning banner view (exposed internally for 320pt/500pt Auto Layout wrapping tests).
    var warningBannerView: StackBannerView { warningBanner }

    private static let rowPasteboardType = NSPasteboard.PasteboardType.string
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("PasteStackEntryCell")

    /// Per-row visual fingerprint detecting edits (text, title, type, timestamp) even when entry IDs are unchanged.
    private struct EntryRenderFingerprint: Equatable {
        let entryID: Int64
        let itemID: Int64
        let title: String?
        let preview: String?
        let type: ClipboardItemType?
        let lastCopiedAt: Date?

        init(entry: PasteStackEntry) {
            self.entryID = entry.id
            self.itemID = entry.itemID
            self.title = entry.item?.title
            self.preview = entry.item?.preview
            self.type = entry.item?.type
            self.lastCopiedAt = entry.item?.lastCopiedAt
        }
    }

    /// Composite table render signature capturing displayed row fingerprints and active FIFO/LIFO ordering.
    private struct RenderSignature: Equatable {
        let entries: [EntryRenderFingerprint]
        let lifo: Bool

        static func make(entries: [PasteStackEntry], lifo: Bool) -> RenderSignature {
            RenderSignature(entries: entries.map(EntryRenderFingerprint.init), lifo: lifo)
        }
    }

    /// Queued paste request executed serially to prevent rapid `⌘⌥V` bursts from overwriting the clipboard mid-flight.
    private enum PendingPasteRequest {
        case pasteNext(plainText: Bool, targetApp: NSRunningApplication?)
        case pasteEntry(entryID: Int64, plainTextOverride: Bool?, targetApp: NSRunningApplication?)
        case pasteAll(targetApp: NSRunningApplication?)

        /// Rapid `⌘⌥V` bursts cancel subsequent queued `pasteNext` items if an earlier step cannot paste directly.
        var cancelsPendingOnIncomplete: Bool {
            if case .pasteNext = self { return true }
            return false
        }
    }

    private let store: ClipJetStore
    private let pasteService: PasteService
    private let externalAppTracker: ExternalAppTracker
    private let frameAutosaveName: String?
    private let panel: StackFloatingPanel

    private let titleLabel = NSTextField(labelWithString: "")
    private let countBadgeLabel = NSTextField(labelWithString: "0")
    private let recordingPillView = RecordingIndicatorPillView()
    private let orderSegmented = NSSegmentedControl(labels: ["FIFO", "LIFO"], trackingMode: .selectOne, target: nil, action: nil)
    private let warningBanner = StackBannerView(frame: .zero)
    private let tableContainerView = NSView()
    private let tableView = StackTableView()
    private let emptyStateView = PassthroughStackView()
    private let plainCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let pasteNextButton = NSButton(title: "", target: nil, action: nil)
    private let pasteAllButton = NSButton(title: "", target: nil, action: nil)
    private let clearButton = NSButton(title: "", target: nil, action: nil)

    private var entries: [PasteStackEntry] = []
    private var currentSettings: AppSettings
    private var lastObservedAlwaysPlainText: Bool
    private var lastRenderedSignature: RenderSignature?
    private var lastNotifiedStackState: (count: Int, isRecording: Bool, isPaused: Bool)?
    private var hasAccessibilityPasteFailure = false
    private var isExternalDropHighlighted = false
    private var pendingPasteQueue: [PendingPasteRequest] = []
    private var isPasteOperationInFlight = false

    /// Creates the floating Paste Stack panel controller.
    /// - Parameters:
    ///   - store: Persistent clipboard store backing the queue and settings.
    ///   - pasteService: Service responsible for writing to the pasteboard and simulating paste.
    ///   - externalAppTracker: Shared tracker resolving the last active external application for pasting.
    ///   - flushPasteboardPoll: Optional synchronous pasteboard poll callback invoked before stopping recording or pasting while recording.
    ///   - frameAutosaveName: `NSWindow` autosave identifier for persisting panel frame across launches; pass `nil` in tests.
    public init(
        store: ClipJetStore,
        pasteService: PasteService,
        externalAppTracker: ExternalAppTracker? = nil,
        flushPasteboardPoll: (() -> Void)? = nil,
        frameAutosaveName: String? = "ClipJetPasteStackPanel"
    ) {
        self.store = store
        self.pasteService = pasteService
        self.externalAppTracker = externalAppTracker ?? ExternalAppTracker()
        self.flushPasteboardPoll = flushPasteboardPoll
        self.frameAutosaveName = frameAutosaveName
        let initialSettings = store.settings()
        self.currentSettings = initialSettings
        self.lastObservedAlwaysPlainText = initialSettings.alwaysPastePlainText
        self.panel = StackFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 356, height: 420),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        super.init()
        configurePanel()
        configureUI()
        applySettings(currentSettings)
        reloadData()
    }

    // MARK: - Visibility & Window Lifecycle

    /// Returns `true` when the Paste Stack panel is visible and either matches `window` or contains `screenPoint`.
    /// Used by `ShelfPanelController` to exempt Paste Stack interactions from dismissing the Shelf.
    /// - Parameters:
    ///   - screenPoint: Click position in global Cocoa screen coordinates.
    ///   - window: Optional in-process target window from a local mouse event monitor.
    /// - Returns: `true` if the click belongs to the visible Paste Stack floating panel.
    public func ownsWindowOrContainsPoint(screenPoint: NSPoint, window: NSWindow?) -> Bool {
        guard panel.isVisible else { return false }
        if let window, window === panel { return true }
        return panel.frame.contains(screenPoint)
    }

    /// Toggles visibility of the Paste Stack panel without stealing focus from the target app.
    public func toggle() {
        panel.isVisible ? hide() : show()
    }

    /// Evaluates whether `frame` meets multi-screen visibility thresholds on at least one connected display:
    /// visible intersection >= `minIntersectionWidth x minIntersectionHeight` AND reachable top title bar strip.
    /// - Parameters:
    ///   - frame: Candidate panel frame in Cocoa global screen coordinates.
    ///   - visibleFrames: `NSScreen.visibleFrame` rectangles for all connected displays.
    ///   - minIntersectionWidth: Minimum visible width in points (default `80`).
    ///   - minIntersectionHeight: Minimum visible height in points (default `80`).
    ///   - titleBarHeight: Height of the top window title bar region to verify (default `28`).
    /// - Returns: `true` if the panel is sufficiently visible and draggable on at least one screen.
    static func isFrameVisible(
        _ frame: NSRect,
        onVisibleFrames visibleFrames: [NSRect],
        minIntersectionWidth: CGFloat = 80,
        minIntersectionHeight: CGFloat = 80,
        titleBarHeight: CGFloat = 28
    ) -> Bool {
        guard !visibleFrames.isEmpty, frame.width > 0, frame.height > 0 else { return false }
        let requiredW = min(minIntersectionWidth, frame.width)
        let requiredH = min(minIntersectionHeight, frame.height)
        let clampedTitleH = min(titleBarHeight, frame.height)
        let requiredTitleH = min(16, clampedTitleH)
        let titleBarRect = NSRect(x: frame.minX, y: frame.maxY - clampedTitleH, width: frame.width, height: clampedTitleH)

        return visibleFrames.contains { visibleFrame in
            let bodyOverlap = visibleFrame.intersection(frame)
            guard !bodyOverlap.isNull, !bodyOverlap.isEmpty,
                  bodyOverlap.width >= requiredW, bodyOverlap.height >= requiredH else {
                return false
            }
            let titleOverlap = visibleFrame.intersection(titleBarRect)
            return !titleOverlap.isNull && !titleOverlap.isEmpty
                && titleOverlap.width >= requiredW && titleOverlap.height >= requiredTitleH
        }
    }

    /// Resolves a guaranteed on-screen frame for displaying the Paste Stack panel, preserving a valid
    /// positioned frame or clamping/repositioning onto `preferredVisibleFrame` opposite `shelfEdge`.
    /// - Parameters:
    ///   - currentFrame: Current or persisted panel frame.
    ///   - hasBeenPositioned: Whether the panel already has a restored or previously placed position.
    ///   - visibleFrames: `visibleFrame` rectangles for all connected screens.
    ///   - preferredVisibleFrame: Target screen `visibleFrame` used for recovery.
    ///   - shelfEdge: Configured Shelf dock edge to avoid when repositioning.
    ///   - minSize: Minimum permitted panel width and height.
    /// - Returns: Safe screen-space frame satisfying minimum size and display bounds.
    static func resolvedFrameForDisplay(
        currentFrame: NSRect,
        hasBeenPositioned: Bool,
        visibleFrames: [NSRect],
        preferredVisibleFrame: NSRect?,
        shelfEdge: ShelfEdge,
        minSize: NSSize
    ) -> NSRect {
        let enforcedSize = NSSize(width: max(currentFrame.width, minSize.width), height: max(currentFrame.height, minSize.height))
        let candidate = NSRect(origin: currentFrame.origin, size: enforcedSize)
        if hasBeenPositioned && isFrameVisible(candidate, onVisibleFrames: visibleFrames) {
            return candidate
        }
        guard let targetVisible = preferredVisibleFrame ?? visibleFrames.first else { return candidate }
        let clampedW = min(enforcedSize.width, max(minSize.width, targetVisible.width - 24))
        let clampedH = min(enforcedSize.height, max(minSize.height, targetVisible.height - 24))
        // Anchor opposite the configured shelf edge so the floating stack stays clear of the Shelf strip.
        let preferredY = shelfEdge == .top ? (targetVisible.minY + 20) : (targetVisible.maxY - clampedH - 20)
        let clampedY = max(targetVisible.minY + 12, min(preferredY, targetVisible.maxY - clampedH - 12))
        let clampedX = max(targetVisible.minX + 12, targetVisible.maxX - clampedW - 20)
        return NSRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }

    /// Shows the floating Paste Stack panel without stealing key focus from the active target application.
    /// Validates visibility across connected screens on every show and recovers off-screen frames cleanly.
    public func show() {
        externalAppTracker.recordFrontmostIfExternal()
        currentSettings = store.settings()
        let screens = NSScreen.screens
        let mouseScreen = screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main ?? screens.first
        let targetFrame = Self.resolvedFrameForDisplay(
            currentFrame: panel.frame,
            hasBeenPositioned: panel.hasBeenPositioned,
            visibleFrames: screens.map(\.visibleFrame),
            preferredVisibleFrame: mouseScreen?.visibleFrame,
            shelfEdge: currentSettings.shelfEdge,
            minSize: panel.minSize
        )
        if targetFrame != panel.frame {
            panel.setFrame(targetFrame, display: false)
            savePanelFrameIfConfigured()
        }
        panel.hasBeenPositioned = true

        panel.orderFrontRegardless()
        lastRenderedSignature = nil
        reloadData()
        refreshWarningBanner(accessibilityPasteFailure: false)
    }

    /// Hides the floating Paste Stack panel and dismisses any preview opened from it.
    public func hide() {
        clearTransientStateOnDismiss()
        panel.orderOut(nil)
    }

    /// Cleans up selection, first responder, and Quick Look previews when closed via the window close button or `⌘W`.
    public func windowWillClose(_ notification: Notification) {
        clearTransientStateOnDismiss()
    }

    /// Persists panel coordinates whenever the user drags the floating Paste Stack window.
    public func windowDidMove(_ notification: Notification) { savePanelFrameIfConfigured() }

    /// Persists panel dimensions whenever the user resizes the floating Paste Stack window.
    public func windowDidResize(_ notification: Notification) { savePanelFrameIfConfigured() }

    private func clearTransientStateOnDismiss() {
        savePanelFrameIfConfigured()
        onRequestCloseQuickLook?()
        tableView.deselectAll(nil)
        panel.makeFirstResponder(nil)
    }

    /// Restores keyboard focus to the Paste Stack list after the user dismisses Quick Look.
    public func restoreKeyFocusAfterPreview() {
        guard panel.isVisible else { return }
        panel.makeKey()
        panel.makeFirstResponder(tableView)
    }

    /// Moves the Paste Stack selection by `delta` rows and returns the newly selected item for Quick Look stepping.
    /// - Parameter delta: Signed row step (`-1` for previous, `+1` for next).
    /// - Returns: The newly focused `ClipboardItem`, or `nil` when the stack is empty.
    public func stepSelectionForPreview(delta: Int) -> ClipboardItem? {
        guard !entries.isEmpty else { return nil }
        let current = tableView.selectedRow
        let target = current < 0 ? (delta >= 0 ? 0 : entries.count - 1) : min(max(current + delta, 0), entries.count - 1)
        selectRow(target, makeKey: false)
        return entries[target].item
    }

    /// Pastes a previewed item directly from Quick Look, matching the selected or first queued entry for `item`.
    /// - Parameters:
    ///   - item: Clipboard item active in Quick Look.
    ///   - plainTextOnly: Forces plain-text pasting when `true`.
    public func pasteItemFromPreview(_ item: ClipboardItem, plainTextOnly: Bool) {
        let selectedEntry: PasteStackEntry?
        if entries.indices.contains(tableView.selectedRow), entries[tableView.selectedRow].itemID == item.id {
            selectedEntry = entries[tableView.selectedRow]
        } else {
            selectedEntry = entries.first(where: { $0.itemID == item.id })
                ?? store.stackEntries().first(where: { $0.itemID == item.id })
        }
        guard let entry = selectedEntry else { return }
        enqueuePaste(.pasteEntry(entryID: entry.id, plainTextOverride: plainTextOnly ? true : nil, targetApp: nil))
    }

    // MARK: - Queue State & Settings

    /// Returns the current persisted Paste Stack count and recording state even while hidden.
    /// - Returns: Tuple `(count, isRecording)` reflecting queue depth and recording toggle.
    public func currentStackState() -> (count: Int, isRecording: Bool) {
        (count: store.stackEntries().count, isRecording: store.settings().stackCaptureEnabled)
    }

    /// Synchronizes queue state after external store mutations and emits `onStackStateChanged` even while hidden.
    public func notifyExternalStoreChange() {
        if panel.isVisible {
            reloadData()
        } else {
            currentSettings = store.settings()
            syncPlainCheckboxFromGlobalSettingIfChanged(currentSettings.alwaysPastePlainText)
            emitStackStateIfNeeded()
        }
    }

    /// Reloads queue entries in execution order and updates badges, buttons, empty state, and external observers.
    public func reloadData() {
        currentSettings = store.settings()
        syncPlainCheckboxFromGlobalSettingIfChanged(currentSettings.alwaysPastePlainText)
        guard panel.isVisible else {
            emitStackStateIfNeeded()
            return
        }

        let previousSelectedEntryID = entries.indices.contains(tableView.selectedRow) ? entries[tableView.selectedRow].id : nil
        let latest = store.stackEntries()
        entries = latest
        syncHeaderControls()
        refreshWarningBanner()

        let signature = RenderSignature.make(entries: latest, lifo: currentSettings.stackLIFO)
        if signature != lastRenderedSignature {
            lastRenderedSignature = signature
            tableReloadCount += 1
            tableView.reloadData()
            if let previousSelectedEntryID,
               let restoredRow = entries.firstIndex(where: { $0.id == previousSelectedEntryID }) {
                tableView.selectRowIndexes(IndexSet(integer: restoredRow), byExtendingSelection: false)
            }
        }

        let isEmpty = entries.isEmpty
        let hasMergeable = entries.contains { $0.item?.type != .image }
        emptyStateView.isHidden = !isEmpty
        pasteNextButton.isEnabled = !isEmpty
        pasteAllButton.isEnabled = !isEmpty && hasMergeable
        pasteAllButton.toolTip = (!isEmpty && !hasMergeable)
            ? L10n.text("Paste All merges text and file paths only (images cannot be combined)", zh: "全部粘贴仅合并文本与文件路径（纯图片无法合并）")
            : L10n.text("Combine and paste all text/file items in stack order", zh: "按当前队列顺序合并粘贴全部文本与文件条目")
        clearButton.isEnabled = !isEmpty
        countBadgeLabel.stringValue = "\(entries.count)"
        emitStackStateIfNeeded(count: entries.count)
    }

    /// Applies updated appearance, language, and stack behavior preferences to the panel.
    /// - Parameter settings: Latest persisted application settings.
    public func applySettings(_ settings: AppSettings) {
        currentSettings = settings
        syncPlainCheckboxFromGlobalSettingIfChanged(settings.alwaysPastePlainText)
        Theme.applyAppearance(settings.appearanceMode, to: panel)
        applyLocalization()
        syncHeaderControls()
        refreshWarningBanner()
        lastRenderedSignature = nil
        if panel.isVisible {
            reloadData()
        } else {
            emitStackStateIfNeeded()
        }
    }

    /// Toggles automatic Paste Stack recording mode cleanly across both the panel switch and menu bar controls.
    /// Flushes any unpolled clipboard change synchronously before transitioning ON -> OFF so recent `⌘C` items are never dropped.
    /// - Parameter enabled: Desired recording state (`true` to start recording, `false` to stop).
    public func setRecordingEnabled(_ enabled: Bool) {
        // Flush pasteboard poll while recording is still active in persisted settings so an unpolled copy enters the stack.
        if store.settings().stackCaptureEnabled && !enabled {
            flushPasteboardPoll?()
        }
        store.updateSettings { $0.stackCaptureEnabled = enabled }
        currentSettings = store.settings()
        syncHeaderControls()
        refreshWarningBanner()
        if panel.isVisible {
            lastRenderedSignature = nil
            reloadData()
        } else {
            emitStackStateIfNeeded()
        }
    }

    /// Resumes clipboard capture directly from the Paste Stack's paused-capture warning banner
    /// and synchronously notifies `onStackStateChanged` so the menu bar icon and Shelf badge refresh immediately.
    public func resumeCaptureFromBanner() {
        store.updateSettings { $0.capturePaused = false }
        currentSettings = store.settings()
        syncHeaderControls()
        refreshWarningBanner()
        emitStackStateIfNeeded(count: panel.isVisible ? entries.count : nil)
    }

    /// Returns the rendered snippet text for `row` by querying the table's cell view (used by live-edit tests).
    /// - Parameter row: Zero-based row index inside the currently loaded table.
    /// - Returns: Primary rendered snippet string, or `nil` when out of bounds.
    func renderedRowSnippet(at row: Int) -> String? {
        guard entries.indices.contains(row) else { return nil }
        return (tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? StackEntryCellView)?.snippetText
    }

    // MARK: - Keyboard Handling

    /// Maps a keyboard event's key code and modifiers into a semantic `StackKeyAction`.
    /// - Parameters:
    ///   - keyCode: macOS hardware virtual key code.
    ///   - modifierFlags: Event modifier flags.
    /// - Returns: Matched `StackKeyAction`, or `nil` if the key is unhandled.
    static func resolveKeyAction(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> StackKeyAction? {
        let mods = modifierFlags.intersection([.command, .shift, .option, .control])
        switch keyCode {
        case 126: return mods.isEmpty ? .moveSelection(delta: -1) : nil
        case 125: return mods.isEmpty ? .moveSelection(delta: 1) : nil
        case 51, 117: return mods.isEmpty ? .deleteSelected : nil
        case 36, 76:
            if mods.isEmpty { return .pasteSelectedOrNext(plainText: false) }
            if mods == .shift { return .pasteSelectedOrNext(plainText: true) }
            return nil
        case 49: return mods.isEmpty ? .quickLookSelected : nil
        case 53: return mods.isEmpty ? .escape : nil
        default: return nil
        }
    }

    /// Executes a resolved keyboard action against the Paste Stack list (selection, delete, paste, Quick Look, or escape).
    /// - Parameter action: Semantic keyboard action triggered while the panel holds key focus.
    func handleKeyAction(_ action: StackKeyAction) {
        switch action {
        case .moveSelection(let delta):
            guard !entries.isEmpty else { return }
            let current = tableView.selectedRow
            let nextRow = current < 0 ? (delta > 0 ? 0 : entries.count - 1) : min(max(current + delta, 0), entries.count - 1)
            selectRow(nextRow, makeKey: false)

        case .deleteSelected:
            let row = tableView.selectedRow
            guard entries.indices.contains(row) else { return }
            removeEntry(entryID: entries[row].id)
            if !entries.isEmpty {
                selectRow(min(row, entries.count - 1), makeKey: false)
            }

        case .pasteSelectedOrNext(let forcePlain):
            let row = tableView.selectedRow
            if entries.indices.contains(row) {
                enqueuePaste(.pasteEntry(entryID: entries[row].id, plainTextOverride: forcePlain ? true : nil, targetApp: nil))
            } else {
                pasteNext(plainText: forcePlain, targetApp: nil)
            }

        case .quickLookSelected:
            guard !entries.isEmpty else { return }
            let targetRow = entries.indices.contains(tableView.selectedRow) ? tableView.selectedRow : 0
            if tableView.selectedRow != targetRow { selectRow(targetRow, makeKey: false) }
            guard let item = entries[targetRow].item ?? store.item(id: entries[targetRow].itemID) else { return }
            onRequestQuickLook?(item)

        case .escape:
            if !tableView.selectedRowIndexes.isEmpty {
                tableView.deselectAll(nil)
                resignKeyFocusToExternalApp()
            } else {
                hide()
            }
        }
    }

    // MARK: - Serialized Paste Queue & Paste All

    /// Queues a serialized single-item paste for the next entry in the stack according to FIFO/LIFO order.
    /// Validates and writes to the pasteboard before removing the entry so failures never lose queued items.
    /// - Parameters:
    ///   - plainText: Forces plain-text pasting for this action when `true`.
    ///   - targetApp: Optional target application to receive the pasted content.
    public func pasteNext(plainText: Bool = false, targetApp: NSRunningApplication? = nil) {
        enqueuePaste(.pasteNext(plainText: plainText, targetApp: targetApp))
    }

    /// Combines all mergeable entries in execution order, pastes them, and removes only the merged entries.
    /// - Parameter targetApp: Optional explicit target application for pasting.
    public func pasteAll(targetApp: NSRunningApplication? = nil) {
        enqueuePaste(.pasteAll(targetApp: targetApp))
    }

    /// Exposes double-click row pasting cleanly for automated unit tests without synthesizing raw mouse clicks.
    /// - Parameters:
    ///   - row: Zero-based row index inside the currently loaded `entries`.
    ///   - targetApp: Optional explicit target application.
    func pasteEntryAtRow(_ row: Int, targetApp: NSRunningApplication? = nil) {
        guard entries.indices.contains(row) else { return }
        enqueuePaste(.pasteEntry(entryID: entries[row].id, plainTextOverride: nil, targetApp: targetApp))
    }

    /// Partitions ordered stack entries into mergeable text/file entries and skipped non-mergeable entries for Paste All.
    /// - Parameters:
    ///   - entries: Stack entries already ordered in active execution order.
    ///   - materialize: Loader converting an `itemID` to its hydrated `MaterializedPayload`.
    ///   - canMerge: Predicate deciding whether a payload can be combined into plain text.
    /// - Returns: A `PasteAllPlan` separating mergeable entries/payloads from skipped entries.
    static func makePasteAllPlan(
        entries: [PasteStackEntry],
        materialize: (Int64) -> MaterializedPayload?,
        canMerge: (MaterializedPayload) -> Bool
    ) -> PasteAllPlan {
        var mergeableEntries: [PasteStackEntry] = []
        var mergeablePayloads: [MaterializedPayload] = []
        var skippedEntries: [PasteStackEntry] = []
        mergeableEntries.reserveCapacity(entries.count)
        mergeablePayloads.reserveCapacity(entries.count)

        for entry in entries {
            guard let payload = materialize(entry.itemID), canMerge(payload) else {
                skippedEntries.append(entry)
                continue
            }
            mergeableEntries.append(entry)
            mergeablePayloads.append(payload)
        }
        return PasteAllPlan(mergeableEntries: mergeableEntries, mergeablePayloads: mergeablePayloads, skippedEntries: skippedEntries)
    }

    /// Determines whether merged Paste All entries should be removed from the Paste Stack after completion.
    /// Preserves all entries when Accessibility permission is missing, no target app exists, or the payload was empty.
    /// - Parameter outcome: Result returned by `PasteService.pasteCombined`.
    /// - Returns: `true` only when the combined payload pasted directly or intentionally copied in copy-only mode.
    static func shouldClearStackAfterPasteAll(outcome: PasteOutcome) -> Bool {
        outcome == .pastedDirectly || outcome == .copiedOnlyDisabled
    }

    /// Returns a clear localized explanation when a queued payload cannot be written to the pasteboard.
    /// - Parameter failure: Validation failure reason returned by `PasteService.validatePayload`.
    /// - Returns: User-facing error string explaining why the entry remained in the stack.
    static func validationFailureMessage(for failure: PayloadValidationFailure) -> String {
        switch failure {
        case .imageInPlainTextMode:
            return L10n.text("Skipped image in Plain Text mode (kept in stack)", zh: "纯文本模式无法粘贴图片（已保留在队列中）")
        case .missingBlob:
            return L10n.text("Item data file is missing (kept in stack)", zh: "条目内容文件缺失，无法粘贴（已保留在队列中）")
        case .missingFiles:
            return L10n.text("Original file no longer exists on disk (kept in stack)", zh: "原文件已从磁盘移除，无法粘贴（已保留在队列中）")
        case .emptyContent:
            return L10n.text("Item has no pasteable content (kept in stack)", zh: "该条目没有可粘贴的内容（已保留在队列中）")
        }
    }

    /// Formats the global HUD notification text for a single-item Paste Stack paste outcome.
    /// - Parameters:
    ///   - outcome: Result reported by `PasteService`.
    ///   - remainingCount: Number of entries remaining in the Paste Stack after the paste attempt.
    /// - Returns: Tuple `(message, style)` to display via `FloatingToastController`.
    static func hiddenPasteFeedback(for outcome: PasteOutcome, remainingCount: Int) -> (message: String, style: FloatingToastStyle)? {
        let remaining = max(0, remainingCount)
        switch outcome {
        case .pastedDirectly:
            let msg = remaining == 0
                ? L10n.text("Pasted · Stack complete", zh: "已粘贴 · 队列已全部完成")
                : L10n.text("Pasted · \(remaining) left in stack", zh: "已粘贴 · 队列剩余 \(remaining) 项")
            return (msg, .info)
        case .copiedOnlyDisabled:
            let msg = remaining == 0
                ? L10n.text("Copied · Stack complete", zh: "已复制 · 队列已全部完成")
                : L10n.text("Copied · \(remaining) left in stack", zh: "已复制 · 队列剩余 \(remaining) 项")
            return (msg, .info)
        case .copiedOnlyNoTargetApp:
            let msg = remaining == 0
                ? L10n.text("Copied — switch to target app and press ⌘V", zh: "已复制 — 请切到目标应用后手动按 ⌘V")
                : L10n.text("Copied (\(remaining) left) — switch to target app and press ⌘V", zh: "已复制（剩余 \(remaining) 项）— 请切到目标应用手动按 ⌘V")
            return (msg, .warning)
        case .copiedOnlyNoAccessibility:
            return (L10n.text("Copied — grant Accessibility for direct paste", zh: "已复制 — 请授予辅助功能权限以直接粘贴"), .warning)
        case .emptyPayload:
            return (validationFailureMessage(for: .emptyContent), .warning)
        }
    }

    /// Appends a paste request to the serial execution queue and starts draining immediately if idle.
    /// - Parameter request: Paste operation to execute once any in-flight operation settles.
    private func enqueuePaste(_ request: PendingPasteRequest) {
        pendingPasteQueue.append(request)
        drainNextPasteIfIdle()
    }

    /// Runs the next queued paste request strictly one-at-a-time after syncing settings and flushing any unpolled copy.
    private func drainNextPasteIfIdle() {
        guard !isPasteOperationInFlight, !pendingPasteQueue.isEmpty else { return }
        isPasteOperationInFlight = true
        let request = pendingPasteQueue.removeFirst()

        currentSettings = store.settings()
        syncPlainCheckboxFromGlobalSettingIfChanged(currentSettings.alwaysPastePlainText)
        if currentSettings.stackCaptureEnabled {
            // Poll synchronously while recording is active so a recent ⌘C enters the queue before paste overwrites it.
            flushPasteboardPoll?()
            currentSettings = store.settings()
        }

        switch request {
        case .pasteNext(let plainText, let targetApp):
            guard let peeked = store.peekNextStackEntry() else {
                refreshAfterQueueMutation()
                onHUDNotification?(L10n.text("Paste Stack is empty", zh: "粘贴队列为空"), .info)
                finishCurrentPaste(shouldSettle: false, cancelPendingBurst: true)
                return
            }
            guard let payload = peeked.payload else {
                refreshAfterQueueMutation()
                onHUDNotification?(Self.validationFailureMessage(for: .missingBlob), .warning)
                finishCurrentPaste(shouldSettle: false, cancelPendingBurst: true)
                return
            }
            performSinglePaste(
                entryID: peeked.entry.id,
                payload: payload,
                plainTextOnly: plainText || (plainCheckbox.state == .on),
                targetApp: targetApp,
                cancelBurstOnIncomplete: true
            )

        case .pasteEntry(let entryID, let plainTextOverride, let targetApp):
            guard let entry = store.stackEntries().first(where: { $0.id == entryID }) else {
                refreshAfterQueueMutation()
                finishCurrentPaste(shouldSettle: false, cancelPendingBurst: false)
                return
            }
            guard let payload = store.materialize(itemID: entry.itemID) else {
                onHUDNotification?(Self.validationFailureMessage(for: .missingBlob), .warning)
                finishCurrentPaste(shouldSettle: false, cancelPendingBurst: false)
                return
            }
            performSinglePaste(
                entryID: entry.id,
                payload: payload,
                plainTextOnly: (plainTextOverride ?? false) || (plainCheckbox.state == .on),
                targetApp: targetApp,
                cancelBurstOnIncomplete: false
            )

        case .pasteAll(let targetApp):
            performPasteAll(targetApp: targetApp)
        }
    }

    /// Completes the active paste operation, optionally dropping queued `pasteNext` bursts and applying settle delay.
    /// - Parameters:
    ///   - shouldSettle: When `true`, waits `postPasteSettleDelayMs` so the target app reads the pasteboard before the next write.
    ///   - cancelPendingBurst: When `true`, discards remaining queued `pasteNext` requests from rapid `⌘⌥V` bursts.
    private func finishCurrentPaste(shouldSettle: Bool, cancelPendingBurst: Bool) {
        if cancelPendingBurst {
            pendingPasteQueue.removeAll(where: \.cancelsPendingOnIncomplete)
        }
        guard shouldSettle && postPasteSettleDelayMs > 0 else {
            isPasteOperationInFlight = false
            drainNextPasteIfIdle()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(postPasteSettleDelayMs)) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPasteOperationInFlight = false
                self.drainNextPasteIfIdle()
            }
        }
    }

    /// Validates a payload, writes it to the pasteboard, removes the entry strictly after clipboard write succeeds,
    /// and dispatches synthetic `⌘V` while keeping the entry intact on any validation or write failure.
    private func performSinglePaste(
        entryID: Int64,
        payload: MaterializedPayload,
        plainTextOnly: Bool,
        targetApp: NSRunningApplication?,
        cancelBurstOnIncomplete: Bool
    ) {
        if case .failure(let failure) = pasteService.validatePayload(payload, plainTextOnly: plainTextOnly) {
            refreshAfterQueueMutation()
            onHUDNotification?(Self.validationFailureMessage(for: failure), .warning)
            finishCurrentPaste(shouldSettle: false, cancelPendingBurst: cancelBurstOnIncomplete)
            return
        }

        let resolvedTarget = resolveTargetApp(explicit: targetApp)
        let hadKeyFocus = relinquishKeyFocusBeforePaste()
        var committedPop = false

        pasteService.paste(
            payload,
            plainTextOnly: plainTextOnly,
            directPaste: currentSettings.directPasteEnabled,
            targetApp: resolvedTarget,
            playSound: currentSettings.soundEffectsEnabled,
            forceReactivateTarget: hadKeyFocus,
            onClipboardWritten: { [weak self] in
                guard let self else { return }
                committedPop = (try? self.store.removeStackEntry(entryID: entryID)) ?? false
                self.refreshAfterQueueMutation()
            },
            completion: { [weak self] outcome in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let remainingCount = self.store.stackEntries().count
                    if !committedPop && outcome == .emptyPayload {
                        self.onHUDNotification?(Self.validationFailureMessage(for: .emptyContent), .warning)
                        self.finishCurrentPaste(shouldSettle: false, cancelPendingBurst: cancelBurstOnIncomplete)
                        return
                    }
                    self.handleSinglePasteOutcome(outcome, remainingCount: remainingCount)
                    let didDirectPaste = (outcome == .pastedDirectly)
                    self.finishCurrentPaste(shouldSettle: didDirectPaste, cancelPendingBurst: cancelBurstOnIncomplete && !didDirectPaste)
                }
            }
        )
    }

    /// Combines all mergeable entries in active execution order, pastes them, and removes only the merged entries.
    private func performPasteAll(targetApp: NSRunningApplication?) {
        let orderedEntries = store.stackEntries()
        guard !orderedEntries.isEmpty else {
            refreshAfterQueueMutation()
            finishCurrentPaste(shouldSettle: false, cancelPendingBurst: false)
            return
        }

        let plan = Self.makePasteAllPlan(
            entries: orderedEntries,
            materialize: { [store] itemID in store.materialize(itemID: itemID) },
            canMerge: { [pasteService] payload in pasteService.canMergeIntoCombinedPlainText(payload) }
        )
        guard !plan.mergeablePayloads.isEmpty else {
            let allImages = orderedEntries.allSatisfy { $0.item?.type == .image }
            let message = allImages
                ? L10n.text("Paste All cannot combine images — paste them individually", zh: "全部粘贴无法合并纯图片，请逐项粘贴")
                : L10n.text("No mergeable text or existing files in stack", zh: "队列中没有可合并的文本或有效文件条目")
            onHUDNotification?(message, .warning)
            finishCurrentPaste(shouldSettle: false, cancelPendingBurst: false)
            return
        }

        let resolvedTarget = resolveTargetApp(explicit: targetApp)
        let hadKeyFocus = relinquishKeyFocusBeforePaste()
        let mergeableEntryIDs = plan.mergeableEntries.map(\.id)
        let mergedCount = mergeableEntryIDs.count
        let skippedCount = plan.skippedEntries.count
        let skippedAreImages = !plan.skippedEntries.isEmpty && plan.skippedEntries.allSatisfy { $0.item?.type == .image }

        pasteService.pasteCombined(
            plan.mergeablePayloads,
            separator: "\n",
            directPaste: currentSettings.directPasteEnabled,
            targetApp: resolvedTarget,
            playSound: currentSettings.soundEffectsEnabled,
            forceReactivateTarget: hadKeyFocus,
            completion: { [weak self] outcome in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if Self.shouldClearStackAfterPasteAll(outcome: outcome) {
                        _ = try? self.store.removeStackEntries(entryIDs: mergeableEntryIDs)
                        self.refreshAfterQueueMutation()
                        if skippedCount > 0 {
                            let message = skippedAreImages
                                ? L10n.text("Pasted \(mergedCount) items · \(skippedCount) image(s) kept in stack", zh: "已合并粘贴 \(mergedCount) 项 · 保留 \(skippedCount) 项图片在队列中")
                                : L10n.text("Pasted \(mergedCount) items · \(skippedCount) non-mergeable item(s) kept", zh: "已合并粘贴 \(mergedCount) 项 · 保留 \(skippedCount) 项不可合并条目")
                            self.onHUDNotification?(message, .info)
                        } else if outcome == .copiedOnlyDisabled && !self.panel.isVisible {
                            self.onHUDNotification?(L10n.text("Copied \(mergedCount) items combined", zh: "已合并复制 \(mergedCount) 项"), .info)
                        }
                        self.refreshWarningBanner(accessibilityPasteFailure: false)
                    } else {
                        self.handleSinglePasteOutcome(outcome, remainingCount: self.store.stackEntries().count)
                    }
                    self.finishCurrentPaste(shouldSettle: outcome == .pastedDirectly, cancelPendingBurst: false)
                }
            }
        )
    }

    /// Updates the persistent warning banner and dispatches unified global HUD notifications after a single-item paste.
    private func handleSinglePasteOutcome(_ outcome: PasteOutcome, remainingCount: Int) {
        switch outcome {
        case .copiedOnlyNoAccessibility:
            refreshWarningBanner(accessibilityPasteFailure: true)
            // Surface the global HUD/callback whenever the panel is hidden or capturePaused occupies the banner slot.
            if !panel.isVisible || activeWarningBannerMode != .accessibilityRequired(afterPasteFailure: true) {
                if let onAccessibilityRequired {
                    onAccessibilityRequired()
                } else if let feedback = Self.hiddenPasteFeedback(for: outcome, remainingCount: remainingCount) {
                    onHUDNotification?(feedback.message, feedback.style)
                }
            }
        case .copiedOnlyNoTargetApp, .emptyPayload:
            refreshWarningBanner(accessibilityPasteFailure: false)
            if let feedback = Self.hiddenPasteFeedback(for: outcome, remainingCount: remainingCount) {
                onHUDNotification?(feedback.message, feedback.style)
            }
        case .pastedDirectly, .copiedOnlyDisabled:
            refreshWarningBanner(accessibilityPasteFailure: false)
            if !panel.isVisible, let feedback = Self.hiddenPasteFeedback(for: outcome, remainingCount: remainingCount) {
                onHUDNotification?(feedback.message, feedback.style)
            }
        }
    }

    /// Synchronizes either the visible floating table view or hidden badge observers immediately after a stack mutation.
    private func refreshAfterQueueMutation() {
        if panel.isVisible {
            lastRenderedSignature = nil
            reloadData()
        } else {
            notifyExternalStoreChange()
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    /// Returns the number of queued Paste Stack entries.
    public func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    /// Supplies a pasteboard writer carrying the dragged entry ID for internal reordering.
    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard entries.indices.contains(row) else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(String(entries[row].id), forType: Self.rowPasteboardType)
        return pasteboardItem
    }

    /// Accepts internal row reordering (`.move`) as well as external Shelf card drops (`.copy`) at `.above` row gaps.
    public func tableView(
        _ tableView: NSTableView,
        validateDrop info: any NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        if info.draggingSource as? NSTableView === tableView {
            if dropOperation == .on { tableView.setDropRow(row, dropOperation: .above) }
            return .move
        }
        if !Self.extractDraggedItemIDs(from: info).isEmpty {
            let clampedRow = max(0, min(row, entries.count))
            if dropOperation == .on || clampedRow != row {
                tableView.setDropRow(clampedRow, dropOperation: .above)
            }
            return .copy
        }
        return []
    }

    /// Applies either an internal row reorder or an external Shelf card drop at `row` and persists the resulting order.
    public func tableView(
        _ tableView: NSTableView,
        acceptDrop info: any NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        if info.draggingSource as? NSTableView === tableView {
            let draggedIDs = (info.draggingPasteboard.pasteboardItems ?? []).compactMap {
                $0.string(forType: Self.rowPasteboardType).flatMap(Int64.init)
            }
            let draggedSet = Set(draggedIDs)
            let movingEntries = entries.filter { draggedSet.contains($0.id) }
            guard !movingEntries.isEmpty else { return false }

            let clampedRow = max(0, min(row, entries.count))
            // Offset target index by the count of moved rows originally above the drop line.
            let countAboveTarget = entries.prefix(clampedRow).filter { draggedSet.contains($0.id) }.count
            var reordered = entries.filter { !draggedSet.contains($0.id) }
            reordered.insert(contentsOf: movingEntries, at: max(0, min(clampedRow - countAboveTarget, reordered.count)))

            try? store.reorderStack(orderedEntryIDs: reordered.map(\.id))
            entries = reordered
            lastRenderedSignature = RenderSignature.make(entries: reordered, lifo: currentSettings.stackLIFO)
            tableReloadCount += 1
            tableView.reloadData()
            emitStackStateIfNeeded(count: entries.count)
            return true
        }

        let itemIDs = Self.extractDraggedItemIDs(from: info)
        guard !itemIDs.isEmpty else { return false }
        return acceptExternalItemDrop(itemIDs: itemIDs, atRow: row)
    }

    /// Builds or reuses the cell view representing a queued stack entry.
    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let cell = (tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? StackEntryCellView)
            ?? StackEntryCellView(identifier: Self.cellIdentifier)
        // Row 0 is always the next entry to paste regardless of FIFO or LIFO mode.
        cell.configure(entry: entries[row], displayIndex: row + 1, isNext: row == 0) { [weak self] entryID in
            self?.removeEntry(entryID: entryID)
        }
        return cell
    }

    /// Accepts externally dragged Shelf item IDs and inserts them at the specified execution-order row.
    /// - Parameters:
    ///   - itemIDs: Dragged ClipJet item row identifiers in source order.
    ///   - row: Target execution-order insertion index (`0` inserts at top/next, including empty queues).
    /// - Returns: `true` if items were persisted and inserted cleanly.
    @discardableResult
    func acceptExternalItemDrop(itemIDs: [Int64], atRow row: Int) -> Bool {
        setExternalDropHighlighted(false)
        let orderedItemIDs = ShelfPanelController.orderedItemIDsForStackEnqueue(itemIDs) { [store] in store.item(id: $0) }
        let existingEntryIDs = store.stackEntries().map(\.id)
        var pushedEntryIDs: [Int64] = []
        pushedEntryIDs.reserveCapacity(orderedItemIDs.count)

        do {
            for itemID in orderedItemIDs {
                pushedEntryIDs.append(try store.pushToStack(itemID: itemID).id)
            }
            guard !pushedEntryIDs.isEmpty else { return false }

            // In LIFO mode `reorderStack` expects execution order (newest first) and reverses on write.
            let insertedIDs = store.settings().stackLIFO ? Array(pushedEntryIDs.reversed()) : pushedEntryIDs
            var reorderedIDs = existingEntryIDs
            reorderedIDs.insert(contentsOf: insertedIDs, at: max(0, min(row, existingEntryIDs.count)))
            try store.reorderStack(orderedEntryIDs: reorderedIDs)
        } catch {
            refreshAfterQueueMutation()
            onHUDNotification?(L10n.text("Stack update failed: \(error.localizedDescription)", zh: "队列更新失败：\(error.localizedDescription)"), .warning)
            return false
        }

        lastRenderedSignature = nil
        reloadData()
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        let totalCount = panel.isVisible ? entries.count : store.stackEntries().count
        onHUDNotification?(ShelfPanelController.formatAddedToStackToast(addedCount: pushedEntryIDs.count, totalCount: totalCount), .info)
        return true
    }

    /// Extracts dragged ClipJet item IDs encoded under `CardView.itemIDsPasteboardType`.
    private static func extractDraggedItemIDs(from info: any NSDraggingInfo) -> [Int64] {
        (info.draggingPasteboard.pasteboardItems ?? []).flatMap { pbItem -> [Int64] in
            guard let raw = pbItem.string(forType: CardView.itemIDsPasteboardType) else { return [] }
            return raw.split(separator: ",").compactMap { Int64($0) }
        }
    }

    // MARK: - Actions, Focus Handoff & Warning Banner

    @objc private func handleOrderChanged(_ sender: NSSegmentedControl) {
        let lifo = (sender.selectedSegment == 1)
        store.updateSettings { $0.stackLIFO = lifo }
        currentSettings.stackLIFO = lifo
        lastRenderedSignature = nil
        reloadData()
    }

    @objc private func handlePasteNextClicked() { pasteNext(plainText: plainCheckbox.state == .on, targetApp: nil) }
    @objc private func handlePasteAllClicked() { pasteAll(targetApp: nil) }

    @objc private func handleRowDoubleClicked() {
        let row = tableView.clickedRow
        guard entries.indices.contains(row) else { return }
        enqueuePaste(.pasteEntry(entryID: entries[row].id, plainTextOverride: nil, targetApp: nil))
    }

    @objc private func handleContextPasteItem(_ sender: NSMenuItem) {
        guard let entryID = sender.representedObject as? Int64 else { return }
        enqueuePaste(.pasteEntry(entryID: entryID, plainTextOverride: nil, targetApp: nil))
    }

    @objc private func handleContextPastePlainItem(_ sender: NSMenuItem) {
        guard let entryID = sender.representedObject as? Int64 else { return }
        enqueuePaste(.pasteEntry(entryID: entryID, plainTextOverride: true, targetApp: nil))
    }

    @objc private func handleContextRemoveItem(_ sender: NSMenuItem) {
        guard let entryID = sender.representedObject as? Int64 else { return }
        removeEntry(entryID: entryID)
    }

    @objc private func handleOpenAccessibilityClicked() {
        _ = PasteService.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Prompts with a destructive confirmation alert before clearing a non-empty Paste Stack.
    @objc private func handleClearClicked() {
        guard !entries.isEmpty else { return }
        let count = entries.count
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.text("Clear Paste Stack?", zh: "确认清空粘贴队列？")
        alert.informativeText = L10n.text(
            "All \(count) queued \(count == 1 ? "item" : "items") will be removed from the Paste Stack. Original clipboard history items will not be deleted.",
            zh: "将清空粘贴队列中的全部 \(count) 个条目，不会删除剪贴板历史中的原始记录。"
        )
        let clearAction = alert.addButton(withTitle: L10n.text("Clear Stack", zh: "清空队列"))
        clearAction.hasDestructiveAction = true
        clearAction.keyEquivalent = "" // Prevent accidental Return confirmation.
        let cancelAction = alert.addButton(withTitle: L10n.text("Cancel", zh: "取消"))
        cancelAction.keyEquivalent = "\u{1b}"
        alert.window.level = NSWindow.Level(rawValue: Theme.toastWindowLevel.rawValue + 1)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try store.clearStack()
            reloadData()
        } catch {
            onHUDNotification?(L10n.text("Failed to clear stack: \(error.localizedDescription)", zh: "清空队列失败：\(error.localizedDescription)"), .warning)
        }
    }

    /// Builds the right-click context menu for a stack row.
    private func buildRowContextMenu(for row: Int) -> NSMenu? {
        guard entries.indices.contains(row) else { return nil }
        let entryID = entries[row].id
        let menu = NSMenu()
        func addMenuItem(_ title: String, action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = entryID
            menu.addItem(item)
        }
        addMenuItem(L10n.text("Paste This Item", zh: "粘贴此项"), action: #selector(handleContextPasteItem(_:)))
        addMenuItem(L10n.text("Paste as Plain Text", zh: "粘贴为纯文本"), action: #selector(handleContextPastePlainItem(_:)))
        menu.addItem(.separator())
        addMenuItem(L10n.text("Remove from Stack", zh: "从队列移除"), action: #selector(handleContextRemoveItem(_:)))
        return menu
    }

    private func removeEntry(entryID: Int64) {
        _ = try? store.removeStackEntry(entryID: entryID)
        reloadData()
    }

    /// Selects and scrolls to a valid row index, optionally promoting the panel to key window.
    private func selectRow(_ row: Int, makeKey: Bool) {
        guard entries.indices.contains(row) else { return }
        if makeKey && !panel.isKeyWindow { panel.makeKey() }
        if panel.isKeyWindow && panel.firstResponder !== tableView { panel.makeFirstResponder(tableView) }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    /// Forces WindowServer to surrender key focus from `panel` cleanly without flicker by cycling
    /// `orderOut` and non-activating `orderFrontRegardless` with `animationBehavior = .none`.
    /// - Parameter keepVisible: Re-displays the panel non-activating when `true` and previously visible.
    /// - Returns: `true` if `panel` held key focus immediately prior to release.
    @discardableResult
    func releasePanelKeyFocus(keepVisible: Bool) -> Bool {
        let wasVisible = panel.isVisible
        let hadKeyFocus = panel.isKeyWindow || (NSApp?.keyWindow === panel)
        tableView.deselectAll(nil)
        panel.makeFirstResponder(nil)
        guard hadKeyFocus else { return false }

        let previousBehavior = panel.animationBehavior
        panel.animationBehavior = .none
        panel.orderOut(nil)
        if keepVisible && wasVisible { panel.orderFrontRegardless() }
        panel.animationBehavior = previousBehavior
        return true
    }

    /// Notifies `onWillPaste` (to hide a visible Shelf) and truly surrenders WindowServer key focus before pasting.
    /// - Returns: `true` if the Paste Stack panel or another ClipJet window held key focus before handoff.
    @discardableResult
    func relinquishKeyFocusBeforePaste() -> Bool {
        onWillPaste?()
        let hadOtherKeyWindow = (NSApp?.keyWindow != nil && NSApp?.keyWindow !== panel)
        return releasePanelKeyFocus(keepVisible: true) || hadOtherKeyWindow
    }

    /// Surrenders key window focus back to the external app without hiding the floating panel.
    func resignKeyFocusToExternalApp() {
        let hadKeyFocus = releasePanelKeyFocus(keepVisible: true)
        if hadKeyFocus,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
           let target = resolveTargetApp(explicit: nil) {
            target.activate()
        }
    }

    /// Updates the single priority-ordered warning banner slot (`capturePaused` > `accessibilityRequired` > `hidden`).
    /// - Parameter accessibilityPasteFailure: Optional override updating whether direct paste just failed due to Accessibility.
    func refreshWarningBanner(accessibilityPasteFailure: Bool? = nil) {
        if let accessibilityPasteFailure {
            hasAccessibilityPasteFailure = accessibilityPasteFailure
        }
        if currentSettings.capturePaused {
            activeWarningBannerMode = .capturePaused
            warningBanner.isHidden = false
            warningBanner.configure(
                style: .yellowWarning,
                message: L10n.text(
                    "Clipboard capture is paused — automatic recording won't capture new copies.",
                    zh: "剪贴板监听已暂停，无法自动录制新复制内容。"
                ),
                actionTitle: L10n.text("Resume Now", zh: "立即恢复")
            )
            warningBanner.onAction = { [weak self] in self?.resumeCaptureFromBanner() }
        } else if hasAccessibilityPasteFailure || (currentSettings.directPasteEnabled && !PasteService.isAccessibilityTrusted(prompt: false)) {
            let afterFailure = hasAccessibilityPasteFailure
            activeWarningBannerMode = .accessibilityRequired(afterPasteFailure: afterFailure)
            warningBanner.isHidden = false
            let message = afterFailure
                ? L10n.text("⚠︎ Copied only — Click to grant Accessibility for direct paste", zh: "⚠︎ 仅复制 — 点此授予辅助功能权限以直接粘贴")
                : L10n.text("⚠︎ Accessibility permission needed for direct paste — Click to open Settings", zh: "⚠︎ 直接粘贴需先开启辅助功能权限（点此前往设置）")
            warningBanner.configure(style: .orangeWarning, message: message, actionTitle: nil)
            warningBanner.onAction = { [weak self] in self?.handleOpenAccessibilityClicked() }
        } else {
            activeWarningBannerMode = .hidden
            warningBanner.isHidden = true
            warningBanner.onAction = nil
        }
    }

    /// Resolves the external target application for direct pasting using the shared `ExternalAppTracker`.
    private func resolveTargetApp(explicit: NSRunningApplication?) -> NSRunningApplication? {
        if let targetAppResolverOverride { return targetAppResolverOverride(explicit) }
        return externalAppTracker.resolveTargetApp(explicit: explicit)
    }

    private func setExternalDropHighlighted(_ highlighted: Bool) {
        guard isExternalDropHighlighted != highlighted else { return }
        isExternalDropHighlighted = highlighted
        tableContainerView.layer?.borderWidth = highlighted ? 1.5 : 0
        tableContainerView.layer?.borderColor = highlighted ? NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor : nil
        tableContainerView.layer?.backgroundColor = highlighted ? NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor : NSColor.clear.cgColor
    }

    private func syncPlainCheckboxFromGlobalSettingIfChanged(_ globalAlwaysPlain: Bool) {
        guard globalAlwaysPlain != lastObservedAlwaysPlainText else { return }
        lastObservedAlwaysPlainText = globalAlwaysPlain
        plainCheckbox.state = globalAlwaysPlain ? .on : .off
    }

    private func emitStackStateIfNeeded(count: Int? = nil) {
        guard let onStackStateChanged else { return }
        let resolvedCount = count ?? store.stackEntries().count
        let isRecording = currentSettings.stackCaptureEnabled
        let isPaused = currentSettings.capturePaused
        if let last = lastNotifiedStackState,
           last.count == resolvedCount && last.isRecording == isRecording && last.isPaused == isPaused {
            return
        }
        lastNotifiedStackState = (count: resolvedCount, isRecording: isRecording, isPaused: isPaused)
        onStackStateChanged(resolvedCount, isRecording)
    }

    private func applyLocalization() {
        let title = L10n.text("Paste Stack", zh: "粘贴队列")
        panel.title = title
        titleLabel.stringValue = title
        orderSegmented.setLabel(L10n.text("FIFO (Oldest)", zh: "先复制先贴"), forSegment: 0)
        orderSegmented.setLabel(L10n.text("LIFO (Newest)", zh: "后复制先贴"), forSegment: 1)
        orderSegmented.setToolTip(L10n.text("FIFO — Paste oldest copied item first (top row is next)", zh: "先复制先贴（FIFO）— 列表顶部始终为下一项"), forSegment: 0)
        orderSegmented.setToolTip(L10n.text("LIFO — Paste newest copied item first (top row is next)", zh: "后复制先贴（LIFO）— 列表顶部始终为下一项"), forSegment: 1)
        emptyStateView.applyLocalization()
        plainCheckbox.title = L10n.text("Plain", zh: "纯文本")
        plainCheckbox.toolTip = L10n.text(
            "Paste stack items as plain text (defaults to Settings > Always Paste Plain Text; toggle here to override for this stack)",
            zh: "以纯文本粘贴队列条目（默认跟随「设置 > 始终粘贴为纯文本」，可在此临时覆盖）"
        )
        let shortcut = currentSettings.stackPasteNextHotkey.displayString
        pasteNextButton.title = shortcut.isEmpty
            ? L10n.text("Paste Next", zh: "粘贴下一项")
            : L10n.text("Paste Next (\(shortcut))", zh: "粘贴下一项 (\(shortcut))")
        pasteAllButton.title = L10n.text("Paste All", zh: "全部粘贴")
        clearButton.title = L10n.text("Clear", zh: "清空")
        refreshWarningBanner()
    }

    private func syncHeaderControls() {
        orderSegmented.selectedSegment = currentSettings.stackLIFO ? 1 : 0
        recordingPillView.update(
            isRecording: currentSettings.stackCaptureEnabled,
            isPaused: currentSettings.capturePaused
        )
    }

    private func savePanelFrameIfConfigured() {
        guard let frameAutosaveName, !frameAutosaveName.isEmpty else { return }
        panel.saveFrame(usingName: frameAutosaveName)
    }

    // MARK: - Setup

    private func configurePanel() {
        panel.title = "Paste Stack"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        // Disable show/hide transitions so cycling window order to release key focus never flickers.
        panel.animationBehavior = .none
        panel.level = Theme.auxiliaryPanelWindowLevel
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 320, height: 320)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.onEscapeKey = { [weak self] in self?.handleKeyAction(.escape) }

        if let frameAutosaveName, !frameAutosaveName.isEmpty {
            let restored = panel.setFrameUsingName(frameAutosaveName)
            panel.setFrameAutosaveName(frameAutosaveName)
            if restored {
                var restoredFrame = panel.frame
                restoredFrame.size = NSSize(
                    width: max(restoredFrame.width, panel.minSize.width),
                    height: max(restoredFrame.height, panel.minSize.height)
                )
                if restoredFrame != panel.frame { panel.setFrame(restoredFrame, display: false) }
                panel.hasBeenPositioned = true
            }
        }
    }

    private func configureUI() {
        let effectView = NSVisualEffectView()
        effectView.material = .sidebar
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.autoresizingMask = [.width, .height]
        panel.contentView = effectView

        // Header: title, queue count badge, recording pill, FIFO/LIFO toggle, and single priority warning banner
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .labelColor

        countBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        countBadgeLabel.textColor = .secondaryLabelColor
        countBadgeLabel.alignment = .center
        countBadgeLabel.translatesAutoresizingMaskIntoConstraints = false

        let badgeContainer = NSView()
        badgeContainer.wantsLayer = true
        badgeContainer.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        badgeContainer.layer?.cornerRadius = 9
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(countBadgeLabel)
        NSLayoutConstraint.activate([
            countBadgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 7),
            countBadgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -7),
            countBadgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 2),
            countBadgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -2)
        ])

        recordingPillView.translatesAutoresizingMaskIntoConstraints = false
        recordingPillView.onToggleRecording = { [weak self] enabled in
            self?.setRecordingEnabled(enabled)
        }

        let titleRow = NSStackView(views: [titleLabel, badgeContainer, NSView(), recordingPillView])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6

        orderSegmented.controlSize = .small
        orderSegmented.segmentStyle = .rounded
        orderSegmented.target = self
        orderSegmented.action = #selector(handleOrderChanged(_:))

        let controlsRow = NSStackView(views: [orderSegmented, NSView()])
        controlsRow.orientation = .horizontal
        controlsRow.alignment = .centerY
        controlsRow.spacing = 4

        warningBanner.translatesAutoresizingMaskIntoConstraints = false
        warningBanner.isHidden = true

        let headerStack = NSStackView(views: [titleRow, controlsRow, warningBanner])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        titleRow.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
        controlsRow.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
        warningBanner.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true

        // Reorderable queue table + drop-through empty state
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("StackColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 50
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleRowDoubleClicked)
        tableView.registerForDraggedTypes([Self.rowPasteboardType, CardView.itemIDsPasteboardType])
        tableView.draggingDestinationFeedbackStyle = .gap
        tableView.onContextMenuForRow = { [weak self] in self?.buildRowContextMenu(for: $0) }
        tableView.onKeyDown = { [weak self] event in
            guard let self, let action = Self.resolveKeyAction(keyCode: event.keyCode, modifierFlags: event.modifierFlags) else { return false }
            self.handleKeyAction(action)
            return true
        }
        tableView.onClickedEmptyArea = { [weak self] in self?.resignKeyFocusToExternalApp() }
        tableView.onExternalDropHighlightChanged = { [weak self] in self?.setExternalDropHighlighted($0) }

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        tableContainerView.wantsLayer = true
        tableContainerView.layer?.cornerRadius = 8
        tableContainerView.layer?.cornerCurve = .continuous
        tableContainerView.translatesAutoresizingMaskIntoConstraints = false
        tableContainerView.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: tableContainerView.topAnchor, constant: 2),
            scrollView.leadingAnchor.constraint(equalTo: tableContainerView.leadingAnchor, constant: 2),
            scrollView.trailingAnchor.constraint(equalTo: tableContainerView.trailingAnchor, constant: -2),
            scrollView.bottomAnchor.constraint(equalTo: tableContainerView.bottomAnchor, constant: -2)
        ])

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false

        // Footer controls (do not bind "\r" on pasteNextButton so Return acts on selected list rows)
        plainCheckbox.controlSize = .small
        plainCheckbox.font = .systemFont(ofSize: 11.5)
        plainCheckbox.state = currentSettings.alwaysPastePlainText ? .on : .off

        for (button, action) in [
            (pasteNextButton, #selector(handlePasteNextClicked)),
            (pasteAllButton, #selector(handlePasteAllClicked)),
            (clearButton, #selector(handleClearClicked))
        ] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.keyEquivalent = ""
            button.target = self
            button.action = action
        }

        let actionsRow = NSStackView(views: [pasteNextButton, pasteAllButton, NSView(), clearButton])
        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = 6

        let footerStack = NSStackView(views: [plainCheckbox, actionsRow])
        footerStack.orientation = .vertical
        footerStack.alignment = .leading
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        actionsRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true

        let topSeparator = makeSeparator()
        let bottomSeparator = makeSeparator()
        [headerStack, topSeparator, tableContainerView, emptyStateView, bottomSeparator, footerStack].forEach {
            effectView.addSubview($0)
        }

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 30),
            headerStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 14),
            headerStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -14),

            topSeparator.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 10),
            topSeparator.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),

            tableContainerView.topAnchor.constraint(equalTo: topSeparator.bottomAnchor, constant: 4),
            tableContainerView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 6),
            tableContainerView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -6),
            tableContainerView.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor, constant: -4),

            emptyStateView.centerXAnchor.constraint(equalTo: tableContainerView.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: tableContainerView.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: tableContainerView.leadingAnchor, constant: 20),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: tableContainerView.trailingAnchor, constant: -20),

            bottomSeparator.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            bottomSeparator.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            bottomSeparator.bottomAnchor.constraint(equalTo: footerStack.topAnchor, constant: -10),

            footerStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 14),
            footerStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -14),
            footerStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -12)
        ])
    }

    private func makeSeparator() -> NSBox {
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        return separator
    }
}
