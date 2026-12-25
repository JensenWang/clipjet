import AppKit
import ClipJetCore
import ClipJetSystem

/// Dual-theme semantic design tokens for ClipJet's Raycast-inspired minimalist Paste Stack UI.
/// Resolves dynamically against the active Aqua / Dark Aqua appearance without adding loud chrome.
enum StackPalette {
    static let hairline = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.075),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.07)
    )

    static let backdropTint = dynamic(
        dark: NSColor(srgbRed: 0.094, green: 0.098, blue: 0.114, alpha: 0.76),
        light: NSColor(srgbRed: 0.980, green: 0.982, blue: 0.990, alpha: 0.58)
    )

    static let textPrimary = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.92),
        light: NSColor(srgbRed: 17.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.92)
    )

    static let textSecondary = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.56),
        light: NSColor(srgbRed: 17.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.56)
    )

    static let textTertiary = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.34),
        light: NSColor(srgbRed: 17.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.36)
    )

    static let rowNextFill = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.045),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.032)
    )

    static let rowHoverFill = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.055),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.042)
    )

    static let rowActiveFill = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.095),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.07)
    )

    static let rowActiveBorder = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.08),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.06)
    )

    static let nextIndicatorBar = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.72),
        light: NSColor(srgbRed: 17.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.72)
    )

    static let recRed = dynamic(
        dark: NSColor(hex: "#FF5A52"),
        light: NSColor(hex: "#DC3C36")
    )

    static let recSoftFill = dynamic(
        dark: NSColor(srgbRed: 1.0, green: 90.0 / 255.0, blue: 82.0 / 255.0, alpha: 0.12),
        light: NSColor(srgbRed: 220.0 / 255.0, green: 60.0 / 255.0, blue: 54.0 / 255.0, alpha: 0.095)
    )

    static let amberFill = dynamic(
        dark: NSColor(srgbRed: 245.0 / 255.0, green: 158.0 / 255.0, blue: 11.0 / 255.0, alpha: 0.11),
        light: NSColor(srgbRed: 217.0 / 255.0, green: 119.0 / 255.0, blue: 6.0 / 255.0, alpha: 0.09)
    )

    static let amberText = dynamic(
        dark: NSColor(hex: "#F5C36B"),
        light: NSColor(hex: "#8F5608")
    )

    static let orangeWarningFill = dynamic(
        dark: NSColor(srgbRed: 249.0 / 255.0, green: 115.0 / 255.0, blue: 22.0 / 255.0, alpha: 0.12),
        light: NSColor(srgbRed: 234.0 / 255.0, green: 88.0 / 255.0, blue: 12.0 / 255.0, alpha: 0.09)
    )

    static let orangeWarningText = dynamic(
        dark: NSColor(hex: "#FDBA74"),
        light: NSColor(hex: "#9A3412")
    )

    static let keycapFill = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.085),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.055)
    )

    static let keycapBorder = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.10),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.08)
    )

    static let keycapText = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.68),
        light: NSColor(srgbRed: 17.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.62)
    )

    static let iconTileFill = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.07),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.045)
    )

    static let iconTileBorder = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.08),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.065)
    )

    static let ghostHoverFill = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.085),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.06)
    )

    static let ctaFill = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.11),
        light: NSColor(srgbRed: 17.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.075)
    )

    static let ctaHoverFill = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.16),
        light: NSColor(srgbRed: 17.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.12)
    )

    static let ctaPressedFill = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.21),
        light: NSColor(srgbRed: 17.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.16)
    )

    static let ctaText = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.94),
        light: NSColor(srgbRed: 17.0 / 255.0, green: 19.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.92)
    )

    static let closeDotRest = dynamic(
        dark: NSColor(calibratedWhite: 1.0, alpha: 0.18),
        light: NSColor(calibratedWhite: 0.0, alpha: 0.16)
    )

    static let closeDotHover = NSColor(hex: "#FF5F57")

    /// Creates an appearance-adaptive `NSColor` switching automatically between Dark Aqua and Aqua.
    /// - Parameters:
    ///   - dark: Resolved color used under Dark Aqua.
    ///   - light: Resolved color used under Aqua.
    /// - Returns: Dynamic `NSColor` instance.
    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}

/// Visual-effect root container providing frosted HUD/popover glass and only internal 0.5pt top/bottom
/// hairline dividers. Relies solely on macOS's native window corners and rim without any inner border stroke.
final class StackPanelBackgroundView: NSVisualEffectView {
    /// Invoked whenever AppKit lays out this view so the owning controller can keep hairline dividers synced.
    var onLayout: (() -> Void)?

    private let tintView = NSView()
    private let topDividerLayer = CALayer()
    private let bottomDividerLayer = CALayer()

    private var topDividerY: CGFloat = 0
    private var bottomDividerY: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        state = .active
        blendingMode = .behindWindow
        wantsLayer = true
        setupChromeLayers()
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func layout() {
        super.layout()
        onLayout?()
        updateChromeFrames()
    }

    /// Positions the internal 0.5pt top and bottom hairline dividers separating header, list, and footer.
    /// - Parameters:
    ///   - topY: Vertical offset from the top edge of this view (in points).
    ///   - bottomY: Vertical offset from the bottom edge of this view (in points).
    func setDividerPositions(topFromTop topY: CGFloat, bottomFromBottom bottomY: CGFloat) {
        topDividerY = topY
        bottomDividerY = bottomY
        updateChromeFrames()
    }

    /// Refreshes frosted material, subtle glass tint, and internal hairline divider colors.
    func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        material = isDark ? .hudWindow : .popover
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tintView.layer?.backgroundColor = StackPalette.backdropTint.cgColor
            let dividerColor = StackPalette.hairline.cgColor
            topDividerLayer.backgroundColor = dividerColor
            bottomDividerLayer.backgroundColor = dividerColor
        }
    }

    private func setupChromeLayers() {
        // Place the subtle glass tint as the bottom-most subview so it composites above NSVisualEffectView's blur material.
        tintView.wantsLayer = true
        tintView.frame = bounds
        tintView.autoresizingMask = [.width, .height]
        addSubview(tintView)

        guard let rootLayer = layer else { return }
        topDividerLayer.zPosition = 20
        bottomDividerLayer.zPosition = 20

        rootLayer.addSublayer(topDividerLayer)
        rootLayer.addSublayer(bottomDividerLayer)
    }

    private func updateChromeFrames() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if topDividerY > 0 {
            topDividerLayer.isHidden = false
            topDividerLayer.frame = NSRect(x: 0, y: max(0, bounds.height - topDividerY), width: bounds.width, height: 0.5)
        } else {
            topDividerLayer.isHidden = true
        }
        if bottomDividerY > 0 {
            bottomDividerLayer.isHidden = false
            bottomDividerLayer.frame = NSRect(x: 0, y: max(0, bottomDividerY), width: bounds.width, height: 0.5)
        } else {
            bottomDividerLayer.isHidden = true
        }
        CATransaction.commit()
    }
}

/// Minimalist 11×11 circular close dot centered inside the 40pt header bar (with a generous 20×20 hit target).
/// Renders muted translucent chrome at rest and transitions to coral red with a subtle `×` glyph on hover.
final class StackCloseDotButton: NSButton {
    private let dotView = NSView()
    private let glyphView = NSImageView()
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        title = ""
        keyEquivalent = ""
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setupLayout()
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 20, height: 20) }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        return bounds.contains(localPoint) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Updates localized tooltip and VoiceOver/accessibility label for the close button.
    /// - Parameter label: Localized `"Close"` / `"关闭"` title.
    func configure(accessibilityLabel label: String) {
        toolTip = label
        setAccessibilityTitle(label)
        setAccessibilityLabel(label)
    }

    private func setupLayout() {
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 5.5
        dotView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dotView)

        let xmark = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 6.5, weight: .bold))
        xmark?.isTemplate = true
        glyphView.image = xmark
        glyphView.contentTintColor = NSColor(srgbRed: 0.30, green: 0.04, blue: 0.03, alpha: 0.85)
        glyphView.alphaValue = 0
        glyphView.translatesAutoresizingMaskIntoConstraints = false
        dotView.addSubview(glyphView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 20),
            heightAnchor.constraint(equalToConstant: 20),
            dotView.widthAnchor.constraint(equalToConstant: 11),
            dotView.heightAnchor.constraint(equalToConstant: 11),
            dotView.centerXAnchor.constraint(equalTo: centerXAnchor),
            dotView.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyphView.centerXAnchor.constraint(equalTo: dotView.centerXAnchor),
            glyphView.centerYAnchor.constraint(equalTo: dotView.centerYAnchor)
        ])
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dotView.layer?.backgroundColor = (isHovered ? StackPalette.closeDotHover : StackPalette.closeDotRest).cgColor
            glyphView.alphaValue = isHovered ? 1.0 : 0.0
        }
    }
}

/// Frameless ghost recording toggle in the Paste Stack header.
/// Shows a quiet hollow dot with zero border at rest, a soft red tint while recording, and a warm amber
/// tint when recording is enabled while global clipboard capture is paused. Supports `AXPress`.
final class RecordingIndicatorPillView: NSView {
    /// Visual emphasis state reflecting recording and capture pause flags.
    enum VisualState: Equatable {
        case idle
        case recording
        case pausedWarning
    }

    /// Invoked when the user clicks or triggers `AXPress` on the button to toggle recording mode.
    var onToggleRecording: ((Bool) -> Void)?

