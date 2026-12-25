import AppKit
import ClipJetCore
import ClipJetSystem

/// Rounded pill container for the Paste Stack recording toggle, owning its switch, status dot,
/// and localized label while adapting fill and border across idle, recording, and paused states.
final class RecordingIndicatorPillView: NSView {
    /// Visual emphasis state reflecting recording and capture pause flags.
    enum VisualState: Equatable {
        case idle
        case recording
        case pausedWarning
    }

    /// Invoked when the user toggles the embedded recording switch.
    var onToggleRecording: ((Bool) -> Void)?

    /// Active visual emphasis state reflecting current recording and pause status.
    private(set) var visualState: VisualState = .idle {
        didSet {
            guard oldValue != visualState else { return }
            updateColors()
        }
    }

    private let recordingSwitch = NSSwitch()
    private let recordingDotView = NSView()
    private let recordingLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        setupLayout()
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Synchronizes the switch, colored indicator dot, localized label, and pill highlight with capture state.
    /// - Parameters:
    ///   - isRecording: Whether Paste Stack automatic recording is enabled.
    ///   - isPaused: Whether global clipboard capture is currently paused.
    func update(isRecording: Bool, isPaused: Bool) {
        recordingSwitch.state = isRecording ? .on : .off
        if isRecording && !isPaused {
            recordingDotView.isHidden = false
            recordingDotView.layer?.backgroundColor = NSColor.systemRed.cgColor
            recordingLabel.stringValue = L10n.text("Recording", zh: "录制中")
            recordingLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            recordingLabel.textColor = .systemRed
            visualState = .recording
        } else if isRecording && isPaused {
            recordingDotView.isHidden = false
            recordingDotView.layer?.backgroundColor = NSColor.systemOrange.cgColor
            recordingLabel.stringValue = L10n.text("Recording", zh: "录制模式")
            recordingLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            recordingLabel.textColor = .systemOrange
            visualState = .pausedWarning
        } else {
            recordingDotView.isHidden = true
            recordingLabel.stringValue = L10n.text("Recording", zh: "录制模式")
            recordingLabel.font = .systemFont(ofSize: 12, weight: .medium)
            recordingLabel.textColor = .secondaryLabelColor
            visualState = .idle
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Builds the compact switch + status dot + label horizontal strip inside the pill.
    private func setupLayout() {
        recordingDotView.wantsLayer = true
        recordingDotView.layer?.cornerRadius = 3.5
        recordingDotView.layer?.cornerCurve = .continuous
        recordingDotView.layer?.backgroundColor = NSColor.systemRed.cgColor
        recordingDotView.translatesAutoresizingMaskIntoConstraints = false
        recordingDotView.isHidden = true

        recordingLabel.font = .systemFont(ofSize: 12, weight: .medium)
        recordingLabel.textColor = .secondaryLabelColor
        recordingLabel.setContentHuggingPriority(.required, for: .horizontal)

        recordingSwitch.controlSize = .small
        recordingSwitch.target = self
        recordingSwitch.action = #selector(handleSwitchToggled(_:))

        let innerStack = NSStackView(views: [recordingSwitch, recordingDotView, recordingLabel])
        innerStack.orientation = .horizontal
        innerStack.alignment = .centerY
        innerStack.spacing = 4
        innerStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(innerStack)

        NSLayoutConstraint.activate([
            recordingDotView.widthAnchor.constraint(equalToConstant: 7),
            recordingDotView.heightAnchor.constraint(equalToConstant: 7),
            innerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            innerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            innerStack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            innerStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
    }

    @objc private func handleSwitchToggled(_ sender: NSSwitch) {
        onToggleRecording?(sender.state == .on)
    }

    /// Applies light/dark-aware background tint and border styling matching the current `visualState`.
    private func updateColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch visualState {
            case .idle:
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
            case .recording:
                layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(isDark ? 0.22 : 0.12).cgColor
                layer?.borderWidth = 0.75
                layer?.borderColor = NSColor.systemRed.withAlphaComponent(isDark ? 0.50 : 0.35).cgColor
            case .pausedWarning:
                layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(isDark ? 0.20 : 0.12).cgColor
                layer?.borderWidth = 0.75
                layer?.borderColor = NSColor.systemOrange.withAlphaComponent(isDark ? 0.45 : 0.35).cgColor
            }
        }
    }
}

/// Multi-line clickable persistent warning banner reused across capture-paused and Accessibility guidance states.
/// Recomputes wrapping width from live bounds so arbitrarily long bilingual copy never clips or self-locks on resize.
final class StackBannerView: NSView {
    /// Semantic color palette rendered by the warning banner.
    enum Style: Equatable {
        case yellowWarning
        case orangeWarning
    }

    /// Invoked when the user clicks either the banner surface or its trailing action button.
    var onAction: (() -> Void)?

    private var style: Style = .yellowWarning
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)

    /// Creates a reusable wrapping warning banner supporting dynamic style and optional trailing action button.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.75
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
            messageLabel.preferredMaxLayoutWidth = showsButton ? 180 : 272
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

    /// Recomputes `messageLabel.preferredMaxLayoutWidth` from live bounds so widening or narrowing
    /// the floating panel expands or re-wraps text cleanly without width self-locking.
    override func layout() {
        super.layout()
        updatePreferredLabelWidthIfNeeded()
    }

    /// Calculates available wrapping width for `messageLabel` from current banner bounds and triggers relayout if changed.
    private func updatePreferredLabelWidthIfNeeded() {
        guard bounds.width > 0 else { return }
        let horizontalInsets: CGFloat = 16 // 8pt leading + 8pt trailing
        let buttonReserve: CGFloat = actionButton.isHidden
            ? 0
            : ceil(actionButton.intrinsicContentSize.width) + 8 // button width + 8pt stack spacing
        let availableLabelWidth = max(80, floor(bounds.width - horizontalInsets - buttonReserve))
        if abs(messageLabel.preferredMaxLayoutWidth - availableLabelWidth) > 0.5 {
            messageLabel.preferredMaxLayoutWidth = availableLabelWidth
            messageLabel.invalidateIntrinsicContentSize()
            invalidateIntrinsicContentSize()
            super.layout()
        }
    }

    /// Builds the horizontal wrapping-label + optional-button layout inside the rounded banner container.
    private func setupLayout() {
        messageLabel.font = .systemFont(ofSize: 11, weight: .medium)
        messageLabel.isSelectable = false
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 0
        messageLabel.usesSingleLineMode = false
        messageLabel.cell?.wraps = true
        messageLabel.preferredMaxLayoutWidth = 272
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.bezelStyle = .rounded
        actionButton.controlSize = .small
        actionButton.font = .systemFont(ofSize: 11, weight: .semibold)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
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
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        ])
    }

    /// Updates background fill, border stroke, and text contrast for the active appearance and `style`.
    private func applyColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch style {
            case .yellowWarning:
                layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(isDark ? 0.18 : 0.16).cgColor
                layer?.borderColor = NSColor.systemYellow.withAlphaComponent(isDark ? 0.45 : 0.55).cgColor
                messageLabel.textColor = isDark ? .systemYellow : NSColor(calibratedRed: 0.52, green: 0.34, blue: 0.0, alpha: 1.0)
            case .orangeWarning:
                layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(isDark ? 0.18 : 0.13).cgColor
                layer?.borderColor = NSColor.systemOrange.withAlphaComponent(isDark ? 0.42 : 0.38).cgColor
                messageLabel.textColor = isDark ? .systemOrange : NSColor(calibratedRed: 0.68, green: 0.32, blue: 0.0, alpha: 1.0)
            }
        }
    }

    /// Invokes `onAction` when the user clicks the trailing action button.
    @objc private func handleActionButtonClicked() {
        onAction?()
    }
}

