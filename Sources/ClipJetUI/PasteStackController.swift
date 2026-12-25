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

/// Supported delimiter options when merging multiple entries via Paste All / Copy All.
enum PasteAllSeparator: String, CaseIterable, Sendable {
    case newline
    case tab
    case space
    case comma

    /// Actual separator string passed into `PasteService.pasteCombined(..., separator:)`.
    var value: String {
        switch self {
        case .newline: return "\n"
        case .tab: return "\t"
        case .space: return " "
        case .comma: return ", "
        }
    }

    /// Localized label shown in the dropdown menu, tooltips, and confirmation toast.
    var localizedTitle: String {
        switch self {
        case .newline: return L10n.text("Newline (\\n)", zh: "换行 (\\n)")
        case .tab: return L10n.text("Tab (\\t)", zh: "制表符 (Tab)")
        case .space: return L10n.text("Space", zh: "空格")
        case .comma: return L10n.text("Comma (, )", zh: "逗号 (, )")
        }
    }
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
/// miniature content-aware cards, drag-and-drop reordering and Shelf drops, serialized single-item
/// pasting, configurable Paste All separators, and non-modal clear with 5-second undo.
@MainActor
public final class PasteStackController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    /// Unified transient HUD notification channel routed to the global non-activating `FloatingToastController`.
    public var onHUDNotification: ((_ message: String, _ style: FloatingToastStyle) -> Void)?
    /// Interactive HUD notification channel supporting an action button and custom duration (e.g. 5s Undo Clear).
    public var onActionHUDNotification: ((_ message: String, _ style: FloatingToastStyle, _ actionTitle: String?, _ duration: TimeInterval?, _ onAction: (() -> Void)?) -> Void)?
    /// Invoked when direct paste falls back to clipboard-only due to missing Accessibility permission.
    public var onAccessibilityRequired: (() -> Void)?
    /// Invoked whenever queue depth, recording state, or capture pause changes so menu bar and Shelf stay in sync.
    public var onStackStateChanged: ((_ count: Int, _ isRecording: Bool) -> Void)?
    /// Invoked when the user presses Space or clicks Quick Look on a queued entry to inspect it.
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
    /// Auto-expiration duration (in seconds) for the in-memory Clear Undo snapshot.
    var undoWindowDuration: TimeInterval = 5.0
    /// Optional system-boundary override for `resolveTargetApp(explicit:)` used by headless tests.
    var targetAppResolverOverride: ((NSRunningApplication?) -> NSRunningApplication?)?
    /// Total number of full table reloads performed (exposed for reload-fingerprint tests).
    private(set) var tableReloadCount: Int = 0
    /// Current priority-resolved persistent warning banner mode (`capturePaused` > `accessibilityRequired` > `hidden`).
    private(set) var activeWarningBannerMode: StackWarningBannerMode = .hidden
    /// Currently active separator used for `Paste All` / `Copy All` combined pasting.
    private(set) var pasteAllSeparator: PasteAllSeparator = .newline
    /// Whether a valid Clear Undo snapshot is currently awaiting user undo or expiration.
    var hasActiveClearUndo: Bool { clearUndoSnapshot != nil }
    /// Active visual emphasis state rendered on the header recording indicator pill.
    var recordingVisualState: RecordingIndicatorPillView.VisualState { recordingPillView.visualState }
    /// Localized tooltip currently configured on the Plain Text checkbox.
    var plainTextToolTip: String? { plainCheckbox.toolTip }
    /// Single persistent warning banner view (exposed internally for 320pt/500pt Auto Layout wrapping tests).
    var warningBannerView: StackBannerView { warningBanner }
    /// Compact order toggle pill button (exposed internally for unit tests).
    var orderToggleButtonForTesting: OrderTogglePillButton { orderToggleButton }
    /// Actionable empty-state view (exposed internally for hit-test passthrough tests).
    var emptyStateViewForTesting: PassthroughStackView { emptyStateView }
    /// Primary footer CTA button (exposed internally for direct-paste vs copy-only caption tests).
    var pasteNextButtonForTesting: StackPrimaryCTAButton { pasteNextButton }
    /// Secondary Paste All split button (exposed internally for caption and separator tests).
    var pasteAllSplitViewForTesting: StackPasteAllSplitView { pasteAllSplitView }
    /// Inline copy-only indicator shown beside the header count when `directPasteEnabled == false`.
    var isCopyOnlyBadgeVisible: Bool { !copyOnlyLabel.isHidden }
    /// Exposed header close button for vertical-alignment verification in tests.
    var closeButtonForTesting: NSButton { closeDotButton }
    /// Exposed 40pt header bar container for layout geometry tests.
    var headerContainerForTesting: NSView { headerContainer }
    /// Exposed 40pt footer bar container for 320pt width-fit tests.
    var footerContainerForTesting: NSView { footerContainer }
    /// Exposed recording ghost pill view for accessibility action tests.
    var recordingPillViewForTesting: RecordingIndicatorPillView { recordingPillView }
    /// Exposed queue table view for `.plain` style verification tests.
    var tableViewForTesting: NSTableView { tableView }

    private static let rowPasteboardType = NSPasteboard.PasteboardType.string
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("PasteStackEntryCell")

    /// In-memory snapshot storing exact execution-order item IDs immediately before a non-modal clear.
    private struct ClearUndoSnapshot: Equatable {
        let generation: UInt64
        let itemIDs: [Int64]
        let count: Int
    }