    /// Active visual emphasis state reflecting current recording and pause status.
    private(set) var visualState: VisualState = .idle {
        didSet {
            guard oldValue != visualState else { return }
            updateColors()
        }
    }

    /// Exposed localized caption for accessibility checks and tests.
    var labelText: String { recordingLabel.stringValue }

    private let dotView = NSView()
    private let recordingLabel = NSTextField(labelWithString: "")
    private var isRecordingState = false
    private var isHovered = false
    private var reduceMotion = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setupLayout()
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width, height: 24)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        return bounds.contains(localPoint) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateColors()
    }

    override func mouseDown(with event: NSEvent) {
        // Claim mouseDown so the movable panel background does not swallow clicks before mouseUp.
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        onToggleRecording?(!isRecordingState)
    }

    /// Exposes native `AXPress` action so VoiceOver and GUI automation tools can toggle recording directly.
    /// - Returns: Always `true` after dispatching `onToggleRecording`.
    override func accessibilityPerformPress() -> Bool {
        onToggleRecording?(!isRecordingState)
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Synchronizes the status dot, localized label, pulse animation, and ghost tint with capture state.
    /// - Parameters:
    ///   - isRecording: Whether Paste Stack automatic recording is enabled.
    ///   - isPaused: Whether global clipboard capture is currently paused.
    ///   - instantNoAnimation: Disables dot pulse animation when `true`.
    func update(isRecording: Bool, isPaused: Bool, instantNoAnimation: Bool = false) {
        self.isRecordingState = isRecording
        self.reduceMotion = instantNoAnimation
        toolTip = L10n.text(
            "When enabled, copies from other apps are added to the Paste Stack automatically",
            zh: "开启后，在外部应用复制的内容会自动加入粘贴队列"
        )
        if isRecording && !isPaused {
            recordingLabel.stringValue = L10n.text("Rec", zh: "录制中")
            visualState = .recording
            let label = L10n.text("Stop Paste Stack recording", zh: "停止录制模式")
            setAccessibilityLabel(label)
            setAccessibilityTitle(recordingLabel.stringValue)
        } else if isRecording && isPaused {
            recordingLabel.stringValue = L10n.text("Paused", zh: "已暂停")
            visualState = .pausedWarning
            let label = L10n.text("Recording paused because capture is paused", zh: "录制已暂停（监听已暂停）")
            setAccessibilityLabel(label)
            setAccessibilityTitle(recordingLabel.stringValue)
        } else {
            recordingLabel.stringValue = L10n.text("Rec", zh: "录制")
            visualState = .idle
            let label = L10n.text("Start Paste Stack recording", zh: "开启录制模式")
            setAccessibilityLabel(label)
            setAccessibilityTitle(recordingLabel.stringValue)
        }
        updateColors()
        updatePulseAnimation()
        invalidateIntrinsicContentSize()
    }

    private func setupLayout() {
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3
        dotView.translatesAutoresizingMaskIntoConstraints = false

        recordingLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        recordingLabel.lineBreakMode = .byTruncatingTail
        recordingLabel.setContentHuggingPriority(.required, for: .horizontal)
        recordingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = NSStackView(views: [dotView, recordingLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            dotView.widthAnchor.constraint(equalToConstant: 6),
            dotView.heightAnchor.constraint(equalToConstant: 6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderWidth = 0
            layer?.borderColor = nil
            switch visualState {
            case .idle:
                layer?.backgroundColor = (isHovered ? StackPalette.ghostHoverFill : .clear).cgColor
                dotView.layer?.backgroundColor = NSColor.clear.cgColor
                dotView.layer?.borderWidth = 1.25
                dotView.layer?.borderColor = StackPalette.textTertiary.cgColor
                recordingLabel.textColor = isHovered ? StackPalette.textPrimary : StackPalette.textSecondary
            case .recording:
                layer?.backgroundColor = StackPalette.recSoftFill.cgColor
                dotView.layer?.backgroundColor = StackPalette.recRed.cgColor
                dotView.layer?.borderWidth = 0
                dotView.layer?.borderColor = nil
                recordingLabel.textColor = StackPalette.recRed
            case .pausedWarning:
                layer?.backgroundColor = StackPalette.amberFill.cgColor
                dotView.layer?.backgroundColor = StackPalette.amberText.cgColor
                dotView.layer?.borderWidth = 0
                dotView.layer?.borderColor = nil
                recordingLabel.textColor = StackPalette.amberText
            }
        }
    }

    private func updatePulseAnimation() {
        let key = "clipjet.rec.pulse"
        guard visualState == .recording && !reduceMotion else {
            dotView.layer?.removeAnimation(forKey: key)
            dotView.layer?.opacity = 1.0
            return
        }
        if dotView.layer?.animation(forKey: key) != nil { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.42
        pulse.duration = 0.85
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dotView.layer?.add(pulse, forKey: key)
    }
}

/// Frameless ghost button switching Paste Stack execution order between FIFO (oldest first)
/// and LIFO (newest first) while keeping Row 0 as the next item to paste.
final class OrderTogglePillButton: NSButton {
    private var isLIFO = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        imagePosition = .imageLeading
        imageHugsTitle = true
        font = .systemFont(ofSize: 11.5, weight: .medium)
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        keyEquivalent = ""
        update(lifo: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 14, height: 24)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        return bounds.contains(localPoint) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Updates button label, monochrome directional arrow, and bilingual tooltip for the active order mode.
    /// - Parameter lifo: `true` for LIFO (newest copied first), `false` for FIFO (oldest copied first).
    func update(lifo: Bool) {
        isLIFO = lifo
        let symbolName = lifo ? "arrow.up" : "arrow.down"
        let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
        symbol?.isTemplate = true
        image = symbol

        toolTip = lifo
            ? L10n.text(
                "Current: LIFO (Newest first) — Click to switch to FIFO (Top row is always next)",
                zh: "当前：后复制先贴（LIFO）— 点击切为先复制先贴（顶部始终为下一项）"
            )
            : L10n.text(
                "Current: FIFO (Oldest first) — Click to switch to LIFO (Top row is always next)",
                zh: "当前：先复制先贴（FIFO）— 点击切为后复制先贴（顶部始终为下一项）"
            )
        setAccessibilityLabel(toolTip)
        updateColors()
        invalidateIntrinsicContentSize()
    }

    private func updateColors() {
        let caption = isLIFO
            ? L10n.text("LIFO", zh: "先贴新")
            : L10n.text("FIFO", zh: "先贴旧")
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isHovered ? StackPalette.ghostHoverFill : .clear).cgColor
            let textColor = isHovered ? StackPalette.textPrimary : StackPalette.textSecondary
            contentTintColor = textColor.withAlphaComponent(isHovered ? 0.92 : 0.78)
            attributedTitle = NSAttributedString(
                string: caption,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: textColor
                ]
            )
        }
    }
}

/// Compact neutral inline action button rendered inside the full-bleed `StackBannerView` strip.
private final class BannerActionButton: NSButton {
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        keyEquivalent = ""
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var title: String {
        didSet {
            updateColors()
            invalidateIntrinsicContentSize()
        }
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 16, height: 22)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isHovered ? StackPalette.ctaHoverFill : StackPalette.ctaFill).cgColor
            layer?.borderColor = StackPalette.keycapBorder.cgColor
            attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: StackPalette.textPrimary
                ]
            )
        }
    }
}

/// Full-bleed clickable persistent warning strip reused across capture-paused and Accessibility guidance states.
/// Recomputes wrapping width from live bounds so arbitrarily long bilingual copy never clips or self-locks on resize.
final class StackBannerView: NSView {
    /// Semantic color palette rendered by the warning strip.
    enum Style: Equatable {
        case yellowWarning
        case orangeWarning
    }

    /// Invoked when the user clicks either the strip surface or its trailing action button.
    var onAction: (() -> Void)?

