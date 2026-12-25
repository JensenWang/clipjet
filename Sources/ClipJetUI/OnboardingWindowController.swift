import AppKit
import ClipJetCore
import ClipJetSystem
import ServiceManagement

/// Borderless-escape-friendly window subclass allowing `Esc` to dismiss the onboarding card cleanly.
private final class OnboardingWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Root container view that refreshes layer-backed borders and surfaces when macOS switches light/dark appearance.
private final class OnboardingContentView: NSView {
    var onEffectiveAppearanceChanged: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChanged?()
    }
}

/// Rounded grouped card container used inside the first-launch onboarding window.
private final class OnboardingSectionCard: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Recomputes dynamic surface and hairline border colors for the active appearance.
    /// - Parameter appearance: Effective `NSAppearance` of the hosting window.
    func updateAppearance(_ appearance: NSAppearance) {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        appearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.055)
                : NSColor.black.withAlphaComponent(0.03)).cgColor
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.11)
                : NSColor.black.withAlphaComponent(0.08)).cgColor
        }
    }
}

/// Compact keycap badge showing a global shortcut chord and optional conflict highlighting.
private final class ShortcutBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var isConflicted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
        translatesAutoresizingMaskIntoConstraints = false

        label.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 64)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Updates displayed chord text and conflict styling.
    /// - Parameters:
    ///   - chordText: Formatted shortcut string (e.g. `⌘⇧V`).
    ///   - conflicted: `true` when Carbon registration failed for this shortcut.
    ///   - appearance: Active window appearance used to resolve dynamic `CGColor` tokens.
    func configure(chordText: String, conflicted: Bool, appearance: NSAppearance) {
        label.stringValue = chordText
        isConflicted = conflicted
        updateAppearance(appearance)
    }

    /// Refreshes keycap fill, border, and text color for the given appearance.
    /// - Parameter appearance: Effective `NSAppearance` of the hosting window.
    func updateAppearance(_ appearance: NSAppearance) {
        appearance.performAsCurrentDrawingAppearance {
            if isConflicted {
                label.textColor = .systemOrange
                layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
                layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.55).cgColor
            } else {
                label.textColor = .labelColor
                layer?.backgroundColor = Theme.pillBackgroundColor.cgColor
                layer?.borderColor = Theme.pillBorderColor.cgColor
            }
        }
    }
}

