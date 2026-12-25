import AppKit
import ClipJetCore
import ClipJetSystem

/// Floating always-on-top panel managing the ordered Paste Stack queue.
/// Supports recording mode, FIFO/LIFO ordering, internal drag-and-drop reordering,
/// external card drops from the Shelf, single-item sequential paste, and combined paste-all workflows.
@MainActor
public final class PasteStackController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// Invoked to surface brief notifications when stack actions occur (such as empty-queue feedback, drops, or hidden pastes).
    public var onToast: ((String) -> Void)?
    /// Invoked when a hidden stack paste falls back to clipboard-only due to missing Accessibility permission.
    public var onAccessibilityRequired: (() -> Void)?
    /// Invoked whenever the stack entry count or recording toggle changes so the menu bar and Shelf
    /// can keep live badges and recording indicators synchronized even while this panel is hidden.
    public var onStackStateChanged: ((_ count: Int, _ isRecording: Bool) -> Void)?

    /// Window level assigned to the Paste Stack floating panel.
    public var windowLevel: NSWindow.Level { panel.level }

    private static let rowPasteboardType = NSPasteboard.PasteboardType.string
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("PasteStackEntryCell")

    private let store: ClipJetStore
    private let pasteService: PasteService
    private let panel: StackFloatingPanel

    private let titleLabel = NSTextField(labelWithString: "")
    private let countBadgeLabel = NSTextField(labelWithString: "0")
    private let recordingLabel = NSTextField(labelWithString: "")
    private let recordingSwitch = NSSwitch()
    private let orderSegmented = NSSegmentedControl(labels: ["FIFO", "LIFO"], trackingMode: .selectOne, target: nil, action: nil)
    private let tableView = StackTableView()
    private let emptyStateView = PassthroughStackView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptySubtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let plainCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let pasteNextButton = NSButton(title: "", target: nil, action: nil)
    private let pasteAllButton = NSButton(title: "", target: nil, action: nil)
    private let clearButton = NSButton(title: "", target: nil, action: nil)
    private let statusHintButton = NSButton(title: "", target: nil, action: nil)

    private var entries: [PasteStackEntry] = []
    private var currentSettings: AppSettings
    private var lastRenderedSignature: (entryIDs: [Int64], lifo: Bool) = ([], false)
    private var lastNotifiedStackState: (count: Int, isRecording: Bool)?
    private weak var lastExternalApp: NSRunningApplication?
    nonisolated(unsafe) private var appActivateObserver: NSObjectProtocol?

    /// Creates the floating Paste Stack panel controller.
    /// - Parameters:
    ///   - store: Persistent clipboard store backing the queue and settings.
    ///   - pasteService: Service responsible for writing to the pasteboard and simulating paste.
    public init(store: ClipJetStore, pasteService: PasteService) {
        self.store = store
        self.pasteService = pasteService
        self.currentSettings = store.settings()

        let frame = NSRect(x: 0, y: 0, width: 344, height: 420)
        self.panel = StackFloatingPanel(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        super.init()
        captureFrontmostExternalApp()
        installWorkspaceObserver()
        configurePanel()
        configureUI()
        applySettings(currentSettings)
        reloadData()
    }

    deinit {
        if let observer = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    /// Whether the Paste Stack floating panel is currently on screen.
    public var isVisible: Bool {
        panel.isVisible
    }

    /// Toggles visibility of the Paste Stack panel without stealing focus from the target app.
    public func toggle() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    /// Shows the floating Paste Stack panel, positioning it neatly on first display or after monitor changes.
    public func show() {
        captureFrontmostExternalApp()
        let isOnAnyConnectedScreen = NSScreen.screens.contains { screen in
            let intersection = screen.visibleFrame.intersection(panel.frame)
            return !intersection.isNull && intersection.width >= 60 && intersection.height >= 60
        }
        if !panel.isVisible && (!panel.hasBeenPositioned || !isOnAnyConnectedScreen) {
            positionPanelNearScreenEdge()
            panel.hasBeenPositioned = true
        }
        panel.orderFrontRegardless()
        // Force a fresh table sync after becoming visible.
        lastRenderedSignature = ([], !currentSettings.stackLIFO)
        reloadData()
        refreshPermissionBanner(forceAfterPasteFailure: false)
    }

    /// Hides the floating Paste Stack panel.
    public func hide() {
        panel.orderOut(nil)
    }

    /// Returns the current persisted Paste Stack count and recording state.
    /// Remains accurate even while the floating panel is hidden.
    /// - Returns: Tuple `(count, isRecording)` reflecting current queue depth and recording toggle.
    public func currentStackState() -> (count: Int, isRecording: Bool) {
        let settings = store.settings()
        return (count: store.stackEntries().count, isRecording: settings.stackCaptureEnabled)
    }

    /// Synchronizes queue state after external store mutations (such as background capture during recording
    /// or Shelf drops) and emits `onStackStateChanged` even when the floating panel is hidden.
    public func notifyExternalStoreChange() {
        if panel.isVisible {
            reloadData()
        } else {
            currentSettings = store.settings()
            emitStackStateIfNeeded(
                count: store.stackEntries().count,
                isRecording: currentSettings.stackCaptureEnabled
            )
        }
    }

    /// Reloads queue entries from the store and updates badges, buttons, empty state, and external observers.
    public func reloadData() {
        currentSettings = store.settings()
        // Skip table churn while the floating stack panel is hidden; still notify state observers if attached.
        guard panel.isVisible else {
            if onStackStateChanged != nil {
                emitStackStateIfNeeded(
                    count: store.stackEntries().count,
                    isRecording: currentSettings.stackCaptureEnabled
                )
            }
            return
        }

        let latest = store.stackEntries()
        entries = latest
        syncHeaderControls()

        let signature = (entryIDs: latest.map(\.id), lifo: currentSettings.stackLIFO)
        if signature.entryIDs != lastRenderedSignature.entryIDs || signature.lifo != lastRenderedSignature.lifo {
            lastRenderedSignature = signature
            tableView.reloadData()
        }

        let isEmpty = entries.isEmpty
        emptyStateView.isHidden = !isEmpty
        pasteNextButton.isEnabled = !isEmpty
        pasteAllButton.isEnabled = !isEmpty
        clearButton.isEnabled = !isEmpty
        countBadgeLabel.stringValue = "\(entries.count)"
        emitStackStateIfNeeded(count: entries.count, isRecording: currentSettings.stackCaptureEnabled)
    }

    /// Pops and pastes the next entry in the stack according to FIFO/LIFO order.
    /// Displays a brief empty-queue toast when no entries are queued.
    /// - Parameters:
    ///   - plainText: Forces plain-text pasting for this action when `true`.
    ///   - targetApp: Optional target application to receive the pasted content.
    public func pasteNext(plainText: Bool = false, targetApp: NSRunningApplication? = nil) {
        let resolvedTarget = resolveTargetApp(explicit: targetApp)
        guard let payload = try? store.popNextStackEntry() else {
            if panel.isVisible {
                reloadData()
            } else {
                notifyExternalStoreChange()
            }
            onToast?(L10n.text("Paste Stack is empty", zh: "粘贴队列为空"))
            return
        }

        // Dispatch paste immediately before refreshing the floating table view so ⌘⌥V has zero UI-redraw latency.
        let usePlain = plainText || plainCheckbox.state == .on || currentSettings.alwaysPastePlainText
        pasteService.paste(
            payload,
            plainTextOnly: usePlain,
            directPaste: currentSettings.directPasteEnabled,
            targetApp: resolvedTarget,
            playSound: currentSettings.soundEffectsEnabled,
            completion: { [weak self] outcome in
                Task { @MainActor in
                    self?.handlePasteOutcome(outcome)
                }
            }
        )
        if panel.isVisible {
            reloadData()
        } else {
            notifyExternalStoreChange()
        }
    }

    /// Applies updated appearance, language, and stack behavior preferences to the panel.
    /// - Parameter settings: Latest persisted application settings.
    public func applySettings(_ settings: AppSettings) {
        currentSettings = settings
        Theme.applyAppearance(settings.appearanceMode, to: panel)
        applyLocalization()
        syncHeaderControls()
        tableView.reloadData()
        if onStackStateChanged != nil {
            let count = panel.isVisible ? entries.count : store.stackEntries().count
            emitStackStateIfNeeded(count: count, isRecording: settings.stackCaptureEnabled)
        }
    }

    private func applyLocalization() {
        let title = L10n.text("Paste Stack", zh: "粘贴队列")
        panel.title = title
        titleLabel.stringValue = title
        recordingLabel.stringValue = L10n.text("Recording", zh: "录制模式")
        orderSegmented.setLabel(L10n.text("FIFO", zh: "先进先出"), forSegment: 0)
        orderSegmented.setLabel(L10n.text("LIFO", zh: "后进先出"), forSegment: 1)
        emptyTitleLabel.stringValue = L10n.text("Stack is empty", zh: "队列为空")
        emptySubtitleLabel.stringValue = L10n.text(
            "Enable Recording and copy items, or drag cards here from the Shelf.",
            zh: "开启录制模式后连续复制，或从剪贴板面板拖拽卡片至此。"
        )
        plainCheckbox.title = L10n.text("Plain", zh: "纯文本")
        let pasteNextShortcut = currentSettings.stackPasteNextHotkey.displayString
        pasteNextButton.title = pasteNextShortcut.isEmpty
            ? L10n.text("Paste Next", zh: "粘贴下一项")
            : L10n.text("Paste Next (\(pasteNextShortcut))", zh: "粘贴下一项 (\(pasteNextShortcut))")
        pasteAllButton.title = L10n.text("Paste All", zh: "全部粘贴")
        clearButton.title = L10n.text("Clear", zh: "清空")
        refreshPermissionBanner(forceAfterPasteFailure: false)
    }

    private func emitStackStateIfNeeded(count: Int, isRecording: Bool) {
        guard let onStackStateChanged else { return }
        if let last = lastNotifiedStackState,
           last.count == count && last.isRecording == isRecording {
            return
        }
        lastNotifiedStackState = (count: count, isRecording: isRecording)
        onStackStateChanged(count, isRecording)
    }

    // MARK: - NSTableViewDataSource

    /// Returns the number of queued Paste Stack entries.
    public func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    /// Supplies a pasteboard writer carrying the dragged entry ID for internal reordering.
    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard entries.indices.contains(row) else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(String(entries[row].id), forType: Self.rowPasteboardType)
        return pasteboardItem
    }

    /// Accepts internal row reordering (`.move`) as well as external Shelf card drops carrying
    /// `CardView.itemIDsPasteboardType` (`.copy`), snapping targets to `.above` row gaps.
    public func tableView(
        _ tableView: NSTableView,
        validateDrop info: any NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        if info.draggingSource as? NSTableView === tableView {
            if dropOperation == .on {
                tableView.setDropRow(row, dropOperation: .above)
            }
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
            guard let draggedItems = info.draggingPasteboard.pasteboardItems else { return false }
            let draggedIDs = draggedItems.compactMap { item -> Int64? in
                guard let raw = item.string(forType: Self.rowPasteboardType) else { return nil }
                return Int64(raw)
            }
            guard !draggedIDs.isEmpty else { return false }

            let draggedSet = Set(draggedIDs)
            let movingEntries = entries.filter { draggedSet.contains($0.id) }
            guard !movingEntries.isEmpty else { return false }

            // Count how many moved items originally sat above the insertion point so the target index stays accurate.
            let countAboveTarget = entries.prefix(row).filter { draggedSet.contains($0.id) }.count
            var reordered = entries.filter { !draggedSet.contains($0.id) }
            let insertIndex = max(0, min(row - countAboveTarget, reordered.count))
            reordered.insert(contentsOf: movingEntries, at: insertIndex)

            let orderedIDs = reordered.map(\.id)
            try? store.reorderStack(orderedEntryIDs: orderedIDs)
            entries = reordered
            lastRenderedSignature = (entryIDs: orderedIDs, lifo: currentSettings.stackLIFO)
            tableView.reloadData()
            emitStackStateIfNeeded(count: entries.count, isRecording: currentSettings.stackCaptureEnabled)
            return true
        }

        let itemIDs = Self.extractDraggedItemIDs(from: info)
        guard !itemIDs.isEmpty else { return false }
        return acceptExternalItemDrop(itemIDs: itemIDs, atRow: row)
    }

    /// Extracts dragged ClipJet item IDs encoded under `CardView.itemIDsPasteboardType`.
    private static func extractDraggedItemIDs(from info: any NSDraggingInfo) -> [Int64] {
        guard let pbItems = info.draggingPasteboard.pasteboardItems else { return [] }
        var ids: [Int64] = []
        for pbItem in pbItems {
            if let raw = pbItem.string(forType: CardView.itemIDsPasteboardType) {
                for token in raw.split(separator: ",") {
                    if let parsed = Int64(token) {
                        ids.append(parsed)
                    }
                }
            }
        }
        return ids
    }

    private func acceptExternalItemDrop(itemIDs: [Int64], atRow row: Int) -> Bool {
        let existingEntryIDs = store.stackEntries().map(\.id)
        var pushedEntryIDs: [Int64] = []
        pushedEntryIDs.reserveCapacity(itemIDs.count)

        do {
            for itemID in itemIDs {
                let entry = try store.pushToStack(itemID: itemID)
                pushedEntryIDs.append(entry.id)
            }
            guard !pushedEntryIDs.isEmpty else { return false }

            let insertIndex = max(0, min(row, existingEntryIDs.count))
            var reorderedIDs = existingEntryIDs
            reorderedIDs.insert(contentsOf: pushedEntryIDs, at: insertIndex)
            try store.reorderStack(orderedEntryIDs: reorderedIDs)
        } catch {
            if panel.isVisible {
                reloadData()
            } else {
                notifyExternalStoreChange()
            }
            onToast?(L10n.text(
                "Stack update failed: \(error.localizedDescription)",
                zh: "队列更新失败：\(error.localizedDescription)"
            ))
            return false
        }

        // Force table reload so newly inserted entries appear at the exact dropped row immediately.
        lastRenderedSignature = ([], !currentSettings.stackLIFO)
        reloadData()
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)

        let addedCount = pushedEntryIDs.count
        let message = addedCount == 1
            ? L10n.text("Added to Paste Stack", zh: "已加入粘贴队列")
            : L10n.text("Added \(addedCount) items to Paste Stack", zh: "已将 \(addedCount) 项加入粘贴队列")
        onToast?(message)
        return true
    }

    // MARK: - NSTableViewDelegate

    /// Builds or reuses the cell view representing a queued stack entry.
    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        let cell = (tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? StackEntryCellView)
            ?? StackEntryCellView(identifier: Self.cellIdentifier)

        // Highlight whichever end will be popped next under the active FIFO/LIFO mode.
        let nextIndex = currentSettings.stackLIFO ? entries.count - 1 : 0
        cell.configure(
            entry: entry,
            displayIndex: row + 1,
            isNext: row == nextIndex,
            onRemove: { [weak self] entryID in
                self?.removeEntry(entryID: entryID)
            }
        )
        return cell
    }

    // MARK: - Actions

    @objc private func handleRecordingToggled(_ sender: NSSwitch) {
        let enabled = (sender.state == .on)
        store.updateSettings { settings in
            settings.stackCaptureEnabled = enabled
        }
        currentSettings.stackCaptureEnabled = enabled
        let count = panel.isVisible ? entries.count : store.stackEntries().count
        emitStackStateIfNeeded(count: count, isRecording: enabled)
    }

    @objc private func handleOrderChanged(_ sender: NSSegmentedControl) {
        let lifo = (sender.selectedSegment == 1)
        store.updateSettings { settings in
            settings.stackLIFO = lifo
        }
        currentSettings.stackLIFO = lifo
        tableView.reloadData()
    }

    @objc private func handlePasteNextClicked() {
        pasteNext(plainText: plainCheckbox.state == .on, targetApp: nil)
    }

    @objc private func handleRowDoubleClicked() {
        let row = tableView.clickedRow
        guard entries.indices.contains(row) else { return }
        pasteEntry(entries[row], plainTextOverride: nil)
    }

    private func pasteEntry(_ entry: PasteStackEntry, plainTextOverride: Bool?) {
        let resolvedTarget = resolveTargetApp(explicit: nil)
        guard let payload = store.materialize(itemID: entry.itemID) else { return }
        try? store.removeStackEntry(entryID: entry.id)
        reloadData()

        let usePlain = plainTextOverride ?? (plainCheckbox.state == .on || currentSettings.alwaysPastePlainText)
        pasteService.paste(
            payload,
            plainTextOnly: usePlain,
            directPaste: currentSettings.directPasteEnabled,
            targetApp: resolvedTarget,
            playSound: currentSettings.soundEffectsEnabled,
            completion: { [weak self] outcome in
                Task { @MainActor in
                    self?.handlePasteOutcome(outcome)
                }
            }
        )
    }

    private func buildRowContextMenu(for row: Int) -> NSMenu? {
        guard entries.indices.contains(row) else { return nil }
        let entry = entries[row]
        let menu = NSMenu()

        let pasteItem = NSMenuItem(
            title: L10n.text("Paste This Item", zh: "粘贴此项"),
            action: #selector(handleContextPasteItem(_:)),
            keyEquivalent: ""
        )
        pasteItem.target = self
        pasteItem.representedObject = entry.id
        menu.addItem(pasteItem)

        let pastePlainItem = NSMenuItem(
            title: L10n.text("Paste as Plain Text", zh: "粘贴为纯文本"),
            action: #selector(handleContextPastePlainItem(_:)),
            keyEquivalent: ""
        )
        pastePlainItem.target = self
        pastePlainItem.representedObject = entry.id
        menu.addItem(pastePlainItem)

        menu.addItem(.separator())

        let removeItem = NSMenuItem(
            title: L10n.text("Remove from Stack", zh: "从队列移除"),
            action: #selector(handleContextRemoveItem(_:)),
            keyEquivalent: ""
        )
        removeItem.target = self
        removeItem.representedObject = entry.id
        menu.addItem(removeItem)

        return menu
    }

    @objc private func handleContextPasteItem(_ sender: NSMenuItem) {
        guard let entryID = sender.representedObject as? Int64,
              let entry = entries.first(where: { $0.id == entryID }) else { return }
        pasteEntry(entry, plainTextOverride: nil)
    }

    @objc private func handleContextPastePlainItem(_ sender: NSMenuItem) {
        guard let entryID = sender.representedObject as? Int64,
              let entry = entries.first(where: { $0.id == entryID }) else { return }
        pasteEntry(entry, plainTextOverride: true)
    }

    @objc private func handleContextRemoveItem(_ sender: NSMenuItem) {
        guard let entryID = sender.representedObject as? Int64 else { return }
        removeEntry(entryID: entryID)
    }

    /// Determines whether the Paste Stack queue should be cleared after a Paste All operation completes.
    /// Preserves queued entries when Accessibility permission is missing or the combined payload was empty.
    /// - Parameter outcome: Result returned by `PasteService.pasteCombined`.
    /// - Returns: `true` only when the combined payload was pasted directly or intentionally copied in copy-only mode.
    public static func shouldClearStackAfterPasteAll(outcome: PasteOutcome) -> Bool {
        switch outcome {
        case .pastedDirectly, .copiedOnlyDisabled:
            return true
        case .copiedOnlyNoAccessibility, .emptyPayload:
            return false
        }
    }

    @objc private func handlePasteAllClicked() {
        guard !entries.isEmpty else { return }
        let resolvedTarget = resolveTargetApp(explicit: nil)
        // Respect the active queue mode so combined pasting matches sequential Paste Next order.
        let orderedEntries = currentSettings.stackLIFO ? Array(entries.reversed()) : entries
        let usePlain = plainCheckbox.state == .on || currentSettings.alwaysPastePlainText

        var payloads: [MaterializedPayload] = []
        payloads.reserveCapacity(orderedEntries.count)
        for entry in orderedEntries {
            guard var payload = store.materialize(itemID: entry.itemID) else { continue }
            if usePlain {
                payload.rtfData = nil
                payload.htmlData = nil
            }
            payloads.append(payload)
        }
        guard !payloads.isEmpty else { return }

        pasteService.pasteCombined(
            payloads,
            separator: "\n",
            directPaste: currentSettings.directPasteEnabled,
            targetApp: resolvedTarget,
            playSound: currentSettings.soundEffectsEnabled,
            completion: { [weak self] outcome in
                Task { @MainActor in
                    guard let self else { return }
                    self.handlePasteOutcome(outcome)
                    if Self.shouldClearStackAfterPasteAll(outcome: outcome) {
                        try? self.store.clearStack()
                        self.reloadData()
                    }
                }
            }
        )
    }

    @objc private func handleOpenAccessibilityClicked() {
        _ = PasteService.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func handlePasteOutcome(_ outcome: PasteOutcome) {
        switch outcome {
        case .copiedOnlyNoAccessibility:
            refreshPermissionBanner(forceAfterPasteFailure: true)
            if !panel.isVisible {
                onAccessibilityRequired?()
            }
        case .copiedOnlyDisabled:
            refreshPermissionBanner(forceAfterPasteFailure: false)
            if !panel.isVisible {
                onToast?(L10n.text("Copied next stack item", zh: "已复制队列下一项"))
            }
        case .emptyPayload:
            refreshPermissionBanner(forceAfterPasteFailure: false)
            if !panel.isVisible {
                onToast?(L10n.text("Item has no pasteable content", zh: "该条目没有可粘贴的内容"))
            }
        case .pastedDirectly:
            refreshPermissionBanner(forceAfterPasteFailure: false)
        }
    }

    private func refreshPermissionBanner(forceAfterPasteFailure: Bool) {
        let needsAccess = currentSettings.directPasteEnabled && !PasteService.isAccessibilityTrusted(prompt: false)
        statusHintButton.isHidden = !(needsAccess || forceAfterPasteFailure)
        if forceAfterPasteFailure {
            statusHintButton.title = L10n.text(
                "⚠︎ Copied only — Click to grant Accessibility",
                zh: "⚠︎ 仅复制 — 点此授予辅助功能权限以直接粘贴"
            )
        } else if needsAccess {
            statusHintButton.title = L10n.text(
                "⚠︎ Accessibility needed for direct paste",
                zh: "⚠︎ 直接粘贴需先开启辅助功能权限（点此前往）"
            )
        }
    }

    private func installWorkspaceObserver() {
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                guard let self, let app = activated else { return }
                if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    self.lastExternalApp = app
                }
            }
        }
    }

    private func captureFrontmostExternalApp() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalApp = front
        }
    }

    private func resolveTargetApp(explicit: NSRunningApplication?) -> NSRunningApplication? {
        if let explicit, !explicit.isTerminated,
           explicit.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            return explicit
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           !front.isTerminated,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalApp = front
            return front
        }
        if let cached = lastExternalApp, !cached.isTerminated {
            return cached
        }
        return nil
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

        let clearActionButton = alert.addButton(withTitle: L10n.text("Clear Stack", zh: "清空队列"))
        clearActionButton.hasDestructiveAction = true
        // Remove default Return binding so pressing Enter cannot clear the queue accidentally.
        clearActionButton.keyEquivalent = ""

        let cancelButton = alert.addButton(withTitle: L10n.text("Cancel", zh: "取消"))
        cancelButton.keyEquivalent = "\u{1b}"

        // Keep the modal confirmation strictly above ClipJet's elevated floating panels.
        alert.window.level = NSWindow.Level(rawValue: Theme.toastWindowLevel.rawValue + 1)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try store.clearStack()
            reloadData()
        } catch {
            onToast?(L10n.text("Failed to clear stack: \(error.localizedDescription)", zh: "清空队列失败：\(error.localizedDescription)"))
        }
    }

    private func removeEntry(entryID: Int64) {
        try? store.removeStackEntry(entryID: entryID)
        reloadData()
    }

    private func syncHeaderControls() {
        recordingSwitch.state = currentSettings.stackCaptureEnabled ? .on : .off
        orderSegmented.selectedSegment = currentSettings.stackLIFO ? 1 : 0
    }

    // MARK: - Setup

    private func configurePanel() {
        panel.title = "Paste Stack"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = Theme.auxiliaryPanelWindowLevel
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 316, height: 300)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
    }

    private func configureUI() {
        let effectView = NSVisualEffectView()
        effectView.material = .sidebar
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = effectView

        // Header title row
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .labelColor

        countBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        countBadgeLabel.textColor = .secondaryLabelColor
        countBadgeLabel.alignment = .center
        countBadgeLabel.wantsLayer = true
        countBadgeLabel.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        countBadgeLabel.layer?.cornerRadius = 8
        countBadgeLabel.translatesAutoresizingMaskIntoConstraints = false

        let badgeContainer = NSView()
        badgeContainer.wantsLayer = true
        badgeContainer.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        badgeContainer.layer?.cornerRadius = 9
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        countBadgeLabel.layer?.backgroundColor = NSColor.clear.cgColor
        badgeContainer.addSubview(countBadgeLabel)
        NSLayoutConstraint.activate([
            countBadgeLabel.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 7),
            countBadgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -7),
            countBadgeLabel.topAnchor.constraint(equalTo: badgeContainer.topAnchor, constant: 2),
            countBadgeLabel.bottomAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: -2)
        ])

        let titleRow = NSStackView(views: [titleLabel, badgeContainer, NSView()])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6

        // Header controls row
        recordingLabel.font = .systemFont(ofSize: 12, weight: .medium)
        recordingLabel.textColor = .secondaryLabelColor

        recordingSwitch.controlSize = .small
        recordingSwitch.target = self
        recordingSwitch.action = #selector(handleRecordingToggled(_:))

        orderSegmented.controlSize = .small
        orderSegmented.segmentStyle = .rounded
        orderSegmented.target = self
        orderSegmented.action = #selector(handleOrderChanged(_:))

        let controlsRow = NSStackView(views: [recordingSwitch, recordingLabel, NSView(), orderSegmented])
        controlsRow.orientation = .horizontal
        controlsRow.alignment = .centerY
        controlsRow.spacing = 6

        let headerStack = NSStackView(views: [titleRow, controlsRow])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 10
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        titleRow.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
        controlsRow.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true

        let topSeparator = makeSeparator()

        // Reorderable queue table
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
        tableView.onContextMenuForRow = { [weak self] row in
            self?.buildRowContextMenu(for: row)
        }

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        // Empty state overlay
        let emptyIcon = NSImageView(image: NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Empty stack") ?? NSImage())
        emptyIcon.symbolConfiguration = .init(pointSize: 28, weight: .light)
        emptyIcon.contentTintColor = .tertiaryLabelColor

        emptyTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        emptyTitleLabel.textColor = .secondaryLabelColor

        emptySubtitleLabel.font = .systemFont(ofSize: 11.5)
        emptySubtitleLabel.textColor = .tertiaryLabelColor
        emptySubtitleLabel.alignment = .center
        emptySubtitleLabel.preferredMaxLayoutWidth = 220

        emptyStateView.setViews([emptyIcon, emptyTitleLabel, emptySubtitleLabel], in: .center)
        emptyStateView.orientation = .vertical
        emptyStateView.alignment = .centerX
        emptyStateView.spacing = 6
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false

        let bottomSeparator = makeSeparator()

        // Footer actions
        plainCheckbox.controlSize = .small
        plainCheckbox.font = .systemFont(ofSize: 11.5)
        plainCheckbox.state = currentSettings.alwaysPastePlainText ? .on : .off

        pasteNextButton.bezelStyle = .rounded
        pasteNextButton.target = self
        pasteNextButton.action = #selector(handlePasteNextClicked)

        pasteAllButton.bezelStyle = .rounded
        pasteAllButton.target = self
        pasteAllButton.action = #selector(handlePasteAllClicked)

        clearButton.bezelStyle = .rounded
        clearButton.target = self
        clearButton.action = #selector(handleClearClicked)

        let actionsRow = NSStackView(views: [pasteNextButton, pasteAllButton, NSView(), clearButton])
        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.spacing = 6

        statusHintButton.isBordered = false
        statusHintButton.font = .systemFont(ofSize: 11, weight: .medium)
        statusHintButton.contentTintColor = .systemOrange
        statusHintButton.alignment = .left
        statusHintButton.target = self
        statusHintButton.action = #selector(handleOpenAccessibilityClicked)
        statusHintButton.isHidden = true

        let footerStack = NSStackView(views: [statusHintButton, plainCheckbox, actionsRow])
        footerStack.orientation = .vertical
        footerStack.alignment = .leading
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        actionsRow.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true

        effectView.addSubview(headerStack)
        effectView.addSubview(topSeparator)
        effectView.addSubview(scrollView)
        effectView.addSubview(emptyStateView)
        effectView.addSubview(bottomSeparator)
        effectView.addSubview(footerStack)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 30),
            headerStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 14),
            headerStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -14),

            topSeparator.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 10),
            topSeparator.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: topSeparator.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 6),
            scrollView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -6),
            scrollView.bottomAnchor.constraint(equalTo: bottomSeparator.topAnchor, constant: -4),

            emptyStateView.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 20),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -20),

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

    private func positionPanelNearScreenEdge() {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame else { return }
        // Place opposite the configured shelf edge so the floating stack stays unobstructed.
        let originY = currentSettings.shelfEdge == .top
            ? (visibleFrame.minY + 20)
            : (visibleFrame.maxY - panel.frame.height - 20)
        let origin = NSPoint(
            x: visibleFrame.maxX - panel.frame.width - 20,
            y: originY
        )
        panel.setFrameOrigin(origin)
    }
}