/// Non-activating floating utility panel with conditional key focus (`becomesKeyOnlyIfNeeded = true`).
/// Opening the panel or clicking toolbar controls leaves target-app focus untouched, while clicking list
/// rows grants key focus so arrow navigation, Delete, Return, Space, and Esc operate on the stack safely.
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

    override func cancelOperation(_ sender: Any?) {
        onEscapeKey?()
    }
}

/// Empty-state overlay that passes pointer and drag hit-testing through to the underlying table view
/// so external Shelf cards can be dropped anywhere onto an empty Paste Stack list.
final class PassthroughStackView: NSStackView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let icon = NSImageView(image: NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: "Empty stack") ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 28, weight: .light)
        icon.contentTintColor = .tertiaryLabelColor
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.textColor = .tertiaryLabelColor
        subtitleLabel.alignment = .center
        subtitleLabel.preferredMaxLayoutWidth = 220

        setViews([icon, titleLabel, subtitleLabel], in: .center)
        orientation = .vertical
        alignment = .centerX
        spacing = 6
        applyLocalization()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Refreshes the empty-state title and guidance copy for the active display language.
    func applyLocalization() {
        titleLabel.stringValue = L10n.text("Stack is empty", zh: "队列为空")
        subtitleLabel.stringValue = L10n.text(
            "Enable Recording and copy items, or drag cards here from the Shelf.",
            zh: "开启录制模式后连续复制，或从剪贴板面板拖拽卡片至此。"
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// Table view subclass that conditionally activates panel key focus when clicking rows, routes keyboard
/// shortcuts, accepts immediate first-mouse drags/menus, and surfaces external drop highlight state.
final class StackTableView: NSTableView {
    var onContextMenuForRow: ((Int) -> NSMenu?)?
    var onKeyDown: ((NSEvent) -> Bool)?
    var onClickedEmptyArea: (() -> Void)?
    var onExternalDropHighlightChanged: ((Bool) -> Void)?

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
            onExternalDropHighlightChanged?(true)
        }
        return op
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingUpdated(sender)
        if isExternalCardDrag(sender) {
            onExternalDropHighlightChanged?(!op.isEmpty)
        }
        return op
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onExternalDropHighlightChanged?(false)
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onExternalDropHighlightChanged?(false)
        super.draggingEnded(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        onExternalDropHighlightChanged?(false)
        super.concludeDragOperation(sender)
    }

    /// Determines whether an incoming dragging session originates outside this table and carries Shelf card IDs.
    /// - Parameter sender: Active AppKit dragging info.
    /// - Returns: `true` if the drag carries `CardView.itemIDsPasteboardType` from an external source.
    private func isExternalCardDrag(_ sender: any NSDraggingInfo) -> Bool {
        guard (sender.draggingSource as? NSTableView) !== self else { return false }
        return sender.draggingPasteboard.types?.contains(CardView.itemIDsPasteboardType) == true
    }
}

/// Row cell displaying execution-order index badge, Next indicator on row 0, source app icon, snippet preview, and remove button.
final class StackEntryCellView: NSTableCellView {
    /// Current rendered primary snippet string (exposed internally for live-edit refresh verification).
    var snippetText: String { snippetLabel.stringValue }

    private let indexBadge = NSTextField(labelWithString: "")
    private let badgeWrapper = NSView()
    private let nextPillWrapper = NSView()
    private let nextPillLabel = NSTextField(labelWithString: "")
    private let iconView = NSImageView()
    private let snippetLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let removeButton = NSButton()

    private var entryID: Int64 = 0
    private var onRemove: ((Int64) -> Void)?

    /// Creates a stack row cell assigned the reusable table identifier.
    /// - Parameter identifier: Cell reuse identifier.
    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Populates row labels, Next indicator badge, app icon, and remove callback for a queued stack entry.
    /// - Parameters:
    ///   - entry: Queued Paste Stack entry to render.
    ///   - displayIndex: One-based execution-order index shown in the leading badge.
    ///   - isNext: When `true` (row 0), highlights the index badge and shows the `NEXT` pill.
    ///   - onRemove: Callback invoked when the user clicks the trailing remove button.
    func configure(entry: PasteStackEntry, displayIndex: Int, isNext: Bool, onRemove: @escaping (Int64) -> Void) {
        self.entryID = entry.id
        self.onRemove = onRemove

        indexBadge.stringValue = "\(displayIndex)"
        if isNext {
            badgeWrapper.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            indexBadge.textColor = .white
            nextPillLabel.stringValue = L10n.text("NEXT", zh: "下一项")
            nextPillWrapper.isHidden = false
        } else {
            badgeWrapper.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            indexBadge.textColor = .secondaryLabelColor
            nextPillWrapper.isHidden = true
        }

        if let item = entry.item {
            iconView.image = AppIconCache.shared.icon(forBundleID: item.sourceBundleID, size: 22)
            let cleaned = item.preview.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let customTitle = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !customTitle.isEmpty {
                snippetLabel.stringValue = (cleaned.isEmpty || cleaned == customTitle)
                    ? customTitle
                    : "\(customTitle) · \(cleaned)"
            } else {
                snippetLabel.stringValue = cleaned.isEmpty ? item.displayTitle : cleaned
            }
            metaLabel.stringValue = "\(L10n.label(for: item.type)) · \(Theme.relativeTimestamp(from: item.lastCopiedAt))"
        } else {
            iconView.image = NSImage(systemSymbolName: "doc", accessibilityDescription: "Item")
            snippetLabel.stringValue = L10n.text("Item #\(entry.itemID)", zh: "条目 #\(entry.itemID)")
            metaLabel.stringValue = Theme.relativeTimestamp(from: entry.addedAt)
        }
    }

    /// Assembles the cell subviews and Auto Layout constraints.
    private func setupViews() {
        badgeWrapper.wantsLayer = true
        badgeWrapper.layer?.cornerRadius = 5
        badgeWrapper.translatesAutoresizingMaskIntoConstraints = false

        indexBadge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        indexBadge.alignment = .center
        indexBadge.translatesAutoresizingMaskIntoConstraints = false
        badgeWrapper.addSubview(indexBadge)

        nextPillWrapper.wantsLayer = true
        nextPillWrapper.layer?.cornerRadius = 4
        nextPillWrapper.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        nextPillWrapper.translatesAutoresizingMaskIntoConstraints = false
        nextPillWrapper.isHidden = true

        nextPillLabel.font = .systemFont(ofSize: 9, weight: .bold)
        nextPillLabel.textColor = .controlAccentColor
        nextPillLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        nextPillLabel.setContentHuggingPriority(.required, for: .horizontal)
        nextPillLabel.translatesAutoresizingMaskIntoConstraints = false
        nextPillWrapper.addSubview(nextPillLabel)
        NSLayoutConstraint.activate([
            nextPillLabel.leadingAnchor.constraint(equalTo: nextPillWrapper.leadingAnchor, constant: 4),
            nextPillLabel.trailingAnchor.constraint(equalTo: nextPillWrapper.trailingAnchor, constant: -4),
            nextPillLabel.topAnchor.constraint(equalTo: nextPillWrapper.topAnchor, constant: 1),
            nextPillLabel.bottomAnchor.constraint(equalTo: nextPillWrapper.bottomAnchor, constant: -1)
        ])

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

        let metaRow = NSStackView(views: [nextPillWrapper, metaLabel])
        metaRow.orientation = .horizontal
        metaRow.alignment = .centerY
        metaRow.spacing = 4
        metaRow.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [snippetLabel, metaRow])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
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