    private var style: Style = .yellowWarning
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let actionButton = BannerActionButton(frame: .zero)
    private let bottomHairline = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(bottomHairline)
        setupLayout()
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Updates banner visual tone, wrapped message copy, and optional trailing action button caption.
    /// - Parameters:
    ///   - style: Semantic color palette (`.yellowWarning` or `.orangeWarning`).
    ///   - message: Multi-line localized guidance message.
    ///   - actionTitle: Optional trailing button title; pass `nil` or empty to hide the button.
    func configure(style: Style, message: String, actionTitle: String?) {
        self.style = style
        messageLabel.stringValue = message
        let showsButton = !(actionTitle?.isEmpty ?? true)
        actionButton.title = actionTitle ?? ""
        actionButton.isHidden = !showsButton
        applyColors()
        if bounds.width > 0 {
            updatePreferredLabelWidthIfNeeded()
        } else {
            messageLabel.preferredMaxLayoutWidth = showsButton ? 196 : 296
        }
        messageLabel.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        guard bounds.contains(localPoint) else { return nil }
        if !actionButton.isHidden,
           let target = super.hitTest(point),
           target === actionButton || target.isDescendant(of: actionButton) {
            return target
        }
        return self
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        // Claim mouseDown so the movable floating panel background does not swallow the click before mouseUp.
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            onAction?()
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bottomHairline.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 0.5)
        CATransaction.commit()
        updatePreferredLabelWidthIfNeeded()
    }

    private func updatePreferredLabelWidthIfNeeded() {
        guard bounds.width > 0 else { return }
        let horizontalInsets: CGFloat = 24
        let buttonReserve: CGFloat = actionButton.isHidden
            ? 0
            : ceil(actionButton.intrinsicContentSize.width) + 8
        let availableLabelWidth = max(80, floor(bounds.width - horizontalInsets - buttonReserve))
        if abs(messageLabel.preferredMaxLayoutWidth - availableLabelWidth) > 0.5 {
            messageLabel.preferredMaxLayoutWidth = availableLabelWidth
            messageLabel.invalidateIntrinsicContentSize()
            invalidateIntrinsicContentSize()
            super.layout()
        }
    }

    private func setupLayout() {
        messageLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        messageLabel.isSelectable = false
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 0
        messageLabel.usesSingleLineMode = false
        messageLabel.cell?.wraps = true
        messageLabel.preferredMaxLayoutWidth = 296
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.target = self
        actionButton.action = #selector(handleActionButtonClicked)
        actionButton.isHidden = true
        actionButton.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [messageLabel, actionButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        row.detachesHiddenViews = true
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bottomHairline.backgroundColor = StackPalette.hairline.cgColor
            switch style {
            case .yellowWarning:
                layer?.backgroundColor = StackPalette.amberFill.cgColor
                messageLabel.textColor = StackPalette.amberText
            case .orangeWarning:
                layer?.backgroundColor = StackPalette.orangeWarningFill.cgColor
                messageLabel.textColor = StackPalette.orangeWarningText
            }
        }
    }

    @objc private func handleActionButtonClicked() {
        onAction?()
    }
}

/// Non-activating floating utility panel with conditional key focus (`becomesKeyOnlyIfNeeded = true`).
/// Implements `performClose(_:)` directly so `⌘W` and our custom header close dot close cleanly
/// even while the default system close widget is hidden.
final class StackFloatingPanel: NSPanel {
    var hasBeenPositioned = false
    var onEscapeKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) {
            return true
        }
        return StandardMainMenu.forwardKeyEquivalentIfInactive(event)
    }

    override func performClose(_ sender: Any?) {
        if delegate?.windowShouldClose?(self) ?? true {
            close()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onEscapeKey?()
    }
}

/// Raycast-style minimalist checkbox toggle (`纯文本` / `Plain`) for the single-row footer bar.
/// Renders a crisp 12×12 rounded checkbox and quiet caption while exposing standard `AXCheckBox` semantics.
final class StackPlainToggleButton: NSButton {
    private let checkBoxView = NSView()
    private let checkGlyphView = NSImageView()
    private let captionLabel = NSTextField(labelWithString: "")
    private let contentStack = NSStackView()
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        setButtonType(.toggle)
        title = ""
        keyEquivalent = ""
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityRole(.checkBox)
        target = self
        action = #selector(handleSelfToggled)
        setupLayout()
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var state: NSControl.StateValue {
        didSet {
            updateAppearance()
        }
    }

    override var intrinsicContentSize: NSSize {
        let content = contentStack.fittingSize
        return NSSize(width: ceil(content.width) + 10, height: 24)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        return bounds.contains(localPoint) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func accessibilityValue() -> Any? {
        NSNumber(value: state == .on ? 1 : 0)
    }

    /// Updates the localized toggle caption, tooltip, and accessibility title.
    /// - Parameters:
    ///   - title: Localized `"Plain"` / `"纯文本"` caption.
    ///   - tooltip: Localized tooltip explaining local override behavior.
    func configure(title: String, tooltip: String) {
        captionLabel.stringValue = title
        toolTip = tooltip
        setAccessibilityTitle(title)
        setAccessibilityLabel(title)
        updateAppearance()
        invalidateIntrinsicContentSize()
    }

    private func setupLayout() {
        checkBoxView.wantsLayer = true
        checkBoxView.layer?.cornerRadius = 3.5
        checkBoxView.layer?.cornerCurve = .continuous
        checkBoxView.layer?.borderWidth = 1.0
        checkBoxView.translatesAutoresizingMaskIntoConstraints = false

        let checkmark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 7.5, weight: .bold))
        checkmark?.isTemplate = true
        checkGlyphView.image = checkmark
        checkGlyphView.translatesAutoresizingMaskIntoConstraints = false
        checkBoxView.addSubview(checkGlyphView)

        captionLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentHuggingPriority(.required, for: .horizontal)
        captionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        contentStack.setViews([checkBoxView, captionLabel], in: .leading)
        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 4
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            checkBoxView.widthAnchor.constraint(equalToConstant: 12),
            checkBoxView.heightAnchor.constraint(equalToConstant: 12),
            checkGlyphView.centerXAnchor.constraint(equalTo: checkBoxView.centerXAnchor),
            checkGlyphView.centerYAnchor.constraint(equalTo: checkBoxView.centerYAnchor),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    private func updateAppearance() {
        let isOn = (state == .on)
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isOn {
                layer?.backgroundColor = (isHovered ? StackPalette.ctaHoverFill : StackPalette.ctaFill).cgColor
                layer?.borderColor = StackPalette.keycapBorder.cgColor
                checkBoxView.layer?.backgroundColor = StackPalette.textPrimary.cgColor
                checkBoxView.layer?.borderColor = StackPalette.textPrimary.cgColor
                checkGlyphView.contentTintColor = isDark ? NSColor(hex: "#111318") : .white
                checkGlyphView.isHidden = false
                captionLabel.textColor = StackPalette.textPrimary
            } else {
                layer?.backgroundColor = (isHovered ? StackPalette.ghostHoverFill : .clear).cgColor
                layer?.borderColor = NSColor.clear.cgColor
                checkBoxView.layer?.backgroundColor = NSColor.clear.cgColor
                checkBoxView.layer?.borderColor = StackPalette.textTertiary.cgColor
                checkGlyphView.isHidden = true
                captionLabel.textColor = isHovered ? StackPalette.textPrimary : StackPalette.textSecondary
            }
        }
    }

    @objc private func handleSelfToggled() {
        updateAppearance()
        NSAccessibility.post(element: self, notification: .valueChanged)
    }
}

/// Neutral Raycast primary action button featuring an optional leading recording dot and trailing
/// engraved keycap chip (e.g. `⌘⌥V`). Used for both footer `Paste Next` and empty-state `Enable Recording`.
final class StackPrimaryCTAButton: NSButton {
    /// Visual style of the optional 6×6 leading status dot inside the CTA button.
    enum LeadingDotStyle: Equatable {
        case none
        case hollow
        case recordingRed
    }

    /// Optional engraved shortcut keycap text rendered trailing inside the button (e.g. `⌘⌥V`).
    var shortcutBadgeText: String = "" {
        didSet {
            shortcutLabel.stringValue = shortcutBadgeText
            shortcutChip.isHidden = shortcutBadgeText.isEmpty
            needsLayout = true
            invalidateIntrinsicContentSize()
        }
    }

    /// Exposes the rendered primary caption text cleanly for tests.
    var captionText: String { captionLabel.stringValue }

    private let contentStack = NSStackView()
    private let leadingDotView = NSView()
    private let captionLabel = NSTextField(labelWithString: "")
    private let shortcutChip = NSView()
    private let shortcutLabel = NSTextField(labelWithString: "")
    private var leadingDotStyle: LeadingDotStyle = .none
    private var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        title = ""
        keyEquivalent = ""
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setupLayout()
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
                isPressed = false
            }
            updateColors()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        return bounds.contains(localPoint) ? self : nil
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateColors()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        updateColors()
        super.mouseDown(with: event)
        isPressed = false
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override var intrinsicContentSize: NSSize {
        let content = contentStack.fittingSize
        let pad: CGFloat = shortcutBadgeText.isEmpty ? 20 : 12
        return NSSize(width: ceil(content.width) + pad, height: 26)
    }

    /// Configures button caption, optional engraved keycap badge, and optional leading recording dot
    /// without binding Return as `keyEquivalent`.
    /// - Parameters:
    ///   - caption: Primary button caption.
    ///   - shortcut: Optional shortcut hint rendered inside the engraved keycap (e.g. `⌘⌥V`).
    ///   - leadingDot: Optional leading 6×6 dot style (used by the empty-state recording button).
    func configure(caption: String, shortcut: String = "", leadingDot: LeadingDotStyle = .none) {
        captionLabel.stringValue = caption
        shortcutBadgeText = shortcut
        leadingDotStyle = leadingDot
        leadingDotView.isHidden = (leadingDot == .none)
        setAccessibilityTitle(shortcut.isEmpty ? caption : "\(caption) (\(shortcut))")
        updateColors()
        invalidateIntrinsicContentSize()
    }

    private func setupLayout() {
        leadingDotView.wantsLayer = true
        leadingDotView.layer?.cornerRadius = 3
        leadingDotView.translatesAutoresizingMaskIntoConstraints = false
        leadingDotView.isHidden = true

        captionLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        captionLabel.alignment = .center
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.setContentHuggingPriority(.required, for: .horizontal)
        captionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        shortcutChip.wantsLayer = true
        shortcutChip.layer?.cornerRadius = 4
        shortcutChip.layer?.cornerCurve = .continuous
        shortcutChip.layer?.borderWidth = 0.5
        shortcutChip.translatesAutoresizingMaskIntoConstraints = false
        shortcutChip.isHidden = true

        shortcutLabel.font = .systemFont(ofSize: 10, weight: .medium)
        shortcutLabel.alignment = .center
        shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutChip.addSubview(shortcutLabel)

        NSLayoutConstraint.activate([
            shortcutChip.heightAnchor.constraint(equalToConstant: 18),
            shortcutChip.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
            shortcutLabel.leadingAnchor.constraint(equalTo: shortcutChip.leadingAnchor, constant: 3.5),
            shortcutLabel.trailingAnchor.constraint(equalTo: shortcutChip.trailingAnchor, constant: -3.5),
            shortcutLabel.centerYAnchor.constraint(equalTo: shortcutChip.centerYAnchor)
        ])

        contentStack.setViews([leadingDotView, captionLabel, shortcutChip], in: .center)
        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 5
        contentStack.detachesHiddenViews = true
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            leadingDotView.widthAnchor.constraint(equalToConstant: 6),
            leadingDotView.heightAnchor.constraint(equalToConstant: 6),
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6)
        ])
    }

    private func updateColors() {
        alphaValue = isEnabled ? 1.0 : 0.48
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill: NSColor
            if !isEnabled {
                fill = StackPalette.ctaFill
            } else if isPressed {
                fill = StackPalette.ctaPressedFill
            } else if isHovered {
                fill = StackPalette.ctaHoverFill
            } else {
                fill = StackPalette.ctaFill
            }
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = StackPalette.keycapBorder.cgColor

            captionLabel.textColor = StackPalette.ctaText
            shortcutChip.layer?.backgroundColor = StackPalette.keycapFill.cgColor
            shortcutChip.layer?.borderColor = StackPalette.keycapBorder.cgColor
            shortcutLabel.textColor = StackPalette.keycapText

            switch leadingDotStyle {
            case .none:
                break
            case .hollow:
                leadingDotView.layer?.backgroundColor = NSColor.clear.cgColor
                leadingDotView.layer?.borderWidth = 1.25
                leadingDotView.layer?.borderColor = StackPalette.textSecondary.cgColor
            case .recordingRed:
                leadingDotView.layer?.backgroundColor = StackPalette.recRed.cgColor
                leadingDotView.layer?.borderWidth = 0
                leadingDotView.layer?.borderColor = nil
            }
        }
    }
}