    /// Per-row visual fingerprint detecting edits (text, title, type, thumbnail, color, files, timestamp).
    private struct EntryRenderFingerprint: Equatable {
        let entryID: Int64
        let itemID: Int64
        let title: String?
        let preview: String?
        let type: ClipboardItemType?
        let lastCopiedAt: Date?
        let sourceAppName: String?
        let thumbnailHash: String?
        let colorHex: String?
        let filePaths: [String]?

        init(entry: PasteStackEntry) {
            self.entryID = entry.id
            self.itemID = entry.itemID
            self.title = entry.item?.title
            self.preview = entry.item?.preview
            self.type = entry.item?.type
            self.lastCopiedAt = entry.item?.lastCopiedAt
            self.sourceAppName = entry.item?.sourceAppName
            self.thumbnailHash = entry.item?.thumbnailHash
            self.colorHex = entry.item?.colorHex
            self.filePaths = entry.item?.filePaths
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
    private let thumbCache: ImageThumbCache?
    private let frameAutosaveName: String?
    private let panel: StackFloatingPanel
    private let backgroundView = StackPanelBackgroundView()

    private let headerContainer = NSView()
    private let headerRow = NSStackView()
    private let closeDotButton = StackCloseDotButton()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countBadgeLabel = NSTextField(labelWithString: "0")
    private let copyOnlyLabel = NSTextField(labelWithString: "")
    private let recordingPillView = RecordingIndicatorPillView()
    private let orderToggleButton = OrderTogglePillButton()
    private let warningBanner = StackBannerView(frame: .zero)
    private let tableContainerView = NSView()
    private let externalDropBox = DashedRoundedBoxView()
    private let externalDropBadge = NSView()
    private let externalDropLabel = NSTextField(labelWithString: "")
    private let tableView = StackTableView()
    private let emptyStateView = PassthroughStackView()
    private let plainCheckbox = StackPlainToggleButton()
    private let clearButton = StackClearButton()
    private let pasteNextButton = StackPrimaryCTAButton()
    private let footerDividerLine = NSView()
    private let pasteAllSplitView = StackPasteAllSplitView()
    private let footerContainer = NSView()

    private var entries: [PasteStackEntry] = []
    private var currentSettings: AppSettings
    private var lastObservedAlwaysPlainText: Bool
    private var lastRenderedSignature: RenderSignature?
    private var lastNotifiedStackState: (count: Int, isRecording: Bool, isPaused: Bool)?
    private var hasAccessibilityPasteFailure = false
    private var isExternalDropHighlighted = false
    private var proposedExternalInsertRow: Int?
    private var pendingPasteQueue: [PendingPasteRequest] = []
    private var isPasteOperationInFlight = false
    private var clearUndoSnapshot: ClearUndoSnapshot?
    private var clearUndoWorkItem: DispatchWorkItem?
    private var clearUndoGeneration: UInt64 = 0

    /// Creates the floating Paste Stack panel controller.
    /// - Parameters:
    ///   - store: Persistent clipboard store backing the queue and settings.
    ///   - pasteService: Service responsible for writing to the pasteboard and simulating paste.
    ///   - externalAppTracker: Shared tracker resolving the last active external application for pasting.
    ///   - flushPasteboardPoll: Optional synchronous pasteboard poll callback invoked before stopping recording or pasting while recording.
    ///   - frameAutosaveName: `NSWindow` autosave identifier for persisting panel frame across launches; pass `nil` in tests.
    ///   - thumbCache: Optional shared `ImageThumbCache` used to render `.image` thumbnails in queue rows.
    public init(
        store: ClipJetStore,
        pasteService: PasteService,
        externalAppTracker: ExternalAppTracker? = nil,
        flushPasteboardPoll: (() -> Void)? = nil,
        frameAutosaveName: String? = "ClipJetPasteStackPanel",
        thumbCache: ImageThumbCache? = nil
    ) {
        self.store = store
        self.pasteService = pasteService
        self.externalAppTracker = externalAppTracker ?? ExternalAppTracker()
        self.flushPasteboardPoll = flushPasteboardPoll
        self.frameAutosaveName = frameAutosaveName
        self.thumbCache = thumbCache
        let initialSettings = store.settings()
        self.currentSettings = initialSettings
        self.lastObservedAlwaysPlainText = initialSettings.alwaysPastePlainText
        self.panel = StackFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 448),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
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
        backgroundView.layoutSubtreeIfNeeded()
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
        setExternalDropHighlighted(false, insertRow: nil)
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
        let latestCount = store.stackEntries().count
        if latestCount > 0 {
            invalidateClearUndo()
        }
        if panel.isVisible {
            reloadData()
        } else {
            currentSettings = store.settings()
            syncPlainCheckboxFromGlobalSettingIfChanged(currentSettings.alwaysPastePlainText)
            emitStackStateIfNeeded(count: latestCount)
        }
    }

