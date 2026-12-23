import AppKit
import ClipJetCore
import ClipJetSystem

/// Owns the macOS menu bar item and coordinates all ClipJet subsystems:
/// pasteboard watching, pasting, global hotkeys, shelf drawer, Paste Stack,
/// Quick Look previews, Settings, and periodic history pruning.
@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate {
    private let store: ClipJetStore
    private let watcher: PasteboardWatcher
    private let pasteService: PasteService
    private let hotkeyManager: HotkeyManager
    private let thumbCache: ImageThumbCache
    private let shelfController: ShelfPanelController
    private let stackController: PasteStackController
    private let quickLookController: QuickLookController
    private var settingsController: SettingsWindowController!

    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var refreshWorkItem: DispatchWorkItem?
    private var pruneTimer: Timer?
    private var isStarted = false

    /// Wires up ClipJet's menu bar coordinator and all secondary UI controllers.
    /// - Parameter store: Initialized local clipboard store instance.
    public init(store: ClipJetStore) {
        self.store = store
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
        self.quickLookController = QuickLookController(store: store)

        super.init()

        self.settingsController = SettingsWindowController(
            store: store,
            hotkeyManager: hotkeyManager,
            onSettingsChanged: { [weak self] updated in
                self?.applySettings(updated)
            }
        )
        self.menu.delegate = self
    }

    /// Starts menu bar presentation, clipboard watching, global hotkeys, and background pruning.
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        statusItem = item
        updateStatusIcon(paused: store.settings().capturePaused)

        wireCallbacks()
        applySettings(store.settings())
        watcher.start()
        schedulePruning()
    }

    /// Stops clipboard monitoring, global hotkeys, timers, and removes the menu bar icon.
    public func shutdown() {
        guard isStarted else { return }
        isStarted = false

        pruneTimer?.invalidate()
        pruneTimer = nil
        refreshWorkItem?.cancel()
        refreshWorkItem = nil

        store.onChange = nil
        watcher.onCapture = nil
        hotkeyManager.onTrigger = nil

        watcher.stop()
        hotkeyManager.unregisterAll()
        quickLookController.close()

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
            self?.settingsController.show(selectedTab: 0)
        }
        shelfController.onRequestQuickLook = { [weak self] item in
            self?.quickLookController.preview(item: item)
        }
        shelfController.onToast = { _ in
            // Avoid re-entering shelfController.showToast from its own emitted notification.
        }

        watcher.onCapture = { [weak self] payload in
            guard let self else { return }
            _ = try? self.store.capture(payload)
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
            self.updateStatusIcon(paused: settings.capturePaused)
            self.shelfController.reloadData(preserveSelection: true)
            self.stackController.reloadData()
        }
        refreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
    }

    private func applySettings(_ settings: AppSettings) {
        L10n.setLanguage(settings.language)
        updateStatusIcon(paused: settings.capturePaused)
        shelfController.applySettings(settings)
        stackController.applySettings(settings)
        settingsController?.applyExternalSettings(settings)
        _ = hotkeyManager.registerAll(settings: settings)
        watcher.restartPolling()
    }

    private func updateStatusIcon(paused: Bool) {
        guard let button = statusItem?.button else { return }
        let symbolName = paused ? "doc.on.clipboard" : "doc.on.clipboard.fill"
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ClipJet")
            ?? NSImage(systemSymbolName: "paperclip", accessibilityDescription: "ClipJet")
        image?.isTemplate = true
        button.image = image
        button.alphaValue = paused ? 0.45 : 1.0
        button.toolTip = paused ? L10n.text("ClipJet (Capture Paused)", zh: "ClipJet（已暂停监听）") : "ClipJet"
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
        updateStatusIcon(paused: store.settings().capturePaused)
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
        settingsController.show(selectedTab: 0)
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