/// Quiet 22×22 icon-only trash Clear button for the single-row footer bar.
/// Remains frameless and monochrome at rest and softly tints coral red on hover.
final class StackClearButton: NSButton {
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        imagePosition = .imageOnly
        title = ""
        keyEquivalent = ""
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        let symbol = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        symbol?.isTemplate = true
        image = symbol
        (cell as? NSButtonCell)?.imageDimsWhenDisabled = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22)
        ])
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { isHovered = false }
            updateAppearance()
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        return bounds.contains(localPoint) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    /// Updates localized accessibility title and hover tooltip.
    /// - Parameters:
    ///   - accessibilityTitle: Localized `"Clear"` / `"清空"` button name for VoiceOver and automation.
    ///   - tooltip: Localized tooltip explaining the 5-second undo toast.
    func configure(accessibilityTitle: String, tooltip: String) {
        setAccessibilityTitle(accessibilityTitle)
        setAccessibilityLabel(accessibilityTitle)
        self.toolTip = tooltip
        updateAppearance()
    }

    private func updateAppearance() {
        alphaValue = isEnabled ? 1.0 : 0.45
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isHovered && isEnabled {
                layer?.backgroundColor = StackPalette.recSoftFill.cgColor
                contentTintColor = StackPalette.recRed
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                contentTintColor = StackPalette.textSecondary
            }
        }
    }
}

/// Right-click-aware ghost button helper used inside `StackPasteAllSplitView`.
private final class SplitSegmentButton: NSButton {
    var onRightClick: ((NSEvent) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var horizontalPadding: CGFloat = 10
    /// Suppresses `NSButtonCell`'s built-in title rendering when an explicit `NSTextField` subview draws the label,
    /// avoiding AppKit's dark disabled-emboss artifact in Dark Mode while preserving `title` for accessibility/tests.
    var suppressBuiltInTitleDraw = false
    private var trackingArea: NSTrackingArea?

    override func draw(_ dirtyRect: NSRect) {
        if suppressBuiltInTitleDraw { return }
        super.draw(dirtyRect)
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + horizontalPadding, height: 24)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        return bounds.contains(localPoint) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }

    override func rightMouseDown(with event: NSEvent) {
        if let onRightClick {
            onRightClick(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}

/// Frameless ghost split control pairing `Paste All` / `Copy All` with a compact chevron dropdown
/// (plus right-click support on both segments) for picking the combined join separator.
final class StackPasteAllSplitView: NSView {
    /// Invoked when the main `Paste All` button segment is clicked.
    var onPasteAll: (() -> Void)?
    /// Invoked to construct the join-separator context menu shown from the chevron or right-click.
    var menuProvider: (() -> NSMenu)?

    /// Exposed primary button for test inspection (e.g. `isEnabled`, `keyEquivalent`, `title`).
    var primaryButtonForTesting: NSButton { mainButton }
    /// Exposed chevron trigger button for test inspection.
    var separatorButtonForTesting: NSButton { chevronButton }

    private let mainButton = SplitSegmentButton()
    private let mainCaptionLabel = NSTextField(labelWithString: "")
    private let chevronButton = SplitSegmentButton()
    private var isMainHovered = false
    private var isChevronHovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayout()
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Enables or disables both segments of the split control simultaneously.
    var isEnabled: Bool = true {
        didSet {
            mainButton.isEnabled = isEnabled
            chevronButton.isEnabled = isEnabled
            if !isEnabled {
                isMainHovered = false
                isChevronHovered = false
            }
            updateColors()
        }
    }

    /// Configures button caption and tooltips for both main and separator dropdown segments.
    /// - Parameters:
    ///   - title: Localized `"Paste All"` / `"Copy All"` label.
    ///   - mainTooltip: Tooltip for the main action segment.
    ///   - separatorTooltip: Tooltip for the separator dropdown chevron segment.
    func configure(title: String, mainTooltip: String, separatorTooltip: String) {
        mainButton.title = title
        mainCaptionLabel.stringValue = title
        mainButton.toolTip = mainTooltip
        chevronButton.toolTip = separatorTooltip
        chevronButton.setAccessibilityLabel(separatorTooltip)
        updateColors()
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let labelWidth = ceil(mainCaptionLabel.intrinsicContentSize.width) + 10
        return NSSize(width: labelWidth + 16, height: 24)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func setupLayout() {
        mainButton.wantsLayer = true
        mainButton.isBordered = false
        mainButton.keyEquivalent = ""
        mainButton.horizontalPadding = 6
        mainButton.suppressBuiltInTitleDraw = true
        mainButton.layer?.cornerRadius = 6
        mainButton.layer?.cornerCurve = .continuous
        mainButton.target = self
        mainButton.action = #selector(handleMainClicked)
        mainButton.onHoverChanged = { [weak self] inside in
            self?.isMainHovered = inside
            self?.updateColors()
        }
        mainButton.onRightClick = { [weak self] event in
            self?.presentSeparatorMenu(from: event)
        }
        mainButton.setContentHuggingPriority(.required, for: .horizontal)
        mainButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        mainButton.translatesAutoresizingMaskIntoConstraints = false

        mainCaptionLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        mainCaptionLabel.alignment = .center
        mainCaptionLabel.lineBreakMode = .byTruncatingTail
        mainCaptionLabel.setContentHuggingPriority(.required, for: .horizontal)
        mainCaptionLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        mainCaptionLabel.translatesAutoresizingMaskIntoConstraints = false
        mainButton.addSubview(mainCaptionLabel)
        NSLayoutConstraint.activate([
            mainCaptionLabel.leadingAnchor.constraint(equalTo: mainButton.leadingAnchor, constant: 5),
            mainCaptionLabel.trailingAnchor.constraint(equalTo: mainButton.trailingAnchor, constant: -5),
            mainCaptionLabel.centerYAnchor.constraint(equalTo: mainButton.centerYAnchor)
        ])

        chevronButton.wantsLayer = true
        chevronButton.isBordered = false
        chevronButton.keyEquivalent = ""
        chevronButton.horizontalPadding = 0
        chevronButton.layer?.cornerRadius = 6
        chevronButton.layer?.cornerCurve = .continuous
        let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Separator")?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold))
        chevron?.isTemplate = true
        chevronButton.image = chevron
        chevronButton.imagePosition = .imageOnly
        (chevronButton.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
        chevronButton.target = self
        chevronButton.action = #selector(handleChevronClicked)
        chevronButton.onHoverChanged = { [weak self] inside in
            self?.isChevronHovered = inside
            self?.updateColors()
        }
        chevronButton.onRightClick = { [weak self] event in
            self?.presentSeparatorMenu(from: event)
        }
        chevronButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(mainButton)
        addSubview(chevronButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),

            mainButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            mainButton.topAnchor.constraint(equalTo: topAnchor),
            mainButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            mainButton.trailingAnchor.constraint(equalTo: chevronButton.leadingAnchor),

            chevronButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            chevronButton.topAnchor.constraint(equalTo: topAnchor),
            chevronButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            chevronButton.widthAnchor.constraint(equalToConstant: 16)
        ])
    }

    private func updateColors() {
        alphaValue = isEnabled ? 1.0 : 0.42
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let mainFill = (isMainHovered && isEnabled) ? StackPalette.ghostHoverFill : .clear
            let chevronFill = (isChevronHovered && isEnabled) ? StackPalette.ghostHoverFill : .clear
            mainButton.layer?.backgroundColor = mainFill.cgColor
            chevronButton.layer?.backgroundColor = chevronFill.cgColor

            let mainText = (isMainHovered && isEnabled) ? StackPalette.textPrimary : StackPalette.textSecondary
            mainCaptionLabel.textColor = mainText
            chevronButton.contentTintColor = (isChevronHovered && isEnabled) ? StackPalette.textPrimary : StackPalette.textSecondary
        }
    }

    @objc private func handleMainClicked() {
        onPasteAll?()
    }

    @objc private func handleChevronClicked() {
        guard isEnabled, let menu = menuProvider?() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: chevronButton)
    }

    private func presentSeparatorMenu(from event: NSEvent) {
        guard isEnabled, let menu = menuProvider?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

/// Dashed rounded rectangle overlay shown only during active external drag-and-drop hover over the queue list.
final class DashedRoundedBoxView: NSView {
    var strokeColor: NSColor = Theme.pillBorderColor {
        didSet { updateColors() }
    }
    var fillColor: NSColor = Theme.pillBackgroundColor {
        didSet { updateColors() }
    }
    var cornerRadius: CGFloat = 10 {
        didSet { updatePath() }
    }
    var lineWidth: CGFloat = 1.25 {
        didSet { dashedLayer.lineWidth = lineWidth }
    }

    private let dashedLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        dashedLayer.lineDashPattern = [5, 4]
        dashedLayer.lineWidth = lineWidth
        dashedLayer.lineCap = .round
        layer?.addSublayer(dashedLayer)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        updatePath()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func updatePath() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dashedLayer.frame = bounds
        let insetRect = bounds.insetBy(dx: lineWidth, dy: lineWidth)
        if insetRect.width > 0 && insetRect.height > 0 {
            dashedLayer.path = CGPath(roundedRect: insetRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        }
        CATransaction.commit()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dashedLayer.strokeColor = strokeColor.cgColor
            dashedLayer.fillColor = fillColor.cgColor
        }
    }
}

/// Engraved Raycast keycap view (`⌘`, `⇧`, `S`) used in the empty-state shortcut hint row.
private final class StackKeycapView: NSView {
    private let label = NSTextField(labelWithString: "")

    init(symbol: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        translatesAutoresizingMaskIntoConstraints = false

        label.stringValue = symbol
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 18),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = StackPalette.keycapFill.cgColor
            layer?.borderColor = StackPalette.keycapBorder.cgColor
            label.textColor = StackPalette.keycapText
        }
    }
}