/// First-launch welcome window introducing ClipJet's default global shortcuts, Accessibility
/// permission status for direct paste, Launch at Login toggle, and a one-click entry to the shelf.
@MainActor
public final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private static let windowWidth: CGFloat = 468
    private static let windowHeight: CGFloat = 472

    /// Invoked after closing the welcome window when the user clicks the primary "Open Clipboard Shelf" CTA.
    public var onOpenShelf: (() -> Void)?
    /// Invoked when the user clicks the shortcut conflict fix button to open Settings → General.
    public var onOpenHotkeySettings: (() -> Void)?
    /// Invoked when a preference (such as Launch at Login) is updated inside the welcome window.
    public var onSettingsChanged: ((AppSettings) -> Void)?

    /// Whether the onboarding window is currently on screen.
    public var isVisible: Bool {
        window.isVisible
    }

    /// Window level assigned to the onboarding window (`.normal` so System Settings and alerts are never occluded).
    public var windowLevel: NSWindow.Level {
        window.level
    }

    /// Latest per-action global hotkey registration status (`false` indicates a system/app conflict).
    public private(set) var hotkeyRegistrationStatus: [HotkeyAction: Bool]

    /// `true` when at least one global hotkey is currently reported as failed/conflicted.
    public var hasHotkeyConflicts: Bool {
        HotkeyAction.allCases.contains { hotkeyRegistrationStatus[$0] == false }
    }

    private let store: ClipJetStore
    private let window: OnboardingWindow
    private let rootView = OnboardingContentView()

    private var settings: AppSettings

    // Dynamic section surfaces refreshed on light/dark switches
    private var sectionCards: [OnboardingSectionCard] = []
    private var shortcutBadges: [HotkeyAction: ShortcutBadgeView] = [:]
    private var shortcutConflictLabels: [HotkeyAction: NSTextField] = [:]
    private var fixShortcutsButton: NSButton?
    private var shortcutConflictSummaryLabel: NSTextField?

    // Accessibility section controls
    private let accessibilityDot = NSView()
    private let accessibilityTitleLabel = NSTextField(labelWithString: "")
    private let accessibilitySubtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let accessibilityButton = NSButton(title: "", target: nil, action: nil)

    // Launch at Login toggle
    private let launchAtLoginCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    /// Creates the native first-launch welcome window controller.
    /// - Parameters:
    ///   - store: Store supplying current `AppSettings` and persisting Launch at Login updates.
    ///   - hotkeyRegistrationStatus: Optional initial per-action hotkey registration results.
    public init(store: ClipJetStore, hotkeyRegistrationStatus: [HotkeyAction: Bool] = [:]) {
        self.store = store
        self.settings = store.settings()
        self.hotkeyRegistrationStatus = hotkeyRegistrationStatus
        L10n.setLanguage(self.settings.language)

        self.window = OnboardingWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.windowHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        super.init()
        configureWindow()
        rebuildContent()
        syncAllControls()
    }

    /// Shows or brings forward the welcome card, refreshing live settings, shortcut status, and Accessibility trust.
    public func show() {
        let updated = store.settings()
        let languageChanged = (settings.language != updated.language)
        settings = updated
        L10n.setLanguage(settings.language)
        Theme.applyAppearance(settings.appearanceMode, to: window)

        if !window.isVisible || languageChanged {
            rebuildContent()
        }
        syncAllControls()
        refreshDynamicAppearance()
        refreshAccessibilityStatus()

        if !window.isVisible {
            window.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Closes the welcome card immediately.
    public func close() {
        window.orderOut(nil)
    }

    /// Synchronizes appearance, language, shortcut chords, and controls when settings change externally.
    /// - Parameter updated: Latest persisted settings snapshot.
    public func applyExternalSettings(_ updated: AppSettings) {
        let languageChanged = (settings.language != updated.language)
        settings = updated
        Theme.applyAppearance(updated.appearanceMode, to: window)
        if languageChanged {
            rebuildContent()
        }
        syncAllControls()
        refreshDynamicAppearance()
        if window.isVisible {
            refreshAccessibilityStatus()
        }
    }

    /// Updates displayed shortcut conflict indicators using fresh `HotkeyManager.registerAll` results.
    /// - Parameter status: Dictionary mapping each `HotkeyAction` to whether registration succeeded.
    public func updateHotkeyRegistrationStatus(_ status: [HotkeyAction: Bool]) {
        hotkeyRegistrationStatus = status
        syncShortcutRows()
    }

    /// Re-evaluates macOS Accessibility trust and updates the status indicator and CTA label.
    public func refreshAccessibilityStatus() {
        let trusted = PasteService.isAccessibilityTrusted(prompt: false)
        if trusted {
            accessibilityDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            accessibilityTitleLabel.stringValue = L10n.text(
                "Accessibility: Granted",
                zh: "辅助功能权限：已授权"
            )
            accessibilityTitleLabel.textColor = .labelColor
            accessibilitySubtitleLabel.stringValue = L10n.text(
                "Direct Paste (⌘V) is ready for instant pasting into your active app.",
                zh: "已启用直接粘贴，选中历史卡片后可直接粘贴至当前应用。"
            )
            accessibilityButton.title = L10n.text("Open System Settings", zh: "打开系统设置")
        } else {
            accessibilityDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            accessibilityTitleLabel.stringValue = L10n.text(
                "Accessibility: Required for Direct Paste",
                zh: "辅助功能权限：直接粘贴需要授权"
            )
            accessibilityTitleLabel.textColor = .systemOrange
            accessibilitySubtitleLabel.stringValue = L10n.text(
                "Grant permission to paste directly into apps. Without it, ClipJet copies to the clipboard.",
                zh: "授权后支持一键直接粘贴；未授权时仍可正常复制到系统剪贴板。"
            )
            accessibilityButton.title = L10n.text("Grant Access", zh: "前往授权")
        }
    }

    // MARK: - NSWindowDelegate

    /// Refreshes Accessibility permission automatically whenever the user returns from System Settings.
    public func windowDidBecomeKey(_ notification: Notification) {
        refreshAccessibilityStatus()
    }

    // MARK: - Window & UI Construction

    private func configureWindow() {
        window.title = L10n.text("Welcome to ClipJet", zh: "欢迎使用 ClipJet")
        window.level = .normal
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.delegate = self
        window.center()

        rootView.translatesAutoresizingMaskIntoConstraints = false
        rootView.onEffectiveAppearanceChanged = { [weak self] in
            self?.refreshDynamicAppearance()
        }
        window.contentView = rootView
    }

    /// Rebuilds the window hierarchy cleanly so live language switches re-label every control without artifacts.
    private func rebuildContent() {
        window.title = L10n.text("Welcome to ClipJet", zh: "欢迎使用 ClipJet")
        for subview in rootView.subviews {
            subview.removeFromSuperview()
        }
        sectionCards.removeAll()
        shortcutBadges.removeAll()
        shortcutConflictLabels.removeAll()
        fixShortcutsButton = nil
        shortcutConflictSummaryLabel = nil

        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 14
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 18),
            mainStack.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 22),
            mainStack.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -22),
            mainStack.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -18)
        ])

        // 1. Header: App icon, title, and concise local-first tagline.
        let headerRow = buildHeaderSection()
        mainStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 2. Global shortcuts overview card with live per-shortcut conflict indicators.
        let shortcutsCard = buildShortcutsCard()
        sectionCards.append(shortcutsCard)
        mainStack.addArrangedSubview(shortcutsCard)
        shortcutsCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 3. Accessibility permission status dot + one-click System Settings action.
        let accessibilityCard = buildAccessibilityCard()
        sectionCards.append(accessibilityCard)
        mainStack.addArrangedSubview(accessibilityCard)
        accessibilityCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 4. Launch at Login preference row (mirrors SettingsWindowController behavior).
        let launchCard = buildLaunchAtLoginCard()
        sectionCards.append(launchCard)
        mainStack.addArrangedSubview(launchCard)
        launchCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // Flexible spacer keeping the footer anchored cleanly at the bottom.
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        mainStack.addArrangedSubview(spacer)

        // 5. Footer: Primary CTA ("Open Clipboard Shelf") and secondary CTA ("Done").
        let footerRow = buildFooterSection()
        mainStack.addArrangedSubview(footerRow)
        footerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        refreshDynamicAppearance()
    }

    private func buildHeaderSection() -> NSView {
        let appIcon = NSApp.applicationIconImage
            ?? NSImage(systemSymbolName: "doc.on.clipboard.fill", accessibilityDescription: "ClipJet")
            ?? NSImage()
        let iconView = NSImageView(image: appIcon)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 52),
            iconView.heightAnchor.constraint(equalToConstant: 52)
        ])

        let titleLabel = NSTextField(labelWithString: L10n.text("Welcome to ClipJet", zh: "欢迎使用 ClipJet"))
        titleLabel.font = .systemFont(ofSize: 18, weight: .bold)
        titleLabel.textColor = .labelColor

        let subtitleLabel = NSTextField(wrappingLabelWithString: L10n.text(
            "Fast, 100% local clipboard history right from your menu bar.",
            zh: "极速、纯本地的剪贴板历史管理，常驻菜单栏随时呼出。"
        ))
        subtitleLabel.font = .systemFont(ofSize: 12.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.preferredMaxLayoutWidth = 356

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4

        let row = NSStackView(views: [iconView, textStack])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func buildShortcutsCard() -> OnboardingSectionCard {
        let card = OnboardingSectionCard()

        let sectionTitle = NSTextField(labelWithString: L10n.text("Global Shortcuts", zh: "默认全局快捷键"))
        sectionTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        sectionTitle.textColor = .secondaryLabelColor

        let fixButton = NSButton(
            title: L10n.text("Change in Settings…", zh: "前往修改…"),
            target: self,
            action: #selector(handleOpenHotkeySettings)
        )
        fixButton.bezelStyle = .rounded
        fixButton.controlSize = .small
        fixButton.isHidden = true
        fixShortcutsButton = fixButton

        let headerRow = NSStackView(views: [sectionTitle, NSView(), fixButton])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY

        let shelfRow = makeShortcutRow(
            action: .toggleShelf,
            title: L10n.text("Show / Hide Clipboard Shelf", zh: "打开 / 收起剪贴板面板")
        )
        let stackRow = makeShortcutRow(
            action: .toggleStack,
            title: L10n.text("Toggle Paste Stack", zh: "切换粘贴队列悬浮窗")
        )
        let pasteNextRow = makeShortcutRow(
            action: .pasteNextStack,
            title: L10n.text("Paste Next from Stack", zh: "粘贴队列下一项")
        )

        let conflictSummary = NSTextField(wrappingLabelWithString: L10n.text(
            "⚠︎ Highlighted shortcut(s) conflict with another app. Click \"Change in Settings…\" to rebind.",
            zh: "⚠︎ 标橙快捷键已被其他应用占用，请点击「前往修改…」重新绑定。"
        ))
        conflictSummary.font = .systemFont(ofSize: 11)
        conflictSummary.textColor = .systemOrange
        conflictSummary.preferredMaxLayoutWidth = 396
        conflictSummary.isHidden = true
        shortcutConflictSummaryLabel = conflictSummary

        let stack = NSStackView(views: [headerRow, shelfRow, stackRow, pasteNextRow, conflictSummary])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            shelfRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stackRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            pasteNextRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        return card
    }

    private func makeShortcutRow(action: HotkeyAction, title: String) -> NSStackView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor

        let conflictLabel = NSTextField(labelWithString: L10n.text("⚠︎ Conflict", zh: "⚠︎ 冲突"))
        conflictLabel.font = .systemFont(ofSize: 11, weight: .medium)
        conflictLabel.textColor = .systemOrange
        conflictLabel.isHidden = true
        shortcutConflictLabels[action] = conflictLabel

        let badge = ShortcutBadgeView()
        shortcutBadges[action] = badge

        let row = NSStackView(views: [titleLabel, NSView(), conflictLabel, badge])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func buildAccessibilityCard() -> OnboardingSectionCard {
        let card = OnboardingSectionCard()

        accessibilityDot.wantsLayer = true
        accessibilityDot.layer?.cornerRadius = 5
        accessibilityDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            accessibilityDot.widthAnchor.constraint(equalToConstant: 10),
            accessibilityDot.heightAnchor.constraint(equalToConstant: 10)
        ])

        accessibilityTitleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        accessibilitySubtitleLabel.font = .systemFont(ofSize: 11.5)
        accessibilitySubtitleLabel.textColor = .secondaryLabelColor
        accessibilitySubtitleLabel.preferredMaxLayoutWidth = 270

        let titleRow = NSStackView(views: [accessibilityDot, accessibilityTitleLabel])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 7

        let leftStack = NSStackView(views: [titleRow, accessibilitySubtitleLabel])
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 4

        accessibilityButton.bezelStyle = .rounded
        accessibilityButton.controlSize = .regular
        accessibilityButton.target = self
        accessibilityButton.action = #selector(handleGrantAccessibilityClicked)
        accessibilityButton.setContentHuggingPriority(.required, for: .horizontal)
        accessibilityButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = NSStackView(views: [leftStack, NSView(), accessibilityButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])

        return card
    }

    private func buildLaunchAtLoginCard() -> OnboardingSectionCard {
        let card = OnboardingSectionCard()

        launchAtLoginCheckbox.title = L10n.text("Launch ClipJet at Login", zh: "开机自动启动 ClipJet")
        launchAtLoginCheckbox.font = .systemFont(ofSize: 12.5, weight: .medium)
        launchAtLoginCheckbox.target = self
        launchAtLoginCheckbox.action = #selector(handleLaunchAtLoginChanged)

        let caption = NSTextField(wrappingLabelWithString: L10n.text(
            "Starts silently in the menu bar so your clipboard history is always ready.",
            zh: "登录 macOS 后在菜单栏静默启动，随时记录剪贴板历史。"
        ))
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .secondaryLabelColor
        caption.preferredMaxLayoutWidth = 396

        let stack = NSStackView(views: [launchAtLoginCheckbox, caption])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 11),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -11)
        ])

        return card
    }

    private func buildFooterSection() -> NSView {
        let doneButton = NSButton(
            title: L10n.text("Done", zh: "完成"),
            target: self,
            action: #selector(handleDoneClicked)
        )
        doneButton.bezelStyle = .rounded

        let openShelfButton = NSButton(
            title: L10n.text("Open Clipboard Shelf", zh: "打开剪贴板面板"),
            target: self,
            action: #selector(handleOpenShelfClicked)
        )
        openShelfButton.bezelStyle = .rounded
        openShelfButton.keyEquivalent = "\r"

        let row = NSStackView(views: [NSView(), doneButton, openShelfButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    // MARK: - Sync Helpers

    private func syncAllControls() {
        launchAtLoginCheckbox.state = settings.launchAtLogin ? .on : .off
        syncShortcutRows()
        refreshAccessibilityStatus()
    }

    private func syncShortcutRows() {
        let appearance = window.effectiveAppearance
        let chordMap: [HotkeyAction: HotkeyChord] = [
            .toggleShelf: settings.shelfHotkey,
            .toggleStack: settings.stackHotkey,
            .pasteNextStack: settings.stackPasteNextHotkey
        ]

        var anyConflict = false
        for action in HotkeyAction.allCases {
            let conflicted = (hotkeyRegistrationStatus[action] == false)
            if conflicted { anyConflict = true }
            if let chord = chordMap[action] {
                shortcutBadges[action]?.configure(
                    chordText: chord.displayString,
                    conflicted: conflicted,
                    appearance: appearance
                )
            }
            shortcutConflictLabels[action]?.isHidden = !conflicted
        }

        fixShortcutsButton?.isHidden = !anyConflict
        shortcutConflictSummaryLabel?.isHidden = !anyConflict
    }

    private func refreshDynamicAppearance() {
        let appearance = window.effectiveAppearance
        for card in sectionCards {
            card.updateAppearance(appearance)
        }
        for badge in shortcutBadges.values {
            badge.updateAppearance(appearance)
        }
    }

    // MARK: - Actions

    @objc private func handleGrantAccessibilityClicked() {
        if !PasteService.isAccessibilityTrusted(prompt: false) {
            _ = PasteService.isAccessibilityTrusted(prompt: true)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshAccessibilityStatus()
    }

    @objc private func handleLaunchAtLoginChanged() {
        let wantsEnable = (launchAtLoginCheckbox.state == .on)
        // Mirror SettingsWindowController: SMAppService.mainApp requires a packaged .app bundle.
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
            let updated = store.updateSettings { $0.launchAtLogin = wantsEnable }
            settings = updated
            onSettingsChanged?(updated)
        } catch {
            launchAtLoginCheckbox.state = wantsEnable ? .off : .on
            presentInfoAlert(
                title: L10n.text("Unable to Update Launch at Login", zh: "无法更新开机自启设置"),
                message: error.localizedDescription
            )
        }
    }

    @objc private func handleOpenHotkeySettings() {
        onOpenHotkeySettings?()
    }

    @objc private func handleOpenShelfClicked() {
        close()
        onOpenShelf?()
    }

    @objc private func handleDoneClicked() {
        close()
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
