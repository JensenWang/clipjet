import AppKit
import ClipJetCore

/// Visual tone for transient global HUD notifications displayed outside the shelf.
public enum FloatingToastStyle: Sendable {
    case info
    case warning
}

/// Non-activating borderless floating HUD panel that never steals focus from the user's active app.
private final class ToastFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Capsule button inside the floating HUD that accepts a single click without activating ClipJet first.
private final class ToastActionButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Visual-effect container forwarding first mouse clicks immediately to embedded interactive HUD controls.
private final class FirstMouseVisualEffectView: NSVisualEffectView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Displays brief, non-activating floating HUD toasts above all ClipJet panels when the shelf
/// or Paste Stack is hidden (e.g., copy-only fallback, missing Accessibility permission, or empty payload).
@MainActor
public final class FloatingToastController {
    private static let defaultInfoDuration: TimeInterval = 1.8
    private static let defaultActionDuration: TimeInterval = 4.5
    private static let horizontalPadding: CGFloat = 14
    private static let hudHeight: CGFloat = 36
    private static let bottomScreenOffset: CGFloat = 68

    private let panel: ToastFloatingPanel
    private let effectView = FirstMouseVisualEffectView()
    private let iconView = NSImageView()
    private let messageLabel = NSTextField(labelWithString: "")
    private let actionButton = ToastActionButton(title: "", target: nil, action: nil)

    private var dismissWorkItem: DispatchWorkItem?
    private var currentAction: (() -> Void)?
    private var instantNoAnimation: Bool = false
    private var showGeneration: UInt64 = 0