    /// Reloads queue entries in execution order and updates badges, buttons, empty state, and external observers.
    public func reloadData() {
        currentSettings = store.settings()
        syncPlainCheckboxFromGlobalSettingIfChanged(currentSettings.alwaysPastePlainText)
        let latest = store.stackEntries()
        if !latest.isEmpty {
            invalidateClearUndo()
        }
        guard panel.isVisible else {
            emitStackStateIfNeeded(count: latest.count)
            return
        }

        let previousEntries = entries
        let previousSelectedEntryID = entries.indices.contains(tableView.selectedRow) ? entries[tableView.selectedRow].id : nil
        entries = latest
        syncHeaderControls()
        syncFooterControls()
        refreshWarningBanner()

        let signature = RenderSignature.make(entries: latest, lifo: currentSettings.stackLIFO)
        if signature != lastRenderedSignature {
            let canAnimateSingleRemoval = !currentSettings.instantShowNoAnimation
                && animateSingleRowRemovalIfEligible(previous: previousEntries, latest: latest, previousSelectedID: previousSelectedEntryID)
            lastRenderedSignature = signature
            if !canAnimateSingleRemoval {
                tableReloadCount += 1
                tableView.reloadData()
                if let previousSelectedEntryID,
                   let restoredRow = entries.firstIndex(where: { $0.id == previousSelectedEntryID }) {
                    tableView.selectRowIndexes(IndexSet(integer: restoredRow), byExtendingSelection: false)
                }
            }
        }

        updateCountBadgeAppearance()
        emptyStateView.applyLocalization(isRecording: currentSettings.stackCaptureEnabled)
        emptyStateView.isHidden = !entries.isEmpty
        emitStackStateIfNeeded(count: entries.count)
    }

    /// Applies updated appearance, language, and stack behavior preferences to the panel.
    /// - Parameter settings: Latest persisted application settings.
    public func applySettings(_ settings: AppSettings) {
        currentSettings = settings
        syncPlainCheckboxFromGlobalSettingIfChanged(settings.alwaysPastePlainText)
        Theme.applyAppearance(settings.appearanceMode, to: panel)
        backgroundView.updateAppearance()
        applyLocalization()
        syncHeaderControls()
        syncFooterControls()
        refreshWarningBanner()
        lastRenderedSignature = nil
        if panel.isVisible {
            reloadData()
        } else {
            emitStackStateIfNeeded()
        }
    }

    /// Toggles automatic Paste Stack recording mode cleanly across both the panel pill and menu bar controls.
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

    /// Updates the delimiter used when `Paste All` / `Copy All` merges multiple queue entries.
    /// - Parameter separator: Selected join delimiter.
    func setPasteAllSeparator(_ separator: PasteAllSeparator) {
        pasteAllSeparator = separator
        syncFooterControls()
        let verb = currentSettings.directPasteEnabled
            ? L10n.text("Paste All", zh: "全部粘贴")
            : L10n.text("Copy All", zh: "全部复制")
        onHUDNotification?(
            L10n.text("\(verb) separator: \(separator.localizedTitle)", zh: "\(verb)分隔符已切换为：\(separator.localizedTitle)"),
            .info
        )
    }

    /// Clears the entire queue immediately without presenting a modal `NSAlert`, snapshots the
    /// execution-order `[itemID]` list in memory, and posts a 5-second Undo HUD toast.
    func clearStackWithUndo() {
        let currentEntries = store.stackEntries()
        guard !currentEntries.isEmpty else { return }

        let snapshotIDs = currentEntries.map(\.itemID)
        let snapshotCount = snapshotIDs.count

        do {
            try store.clearStack()
        } catch {
            onHUDNotification?(L10n.text("Failed to clear stack: \(error.localizedDescription)", zh: "清空队列失败：\(error.localizedDescription)"), .warning)
            return
        }

        // Start a fresh undo generation only after the clear succeeds so earlier snapshots never leak.
        clearUndoWorkItem?.cancel()
        clearUndoGeneration &+= 1
        let expectedGen = clearUndoGeneration
        clearUndoSnapshot = ClearUndoSnapshot(generation: expectedGen, itemIDs: snapshotIDs, count: snapshotCount)

        let expireWork = DispatchWorkItem { [weak self] in
            guard let self, self.clearUndoGeneration == expectedGen else { return }
            self.clearUndoSnapshot = nil
            self.clearUndoWorkItem = nil
        }
        clearUndoWorkItem = expireWork
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, undoWindowDuration), execute: expireWork)

        lastRenderedSignature = nil
        reloadData()

