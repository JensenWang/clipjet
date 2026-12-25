import AppKit
import ClipJetCore
import ClipJetSystem
import ServiceManagement
import UniformTypeIdentifiers

/// Tabbed native settings window covering global hotkeys, pasting, appearance,
/// privacy exclusions, local storage maintenance, backups, and shortcuts/about details.
@MainActor
public final class SettingsWindowController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    /// Validation outcome returned before persisting a newly recorded global shortcut.
    enum HotkeyValidationResult: Equatable, Sendable {
        /// Shortcut chord is unique across ClipJet's global shortcuts and does not collide with reserved system keys.
        case valid
        /// Shortcut chord duplicates another ClipJet global shortcut action.
        case duplicate(existingAction: HotkeyAction)
        /// Shortcut chord matches a high-risk macOS system or standard editing shortcut.
        case reservedSystemShortcut
    }

    private enum HotkeyTarget {
        case shelf
        case stack
        case stackPasteNext

        var action: HotkeyAction {
            switch self {
            case .shelf: return .toggleShelf
            case .stack: return .toggleStack
            case .stackPasteNext: return .pasteNextStack
            }
        }
    }

    /// Exact-match high-risk macOS system and standard editing shortcuts blocked from global binding.
    /// Combinations carrying additional modifiers (such as ⌘⇧V, ⌘⌥V, or ⌘⌥⇧C) remain allowed.
    private static let reservedSystemChords: [(keyCode: UInt32, carbonModifiers: UInt32)] = {
        let cmd: UInt32 = 0x0100
        let cmdShift: UInt32 = 0x0100 | 0x0200
        return [
            (8, cmd),      // ⌘C
            (9, cmd),      // ⌘V
            (7, cmd),      // ⌘X
            (0, cmd),      // ⌘A
            (6, cmd),      // ⌘Z
            (6, cmdShift), // ⌘⇧Z
            (12, cmd),     // ⌘Q
            (13, cmd),     // ⌘W
            (4, cmd),      // ⌘H
            (46, cmd),     // ⌘M
            (48, cmd),     // ⌘Tab
            (49, cmd)      // ⌘Space
        ]
    }()

    private static let maxHistoryOptions: [(titleEN: String, titleZH: String, value: Int)] = [
        ("5,000", "5,000", 5_000),
        ("10,000", "10,000", 10_000),
        ("50,000", "50,000", 50_000),
        ("100,000", "100,000", 100_000),
        ("Unlimited", "不限数量", 0)
    ]

    private static let excludedCellID = NSUserInterfaceItemIdentifier("ExcludedAppCell")

    private let store: ClipJetStore
    private let hotkeyManager: HotkeyManager
    private let onSettingsChanged: (AppSettings) -> Void

    /// Optional hook invoked right before clearing unpinned history (e.g. to flush pending soft deletions).
    public var onBeforeClearHistory: (() -> Void)?
    /// Optional hook invoked when shortcut recording temporarily unregisters global hotkeys.
    public var onHotkeysSuspended: (() -> Void)?
    /// Optional hook invoked when recording is cancelled to restore global hotkeys through the coordinator.
    public var onRestoreHotkeys: (() -> [HotkeyAction: Bool])?

    /// Latest per-action global hotkey registration status (`false` indicates a system/app conflict).
    public private(set) var hotkeyRegistrationStatus: [HotkeyAction: Bool]
    /// Whether a background storage maintenance or backup operation is currently running.
    public private(set) var isMaintenanceRunning = false

    private let window: NSWindow
    private let tabView = NSTabView()

    private var settings: AppSettings
    private var recordingTarget: HotkeyTarget?
    private var keyMonitor: Any?
    private var hotkeyStatusUpdatedDuringCommit = false
    private var hotkeyValidationError: (chord: HotkeyChord, result: HotkeyValidationResult)?

    // General controls
    private let languagePopup = NSPopUpButton()
    private let shelfHotkeyButton = NSButton(title: "", target: nil, action: nil)
    private let stackHotkeyButton = NSButton(title: "", target: nil, action: nil)
    private let stackPasteNextHotkeyButton = NSButton(title: "", target: nil, action: nil)
    private let shelfConflictLabel = NSTextField(labelWithString: "")
    private let stackConflictLabel = NSTextField(labelWithString: "")
    private let stackPasteNextConflictLabel = NSTextField(labelWithString: "")
    private let hotkeyValidationErrorLabel = NSTextField(wrappingLabelWithString: "")
    private let directPasteCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let accessibilityDot = NSView()
    private let accessibilityLabel = NSTextField(labelWithString: "")
    private let accessibilityButton = NSButton(title: "", target: nil, action: nil)
    private let alwaysPlainCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let soundEffectsCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let launchAtLoginCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let pollSlider = NSSlider(value: 150, minValue: 50, maxValue: 500, target: nil, action: nil)
    private let pollValueLabel = NSTextField(labelWithString: "150 ms")

    // Appearance controls
    private let edgeSegmented = NSSegmentedControl(labels: ["", ""], trackingMode: .selectOne, target: nil, action: nil)
    private let screenModeSegmented = NSSegmentedControl(labels: ["", ""], trackingMode: .selectOne, target: nil, action: nil)
    private let cardSizeSegmented = NSSegmentedControl(labels: ["", "", ""], trackingMode: .selectOne, target: nil, action: nil)
    private let themeSegmented = NSSegmentedControl(labels: ["", "", ""], trackingMode: .selectOne, target: nil, action: nil)
    private let instantShowCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    // Privacy controls
    private let sensitiveMarkersCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let passwordManagersCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let excludedTableView = NSTableView()
    private let removeExcludedButton = NSButton(title: "−", target: nil, action: nil)

    // Storage controls
    private let retentionPopup = NSPopUpButton()
    private let maxHistoryPopup = NSPopUpButton()
    private let statTotalItems = NSTextField(labelWithString: "0")
    private let statPinnedItems = NSTextField(labelWithString: "0")
    private let statPinboards = NSTextField(labelWithString: "0")
    private let statHotIndex = NSTextField(labelWithString: "0")
    private let statDBSize = NSTextField(labelWithString: "0 B")
    private let statBlobSize = NSTextField(labelWithString: "0 B")
    private let statThumbSize = NSTextField(labelWithString: "0 B")
    private let pruneButton = NSButton(title: "", target: nil, action: nil)
    private let vacuumButton = NSButton(title: "", target: nil, action: nil)
    private let exportButton = NSButton(title: "", target: nil, action: nil)
    private let importButton = NSButton(title: "", target: nil, action: nil)
    private let clearButton = NSButton(title: "", target: nil, action: nil)
    private let storageProgressIndicator = NSProgressIndicator()
    private let storageStatusLabel = NSTextField(labelWithString: "")

    // Shortcut cheat sheet labels synced with active hotkeys
    private let cheatShelfLabel = NSTextField(labelWithString: "")
    private let cheatStackLabel = NSTextField(labelWithString: "")
    private let cheatStackPasteNextLabel = NSTextField(labelWithString: "")

    /// Creates the tabbed ClipJet Settings window controller.
    /// - Parameters:
    ///   - store: Store holding persisted preferences, exclusions, and storage maintenance APIs.
    ///   - hotkeyManager: Manager used to suspend/re-register global shortcuts while recording.
    ///   - hotkeyRegistrationStatus: Initial per-action registration results used to render conflict warnings.
    ///   - onSettingsChanged: Callback fired whenever a preference is updated.
    public init(
        store: ClipJetStore,
        hotkeyManager: HotkeyManager,
        hotkeyRegistrationStatus: [HotkeyAction: Bool] = [:],
        onSettingsChanged: @escaping (AppSettings) -> Void
    ) {
        self.store = store
        self.hotkeyManager = hotkeyManager
        self.hotkeyRegistrationStatus = hotkeyRegistrationStatus
        self.onSettingsChanged = onSettingsChanged
        self.settings = store.settings()
        L10n.setLanguage(self.settings.language)

        self.window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )

        super.init()
        configureWindow()
        buildTabs()
        syncAllControls()
    }

    /// Validates a newly recorded global shortcut chord against ClipJet's other global shortcuts
    /// and high-risk macOS system/editing shortcuts (exact modifier match only).
    /// - Parameters:
    ///   - chord: Candidate recorded shortcut chord.
    ///   - action: Target global hotkey action being rebound.
    ///   - settings: Current persisted settings providing the other two global shortcut chords.
    /// - Returns: `.valid` when safe to persist, or a specific rejection reason.
    static func validateRecordedHotkey(
        _ chord: HotkeyChord,
        for action: HotkeyAction,
        settings: AppSettings
    ) -> HotkeyValidationResult {
        if reservedSystemChords.contains(where: { $0.keyCode == chord.keyCode && $0.carbonModifiers == chord.carbonModifiers }) {
            return .reservedSystemShortcut
        }

        let existing: [(HotkeyAction, HotkeyChord)] = [
            (.toggleShelf, settings.shelfHotkey),
            (.toggleStack, settings.stackHotkey),
            (.pasteNextStack, settings.stackPasteNextHotkey)
        ]
        for (otherAction, otherChord) in existing where otherAction != action {
            if otherChord.keyCode == chord.keyCode && otherChord.carbonModifiers == chord.carbonModifiers {
                return .duplicate(existingAction: otherAction)
            }
        }

        return .valid
    }

    /// Shows the Settings window, activating the requested tab index.
    /// - Parameter selectedTab: Zero-based tab index (`0` General .. `4` Shortcuts & About).
    public func show(selectedTab: Int = 0) {
        hotkeyValidationError = nil
        settings = store.settings()
        L10n.setLanguage(settings.language)
        rebuildTabs(preservingSelectedIndex: selectedTab)
        syncAllControls()
        refreshStorageStats()
        refreshAccessibilityStatus()

        let clamped = max(0, min(selectedTab, max(tabView.numberOfTabViewItems - 1, 0)))
        if tabView.numberOfTabViewItems > 0 {
            tabView.selectTabViewItem(at: clamped)
        }

        Theme.applyAppearance(settings.appearanceMode, to: window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Refreshes window chrome and controls when settings (such as language or appearance) change externally.
    /// - Parameter updated: Latest persisted settings snapshot.
    public func applyExternalSettings(_ updated: AppSettings) {
        let languageChanged = (settings.language != updated.language)
        settings = updated
        Theme.applyAppearance(updated.appearanceMode, to: window)
        if languageChanged {
            let currentTab = tabView.selectedTabViewItem.map { tabView.indexOfTabViewItem($0) } ?? 0
            rebuildTabs(preservingSelectedIndex: currentTab)
        }
        syncAllControls()
        if window.isVisible {
            refreshStorageStats()
            refreshAccessibilityStatus()
        }
    }

    /// Updates the per-shortcut conflict indicators on the General tab from fresh registration results.
    /// - Parameter status: Dictionary mapping each `HotkeyAction` to whether registration succeeded.
    public func updateHotkeyRegistrationStatus(_ status: [HotkeyAction: Bool]) {
        hotkeyRegistrationStatus = status
        hotkeyStatusUpdatedDuringCommit = true
        syncHotkeyConflictIndicators()
    }

    // MARK: - NSWindowDelegate

    /// Stops any active shortcut-recording monitor and restores global hotkeys when closing.
    public func windowWillClose(_ notification: Notification) {
        hotkeyValidationError = nil
        stopRecordingHotkey(restoreRegistration: true)
    }

    /// Re-checks Accessibility trust whenever the user returns from System Settings.
    public func windowDidBecomeKey(_ notification: Notification) {
        refreshAccessibilityStatus()
    }

    // MARK: - NSTableViewDataSource & Delegate (Excluded Apps)

    /// Returns the number of user-configured excluded applications.
    public func numberOfRows(in tableView: NSTableView) -> Int {
        settings.excludedApps.count
    }

    /// Renders each excluded application with icon, display name, and bundle identifier.
    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard settings.excludedApps.indices.contains(row) else { return nil }
        let app = settings.excludedApps[row]
        let cell = (tableView.makeView(withIdentifier: Self.excludedCellID, owner: self) as? ExcludedAppCellView)
            ?? ExcludedAppCellView(identifier: Self.excludedCellID)
        cell.configure(app: app)
        return cell
    }

    /// Updates the Remove button enabled state when the excluded apps selection changes.
    public func tableViewSelectionDidChange(_ notification: Notification) {
        removeExcludedButton.isEnabled = (excludedTableView.selectedRow >= 0)
    }

    // MARK: - Window & Tabs

    private func configureWindow() {
        window.title = L10n.text("ClipJet Settings", zh: "ClipJet 设置")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        tabView.translatesAutoresizingMaskIntoConstraints = false
        guard let contentView = window.contentView else { return }
        contentView.addSubview(tabView)
        NSLayoutConstraint.activate([
            tabView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            tabView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            tabView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            tabView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16)
        ])
    }

    private func buildTabs() {
        window.title = L10n.text("ClipJet Settings", zh: "ClipJet 设置")
        tabView.addTabViewItem(makeTab(label: L10n.text("General", zh: "通用"), view: buildGeneralTab()))
        tabView.addTabViewItem(makeTab(label: L10n.text("Appearance", zh: "外观"), view: buildAppearanceTab()))
        tabView.addTabViewItem(makeTab(label: L10n.text("Privacy", zh: "隐私"), view: buildPrivacyTab()))
        tabView.addTabViewItem(makeTab(label: L10n.text("Storage", zh: "存储"), view: buildStorageTab()))
        tabView.addTabViewItem(makeTab(label: L10n.text("Shortcuts & About", zh: "快捷键与关于"), view: buildShortcutsAndAboutTab()))
    }

    /// Rebuilds all tab views cleanly so live language changes re-label every control without restarting.
    private func rebuildTabs(preservingSelectedIndex index: Int) {
        let existingItems = tabView.tabViewItems
        for item in existingItems {
            tabView.removeTabViewItem(item)
        }
        // Reset table columns so rebuilding Privacy tab does not append duplicate columns.
        while let lastColumn = excludedTableView.tableColumns.last {
            excludedTableView.removeTableColumn(lastColumn)
        }
        buildTabs()
        let clamped = max(0, min(index, max(tabView.numberOfTabViewItems - 1, 0)))
        if tabView.numberOfTabViewItems > 0 {
            tabView.selectTabViewItem(at: clamped)
        }
    }

    private func makeTab(label: String, view: NSView) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: label)
        item.label = label
        item.view = view
        return item
    }

    // MARK: - Tab 1: General

    private func buildGeneralTab() -> NSView {
        let container = makeTabStack()

        let resetButton = NSButton(title: L10n.text("Reset Defaults", zh: "恢复默认"), target: self, action: #selector(handleResetHotkeys))
        resetButton.bezelStyle = .rounded
        resetButton.controlSize = .small

        configureHotkeyButton(shelfHotkeyButton, action: #selector(handleRecordShelfHotkey))
        configureHotkeyButton(stackHotkeyButton, action: #selector(handleRecordStackHotkey))
        configureHotkeyButton(stackPasteNextHotkeyButton, action: #selector(handleRecordStackPasteNextHotkey))

        hotkeyValidationErrorLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        hotkeyValidationErrorLabel.textColor = .systemRed
        hotkeyValidationErrorLabel.preferredMaxLayoutWidth = 490

        let hotkeyBox = makeSectionBox(title: L10n.text("Global Shortcuts", zh: "全局快捷键"), content: [
            makeHotkeyRow(L10n.text("Show / Hide Shelf", zh: "打开 / 收起面板"), shelfHotkeyButton, shelfConflictLabel),
            makeHotkeyRow(L10n.text("Toggle Paste Stack", zh: "切换粘贴队列"), stackHotkeyButton, stackConflictLabel),
            makeHotkeyRow(L10n.text("Stack Paste Next", zh: "粘贴队列下一项"), stackPasteNextHotkeyButton, stackPasteNextConflictLabel),
            makeLabeledRow("", resetButton),
            hotkeyValidationErrorLabel
        ])

        directPasteCheckbox.title = L10n.text("Direct Paste (simulate ⌘V into target app)", zh: "直接粘贴（向当前应用模拟 ⌘V）")
        directPasteCheckbox.target = self
        directPasteCheckbox.action = #selector(handleDirectPasteChanged)

        accessibilityDot.wantsLayer = true
        accessibilityDot.layer?.cornerRadius = 5
        accessibilityDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            accessibilityDot.widthAnchor.constraint(equalToConstant: 10),
            accessibilityDot.heightAnchor.constraint(equalToConstant: 10)
        ])
        accessibilityLabel.font = .systemFont(ofSize: 12)

        accessibilityButton.bezelStyle = .rounded
        accessibilityButton.controlSize = .small
        accessibilityButton.target = self
        accessibilityButton.action = #selector(handleAccessibilityButtonClicked)

        let axRow = NSStackView(views: [accessibilityDot, accessibilityLabel, NSView(), accessibilityButton])
        axRow.orientation = .horizontal
        axRow.alignment = .centerY
        axRow.spacing = 6

        alwaysPlainCheckbox.title = L10n.text("Always Paste Plain Text", zh: "始终粘贴为纯文本")
        alwaysPlainCheckbox.target = self
        alwaysPlainCheckbox.action = #selector(handleAlwaysPlainChanged)

        soundEffectsCheckbox.title = L10n.text("Play Sound Effects on Paste", zh: "粘贴时播放提示音")
        soundEffectsCheckbox.target = self
        soundEffectsCheckbox.action = #selector(handleSoundEffectsChanged)

        let pastingBox = makeSectionBox(title: L10n.text("Pasting Behavior", zh: "粘贴行为"), content: [
            directPasteCheckbox,
            axRow,
            alwaysPlainCheckbox,
            soundEffectsCheckbox
        ])

        languagePopup.removeAllItems()
        for lang in AppLanguage.allCases {
            languagePopup.addItem(withTitle: L10n.label(for: lang))
        }
        languagePopup.target = self
        languagePopup.action = #selector(handleLanguageChanged)

        launchAtLoginCheckbox.title = L10n.text("Launch at Login", zh: "开机自动启动")
        launchAtLoginCheckbox.target = self
        launchAtLoginCheckbox.action = #selector(handleLaunchAtLoginChanged)

        pollSlider.isContinuous = true
        pollSlider.target = self
        pollSlider.action = #selector(handlePollIntervalChanged)
        pollSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true

        pollValueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        pollValueLabel.textColor = .secondaryLabelColor
        pollValueLabel.widthAnchor.constraint(equalToConstant: 58).isActive = true

        let pollStack = NSStackView(views: [pollSlider, pollValueLabel])
        pollStack.orientation = .horizontal
        pollStack.alignment = .centerY
        pollStack.spacing = 8

        let quitGeneralButton = NSButton(title: L10n.text("Quit ClipJet", zh: "退出 ClipJet"), target: self, action: #selector(handleQuitApp))
        quitGeneralButton.bezelStyle = .rounded
        quitGeneralButton.controlSize = .small
        quitGeneralButton.contentTintColor = .systemRed

        let launchRow = NSStackView(views: [launchAtLoginCheckbox, NSView(), quitGeneralButton])
        launchRow.orientation = .horizontal
        launchRow.alignment = .centerY
        launchRow.spacing = 8

        let systemBox = makeSectionBox(title: L10n.text("System & Language", zh: "系统与语言"), content: [
            makeLabeledRow(L10n.text("Language", zh: "界面语言"), languagePopup),
            launchRow,
            makeLabeledRow(L10n.text("Polling Interval", zh: "剪贴板轮询间隔"), pollStack)
        ])

        container.addArrangedSubview(hotkeyBox)
        container.addArrangedSubview(pastingBox)
        container.addArrangedSubview(systemBox)
        container.addArrangedSubview(NSView())
        hotkeyBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        pastingBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        systemBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        return container
    }

    // MARK: - Tab 2: Appearance

    private func buildAppearanceTab() -> NSView {
        let container = makeTabStack()

        edgeSegmented.setLabel(L10n.label(for: .bottom), forSegment: 0)
        edgeSegmented.setLabel(L10n.label(for: .top), forSegment: 1)
        edgeSegmented.target = self
        edgeSegmented.action = #selector(handleEdgeChanged)

        screenModeSegmented.setLabel(L10n.label(for: .mouse), forSegment: 0)
        screenModeSegmented.setLabel(L10n.label(for: .focusedWindow), forSegment: 1)
        screenModeSegmented.target = self
        screenModeSegmented.action = #selector(handleScreenModeChanged)

        cardSizeSegmented.setLabel(L10n.label(for: .compact), forSegment: 0)
        cardSizeSegmented.setLabel(L10n.label(for: .normal), forSegment: 1)
        cardSizeSegmented.setLabel(L10n.label(for: .large), forSegment: 2)
        cardSizeSegmented.target = self
        cardSizeSegmented.action = #selector(handleCardSizeChanged)

        themeSegmented.setLabel(L10n.label(for: AppearanceMode.system), forSegment: 0)
        themeSegmented.setLabel(L10n.label(for: .light), forSegment: 1)
        themeSegmented.setLabel(L10n.label(for: .dark), forSegment: 2)
        themeSegmented.target = self
        themeSegmented.action = #selector(handleThemeChanged)

        instantShowCheckbox.title = L10n.text("Instant Show (Zero Animation)", zh: "瞬时弹出（关闭动画）")
        instantShowCheckbox.target = self
        instantShowCheckbox.action = #selector(handleInstantShowChanged)

        let layoutBox = makeSectionBox(title: L10n.text("Shelf Layout", zh: "面板布局"), content: [
            makeLabeledRow(L10n.text("Shelf Edge", zh: "停靠位置"), edgeSegmented),
            makeCaption(L10n.text(
                "Anchors the horizontal shelf strip to the bottom or top of the active screen.",
                zh: "将横向剪贴板面板停靠在当前屏幕底部或顶部。"
            )),
            makeLabeledRow(L10n.text("Display Screen", zh: "呼出屏幕"), screenModeSegmented),
            makeCaption(L10n.text(
                "Choose whether the shelf opens on the mouse display or the active window's display.",
                zh: "选择呼出面板时优先跟随鼠标所在屏幕，或当前焦点窗口所在屏幕。"
            )),
            makeLabeledRow(L10n.text("Card Size", zh: "卡片尺寸"), cardSizeSegmented),
            makeCaption(L10n.text(
                "Adjusts card width and preview density inside the shelf.",
                zh: "调整面板内卡片的宽度和预览密度。"
            ))
        ])

        let styleBox = makeSectionBox(title: L10n.text("Theme & Motion", zh: "主题与动效"), content: [
            makeLabeledRow(L10n.text("Appearance", zh: "外观模式"), themeSegmented),
            instantShowCheckbox,
            makeCaption(L10n.text(
                "Skips slide and fade animations for immediate keyboard-driven recall.",
                zh: "跳过滑入与淡入动画，实现零延迟键盘呼出。"
            ))
        ])

        container.addArrangedSubview(layoutBox)
        container.addArrangedSubview(styleBox)
        container.addArrangedSubview(NSView())
        layoutBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        styleBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        return container
    }

    // MARK: - Tab 3: Privacy

    private func buildPrivacyTab() -> NSView {
        let container = makeTabStack()

        sensitiveMarkersCheckbox.title = L10n.text("Ignore Concealed / Transient Pasteboard Markers", zh: "忽略敏感 / 临时剪贴板标记")
        sensitiveMarkersCheckbox.target = self
        sensitiveMarkersCheckbox.action = #selector(handleSensitiveMarkersChanged)

        passwordManagersCheckbox.title = L10n.text("Ignore Built-in Password Managers", zh: "自动忽略内置密码管理器列表")
        passwordManagersCheckbox.target = self
        passwordManagersCheckbox.action = #selector(handlePasswordManagersChanged)

        let defaultCount = PrivacyRules.defaultExcludedApps().count
        let rulesBox = makeSectionBox(title: L10n.text("Automatic Exclusions", zh: "自动忽略规则"), content: [
            sensitiveMarkersCheckbox,
            makeCaption(L10n.text(
                "Skips items tagged ConcealedType or TransientType by macOS apps.",
                zh: "自动跳过带有 ConcealedType 或 TransientType 标记的内容。"
            )),
            passwordManagersCheckbox,
            makeCaption(L10n.text(
                "Automatically ignores \(defaultCount) common password managers and keychain tools.",
                zh: "自动忽略 \(defaultCount) 款常见密码管理器及钥匙串应用。"
            ))
        ])

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ExcludedColumn"))
        column.resizingMask = .autoresizingMask
        excludedTableView.addTableColumn(column)
        excludedTableView.headerView = nil
        excludedTableView.rowHeight = 36
        excludedTableView.dataSource = self
        excludedTableView.delegate = self

        let scrollView = NSScrollView()
        scrollView.documentView = excludedTableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.heightAnchor.constraint(equalToConstant: 175).isActive = true

        let addButton = NSButton(title: "+", target: self, action: #selector(handleAddExcludedClicked(_:)))
        addButton.bezelStyle = .rounded
        addButton.controlSize = .small

        removeExcludedButton.bezelStyle = .rounded
        removeExcludedButton.controlSize = .small
        removeExcludedButton.isEnabled = false
        removeExcludedButton.target = self
        removeExcludedButton.action = #selector(handleRemoveExcludedClicked)

        let buttonsRow = NSStackView(views: [addButton, removeExcludedButton, NSView()])
        buttonsRow.orientation = .horizontal
        buttonsRow.spacing = 6

        let appsBox = makeSectionBox(title: L10n.text("Excluded Applications", zh: "自定义忽略应用"), content: [
            scrollView,
            buttonsRow
        ])

        container.addArrangedSubview(rulesBox)
        container.addArrangedSubview(appsBox)
        container.addArrangedSubview(NSView())
        rulesBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        appsBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        return container
    }

    // MARK: - Tab 4: Storage

    private func buildStorageTab() -> NSView {
        let container = makeTabStack()

        retentionPopup.removeAllItems()
        for policy in RetentionPolicy.allCases {
            retentionPopup.addItem(withTitle: L10n.label(for: policy))
        }
        retentionPopup.target = self
        retentionPopup.action = #selector(handleRetentionChanged)

        maxHistoryPopup.removeAllItems()
        for option in Self.maxHistoryOptions {
            maxHistoryPopup.addItem(withTitle: L10n.text(option.titleEN, zh: option.titleZH))
        }
        maxHistoryPopup.target = self
        maxHistoryPopup.action = #selector(handleMaxHistoryChanged)

        let policyBox = makeSectionBox(title: L10n.text("Retention Policy", zh: "保留策略"), content: [
            makeLabeledRow(L10n.text("Keep Unpinned Items", zh: "未固定历史保留时长"), retentionPopup),
            makeLabeledRow(L10n.text("Max History Count", zh: "最大历史条数"), maxHistoryPopup)
        ])

        let refreshStatsButton = NSButton(title: L10n.text("Refresh", zh: "刷新"), target: self, action: #selector(handleRefreshStats))
        refreshStatsButton.bezelStyle = .rounded
        refreshStatsButton.controlSize = .small

        let statsGrid = NSGridView(views: [
            [makeMutedLabel(L10n.text("Total Items", zh: "总条目")), statTotalItems, makeMutedLabel(L10n.text("Database Size", zh: "数据库大小")), statDBSize],
            [makeMutedLabel(L10n.text("Pinned Items", zh: "已固定")), statPinnedItems, makeMutedLabel(L10n.text("Blobs Size", zh: "大文件缓存")), statBlobSize],
            [makeMutedLabel(L10n.text("Pinboards", zh: "分类数")), statPinboards, makeMutedLabel(L10n.text("Thumbnails", zh: "缩略图")), statThumbSize],
            [makeMutedLabel(L10n.text("Hot Index", zh: "内存热索引")), statHotIndex, NSView(), refreshStatsButton]
        ])
        statsGrid.rowSpacing = 6
        statsGrid.columnSpacing = 14
        statsGrid.column(at: 0).xPlacement = .leading
        statsGrid.column(at: 1).xPlacement = .trailing
        statsGrid.column(at: 2).xPlacement = .leading
        statsGrid.column(at: 3).xPlacement = .trailing

        for label in [statTotalItems, statPinnedItems, statPinboards, statHotIndex, statDBSize, statBlobSize, statThumbSize] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        }

        let statsBox = makeSectionBox(title: L10n.text("Local Storage Statistics", zh: "本地存储统计"), content: [statsGrid])

        pruneButton.title = L10n.text("Prune Expired", zh: "清理过期项")
        pruneButton.target = self
        pruneButton.action = #selector(handlePruneClicked)

        vacuumButton.title = L10n.text("Compact DB (VACUUM)", zh: "压缩数据库 (VACUUM)")
        vacuumButton.target = self
        vacuumButton.action = #selector(handleVacuumClicked)

        exportButton.title = L10n.text("Export Backup (JSON)…", zh: "导出备份 (JSON)…")
        exportButton.target = self
        exportButton.action = #selector(handleExportBackupClicked)

        importButton.title = L10n.text("Import Backup (JSON)…", zh: "导入备份 (JSON)…")
        importButton.target = self
        importButton.action = #selector(handleImportBackupClicked)

        clearButton.title = L10n.text("Clear Unpinned History", zh: "清空未固定历史")
        clearButton.target = self
        clearButton.action = #selector(handleClearHistoryClicked)

        for btn in [pruneButton, vacuumButton, exportButton, importButton, clearButton] {
            btn.bezelStyle = .rounded
            btn.isEnabled = !isMaintenanceRunning
        }
        clearButton.contentTintColor = .systemRed

        let row1 = NSStackView(views: [pruneButton, vacuumButton, NSView()])
        row1.spacing = 8
        let row2 = NSStackView(views: [exportButton, importButton, NSView()])
        row2.spacing = 8
        let row3 = NSStackView(views: [clearButton, NSView()])
        row3.spacing = 8

        storageProgressIndicator.style = .spinning
        storageProgressIndicator.controlSize = .small
        storageProgressIndicator.isDisplayedWhenStopped = false
        storageProgressIndicator.setContentHuggingPriority(.required, for: .horizontal)
        if isMaintenanceRunning {
            storageProgressIndicator.startAnimation(nil)
        } else {
            storageProgressIndicator.stopAnimation(nil)
        }

        storageStatusLabel.font = .systemFont(ofSize: 11.5)
        storageStatusLabel.textColor = .secondaryLabelColor
        storageStatusLabel.lineBreakMode = .byTruncatingTail
        storageStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let statusRow = NSStackView(views: [storageProgressIndicator, storageStatusLabel, NSView()])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6

        let actionsBox = makeSectionBox(title: L10n.text("Maintenance & Backups", zh: "维护与备份"), content: [row1, row2, row3, statusRow])

        container.addArrangedSubview(policyBox)
        container.addArrangedSubview(statsBox)
        container.addArrangedSubview(actionsBox)
        container.addArrangedSubview(NSView())
        policyBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        statsBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        actionsBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        return container
    }

    // MARK: - Tab 5: Shortcuts & About

    private func buildShortcutsAndAboutTab() -> NSView {
        let container = makeTabStack()

        for label in [cheatShelfLabel, cheatStackLabel, cheatStackPasteNextLabel] {
            label.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
            label.textColor = .labelColor
        }

        let grid = NSGridView(views: [
            [cheatShelfLabel, makeMutedLabel(L10n.text("Show / hide the clipboard shelf", zh: "打开 / 收起剪贴板面板"))],
            [cheatStackLabel, makeMutedLabel(L10n.text("Toggle the floating Paste Stack", zh: "打开 / 收起粘贴队列悬浮窗"))],
            [cheatStackPasteNextLabel, makeMutedLabel(L10n.text("Paste next item from Paste Stack", zh: "从粘贴队列弹出并粘贴下一项"))],
            [makeKeycapLabel("⌘F"), makeMutedLabel(L10n.text("Focus Power Search input", zh: "聚焦搜索框"))],
            [makeKeycapLabel("↓ / Tab"), makeMutedLabel(L10n.text("Move focus from search to cards", zh: "从搜索框进入卡片区"))],
            [makeKeycapLabel("← / →"), makeMutedLabel(L10n.text("Navigate cards inside the shelf", zh: "在面板中左右切换卡片"))],
            [makeKeycapLabel("Shift + ← / →"), makeMutedLabel(L10n.text("Multi-select adjacent cards", zh: "多选相邻卡片"))],
            [makeKeycapLabel("Enter / ⇧Enter"), makeMutedLabel(L10n.text("Paste item / paste as plain text", zh: "粘贴选中项 / 纯文本粘贴"))],
            [makeKeycapLabel("⌘1 – ⌘9"), makeMutedLabel(L10n.text("Quick-paste visible card by index", zh: "快速粘贴第 1–9 张可见卡片"))],
            [makeKeycapLabel("⌘C"), makeMutedLabel(L10n.text("Copy card without closing shelf", zh: "仅复制选中卡片（不关闭面板）"))],
            [makeKeycapLabel("Space / ⌘Y"), makeMutedLabel(L10n.text("Open Quick Look preview", zh: "打开快速预览"))],
            [makeKeycapLabel("⌘P"), makeMutedLabel(L10n.text("Pin / assign card to a pinboard", zh: "固定或加入分类标签"))],
            [makeKeycapLabel("⌘⇧S"), makeMutedLabel(L10n.text("Add selected card(s) to Paste Stack", zh: "将选中卡片加入粘贴队列"))],
            [makeKeycapLabel("⌘[ / ⌘]"), makeMutedLabel(L10n.text("Switch pinboard category tabs", zh: "切换分类标签"))],
            [makeKeycapLabel("⌘Delete"), makeMutedLabel(L10n.text("Delete selected card(s)", zh: "删除选中卡片"))],
            [makeKeycapLabel("⌘Z"), makeMutedLabel(L10n.text("Undo recent card deletion", zh: "撤销删除"))],
            [makeKeycapLabel("Esc"), makeMutedLabel(L10n.text("Clear search/filter/selection or close", zh: "逐级清空搜索、筛选、多选或关闭"))],
            [makeKeycapLabel("↑ / ↓"), makeMutedLabel(L10n.text("Paste Stack: move selection up / down", zh: "粘贴队列：上下切换选中条目"))],
            [makeKeycapLabel("Return / ⇧Return"), makeMutedLabel(L10n.text("Paste Stack: paste selected item / plain text", zh: "粘贴队列：粘贴选中项 / 纯文本粘贴"))],
            [makeKeycapLabel("Delete"), makeMutedLabel(L10n.text("Paste Stack: remove selected item", zh: "粘贴队列：移除选中条目"))],
            [makeKeycapLabel("Space"), makeMutedLabel(L10n.text("Paste Stack: Quick Look selected item", zh: "粘贴队列：快速预览选中条目"))],
            [makeKeycapLabel("Esc (Stack)"), makeMutedLabel(L10n.text("Paste Stack: clear selection or close panel", zh: "粘贴队列：取消选中或关闭浮窗"))],
            [makeKeycapLabel("⌘Q"), makeMutedLabel(L10n.text("Quit ClipJet", zh: "退出 ClipJet"))]
        ])
        grid.rowSpacing = 5
        grid.columnSpacing = 18
        grid.translatesAutoresizingMaskIntoConstraints = false

        // Wrap the expanded shortcut table in a flipped scroll view so top items appear first and never clip.
        let documentView = FlippedShortcutsDocumentView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 2),
            grid.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 2),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: documentView.trailingAnchor, constant: -8),
            grid.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -2)
        ])

        let shortcutsScrollView = NSScrollView()
        shortcutsScrollView.documentView = documentView
        shortcutsScrollView.hasVerticalScroller = true
        shortcutsScrollView.autohidesScrollers = true
        shortcutsScrollView.drawsBackground = false
        shortcutsScrollView.borderType = .noBorder
        shortcutsScrollView.translatesAutoresizingMaskIntoConstraints = false
        shortcutsScrollView.heightAnchor.constraint(equalToConstant: 244).isActive = true
        documentView.widthAnchor.constraint(equalTo: shortcutsScrollView.contentView.widthAnchor).isActive = true

        let shortcutsBox = makeSectionBox(title: L10n.text("Keyboard Shortcuts", zh: "快捷键说明"), content: [shortcutsScrollView])

        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.1.0"
        let appIconImage = NSApp.applicationIconImage
            ?? NSImage(systemSymbolName: "doc.on.clipboard.fill", accessibilityDescription: "ClipJet")
            ?? NSImage()
        let iconView = NSImageView(image: appIconImage)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 52),
            iconView.heightAnchor.constraint(equalToConstant: 52)
        ])

        let appTitle = NSTextField(labelWithString: "ClipJet \(version)")
        appTitle.font = .systemFont(ofSize: 16, weight: .bold)

        let licenseLabel = NSTextField(labelWithString: L10n.text(
            "Open-source macOS clipboard manager · MIT License",
            zh: "开源 macOS 剪贴板管理工具 · MIT 协议"
        ))
        licenseLabel.font = .systemFont(ofSize: 12)
        licenseLabel.textColor = .secondaryLabelColor

        let privacyLabel = NSTextField(wrappingLabelWithString: L10n.text(
            "100% local-only by design: all history, blobs, and pinboards stay on this Mac. Zero network calls, zero telemetry, zero cloud sync.",
            zh: "纯本地存储设计：所有历史记录、大文件缓存与分类均仅保存在本机。无联网请求、无遥测、无云同步。"
        ))
        privacyLabel.font = .systemFont(ofSize: 11.5)
        privacyLabel.textColor = .tertiaryLabelColor
        privacyLabel.preferredMaxLayoutWidth = 420

        let aboutTextStack = NSStackView(views: [appTitle, licenseLabel, privacyLabel])
        aboutTextStack.orientation = .vertical
        aboutTextStack.alignment = .leading
        aboutTextStack.spacing = 4

        let aboutRow = NSStackView(views: [iconView, aboutTextStack])
        aboutRow.orientation = .horizontal
        aboutRow.alignment = .top
        aboutRow.spacing = 14

        let quitAboutButton = NSButton(title: L10n.text("Quit ClipJet", zh: "退出 ClipJet"), target: self, action: #selector(handleQuitApp))
        quitAboutButton.bezelStyle = .rounded
        quitAboutButton.contentTintColor = .systemRed

        let aboutActionsRow = NSStackView(views: [NSView(), quitAboutButton])
        aboutActionsRow.orientation = .horizontal
        aboutActionsRow.alignment = .centerY

        let aboutBox = makeSectionBox(title: L10n.text("About ClipJet", zh: "关于 ClipJet"), content: [aboutRow, aboutActionsRow])

        container.addArrangedSubview(shortcutsBox)
        container.addArrangedSubview(aboutBox)
        container.addArrangedSubview(NSView())
        shortcutsBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        aboutBox.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -24).isActive = true
        return container
    }

    // MARK: - Sync Helpers

    private func syncAllControls() {
        shelfHotkeyButton.title = (recordingTarget == .shelf) ? L10n.text("Press shortcut…", zh: "请按下快捷键…") : settings.shelfHotkey.displayString
        stackHotkeyButton.title = (recordingTarget == .stack) ? L10n.text("Press shortcut…", zh: "请按下快捷键…") : settings.stackHotkey.displayString
        stackPasteNextHotkeyButton.title = (recordingTarget == .stackPasteNext) ? L10n.text("Press shortcut…", zh: "请按下快捷键…") : settings.stackPasteNextHotkey.displayString

        if let langIndex = AppLanguage.allCases.firstIndex(of: settings.language) {
            languagePopup.selectItem(at: langIndex)
        }

        directPasteCheckbox.state = settings.directPasteEnabled ? .on : .off
        alwaysPlainCheckbox.state = settings.alwaysPastePlainText ? .on : .off
        soundEffectsCheckbox.state = settings.soundEffectsEnabled ? .on : .off
        launchAtLoginCheckbox.state = settings.launchAtLogin ? .on : .off

        pollSlider.integerValue = settings.pollIntervalMilliseconds
        pollValueLabel.stringValue = "\(settings.pollIntervalMilliseconds) ms"

        edgeSegmented.selectedSegment = (settings.shelfEdge == .top) ? 1 : 0
        screenModeSegmented.selectedSegment = (settings.shelfScreenMode == .focusedWindow) ? 1 : 0
        switch settings.cardSize {
        case .compact: cardSizeSegmented.selectedSegment = 0
        case .normal: cardSizeSegmented.selectedSegment = 1
        case .large: cardSizeSegmented.selectedSegment = 2
        }
        switch settings.appearanceMode {
        case .system: themeSegmented.selectedSegment = 0
        case .light: themeSegmented.selectedSegment = 1
        case .dark: themeSegmented.selectedSegment = 2
        }
        instantShowCheckbox.state = settings.instantShowNoAnimation ? .on : .off

        sensitiveMarkersCheckbox.state = settings.ignoreSensitiveMarkers ? .on : .off
        passwordManagersCheckbox.state = settings.ignorePasswordManagers ? .on : .off
        excludedTableView.reloadData()
        removeExcludedButton.isEnabled = (excludedTableView.selectedRow >= 0)

        if let retentionIndex = RetentionPolicy.allCases.firstIndex(of: settings.retentionPolicy) {
            retentionPopup.selectItem(at: retentionIndex)
        }
        if let maxIndex = Self.maxHistoryOptions.firstIndex(where: { $0.value == settings.maxHistoryCount }) {
            maxHistoryPopup.selectItem(at: maxIndex)
        } else {
            maxHistoryPopup.selectItem(at: 2)
        }

        cheatShelfLabel.stringValue = settings.shelfHotkey.displayString
        cheatStackLabel.stringValue = settings.stackHotkey.displayString
        cheatStackPasteNextLabel.stringValue = settings.stackPasteNextHotkey.displayString
        setMaintenanceButtonsEnabled(!isMaintenanceRunning)
        syncHotkeyConflictIndicators()
        syncHotkeyValidationError()
    }

    /// Updates the inline error banner beneath the global shortcut recorders when a recorded chord is rejected.
    private func syncHotkeyValidationError() {
        guard let (chord, result) = hotkeyValidationError else {
            hotkeyValidationErrorLabel.stringValue = ""
            hotkeyValidationErrorLabel.isHidden = true
            return
        }
        switch result {
        case .valid:
            hotkeyValidationErrorLabel.stringValue = ""
            hotkeyValidationErrorLabel.isHidden = true
        case .reservedSystemShortcut:
            hotkeyValidationErrorLabel.textColor = .systemRed
            hotkeyValidationErrorLabel.stringValue = L10n.text(
                "⚠︎ \(chord.displayString) is a reserved system shortcut and cannot be assigned.",
                zh: "⚠︎ \(chord.displayString) 为系统保留快捷键，不可绑定。"
            )
            hotkeyValidationErrorLabel.isHidden = false
        case .duplicate(let existingAction):
            let actionTitle = Self.localizedHotkeyActionTitle(existingAction)
            hotkeyValidationErrorLabel.textColor = .systemOrange
            hotkeyValidationErrorLabel.stringValue = L10n.text(
                "⚠︎ \(chord.displayString) is already assigned to “\(actionTitle)”. Choose another shortcut.",
                zh: "⚠︎ \(chord.displayString) 已分配给“\(actionTitle)”，请更换其他快捷键。"
            )
            hotkeyValidationErrorLabel.isHidden = false
        }
    }

    private static func localizedHotkeyActionTitle(_ action: HotkeyAction) -> String {
        switch action {
        case .toggleShelf:
            return L10n.text("Show / Hide Shelf", zh: "打开 / 收起面板")
        case .toggleStack:
            return L10n.text("Toggle Paste Stack", zh: "切换粘贴队列")
        case .pasteNextStack:
            return L10n.text("Stack Paste Next", zh: "粘贴队列下一项")
        }
    }

    /// Updates conflict labels and tint highlights beside each global shortcut recorder button.
    private func syncHotkeyConflictIndicators() {
        applyHotkeyConflictState(
            action: .toggleShelf,
            isRecording: recordingTarget == .shelf,
            button: shelfHotkeyButton,
            label: shelfConflictLabel
        )
        applyHotkeyConflictState(
            action: .toggleStack,
            isRecording: recordingTarget == .stack,
            button: stackHotkeyButton,
            label: stackConflictLabel
        )
        applyHotkeyConflictState(
            action: .pasteNextStack,
            isRecording: recordingTarget == .stackPasteNext,
            button: stackPasteNextHotkeyButton,
            label: stackPasteNextConflictLabel
        )
    }

    private func applyHotkeyConflictState(
        action: HotkeyAction,
        isRecording: Bool,
        button: NSButton,
        label: NSTextField
    ) {
        let conflicted = !isRecording && (hotkeyRegistrationStatus[action] == false)
        button.contentTintColor = conflicted ? .systemOrange : nil
        label.isHidden = !conflicted
        label.stringValue = conflicted
            ? L10n.text("⚠︎ In use by another app", zh: "⚠︎ 已被其他应用占用")
            : ""
    }

    private func refreshAccessibilityStatus() {
        if PasteService.isAccessibilityTrusted(prompt: false) {
            accessibilityDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            accessibilityLabel.stringValue = L10n.text("Accessibility: Granted", zh: "辅助功能权限：已授权")
            accessibilityLabel.textColor = .secondaryLabelColor
            accessibilityButton.title = L10n.text("Open System Settings", zh: "打开系统设置")
        } else {
            accessibilityDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            accessibilityLabel.stringValue = L10n.text("Accessibility: Required for Direct Paste", zh: "辅助功能权限：直接粘贴需要授权")
            accessibilityLabel.textColor = .systemOrange
            accessibilityButton.title = L10n.text("Grant Access", zh: "前往授权")
        }
    }

    private func refreshStorageStats() {
        let stats = store.stats()
        statTotalItems.stringValue = "\(stats.totalItems)"
        statPinnedItems.stringValue = "\(stats.pinnedItems)"
        statPinboards.stringValue = "\(stats.pinboardCount)"
        statHotIndex.stringValue = "\(stats.hotIndexCount)"
        statDBSize.stringValue = Theme.formatBytes(stats.databaseBytes)
        statBlobSize.stringValue = Theme.formatBytes(stats.blobBytes)
        statThumbSize.stringValue = Theme.formatBytes(stats.thumbnailBytes)
    }

    private func commitSettings(_ mutate: (inout AppSettings) -> Void) {
        store.updateSettings(mutate)
        settings = store.settings()
        onSettingsChanged(settings)
        syncAllControls()
    }

    // MARK: - Hotkey Recording

    private func configureHotkeyButton(_ button: NSButton, action: Selector) {
        button.bezelStyle = .rounded
        button.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        button.widthAnchor.constraint(equalToConstant: 140).isActive = true
        button.target = self
        button.action = action
    }

    @objc private func handleRecordShelfHotkey() {
        beginRecordingHotkey(for: .shelf)
    }

    @objc private func handleRecordStackHotkey() {
        beginRecordingHotkey(for: .stack)
    }

    @objc private func handleRecordStackPasteNextHotkey() {
        beginRecordingHotkey(for: .stackPasteNext)
    }

    private func beginRecordingHotkey(for target: HotkeyTarget) {
        hotkeyValidationError = nil
        if recordingTarget == target {
            stopRecordingHotkey(restoreRegistration: true)
            return
        }
        stopRecordingHotkey(restoreRegistration: false)
        recordingTarget = target
        // Temporarily unregister Carbon hotkeys so the user can re-record an existing chord.
        hotkeyManager.unregisterAll()
        onHotkeysSuspended?()
        syncAllControls()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleRecordedKeyEvent(event)
        }
    }

    /// Exposes the inline hotkey validation error text for automated UI verification.
    var hotkeyValidationErrorText: String {
        hotkeyValidationErrorLabel.isHidden ? "" : hotkeyValidationErrorLabel.stringValue
    }

    /// Returns the visible conflict warning text for a given global hotkey action, or `nil` when healthy.
    /// - Parameter action: Global hotkey action row to inspect.
    /// - Returns: Non-empty warning string when registration failed and warning is visible, otherwise `nil`.
    func conflictWarningText(for action: HotkeyAction) -> String? {
        let label: NSTextField
        switch action {
        case .toggleShelf: label = shelfConflictLabel
        case .toggleStack: label = stackConflictLabel
        case .pasteNextStack: label = stackPasteNextConflictLabel
        }
        return label.isHidden ? nil : label.stringValue
    }

    /// Collects all visible label texts rendered in the Shortcuts & About cheat-sheet tab.
    /// - Returns: Array of label strings inside tab index 4, or empty if the tab is unavailable.
    func shortcutCheatSheetTexts() -> [String] {
        guard tabView.numberOfTabViewItems > 4,
              let root = tabView.tabViewItem(at: 4).view else {
            return []
        }
        var texts: [String] = []
        func collect(in view: NSView) {
            if let field = view as? NSTextField {
                texts.append(field.stringValue)
            }
            for subview in view.subviews {
                collect(in: subview)
            }
        }
        collect(in: root)
        return texts
    }

    /// Programmatically begins recording for `action` and processes a synthetic key event without installing a global monitor.
    /// Used by unit tests to verify conflict rejection, inline messaging, and commit paths end-to-end.
    /// - Parameters:
    ///   - event: Synthetic key-down `NSEvent` carrying keyCode and modifierFlags.
    ///   - action: Target global hotkey action being recorded.
    func simulateRecordedKeyEvent(_ event: NSEvent, for action: HotkeyAction) {
        let target: HotkeyTarget
        switch action {
        case .toggleShelf: target = .shelf
        case .toggleStack: target = .stack
        case .pasteNextStack: target = .stackPasteNext
        }
        recordingTarget = target
        _ = handleRecordedKeyEvent(event)
    }

    /// Handles a key-down event captured while recording a global shortcut, rejecting reserved or duplicate chords inline.
    /// - Parameter event: Incoming key-down event.
    /// - Returns: `nil` once consumed by the recorder.
    func handleRecordedKeyEvent(_ event: NSEvent) -> NSEvent? {
        if event.keyCode == 53 {
            hotkeyValidationError = nil
            stopRecordingHotkey(restoreRegistration: true)
            return nil
        }

        // Require a primary modifier so single plain keys are never hijacked globally.
        let requiredFlags: NSEvent.ModifierFlags = [.command, .option, .control]
        guard !event.modifierFlags.intersection(requiredFlags).isEmpty,
              let chord = HotkeyManager.formatChord(keyCode: event.keyCode, modifiers: event.modifierFlags) else {
            NSSound.beep()
            return nil
        }

        guard let target = recordingTarget else { return nil }

        // Block duplicates against ClipJet's other global shortcuts and exact high-risk macOS reserved chords.
        let validation = Self.validateRecordedHotkey(chord, for: target.action, settings: settings)
        guard validation == .valid else {
            NSSound.beep()
            hotkeyValidationError = (chord, validation)
            syncHotkeyValidationError()
            return nil
        }

        hotkeyValidationError = nil
        stopRecordingHotkey(restoreRegistration: false)
        // Track whether the coordinator synced fresh registration results inside `onSettingsChanged`
        // so standalone usage still registers once while coordinated usage never double-registers.
        hotkeyStatusUpdatedDuringCommit = false
        commitSettings { updated in
            switch target {
            case .shelf:
                updated.shelfHotkey = chord
            case .stack:
                updated.stackHotkey = chord
            case .stackPasteNext:
                updated.stackPasteNextHotkey = chord
            }
        }
        if !hotkeyStatusUpdatedDuringCommit {
            let status = hotkeyManager.registerAll(settings: settings)
            updateHotkeyRegistrationStatus(status)
        }
        return nil
    }

    private func stopRecordingHotkey(restoreRegistration: Bool) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        let wasRecording = (recordingTarget != nil)
        recordingTarget = nil
        if restoreRegistration && wasRecording {
            if let onRestoreHotkeys {
                let status = onRestoreHotkeys()
                updateHotkeyRegistrationStatus(status)
            } else {
                let status = hotkeyManager.registerAll(settings: settings)
                updateHotkeyRegistrationStatus(status)
            }
            syncAllControls()
        }
    }

    @objc private func handleResetHotkeys() {
        hotkeyValidationError = nil
        stopRecordingHotkey(restoreRegistration: false)
        // Force a fresh registration pass even if stored chords already match defaults (e.g. retrying after conflict).
        onHotkeysSuspended?()
        hotkeyStatusUpdatedDuringCommit = false
        commitSettings { updated in
            updated.shelfHotkey = .defaultShelf
            updated.stackHotkey = .defaultStackToggle
            updated.stackPasteNextHotkey = .defaultStackPasteNext
        }
        if !hotkeyStatusUpdatedDuringCommit {
            let status = hotkeyManager.registerAll(settings: settings)
            updateHotkeyRegistrationStatus(status)
        }
    }

    // MARK: - General Actions

    @objc private func handleDirectPasteChanged() {
        let enabled = (directPasteCheckbox.state == .on)
        commitSettings { $0.directPasteEnabled = enabled }
    }

    @objc private func handleAccessibilityButtonClicked() {
        if !PasteService.isAccessibilityTrusted(prompt: false) {
            _ = PasteService.isAccessibilityTrusted(prompt: true)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshAccessibilityStatus()
    }

    @objc private func handleAlwaysPlainChanged() {
        let enabled = (alwaysPlainCheckbox.state == .on)
        commitSettings { $0.alwaysPastePlainText = enabled }
    }

    @objc private func handleSoundEffectsChanged() {
        let enabled = (soundEffectsCheckbox.state == .on)
        commitSettings { $0.soundEffectsEnabled = enabled }
    }

    @objc private func handleLaunchAtLoginChanged() {
        let wantsEnable = (launchAtLoginCheckbox.state == .on)
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            launchAtLoginCheckbox.state = .off
            presentInfoAlert(
                title: L10n.text("App Bundle Required", zh: "需要 .app 应用包"),
                message: L10n.text(
                    "Launch at Login can only be registered when running ClipJet as a packaged .app bundle.",
                    zh: "仅在以打包后的 ClipJet.app 方式运行时才能设置开机自启。"
                )
            )
            return
        }

        do {
            if wantsEnable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            commitSettings { $0.launchAtLogin = wantsEnable }
        } catch {
            launchAtLoginCheckbox.state = wantsEnable ? .off : .on
            presentInfoAlert(
                title: L10n.text("Unable to Update Launch at Login", zh: "无法更新开机自启设置"),
                message: error.localizedDescription
            )
        }
    }

    @objc private func handleQuitApp() {
        NSApp.terminate(nil)
    }

    @objc private func handleLanguageChanged() {
        let index = languagePopup.indexOfSelectedItem
        guard AppLanguage.allCases.indices.contains(index) else { return }
        let language = AppLanguage.allCases[index]
        guard settings.language != language else { return }

        let currentTab = tabView.selectedTabViewItem.map { tabView.indexOfTabViewItem($0) } ?? 0
        L10n.setLanguage(language)
        commitSettings { $0.language = language }
        rebuildTabs(preservingSelectedIndex: currentTab)
        syncAllControls()
        refreshStorageStats()
        refreshAccessibilityStatus()
    }

    @objc private func handlePollIntervalChanged() {
        let rounded = Int((pollSlider.doubleValue / 10.0).rounded()) * 10
        let clamped = max(50, min(500, rounded))
        pollValueLabel.stringValue = "\(clamped) ms"
        if settings.pollIntervalMilliseconds != clamped {
            commitSettings { $0.pollIntervalMilliseconds = clamped }
        }
    }

    // MARK: - Appearance Actions

    @objc private func handleEdgeChanged() {
        let edge: ShelfEdge = (edgeSegmented.selectedSegment == 1) ? .top : .bottom
        commitSettings { $0.shelfEdge = edge }
    }

    @objc private func handleScreenModeChanged() {
        let mode: ShelfScreenMode = (screenModeSegmented.selectedSegment == 1) ? .focusedWindow : .mouse
        commitSettings { $0.shelfScreenMode = mode }
    }

    @objc private func handleCardSizeChanged() {
        let preset: CardSizePreset
        switch cardSizeSegmented.selectedSegment {
        case 0: preset = .compact
        case 2: preset = .large
        default: preset = .normal
        }
        commitSettings { $0.cardSize = preset }
    }

    @objc private func handleThemeChanged() {
        let mode: AppearanceMode
        switch themeSegmented.selectedSegment {
        case 1: mode = .light
        case 2: mode = .dark
        default: mode = .system
        }
        commitSettings { $0.appearanceMode = mode }
        Theme.applyAppearance(mode, to: window)
    }

    @objc private func handleInstantShowChanged() {
        let enabled = (instantShowCheckbox.state == .on)
        commitSettings { $0.instantShowNoAnimation = enabled }
    }

    // MARK: - Privacy Actions

    @objc private func handleSensitiveMarkersChanged() {
        let enabled = (sensitiveMarkersCheckbox.state == .on)
        commitSettings { $0.ignoreSensitiveMarkers = enabled }
    }

    @objc private func handlePasswordManagersChanged() {
        let enabled = (passwordManagersCheckbox.state == .on)
        commitSettings { $0.ignorePasswordManagers = enabled }
    }

    @objc private func handleAddExcludedClicked(_ sender: NSButton) {
        let menu = NSMenu()
        let chooseItem = NSMenuItem(title: L10n.text("Choose Application…", zh: "选择应用…"), action: #selector(handleChooseExcludedApp), keyEquivalent: "")
        chooseItem.target = self
        let manualItem = NSMenuItem(title: L10n.text("Enter Bundle ID Manually…", zh: "手动输入 Bundle ID…"), action: #selector(handleManualExcludedApp), keyEquivalent: "")
        manualItem.target = self
        menu.addItem(chooseItem)
        menu.addItem(manualItem)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func handleChooseExcludedApp() {
        let openPanel = NSOpenPanel()
        openPanel.title = L10n.text("Choose Application to Exclude", zh: "选择要忽略的应用")
        openPanel.allowedContentTypes = [.applicationBundle]
        openPanel.canChooseDirectories = false
        openPanel.canChooseFiles = true
        openPanel.allowsMultipleSelection = false
        openPanel.directoryURL = URL(fileURLWithPath: "/Applications")

        openPanel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let appURL = openPanel.url else { return }
            let bundle = Bundle(url: appURL)
            guard let bundleID = bundle?.bundleIdentifier, !bundleID.isEmpty else {
                self.presentInfoAlert(
                    title: L10n.text("Bundle Identifier Missing", zh: "缺少 Bundle ID"),
                    message: L10n.text(
                        "The selected item does not contain a valid macOS application bundle identifier.",
                        zh: "所选项目不包含有效的 macOS 应用 Bundle ID。"
                    )
                )
                return
            }
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? appURL.deletingPathExtension().lastPathComponent
            self.addExcludedApp(bundleID: bundleID, displayName: name)
        }
    }

    @objc private func handleManualExcludedApp() {
        let alert = NSAlert()
        alert.messageText = L10n.text("Add Excluded Bundle ID", zh: "添加要忽略的 Bundle ID")
        alert.informativeText = L10n.text("Enter the application bundle identifier (e.g. com.example.App).", zh: "请输入应用的 Bundle ID（例如 com.example.App）。")
        alert.addButton(withTitle: L10n.text("Add", zh: "添加"))
        alert.addButton(withTitle: L10n.text("Cancel", zh: "取消"))

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.placeholderString = "com.example.App"
        alert.accessoryView = input

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let bundleID = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bundleID.isEmpty else { return }
            let fallbackName = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
            self.addExcludedApp(bundleID: bundleID, displayName: fallbackName)
        }
    }

    private func addExcludedApp(bundleID: String, displayName: String) {
        guard !settings.excludedApps.contains(where: { $0.bundleID == bundleID }) else { return }
        commitSettings { updated in
            updated.excludedApps.append(ExcludedApp(bundleID: bundleID, displayName: displayName))
            updated.excludedApps.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }
    }

    @objc private func handleRemoveExcludedClicked() {
        let row = excludedTableView.selectedRow
        guard settings.excludedApps.indices.contains(row) else { return }
        let removedID = settings.excludedApps[row].bundleID
        commitSettings { updated in
            updated.excludedApps.removeAll { $0.bundleID == removedID }
        }
    }

    // MARK: - Storage Actions

    @objc private func handleRetentionChanged() {
        let index = retentionPopup.indexOfSelectedItem
        guard RetentionPolicy.allCases.indices.contains(index) else { return }
        let policy = RetentionPolicy.allCases[index]
        commitSettings { $0.retentionPolicy = policy }
    }

    @objc private func handleMaxHistoryChanged() {
        let index = maxHistoryPopup.indexOfSelectedItem
        guard Self.maxHistoryOptions.indices.contains(index) else { return }
        let maxCount = Self.maxHistoryOptions[index].value
        commitSettings { $0.maxHistoryCount = maxCount }
    }

    @objc private func handleRefreshStats() {
        refreshStorageStats()
        storageStatusLabel.stringValue = L10n.text("Stats refreshed.", zh: "统计信息已刷新。")
    }

    private func setMaintenanceButtonsEnabled(_ enabled: Bool) {
        pruneButton.isEnabled = enabled
        vacuumButton.isEnabled = enabled
        exportButton.isEnabled = enabled
        importButton.isEnabled = enabled
        clearButton.isEnabled = enabled
    }

    private func beginStorageMaintenance(statusMessage: String) {
        isMaintenanceRunning = true
        storageStatusLabel.stringValue = statusMessage
        setMaintenanceButtonsEnabled(false)
        storageProgressIndicator.startAnimation(nil)
    }

    private func endStorageMaintenance() {
        isMaintenanceRunning = false
        storageProgressIndicator.stopAnimation(nil)
        setMaintenanceButtonsEnabled(true)
    }

    @objc private func handlePruneClicked() {
        guard !isMaintenanceRunning else { return }
        beginStorageMaintenance(statusMessage: L10n.text("Pruning expired items…", zh: "正在清理过期项…"))
        let storeRef = store
        let now = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try storeRef.pruneExpiredItems(now: now) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.endStorageMaintenance()
                    self.refreshStorageStats()
                    switch result {
                    case .success(let removed):
                        self.storageStatusLabel.stringValue = L10n.text(
                            "Pruned \(removed) expired unpinned item(s).",
                            zh: "已清理 \(removed) 条过期未固定条目。"
                        )
                    case .failure(let error):
                        self.storageStatusLabel.stringValue = L10n.text(
                            "Prune failed: \(error.localizedDescription)",
                            zh: "清理失败：\(error.localizedDescription)"
                        )
                    }
                }
            }
        }
    }

    @objc private func handleVacuumClicked() {
        guard !isMaintenanceRunning else { return }
        beginStorageMaintenance(statusMessage: L10n.text("Compacting database…", zh: "正在压缩数据库…"))
        let storeRef = store
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try storeRef.vacuum() }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.endStorageMaintenance()
                    self.refreshStorageStats()
                    switch result {
                    case .success:
                        self.storageStatusLabel.stringValue = L10n.text("Database compacted.", zh: "数据库压缩完成。")
                    case .failure(let error):
                        self.storageStatusLabel.stringValue = L10n.text(
                            "Compact failed: \(error.localizedDescription)",
                            zh: "压缩失败：\(error.localizedDescription)"
                        )
                    }
                }
            }
        }
    }

    @objc private func handleExportBackupClicked() {
        guard !isMaintenanceRunning else { return }
        let savePanel = NSSavePanel()
        savePanel.title = L10n.text("Export ClipJet Backup", zh: "导出 ClipJet 备份")
        savePanel.allowedContentTypes = [.json]
        savePanel.nameFieldStringValue = "clipjet-backup.json"

        let includeImagesToggle = NSButton(checkboxWithTitle: L10n.text("Include images (base64)", zh: "包含图片（base64）"), target: nil, action: nil)
        includeImagesToggle.state = .off
        savePanel.accessoryView = includeImagesToggle

        savePanel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = savePanel.url else { return }
            guard !self.isMaintenanceRunning else { return }
            let includeImages = (includeImagesToggle.state == .on)
            let fileName = url.lastPathComponent
            self.beginStorageMaintenance(statusMessage: L10n.text("Exporting backup…", zh: "正在导出备份…"))
            let storeRef = self.store
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { try storeRef.exportBackup(to: url, includeImages: includeImages) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.endStorageMaintenance()
                        self.refreshStorageStats()
                        switch result {
                        case .success:
                            self.storageStatusLabel.stringValue = L10n.text(
                                "Exported backup to \(fileName).",
                                zh: "备份已导出至 \(fileName)。"
                            )
                        case .failure(let error):
                            self.storageStatusLabel.stringValue = L10n.text(
                                "Export failed: \(error.localizedDescription)",
                                zh: "导出失败：\(error.localizedDescription)"
                            )
                        }
                    }
                }
            }
        }
    }

    @objc private func handleImportBackupClicked() {
        guard !isMaintenanceRunning else { return }
        let openPanel = NSOpenPanel()
        openPanel.title = L10n.text("Import ClipJet Backup", zh: "导入 ClipJet 备份")
        openPanel.allowedContentTypes = [.json]
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false

        openPanel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = openPanel.url else { return }
            guard !self.isMaintenanceRunning else { return }
            let fileName = url.lastPathComponent
            self.beginStorageMaintenance(statusMessage: L10n.text("Importing backup…", zh: "正在导入备份…"))
            let storeRef = self.store
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { try storeRef.importBackup(from: url) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.endStorageMaintenance()
                        switch result {
                        case .success(let imported):
                            self.settings = self.store.settings()
                            L10n.setLanguage(self.settings.language)
                            self.onSettingsChanged(self.settings)
                            let currentTab = self.tabView.selectedTabViewItem.map { self.tabView.indexOfTabViewItem($0) } ?? 0
                            self.rebuildTabs(preservingSelectedIndex: currentTab)
                            self.syncAllControls()
                            self.refreshStorageStats()
                            self.refreshAccessibilityStatus()
                            self.storageStatusLabel.stringValue = L10n.text(
                                "Imported \(imported) item(s) from \(fileName).",
                                zh: "已从 \(fileName) 导入 \(imported) 条记录。"
                            )
                        case .failure(let error):
                            self.refreshStorageStats()
                            self.storageStatusLabel.stringValue = L10n.text(
                                "Import failed: \(error.localizedDescription)",
                                zh: "导入失败：\(error.localizedDescription)"
                            )
                        }
                    }
                }
            }
        }
    }

    @objc private func handleClearHistoryClicked() {
        guard !isMaintenanceRunning else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.text("Clear Unpinned History?", zh: "确认清空未固定的历史记录？")
        alert.informativeText = L10n.text(
            "All unpinned clipboard history items will be removed permanently. Items in pinboards and the Paste Stack are preserved.",
            zh: "所有未加入分类（Pinboard）的历史记录将被永久删除，已固定内容与粘贴队列中的条目会保留。"
        )
        alert.addButton(withTitle: L10n.text("Clear History", zh: "清空历史"))
        alert.addButton(withTitle: L10n.text("Cancel", zh: "取消"))

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            guard !self.isMaintenanceRunning else { return }
            // Flush pending soft-deletions on the main thread before clearing history in the background.
            self.onBeforeClearHistory?()
            self.beginStorageMaintenance(statusMessage: L10n.text("Clearing unpinned history…", zh: "正在清空未固定历史…"))
            let storeRef = self.store
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result { try storeRef.clearHistory(includePinned: false) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.endStorageMaintenance()
                        self.refreshStorageStats()
                        switch result {
                        case .success:
                            self.storageStatusLabel.stringValue = L10n.text("Unpinned history cleared.", zh: "已清空未固定历史。")
                        case .failure(let error):
                            self.storageStatusLabel.stringValue = L10n.text(
                                "Clear failed: \(error.localizedDescription)",
                                zh: "清空失败：\(error.localizedDescription)"
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Layout Helpers

    private func makeTabStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        return stack
    }

    private func makeSectionBox(title: String, content: [NSView]) -> NSBox {
        let box = NSBox()
        box.title = title
        box.titleFont = .systemFont(ofSize: 12, weight: .semibold)
        box.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: content)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 10, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false

        if let boxContent = box.contentView {
            boxContent.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: boxContent.topAnchor),
                stack.leadingAnchor.constraint(equalTo: boxContent.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: boxContent.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: boxContent.bottomAnchor)
            ])
        }
        for view in content where view is NSStackView || view is NSScrollView {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        }
        return box
    }

    private func makeHotkeyRow(_ title: String, _ button: NSButton, _ conflictLabel: NSTextField) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12.5)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 155).isActive = true

        conflictLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        conflictLabel.textColor = .systemOrange
        conflictLabel.lineBreakMode = .byTruncatingTail
        conflictLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [label, button, conflictLabel, NSView()])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func makeLabeledRow(_ title: String, _ control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12.5)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 155).isActive = true

        let row = NSStackView(views: [label, control, NSView()])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func makeCaption(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .tertiaryLabelColor
        label.preferredMaxLayoutWidth = 480
        return label
    }

    private func makeMutedLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func makeKeycapLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        label.textColor = .labelColor
        return label
    }

    private func presentInfoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.text("OK", zh: "好"))
        alert.beginSheetModal(for: window, completionHandler: nil)
    }
}

/// Flipped document container ensuring top-aligned vertical scrolling for the shortcut cheat sheet.
private final class FlippedShortcutsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Cell showing an excluded app's icon, display name, and bundle identifier.
private final class ExcludedAppCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let bundleLabel = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail

        bundleLabel.font = .systemFont(ofSize: 10.5)
        bundleLabel.textColor = .secondaryLabelColor
        bundleLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [nameLabel, bundleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(textStack)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            textStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(app: ExcludedApp) {
        iconView.image = AppIconCache.shared.icon(forBundleID: app.bundleID, size: 22)
        nameLabel.stringValue = app.displayName
        bundleLabel.stringValue = app.bundleID
    }
}