/// Minimalist empty-state guide view with no box border. Passes pointer and drag hit-testing through
/// to the underlying table view everywhere except its neutral `Enable Recording Mode` button, so
/// Shelf cards can be dragged anywhere onto an empty queue.
final class PassthroughStackView: NSView {
    /// Invoked when the user clicks the empty-state `Enable Recording Mode` button.
    var onStartRecordingClicked: (() -> Void)?

    /// Exposed CTA button for unit testing clickability vs hit-test passthrough.
    var startRecordingButtonForTesting: NSButton { startRecordingButton }

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let startRecordingButton = StackPrimaryCTAButton()
    private let hintPrefixLabel = NSTextField(labelWithString: "")
    private let hintSuffixLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayout()
        applyLocalization(isRecording: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Refreshes empty-state copy, recording dot state, and engraved shortcut hints for the active language.
    /// - Parameter isRecording: Whether Paste Stack automatic recording is currently enabled.
    func applyLocalization(isRecording: Bool = false) {
        titleLabel.stringValue = L10n.text("Paste Stack is empty", zh: "粘贴队列为空")
        subtitleLabel.stringValue = L10n.text(
            "Enable recording to queue copies, or drag items from Shelf",
            zh: "开启录制连续复制，或从剪贴板拖入条目"
        )
        let cta = isRecording
            ? L10n.text("Recording active · Copy items now", zh: "录制已开启 · 去复制吧")
            : L10n.text("Enable Recording Mode", zh: "开启录制模式")
        startRecordingButton.configure(
            caption: cta,
            shortcut: "",
            leadingDot: isRecording ? .recordingRed : .hollow
        )
        hintPrefixLabel.stringValue = L10n.text("Press", zh: "选中卡片按")
        hintSuffixLabel.stringValue = L10n.text("on a card to queue", zh: "加入队列")
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Passes all pointer/drag events through to `StackTableView` except direct hits on the recording CTA button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        guard bounds.contains(localPoint) else { return nil }
        let buttonPoint = convert(localPoint, to: startRecordingButton)
        if !startRecordingButton.isHidden && startRecordingButton.bounds.contains(buttonPoint) {
            return startRecordingButton
        }
        return nil
    }

    private func setupLayout() {
        iconView.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Empty stack") ?? NSImage()
        iconView.symbolConfiguration = .init(pointSize: 22, weight: .light)
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.alignment = .center

        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.alignment = .center
        subtitleLabel.preferredMaxLayoutWidth = 240
        subtitleLabel.maximumNumberOfLines = 2

        startRecordingButton.target = self
        startRecordingButton.action = #selector(handleStartRecordingClicked)

        hintPrefixLabel.font = .systemFont(ofSize: 11)
        hintSuffixLabel.font = .systemFont(ofSize: 11)

        let hintRow = NSStackView(views: [
            hintPrefixLabel,
            StackKeycapView(symbol: "⌘"),
            StackKeycapView(symbol: "⇧"),
            StackKeycapView(symbol: "S"),
            hintSuffixLabel
        ])
        hintRow.orientation = .horizontal
        hintRow.alignment = .centerY
        hintRow.spacing = 4

        let stack = NSStackView(views: [iconView, titleLabel, subtitleLabel, startRecordingButton, hintRow])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        stack.setCustomSpacing(10, after: iconView)
        stack.setCustomSpacing(14, after: subtitleLabel)
        stack.setCustomSpacing(12, after: startRecordingButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            iconView.contentTintColor = StackPalette.textTertiary
            titleLabel.textColor = StackPalette.textPrimary
            subtitleLabel.textColor = StackPalette.textSecondary
            hintPrefixLabel.textColor = StackPalette.textTertiary
            hintSuffixLabel.textColor = StackPalette.textTertiary
        }
    }

    @objc private func handleStartRecordingClicked() {
        onStartRecordingClicked?()
    }
}

/// Custom table row view suppressing AppKit's opaque blue highlight bar and forwarding selection
/// state directly into the embedded `StackEntryCellView` row.
final class StackTableRowView: NSTableRowView {
    override var isSelected: Bool {
        didSet {
            // AppKit may toggle `isSelected` while initializing a row view before columns are attached.
            guard numberOfColumns > 0 else { return }
            (view(atColumn: 0) as? StackEntryCellView)?.setKeyboardSelected(isSelected)
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        // Translucent rows paint their own subtle hover/next/active fills.
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // Keyboard selection highlight is rendered directly inside `StackEntryCellView`.
    }
}

/// Table view subclass that conditionally activates panel key focus when clicking rows, routes keyboard
/// shortcuts, accepts immediate first-mouse drags/menus, and surfaces external drop highlight state.
final class StackTableView: NSTableView {
    var onContextMenuForRow: ((Int) -> NSMenu?)?
    var onKeyDown: ((NSEvent) -> Bool)?
    var onClickedEmptyArea: (() -> Void)?
    var onExternalDropHighlightChanged: ((Bool, Int?) -> Void)?

    override var needsPanelToBecomeKey: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        if clickedRow >= 0 {
            if let panel = window as? NSPanel {
                if !panel.isKeyWindow {
                    panel.makeKey()
                }
                panel.makeFirstResponder(self)
            }
            super.mouseDown(with: event)
        } else {
            deselectAll(nil)
            onClickedEmptyArea?()
        }
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        guard clickedRow >= 0 else { return nil }
        return onContextMenuForRow?(clickedRow)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingEntered(sender)
        if isExternalCardDrag(sender) && !op.isEmpty {
            onExternalDropHighlightChanged?(true, proposedInsertRow(for: sender))
        }
        return op
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingUpdated(sender)
        if isExternalCardDrag(sender) {
            onExternalDropHighlightChanged?(!op.isEmpty, op.isEmpty ? nil : proposedInsertRow(for: sender))
        }
        return op
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onExternalDropHighlightChanged?(false, nil)
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onExternalDropHighlightChanged?(false, nil)
        super.draggingEnded(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        onExternalDropHighlightChanged?(false, nil)
        super.concludeDragOperation(sender)
    }

    private func proposedInsertRow(for sender: any NSDraggingInfo) -> Int {
        let local = convert(sender.draggingLocation, from: nil)
        let hit = row(at: local)
        if hit >= 0 {
            let rect = self.rect(ofRow: hit)
            return local.y < rect.midY ? hit : (hit + 1)
        }
        return numberOfRows
    }