        let message = L10n.text(
            "Cleared \(snapshotCount) \(snapshotCount == 1 ? "item" : "items")",
            zh: "已清空 \(snapshotCount) 项"
        )
        let undoLabel = L10n.text("Undo", zh: "撤销")
        if let onActionHUDNotification {
            onActionHUDNotification(message, .info, undoLabel, undoWindowDuration) { [weak self] in
                self?.undoClearStack()
            }
        } else {
            onHUDNotification?(message, .info)
        }
    }

    /// Restores the queue from the active in-memory Clear Undo snapshot in exact original execution order.
    /// Does nothing when expired, already undone, or invalidated by subsequent queue mutations.
    func undoClearStack() {
        guard let snapshot = clearUndoSnapshot else { return }
        invalidateClearUndo()

        // Never overwrite items queued after the clear occurred.
        guard store.stackEntries().isEmpty else {
            onHUDNotification?(L10n.text("Cannot undo: Paste Stack was already modified", zh: "队列已有新变更，无法撤销清空"), .warning)
            return
        }

        var restoredEntryIDs: [Int64] = []
        restoredEntryIDs.reserveCapacity(snapshot.itemIDs.count)
        do {
            for itemID in snapshot.itemIDs {
                // Skip items deleted permanently from history during the 5-second undo window.
                guard store.item(id: itemID) != nil else { continue }
                restoredEntryIDs.append(try store.pushToStack(itemID: itemID).id)
            }
            if !restoredEntryIDs.isEmpty {
                // `reorderStack` accepts execution order (Row 0 = next) and reverses internally in LIFO mode.
                try store.reorderStack(orderedEntryIDs: restoredEntryIDs)
            }
        } catch {
            onHUDNotification?(L10n.text("Failed to restore stack: \(error.localizedDescription)", zh: "恢复队列失败：\(error.localizedDescription)"), .warning)
            return
        }

        lastRenderedSignature = nil
        reloadData()
        if restoredEntryIDs.isEmpty {
            onHUDNotification?(L10n.text("Original items were deleted and could not be restored", zh: "原条目已被删除，无法恢复"), .warning)
        } else if restoredEntryIDs.count < snapshot.count {
            onHUDNotification?(
                L10n.text("Restored \(restoredEntryIDs.count) of \(snapshot.count) items", zh: "已恢复 \(restoredEntryIDs.count)/\(snapshot.count) 项（部分原条目已删除）"),
                .info
            )
        } else {
            onHUDNotification?(L10n.text("Restored Paste Stack order", zh: "已恢复原粘贴队列顺序"), .info)
        }
    }

    /// Moves an existing queued entry directly to Row 0 (next to paste) in either FIFO or LIFO mode.
    /// - Parameter entryID: Unique `paste_stack.id` identifier to promote.
    /// - Returns: `true` if the entry was found and promoted to the top.
    @discardableResult
    func moveEntryToTop(entryID: Int64) -> Bool {
        let ordered = store.stackEntries()
        guard let idx = ordered.firstIndex(where: { $0.id == entryID }), idx > 0 else { return false }
        var reordered = ordered.map(\.id)
        let movedID = reordered.remove(at: idx)
        reordered.insert(movedID, at: 0)
        invalidateClearUndo()
        do {
            try store.reorderStack(orderedEntryIDs: reordered)
        } catch {
            onHUDNotification?(L10n.text("Stack update failed: \(error.localizedDescription)", zh: "队列更新失败：\(error.localizedDescription)"), .warning)
            return false
        }
        lastRenderedSignature = nil
        reloadData()
        if panel.isVisible {
            selectRow(0, makeKey: false)
        }
        onHUDNotification?(L10n.text("Moved to top as next item", zh: "已移至队首（下一次优先粘贴）"), .info)
        return true
    }

    /// Returns the rendered cell view at `row` for automated layout/content-type tests.
    /// - Parameter row: Zero-based row index inside the currently loaded table.
    /// - Returns: Configured `StackEntryCellView`, or `nil` when out of bounds.
    func renderedCellView(at row: Int) -> StackEntryCellView? {
        guard entries.indices.contains(row) else { return nil }
        return tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? StackEntryCellView
    }

    /// Returns the rendered snippet text for `row` by querying the table's cell view (used by live-edit tests).
    /// - Parameter row: Zero-based row index inside the currently loaded table.
    /// - Returns: Primary rendered snippet string, or `nil` when out of bounds.
    func renderedRowSnippet(at row: Int) -> String? {
        renderedCellView(at: row)?.snippetText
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

    /// Combines all mergeable entries in execution order using the selected separator, pastes them,
    /// and removes only the merged entries.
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

    private func enqueuePaste(_ request: PendingPasteRequest) {
        pendingPasteQueue.append(request)
        drainNextPasteIfIdle()
    }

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
                self.invalidateClearUndo()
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
        let activeSeparator = pasteAllSeparator

        pasteService.pasteCombined(
            plan.mergeablePayloads,
            separator: activeSeparator.value,
            directPaste: currentSettings.directPasteEnabled,
            targetApp: resolvedTarget,
            playSound: currentSettings.soundEffectsEnabled,
            forceReactivateTarget: hadKeyFocus,
            completion: { [weak self] outcome in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if Self.shouldClearStackAfterPasteAll(outcome: outcome) {
                        self.invalidateClearUndo()
                        _ = try? self.store.removeStackEntries(entryIDs: mergeableEntryIDs)
                        self.refreshAfterQueueMutation()
                        if skippedCount > 0 {
                            let message = skippedAreImages
                                ? L10n.text(
                                    "Pasted \(mergedCount) items (\(activeSeparator.localizedTitle)) · \(skippedCount) image(s) kept",
                                    zh: "已合并粘贴 \(mergedCount) 项（\(activeSeparator.localizedTitle)）· 保留 \(skippedCount) 项图片"
                                )
                                : L10n.text(
                                    "Pasted \(mergedCount) items · \(skippedCount) non-mergeable item(s) kept",
                                    zh: "已合并粘贴 \(mergedCount) 项 · 保留 \(skippedCount) 项不可合并条目"
                                )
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

    private func handleSinglePasteOutcome(_ outcome: PasteOutcome, remainingCount: Int) {
        switch outcome {
        case .copiedOnlyNoAccessibility:
            refreshWarningBanner(accessibilityPasteFailure: true)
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

    /// Supplies a custom row view suppressing AppKit's opaque blue highlight bar so card focus rings render cleanly.
    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        StackTableRowView()
    }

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
            setExternalDropHighlighted(true, insertRow: clampedRow)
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

            invalidateClearUndo()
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

    /// Builds or reuses the miniature card cell representing a queued stack entry.
    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let cell = (tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? StackEntryCellView)
            ?? StackEntryCellView(identifier: Self.cellIdentifier)
        // Row 0 is always the next entry to paste regardless of FIFO or LIFO mode.
        cell.configure(
            entry: entries[row],
            displayIndex: row + 1,
            isNext: row == 0,
            isSelected: tableView.selectedRowIndexes.contains(row),
            thumbCache: thumbCache,
            instantNoAnimation: currentSettings.instantShowNoAnimation,
            onMoveToTop: { [weak self] entryID in
                self?.moveEntryToTop(entryID: entryID)
            },
            onQuickLook: { [weak self] entryID in
                self?.openQuickLook(forEntryID: entryID)
            },
            onRemove: { [weak self] entryID in
                self?.removeEntry(entryID: entryID)
            }
        )
        return cell
    }

    /// Accepts externally dragged Shelf item IDs and inserts them at the specified execution-order row.
    /// - Parameters:
    ///   - itemIDs: Dragged ClipJet item row identifiers in source order.
    ///   - row: Target execution-order insertion index (`0` inserts at top/next, including empty queues).
    /// - Returns: `true` if items were persisted and inserted cleanly.
    @discardableResult
    func acceptExternalItemDrop(itemIDs: [Int64], atRow row: Int) -> Bool {
        setExternalDropHighlighted(false, insertRow: nil)
        invalidateClearUndo()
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

    private static func extractDraggedItemIDs(from info: any NSDraggingInfo) -> [Int64] {
        (info.draggingPasteboard.pasteboardItems ?? []).flatMap { pbItem -> [Int64] in
            guard let raw = pbItem.string(forType: CardView.itemIDsPasteboardType) else { return [] }
            return raw.split(separator: ",").compactMap { Int64($0) }
        }
    }

    // MARK: - Actions, Menus & Focus Handoff

    @objc private func handleCloseDotClicked() {
        panel.performClose(nil)
    }

    @objc private func handleOrderToggleClicked() {
        let lifo = !currentSettings.stackLIFO
        store.updateSettings { $0.stackLIFO = lifo }
        currentSettings.stackLIFO = lifo
        syncHeaderControls()
        lastRenderedSignature = nil
        reloadData()
        onHUDNotification?(
            lifo
                ? L10n.text("Order: LIFO (Newest first — top row is next)", zh: "已切换：后复制先贴（LIFO）— 顶部为下一项")
                : L10n.text("Order: FIFO (Oldest first — top row is next)", zh: "已切换：先复制先贴（FIFO）— 顶部为下一项"),
            .info
        )
    }

    @objc private func handlePasteNextClicked() {
        pasteNext(plainText: plainCheckbox.state == .on, targetApp: nil)
    }

    @objc private func handleClearClicked() {
        clearStackWithUndo()
    }

    @objc private func handleSelectSeparator(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let sep = PasteAllSeparator(rawValue: raw) else { return }
        setPasteAllSeparator(sep)
    }

    @objc private func handleRowDoubleClicked() {
        let row = tableView.clickedRow
        guard entries.indices.contains(row) else { return }
        enqueuePaste(.pasteEntry(entryID: entries[row].id, plainTextOverride: nil, targetApp: nil))
    }

    @objc private func handleContextMoveToTop(_ sender: NSMenuItem) {
        guard let entryID = sender.representedObject as? Int64 else { return }
        moveEntryToTop(entryID: entryID)
    }

    @objc private func handleContextQuickLook(_ sender: NSMenuItem) {
        guard let entryID = sender.representedObject as? Int64 else { return }
        openQuickLook(forEntryID: entryID)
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

    private func buildSeparatorMenu() -> NSMenu {
        let menu = NSMenu()
        let header = NSMenuItem(title: L10n.text("Join Separator", zh: "合并分隔符"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        for sep in PasteAllSeparator.allCases {
            let item = NSMenuItem(title: sep.localizedTitle, action: #selector(handleSelectSeparator(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = sep.rawValue
            item.state = (sep == pasteAllSeparator) ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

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
        if row > 0 {
            addMenuItem(L10n.text("Move to Top (Set as Next)", zh: "移至队首（设为下一项）"), action: #selector(handleContextMoveToTop(_:)))
        }
        addMenuItem(L10n.text("Quick Look (Space)", zh: "快速预览 (Space)"), action: #selector(handleContextQuickLook(_:)))
        menu.addItem(.separator())
        addMenuItem(L10n.text("Remove from Stack", zh: "从队列移除"), action: #selector(handleContextRemoveItem(_:)))
        return menu
    }

    private func openQuickLook(forEntryID entryID: Int64) {
        guard let row = entries.firstIndex(where: { $0.id == entryID }) else { return }
        if tableView.selectedRow != row {
            selectRow(row, makeKey: false)
        }
        guard let item = entries[row].item ?? store.item(id: entries[row].itemID) else { return }
        onRequestQuickLook?(item)
    }

    private func removeEntry(entryID: Int64) {
        invalidateClearUndo()
        _ = try? store.removeStackEntry(entryID: entryID)
        reloadData()
    }

    private func invalidateClearUndo() {
        clearUndoWorkItem?.cancel()
        clearUndoWorkItem = nil
        clearUndoSnapshot = nil
        clearUndoGeneration &+= 1
    }

    /// Runs a smooth fade/slide-up removal animation when exactly one entry exited the queue and ordering is otherwise intact.
    private func animateSingleRowRemovalIfEligible(
        previous: [PasteStackEntry],
        latest: [PasteStackEntry],
        previousSelectedID: Int64?
    ) -> Bool {
        guard previous.count == latest.count + 1, tableView.numberOfRows == previous.count else { return false }
        let latestIDs = Set(latest.map(\.id))
        guard let removedIndex = previous.firstIndex(where: { !latestIDs.contains($0.id) }) else { return false }
        var remaining = previous
        remaining.remove(at: removedIndex)
        guard remaining.map(\.id) == latest.map(\.id) else { return false }
        // Only animate when remaining rows keep identical visual fingerprints (no simultaneous content edits).
        guard RenderSignature.make(entries: remaining, lifo: currentSettings.stackLIFO)
            == RenderSignature.make(entries: latest, lifo: currentSettings.stackLIFO) else {
            return false
        }

        tableReloadCount += 1
        tableView.beginUpdates()
        tableView.removeRows(at: IndexSet(integer: removedIndex), withAnimation: [.effectFade, .slideUp])
        tableView.endUpdates()

        if !latest.isEmpty {
            let affectedStart = min(removedIndex, latest.count - 1)
            let refreshRows = IndexSet(integersIn: affectedStart..<latest.count)
            tableView.reloadData(forRowIndexes: refreshRows, columnIndexes: IndexSet(integer: 0))
            if let previousSelectedID,
               let restoredRow = latest.firstIndex(where: { $0.id == previousSelectedID }) {
                tableView.selectRowIndexes(IndexSet(integer: restoredRow), byExtendingSelection: false)
            }
        }
        return true
    }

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

    private func resolveTargetApp(explicit: NSRunningApplication?) -> NSRunningApplication? {
        if let targetAppResolverOverride { return targetAppResolverOverride(explicit) }
        return externalAppTracker.resolveTargetApp(explicit: explicit)
    }

    private func setExternalDropHighlighted(_ highlighted: Bool, insertRow: Int?) {
        let clampedRow = insertRow.map { max(0, min($0, entries.count)) }
        if isExternalDropHighlighted == highlighted && proposedExternalInsertRow == clampedRow {
            return
        }
        isExternalDropHighlighted = highlighted
        proposedExternalInsertRow = highlighted ? clampedRow : nil
        externalDropBox.isHidden = !highlighted
        externalDropBadge.isHidden = !highlighted
        if highlighted {
            if let clampedRow, !entries.isEmpty {
                externalDropLabel.stringValue = L10n.text("Drop to insert at #\(clampedRow + 1)", zh: "松手加入第 \(clampedRow + 1) 位")
            } else {
                externalDropLabel.stringValue = L10n.text("Drop to add to Paste Stack", zh: "松手加入粘贴队列")
            }
        }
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

    private func updateCountBadgeAppearance() {
        countBadgeLabel.stringValue = "\(entries.count)"
        backgroundView.effectiveAppearance.performAsCurrentDrawingAppearance {
            titleLabel.textColor = StackPalette.textPrimary
            countBadgeLabel.textColor = StackPalette.textTertiary
            copyOnlyLabel.textColor = StackPalette.textTertiary
            footerDividerLine.layer?.backgroundColor = StackPalette.hairline.cgColor
        }
    }

    private func syncHeaderControls() {
        orderToggleButton.update(lifo: currentSettings.stackLIFO)
        recordingPillView.update(
            isRecording: currentSettings.stackCaptureEnabled,
            isPaused: currentSettings.capturePaused,
            instantNoAnimation: currentSettings.instantShowNoAnimation
        )
    }

    private func syncFooterControls() {
        let isEmpty = entries.isEmpty
        let hasMergeable = entries.contains { $0.item?.type != .image }
        let direct = currentSettings.directPasteEnabled
        let shortcut = currentSettings.stackPasteNextHotkey.displayString

        pasteNextButton.configure(
            caption: direct
                ? L10n.text("Paste Next", zh: "粘贴下一项")
                : L10n.text("Copy Next", zh: "复制下一项"),
            shortcut: shortcut
        )
        pasteNextButton.isEnabled = !isEmpty

        let pasteAllTitle = direct
            ? L10n.text("Paste All", zh: "全部粘贴")
            : L10n.text("Copy All", zh: "全部复制")
        let sepName = pasteAllSeparator.localizedTitle
        let pasteAllMainTip: String
        if !isEmpty && !hasMergeable {
            pasteAllMainTip = L10n.text(
                "Paste All merges text and file paths only (images cannot be combined)",
                zh: "全部粘贴仅合并文本与文件路径（纯图片无法合并）"
            )
        } else if direct {
            pasteAllMainTip = L10n.text(
                "Combine and paste all text/file items using \(sepName)",
                zh: "按当前分隔符（\(sepName)）合并粘贴全部文本与文件条目"
            )
        } else {
            pasteAllMainTip = L10n.text(
                "Combine and copy all text/file items using \(sepName)",
                zh: "按当前分隔符（\(sepName)）合并复制全部文本与文件条目"
            )
        }
        let sepTip = L10n.text(
            "Choose join separator (current: \(sepName))",
            zh: "选择合并分隔符（当前：\(sepName)）"
        )
        pasteAllSplitView.configure(title: pasteAllTitle, mainTooltip: pasteAllMainTip, separatorTooltip: sepTip)
        pasteAllSplitView.isEnabled = !isEmpty && hasMergeable

        clearButton.isEnabled = !isEmpty
        clearButton.configure(
            accessibilityTitle: L10n.text("Clear", zh: "清空"),
            tooltip: L10n.text("Clear stack (undo available for 5s)", zh: "清空队列（5 秒内可在提示条撤销）")
        )

        copyOnlyLabel.stringValue = L10n.text("· Copy Only", zh: "· 仅复制")
        copyOnlyLabel.isHidden = direct
    }

    private func applyLocalization() {
        let title = L10n.text("Paste Stack", zh: "粘贴队列")
        panel.title = title
        titleLabel.stringValue = title
        closeDotButton.configure(accessibilityLabel: L10n.text("Close", zh: "关闭"))
        emptyStateView.applyLocalization(isRecording: currentSettings.stackCaptureEnabled)
        plainCheckbox.configure(
            title: L10n.text("Plain", zh: "纯文本"),
            tooltip: L10n.text(
                "Paste stack items as plain text (defaults to Settings > Always Paste Plain Text; toggle here to override for this stack)",
                zh: "以纯文本粘贴队列条目（默认跟随「设置 > 始终粘贴为纯文本」，可在此临时覆盖）"
            )
        )
        updateCountBadgeAppearance()
        syncHeaderControls()
        syncFooterControls()
        refreshWarningBanner()
    }

    private func alignChromeWithWindowMetrics() {
        backgroundView.setDividerPositions(topFromTop: 40, bottomFromBottom: 40)
        backgroundView.effectiveAppearance.performAsCurrentDrawingAppearance {
            footerDividerLine.layer?.backgroundColor = StackPalette.hairline.cgColor
        }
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
        panel.titlebarSeparatorStyle = .none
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
        panel.standardWindowButton(.closeButton)?.isHidden = true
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
        backgroundView.autoresizingMask = [.width, .height]
        backgroundView.onLayout = { [weak self] in
            self?.alignChromeWithWindowMetrics()
        }
        panel.contentView = backgroundView

        // Ultra-quiet 40pt single-row header: [close dot] Paste Stack [count] [· Copy Only] ... [Rec] [Order]
        headerContainer.translatesAutoresizingMaskIntoConstraints = false

        closeDotButton.target = self
        closeDotButton.action = #selector(handleCloseDotClicked)
        closeDotButton.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countBadgeLabel.alignment = .left
        countBadgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        countBadgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        copyOnlyLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        copyOnlyLabel.setContentHuggingPriority(.required, for: .horizontal)
        copyOnlyLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        copyOnlyLabel.isHidden = true

        recordingPillView.translatesAutoresizingMaskIntoConstraints = false
        recordingPillView.setContentHuggingPriority(.required, for: .horizontal)
        recordingPillView.setContentCompressionResistancePriority(.required, for: .horizontal)
        recordingPillView.onToggleRecording = { [weak self] enabled in
            self?.setRecordingEnabled(enabled)
        }

        orderToggleButton.target = self
        orderToggleButton.action = #selector(handleOrderToggleClicked)
        orderToggleButton.translatesAutoresizingMaskIntoConstraints = false

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)

        headerRow.setViews(
            [closeDotButton, titleLabel, countBadgeLabel, copyOnlyLabel, headerSpacer, recordingPillView, orderToggleButton],
            in: .leading
        )
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.setCustomSpacing(5, after: closeDotButton)
        headerRow.setCustomSpacing(4, after: countBadgeLabel)
        headerRow.setCustomSpacing(2, after: recordingPillView)
        headerRow.detachesHiddenViews = true
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.addSubview(headerRow)

        NSLayoutConstraint.activate([
            headerRow.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 7.5),
            headerRow.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -10),
            headerRow.centerYAnchor.constraint(equalTo: headerContainer.centerYAnchor)
        ])

        // Full-bleed priority warning strip directly under the top 0.5pt hairline divider
        warningBanner.translatesAutoresizingMaskIntoConstraints = false
        warningBanner.isHidden = true

        // Full-bleed .plain queue table + minimalist empty state + dashed external drag overlay
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("StackColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        // Explicitly opt out of macOS's default `.inset` table style so rows span cleanly with single 6pt margins.
        tableView.style = .plain
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.rowHeight = 46
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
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
        tableView.onExternalDropHighlightChanged = { [weak self] highlighted, row in
            self?.setExternalDropHighlighted(highlighted, insertRow: row)
        }

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        externalDropBox.strokeColor = .controlAccentColor
        externalDropBox.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.08)
        externalDropBox.cornerRadius = 10
        externalDropBox.lineWidth = 1.5
        externalDropBox.isHidden = true
        externalDropBox.translatesAutoresizingMaskIntoConstraints = false

        externalDropBadge.wantsLayer = true
        externalDropBadge.layer?.cornerRadius = 11
        externalDropBadge.layer?.cornerCurve = .continuous
        externalDropBadge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        externalDropBadge.isHidden = true
        externalDropBadge.translatesAutoresizingMaskIntoConstraints = false

        externalDropLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        externalDropLabel.textColor = .white
        externalDropLabel.translatesAutoresizingMaskIntoConstraints = false
        externalDropBadge.addSubview(externalDropLabel)
        NSLayoutConstraint.activate([
            externalDropLabel.leadingAnchor.constraint(equalTo: externalDropBadge.leadingAnchor, constant: 10),
            externalDropLabel.trailingAnchor.constraint(equalTo: externalDropBadge.trailingAnchor, constant: -10),
            externalDropLabel.topAnchor.constraint(equalTo: externalDropBadge.topAnchor, constant: 3),
            externalDropLabel.bottomAnchor.constraint(equalTo: externalDropBadge.bottomAnchor, constant: -3)
        ])

        tableContainerView.translatesAutoresizingMaskIntoConstraints = false
        tableContainerView.addSubview(scrollView)
        tableContainerView.addSubview(externalDropBox)
        tableContainerView.addSubview(externalDropBadge)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: tableContainerView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: tableContainerView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: tableContainerView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: tableContainerView.bottomAnchor),

            externalDropBox.topAnchor.constraint(equalTo: tableContainerView.topAnchor, constant: 6),
            externalDropBox.leadingAnchor.constraint(equalTo: tableContainerView.leadingAnchor, constant: 6),
            externalDropBox.trailingAnchor.constraint(equalTo: tableContainerView.trailingAnchor, constant: -6),
            externalDropBox.bottomAnchor.constraint(equalTo: tableContainerView.bottomAnchor, constant: -6),

            externalDropBadge.centerXAnchor.constraint(equalTo: tableContainerView.centerXAnchor),
            externalDropBadge.bottomAnchor.constraint(equalTo: tableContainerView.bottomAnchor, constant: -10)
        ])

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.onStartRecordingClicked = { [weak self] in
            guard let self else { return }
            if !self.currentSettings.stackCaptureEnabled {
                self.setRecordingEnabled(true)
                self.onHUDNotification?(L10n.text("Recording started — copies will be queued", zh: "已开启录制模式，复制内容将自动入队"), .info)
            } else {
                self.onHUDNotification?(L10n.text("Recording is already active — copy items to enqueue", zh: "录制模式已开启，在任意应用按 ⌘C 即可自动入队"), .info)
            }
        }

        // Body stack keeps warning banner at 0pt height when hidden and spans full width cleanly at 320pt..500pt.
        let bodyStack = NSStackView(views: [warningBanner, tableContainerView])
        bodyStack.orientation = .vertical
        bodyStack.alignment = .centerX
        bodyStack.spacing = 0
        bodyStack.detachesHiddenViews = true
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        warningBanner.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        tableContainerView.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true

        // Single-row 40pt Raycast footer: [Plain] [Trash] ... [Neutral Paste Next ⌘⌥V] | [Paste All ▾]
        footerContainer.translatesAutoresizingMaskIntoConstraints = false

        plainCheckbox.state = currentSettings.alwaysPastePlainText ? .on : .off
        plainCheckbox.translatesAutoresizingMaskIntoConstraints = false

        clearButton.target = self
        clearButton.action = #selector(handleClearClicked)

        pasteNextButton.target = self
        pasteNextButton.action = #selector(handlePasteNextClicked)
        pasteNextButton.translatesAutoresizingMaskIntoConstraints = false

        footerDividerLine.wantsLayer = true
        footerDividerLine.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            footerDividerLine.widthAnchor.constraint(equalToConstant: 0.5),
            footerDividerLine.heightAnchor.constraint(equalToConstant: 14)
        ])

        pasteAllSplitView.translatesAutoresizingMaskIntoConstraints = false
        pasteAllSplitView.setContentHuggingPriority(.required, for: .horizontal)
        pasteAllSplitView.setContentCompressionResistancePriority(.required, for: .horizontal)
        pasteAllSplitView.onPasteAll = { [weak self] in
            self?.pasteAll(targetApp: nil)
        }
        pasteAllSplitView.menuProvider = { [weak self] in
            self?.buildSeparatorMenu() ?? NSMenu()
        }

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)

        let footerRow = NSStackView(views: [
            plainCheckbox,
            clearButton,
            footerSpacer,
            pasteNextButton,
            footerDividerLine,
            pasteAllSplitView
        ])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 2
        footerRow.setCustomSpacing(4, after: pasteNextButton)
        footerRow.setCustomSpacing(2, after: footerDividerLine)
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        footerContainer.addSubview(footerRow)

        NSLayoutConstraint.activate([
            footerRow.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor, constant: 8),
            footerRow.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor, constant: -8),
            footerRow.centerYAnchor.constraint(equalTo: footerContainer.centerYAnchor)
        ])

        [headerContainer, bodyStack, emptyStateView, footerContainer].forEach {
            backgroundView.addSubview($0)
        }

        NSLayoutConstraint.activate([
            headerContainer.topAnchor.constraint(equalTo: backgroundView.topAnchor),
            headerContainer.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor),
            headerContainer.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            headerContainer.heightAnchor.constraint(equalToConstant: 40),

            bodyStack.topAnchor.constraint(equalTo: headerContainer.bottomAnchor),
            bodyStack.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor),
            bodyStack.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            bodyStack.bottomAnchor.constraint(equalTo: footerContainer.topAnchor),

            emptyStateView.centerXAnchor.constraint(equalTo: tableContainerView.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: tableContainerView.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: tableContainerView.leadingAnchor, constant: 16),
            emptyStateView.trailingAnchor.constraint(equalTo: tableContainerView.trailingAnchor, constant: -16),

            footerContainer.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor),
            footerContainer.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            footerContainer.bottomAnchor.constraint(equalTo: backgroundView.bottomAnchor),
            footerContainer.heightAnchor.constraint(equalToConstant: 40)
        ])
        updateCountBadgeAppearance()
    }
}
