import AppKit
import ClipJetCore
import ClipJetSystem

/// Owns the macOS menu bar item and coordinates all ClipJet subsystems:
/// pasteboard watching, pasting, global hotkeys, shelf drawer, Paste Stack,
/// Quick Look previews, Settings, and periodic history pruning.
@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate {
    /// Cross-process distributed notification posted by secondary launches to summon the running ClipJet UI.
    public nonisolated static let relaunchNotificationName = Notification.Name("dev.clipjet.app.relaunch")

    /// Latest per-action global hotkey registration status (`false` indicates a system/app conflict).
    public private(set) var hotkeyRegistrationStatus: [HotkeyAction: Bool] = [:]

    /// Whether the clipboard shelf panel is currently visible on screen.
    public var isShelfVisible: Bool {
        shelfController.isVisible
    }

    /// Whether the first-launch onboarding welcome card is currently visible on screen.
    public var isOnboardingVisible: Bool {
        onboardingController.isVisible
    }

    private let store: ClipJetStore
    private let watcher: PasteboardWatcher
    private let pasteService: PasteService
    private let hotkeyManager: HotkeyManager
    private let thumbCache: ImageThumbCache
    private let shelfController: ShelfPanelController
    private let stackController: PasteStackController
    private let quickLookController: QuickLookController
    private let toastController = FloatingToastController()
    private let presentOnboardingOnFirstLaunch: Bool
    private var settingsController: SettingsWindowController!
    private var onboardingController: OnboardingWindowController!

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var refreshWorkItem: DispatchWorkItem?
    private var pendingOnboardingWorkItem: DispatchWorkItem?
    private var pruneTimer: Timer?
    private var isStarted = false
    private var hasPromptedAccessibilityThisSession = false
    private var lastRegisteredHotkeys: (shelf: HotkeyChord, stack: HotkeyChord, pasteNext: HotkeyChord)?
    private var lastExternalAppPID: pid_t?
    nonisolated(unsafe) private var appActivateObserver: NSObjectProtocol?

    /// Wires up ClipJet's menu bar coordinator and all secondary UI controllers.
    /// - Parameters:
    ///   - store: Initialized local clipboard store instance.
    ///   - presentOnboardingOnFirstLaunch: When `true` (default), automatically displays the welcome card if `store.isFirstLaunch` is `true`.
    public init(store: ClipJetStore, presentOnboardingOnFirstLaunch: Bool = true) {
        self.store = store
        self.presentOnboardingOnFirstLaunch = presentOnboardingOnFirstLaunch
        // Resolve display language before building any secondary panels or status UI.
        L10n.setLanguage(store.settings().language)
        self.watcher = PasteboardWatcher {
            store.settings()
        }
        self.pasteService = PasteService(watcher: watcher)
        self.hotkeyManager = HotkeyManager()
        self.thumbCache = ImageThumbCache(blobStore: store.blobStore, countLimit: 256)
        self.shelfController = ShelfPanelController(
            store: store,
            pasteService: pasteService,
            watcher: watcher,
            thumbCache: thumbCache
        )
        self.stackController = PasteStackController(store: store, pasteService: pasteService)
        self.quickLookController = QuickLookController(store: store, watcher: watcher)

        super.init()

        captureFrontmostExternalAppPID()

        self.settingsController = SettingsWindowController(
            store: store,
            hotkeyManager: hotkeyManager,
            hotkeyRegistrationStatus: hotkeyRegistrationStatus,
            onSettingsChanged: { [weak self] updated in
                self?.applySettings(updated)
            }
        )
        self.settingsController.onBeforeClearHistory = { [weak self] in
            self?.shelfController.flushPendingDeletions()
        }
        self.settingsController.onHotkeysSuspended = { [weak self] in
            self?.lastRegisteredHotkeys = nil
        }
        self.settingsController.onRestoreHotkeys = { [weak self] in
            guard let self else { return [:] }
            return self.registerAndSyncHotkeys(for: self.store.settings(), notifyOnConflict: false)
        }

        self.onboardingController = OnboardingWindowController(
            store: store,
            hotkeyRegistrationStatus: hotkeyRegistrationStatus
        )
        self.onboardingController.onOpenShelf = { [weak self] in
            self?.shelfController.show()
        }
        self.onboardingController.onOpenHotkeySettings = { [weak self] in
            self?.handleOpenSettings()
        }
        self.onboardingController.onSettingsChanged = { [weak self] updated in
            self?.applySettings(updated)
        }
        self.menu.delegate = self
    }

    deinit {
        if let observer = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    /// Starts menu bar presentation, clipboard watching, global hotkeys, relaunch listener, and background pruning.
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        statusItem = item

        installWorkspaceActivationObserver()
        wireCallbacks()
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleRelaunchNotification(_:)),
            name: Self.relaunchNotificationName,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        applySettings(store.settings())
        syncStackIndicators()
        watcher.start()
        schedulePruning()

        // Present the first-launch welcome card asynchronously so menu bar and watchers initialize without blocking.
        if presentOnboardingOnFirstLaunch && store.isFirstLaunch {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isStarted else { return }
                self.onboardingController.show()
            }
            pendingOnboardingWorkItem = work
            DispatchQueue.main.async(execute: work)
        }
    }

    /// Shows the first-launch welcome card on demand.
    public func showOnboarding() {
        onboardingController.show()
    }

    /// Re-registers all global hotkeys and synchronizes conflict warnings across menu bar, Settings, and Onboarding.
    /// - Parameters:
    ///   - settings: Settings snapshot providing target shortcut chords.
    ///   - notifyOnConflict: When `true`, displays a clickable warning HUD toast if any shortcut fails to register.
    /// - Returns: Per-action registration result dictionary.
    @discardableResult
    public func refreshHotkeyRegistrations(for settings: AppSettings, notifyOnConflict: Bool = true) -> [HotkeyAction: Bool] {
        registerAndSyncHotkeys(for: settings, notifyOnConflict: notifyOnConflict)
    }

    /// Stops clipboard monitoring, flushes pending soft deletions, unregisters hotkeys/notifications, and removes the menu bar icon.
    public func shutdown() {
        guard isStarted else { return }
        isStarted = false

        pendingOnboardingWorkItem?.cancel()
        pendingOnboardingWorkItem = nil
        pruneTimer?.invalidate()
        pruneTimer = nil
        refreshWorkItem?.cancel()
        refreshWorkItem = nil

        // Commit any soft-deleted items still inside their 5-second undo window before tearing down storage.
        shelfController.flushPendingDeletions()

        DistributedNotificationCenter.default().removeObserver(
            self,
            name: Self.relaunchNotificationName,
            object: nil
        )
        if let observer = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivateObserver = nil
        }

        store.onChange = nil
        watcher.onCapture = nil
        watcher.onOversizedImageSkipped = nil
        hotkeyManager.onTrigger = nil
        stackController.onStackStateChanged = nil
        quickLookController.onDismiss = nil
        quickLookController.onPasteItem = nil
        quickLookController.onStepSelection = nil
        shelfController.onRequestCloseQuickLook = nil
        shelfController.preferredScreenProvider = nil

        watcher.stop()
        hotkeyManager.unregisterAll()
        lastRegisteredHotkeys = nil
        onboardingController.close()
        quickLookController.close()
        toastController.hide(immediate: true)

        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    // MARK: - NSMenuDelegate

    /// Rebuilds the status bar menu immediately before opening so counts and states are current.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let settings = store.settings()
        let stackCount = store.stackEntries().count

        // Surface any failed global hotkey registrations prominently at the top of the menu.
        let conflicts = conflictedHotkeys(for: settings)
        if !conflicts.isEmpty {
            let chordsEN = conflicts.map(\.chord.displayString).joined(separator: ", ")
            let chordsZH = conflicts.map(\.chord.displayString).joined(separator: "、")
            let conflictTitle = L10n.text(
                "⚠︎ Shortcut Conflict (\(chordsEN)) — Fix…",
                zh: "⚠︎ 快捷键冲突（\(chordsZH)）— 点此修改…"
            )
            let conflictItem = NSMenuItem(
                title: conflictTitle,
                action: #selector(handleOpenSettings),
                keyEquivalent: ""
            )
            conflictItem.target = self
            conflictItem.attributedTitle = NSAttributedString(
                string: conflictTitle,
                attributes: [
                    .foregroundColor: NSColor.systemOrange,
                    .font: NSFont.menuFont(ofSize: 0)
                ]
            )
            menu.addItem(conflictItem)
            menu.addItem(.separator())
        }

        let showShelfItem = NSMenuItem(
            title: L10n.text("Show Shelf (\(settings.shelfHotkey.displayString))", zh: "打开剪贴板面板 (\(settings.shelfHotkey.displayString))"),
            action: #selector(handleToggleShelf),
            keyEquivalent: ""
        )
        showShelfItem.target = self
        menu.addItem(showShelfItem)

        let stackTitle = stackCount > 0
            ? L10n.text("Paste Stack (\(stackCount)) (\(settings.stackHotkey.displayString))", zh: "粘贴队列 (\(stackCount)) (\(settings.stackHotkey.displayString))")
            : L10n.text("Paste Stack (\(settings.stackHotkey.displayString))", zh: "粘贴队列 (\(settings.stackHotkey.displayString))")
        let stackItem = NSMenuItem(title: stackTitle, action: #selector(handleToggleStack), keyEquivalent: "")
        stackItem.target = self
        menu.addItem(stackItem)

        let pasteNextItem = NSMenuItem(
            title: L10n.text("Paste Next from Stack (\(settings.stackPasteNextHotkey.displayString))", zh: "粘贴队列下一项 (\(settings.stackPasteNextHotkey.displayString))"),
            action: #selector(handlePasteNextFromStack),
            keyEquivalent: ""
        )
        pasteNextItem.target = self
        pasteNextItem.isEnabled = (stackCount > 0)
        menu.addItem(pasteNextItem)

        menu.addItem(.separator())

        let pauseTitle = settings.capturePaused
            ? L10n.text("Resume Capture", zh: "恢复监听剪贴板")
            : L10n.text("Pause Capture", zh: "暂停监听剪贴板")
        let pauseItem = NSMenuItem(title: pauseTitle, action: #selector(handleToggleCapturePaused), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        if !PasteService.isAccessibilityTrusted(prompt: false) {
            let axItem = NSMenuItem(
                title: L10n.text("⚠︎ Accessibility Permission Required…", zh: "⚠︎ 需要辅助功能权限…"),
                action: #selector(handleOpenAccessibilitySettings),
                keyEquivalent: ""
            )
            axItem.target = self
            menu.addItem(axItem)
        }

        menu.addItem(.separator())

        let clearItem = NSMenuItem(title: L10n.text("Clear Unpinned History…", zh: "清空未固定历史…"), action: #selector(handleClearHistory), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)

        let languageSubmenu = NSMenu()
        for lang in AppLanguage.allCases {
            let langItem = NSMenuItem(
                title: L10n.label(for: lang),
                action: #selector(handleSelectLanguage(_:)),
                keyEquivalent: ""
            )
            langItem.target = self
            langItem.representedObject = lang.rawValue
            langItem.state = (settings.language == lang) ? .on : .off
            languageSubmenu.addItem(langItem)
        }
        let languageParent = NSMenuItem(title: L10n.text("Language", zh: "界面语言"), action: nil, keyEquivalent: "")
        languageParent.submenu = languageSubmenu
        menu.addItem(languageParent)

        let settingsItem = NSMenuItem(title: L10n.text("Settings…", zh: "设置…"), action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L10n.text("Quit ClipJet", zh: "退出 ClipJet"), action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        shelfController.onRequestOpenStack = { [weak self] in
            self?.stackController.show()
        }
        shelfController.onRequestOpenSettings = { [weak self] in
            // Hide the elevated shelf first so the normal-level Settings window is never occluded underneath it.
            self?.shelfController.hide(immediate: true)
            self?.settingsController.show(selectedTab: 0)
        }
        shelfController.onRequestQuickLook = { [weak self] item in
            guard let self else { return }
            let shelfFrame = self.shelfController.isVisible ? self.shelfController.panelFrame : nil
            self.quickLookController.preview(
                item: item,
                avoidingShelfFrame: shelfFrame,
                targetScreen: self.shelfController.panelScreen
            )
        }
        shelfController.onRequestCloseQuickLook = { [weak self] in
            self?.quickLookController.close()
        }
        shelfController.preferredScreenProvider = { [weak self] in
            self?.resolvePreferredShelfScreen()
        }
        quickLookController.onDismiss = { [weak self] in
            self?.shelfController.restoreKeyFocusAfterPreview()
        }
        quickLookController.onPasteItem = { [weak self] item, plainTextOnly in
            self?.shelfController.pasteItemFromPreview(item, plainTextOnly: plainTextOnly)
        }
        quickLookController.onStepSelection = { [weak self] delta in
            self?.shelfController.stepSelectionForPreview(delta: delta)
        }
        shelfController.onToast = { [weak self] message in
            self?.toastController.show(message: message, style: .info)
        }
        shelfController.onAccessibilityRequired = { [weak self] in
            self?.handleAccessibilityRequiredForPaste()
        }
        stackController.onToast = { [weak self] message in
            self?.toastController.show(message: message, style: .info)
        }
        stackController.onAccessibilityRequired = { [weak self] in
            self?.handleAccessibilityRequiredForPaste()
        }
        stackController.onStackStateChanged = { [weak self] count, isRecording in
            guard let self else { return }
            self.shelfController.updateStackBadge(count: count, isRecording: isRecording)
            self.updateStatusIcon(
                paused: self.store.settings().capturePaused,
                stackCount: count,
                isRecordingStack: isRecording
            )
        }

        watcher.onCapture = { [weak self] payload in
            guard let self else { return }
            _ = try? self.store.capture(payload)
        }
        watcher.onOversizedImageSkipped = { [weak self] rawBytes in
            guard let self else { return }
            let message = Self.formatOversizedImageWarning(bytes: rawBytes)
            self.toastController.show(message: message, style: .warning, duration: 3.2)
        }

        hotkeyManager.onTrigger = { [weak self] action in
            guard let self else { return }
            switch action {
            case .toggleShelf:
                self.shelfController.toggle()
            case .toggleStack:
                self.stackController.toggle()
            case .pasteNextStack:
                self.stackController.pasteNext()
            }
        }

        store.onChange = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.scheduleCoalescedRefresh()
                }
            }
        }
    }

    /// Coalesces bursts of store updates into a single main-thread refresh (~60 Hz).
    private func scheduleCoalescedRefresh() {
        refreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let settings = self.store.settings()
            self.stackController.notifyExternalStoreChange()
            self.syncStackIndicators(settings: settings)
            self.shelfController.reloadData(preserveSelection: true)
        }
        refreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
    }

    private func applySettings(_ settings: AppSettings) {
        L10n.setLanguage(settings.language)
        shelfController.applySettings(settings)
        stackController.applySettings(settings)
        toastController.applySettings(settings)
        settingsController?.applyExternalSettings(settings)
        onboardingController?.applyExternalSettings(settings)
        syncStackIndicators(settings: settings)

        // Register global hotkeys only on startup, after recording suspends them, or when a chord changes.
        let targetHotkeys = (settings.shelfHotkey, settings.stackHotkey, settings.stackPasteNextHotkey)
        let hotkeysChanged: Bool
        if let last = lastRegisteredHotkeys {
            hotkeysChanged = (last.shelf != targetHotkeys.0 || last.stack != targetHotkeys.1 || last.pasteNext != targetHotkeys.2)
        } else {
            hotkeysChanged = true
        }
        if hotkeysChanged {
            _ = registerAndSyncHotkeys(for: settings, notifyOnConflict: true)
        }
        watcher.restartPolling()
    }

    /// Executes a single Carbon hotkey registration pass, pushes status to Settings & Onboarding,
    /// and optionally displays a clickable warning toast when any shortcut conflicts with another app.
    private func registerAndSyncHotkeys(for settings: AppSettings, notifyOnConflict: Bool) -> [HotkeyAction: Bool] {
        let status = hotkeyManager.registerAll(settings: settings)
        lastRegisteredHotkeys = (settings.shelfHotkey, settings.stackHotkey, settings.stackPasteNextHotkey)
        hotkeyRegistrationStatus = status
        settingsController?.updateHotkeyRegistrationStatus(status)
        onboardingController?.updateHotkeyRegistrationStatus(status)

        if notifyOnConflict {
            presentHotkeyConflictToastIfNeeded(for: settings)
        }
        return status
    }

    /// Returns global hotkeys whose latest registration result is `false`, ordered consistently.
    private func conflictedHotkeys(for settings: AppSettings) -> [(action: HotkeyAction, chord: HotkeyChord)] {
        let pairs: [(HotkeyAction, HotkeyChord)] = [
            (.toggleShelf, settings.shelfHotkey),
            (.toggleStack, settings.stackHotkey),
            (.pasteNextStack, settings.stackPasteNextHotkey)
        ]
        return pairs.compactMap { action, chord in
            hotkeyRegistrationStatus[action] == false ? (action, chord) : nil
        }
    }

    /// Displays an actionable warning HUD toast if one or more hotkeys failed to register.
    private func presentHotkeyConflictToastIfNeeded(for settings: AppSettings) {
        let conflicts = conflictedHotkeys(for: settings)
        guard !conflicts.isEmpty else { return }

        let chordsEN = conflicts.map(\.chord.displayString).joined(separator: ", ")
        let chordsZH = conflicts.map(\.chord.displayString).joined(separator: "、")
        toastController.show(
            message: L10n.text(
                "Shortcut conflict (\(chordsEN)) — in use by another app",
                zh: "快捷键冲突（\(chordsZH)）— 已被其他应用占用"
            ),
            style: .warning,
            actionTitle: L10n.text("Change", zh: "去修改"),
            onAction: { [weak self] in
                self?.handleOpenSettings()
            }
        )
    }

    /// Handles cross-process relaunch notifications from secondary ClipJet launch attempts.
    @objc nonisolated private func handleRelaunchNotification(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.handleRelaunchSummon()
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleRelaunchSummon()
                }
            }
        }
    }

    /// Summons the clipboard shelf (and brings forward an open onboarding card) on secondary app launch.
    private func handleRelaunchSummon() {
        guard isStarted else { return }
        if onboardingController.isVisible {
            onboardingController.show()
        }
        shelfController.show()
    }

    /// Converts a Quartz/CoreGraphics window rectangle (top-left origin on the primary display)
    /// into Cocoa global screen coordinates (bottom-left origin on the primary display) and finds
    /// the index of the screen containing its center point (falling back to largest intersection area).
    /// - Parameters:
    ///   - cgWindowBounds: Window bounds reported by `CGWindowListCopyWindowInfo`.
    ///   - screenFrames: Cocoa `NSScreen.frame` values for all connected displays.
    /// - Returns: Zero-based index into `screenFrames`, or `nil` when no display matches.
    public static func screenIndex(forCGWindowBounds cgWindowBounds: CGRect, in screenFrames: [NSRect]) -> Int? {
        guard !screenFrames.isEmpty, cgWindowBounds.width > 0, cgWindowBounds.height > 0 else {
            return nil
        }
        // CoreGraphics Y=0 aligns with the top edge of the primary display (Cocoa origin == .zero).
        let primaryFrame = screenFrames.first(where: { $0.origin == .zero }) ?? screenFrames[0]
        let primaryHeight = primaryFrame.height

        let cocoaRect = NSRect(
            x: cgWindowBounds.origin.x,
            y: primaryHeight - cgWindowBounds.maxY,
            width: cgWindowBounds.width,
            height: cgWindowBounds.height
        )
        let cocoaCenter = NSPoint(x: cocoaRect.midX, y: cocoaRect.midY)

        if let centerMatch = screenFrames.firstIndex(where: { NSMouseInRect(cocoaCenter, $0, false) }) {
            return centerMatch
        }

        // Fall back to the display sharing the largest visible intersection area with the window.
        var bestIndex: Int?
        var bestArea: CGFloat = 0
        for (index, frame) in screenFrames.enumerated() {
            let overlap = frame.intersection(cocoaRect)
            if !overlap.isNull && !overlap.isEmpty {
                let area = overlap.width * overlap.height
                if area > bestArea {
                    bestArea = area
                    bestIndex = index
                }
            }
        }
        return bestIndex
    }

    /// Formats the localized warning HUD message shown when an oversized clipboard image is skipped.
    /// - Parameter bytes: Original raw image payload size in bytes.
    /// - Returns: User-facing warning message including the approximate size in MB.
    public static func formatOversizedImageWarning(bytes: Int) -> String {
        let megabytes = Double(max(bytes, 0)) / (1024.0 * 1024.0)
        let roundedTenths = (megabytes * 10.0).rounded(.up) / 10.0
        let sizeLabel: String
        if roundedTenths >= 100.0 || abs(roundedTenths - roundedTenths.rounded()) < 0.05 {
            sizeLabel = String(format: "%.0f MB", roundedTenths.rounded())
        } else {
            sizeLabel = String(format: "%.1f MB", roundedTenths)
        }
        return L10n.text(
            "Image exceeds 25 MB limit (~\(sizeLabel)), skipped",
            zh: "图片超过 25 MB 限制（约 \(sizeLabel)），已跳过记录"
        )
    }

    /// Builds the menu-bar status icon image, overlaying a restrained top-right red recording dot
    /// when Paste Stack recording mode is active.
    /// - Parameters:
    ///   - paused: Whether clipboard capture is currently paused.
    ///   - isRecordingStack: Whether Paste Stack automatic recording is enabled.
    /// - Returns: Template image when idle, or appearance-aware composite image with red dot while recording.
    public static func makeStatusIconImage(paused: Bool, isRecordingStack: Bool) -> NSImage? {
        let symbolName = paused ? "doc.on.clipboard" : "doc.on.clipboard.fill"
        guard isRecordingStack else {
            let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ClipJet")
                ?? NSImage(systemSymbolName: "paperclip", accessibilityDescription: "ClipJet")
            image?.isTemplate = true
            return image
        }

        let canvasSize = NSSize(width: 22, height: 18)
        let image = NSImage(size: canvasSize, flipped: false) { rect in
            if let symbol = (NSImage(systemSymbolName: symbolName, accessibilityDescription: "ClipJet")
                ?? NSImage(systemSymbolName: "paperclip", accessibilityDescription: "ClipJet"))?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) {
                let symSize = symbol.size
                let symOrigin = NSPoint(
                    x: floor((rect.width - symSize.width) * 0.5) - 1,
                    y: floor((rect.height - symSize.height) * 0.5)
                )
                let symRect = NSRect(origin: symOrigin, size: symSize)
                // Isolate symbol tinting in a transparency layer so `.sourceAtop` never bleeds onto the menu bar.
                if let cgCtx = NSGraphicsContext.current?.cgContext {
                    cgCtx.beginTransparencyLayer(auxiliaryInfo: nil)
                    symbol.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                    NSColor.labelColor.setFill()
                    symRect.fill(using: .sourceAtop)
                    cgCtx.endTransparencyLayer()
                } else {
                    symbol.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                }
            }

            let dotSize: CGFloat = 5.5
            let dotRect = NSRect(
                x: rect.maxX - dotSize - 1.0,
                y: rect.maxY - dotSize - 1.0,
                width: dotSize,
                height: dotSize
            )
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Formats the menu-bar button tooltip summarizing capture pause state, Paste Stack recording state, and queue count.
    /// - Parameters:
    ///   - paused: Whether clipboard capture is currently paused.
    ///   - stackCount: Number of items currently queued in the Paste Stack.
    ///   - isRecordingStack: Whether Paste Stack recording mode is active.
    /// - Returns: Localized status bar tooltip string.
    public static func statusTooltip(paused: Bool, stackCount: Int, isRecordingStack: Bool) -> String {
        var parts: [String] = []
        if paused {
            parts.append(L10n.text("Capture Paused", zh: "已暂停监听"))
        }
        let clampedCount = max(0, stackCount)
        if isRecordingStack {
            if clampedCount > 0 {
                parts.append(L10n.text("Recording Stack · \(clampedCount) queued", zh: "队列录制中 · \(clampedCount) 项"))
            } else {
                parts.append(L10n.text("Recording Stack", zh: "队列录制中"))
            }
        } else if clampedCount > 0 {
            parts.append(L10n.text("Paste Stack · \(clampedCount) queued", zh: "粘贴队列 · \(clampedCount) 项"))
        }

        guard !parts.isEmpty else { return "ClipJet" }
        let joined = parts.joined(separator: " · ")
        return L10n.text("ClipJet (\(joined))", zh: "ClipJet（\(joined)）")
    }

    private func installWorkspaceActivationObserver() {
        guard appActivateObserver == nil else { return }
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = activated?.processIdentifier
            Task { @MainActor [weak self] in
                guard let self, let pid, pid != ProcessInfo.processInfo.processIdentifier else { return }
                self.lastExternalAppPID = pid
            }
        }
    }

    private func captureFrontmostExternalAppPID() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalAppPID = front.processIdentifier
        }
    }

    /// Resolves the target screen for opening the shelf based on `settings.shelfScreenMode`.
    private func resolvePreferredShelfScreen() -> NSScreen? {
        let mode = store.settings().shelfScreenMode
        switch mode {
        case .mouse:
            return screenContainingMouse()
        case .focusedWindow:
            return resolveFocusedWindowScreen() ?? NSScreen.main ?? screenContainingMouse()
        }
    }

    private func screenContainingMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// Locates the display hosting the frontmost external application's topmost visible normal window (layer 0).
    private func resolveFocusedWindowScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let targetPID: pid_t?
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            lastExternalAppPID = front.processIdentifier
            targetPID = front.processIdentifier
        } else {
            targetPID = lastExternalAppPID
        }

        guard let targetPID,
              let windowList = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
              ) as? [[String: Any]] else {
            return nil
        }

        let screenFrames = screens.map(\.frame)
        for info in windowList {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID == targetPID else {
                continue
            }
            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0 else {
                continue
            }
            if let isOnscreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue, !isOnscreen {
                continue
            }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 30,
                  bounds.height >= 30 else {
                continue
            }
            if let idx = Self.screenIndex(forCGWindowBounds: bounds, in: screenFrames) {
                return screens[idx]
            }
        }
        return nil
    }

    /// Synchronizes the Shelf stack badge and menu-bar status icon/tooltip with persisted stack state.
    private func syncStackIndicators(settings: AppSettings? = nil) {
        let resolvedSettings = settings ?? store.settings()
        let state = stackController.currentStackState()
        shelfController.updateStackBadge(count: state.count, isRecording: state.isRecording)
        updateStatusIcon(
            paused: resolvedSettings.capturePaused,
            stackCount: state.count,
            isRecordingStack: state.isRecording
        )
    }

    private func updateStatusIcon(paused: Bool, stackCount: Int, isRecordingStack: Bool) {
        guard let button = statusItem?.button else { return }
        button.image = Self.makeStatusIconImage(paused: paused, isRecordingStack: isRecordingStack)
        button.alphaValue = paused ? 0.45 : 1.0
        button.toolTip = Self.statusTooltip(
            paused: paused,
            stackCount: stackCount,
            isRecordingStack: isRecordingStack
        )
    }

    private func schedulePruning() {
        runPruneInBackground()
        pruneTimer?.invalidate()
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.runPruneInBackground()
            }
        }
    }

    private func runPruneInBackground() {
        let storeRef = store
        DispatchQueue.global(qos: .utility).async {
            _ = try? storeRef.pruneExpiredItems(now: Date())
        }
    }

    // MARK: - Menu Actions

    @objc private func handleToggleShelf() {
        shelfController.toggle()
    }

    @objc private func handleToggleStack() {
        stackController.toggle()
    }

    @objc private func handlePasteNextFromStack() {
        stackController.pasteNext()
    }

    @objc private func handleToggleCapturePaused() {
        store.updateSettings { settings in
            settings.capturePaused.toggle()
        }
        syncStackIndicators()
    }

    /// Surfaces actionable feedback when direct paste falls back to clipboard-only due to missing Accessibility access.
    /// Triggers the macOS system Accessibility prompt at most once per session and shows a clickable HUD action.
    private func handleAccessibilityRequiredForPaste() {
        if !hasPromptedAccessibilityThisSession {
            hasPromptedAccessibilityThisSession = true
            _ = PasteService.isAccessibilityTrusted(prompt: true)
        }
        toastController.show(
            message: L10n.text(
                "Copied — grant Accessibility for direct paste",
                zh: "已复制 — 授予辅助功能权限后可直接粘贴"
            ),
            style: .warning,
            actionTitle: L10n.text("Grant Access", zh: "前往授权"),
            onAction: { [weak self] in
                self?.handleOpenAccessibilitySettings()
            }
        )
    }

    @objc private func handleOpenAccessibilitySettings() {
        _ = PasteService.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func handleClearHistory() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.text("Clear Unpinned History?", zh: "确认清空未固定的历史记录？")
        alert.informativeText = L10n.text("All unpinned clipboard history items will be removed permanently. Pinboard items will be kept.", zh: "所有未加入分类（Pinboard）的历史记录将被永久删除，已固定内容会保留。")
        alert.addButton(withTitle: L10n.text("Clear History", zh: "清空历史"))
        alert.addButton(withTitle: L10n.text("Cancel", zh: "取消"))

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            shelfController.flushPendingDeletions()
            try? store.clearHistory(includePinned: false)
        }
    }

    @objc private func handleSelectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let language = AppLanguage(rawValue: raw) else { return }
        let updated = store.updateSettings { settings in
            settings.language = language
        }
        applySettings(updated)
    }

    @objc private func handleOpenSettings() {
        shelfController.hide(immediate: true)
        settingsController.show(selectedTab: 0)
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