    private func isExternalCardDrag(_ sender: any NSDraggingInfo) -> Bool {
        guard (sender.draggingSource as? NSTableView) !== self else { return false }
        return sender.draggingPasteboard.types?.contains(CardView.itemIDsPasteboardType) == true
    }
}

/// Frameless 22×22 monochrome hover action button inside each queue row.
/// Supports immediate first-mouse clicks and subtle coral-red hover for destructive removal.
private final class RowInlineActionButton: NSButton {
    var isDangerAction = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let localPoint = convert(point, from: superview)
        return bounds.contains(localPoint) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isHovered && isDangerAction {
                layer?.backgroundColor = StackPalette.recSoftFill.cgColor
                contentTintColor = StackPalette.recRed
            } else if isHovered {
                layer?.backgroundColor = StackPalette.ghostHoverFill.cgColor
                contentTintColor = StackPalette.textPrimary
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                contentTintColor = StackPalette.textSecondary
            }
        }
    }
}

/// Full-bleed 46pt Raycast-style queue row cell featuring in-place index↔grip morphing,
/// unified 24×24 monochrome glyph tiles (real thumbnail for `.image`, real swatch for `.color`),
/// restrained neutral Row-0 indicator + `下一项` tag, progressive hover/selected inline icon actions,
/// and dynamic 300-char content tooltip.
final class StackEntryCellView: NSTableCellView {
    /// Current rendered primary snippet string (exposed internally for live-edit refresh verification).
    var snippetText: String { snippetLabel.stringValue }
    /// Whether this cell currently displays the `Move to Top` button (false for Row 0).
    var showsMoveToTopButton: Bool { !moveToTopButton.isHidden }
    /// Whether the leading image thumbnail layer currently carries a loaded bitmap.
    var hasLoadedThumbnailContents: Bool { thumbImageView.layer?.contents != nil }
    /// Whether the color swatch visual is visible for `.color` items.
    var isColorSwatchVisible: Bool { !colorSwatchView.isHidden }
    /// Displayed `+N` file count text when multiple files are queued.
    var fileCountBadgeText: String { fileMoreLabel.stringValue }
    /// Whether the primary preview label currently uses a monospaced font (`.code` / `.color`).
    var usesMonospacedSnippetFont: Bool {
        snippetLabel.font?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true
    }