    /// Creates a reusable floating HUD controller initialized with ClipJet's top toast window level.
    public init() {
        self.panel = ToastFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: Self.hudHeight),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        configurePanel()
        buildUI()
    }

    /// Whether the floating HUD is currently visible on screen.
    public var isVisible: Bool {
        panel.isVisible
    }

    /// Applies updated appearance and motion preferences to the floating HUD.
    /// - Parameter settings: Latest persisted application settings.
    public func applySettings(_ settings: AppSettings) {
        instantNoAnimation = settings.instantShowNoAnimation
        Theme.applyAppearance(settings.appearanceMode, to: panel)
        updateDynamicColors()
    }

    /// Presents a transient floating HUD near the bottom center of the active screen.
    /// - Parameters:
    ///   - message: Concise user-facing notification text.
    ///   - style: Semantic visual tone (`.info` or `.warning`).
    ///   - actionTitle: Optional clickable button title (e.g., `"Grant Access"`).
    ///   - duration: Optional auto-dismiss timeout in seconds; defaults to `1.8s` (plain) or `4.5s` (interactive).
    ///   - onAction: Optional closure invoked when the user clicks the action button.
    public func show(
        message: String,
        style: FloatingToastStyle = .info,
        actionTitle: String? = nil,
        duration: TimeInterval? = nil,
        onAction: (() -> Void)? = nil
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        showGeneration &+= 1
        let expectedGen = showGeneration

        let hasAction = (actionTitle?.isEmpty == false) && (onAction != nil)
        currentAction = hasAction ? onAction : nil
        panel.ignoresMouseEvents = !hasAction

        // Configure semantic icon and message text before computing fitted HUD bounds.
        let symbolName = style == .warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        let symbolColor: NSColor = style == .warning ? .systemOrange : .secondaryLabelColor
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        iconView.contentTintColor = symbolColor

        messageLabel.stringValue = trimmed
        if let actionTitle, hasAction {
            actionButton.title = actionTitle
            actionButton.isHidden = false
        } else {
            actionButton.title = ""
            actionButton.isHidden = true
        }

        updateDynamicColors()
        layoutAndPositionHUD()

        if instantNoAnimation {
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0.0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
        }

        let resolvedDuration = duration ?? (hasAction ? Self.defaultActionDuration : Self.defaultInfoDuration)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.showGeneration == expectedGen else { return }
            self.hide(immediate: false)
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.4, resolvedDuration), execute: work)
    }

    /// Dismisses the floating HUD either immediately or with a short fade-out animation.
    /// - Parameter immediate: When `true`, hides synchronously without animating.
    public func hide(immediate: Bool = false) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        currentAction = nil

        guard panel.isVisible else { return }
        showGeneration &+= 1
        let expectedGen = showGeneration

        if immediate || instantNoAnimation {
            panel.orderOut(nil)
            panel.alphaValue = 1.0
            return
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.showGeneration == expectedGen else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1.0
            }
        }
    }

    /// Returns the window level assigned to the toast panel (exposed for layout/z-order verification).
    public var windowLevel: NSWindow.Level {
        panel.level
    }

    // MARK: - Setup & Layout

    private func configurePanel() {
        panel.level = Theme.toastWindowLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isMovable = false
    }

    private func buildUI() {
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = Self.hudHeight * 0.5
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.borderWidth = 0.75
        effectView.layer?.masksToBounds = true
        panel.contentView = effectView

        iconView.imageScaling = .scaleNone
        effectView.addSubview(iconView)

        messageLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        messageLabel.textColor = .labelColor
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.maximumNumberOfLines = 1
        effectView.addSubview(messageLabel)

        actionButton.bezelStyle = .rounded
        actionButton.controlSize = .small
        actionButton.font = .systemFont(ofSize: 11.5, weight: .semibold)
        actionButton.target = self
        actionButton.action = #selector(handleActionClicked)
        actionButton.isHidden = true
        effectView.addSubview(actionButton)

        updateDynamicColors()
    }

    private func updateDynamicColors() {
        let isDark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectView.material = isDark ? .hudWindow : .popover
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            effectView.layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.18)
                : NSColor.black.withAlphaComponent(0.12)).cgColor
        }
    }

    private func layoutAndPositionHUD() {
        let screen = targetScreen()
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1_280, height: 800)
        let maxHUDWidth = min(580, max(260, visible.width - 64))

        let iconSize: CGFloat = 16
        let iconGap: CGFloat = 8
        let actionGap: CGFloat = actionButton.isHidden ? 0 : 10
        let actionWidth: CGFloat = actionButton.isHidden
            ? 0
            : min(140, max(76, ceil(actionButton.intrinsicContentSize.width) + 8))

        let chromeWidth = Self.horizontalPadding * 2 + iconSize + iconGap + actionGap + actionWidth
        let maxTextWidth = max(100, maxHUDWidth - chromeWidth)
        let naturalTextWidth = ceil(messageLabel.intrinsicContentSize.width) + 4
        let textWidth = min(maxTextWidth, naturalTextWidth)
        let totalWidth = chromeWidth + textWidth

        let originX = floor(visible.midX - totalWidth * 0.5)
        let originY = floor(visible.minY + Self.bottomScreenOffset)
        let frame = NSRect(x: originX, y: originY, width: totalWidth, height: Self.hudHeight)
        panel.setFrame(frame, display: false)
        effectView.frame = NSRect(origin: .zero, size: frame.size)

        var x = Self.horizontalPadding
        iconView.frame = NSRect(x: x, y: floor((Self.hudHeight - iconSize) * 0.5), width: iconSize, height: iconSize)
        x += iconSize + iconGap

        let labelH: CGFloat = 17
        messageLabel.frame = NSRect(x: x, y: floor((Self.hudHeight - labelH) * 0.5), width: textWidth, height: labelH)
        x += textWidth + actionGap

        if !actionButton.isHidden {
            let btnH: CGFloat = 22
            actionButton.frame = NSRect(x: x, y: floor((Self.hudHeight - btnH) * 0.5), width: actionWidth, height: btnH)
        }
    }

    private func targetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    @objc private func handleActionClicked() {
        let action = currentAction
        hide(immediate: true)
        action?()
    }
}