/// Non-activating floating utility panel that never steals keyboard focus from the target app
/// so Paste Next / Paste All drops items straight at the user's active cursor.
private final class StackFloatingPanel: NSPanel {
    var hasBeenPositioned = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Stack view overlay that passes pointer and drag hit-testing through to the underlying table view
/// so external Shelf cards can be dropped anywhere onto an empty Paste Stack list.
private final class PassthroughStackView: NSStackView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// Table view subclass allowing immediate drag, click, and context-menu interaction without requiring key window focus.
private final class StackTableView: NSTableView {
    var onContextMenuForRow: ((Int) -> NSMenu?)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        guard clickedRow >= 0 else { return nil }
        return onContextMenuForRow?(clickedRow)
    }
}

/// Row cell displaying index badge, source app icon, concise snippet preview, and remove button.
private final class StackEntryCellView: NSTableCellView {
    private let indexBadge = NSTextField(labelWithString: "")
    private let badgeWrapper = NSView()
    private let iconView = NSImageView()
    private let snippetLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let removeButton = NSButton()

    private var entryID: Int64 = 0
    private var onRemove: ((Int64) -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(entry: PasteStackEntry, displayIndex: Int, isNext: Bool, onRemove: @escaping (Int64) -> Void) {
        self.entryID = entry.id
        self.onRemove = onRemove

        indexBadge.stringValue = "\(displayIndex)"
        if isNext {
            badgeWrapper.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            indexBadge.textColor = .white
        } else {
            badgeWrapper.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            indexBadge.textColor = .secondaryLabelColor
        }

        if let item = entry.item {
            iconView.image = AppIconCache.shared.icon(forBundleID: item.sourceBundleID, size: 22)
            let cleaned = item.preview.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            snippetLabel.stringValue = cleaned.isEmpty ? item.displayTitle : cleaned
            metaLabel.stringValue = "\(L10n.label(for: item.type)) · \(Theme.relativeTimestamp(from: item.lastCopiedAt))"
        } else {
            iconView.image = NSImage(systemSymbolName: "doc", accessibilityDescription: "Item")
            snippetLabel.stringValue = L10n.text("Item #\(entry.itemID)", zh: "条目 #\(entry.itemID)")
            metaLabel.stringValue = Theme.relativeTimestamp(from: entry.addedAt)
        }
    }

    private func setupViews() {
        badgeWrapper.wantsLayer = true
        badgeWrapper.layer?.cornerRadius = 5
        badgeWrapper.translatesAutoresizingMaskIntoConstraints = false

        indexBadge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        indexBadge.alignment = .center
        indexBadge.translatesAutoresizingMaskIntoConstraints = false
        badgeWrapper.addSubview(indexBadge)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        snippetLabel.font = .systemFont(ofSize: 12, weight: .medium)
        snippetLabel.textColor = .labelColor
        snippetLabel.lineBreakMode = .byTruncatingTail
        snippetLabel.maximumNumberOfLines = 1
        snippetLabel.translatesAutoresizingMaskIntoConstraints = false

        metaLabel.font = .systemFont(ofSize: 10.5)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.maximumNumberOfLines = 1
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [snippetLabel, metaLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        removeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove from stack")
        removeButton.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        removeButton.contentTintColor = .tertiaryLabelColor
        removeButton.isBordered = false
        removeButton.target = self
        removeButton.action = #selector(handleRemove)
        removeButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(badgeWrapper)
        addSubview(iconView)
        addSubview(textStack)
        addSubview(removeButton)

        NSLayoutConstraint.activate([
            badgeWrapper.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            badgeWrapper.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeWrapper.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
            badgeWrapper.heightAnchor.constraint(equalToConstant: 20),

            indexBadge.leadingAnchor.constraint(equalTo: badgeWrapper.leadingAnchor, constant: 5),
            indexBadge.trailingAnchor.constraint(equalTo: badgeWrapper.trailingAnchor, constant: -5),
            indexBadge.centerYAnchor.constraint(equalTo: badgeWrapper.centerYAnchor),

            iconView.leadingAnchor.constraint(equalTo: badgeWrapper.trailingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -6),

            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: 20),
            removeButton.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    @objc private func handleRemove() {
        onRemove?(entryID)
    }
}