    private static let sixDotGripImage: NSImage = {
        let img = NSImage(size: NSSize(width: 8, height: 12), flipped: false) { _ in
            NSColor.black.setFill()
            let r: CGFloat = 0.9
            for cx in [2.0, 6.0] as [CGFloat] {
                for cy in [2.5, 6.0, 9.5] as [CGFloat] {
                    NSBezierPath(ovalIn: NSRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)).fill()
                }
            }
            return true
        }
        img.isTemplate = true
        return img
    }()

    private let rowContainer = NSView()
    private let nextStripeView = NSView()

    // In-place 14×16 slot swapping quiet index numeral <-> 6-dot drag grip on hover
    private let indexGripSlot = NSView()
    private let indexLabel = NSTextField(labelWithString: "")
    private let dragGripView = NSImageView()

    // Unified 24×24 leading visual slot: thumbnail (.image), real swatch (.color), or monochrome glyph tile
    private let leadingVisualSlot = NSView()
    private let thumbImageView = NSView()
    private let thumbPlaceholderIcon = NSImageView()
    private let colorSwatchView = NSView()
    private let colorFillLayer = CALayer()
    private let glyphTileView = NSView()
    private let glyphIconView = NSImageView()

    // Two-line text stack
    private let snippetLabel = NSTextField(labelWithString: "")
    private let fileMoreLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")

    // Trailing slot: swaps quiet Row-0 "下一项" tag <-> frameless monochrome action icons
    private let nextTagWrapper = NSView()
    private let nextTagLabel = NSTextField(labelWithString: "")
    private let actionsStack = NSStackView()
    private let moveToTopButton = RowInlineActionButton()
    private let quickLookButton = RowInlineActionButton()
    private let removeButton = RowInlineActionButton()

    private var entryID: Int64 = 0
    private var isNextRow = false
    private var isHovered = false
    private var isKeyboardSelected = false
    private var instantNoAnimation = false
    private var representedThumbHash: String?
    private var trackingArea: NSTrackingArea?

    private var onMoveToTop: ((Int64) -> Void)?
    private var onQuickLook: ((Int64) -> Void)?
    private var onRemove: ((Int64) -> Void)?

    /// Creates a reusable Raycast-style row cell for the Paste Stack table.
    /// - Parameter identifier: Cell reuse identifier.
    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        setupViews()
        updateVisualState(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        representedThumbHash = nil
        thumbImageView.layer?.contents = nil
        glyphIconView.image = nil
        isHovered = false
        isKeyboardSelected = false
        updateVisualState(animated: false)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        colorFillLayer.frame = colorSwatchView.bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualState(animated: false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateVisualState(animated: !instantNoAnimation)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateVisualState(animated: !instantNoAnimation)
    }

    /// Updates keyboard-selection row highlight and swaps trailing meta tag for quick icon actions.
    /// - Parameter selected: `true` when this table row is currently selected via keyboard or click.
    func setKeyboardSelected(_ selected: Bool) {
        guard isKeyboardSelected != selected else { return }
        isKeyboardSelected = selected
        updateVisualState(animated: false)
    }

    /// Populates row visuals, 24×24 leading tile/thumbnail/swatch, dynamic tooltip, and inline quick actions.
    /// - Parameters:
    ///   - entry: Queued Paste Stack entry to render.
    ///   - displayIndex: One-based execution-order index shown in the leading slot.
    ///   - isNext: When `true` (row 0), highlights the row with a subtle backdrop, 2pt left bar, and `下一项` tag.
    ///   - isSelected: Initial keyboard selection state synchronized from the enclosing row view.
    ///   - thumbCache: Optional shared `ImageThumbCache` used to render `.image` thumbnails asynchronously.
    ///   - instantNoAnimation: Disables hover fade transitions when `true`.
    ///   - onMoveToTop: Callback invoked when the user clicks `Move to Top` on a non-Row-0 entry.
    ///   - onQuickLook: Callback invoked when the user clicks the Quick Look eye button.
    ///   - onRemove: Callback invoked when the user clicks the remove button.
    func configure(
        entry: PasteStackEntry,
        displayIndex: Int,
        isNext: Bool,
        isSelected: Bool,
        thumbCache: ImageThumbCache?,
        instantNoAnimation: Bool,
        onMoveToTop: @escaping (Int64) -> Void,
        onQuickLook: @escaping (Int64) -> Void,
        onRemove: @escaping (Int64) -> Void
    ) {
        self.entryID = entry.id
        self.isNextRow = isNext
        self.isKeyboardSelected = isSelected
        self.instantNoAnimation = instantNoAnimation
        self.onMoveToTop = onMoveToTop
        self.onQuickLook = onQuickLook
        self.onRemove = onRemove

        indexLabel.stringValue = "\(displayIndex)"
        indexLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: isNext ? .semibold : .medium)
        nextStripeView.isHidden = !isNext
        nextTagLabel.stringValue = L10n.text("Next", zh: "下一项")
        moveToTopButton.isHidden = isNext

        moveToTopButton.toolTip = L10n.text("Move to Top (Set as Next)", zh: "移至队首（设为下一项）")
        quickLookButton.toolTip = L10n.text("Quick Look (Space)", zh: "快速预览 (Space)")
        removeButton.toolTip = L10n.text("Remove from Stack (Delete)", zh: "移出队列 (Delete)")
        moveToTopButton.setAccessibilityLabel(moveToTopButton.toolTip)
        quickLookButton.setAccessibilityLabel(quickLookButton.toolTip)
        removeButton.setAccessibilityLabel(removeButton.toolTip)

        // Reset all leading visual modes before activating the entry's specific representation.
        representedThumbHash = nil
        thumbImageView.isHidden = true
        thumbImageView.layer?.contents = nil
        thumbPlaceholderIcon.isHidden = false
        colorSwatchView.isHidden = true
        glyphTileView.isHidden = true
        fileMoreLabel.isHidden = true
        fileMoreLabel.stringValue = ""

        guard let item = entry.item else {
            showGlyphTile(symbol: "doc")
            snippetLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            snippetLabel.stringValue = L10n.text("Item #\(entry.itemID)", zh: "条目 #\(entry.itemID)")
            metaLabel.stringValue = Theme.relativeTimestamp(from: entry.addedAt)
            toolTip = L10n.text("Double-click to paste · Space to preview", zh: "双击直接粘贴 · Space 预览")
            updateVisualState(animated: false)
            return
        }

        let cleanedPreview = item.preview
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let customTitle = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let typeLabel = L10n.label(for: item.type)
        let relTime = Theme.relativeTimestamp(from: item.lastCopiedAt)
        let appName = item.sourceAppName?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch item.type {
        case .image:
            configureImageLeading(item: item, thumbCache: thumbCache)
            snippetLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            let dimText: String? = {
                guard let w = item.imageWidth, let h = item.imageHeight, w > 0, h > 0 else { return nil }
                return "\(w)×\(h)"
            }()
            if !customTitle.isEmpty {
                snippetLabel.stringValue = customTitle
            } else {
                snippetLabel.stringValue = cleanedPreview.isEmpty ? L10n.text("Image", zh: "图片") : cleanedPreview
            }
            metaLabel.stringValue = Self.joinMetaParts([typeLabel, dimText, appName, relTime])

        case .color:
            colorSwatchView.isHidden = false
            let parsed = ContentClassifier.parseColor(item.colorHex ?? item.preview)
            let swatchNSColor = parsed.map {
                NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha)
            } ?? NSColor(hex: item.colorHex ?? item.preview)
            colorFillLayer.backgroundColor = swatchNSColor.cgColor
            let hexText = (parsed?.hexString ?? item.colorHex ?? cleanedPreview).uppercased()
            if !customTitle.isEmpty {
                snippetLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
                snippetLabel.stringValue = customTitle
                metaLabel.stringValue = Self.joinMetaParts([typeLabel, hexText, appName, relTime])
            } else {
                snippetLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .medium)
                snippetLabel.stringValue = hexText
                metaLabel.stringValue = Self.joinMetaParts([typeLabel, appName, relTime])
            }

        case .code:
            showGlyphTile(symbol: "chevron.left.forwardslash.chevron.right")
            snippetLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            if !customTitle.isEmpty {
                snippetLabel.stringValue = customTitle
                let extra = (cleanedPreview.isEmpty || cleanedPreview == customTitle) ? nil : cleanedPreview
                metaLabel.stringValue = Self.joinMetaParts([typeLabel, appName, relTime, extra])
            } else {
                snippetLabel.stringValue = cleanedPreview.isEmpty ? item.displayTitle : cleanedPreview
                metaLabel.stringValue = Self.joinMetaParts([typeLabel, appName, relTime])
            }

        case .link:
            showGlyphTile(symbol: "link")
            snippetLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            let domain = ContentClassifier.domain(from: item.preview)
            let urlPath = Self.compactURLPath(from: item.preview)
            if !customTitle.isEmpty {
                snippetLabel.stringValue = customTitle
                metaLabel.stringValue = Self.joinMetaParts([domain, urlPath, relTime])
            } else {
                snippetLabel.stringValue = domain ?? (cleanedPreview.isEmpty ? item.displayTitle : cleanedPreview)
                if let urlPath {
                    metaLabel.stringValue = urlPath
                } else {
                    metaLabel.stringValue = Self.joinMetaParts([typeLabel, appName, relTime])
                }
            }

        case .file:
            let firstPath = item.filePaths.first ?? cleanedPreview
            showGlyphTile(symbol: firstPath.hasSuffix("/") ? "folder" : "doc")
            snippetLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            let fileName = URL(fileURLWithPath: firstPath).lastPathComponent
            let displayName = !customTitle.isEmpty ? customTitle : (fileName.isEmpty ? firstPath : fileName)
            snippetLabel.stringValue = displayName
            if item.filePaths.count > 1 {
                fileMoreLabel.stringValue = "+\(item.filePaths.count - 1)"
                fileMoreLabel.isHidden = false
                let countCopy = L10n.text("\(item.filePaths.count) files", zh: "共 \(item.filePaths.count) 项")
                metaLabel.stringValue = Self.joinMetaParts([typeLabel, countCopy, appName ?? relTime])
            } else {
                metaLabel.stringValue = Self.joinMetaParts([typeLabel, appName, relTime])
            }

        case .text, .richText:
            showGlyphTile(symbol: "text.alignleft")
            snippetLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            if !customTitle.isEmpty {
                snippetLabel.stringValue = customTitle
                if !cleanedPreview.isEmpty && cleanedPreview != customTitle {
                    metaLabel.stringValue = cleanedPreview
                } else {
                    metaLabel.stringValue = Self.joinMetaParts([typeLabel, appName, relTime])
                }
            } else {
                snippetLabel.stringValue = cleanedPreview.isEmpty ? item.displayTitle : cleanedPreview
                metaLabel.stringValue = Self.joinMetaParts([typeLabel, appName, relTime])
            }
        }

        // Dynamic tooltip previewing up to 300 chars + interaction hint.
        let tooltipSource: String
        if item.type == .file && !item.filePaths.isEmpty {
            tooltipSource = item.filePaths.joined(separator: "\n")
        } else {
            let trimmed = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)
            tooltipSource = trimmed.isEmpty ? snippetLabel.stringValue : trimmed
        }
        let cappedPreview = tooltipSource.count > 300
            ? String(tooltipSource.prefix(300)) + "…"
            : tooltipSource
        let hint = L10n.text("Double-click to paste · Space to preview", zh: "双击直接粘贴 · Space 预览")
        toolTip = "\(cappedPreview)\n\(hint)"

        updateVisualState(animated: false)
    }

    private static func joinMetaParts(_ parts: [String?]) -> String {
        parts.compactMap { part -> String? in
            guard let part, !part.isEmpty else { return nil }
            return part
        }.joined(separator: " · ")
    }

    private static func compactURLPath(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return nil }
        let path = url.path
        let query = url.query.map { "?\($0)" } ?? ""
        let combined = path + query
        guard !combined.isEmpty && combined != "/" else { return nil }
        return combined
    }

    private func showGlyphTile(symbol: String) {
        glyphTileView.isHidden = false
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .medium))
        img?.isTemplate = true
        glyphIconView.image = img
    }

    private func configureImageLeading(item: ClipboardItem, thumbCache: ImageThumbCache?) {
        thumbImageView.isHidden = false
        guard let thumbCache, let hash = item.thumbnailHash ?? item.imageBlobHash, !hash.isEmpty else {
            thumbPlaceholderIcon.isHidden = false
            return
        }
        representedThumbHash = hash
        if let cached = thumbCache.cachedThumbnail(hash: hash) {
            thumbImageView.layer?.contents = cached
            thumbPlaceholderIcon.isHidden = true
        } else {
            thumbPlaceholderIcon.isHidden = false
            thumbCache.loadThumbnail(hash: hash) { [weak self] image in
                guard let self, self.representedThumbHash == hash, let image else { return }
                self.thumbImageView.layer?.contents = image
                self.thumbPlaceholderIcon.isHidden = true
            }
        }
    }

    private func updateVisualState(animated: Bool) {
        let showActions = isHovered || isKeyboardSelected
        let showGrip = isHovered

        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isKeyboardSelected {
                rowContainer.layer?.backgroundColor = StackPalette.rowActiveFill.cgColor
                rowContainer.layer?.borderWidth = 0.5
                rowContainer.layer?.borderColor = StackPalette.rowActiveBorder.cgColor
            } else if isHovered {
                rowContainer.layer?.backgroundColor = StackPalette.rowHoverFill.cgColor
                rowContainer.layer?.borderWidth = 0
                rowContainer.layer?.borderColor = nil
            } else if isNextRow {
                rowContainer.layer?.backgroundColor = StackPalette.rowNextFill.cgColor
                rowContainer.layer?.borderWidth = 0
                rowContainer.layer?.borderColor = nil
            } else {
                rowContainer.layer?.backgroundColor = NSColor.clear.cgColor
                rowContainer.layer?.borderWidth = 0
                rowContainer.layer?.borderColor = nil
            }

            nextStripeView.layer?.backgroundColor = StackPalette.nextIndicatorBar.cgColor
            indexLabel.textColor = isNextRow ? StackPalette.textPrimary : StackPalette.textTertiary
            dragGripView.contentTintColor = StackPalette.textTertiary

            glyphTileView.layer?.backgroundColor = StackPalette.iconTileFill.cgColor
            glyphTileView.layer?.borderColor = StackPalette.iconTileBorder.cgColor
            glyphIconView.contentTintColor = StackPalette.textSecondary

            thumbImageView.layer?.backgroundColor = StackPalette.iconTileFill.cgColor
            thumbImageView.layer?.borderColor = StackPalette.iconTileBorder.cgColor
            thumbPlaceholderIcon.contentTintColor = StackPalette.textTertiary

            colorSwatchView.layer?.borderColor = StackPalette.iconTileBorder.cgColor

            snippetLabel.textColor = StackPalette.textPrimary
            fileMoreLabel.textColor = StackPalette.textTertiary
            metaLabel.textColor = StackPalette.textSecondary

            nextTagWrapper.layer?.backgroundColor = StackPalette.keycapFill.cgColor
            nextTagLabel.textColor = StackPalette.textSecondary
        }

        // Trailing slot cleanly swaps Row-0 "下一项" tag with frameless hover/selected action icons.
        nextTagWrapper.isHidden = !isNextRow || showActions
        actionsStack.isHidden = !showActions

        let targetIndexAlpha: CGFloat = showGrip ? 0.0 : 1.0
        let targetGripAlpha: CGFloat = showGrip ? 1.0 : 0.0
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.10
                indexLabel.animator().alphaValue = targetIndexAlpha
                dragGripView.animator().alphaValue = targetGripAlpha
            }
        } else {
            indexLabel.alphaValue = targetIndexAlpha
            dragGripView.alphaValue = targetGripAlpha
        }
    }

    private func setupViews() {
        rowContainer.wantsLayer = true
        rowContainer.layer?.cornerRadius = 8
        rowContainer.layer?.cornerCurve = .continuous
        rowContainer.layer?.masksToBounds = true
        rowContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowContainer)

        nextStripeView.wantsLayer = true
        nextStripeView.layer?.cornerRadius = 1
        nextStripeView.layer?.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        nextStripeView.translatesAutoresizingMaskIntoConstraints = false
        nextStripeView.isHidden = true
        rowContainer.addSubview(nextStripeView)

        // In-place 14×16 slot for index numeral <-> 6-dot drag grip
        indexGripSlot.translatesAutoresizingMaskIntoConstraints = false
        indexLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        indexLabel.alignment = .center
        indexLabel.translatesAutoresizingMaskIntoConstraints = false
        indexGripSlot.addSubview(indexLabel)

        dragGripView.image = Self.sixDotGripImage
        dragGripView.alphaValue = 0.0
        dragGripView.setAccessibilityElement(false)
        dragGripView.translatesAutoresizingMaskIntoConstraints = false
        indexGripSlot.addSubview(dragGripView)

        // Unified 24×24 leading visual slot
        leadingVisualSlot.translatesAutoresizingMaskIntoConstraints = false

        thumbImageView.wantsLayer = true
        thumbImageView.layer?.cornerRadius = 5
        thumbImageView.layer?.cornerCurve = .continuous
        thumbImageView.layer?.borderWidth = 0.5
        thumbImageView.layer?.masksToBounds = true
        thumbImageView.layer?.contentsGravity = .resizeAspectFill
        thumbImageView.translatesAutoresizingMaskIntoConstraints = false
        thumbImageView.isHidden = true
        leadingVisualSlot.addSubview(thumbImageView)

        thumbPlaceholderIcon.image = NSImage(systemSymbolName: "photo", accessibilityDescription: "Image")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        thumbPlaceholderIcon.translatesAutoresizingMaskIntoConstraints = false
        thumbImageView.addSubview(thumbPlaceholderIcon)

        colorSwatchView.wantsLayer = true
        colorSwatchView.layer?.cornerRadius = 5
        colorSwatchView.layer?.cornerCurve = .continuous
        colorSwatchView.layer?.borderWidth = 0.5
        colorSwatchView.layer?.masksToBounds = true
        colorSwatchView.layer?.backgroundColor = Theme.checkerboardPatternColor(tileSize: 5).cgColor
        colorSwatchView.translatesAutoresizingMaskIntoConstraints = false
        colorSwatchView.isHidden = true
        colorSwatchView.layer?.addSublayer(colorFillLayer)
        leadingVisualSlot.addSubview(colorSwatchView)

        glyphTileView.wantsLayer = true
        glyphTileView.layer?.cornerRadius = 6
        glyphTileView.layer?.cornerCurve = .continuous
        glyphTileView.layer?.borderWidth = 0.5
        glyphTileView.translatesAutoresizingMaskIntoConstraints = false
        glyphTileView.isHidden = true
        leadingVisualSlot.addSubview(glyphTileView)

        glyphIconView.translatesAutoresizingMaskIntoConstraints = false
        glyphTileView.addSubview(glyphIconView)

        // Two-line text stack
        snippetLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        snippetLabel.lineBreakMode = .byTruncatingTail
        snippetLabel.maximumNumberOfLines = 1
        snippetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        snippetLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        fileMoreLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        fileMoreLabel.setContentHuggingPriority(.required, for: .horizontal)
        fileMoreLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        fileMoreLabel.isHidden = true

        let primaryRow = NSStackView(views: [snippetLabel, fileMoreLabel])
        primaryRow.orientation = .horizontal
        primaryRow.alignment = .centerY
        primaryRow.spacing = 6
        primaryRow.detachesHiddenViews = true

        metaLabel.font = .systemFont(ofSize: 11)
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.maximumNumberOfLines = 1
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [primaryRow, metaLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1.5
        textStack.setContentHuggingPriority(.init(1), for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // Rest trailing tag (Row 0 only)
        nextTagWrapper.wantsLayer = true
        nextTagWrapper.layer?.cornerRadius = 4
        nextTagWrapper.layer?.cornerCurve = .continuous
        nextTagWrapper.translatesAutoresizingMaskIntoConstraints = false
        nextTagWrapper.isHidden = true

        nextTagLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        nextTagLabel.setContentHuggingPriority(.required, for: .horizontal)
        nextTagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        nextTagLabel.translatesAutoresizingMaskIntoConstraints = false
        nextTagWrapper.addSubview(nextTagLabel)

        // Hover / selected frameless monochrome action icons
        configureActionButton(moveToTopButton, symbol: "arrow.up.to.line", action: #selector(handleMoveToTop), danger: false)
        configureActionButton(quickLookButton, symbol: "eye", action: #selector(handleQuickLook), danger: false)
        configureActionButton(removeButton, symbol: "xmark", action: #selector(handleRemove), danger: true)

        actionsStack.setViews([moveToTopButton, quickLookButton, removeButton], in: .leading)
        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = 2
        actionsStack.detachesHiddenViews = true
        actionsStack.setContentHuggingPriority(.required, for: .horizontal)
        actionsStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionsStack.isHidden = true

        let contentRow = NSStackView(views: [indexGripSlot, leadingVisualSlot, textStack, nextTagWrapper, actionsStack])
        contentRow.orientation = .horizontal
        contentRow.alignment = .centerY
        contentRow.spacing = 10
        contentRow.setCustomSpacing(8, after: textStack)
        contentRow.detachesHiddenViews = true
        contentRow.translatesAutoresizingMaskIntoConstraints = false
        rowContainer.addSubview(contentRow)

        NSLayoutConstraint.activate([
            rowContainer.topAnchor.constraint(equalTo: topAnchor, constant: 0.5),
            rowContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -0.5),
            rowContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            rowContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),

            nextStripeView.leadingAnchor.constraint(equalTo: rowContainer.leadingAnchor),
            nextStripeView.topAnchor.constraint(equalTo: rowContainer.topAnchor, constant: 10),
            nextStripeView.bottomAnchor.constraint(equalTo: rowContainer.bottomAnchor, constant: -10),
            nextStripeView.widthAnchor.constraint(equalToConstant: 2),

            contentRow.leadingAnchor.constraint(equalTo: rowContainer.leadingAnchor, constant: 10),
            contentRow.trailingAnchor.constraint(equalTo: rowContainer.trailingAnchor, constant: -10),
            contentRow.centerYAnchor.constraint(equalTo: rowContainer.centerYAnchor),

            indexGripSlot.widthAnchor.constraint(equalToConstant: 14),
            indexGripSlot.heightAnchor.constraint(equalToConstant: 16),
            indexLabel.centerXAnchor.constraint(equalTo: indexGripSlot.centerXAnchor),
            indexLabel.centerYAnchor.constraint(equalTo: indexGripSlot.centerYAnchor),
            dragGripView.centerXAnchor.constraint(equalTo: indexGripSlot.centerXAnchor),
            dragGripView.centerYAnchor.constraint(equalTo: indexGripSlot.centerYAnchor),
            dragGripView.widthAnchor.constraint(equalToConstant: 8),
            dragGripView.heightAnchor.constraint(equalToConstant: 12),

            leadingVisualSlot.widthAnchor.constraint(equalToConstant: 24),
            leadingVisualSlot.heightAnchor.constraint(equalToConstant: 24),

            thumbImageView.leadingAnchor.constraint(equalTo: leadingVisualSlot.leadingAnchor),
            thumbImageView.trailingAnchor.constraint(equalTo: leadingVisualSlot.trailingAnchor),
            thumbImageView.topAnchor.constraint(equalTo: leadingVisualSlot.topAnchor),
            thumbImageView.bottomAnchor.constraint(equalTo: leadingVisualSlot.bottomAnchor),
            thumbPlaceholderIcon.centerXAnchor.constraint(equalTo: thumbImageView.centerXAnchor),
            thumbPlaceholderIcon.centerYAnchor.constraint(equalTo: thumbImageView.centerYAnchor),

            colorSwatchView.centerXAnchor.constraint(equalTo: leadingVisualSlot.centerXAnchor),
            colorSwatchView.centerYAnchor.constraint(equalTo: leadingVisualSlot.centerYAnchor),
            colorSwatchView.widthAnchor.constraint(equalToConstant: 22),
            colorSwatchView.heightAnchor.constraint(equalToConstant: 22),

            glyphTileView.leadingAnchor.constraint(equalTo: leadingVisualSlot.leadingAnchor),
            glyphTileView.trailingAnchor.constraint(equalTo: leadingVisualSlot.trailingAnchor),
            glyphTileView.topAnchor.constraint(equalTo: leadingVisualSlot.topAnchor),
            glyphTileView.bottomAnchor.constraint(equalTo: leadingVisualSlot.bottomAnchor),
            glyphIconView.centerXAnchor.constraint(equalTo: glyphTileView.centerXAnchor),
            glyphIconView.centerYAnchor.constraint(equalTo: glyphTileView.centerYAnchor),

            primaryRow.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor),
            metaLabel.widthAnchor.constraint(lessThanOrEqualTo: textStack.widthAnchor),

            nextTagLabel.leadingAnchor.constraint(equalTo: nextTagWrapper.leadingAnchor, constant: 6),
            nextTagLabel.trailingAnchor.constraint(equalTo: nextTagWrapper.trailingAnchor, constant: -6),
            nextTagLabel.topAnchor.constraint(equalTo: nextTagWrapper.topAnchor, constant: 1.5),
            nextTagLabel.bottomAnchor.constraint(equalTo: nextTagWrapper.bottomAnchor, constant: -1.5)
        ])
    }

    private func configureActionButton(_ button: RowInlineActionButton, symbol: String, action: Selector, danger: Bool) {
        button.isDangerAction = danger
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .medium))
        img?.isTemplate = true
        button.image = img
        button.imagePosition = .imageOnly
        button.keyEquivalent = ""
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    @objc private func handleMoveToTop() { onMoveToTop?(entryID) }
    @objc private func handleQuickLook() { onQuickLook?(entryID) }
    @objc private func handleRemove() { onRemove?(entryID) }
}
