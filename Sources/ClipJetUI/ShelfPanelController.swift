import AppKit
import ClipJetCore
import ClipJetSystem
import Foundation
import QuartzCore

/// Borderless, non-activating floating panel that accepts key focus without stealing active-app status
/// or main-window status from regular windows.
private final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) {
            return true
        }
        return StandardMainMenu.forwardKeyEquivalentIfInactive(event)
    }
}

/// Scroll view that preserves native 120 Hz trackpad horizontal inertia while smoothly translating vertical
/// trackpad gestures and discrete notched mouse-wheel ticks into eased horizontal scrolling.
@MainActor
private final class HorizontalScrollView: NSScrollView {
    private var lockedVerticalToHorizontal: Bool?
    nonisolated(unsafe) private var smoothDisplayLink: CADisplayLink?
    private var smoothTargetX: CGFloat = 0

    deinit {
        smoothDisplayLink?.invalidate()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            cancelSmoothScroll()
        }
    }

    /// Cancels any active discrete-wheel ease animation before a programmatic jump or trackpad gesture.
    func cancelSmoothScroll() {
        smoothDisplayLink?.invalidate()
        smoothDisplayLink = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard let documentView else {
            super.scrollWheel(with: event)
            return
        }

        let dy = event.scrollingDeltaY
        let dx = event.scrollingDeltaX
        let maxOffsetX = max(0, documentView.bounds.width - contentView.bounds.width)

        // Trackpad / Magic Mouse (precise pixel deltas): lock gesture axis so native horizontal swipes & momentum never stutter.
        if event.hasPreciseScrollingDeltas {
            cancelSmoothScroll()

            if event.phase == .began || event.phase == .mayBegin {
                lockedVerticalToHorizontal = nil
            }

            if lockedVerticalToHorizontal == nil, abs(dx) > 0.1 || abs(dy) > 0.1 {
                // Require clearly vertical intent before remapping; diagonal/horizontal swipes stay 100% native.
                lockedVerticalToHorizontal = abs(dy) > abs(dx) * 1.35
            }

            let isGestureComplete = (event.momentumPhase == .ended || event.momentumPhase == .cancelled)
                || (event.phase == .cancelled)
                || (event.phase == .ended && event.momentumPhase.isEmpty)

            if lockedVerticalToHorizontal == true {
                if abs(dy) > 0.001, maxOffsetX > 0 {
                    var nextOrigin = contentView.bounds.origin
                    nextOrigin.x = min(max(nextOrigin.x - dy, 0), maxOffsetX)
                    contentView.scroll(to: nextOrigin)
                    reflectScrolledClipView(contentView)
                }
                if isGestureComplete {
                    lockedVerticalToHorizontal = nil
                }
                return
            }

            if isGestureComplete {
                lockedVerticalToHorizontal = nil
            }
            super.scrollWheel(with: event)
            return
        }

        // Traditional notched mouse wheel: pass horizontal wheels through, ease vertical wheels on a 120 Hz display link.
        guard abs(dy) > abs(dx), abs(dy) > 0.01 else {
            cancelSmoothScroll()
            super.scrollWheel(with: event)
            return
        }

        guard maxOffsetX > 0 else { return }
        let currentX = contentView.bounds.origin.x
        let baseX = (smoothDisplayLink != nil) ? smoothTargetX : currentX
        smoothTargetX = min(max(baseX - dy * 32.0, 0), maxOffsetX)
        startSmoothScrollIfNeeded()
    }

    private func startSmoothScrollIfNeeded() {
        guard smoothDisplayLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(handleSmoothScrollTick(_:)))
        link.add(to: .main, forMode: .common)
        smoothDisplayLink = link
    }

    @objc private func handleSmoothScrollTick(_ link: CADisplayLink) {
        guard let documentView else {
            cancelSmoothScroll()
            return
        }

        let maxOffsetX = max(0, documentView.bounds.width - contentView.bounds.width)
        smoothTargetX = min(max(smoothTargetX, 0), maxOffsetX)

        let currentX = contentView.bounds.origin.x
        let diff = smoothTargetX - currentX
        if abs(diff) < 0.4 {
            contentView.scroll(to: NSPoint(x: smoothTargetX, y: 0))
            reflectScrolledClipView(contentView)
            cancelSmoothScroll()
            return
        }

        // Frame-rate independent exponential smoothing matching 60 Hz and 120 Hz ProMotion displays identically.
        let dt = min(max(link.targetTimestamp - link.timestamp, 1.0 / 240.0), 1.0 / 30.0)
        let factor = CGFloat(1.0 - exp(-20.0 * dt))
        let nextX = min(max(currentX + diff * factor, 0), maxOffsetX)
        contentView.scroll(to: NSPoint(x: nextX, y: 0))
        reflectScrolledClipView(contentView)
    }
}

/// Borderless `NSSearchFieldCell` subclass that vertically centers the magnifying glass, text baseline,
/// insertion caret, and cancel button inside ClipJet's single-layer 28pt search capsule.
private final class CapsuleSearchFieldCell: NSSearchFieldCell {
    private static let iconSize: CGFloat = 14
    private static let leadingIconInset: CGFloat = 10
    private static let trailingIconInset: CGFloat = 10
    private static let textLeadingOffset: CGFloat = 29
    private static let textTrailingInset: CGFloat = 28

    /// Creates a borderless capsule search cell with crisp SF Symbol search and clear buttons.
    override init(textCell string: String) {
        super.init(textCell: string)
        configureCellMetrics()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configureCellMetrics()
    }

    private func configureCellMetrics() {
        isEditable = true
        isSelectable = true
        isEnabled = true
        isBezeled = false
        isBordered = false
        drawsBackground = false
        usesSingleLineMode = true
        isScrollable = true
        wraps = false
        focusRingType = .none

        let searchSymbol = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        searchSymbol?.isTemplate = true
        searchButtonCell?.image = searchSymbol
        searchButtonCell?.alternateImage = searchSymbol
        searchButtonCell?.isBordered = false
        searchButtonCell?.imageScaling = .scaleProportionallyDown

        let cancelSymbol = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        cancelSymbol?.isTemplate = true
        cancelButtonCell?.image = cancelSymbol
        cancelButtonCell?.alternateImage = cancelSymbol
        cancelButtonCell?.isBordered = false
        cancelButtonCell?.imageScaling = .scaleProportionallyDown
    }

    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        let iconSize = Self.iconSize
        return NSRect(
            x: rect.minX + Self.leadingIconInset,
            y: rect.minY + floor((rect.height - iconSize) * 0.5),
            width: iconSize,
            height: iconSize
        )
    }

    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        let iconSize = Self.iconSize
        return NSRect(
            x: rect.maxX - Self.trailingIconInset - iconSize,
            y: rect.minY + floor((rect.height - iconSize) * 0.5),
            width: iconSize,
            height: iconSize
        )
    }

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        centeredTextRect(forBounds: rect)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        centeredTextRect(forBounds: rect)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: centeredTextRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: centeredTextRect(forBounds: rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }

    /// Computes a vertically centered single-line text rect using the active font's ascender/descender metrics.
    /// - Parameter rect: Full control bounds (`28pt` capsule height).
    /// - Returns: Horizontally inset, vertically centered rect for placeholder and live field-editor text.
    private func centeredTextRect(forBounds rect: NSRect) -> NSRect {
        let resolvedFont = font ?? .systemFont(ofSize: 12.5, weight: .regular)
        let lineHeight = ceil(resolvedFont.ascender - resolvedFont.descender + resolvedFont.leading) + 1
        let clampedH = min(rect.height, lineHeight)
        let y = rect.minY + floor((rect.height - clampedH) * 0.5)
        let w = max(20, rect.width - Self.textLeadingOffset - Self.textTrailingInset)
        return NSRect(x: rect.minX + Self.textLeadingOffset, y: y, width: w, height: clampedH)
    }
}

/// Borderless `NSPopUpButtonCell` that draws a vertically centered title on the left and a compact
/// double-chevron indicator tightly aligned near the trailing edge of a filter capsule.
private final class FilterPopUpButtonCell: NSPopUpButtonCell {
    private static let leadingPadding: CGFloat = 10
    private static let chevronWidth: CGFloat = 10
    private static let trailingPadding: CGFloat = 8
    private static let titleChevronGap: CGFloat = 6

    private static let chevronImage: NSImage? = {
        let img = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold))
        img?.isTemplate = true
        return img
    }()

    /// Foreground color used for both the selected title and the trailing chevron symbol.
    var capsuleForegroundColor: NSColor = .labelColor

    override func drawBorderAndBackground(withFrame cellFrame: NSRect, in controlView: NSView) {
        // Capsule fill and border are rendered by the hosting button's layer for crisp continuous curves.
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let titleText = selectedItem?.title ?? title ?? ""
        let resolvedFont = font ?? .systemFont(ofSize: 11, weight: .medium)

        let chevronX = cellFrame.maxX - Self.trailingPadding - Self.chevronWidth
        let maxTitleW = max(12, chevronX - Self.leadingPadding - Self.titleChevronGap)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .left

        let attrs: [NSAttributedString.Key: Any] = [
            .font: resolvedFont,
            .foregroundColor: capsuleForegroundColor,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: titleText, attributes: attrs)
        let measuredH = ceil(resolvedFont.ascender - resolvedFont.descender + resolvedFont.leading)
        let textY = cellFrame.minY + floor((cellFrame.height - measuredH) * 0.5)
        let textRect = NSRect(x: cellFrame.minX + Self.leadingPadding, y: textY, width: maxTitleW, height: measuredH)
        attributed.draw(in: textRect)

        if let chevron = Self.chevronImage {
            let iconSize = chevron.size
            let drawW = min(Self.chevronWidth, iconSize.width)
            let drawH = min(12, iconSize.height)
            let iconRect = NSRect(
                x: chevronX + (Self.chevronWidth - drawW) * 0.5,
                y: cellFrame.minY + floor((cellFrame.height - drawH) * 0.5),
                width: drawW,
                height: drawH
            )
            // Tint template chevron to match label color with subtle visual hierarchy.
            let tinted = NSImage(size: iconRect.size, flipped: false) { dst in
                chevron.draw(in: dst, from: .zero, operation: .sourceOver, fraction: 1.0)
                self.capsuleForegroundColor.withAlphaComponent(0.72).setFill()
                dst.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
    }
}

/// Compact capsule-styled dropdown button matching `PillButton` height and corner radius for filter row popups.
private final class FilterPopUpButton: NSPopUpButton {
    /// Highlights the capsule subtly when a non-default date or application filter is active.
    var isFilterActive: Bool = false {
        didSet {
            guard oldValue != isFilterActive else { return }
            updateCapsuleAppearance()
        }
    }

    private var isHovered: Bool = false
    private var hoverTrackingArea: NSTrackingArea?

    /// Initializes a 23pt capsule popup with custom title/chevron alignment and hover tracking.
    override init(frame frameRect: NSRect, pullsDown flag: Bool) {
        super.init(frame: frameRect, pullsDown: flag)
        let customCell = FilterPopUpButtonCell(textCell: "", pullsDown: flag)
        customCell.font = .systemFont(ofSize: 11, weight: .medium)
        customCell.controlSize = .small
        customCell.isBordered = false
        cell = customCell

        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 11.5
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        updateCapsuleAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCapsuleAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !isHovered else { return }
        isHovered = true
        updateCapsuleAppearance(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard isHovered else { return }
        isHovered = false
        updateCapsuleAppearance(animated: true)
    }

    /// Computes a tight capsule width fitted to the currently selected item's title (accurate for CJK and Latin),
    /// ensuring the trailing chevron stays close to the label instead of floating far away.
    /// - Parameters:
    ///   - minWidth: Minimum allowed button width in points.
    ///   - maxWidth: Maximum allowed button width in points.
    /// - Returns: Clamped width in points.
    func preferredWidth(minWidth: CGFloat, maxWidth: CGFloat) -> CGFloat {
        let titleText = selectedItem?.title ?? title
        let resolvedFont = font ?? .systemFont(ofSize: 11, weight: .medium)
        let textW = ceil((titleText as NSString).size(withAttributes: [.font: resolvedFont]).width)
        // 10pt leading + text + 6pt gap + 10pt chevron + 8pt trailing = 34pt chrome.
        return min(maxWidth, max(minWidth, textW + 34))
    }

    /// Refreshes capsule fill, border, and foreground ink for the current active/hover/appearance state.
    func updateCapsuleAppearance(animated: Bool = false) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            if animated {
                CATransaction.setAnimationDuration(0.11)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            } else {
                CATransaction.setDisableActions(true)
            }

            let fg: NSColor
            if isFilterActive {
                let accent = NSColor.controlAccentColor
                layer?.backgroundColor = accent.withAlphaComponent(isHovered ? (isDark ? 0.28 : 0.18) : (isDark ? 0.22 : 0.13)).cgColor
                layer?.borderColor = accent.withAlphaComponent(isDark ? 0.45 : 0.32).cgColor
                fg = accent
            } else if isHovered {
                layer?.backgroundColor = Theme.pillHoverColor.cgColor
                layer?.borderColor = Theme.cardHoverBorderColor.cgColor
                fg = .labelColor
            } else {
                layer?.backgroundColor = Theme.pillBackgroundColor.cgColor
                layer?.borderColor = Theme.pillBorderColor.cgColor
                fg = .labelColor
            }
            CATransaction.commit()

            if let popupCell = cell as? FilterPopUpButtonCell {
                popupCell.capsuleForegroundColor = fg
            }
            needsDisplay = true
        }
    }
}

/// Represents the active top-level collection displayed in the shelf strip.
private enum ShelfScope: Equatable {
    case history
    case pinned
    case pinboard(Int64)
}

/// Objective-C-compatible wrapper passed via `NSMenuItem.representedObject` for pinboard tab actions.
private final class PinboardTabContext {
    let pinboard: Pinboard
    weak var anchor: NSView?

    init(pinboard: Pinboard, anchor: NSView) {
        self.pinboard = pinboard
        self.anchor = anchor
    }
}

/// Image view that passes all pointer hit-tests through to its enclosing button.
private final class NonInteractiveIconView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Layer-backed overlay view that passes all pointer hit-tests through to its enclosing button.
private final class NonInteractiveView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Flipped pill button with continuous superellipse corners, hover tint, and crisp solid active capsule styling.
private final class PillButton: NSButton {
    var normalBackground: NSColor = Theme.pillBackgroundColor {
        didSet { updateAppearanceColors() }
    }
    var activeBackground: NSColor = NSColor.controlAccentColor {
        didSet { updateAppearanceColors() }
    }
    var normalForeground: NSColor = .labelColor {
        didSet { updateAppearanceColors() }
    }
    var activeForeground: NSColor = .white {
        didSet { updateAppearanceColors() }
    }
    var isActive: Bool = false {
        didSet {
            guard oldValue != isActive else { return }
            updateAppearanceColors()
        }
    }
    var dotColor: NSColor? {
        didSet {
            dotView.isHidden = (dotColor == nil)
            updateAppearanceColors()
            needsLayout = true
        }
    }
    var onRightClick: ((NSEvent) -> NSMenu?)?
    var dropHighlightColor: NSColor?
    /// Highlights the pill with a subtle dashed guide border while the user drags a card across the shelf.
    var isDropGuideActive: Bool = false {
        didSet {
            guard oldValue != isDropGuideActive else { return }
            updateAppearanceColors(animated: true)
        }
    }
    var onAcceptItemIDsDrop: (([Int64]) -> Bool)? {
        didSet {
            if onAcceptItemIDsDrop != nil {
                registerForDraggedTypes([CardView.itemIDsPasteboardType])
            } else {
                unregisterDraggedTypes()
            }
            updateAppearanceColors()
        }
    }

    private let dotView = NSView()
    private let centerIconView = NonInteractiveIconView()
    private let dropGuideLayer = CAShapeLayer()
    private var rawTitle: String = ""
    private var isIconOnly: Bool = false
    private var isHovered: Bool = false
    private var isDropTargeted: Bool = false
    private var hoverTrackingArea: NSTrackingArea?
    private var lastShadowBounds: NSRect = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.cornerRadius = 11.5
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false
        layer?.borderWidth = 0.5
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 1.5
        layer?.shadowOffset = CGSize(width: 0, height: -0.5)
        font = .systemFont(ofSize: 11.5, weight: .medium)
        contentTintColor = normalForeground

        dropGuideLayer.fillColor = nil
        dropGuideLayer.lineWidth = 1.15
        dropGuideLayer.lineDashPattern = [3.5, 2.5]
        dropGuideLayer.isHidden = true
        layer?.addSublayer(dropGuideLayer)

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5
        dotView.layer?.cornerCurve = .continuous
        dotView.isHidden = true
        addSubview(dotView)

        centerIconView.imageScaling = .scaleNone
        centerIconView.imageAlignment = .alignCenter
        centerIconView.isHidden = true
        addSubview(centerIconView)
        updateAppearanceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        // `.activeAlways` ensures pill hover responds even when the non-activating shelf is shown.
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !isHovered else { return }
        isHovered = true
        updateAppearanceColors(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard isHovered else { return }
        isHovered = false
        updateAppearanceColors(animated: true)
    }

    override func layout() {
        super.layout()
        if bounds != lastShadowBounds {
            lastShadowBounds = bounds
            let radius = bounds.height * 0.5
            let guideRect = bounds.insetBy(dx: 0.75, dy: 0.75)
            let guideRadius = max(0, guideRect.height * 0.5)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.cornerRadius = radius
            layer?.cornerCurve = isIconOnly ? .circular : .continuous
            layer?.shadowPath = CGPath(
                roundedRect: bounds,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
            dropGuideLayer.frame = bounds
            dropGuideLayer.path = CGPath(
                roundedRect: guideRect,
                cornerWidth: guideRadius,
                cornerHeight: guideRadius,
                transform: nil
            )
            CATransaction.commit()
        }
        if !dotView.isHidden {
            dotView.frame = NSRect(x: 9, y: (bounds.height - 7) * 0.5, width: 7, height: 7)
        }
        if !centerIconView.isHidden {
            // Offset +0.5pt in flipped `NSButton` coordinates to compensate for SF Symbol bitmap padding (exact pixel symmetry).
            centerIconView.frame = NSRect(x: 0, y: 0.5, width: bounds.width, height: bounds.height)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onRightClick?(event)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard onAcceptItemIDsDrop != nil,
              !ShelfPanelController.extractDraggedItemIDs(from: sender).isEmpty else {
            return []
        }
        isDropTargeted = true
        updateAppearanceColors(animated: true)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard onAcceptItemIDsDrop != nil,
              !ShelfPanelController.extractDraggedItemIDs(from: sender).isEmpty else {
            return []
        }
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        guard isDropTargeted else { return }
        isDropTargeted = false
        updateAppearanceColors(animated: true)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        guard isDropTargeted else { return }
        isDropTargeted = false
        updateAppearanceColors(animated: true)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isDropTargeted = false
        updateAppearanceColors(animated: true)
        let ids = ShelfPanelController.extractDraggedItemIDs(from: sender)
        guard !ids.isEmpty, let handler = onAcceptItemIDsDrop else { return false }
        let accepted = handler(ids)
        if accepted {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        return accepted
    }

    override var intrinsicContentSize: NSSize {
        if isIconOnly {
            return NSSize(width: 23, height: 23)
        }
        let base = super.intrinsicContentSize
        let dotExtra: CGFloat = dotColor == nil ? 0 : 12
        return NSSize(width: base.width + 20 + dotExtra, height: 23)
    }

    /// Configures the pill as an equal-width circular icon button with a geometrically centered SF Symbol,
    /// avoiding text-glyph baseline drop on punctuation characters such as `"+"`.
    /// - Parameters:
    ///   - symbolName: SF Symbol identifier.
    ///   - pointSize: Symbol point size.
    ///   - weight: Symbol stroke weight.
    ///   - accessibilityDescription: Spoken description for VoiceOver.
    func applyCenterSymbol(
        _ symbolName: String,
        pointSize: CGFloat = 11.5,
        weight: NSFont.Weight = .semibold,
        accessibilityDescription: String? = nil
    ) {
        isIconOnly = true
        rawTitle = ""
        title = ""
        attributedTitle = NSAttributedString()
        dotColor = nil

        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight)) {
            // Reset alignmentRect to the exact bitmap bounds so AppKit centers the symbol optically and geometrically.
            symbol.isTemplate = true
            symbol.alignmentRect = NSRect(origin: .zero, size: symbol.size)
            centerIconView.image = symbol
        }
        centerIconView.isHidden = false
        layer?.cornerCurve = .circular
        updateAppearanceColors()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// Updates the pill caption while preserving the leading spacer reserved for an optional color dot.
    /// Always respects `isActive` so localization updates never overwrite an active pill's foreground color.
    /// - Parameters:
    ///   - text: Display label text.
    ///   - foreground: Fallback foreground color used when the pill is inactive.
    func applyTitle(_ text: String, foreground: NSColor) {
        isIconOnly = false
        centerIconView.isHidden = true
        rawTitle = text
        let resolvedFG = isActive ? activeForeground : foreground
        let baseSize = font?.pointSize ?? 11.5
        let resolvedFont = NSFont.systemFont(ofSize: baseSize, weight: isActive ? .semibold : .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: resolvedFont,
            .foregroundColor: resolvedFG
        ]
        let prefix = dotColor == nil ? "" : "   "
        attributedTitle = NSAttributedString(string: prefix + text, attributes: attrs)
    }

    private func updateAppearanceColors(animated: Bool = false) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fg = isActive ? activeForeground : normalForeground

            CATransaction.begin()
            if animated {
                CATransaction.setAnimationDuration(0.11)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            } else {
                CATransaction.setDisableActions(true)
            }

            let showDropGuide = isDropGuideActive && !isDropTargeted && (onAcceptItemIDsDrop != nil)
            let dropColor = dropHighlightColor ?? dotColor ?? activeBackground

            if isDropTargeted {
                dropGuideLayer.isHidden = true
                layer?.backgroundColor = dropColor.withAlphaComponent(isDark ? 0.34 : 0.20).cgColor
                layer?.borderWidth = 1.75
                layer?.borderColor = dropColor.cgColor
                layer?.shadowOpacity = isDark ? 0.24 : 0.12
            } else if isActive {
                // Crisp solid active capsule with a restrained neutral contact shadow (no colored ambient smudge).
                let fill = isHovered
                    ? (activeBackground.blended(withFraction: 0.08, of: .white) ?? activeBackground)
                    : activeBackground
                layer?.backgroundColor = fill.cgColor
                layer?.borderWidth = showDropGuide ? 0 : 0.5
                layer?.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.16 : 0.22).cgColor
                layer?.shadowOpacity = isDark ? 0.14 : 0.06
                dropGuideLayer.isHidden = !showDropGuide
                if showDropGuide {
                    dropGuideLayer.strokeColor = NSColor.white.withAlphaComponent(isDark ? 0.65 : 0.80).cgColor
                }
            } else if showDropGuide {
                layer?.backgroundColor = dropColor.withAlphaComponent(isDark ? 0.13 : 0.08).cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
                layer?.shadowOpacity = 0
                dropGuideLayer.isHidden = false
                dropGuideLayer.strokeColor = dropColor.withAlphaComponent(isDark ? 0.78 : 0.68).cgColor
            } else if isHovered {
                dropGuideLayer.isHidden = true
                layer?.backgroundColor = Theme.pillHoverColor.cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = Theme.cardHoverBorderColor.cgColor
                layer?.shadowOpacity = 0
            } else {
                dropGuideLayer.isHidden = true
                layer?.backgroundColor = normalBackground.cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = Theme.pillBorderColor.cgColor
                layer?.shadowOpacity = 0
            }

            // Flip colored dot to translucent foreground on active pills so it stays visible over matching fill.
            if let dotColor {
                dotView.layer?.backgroundColor = (isActive ? activeForeground.withAlphaComponent(0.90) : dotColor).cgColor
            }
            CATransaction.commit()

            contentTintColor = fg
            centerIconView.contentTintColor = fg
            if !rawTitle.isEmpty {
                applyTitle(rawTitle, foreground: fg)
            }
        }
    }
}

/// Compact macOS toolbar icon button with soft continuous-corner hover plate for the non-activating shelf.
private final class ToolbarIconButton: NSButton {
    var baseTintColor: NSColor = .secondaryLabelColor {
        didSet { updateHoverStyle() }
    }
    var hoverTintColor: NSColor = .labelColor {
        didSet { updateHoverStyle() }
    }
    /// Highlights this drop-capable toolbar icon with a subtle dashed border during card drags.
    var isDropGuideActive: Bool = false {
        didSet {
            guard oldValue != isDropGuideActive else { return }
            updateHoverStyle(animated: true)
        }
    }
    var onAcceptItemIDsDrop: (([Int64]) -> Bool)? {
        didSet {
            if onAcceptItemIDsDrop != nil {
                registerForDraggedTypes([CardView.itemIDsPasteboardType])
            } else {
                unregisterDraggedTypes()
            }
            updateHoverStyle()
        }
    }

    private let dropGuideLayer = CAShapeLayer()
    private let badgePillView = NonInteractiveView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private let recordingDotView = NonInteractiveView()
    private var badgeCount: Int = 0
    private var isRecordingIndicatorActive: Bool = false
    private var isHovered: Bool = false
    private var isDropTargeted: Bool = false
    private var hoverTrackingArea: NSTrackingArea?
    private var lastGuideBounds: NSRect = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .regularSquare
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false

        dropGuideLayer.fillColor = nil
        dropGuideLayer.lineWidth = 1.15
        dropGuideLayer.lineDashPattern = [3.5, 2.5]
        dropGuideLayer.isHidden = true
        layer?.addSublayer(dropGuideLayer)

        badgePillView.wantsLayer = true
        badgePillView.layer?.cornerRadius = 6
        badgePillView.layer?.cornerCurve = .continuous
        badgePillView.layer?.borderWidth = 1.0
        badgePillView.isHidden = true
        addSubview(badgePillView)

        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 8.5, weight: .bold)
        badgeLabel.textColor = .white
        badgeLabel.alignment = .center
        badgeLabel.lineBreakMode = .byClipping
        badgePillView.addSubview(badgeLabel)

        recordingDotView.wantsLayer = true
        recordingDotView.layer?.cornerRadius = 3.5
        recordingDotView.layer?.cornerCurve = .continuous
        recordingDotView.layer?.borderWidth = 1.0
        recordingDotView.isHidden = true
        addSubview(recordingDotView)

        updateHoverStyle()
    }

    /// Updates the toolbar icon's compact numeric count badge and live recording indicator dot.
    /// - Parameters:
    ///   - count: Queued entry count (`<= 0` hides the numeric pill).
    ///   - isRecording: When `true`, displays a red recording dot at top-right and accents the badge in red.
    func setBadge(count: Int, isRecording: Bool) {
        badgeCount = max(0, count)
        isRecordingIndicatorActive = isRecording
        badgeLabel.stringValue = badgeCount > 99 ? "99+" : "\(badgeCount)"
        badgePillView.isHidden = (badgeCount == 0)
        recordingDotView.isHidden = !isRecording
        updateBadgeColors()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        if bounds != lastGuideBounds {
            lastGuideBounds = bounds
            let guideRect = bounds.insetBy(dx: 0.75, dy: 0.75)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dropGuideLayer.frame = bounds
            dropGuideLayer.path = CGPath(
                roundedRect: guideRect,
                cornerWidth: 6.25,
                cornerHeight: 6.25,
                transform: nil
            )
            CATransaction.commit()
        }

        // NSButton uses flipped coordinates (y=0 at top): prioritize top-right for the recording dot when active.
        if !recordingDotView.isHidden {
            recordingDotView.frame = NSRect(x: bounds.width - 8.5, y: 1.5, width: 7, height: 7)
        }
        if !badgePillView.isHidden {
            let pillH: CGFloat = 12
            let pillW = min(24, max(12, ceil(badgeLabel.intrinsicContentSize.width) + 6))
            let pillY: CGFloat = isRecordingIndicatorActive ? (bounds.height - pillH - 1) : 1
            badgePillView.frame = NSRect(x: bounds.width - pillW - 0.5, y: pillY, width: pillW, height: pillH)
            badgeLabel.frame = NSRect(x: 0, y: 0.5, width: pillW, height: pillH - 1)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHoverStyle()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !isHovered else { return }
        isHovered = true
        updateHoverStyle(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard isHovered else { return }
        isHovered = false
        updateHoverStyle(animated: true)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard onAcceptItemIDsDrop != nil,
              !ShelfPanelController.extractDraggedItemIDs(from: sender).isEmpty else {
            return []
        }
        isDropTargeted = true
        updateHoverStyle(animated: true)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        guard isDropTargeted else { return }
        isDropTargeted = false
        updateHoverStyle(animated: true)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        guard isDropTargeted else { return }
        isDropTargeted = false
        updateHoverStyle(animated: true)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isDropTargeted = false
        updateHoverStyle(animated: true)
        let ids = ShelfPanelController.extractDraggedItemIDs(from: sender)
        guard !ids.isEmpty, let handler = onAcceptItemIDsDrop else { return false }
        let accepted = handler(ids)
        if accepted {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        return accepted
    }

    private func updateHoverStyle(animated: Bool = false) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let showDropGuide = isDropGuideActive && !isDropTargeted && (onAcceptItemIDsDrop != nil)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            if animated {
                CATransaction.setAnimationDuration(0.11)
            } else {
                CATransaction.setDisableActions(true)
            }
            if isDropTargeted {
                let accent = NSColor.controlAccentColor
                dropGuideLayer.isHidden = true
                layer?.backgroundColor = accent.withAlphaComponent(0.20).cgColor
                layer?.borderWidth = 1.5
                layer?.borderColor = accent.cgColor
            } else if showDropGuide {
                let accent = NSColor.controlAccentColor
                dropGuideLayer.isHidden = false
                dropGuideLayer.strokeColor = accent.withAlphaComponent(isDark ? 0.78 : 0.68).cgColor
                layer?.backgroundColor = accent.withAlphaComponent(isDark ? 0.14 : 0.09).cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
            } else {
                dropGuideLayer.isHidden = true
                layer?.backgroundColor = isHovered ? Theme.pillHoverColor.cgColor : NSColor.clear.cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
            }
            CATransaction.commit()
            contentTintColor = isDropTargeted ? NSColor.controlAccentColor : (isHovered ? hoverTintColor : baseTintColor)
        }
        updateBadgeColors()
    }

    private func updateBadgeColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let ringColor = NSColor(calibratedWhite: isDark ? 0.14 : 0.96, alpha: 0.92).cgColor
            recordingDotView.layer?.backgroundColor = NSColor.systemRed.cgColor
            recordingDotView.layer?.borderColor = ringColor
            let pillTint: NSColor = isRecordingIndicatorActive ? .systemRed : .controlAccentColor
            badgePillView.layer?.backgroundColor = pillTint.cgColor
            badgePillView.layer?.borderColor = ringColor
        }
    }
}

/// Controls how `VirtualizedCardStripView` updates mounted cards after layout or dataset changes.
private enum CardStripReloadMode {
    /// Geometry or scroll update only: keeps mounted cards at identical indices without re-checking item identities.
    case preserveLayout
    /// Dataset changed: matches currently mounted cards by `itemID` in place without teardown,
    /// repurposes departing cards for newly entering indices, and recycles only excess views.
    case reconcileItems
}

/// Button inside the floating shelf toast pill that responds immediately on the first click.
private final class FirstMouseToastButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Virtualized horizontal strip that keeps only visible cards (+ small overscan buffer) instantiated
/// and recycles off-screen `CardView` instances to maintain silky-smooth 120 Hz scrolling.
@MainActor
private final class VirtualizedCardStripView: NSView {
    var cardWidth: CGFloat = 272
    var cardHeight: CGFloat = 228
    var cardSpacing: CGFloat = Theme.cardSpacing
    var horizontalPadding: CGFloat = Theme.stripHorizontalPadding
    var verticalCenterInset: CGFloat = 0
    var overscanCount: Int = 4

    var onItemID: ((Int) -> Int64?)?
    var onConfigureCard: ((CardView, Int, Int?) -> Void)?
    var onReuseExistingCard: ((CardView, Int, Int?) -> Void)?
    var onSelectionUpdateCard: ((CardView, Int, Int?) -> Void)?
    var onRecycleCard: ((CardView) -> Void)?
    var onKeyFocusRequested: (() -> Void)?

    private var itemCount: Int = 0
    private var visibleCards: [Int: CardView] = [:]
    private var reusablePool: [CardView] = []
    private var lastFirstVisibleSlot: Int = 0
    private var lastBufferedRange: ClosedRange<Int>?
    private var lastLayoutGeometry: (width: CGFloat, height: CGFloat, inset: CGFloat)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        onKeyFocusRequested?()
        super.mouseDown(with: event)
    }

    /// Updates strip dimensions and refreshes visible cards either incrementally by `itemID` or for layout-only changes.
    /// - Parameters:
    ///   - itemCount: Total items in the current dataset.
    ///   - cardWidth: Card width in points.
    ///   - cardHeight: Card height in points.
    ///   - stripHeight: Enclosing strip viewport height in points.
    ///   - mode: Whether to preserve index bindings or reconcile mounted cards incrementally by item identity.
    func updateLayout(
        itemCount: Int,
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        stripHeight: CGFloat,
        mode: CardStripReloadMode
    ) {
        self.itemCount = itemCount
        self.cardWidth = cardWidth
        self.cardHeight = cardHeight
        self.verticalCenterInset = max(10, (stripHeight - cardHeight) * 0.5)

        let totalWidth = totalContentWidth(for: itemCount)
        let scrollWidth = enclosingScrollView?.contentView.bounds.width ?? 0
        let targetFrame = NSRect(x: 0, y: 0, width: max(totalWidth, scrollWidth), height: stripHeight)
        if frame != targetFrame {
            frame = targetFrame
        }

        // Clamp horizontal scroll offset before computing visible cards when the filtered strip shrinks.
        if let scrollView = enclosingScrollView {
            let maxOffsetX = max(0, targetFrame.width - scrollView.contentView.bounds.width)
            let origin = scrollView.contentView.bounds.origin
            if origin.x > maxOffsetX {
                (scrollView as? HorizontalScrollView)?.cancelSmoothScroll()
                scrollView.contentView.scroll(to: NSPoint(x: maxOffsetX, y: 0))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        let visibleRect = enclosingScrollView?.contentView.bounds ?? bounds
        switch mode {
        case .preserveLayout:
            reloadVisibleCards(in: visibleRect, forceReconfigure: false)
        case .reconcileItems:
            reconcileVisibleCards(in: visibleRect)
        }
    }

    func totalContentWidth(for count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return horizontalPadding * 2 + CGFloat(count) * cardWidth + CGFloat(max(0, count - 1)) * cardSpacing
    }

    func frameForItem(at index: Int) -> NSRect {
        let x = horizontalPadding + CGFloat(index) * (cardWidth + cardSpacing)
        return NSRect(x: x, y: verticalCenterInset, width: cardWidth, height: cardHeight)
    }

    func cardView(at index: Int) -> CardView? {
        visibleCards[index]
    }

    func firstVisibleIndex(in visibleRect: NSRect) -> Int {
        guard itemCount > 0 else { return 0 }
        let stride = cardWidth + cardSpacing
        let adjusted = max(0, visibleRect.minX - horizontalPadding + 8)
        let idx = Int(floor(adjusted / stride))
        return min(max(idx, 0), itemCount - 1)
    }

    /// Reconciles visible cards against an updated dataset without tearing down surviving `CardView` instances.
    /// Surviving cards match by `itemID` and reposition atomically; departing cards are repurposed in place
    /// for newly entering slots before recycling genuinely excess views back to `reusablePool`.
    /// - Parameter visibleRect: Current visible bounds of the enclosing clip view.
    private func reconcileVisibleCards(in visibleRect: NSRect) {
        guard itemCount > 0 else {
            recycleAll()
            return
        }

        let stride = cardWidth + cardSpacing
        let rawFirst = Int(floor((visibleRect.minX - horizontalPadding) / stride))
        let rawLast = Int(ceil((visibleRect.maxX - horizontalPadding) / stride))
        let bufferedFirst = max(0, rawFirst - overscanCount)
        let bufferedLast = min(itemCount - 1, rawLast + overscanCount)
        let targetRange = bufferedFirst...bufferedLast
        let firstShortcutBase = firstVisibleIndex(in: visibleRect)

        lastFirstVisibleSlot = firstShortcutBase
        lastBufferedRange = targetRange
        lastLayoutGeometry = (width: cardWidth, height: cardHeight, inset: verticalCenterInset)

        // Index mounted cards by itemID so cards that remain visible avoid prepareForReuse/removeFromSuperview flicker.
        var mountedByItemID: [Int64: CardView] = Dictionary(minimumCapacity: visibleCards.count)
        var leftoverCards: [CardView] = []
        for (_, card) in visibleCards {
            if let existingID = card.itemID, mountedByItemID[existingID] == nil {
                mountedByItemID[existingID] = card
            } else {
                leftoverCards.append(card)
            }
        }

        var nextVisibleCards: [Int: CardView] = Dictionary(minimumCapacity: targetRange.count)
        var missingIndices: [Int] = []

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Pass 1: Keep and reposition surviving mounted cards matching by itemID.
        for index in targetRange {
            let relativeSlot = index - firstShortcutBase
            let shortcutIndex = (0..<9).contains(relativeSlot) ? relativeSlot : nil
            let cardFrame = frameForItem(at: index)

            if let targetID = onItemID?(index),
               let existing = mountedByItemID.removeValue(forKey: targetID) {
                if existing.frame != cardFrame {
                    existing.frame = cardFrame
                }
                nextVisibleCards[index] = existing
                if let reuseHandler = onReuseExistingCard {
                    reuseHandler(existing, index, shortcutIndex)
                } else {
                    onConfigureCard?(existing, index, shortcutIndex)
                }
            } else {
                missingIndices.append(index)
            }
        }

        leftoverCards.append(contentsOf: mountedByItemID.values)

        // Pass 2: Populate newly entering slots by repurposing departing mounted cards in place first.
        for index in missingIndices {
            let relativeSlot = index - firstShortcutBase
            let shortcutIndex = (0..<9).contains(relativeSlot) ? relativeSlot : nil
            let cardFrame = frameForItem(at: index)

            let card: CardView
            if let repurposed = leftoverCards.popLast() {
                card = repurposed
                if card.frame != cardFrame {
                    card.frame = cardFrame
                }
            } else {
                let pooled = reusablePool.popLast() ?? CardView(frame: cardFrame)
                if pooled.frame != cardFrame {
                    pooled.frame = cardFrame
                }
                addSubview(pooled)
                card = pooled
            }

            nextVisibleCards[index] = card
            onConfigureCard?(card, index, shortcutIndex)
        }

        // Recycle only genuinely excess views beyond the new buffered viewport count.
        for excess in leftoverCards {
            onRecycleCard?(excess)
            excess.prepareForReuse()
            excess.removeFromSuperview()
            reusablePool.append(excess)
        }

        visibleCards = nextVisibleCards
        CATransaction.commit()
    }

    func reloadVisibleCards(in visibleRect: NSRect, forceReconfigure: Bool) {
        guard itemCount > 0 else {
            recycleAll()
            return
        }

        let stride = cardWidth + cardSpacing
        let rawFirst = Int(floor((visibleRect.minX - horizontalPadding) / stride))
        let rawLast = Int(ceil((visibleRect.maxX - horizontalPadding) / stride))
        let bufferedFirst = max(0, rawFirst - overscanCount)
        let bufferedLast = min(itemCount - 1, rawLast + overscanCount)
        let targetRange = bufferedFirst...bufferedLast

        let firstShortcutBase = firstVisibleIndex(in: visibleRect)
        let shortcutsChanged = (firstShortcutBase != lastFirstVisibleSlot)
        let geometryChanged = lastLayoutGeometry.map {
            $0.width != cardWidth || $0.height != cardHeight || $0.inset != verticalCenterInset
        } ?? true

        // O(1) fast-path for ~95% of 120 Hz scroll frames when mounted indices, shortcut slots, and card geometry are unchanged.
        if !forceReconfigure,
           !shortcutsChanged,
           !geometryChanged,
           lastBufferedRange == targetRange {
            return
        }

        lastFirstVisibleSlot = firstShortcutBase
        lastBufferedRange = targetRange
        lastLayoutGeometry = (width: cardWidth, height: cardHeight, inset: verticalCenterInset)

        // Recycle cards that scrolled outside the buffered viewport without allocating temporary arrays unless needed.
        var toRecycle: [Int] = []
        for index in visibleCards.keys where index < bufferedFirst || index > bufferedLast {
            toRecycle.append(index)
        }
        for index in toRecycle {
            if let card = visibleCards.removeValue(forKey: index) {
                onRecycleCard?(card)
                card.prepareForReuse()
                card.removeFromSuperview()
                reusablePool.append(card)
            }
        }

        // Bind newly visible indices and optionally refresh shortcut badges on retained cards.
        for index in targetRange {
            let relativeSlot = index - firstShortcutBase
            let shortcutIndex = (0..<9).contains(relativeSlot) ? relativeSlot : nil
            let cardFrame = frameForItem(at: index)

            if let existing = visibleCards[index] {
                if geometryChanged, existing.frame != cardFrame {
                    existing.frame = cardFrame
                }
                if forceReconfigure {
                    onConfigureCard?(existing, index, shortcutIndex)
                } else if shortcutsChanged {
                    onSelectionUpdateCard?(existing, index, shortcutIndex)
                }
            } else {
                let card = reusablePool.popLast() ?? CardView(frame: cardFrame)
                if card.frame != cardFrame {
                    card.frame = cardFrame
                }
                addSubview(card)
                visibleCards[index] = card
                onConfigureCard?(card, index, shortcutIndex)
            }
        }
    }

    func refreshVisibleSelectionStates(in visibleRect: NSRect) {
        let firstShortcutBase = firstVisibleIndex(in: visibleRect)
        lastFirstVisibleSlot = firstShortcutBase
        for (index, card) in visibleCards {
            let relativeSlot = index - firstShortcutBase
            let shortcutIndex = (0..<9).contains(relativeSlot) ? relativeSlot : nil
            onSelectionUpdateCard?(card, index, shortcutIndex)
        }
    }

    func reconfigureVisibleCards(in visibleRect: NSRect) {
        let firstShortcutBase = firstVisibleIndex(in: visibleRect)
        lastFirstVisibleSlot = firstShortcutBase
        for (index, card) in visibleCards {
            let relativeSlot = index - firstShortcutBase
            let shortcutIndex = (0..<9).contains(relativeSlot) ? relativeSlot : nil
            onConfigureCard?(card, index, shortcutIndex)
        }
    }

    /// Refreshes dynamic colors and syntax/Markdown/rich attributed previews on all currently mounted cards.
    func refreshVisibleAppearances() {
        for (_, card) in visibleCards {
            card.refreshAppearance()
        }
    }

    /// Resets the enclosing horizontal scroll view cleanly to the leading edge (`x = 0`).
    func scrollToLeadingEdge() {
        guard let scrollView = enclosingScrollView else { return }
        (scrollView as? HorizontalScrollView)?.cancelSmoothScroll()
        if scrollView.contentView.bounds.origin != .zero {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    func scrollItemIntoView(at index: Int, animated: Bool = false) {
        guard itemCount > 0, let scrollView = enclosingScrollView else { return }
        (scrollView as? HorizontalScrollView)?.cancelSmoothScroll()
        let clamped = min(max(index, 0), itemCount - 1)
        let targetFrame = frameForItem(at: clamped)
        let clipBounds = scrollView.contentView.bounds
        let maxOffsetX = max(0, bounds.width - clipBounds.width)

        var nextX = clipBounds.origin.x
        if targetFrame.minX - horizontalPadding < clipBounds.minX {
            nextX = targetFrame.minX - horizontalPadding
        } else if targetFrame.maxX + horizontalPadding > clipBounds.maxX {
            nextX = targetFrame.maxX + horizontalPadding - clipBounds.width
        } else {
            return
        }

        nextX = min(max(nextX, 0), maxOffsetX)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: nextX, y: 0))
            }
        } else {
            scrollView.contentView.scroll(to: NSPoint(x: nextX, y: 0))
        }
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func recycleAll() {
        for (_, card) in visibleCards {
            onRecycleCard?(card)
            card.prepareForReuse()
            card.removeFromSuperview()
            reusablePool.append(card)
        }
        visibleCards.removeAll(keepingCapacity: true)
        lastBufferedRange = nil
    }
}

/// Inline popover controller for creating, renaming, recoloring, or deleting a user pinboard.
/// Keeps the popover open with all edits preserved and displays an inline error banner if persistence fails.
@MainActor
private final class PinboardEditorViewController: NSViewController, NSTextFieldDelegate {
    private static let popoverWidth: CGFloat = 280

    private let existingPinboard: Pinboard?
    private let onSave: (String, PinboardColor) -> Result<Void, Error>
    private let onDelete: (() -> Void)?
    private let onClose: () -> Void

    private let headingLabel = NSTextField(labelWithString: "")
    private let nameField = NSTextField()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private var deleteButton: NSButton?
    private var selectedColor: PinboardColor
    private var swatchButtons: [PinboardColor: NSButton] = [:]

    /// Creates a pinboard editor popover controller.
    /// - Parameters:
    ///   - pinboard: Existing pinboard to edit, or `nil` when creating a new pinboard.
    ///   - onSave: Persistence callback returning `.success(())` to dismiss or `.failure(error)` to retain edits inline.
    ///   - onDelete: Optional callback triggered after closing the popover when deleting an existing pinboard.
    ///   - onClose: Callback that dismisses the hosting `NSPopover`.
    init(
        pinboard: Pinboard?,
        onSave: @escaping (String, PinboardColor) -> Result<Void, Error>,
        onDelete: (() -> Void)?,
        onClose: @escaping () -> Void
    ) {
        self.existingPinboard = pinboard
        self.selectedColor = pinboard?.color ?? .blue
        self.onSave = onSave
        self.onDelete = onDelete
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 142))
        self.view = root

        headingLabel.stringValue = existingPinboard == nil
            ? L10n.text("New Pinboard", zh: "新建分类")
            : L10n.text("Edit Pinboard", zh: "编辑分类")
        headingLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        root.addSubview(headingLabel)

        nameField.placeholderString = L10n.text("Pinboard name", zh: "分类名称")
        nameField.stringValue = existingPinboard?.name ?? ""
        nameField.delegate = self
        root.addSubview(nameField)

        for color in PinboardColor.allCases {
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
            button.title = ""
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 12
            button.layer?.backgroundColor = Theme.color(for: color).cgColor
            button.target = self
            button.action = #selector(selectSwatch(_:))
            button.tag = PinboardColor.allCases.firstIndex(of: color) ?? 0
            root.addSubview(button)
            swatchButtons[color] = button
        }
        updateSwatchSelection()

        errorLabel.font = .systemFont(ofSize: 11, weight: .medium)
        errorLabel.textColor = .systemRed
        errorLabel.maximumNumberOfLines = 2
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.isHidden = true
        root.addSubview(errorLabel)

        saveButton.title = existingPinboard == nil
            ? L10n.text("Create", zh: "创建")
            : L10n.text("Save", zh: "保存")
        saveButton.target = self
        saveButton.action = #selector(handleSave)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        root.addSubview(saveButton)

        cancelButton.title = L10n.text("Cancel", zh: "取消")
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        root.addSubview(cancelButton)

        if onDelete != nil {
            let button = NSButton(title: L10n.text("Delete Pinboard", zh: "删除分类"), target: self, action: #selector(handleDelete))
            button.bezelStyle = .rounded
            button.contentTintColor = .systemRed
            root.addSubview(button)
            deleteButton = button
        }

        relayout()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusNameField()
    }

    /// Promotes the popover window to key status and places the insertion caret in `nameField`.
    func focusNameField() {
        guard let popoverWindow = view.window else { return }
        popoverWindow.makeKeyAndOrderFront(nil)
        popoverWindow.makeFirstResponder(nameField)
        if existingPinboard != nil {
            nameField.selectText(nil)
        } else if let editor = nameField.currentEditor() {
            let end = (nameField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        if !errorLabel.isHidden {
            clearError()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            handleSave()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            handleCancel()
            return true
        }
        return false
    }

    @objc private func selectSwatch(_ sender: NSButton) {
        let all = PinboardColor.allCases
        guard all.indices.contains(sender.tag) else { return }
        selectedColor = all[sender.tag]
        updateSwatchSelection()
        if !errorLabel.isHidden {
            clearError()
        }
    }

    private func updateSwatchSelection() {
        for (color, button) in swatchButtons {
            if color == selectedColor {
                button.layer?.borderWidth = 2.5
                button.layer?.borderColor = NSColor.labelColor.cgColor
            } else {
                button.layer?.borderWidth = 1.0
                button.layer?.borderColor = NSColor.black.withAlphaComponent(0.18).cgColor
            }
        }
    }

    private func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        relayout()
        NSSound.beep()
    }

    private func clearError() {
        errorLabel.stringValue = ""
        errorLabel.isHidden = true
        relayout()
    }

    private func relayout() {
        saveButton.frame = NSRect(x: 192, y: 12, width: 72, height: 28)
        cancelButton.frame = NSRect(x: 114, y: 12, width: 72, height: 28)

        var cursorY: CGFloat = 46
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: 16, y: cursorY, width: 248, height: 30)
            cursorY += 34
        }

        if let deleteButton {
            deleteButton.frame = NSRect(x: 16, y: cursorY, width: 128, height: 24)
            cursorY += 32
        }

        var x: CGFloat = 16
        for color in PinboardColor.allCases {
            swatchButtons[color]?.frame = NSRect(x: x, y: cursorY, width: 24, height: 24)
            x += 32
        }
        cursorY += 34

        nameField.frame = NSRect(x: 16, y: cursorY, width: 248, height: 24)
        cursorY += 32

        headingLabel.frame = NSRect(x: 16, y: cursorY, width: 248, height: 18)
        cursorY += 30

        let targetSize = NSSize(width: Self.popoverWidth, height: cursorY)
        view.frame = NSRect(origin: .zero, size: targetSize)
        preferredContentSize = targetSize
    }

    @objc private func handleSave() {
        let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showError(L10n.text("Please enter a pinboard name.", zh: "请输入分类名称。"))
            return
        }
        switch onSave(trimmed, selectedColor) {
        case .success:
            onClose()
        case .failure(let error):
            showError(L10n.text("Save failed: \(error.localizedDescription)", zh: "保存失败：\(error.localizedDescription)"))
        }
    }

    @objc private func handleCancel() {
        onClose()
    }

    @objc private func handleDelete() {
        // Close the popover before presenting any modal delete confirmation alert so they never overlap.
        let deleteAction = onDelete
        onClose()
        deleteAction?()
    }
}

/// Inline popover controller providing a monospaced editor for modifying text, code, link, or rich-text items in place.
/// Displays a plain-text conversion notice for `.richText` entries and retains user edits with an inline error on save failure.
@MainActor
private final class TextEditorViewController: NSViewController, NSTextViewDelegate {
    private static let popoverWidth: CGFloat = 420

    private let initialText: String
    private let itemTitle: String
    private let isRichText: Bool
    private let onSave: (String) -> Result<Void, Error>
    private let onClose: () -> Void

    private let headingLabel = NSTextField(labelWithString: "")
    private let richTextNoticeView = NSView()
    private let richTextNoticeIcon = NSImageView()
    private let richTextNoticeLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let saveButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)

    /// Creates a plain-text editor popover controller.
    /// - Parameters:
    ///   - title: Display title of the clipboard item being edited.
    ///   - initialText: Existing plain-text payload loaded into the editor.
    ///   - isRichText: When `true`, shows an inline warning that saving strips original rich formatting.
    ///   - onSave: Persistence callback returning `.success(())` to dismiss or `.failure(error)` to retain edits inline.
    ///   - onClose: Callback that dismisses the hosting `NSPopover`.
    init(
        title: String,
        initialText: String,
        isRichText: Bool,
        onSave: @escaping (String) -> Result<Void, Error>,
        onClose: @escaping () -> Void
    ) {
        self.itemTitle = title
        self.initialText = initialText
        self.isRichText = isRichText
        self.onSave = onSave
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 260))
        self.view = root

        headingLabel.stringValue = L10n.text("Edit — \(itemTitle)", zh: "编辑 — \(itemTitle)")
        headingLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headingLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(headingLabel)

        richTextNoticeView.wantsLayer = true
        richTextNoticeView.layer?.cornerRadius = 6
        richTextNoticeView.layer?.cornerCurve = .continuous
        richTextNoticeView.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
        richTextNoticeView.layer?.borderWidth = 0.5
        richTextNoticeView.layer?.borderColor = NSColor.systemOrange.withAlphaComponent(0.32).cgColor
        richTextNoticeView.isHidden = !isRichText
        root.addSubview(richTextNoticeView)

        richTextNoticeIcon.image = NSImage(
            systemSymbolName: "exclamationmark.triangle.fill",
            accessibilityDescription: "Rich text warning"
        )?.withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        richTextNoticeIcon.contentTintColor = .systemOrange
        richTextNoticeView.addSubview(richTextNoticeIcon)

        richTextNoticeLabel.stringValue = L10n.text(
            "Saving converts to plain text; original rich formatting will be removed.",
            zh: "保存后将转为纯文本，原富文本格式将被移除。"
        )
        richTextNoticeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        richTextNoticeLabel.textColor = .labelColor
        richTextNoticeLabel.lineBreakMode = .byTruncatingTail
        richTextNoticeLabel.maximumNumberOfLines = 1
        richTextNoticeView.addSubview(richTextNoticeLabel)

        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        textView.string = initialText
        textView.frame = NSRect(x: 0, y: 0, width: 388, height: 172)
        scrollView.documentView = textView
        root.addSubview(scrollView)

        errorLabel.font = .systemFont(ofSize: 11, weight: .medium)
        errorLabel.textColor = .systemRed
        errorLabel.maximumNumberOfLines = 2
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.isHidden = true
        root.addSubview(errorLabel)

        hintLabel.stringValue = L10n.text("⌘↩ Save", zh: "⌘↩ 保存")
        hintLabel.font = .systemFont(ofSize: 11, weight: .regular)
        hintLabel.textColor = .secondaryLabelColor
        root.addSubview(hintLabel)

        saveButton.title = L10n.text("Save", zh: "保存")
        saveButton.target = self
        saveButton.action = #selector(handleSave)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.keyEquivalentModifierMask = .command
        root.addSubview(saveButton)

        cancelButton.title = L10n.text("Cancel", zh: "取消")
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        root.addSubview(cancelButton)

        relayout()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusTextView()
    }

    /// Promotes the popover window to key status and focuses the monospaced `textView`.
    func focusTextView() {
        guard let popoverWindow = view.window else { return }
        popoverWindow.makeKeyAndOrderFront(nil)
        popoverWindow.makeFirstResponder(textView)
    }

    func textDidChange(_ notification: Notification) {
        if !errorLabel.isHidden {
            errorLabel.stringValue = ""
            errorLabel.isHidden = true
            relayout()
        }
    }

    private func relayout() {
        hintLabel.frame = NSRect(x: 16, y: 18, width: 120, height: 16)
        saveButton.frame = NSRect(x: 332, y: 12, width: 72, height: 28)
        cancelButton.frame = NSRect(x: 254, y: 12, width: 72, height: 28)

        var cursorY: CGFloat = 50
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: 16, y: 46, width: 388, height: 30)
            cursorY = 82
        }

        scrollView.frame = NSRect(x: 16, y: cursorY, width: 388, height: 172)
        cursorY += 180

        if isRichText {
            richTextNoticeView.frame = NSRect(x: 16, y: cursorY, width: 388, height: 24)
            richTextNoticeIcon.frame = NSRect(x: 8, y: 6, width: 12, height: 12)
            richTextNoticeLabel.frame = NSRect(x: 25, y: 4, width: 355, height: 16)
            cursorY += 30
        }

        headingLabel.frame = NSRect(x: 16, y: cursorY, width: 388, height: 18)
        cursorY += 30

        let targetSize = NSSize(width: Self.popoverWidth, height: cursorY)
        view.frame = NSRect(origin: .zero, size: targetSize)
        preferredContentSize = targetSize
    }

    @objc private func handleSave() {
        switch onSave(textView.string) {
        case .success:
            onClose()
        case .failure(let error):
            errorLabel.stringValue = L10n.text(
                "Save failed: \(error.localizedDescription)",
                zh: "保存失败：\(error.localizedDescription)"
            )
            errorLabel.isHidden = false
            relayout()
            NSSound.beep()
        }
    }

    @objc private func handleCancel() {
        onClose()
    }
}

/// Compact inline popover for renaming a clipboard card without blocking the non-activating shelf.
/// Retains the entered title and displays an inline error when persistence fails.
@MainActor
private final class RenameItemViewController: NSViewController, NSTextFieldDelegate {
    private static let popoverWidth: CGFloat = 280

    private let initialTitle: String
    private let onSave: (String?) -> Result<Void, Error>
    private let onClose: () -> Void

    private let headingLabel = NSTextField(labelWithString: "")
    private let field = NSTextField()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)

    /// Creates a rename popover controller.
    /// - Parameters:
    ///   - initialTitle: Current custom title, or empty string if none.
    ///   - onSave: Persistence callback returning `.success(())` to dismiss or `.failure(error)` to retain edits inline.
    ///   - onClose: Callback that dismisses the hosting `NSPopover`.
    init(
        initialTitle: String,
        onSave: @escaping (String?) -> Result<Void, Error>,
        onClose: @escaping () -> Void
    ) {
        self.initialTitle = initialTitle
        self.onSave = onSave
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 108))
        self.view = root

        headingLabel.stringValue = L10n.text("Rename Item", zh: "重命名条目")
        headingLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        root.addSubview(headingLabel)

        field.placeholderString = L10n.text("Custom title (blank to reset)", zh: "自定义标题（留空恢复默认）")
        field.stringValue = initialTitle
        field.delegate = self
        root.addSubview(field)

        errorLabel.font = .systemFont(ofSize: 11, weight: .medium)
        errorLabel.textColor = .systemRed
        errorLabel.maximumNumberOfLines = 2
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.isHidden = true
        root.addSubview(errorLabel)

        saveButton.title = L10n.text("Save", zh: "保存")
        saveButton.target = self
        saveButton.action = #selector(handleSave)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        root.addSubview(saveButton)

        cancelButton.title = L10n.text("Cancel", zh: "取消")
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        root.addSubview(cancelButton)

        relayout()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        focusField()
    }

    /// Promotes the popover window to key status and focuses `field` with existing text selected.
    func focusField() {
        guard let popoverWindow = view.window else { return }
        popoverWindow.makeKeyAndOrderFront(nil)
        popoverWindow.makeFirstResponder(field)
        field.selectText(nil)
    }

    func controlTextDidChange(_ obj: Notification) {
        if !errorLabel.isHidden {
            errorLabel.stringValue = ""
            errorLabel.isHidden = true
            relayout()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            handleSave()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            handleCancel()
            return true
        }
        return false
    }

    private func relayout() {
        saveButton.frame = NSRect(x: 192, y: 10, width: 72, height: 28)
        cancelButton.frame = NSRect(x: 114, y: 10, width: 72, height: 28)

        var cursorY: CGFloat = 46
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: 16, y: 42, width: 248, height: 30)
            cursorY = 76
        }

        field.frame = NSRect(x: 16, y: cursorY, width: 248, height: 24)
        cursorY += 32

        headingLabel.frame = NSRect(x: 16, y: cursorY, width: 248, height: 18)
        cursorY += 30

        let targetSize = NSSize(width: Self.popoverWidth, height: cursorY)
        view.frame = NSRect(origin: .zero, size: targetSize)
        preferredContentSize = targetSize
    }

    @objc private func handleSave() {
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch onSave(trimmed.isEmpty ? nil : trimmed) {
        case .success:
            onClose()
        case .failure(let error):
            errorLabel.stringValue = L10n.text(
                "Rename failed: \(error.localizedDescription)",
                zh: "重命名失败：\(error.localizedDescription)"
            )
            errorLabel.isHidden = false
            relayout()
            NSSound.beep()
        }
    }

    @objc private func handleCancel() {
        onClose()
    }
}

/// Top-left coordinate root view simplifying popover layout calculations and handling `Esc` dismissal.
private final class FlippedPopoverView: NSView {
    var onCancel: (() -> Void)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Compact clickable monospaced token pill used inside the search filter syntax cheat sheet.
private final class SyntaxTokenButton: NSButton {
    let token: String
    private var isHovered: Bool = false
    private var hoverTrackingArea: NSTrackingArea?

    /// Creates a clickable search syntax token chip.
    /// - Parameter token: Filter token inserted into the shelf search bar on click (e.g. `type:code`).
    init(token: String) {
        self.token = token
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        updateStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !isHovered else { return }
        isHovered = true
        updateStyle()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard isHovered else { return }
        isHovered = false
        updateStyle()
    }

    /// Computes a tight button width fitting the monospaced token string with balanced horizontal padding.
    func preferredChipWidth() -> CGFloat {
        let resolvedFont = font ?? .monospacedSystemFont(ofSize: 11, weight: .medium)
        let textW = ceil((token as NSString).size(withAttributes: [.font: resolvedFont]).width)
        return textW + 16
    }

    private func updateStyle() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor
            if isHovered {
                layer?.backgroundColor = accent.withAlphaComponent(isDark ? 0.26 : 0.14).cgColor
                layer?.borderColor = accent.withAlphaComponent(isDark ? 0.50 : 0.36).cgColor
            } else {
                layer?.backgroundColor = Theme.pillBackgroundColor.cgColor
                layer?.borderColor = Theme.pillBorderColor.cgColor
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: isHovered ? accent : NSColor.labelColor
            ]
            attributedTitle = NSAttributedString(string: token, attributes: attrs)
        }
    }
}

/// Non-intrusive search filter syntax cheat sheet popover with clickable tokens that append
/// directly to the shelf search field and trigger live filtering.
@MainActor
private final class SearchSyntaxPopoverViewController: NSViewController {
    private static let popoverWidth: CGFloat = 324

    private let appSuggestions: [String]
    private let onSelectToken: (String) -> Void
    private let onClose: () -> Void

    /// Creates the syntax cheat sheet popover controller.
    /// - Parameters:
    ///   - appSuggestions: Up to 2 single-word source app suggestions derived from recent history.
    ///   - onSelectToken: Invoked when the user clicks a syntax token chip.
    ///   - onClose: Callback dismissing the hosting `NSPopover`.
    init(
        appSuggestions: [String],
        onSelectToken: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.appSuggestions = appSuggestions
        self.onSelectToken = onSelectToken
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = FlippedPopoverView(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 220))
        root.onCancel = { [weak self] in
            self?.onClose()
        }
        self.view = root

        let padX: CGFloat = 14
        let contentW = Self.popoverWidth - padX * 2
        var cursorY: CGFloat = 12

        let titleLabel = NSTextField(labelWithString: L10n.text("Search Filter Syntax", zh: "搜索过滤语法"))
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.frame = NSRect(x: padX, y: cursorY, width: contentW, height: 17)
        root.addSubview(titleLabel)
        cursorY += 18

        let subtitleLabel = NSTextField(labelWithString: L10n.text(
            "Click any tag to append and filter live",
            zh: "点选标签追加到搜索框并实时过滤"
        ))
        subtitleLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.frame = NSRect(x: padX, y: cursorY, width: contentW, height: 15)
        root.addSubview(subtitleLabel)
        cursorY += 22

        // Build source app token row always including `app:Safari` plus recent single-word apps.
        var appTokens: [String] = ["app:Safari"]
        for name in appSuggestions {
            let candidate = "app:\(name)"
            if !appTokens.contains(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }) {
                appTokens.append(candidate)
            }
            if appTokens.count >= 3 { break }
        }

        let sections: [(heading: String, tokens: [String])] = [
            (L10n.text("Type", zh: "内容类型"), ["type:code", "type:text", "type:link", "type:image", "type:color", "type:file", "type:rich"]),
            (L10n.text("Pinned", zh: "固定状态"), ["is:pinned"]),
            (L10n.text("Source App", zh: "来源应用"), appTokens),
            (L10n.text("Date Range", zh: "时间范围"), ["date:today", "date:yesterday", "date:7d", "date:30d"])
        ]

        let chipH: CGFloat = 22
        let chipGapX: CGFloat = 6
        let chipGapY: CGFloat = 6

        for section in sections {
            let sectionLabel = NSTextField(labelWithString: section.heading)
            sectionLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
            sectionLabel.textColor = .secondaryLabelColor
            sectionLabel.frame = NSRect(x: padX, y: cursorY, width: contentW, height: 14)
            root.addSubview(sectionLabel)
            cursorY += 18

            var x = padX
            for token in section.tokens {
                let chip = SyntaxTokenButton(token: token)
                let chipW = min(contentW, chip.preferredChipWidth())
                if x > padX && x + chipW > padX + contentW {
                    x = padX
                    cursorY += chipH + chipGapY
                }
                chip.frame = NSRect(x: x, y: cursorY, width: chipW, height: chipH)
                chip.target = self
                chip.action = #selector(handleTokenClicked(_:))
                root.addSubview(chip)
                x += chipW + chipGapX
            }
            cursorY += chipH + 10
        }

        cursorY += 4
        let size = NSSize(width: Self.popoverWidth, height: cursorY)
        root.frame = NSRect(origin: .zero, size: size)
        preferredContentSize = size
    }

    override func cancelOperation(_ sender: Any?) {
        onClose()
    }

    @objc private func handleTokenClicked(_ sender: SyntaxTokenButton) {
        onSelectToken(sender.token)
    }
}

/// Coordinates ClipJet's translucent liquid-glass bottom/top shelf drawer, instant Power Search,
/// virtualized card browsing, multi-selection, keyboard shortcuts, drag-out, and inline editors.
@MainActor
public final class ShelfPanelController: NSObject, NSSearchFieldDelegate, NSWindowDelegate, NSPopoverDelegate {
    /// Invoked when the user clicks the Paste Stack button in the shelf toolbar.
    public var onRequestOpenStack: (() -> Void)?
    /// Invoked when the user clicks the Settings button in the shelf toolbar.
    public var onRequestOpenSettings: (() -> Void)?
    /// Invoked when the user presses Space / `⌘Y` or selects Quick Look on a card.
    public var onRequestQuickLook: ((ClipboardItem) -> Void)?
    /// Invoked when the shelf needs any active Quick Look preview window closed (for example, before pasting from preview).
    public var onRequestCloseQuickLook: (() -> Void)?
    /// Invoked to surface brief notifications outside the shelf when the panel is hidden.
    public var onToast: ((String) -> Void)?
    /// Invoked when a direct-paste attempt falls back to clipboard-only because Accessibility is not granted.
    public var onAccessibilityRequired: (() -> Void)?
    /// Optional screen selection provider consulted before falling back to the display under the mouse cursor.
    public var preferredScreenProvider: (() -> NSScreen?)?
    /// Optional predicate exempting clicks on auxiliary floating panels (such as Paste Stack) from dismissing the Shelf.
    public var shouldIgnoreOutsideClick: ((_ screenPoint: NSPoint, _ localWindow: NSWindow?) -> Bool)?

    /// Current screen frame of the shelf panel (used to position auxiliary windows without overlap).
    public var panelFrame: NSRect { panel.frame }
    /// Screen currently hosting the shelf panel.
    public var panelScreen: NSScreen? { panel.screen ?? resolvedTargetScreen() }
    /// Window level assigned to the shelf panel.
    public var windowLevel: NSWindow.Level { panel.level }
    /// Current tooltip displayed on the Shelf's Paste Stack toolbar button (exposed internally for localization tests).
    var stackButtonTooltip: String? { stackButton.toolTip }
    /// Current queued entry count displayed on the Shelf's Paste Stack toolbar badge.
    var stackBadgeCountValue: Int { stackBadgeCount }
    /// Whether the Shelf's Paste Stack toolbar button currently renders the active red recording indicator.
    var isStackRecordingIndicatorActive: Bool { stackIsRecording }

    private let store: ClipJetStore
    private let pasteService: PasteService
    private let watcher: PasteboardWatcher
    private let thumbCache: ImageThumbCache
    private let externalAppTracker: ExternalAppTracker

    private let panel: ShelfPanel
    private let visualEffectView = NSVisualEffectView()
    private let outerEdgeBorder = NSView()
    private let outerEdgeHighlight = NSView()

    // Top bar chrome
    private let topBarView = NSView()
    private let searchPillContainer = NSView()
    private let searchField = NSSearchField()
    private let searchSyntaxHelpButton = ToolbarIconButton()
    private let tabScrollView = HorizontalScrollView()
    private let tabContainerView = NSView()
    private var tabButtons: [PillButton] = []
    private let addPinboardButton = PillButton()
    private let countBadgeView = NSView()
    private let countLabel = NSTextField(labelWithString: "0")
    private let stackButton = ToolbarIconButton()
    private let settingsButton = ToolbarIconButton()
    private let quitButton = ToolbarIconButton()
    private let topDivider = NSView()

    // Filter chip row
    private let filterRowView = NSView()
    private let typeChipScrollView = HorizontalScrollView()
    private let typeChipContainerView = NSView()
    private var typeChipButtons: [ClipboardItemType?: PillButton] = [:]
    private let filterSeparator = NSView()
    private let datePopup = FilterPopUpButton(frame: .zero, pullsDown: false)
    private let appPopup = FilterPopUpButton(frame: .zero, pullsDown: false)
    private let jumpToHistoryButton = NSButton(title: "", target: nil, action: nil)
    private let resetFiltersButton = NSButton(title: "", target: nil, action: nil)
    private let filterDivider = NSView()

    // Inline Accessibility guidance banner shown while direct paste lacks permission
    private let accessibilityBannerView = NSView()
    private let accessibilityBannerIcon = NSImageView()
    private let accessibilityBannerLabel = NSTextField(labelWithString: "")
    private let accessibilityGrantButton = NSButton(title: "", target: nil, action: nil)
    private let accessibilityDismissButton = NSButton(title: "", target: nil, action: nil)
    private let accessibilityBannerDivider = NSView()
    private var isAccessibilityBannerVisible: Bool = false
    private var accessibilityBannerDismissed: Bool = false
    private var lastKnownAccessibilityTrusted: Bool?
    private static let accessibilityBannerHeight: CGFloat = 28

    // Virtualized card strip + empty state
    private let stripScrollView = HorizontalScrollView()
    private let stripView = VirtualizedCardStripView()
    private let emptyStateView = NSView()
    private let emptyIconView = NSImageView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptySubtitleLabel = NSTextField(labelWithString: "")

    // Bottom hint bar
    private let statusBarView = NSView()
    private let statusDivider = NSView()
    private let hintLabel = NSTextField(labelWithString: "")
    private let selectionSummaryLabel = NSTextField(labelWithString: "")

    // Floating toast HUD (supports brief info messages and interactive 5-second Undo actions)
    private let toastView = NSView()
    private let toastLabel = NSTextField(labelWithString: "")
    private let toastActionButton = FirstMouseToastButton(title: "", target: nil, action: nil)
    nonisolated(unsafe) private var toastDismissWorkItem: DispatchWorkItem?
    private var toastActionHandler: (() -> Void)?
    private var isShowingUndoToast: Bool = false
    private var toastGeneration: UInt64 = 0

    // Soft-delete undo buffer (5-second delayed physical deletion; persists across shelf hide/show until commit)
    private var pendingDeletionIDs: Set<Int64> = []
    private var pendingDeletionOrderedIDs: [Int64] = []
    private var pendingDeletedItems: [Int64: ClipboardItem] = [:]
    private var pendingDeletionDeadline: Date?
    nonisolated(unsafe) private var pendingDeletionCommitWorkItem: DispatchWorkItem?
    private static let undoDeletionWindow: TimeInterval = 5.0

    // Search debounce timer (50ms) to avoid synchronous store queries on every rapid keystroke
    nonisolated(unsafe) private var searchDebounceWorkItem: DispatchWorkItem?
    private static let searchDebounceDelay: TimeInterval = 0.05

    /// Minimal pinboard visual identity tracked per card to detect name/color changes without full rebuilds.
    private struct PinboardVisualKey: Equatable {
        let id: Int64
        let name: String
        let color: PinboardColor
    }

    /// Snapshot of all visual inputs rendered into a mounted `CardView` for zero-flicker incremental reuse.
    private struct CardRenderSnapshot: Equatable {
        let item: ClipboardItem
        let matchedPinboards: [PinboardVisualKey]
        let activePinboardID: Int64?
        let renderEpoch: UInt64
    }

    private var renderedCardSnapshots: [ObjectIdentifier: CardRenderSnapshot] = [:]
    private var cardRenderEpoch: UInt64 = 0

    // Popovers and transient menus
    private var activePopover: NSPopover?

    // Event monitors (installed while shelf is visible; cleaned up strictly in hide() and deinit)
    nonisolated(unsafe) private var localKeyMonitor: Any?
    nonisolated(unsafe) private var globalMouseMonitor: Any?
    nonisolated(unsafe) private var localMouseMonitor: Any?
    nonisolated(unsafe) private var boundsObserver: NSObjectProtocol?
    nonisolated(unsafe) private var menuBeginObserver: NSObjectProtocol?
    nonisolated(unsafe) private var menuEndObserver: NSObjectProtocol?
    nonisolated(unsafe) private var screenParamsObserver: NSObjectProtocol?
    private var activeMenuDepth: Int = 0

    // Runtime state
    private var settings: AppSettings
    private var isPanelShown: Bool = false
    private var isUpdatingLayout: Bool = false
    private var items: [ClipboardItem] = []
    private var pinboards: [Pinboard] = []
    private var appFacets: [SourceAppFacet] = []
    private var lastTabSignature: (pinboards: [Pinboard], isChinese: Bool)?
    private var lastAppFacetsSignature: (facets: [SourceAppFacet], isChinese: Bool)?
    private var filterPopupsStartX: CGFloat = 0
    private var filterPopupsMaxX: CGFloat = 0
    private var scope: ShelfScope = .history
    private var activeTypes: Set<ClipboardItemType> = []
    private var activeDateRange: DateRangeFilter = .all
    private var activeSourceBundleID: String?
    private var activeIndex: Int = 0
    private var selectionAnchorIndex: Int = 0
    private var selectedIDs: Set<Int64> = []
    private var animationGeneration: UInt64 = 0
    private var lastHiddenAt: Date?
    private var nextPageOffset: Int = 0
    private var hasMorePages: Bool = false
    private var isLoadingNextPage: Bool = false
    private var contextWindowAnchorID: Int64?
    private var isInContextWindowMode: Bool { contextWindowAnchorID != nil }
    private var isCardDragActive: Bool = false
    private var stackBadgeCount: Int = 0
    private var stackIsRecording: Bool = false

    private static let slideAnimationKey = "clipjet.shelf.slide"
    private static let idleScopeResetInterval: TimeInterval = 60.0
    private static let initialPageSize: Int = 500
    private static let paginationStepSize: Int = 200

    /// True while the floating shelf drawer is visible on screen.
    public var isVisible: Bool {
        isPanelShown && panel.isVisible
    }

    /// Creates a shelf controller wired to ClipJet's persistent store, paste service, watcher, thumbnail cache, and external app tracker.
    /// - Parameters:
    ///   - store: Central SQLite + blob store.
    ///   - pasteService: Service writing payloads and synthesizing `⌘V`.
    ///   - watcher: Pasteboard watcher notified of ClipJet-initiated writes.
    ///   - thumbCache: Shared thumbnail image cache.
    ///   - externalAppTracker: Shared tracker resolving the target external application for pasting.
    public init(
        store: ClipJetStore,
        pasteService: PasteService,
        watcher: PasteboardWatcher,
        thumbCache: ImageThumbCache,
        externalAppTracker: ExternalAppTracker? = nil
    ) {
        self.store = store
        self.pasteService = pasteService
        self.watcher = watcher
        self.thumbCache = thumbCache
        self.externalAppTracker = externalAppTracker ?? ExternalAppTracker()
        self.settings = store.settings()

        let initialDims = Theme.cardDimensions(for: self.settings.cardSize)
        self.panel = ShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1_000, height: initialDims.panelHeight),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )

        super.init()
        configurePanel()
        buildUI()
        applySettings(self.settings)
        reloadData(preserveSelection: false)
    }

    deinit {
        toastDismissWorkItem?.cancel()
        searchDebounceWorkItem?.cancel()
        pendingDeletionCommitWorkItem?.cancel()
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let observer = boundsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = menuBeginObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = menuEndObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = screenParamsObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Public Controls

    /// Toggles shelf visibility using the current edge, animation, and card size settings.
    public func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    /// Displays the shelf anchored to the preferred screen (via `preferredScreenProvider` or the screen under the mouse),
    /// auto-resetting stale non-history tabs or context-window mode after 60 seconds idle, and animating via GPU layer compositing.
    public func show() {
        externalAppTracker.recordFrontmostIfExternal()

        // Return to default History after >60s idle when left on another tab or in history context mode.
        if let hiddenAt = lastHiddenAt,
           Date().timeIntervalSince(hiddenAt) > Self.idleScopeResetInterval {
            if scope != .history || isInContextWindowMode {
                scope = .history
                clearContextWindowMode()
            }
        }

        settings = store.settings()
        cancelPendingSearchDebounce()
        // Bump render epoch once per shelf presentation so relative timestamps refresh cleanly.
        cardRenderEpoch &+= 1
        refreshAccessibilityBannerState()
        applyAppearanceToChrome(rebuildTabs: false)

        guard let targetScreen = resolvedTargetScreen() else { return }
        let targetFrame = visiblePanelFrame(on: targetScreen)

        animationGeneration &+= 1
        let gen = animationGeneration

        isPanelShown = true
        installEventMonitorsIfNeeded()

        // Stage 1: Place panel directly at final bounds (zero per-frame setFrame blur thrashing) and lay out chrome.
        visualEffectView.layer?.removeAnimation(forKey: Self.slideAnimationKey)
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: false)
        }
        layoutShelfContent(updateStrip: false)

        // Stage 2: Bind visible cards — reset to newest item in normal browsing, or preserve centered anchor in active context mode.
        if isInContextWindowMode {
            reloadDataInternal(preserveSelection: true, resetScrollToLeading: false)
        } else {
            reloadDataInternal(preserveSelection: false, resetScrollToLeading: true)
            activeIndex = 0
            selectionAnchorIndex = 0
            selectedIDs = items.first.map { [$0.id] } ?? []
            stripView.scrollToLeadingEdge()
        }

        // Stage 3: Present immediately or with a lightweight 0.12s GPU-composited alpha + micro-translation entrance.
        if settings.instantShowNoAnimation {
            panel.alphaValue = 1.0
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(stripView)
            updateSearchPillFocusState()
        } else {
            panel.alphaValue = 0.0
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(stripView)
            updateSearchPillFocusState()

            let startOffsetY: CGFloat = settings.shelfEdge == .bottom ? -14.0 : 14.0
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = startOffsetY
            slide.toValue = 0.0
            slide.duration = 0.12
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            visualEffectView.layer?.add(slide, forKey: Self.slideAnimationKey)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.animationGeneration == gen, self.isPanelShown else { return }
                    self.panel.alphaValue = 1.0
                }
            }
        }

        // If soft-deleted items are still within their 5-second undo window, restore the interactive Undo toast.
        if !pendingDeletionIDs.isEmpty,
           let deadline = pendingDeletionDeadline {
            let remaining = deadline.timeIntervalSinceNow
            if remaining > 0.2 {
                showUndoDeletionToast(remainingDuration: remaining)
            }
        }
    }

    /// Hides the shelf gracefully, closes active popovers, and removes active keyboard and outside-click monitors.
    /// Keeps any active 5-second soft-delete commit timer running so pending deletions flush silently on expiry
    /// or remain undoable if the user reopens the shelf before the timer elapses.
    /// - Parameter immediate: When `true`, orders the panel out synchronously with zero delay (required before direct paste).
    public func hide(immediate: Bool = false) {
        guard isPanelShown || panel.isVisible else { return }
        // Mark hidden before closing popovers so `popoverDidClose` does not restore focus to the dismissing shelf.
        isPanelShown = false
        lastHiddenAt = Date()
        setDropTargetsHighlighted(false)
        cancelPendingSearchDebounce()
        dismissToastImmediately()
        removeEventMonitors()
        activePopover?.close()
        activePopover = nil

        animationGeneration &+= 1
        let gen = animationGeneration

        if immediate || settings.instantShowNoAnimation {
            visualEffectView.layer?.removeAnimation(forKey: Self.slideAnimationKey)
            panel.orderOut(nil)
            panel.alphaValue = 1.0
            return
        }

        let endOffsetY: CGFloat = settings.shelfEdge == .bottom ? -10.0 : 10.0
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = 0.0
        slide.toValue = endOffsetY
        slide.duration = 0.10
        slide.timingFunction = CAMediaTimingFunction(name: .easeIn)
        slide.fillMode = .forwards
        slide.isRemovedOnCompletion = false
        visualEffectView.layer?.add(slide, forKey: Self.slideAnimationKey)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.10
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.animationGeneration == gen, !self.isPanelShown else { return }
                self.panel.orderOut(nil)
                self.visualEffectView.layer?.removeAnimation(forKey: Self.slideAnimationKey)
                self.panel.alphaValue = 1.0
            }
        }
    }

    /// Updates the Paste Stack toolbar button badge count and live recording indicator.
    /// - Parameters:
    ///   - count: Number of items currently queued in the Paste Stack (`<= 0` hides the numeric badge).
    ///   - isRecording: Whether automatic Paste Stack capture/recording mode is active (prioritizes the red recording dot).
    public func updateStackBadge(count: Int, isRecording: Bool) {
        stackBadgeCount = max(0, count)
        stackIsRecording = isRecording
        stackButton.setBadge(count: stackBadgeCount, isRecording: stackIsRecording)
        if stackIsRecording {
            stackButton.baseTintColor = .systemRed.withAlphaComponent(0.92)
            stackButton.hoverTintColor = .systemRed
        } else {
            stackButton.baseTintColor = .secondaryLabelColor
            stackButton.hoverTintColor = .labelColor
        }
        updateStackButtonTooltip()
    }

    /// Restores key focus to the shelf card strip after an auxiliary Quick Look preview closes,
    /// doing nothing if the shelf is no longer visible.
    public func restoreKeyFocusAfterPreview() {
        guard isVisible else { return }
        panel.makeKey()
        panel.makeFirstResponder(stripView)
        updateSearchPillFocusState()
    }

    /// Moves the shelf's active card selection by `delta` steps, scrolls it into view (loading the next page
    /// when approaching the trailing edge), and returns the newly selected item for synchronized preview stepping.
    /// - Parameter delta: Signed card step offset (e.g. `-1` for previous, `+1` for next).
    /// - Returns: The newly focused `ClipboardItem`, or `nil` when the shelf has no items.
    public func stepSelectionForPreview(delta: Int) -> ClipboardItem? {
        flushPendingSearchIfNeeded()
        guard !items.isEmpty else { return nil }
        if delta > 0, !isInContextWindowMode, hasMorePages, activeIndex + delta >= items.count - 2 {
            loadNextPage()
        }
        let targetIndex = min(max(activeIndex + delta, 0), items.count - 1)
        moveSelection(to: targetIndex, extending: false)
        return items.indices.contains(activeIndex) ? items[activeIndex] : nil
    }

    /// Dismisses any active preview and shelf panel, resets transient filters, and pastes `item` directly into
    /// the previously active application.
    /// - Parameters:
    ///   - item: Clipboard item selected inside Quick Look preview.
    ///   - plainTextOnly: When `true`, strips rich formatting and pastes plain text only.
    public func pasteItemFromPreview(_ item: ClipboardItem, plainTextOnly: Bool) {
        onRequestCloseQuickLook?()
        let targetApp = externalAppTracker.resolveTargetApp()
        let directPaste = settings.directPasteEnabled
        let playSound = settings.soundEffectsEnabled
        hide(immediate: true)
        resetTransientFiltersAfterPaste()

        guard let payload = store.materialize(itemID: item.id) else { return }
        pasteService.paste(
            payload,
            plainTextOnly: plainTextOnly,
            directPaste: directPaste,
            targetApp: targetApp,
            playSound: playSound,
            completion: { [weak self] outcome in
                Task { @MainActor in
                    self?.reportPasteOutcome(outcome, plainText: plainTextOnly)
                }
            }
        )
    }

    /// Immediately commits any soft-deleted cards awaiting the 5-second undo window to persistent storage.
    /// Safe to invoke before application shutdown (`StatusBarController.shutdown()`) or history clearing;
    /// performs a no-op when no deletions are pending.
    public func flushPendingDeletions() {
        pendingDeletionCommitWorkItem?.cancel()
        pendingDeletionCommitWorkItem = nil
        pendingDeletionDeadline = nil

        guard !pendingDeletionOrderedIDs.isEmpty else {
            pendingDeletionIDs.removeAll()
            pendingDeletedItems.removeAll()
            return
        }

        let idsToDelete = pendingDeletionOrderedIDs
        pendingDeletionIDs.removeAll()
        pendingDeletionOrderedIDs.removeAll()
        pendingDeletedItems.removeAll()

        if isShowingUndoToast {
            dismissToastImmediately()
        }

        do {
            try store.deleteItems(ids: idsToDelete)
            let latestSettings = store.settings()
            updateStackBadge(
                count: store.stackEntries().count,
                isRecording: latestSettings.stackCaptureEnabled && !latestSettings.capturePaused
            )
        } catch {
            // Re-sync visible shelf state if physical deletion failed so items do not remain ghost-hidden.
            if isVisible {
                reloadDataInternal(preserveSelection: true, resetScrollToLeading: false)
            }
            showToast(L10n.text("Delete failed: \(error.localizedDescription)", zh: "删除失败：\(error.localizedDescription)"))
        }
    }

    /// Re-queries pinboards, cached source-app facets, and matching items, optionally keeping current selection.
    /// - Parameter preserveSelection: When `true`, attempts to keep the previously selected item IDs.
    public func reloadData(preserveSelection: Bool = false) {
        // Avoid rebuilding hidden cards/tabs on background clipboard captures; `show()` always loads fresh data.
        guard isPanelShown || panel.isVisible else { return }
        reloadDataInternal(preserveSelection: preserveSelection, resetScrollToLeading: !preserveSelection)
    }

    /// Performs the hot-path shelf query using zero-disk-I/O cached source-app facets and reconciles mounted cards incrementally.
    /// - Parameters:
    ///   - preserveSelection: When `true`, preserves existing selected item IDs if still present.
    ///   - resetScrollToLeading: When `true`, resets horizontal scroll origin to `x = 0` before mounting cards.
    ///   - preferredActiveIndex: Optional target index to focus directly after reload (used after soft deletion).
    private func reloadDataInternal(
        preserveSelection: Bool,
        resetScrollToLeading: Bool,
        preferredActiveIndex: Int? = nil
    ) {
        cancelPendingSearchDebounce()

        let previousSelected = preserveSelection ? selectedIDs : []
        let previousActiveID = preserveSelection && items.indices.contains(activeIndex) ? items[activeIndex].id : nil

        var fetchedPinboards = store.pinboards()
        if !pendingDeletedItems.isEmpty {
            // Reflect soft-deleted items in top pinboard count badges immediately without mutating SQLite yet.
            var deltaByPinboard: [Int64: Int] = [:]
            for deletedItem in pendingDeletedItems.values {
                for pid in deletedItem.pinboardIDs {
                    deltaByPinboard[pid, default: 0] += 1
                }
            }
            if !deltaByPinboard.isEmpty {
                for idx in fetchedPinboards.indices {
                    if let delta = deltaByPinboard[fetchedPinboards[idx].id] {
                        fetchedPinboards[idx].itemCount = max(0, fetchedPinboards[idx].itemCount - delta)
                    }
                }
            }
        }
        pinboards = fetchedPinboards
        appFacets = store.distinctSourceApps(limit: 25)

        // Fall back to History if the active pinboard was deleted externally.
        if case .pinboard(let id) = scope, !pinboards.contains(where: { $0.id == id }) {
            scope = .history
        }

        syncPinboardTabs()
        syncAppPopup()

        // Stage 1: Fetch items either from the active history context window or from paginated search queries.
        var contextFallbackSelectedIndex: Int?
        var fetchedItems: [ClipboardItem] = []

        if let anchorID = contextWindowAnchorID {
            if let context = store.contextWindow(around: anchorID, radius: 50) {
                fetchedItems = context.items
                if !pendingDeletionIDs.isEmpty {
                    fetchedItems.removeAll { pendingDeletionIDs.contains($0.id) }
                }
                hasMorePages = false
                nextPageOffset = fetchedItems.count
                if let idx = fetchedItems.firstIndex(where: { $0.id == anchorID }) {
                    contextFallbackSelectedIndex = idx
                } else if !fetchedItems.isEmpty {
                    contextFallbackSelectedIndex = min(max(context.selectedIndex, 0), fetchedItems.count - 1)
                }
            } else {
                clearContextWindowMode()
            }
        }

        if !isInContextWindowMode {
            let pageLimit = preserveSelection ? max(Self.initialPageSize, nextPageOffset) : Self.initialPageSize
            let query = buildSearchQuery(limit: pageLimit + 1, offset: 0)
            let rawFetched = store.search(query)
            hasMorePages = rawFetched.count > pageLimit
            let pageSlice = hasMorePages ? Array(rawFetched.prefix(pageLimit)) : rawFetched
            nextPageOffset = pageSlice.count
            fetchedItems = pageSlice
            if !pendingDeletionIDs.isEmpty {
                fetchedItems.removeAll { pendingDeletionIDs.contains($0.id) }
            }
        }
        items = fetchedItems

        if let preferredActiveIndex, !items.isEmpty {
            let clamped = min(max(preferredActiveIndex, 0), items.count - 1)
            activeIndex = clamped
            selectionAnchorIndex = clamped
            selectedIDs = [items[clamped].id]
        } else if preserveSelection, !previousSelected.isEmpty {
            let validIDs = Set(items.map(\.id))
            selectedIDs = previousSelected.intersection(validIDs)
            if let prevID = previousActiveID, let idx = items.firstIndex(where: { $0.id == prevID }) {
                activeIndex = idx
                selectionAnchorIndex = idx
            } else if let firstID = selectedIDs.first, let idx = items.firstIndex(where: { $0.id == firstID }) {
                activeIndex = idx
                selectionAnchorIndex = idx
            } else if let fallbackIdx = contextFallbackSelectedIndex, items.indices.contains(fallbackIdx) {
                activeIndex = fallbackIdx
                selectionAnchorIndex = fallbackIdx
                selectedIDs = [items[fallbackIdx].id]
            } else {
                resetSelectionToFirst()
            }
        } else if let fallbackIdx = contextFallbackSelectedIndex, items.indices.contains(fallbackIdx) {
            activeIndex = fallbackIdx
            selectionAnchorIndex = fallbackIdx
            selectedIDs = [items[fallbackIdx].id]
        } else {
            resetSelectionToFirst()
        }

        updateFilterChrome()
        updateCountBadge()
        updateEmptyState()
        updateSelectionSummary()

        // Suppress bounds-change observer churn while reconciling strip geometry and scroll origin atomically.
        let wasUpdating = isUpdatingLayout
        isUpdatingLayout = true
        defer { isUpdatingLayout = wasUpdating }

        if resetScrollToLeading {
            stripView.scrollToLeadingEdge()
        }

        let dims = Theme.cardDimensions(for: settings.cardSize)
        stripView.updateLayout(
            itemCount: items.count,
            cardWidth: dims.width,
            cardHeight: dims.height,
            stripHeight: max(120, stripScrollView.bounds.height),
            mode: .reconcileItems
        )
        if !items.isEmpty && !resetScrollToLeading {
            let previousOriginX = stripScrollView.contentView.bounds.origin.x
            if isInContextWindowMode && !preserveSelection {
                scrollItemCenteredIntoView(at: activeIndex)
            } else {
                stripView.scrollItemIntoView(at: activeIndex, animated: false)
            }
            if stripScrollView.contentView.bounds.origin.x != previousOriginX {
                stripView.reloadVisibleCards(in: stripScrollView.contentView.bounds, forceReconfigure: false)
            }
        }
    }

    /// Loads the next paginated slice when horizontal scrolling approaches within two cards of the trailing edge.
    private func maybeLoadNextPageForCurrentViewport() {
        guard !isInContextWindowMode, hasMorePages, !isLoadingNextPage, !items.isEmpty else { return }
        let visibleRect = stripScrollView.contentView.bounds
        let contentWidth = stripView.bounds.width
        let dims = Theme.cardDimensions(for: settings.cardSize)
        let threshold = (dims.width + Theme.cardSpacing) * 2.0
        guard contentWidth - visibleRect.maxX <= threshold else { return }
        loadNextPage()
    }

    /// Incrementally appends the next 200 matching items to the strip without resetting scroll position or reloading earlier cards.
    private func loadNextPage() {
        guard !isInContextWindowMode, hasMorePages, !isLoadingNextPage else { return }
        isLoadingNextPage = true
        defer { isLoadingNextPage = false }

        let step = Self.paginationStepSize
        let query = buildSearchQuery(limit: step + 1, offset: nextPageOffset)
        let rawFetched = store.search(query)
        let moreAvailable = rawFetched.count > step
        let pageSlice = moreAvailable ? Array(rawFetched.prefix(step)) : rawFetched
        hasMorePages = moreAvailable
        nextPageOffset += pageSlice.count

        var existingIDs = Set(items.map(\.id))
        var appended: [ClipboardItem] = []
        appended.reserveCapacity(pageSlice.count)
        for candidate in pageSlice {
            if !pendingDeletionIDs.contains(candidate.id) && existingIDs.insert(candidate.id).inserted {
                appended.append(candidate)
            }
        }

        guard !appended.isEmpty else {
            updateCountBadge()
            return
        }

        items.append(contentsOf: appended)
        updateCountBadge()

        let wasUpdating = isUpdatingLayout
        isUpdatingLayout = true
        defer { isUpdatingLayout = wasUpdating }

        let dims = Theme.cardDimensions(for: settings.cardSize)
        stripView.updateLayout(
            itemCount: items.count,
            cardWidth: dims.width,
            cardHeight: dims.height,
            stripHeight: max(120, stripScrollView.bounds.height),
            mode: .preserveLayout
        )
    }

    /// Exits history context window mode so subsequent reloads query the latest standard history stream.
    private func clearContextWindowMode() {
        contextWindowAnchorID = nil
    }

    /// Updates appearance mode, language, shelf edge, card size, and animation behavior immediately.
    /// - Parameter settings: Latest user preferences snapshot.
    public func applySettings(_ settings: AppSettings) {
        self.settings = settings
        lastTabSignature = nil
        lastAppFacetsSignature = nil
        cardRenderEpoch &+= 1
        refreshAccessibilityBannerState()
        applyAppearanceToChrome(rebuildTabs: false)
        applyLocalization()
        let dims = Theme.cardDimensions(for: settings.cardSize)
        let extraBannerH: CGFloat = isAccessibilityBannerVisible ? (Self.accessibilityBannerHeight + 1) : 0

        if isVisible, let screen = resolvedTargetScreen() ?? panel.screen ?? NSScreen.main {
            let target = visiblePanelFrame(on: screen)
            if panel.frame != target {
                panel.setFrame(target, display: true)
            }
        } else {
            var frame = panel.frame
            let targetHeight = dims.panelHeight + extraBannerH
            if frame.size.height != targetHeight {
                frame.size.height = targetHeight
                panel.setFrame(frame, display: false)
            }
        }

        updateStackBadge(
            count: store.stackEntries().count,
            isRecording: settings.stackCaptureEnabled && !settings.capturePaused
        )
        syncPinboardTabs(forceRebuild: true)
        syncAppPopup(forceRebuild: true)
        updateEmptyState()
        updateSelectionSummary()
        layoutShelfContent(updateStrip: false)

        if isPanelShown || panel.isVisible {
            // Reconcile mounted cards in place under the bumped `cardRenderEpoch` so they adopt the new palette/locale/size.
            stripView.updateLayout(
                itemCount: items.count,
                cardWidth: dims.width,
                cardHeight: dims.height,
                stripHeight: max(120, stripScrollView.bounds.height),
                mode: .reconcileItems
            )
            stripView.refreshVisibleAppearances()

            if isShowingUndoToast, !pendingDeletionIDs.isEmpty,
               let deadline = pendingDeletionDeadline, deadline.timeIntervalSinceNow > 0.2 {
                showUndoDeletionToast(remainingDuration: deadline.timeIntervalSinceNow)
            }
        }
    }

    private func applyLocalization() {
        searchField.placeholderString = L10n.text(
            "Search history… (type:code app:Safari date:today)",
            zh: "搜索历史…（支持 type:code app:Safari date:today）"
        )
        searchSyntaxHelpButton.toolTip = L10n.text("Search filter syntax", zh: "搜索过滤语法速查")
        addPinboardButton.toolTip = L10n.text("New Pinboard (or drop cards here)", zh: "新建分类（可拖入卡片）")
        updateStackButtonTooltip()
        settingsButton.toolTip = L10n.text("Settings", zh: "设置")
        quitButton.toolTip = L10n.text("Quit ClipJet (⌘Q)", zh: "退出 ClipJet (⌘Q)")
        updateJumpToHistoryButtonTitle()
        resetFiltersButton.title = L10n.text("Reset Filters", zh: "重置筛选")
        accessibilityBannerLabel.stringValue = L10n.text(
            "Direct paste needs Accessibility permission — items currently copy to clipboard only.",
            zh: "直接粘贴需要辅助功能权限 — 当前仅复制到剪贴板。"
        )
        accessibilityGrantButton.title = L10n.text("Grant Access", zh: "前往授权")
        accessibilityDismissButton.toolTip = L10n.text("Dismiss for this session", zh: "本次会话不再提示")
        refreshShortcutHintText()

        typeChipButtons[nil]?.applyTitle(L10n.text("All", zh: "全部"), foreground: .labelColor)
        for type in ClipboardItemType.allCases {
            typeChipButtons[type]?.applyTitle(L10n.label(for: type, short: true), foreground: .labelColor)
        }

        let selectedDate = datePopup.indexOfSelectedItem
        datePopup.removeAllItems()
        for range in DateRangeFilter.allCases {
            datePopup.addItem(withTitle: L10n.label(for: range))
        }
        if DateRangeFilter.allCases.indices.contains(selectedDate) {
            datePopup.selectItem(at: selectedDate)
        } else {
            datePopup.selectItem(at: 0)
        }
    }

    /// Builds a compact, high-contrast attributed keyboard cheat sheet for the bottom status bar.
    private func refreshShortcutHintText() {
        let pairs: [(key: String, label: String)] = [
            ("↩", L10n.text("Paste", zh: "粘贴")),
            ("⇧↩", L10n.text("Plain", zh: "纯文本")),
            ("↓", L10n.text("Select", zh: "选卡")),
            ("⌘1–9", L10n.text("Quick", zh: "快贴")),
            ("Space", L10n.text("Preview", zh: "预览")),
            ("⌘P", L10n.text("Pin", zh: "固定")),
            ("⌘⇧S", L10n.text("Stack", zh: "入队")),
            ("⌘[]", L10n.text("Tab", zh: "切标签")),
            ("Esc", L10n.text("Close", zh: "关闭")),
            ("⌘Q", L10n.text("Quit", zh: "退出"))
        ]

        let keyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.78)
        ]
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let sepAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor
        ]

        let result = NSMutableAttributedString()
        for (idx, pair) in pairs.enumerated() {
            if idx > 0 {
                result.append(NSAttributedString(string: "  ·  ", attributes: sepAttrs))
            }
            result.append(NSAttributedString(string: pair.key, attributes: keyAttrs))
            result.append(NSAttributedString(string: " \(pair.label)", attributes: labelAttrs))
        }
        hintLabel.attributedStringValue = result
    }

    /// Displays a transient rounded HUD pill inside the shelf, or forwards to `onToast` when hidden.
    /// - Parameter message: Concise feedback message.
    public func showToast(_ message: String) {
        guard isVisible else {
            onToast?(message)
            return
        }
        presentShelfToast(message: message, actionTitle: nil, duration: 1.6, isUndoToast: false, onAction: nil)
    }

    /// Formats the undo-deletion toast message, explicitly calling out items that will also be removed from Paste Stack.
    /// - Parameters:
    ///   - deletedCount: Total number of clipboard items staged for deletion.
    ///   - affectedStackItemCount: Count of those items currently queued in `paste_stack`.
    /// - Returns: Localized toast message shown inside the shelf.
    static func formatDeletionToastMessage(deletedCount: Int, affectedStackItemCount: Int) -> String {
        if affectedStackItemCount > 0 {
            if deletedCount == 1 {
                return L10n.text(
                    "Deleted (also removed from Paste Stack)",
                    zh: "已删除（将同步移出粘贴队列）"
                )
            }
            return L10n.text(
                "Deleted \(deletedCount) items (\(affectedStackItemCount) removed from Paste Stack)",
                zh: "已删除 \(deletedCount) 项（含 \(affectedStackItemCount) 项同步移出粘贴队列）"
            )
        }
        return deletedCount == 1
            ? L10n.text("Deleted", zh: "已删除")
            : L10n.text("Deleted \(deletedCount) items", zh: "已删除 \(deletedCount) 项")
    }

    /// Presents an interactive Undo toast inside the shelf for the active 5-second soft-delete batch.
    /// - Parameter remainingDuration: Remaining seconds before pending deletions commit physically.
    private func showUndoDeletionToast(remainingDuration: TimeInterval) {
        guard isVisible, !pendingDeletionOrderedIDs.isEmpty else { return }
        let count = pendingDeletionOrderedIDs.count
        let stackedItemIDs = Set(store.stackEntries().map(\.itemID))
        let affectedStackCount = pendingDeletionOrderedIDs.filter { stackedItemIDs.contains($0) }.count
        let message = Self.formatDeletionToastMessage(
            deletedCount: count,
            affectedStackItemCount: affectedStackCount
        )
        let undoTitle = L10n.text("Undo (⌘Z)", zh: "撤销 (⌘Z)")
        presentShelfToast(
            message: message,
            actionTitle: undoTitle,
            duration: max(0.3, remainingDuration),
            isUndoToast: true,
            onAction: { [weak self] in
                self?.undoPendingDeletions()
            }
        )
    }

    /// Displays either a plain or interactive rounded HUD pill inside the shelf with generation-guarded auto-dismissal.
    private func presentShelfToast(
        message: String,
        actionTitle: String?,
        duration: TimeInterval,
        isUndoToast: Bool,
        onAction: (() -> Void)?
    ) {
        toastDismissWorkItem?.cancel()
        toastDismissWorkItem = nil
        toastGeneration &+= 1
        let expectedGen = toastGeneration

        isShowingUndoToast = isUndoToast
        toastLabel.stringValue = message

        if let actionTitle, !actionTitle.isEmpty, let onAction {
            toastActionHandler = onAction
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            toastActionButton.attributedTitle = NSAttributedString(string: actionTitle, attributes: attrs)
            toastActionButton.isHidden = false
        } else {
            toastActionHandler = nil
            toastActionButton.attributedTitle = NSAttributedString()
            toastActionButton.isHidden = true
        }

        layoutToast()

        toastView.isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            toastView.animator().alphaValue = 1.0
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.toastGeneration == expectedGen else { return }
            let wasPlainInfo = !self.isShowingUndoToast
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                self.toastView.animator().alphaValue = 0.0
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.toastGeneration == expectedGen else { return }
                    self.toastView.isHidden = true
                    self.toastActionHandler = nil
                    self.isShowingUndoToast = false

                    // Restore the interactive Undo toast if a brief info message interrupted an active undo window.
                    if wasPlainInfo,
                       self.isVisible,
                       !self.pendingDeletionIDs.isEmpty,
                       let deadline = self.pendingDeletionDeadline,
                       deadline.timeIntervalSinceNow > 0.25 {
                        self.showUndoDeletionToast(remainingDuration: deadline.timeIntervalSinceNow)
                    }
                }
            }
        }
        toastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Immediately hides the shelf toast HUD without affecting any pending soft-delete commit timer.
    private func dismissToastImmediately() {
        toastDismissWorkItem?.cancel()
        toastDismissWorkItem = nil
        toastGeneration &+= 1
        toastActionHandler = nil
        isShowingUndoToast = false
        toastView.alphaValue = 0.0
        toastView.isHidden = true
    }

    @objc private func handleToastActionClicked() {
        let action = toastActionHandler
        action?()
    }

    /// Cancels any scheduled 50ms search debounce timer without running a reload.
    private func cancelPendingSearchDebounce() {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil
    }

    /// Synchronously executes a pending debounced search so Enter or keyboard shortcuts always act on fresh results.
    private func flushPendingSearchIfNeeded() {
        guard searchDebounceWorkItem != nil else { return }
        cancelPendingSearchDebounce()
        reloadData(preserveSelection: false)
    }

    // MARK: - Panel & UI Construction

    private func configurePanel() {
        panel.level = Theme.shelfWindowLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.delegate = self

        visualEffectView.state = .active
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.wantsLayer = true
        panel.contentView = visualEffectView
    }

    private func buildUI() {
        outerEdgeBorder.wantsLayer = true
        visualEffectView.addSubview(outerEdgeBorder)

        outerEdgeHighlight.wantsLayer = true
        visualEffectView.addSubview(outerEdgeHighlight)

        // Top bar
        topBarView.wantsLayer = true
        visualEffectView.addSubview(topBarView)

        // Soft single-layer capsule container giving Power Search a crisp macOS-native floating pill aesthetic.
        searchPillContainer.wantsLayer = true
        searchPillContainer.layer?.cornerRadius = 14
        searchPillContainer.layer?.cornerCurve = .continuous
        searchPillContainer.layer?.borderWidth = 0.5
        topBarView.addSubview(searchPillContainer)

        searchField.cell = CapsuleSearchFieldCell(textCell: "")
        searchField.isEditable = true
        searchField.isSelectable = true
        searchField.placeholderString = L10n.text(
            "Search history… (type:code app:Safari date:today)",
            zh: "搜索历史…（支持 type:code app:Safari date:today）"
        )
        searchField.isBezeled = false
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 12.5, weight: .regular)
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchPillContainer.addSubview(searchField)

        searchSyntaxHelpButton.image = NSImage(
            systemSymbolName: "questionmark.circle",
            accessibilityDescription: L10n.text("Search filter syntax", zh: "搜索过滤语法速查")
        )?.withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
        searchSyntaxHelpButton.baseTintColor = .secondaryLabelColor
        searchSyntaxHelpButton.hoverTintColor = .labelColor
        searchSyntaxHelpButton.toolTip = L10n.text("Search filter syntax", zh: "搜索过滤语法速查")
        searchSyntaxHelpButton.target = self
        searchSyntaxHelpButton.action = #selector(handleSearchSyntaxHelpClicked(_:))
        searchPillContainer.addSubview(searchSyntaxHelpButton)

        tabScrollView.drawsBackground = false
        tabScrollView.hasHorizontalScroller = false
        tabScrollView.hasVerticalScroller = false
        tabScrollView.verticalScrollElasticity = .none
        tabScrollView.horizontalScrollElasticity = .automatic
        tabScrollView.borderType = .noBorder
        tabContainerView.wantsLayer = true
        tabScrollView.documentView = tabContainerView
        topBarView.addSubview(tabScrollView)

        addPinboardButton.applyCenterSymbol(
            "plus",
            pointSize: 11.5,
            weight: .semibold,
            accessibilityDescription: L10n.text("New Pinboard", zh: "新建分类")
        )
        addPinboardButton.toolTip = L10n.text("New Pinboard (or drop cards here)", zh: "新建分类（可拖入卡片）")
        addPinboardButton.dropHighlightColor = .controlAccentColor
        addPinboardButton.onAcceptItemIDsDrop = { [weak self] ids in
            guard let self else { return false }
            self.presentPinboardPopover(for: nil, relativeTo: self.addPinboardButton, assignItemIDsAfterCreate: ids)
            return true
        }
        addPinboardButton.target = self
        addPinboardButton.action = #selector(handleNewPinboardClicked(_:))

        countBadgeView.wantsLayer = true
        countBadgeView.layer?.cornerRadius = 10
        countBadgeView.layer?.cornerCurve = .continuous
        countBadgeView.layer?.borderWidth = 0.5
        topBarView.addSubview(countBadgeView)

        countLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .center
        countBadgeView.addSubview(countLabel)

        configureToolbarIcon(stackButton, symbol: "rectangle.stack", tooltip: L10n.text("Toggle Paste Stack (or drop cards here)", zh: "切换粘贴队列（可拖入卡片）"), action: #selector(handleOpenStack))
        stackButton.onAcceptItemIDsDrop = { [weak self] ids in
            guard let self else { return false }
            return self.handleDropItemsToStack(ids)
        }
        configureToolbarIcon(settingsButton, symbol: "gearshape", tooltip: L10n.text("Settings", zh: "设置"), action: #selector(handleOpenSettings))
        configureToolbarIcon(quitButton, symbol: "power", tooltip: L10n.text("Quit ClipJet (⌘Q)", zh: "退出 ClipJet (⌘Q)"), action: #selector(handleQuitApp))
        quitButton.baseTintColor = .systemRed.withAlphaComponent(0.85)
        quitButton.hoverTintColor = .systemRed
        topBarView.addSubview(stackButton)
        topBarView.addSubview(settingsButton)
        topBarView.addSubview(quitButton)

        topDivider.wantsLayer = true
        visualEffectView.addSubview(topDivider)

        // Filter row
        filterRowView.wantsLayer = true
        visualEffectView.addSubview(filterRowView)

        typeChipScrollView.drawsBackground = false
        typeChipScrollView.hasHorizontalScroller = false
        typeChipScrollView.hasVerticalScroller = false
        typeChipScrollView.verticalScrollElasticity = .none
        typeChipScrollView.horizontalScrollElasticity = .automatic
        typeChipScrollView.borderType = .noBorder
        typeChipContainerView.wantsLayer = true
        typeChipScrollView.documentView = typeChipContainerView
        filterRowView.addSubview(typeChipScrollView)

        let chipOrder: [(ClipboardItemType?, String)] = [
            (nil, L10n.text("All", zh: "全部")),
            (.text, L10n.label(for: .text, short: true)),
            (.code, L10n.label(for: .code, short: true)),
            (.link, L10n.label(for: .link, short: true)),
            (.color, L10n.label(for: .color, short: true)),
            (.image, L10n.label(for: .image, short: true)),
            (.file, L10n.label(for: .file, short: true)),
            (.richText, L10n.label(for: .richText, short: true))
        ]
        for (idx, entry) in chipOrder.enumerated() {
            let chip = PillButton()
            chip.tag = idx
            chip.dotColor = entry.0.map { Theme.color(for: $0) }
            chip.activeBackground = entry.0.map { Theme.color(for: $0) } ?? NSColor.controlAccentColor
            chip.applyTitle(entry.1, foreground: .labelColor)
            chip.font = .systemFont(ofSize: 11, weight: .medium)
            chip.target = self
            chip.action = #selector(handleTypeChipClicked(_:))
            typeChipButtons[entry.0] = chip
            typeChipContainerView.addSubview(chip)
        }

        filterSeparator.wantsLayer = true
        filterRowView.addSubview(filterSeparator)

        datePopup.controlSize = .small
        datePopup.isBordered = false
        datePopup.font = .systemFont(ofSize: 11, weight: .medium)
        for range in DateRangeFilter.allCases {
            datePopup.addItem(withTitle: L10n.label(for: range))
        }
        datePopup.target = self
        datePopup.action = #selector(handleDateRangeChanged)
        filterRowView.addSubview(datePopup)

        appPopup.controlSize = .small
        appPopup.isBordered = false
        appPopup.font = .systemFont(ofSize: 11, weight: .medium)
        appPopup.target = self
        appPopup.action = #selector(handleAppFilterChanged)
        filterRowView.addSubview(appPopup)

        jumpToHistoryButton.title = L10n.text("Jump to History", zh: "定位到历史")
        jumpToHistoryButton.bezelStyle = .recessed
        jumpToHistoryButton.controlSize = .small
        jumpToHistoryButton.font = .systemFont(ofSize: 11, weight: .medium)
        jumpToHistoryButton.target = self
        jumpToHistoryButton.action = #selector(handleJumpToHistory)
        jumpToHistoryButton.isHidden = true
        filterRowView.addSubview(jumpToHistoryButton)

        resetFiltersButton.title = L10n.text("Reset Filters", zh: "重置筛选")
        resetFiltersButton.bezelStyle = .recessed
        resetFiltersButton.controlSize = .small
        resetFiltersButton.font = .systemFont(ofSize: 11, weight: .medium)
        resetFiltersButton.target = self
        resetFiltersButton.action = #selector(handleResetFilters)
        resetFiltersButton.isHidden = true
        filterRowView.addSubview(resetFiltersButton)

        filterDivider.wantsLayer = true
        visualEffectView.addSubview(filterDivider)

        // Inline Accessibility permission guidance banner
        accessibilityBannerView.wantsLayer = true
        accessibilityBannerView.isHidden = true
        visualEffectView.addSubview(accessibilityBannerView)

        accessibilityBannerIcon.image = NSImage(
            systemSymbolName: "exclamationmark.triangle.fill",
            accessibilityDescription: "Accessibility Required"
        )?.withSymbolConfiguration(.init(pointSize: 11.5, weight: .semibold))
        accessibilityBannerIcon.contentTintColor = .systemOrange
        accessibilityBannerView.addSubview(accessibilityBannerIcon)

        accessibilityBannerLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        accessibilityBannerLabel.textColor = .labelColor
        accessibilityBannerLabel.lineBreakMode = .byTruncatingTail
        accessibilityBannerLabel.maximumNumberOfLines = 1
        accessibilityBannerView.addSubview(accessibilityBannerLabel)

        accessibilityGrantButton.bezelStyle = .rounded
        accessibilityGrantButton.controlSize = .small
        accessibilityGrantButton.font = .systemFont(ofSize: 11, weight: .semibold)
        accessibilityGrantButton.target = self
        accessibilityGrantButton.action = #selector(handleGrantAccessibilityClicked)
        accessibilityBannerView.addSubview(accessibilityGrantButton)

        accessibilityDismissButton.isBordered = false
        accessibilityDismissButton.image = NSImage(
            systemSymbolName: "xmark",
            accessibilityDescription: "Dismiss"
        )?.withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
        accessibilityDismissButton.contentTintColor = .secondaryLabelColor
        accessibilityDismissButton.target = self
        accessibilityDismissButton.action = #selector(handleDismissAccessibilityBanner)
        accessibilityBannerView.addSubview(accessibilityDismissButton)

        accessibilityBannerDivider.wantsLayer = true
        accessibilityBannerDivider.isHidden = true
        visualEffectView.addSubview(accessibilityBannerDivider)

        // Horizontal card strip
        stripScrollView.drawsBackground = false
        stripScrollView.hasHorizontalScroller = true
        stripScrollView.hasVerticalScroller = false
        stripScrollView.verticalScrollElasticity = .none
        stripScrollView.horizontalScrollElasticity = .automatic
        stripScrollView.autohidesScrollers = true
        stripScrollView.scrollerStyle = .overlay
        stripScrollView.borderType = .noBorder
        stripScrollView.contentView.postsBoundsChangedNotifications = true
        stripScrollView.documentView = stripView
        visualEffectView.addSubview(stripScrollView)

        stripView.onItemID = { [weak self] index in
            guard let self, self.items.indices.contains(index) else { return nil }
            return self.items[index].id
        }
        stripView.onConfigureCard = { [weak self] card, index, shortcutIndex in
            self?.configureCard(card, at: index, shortcutIndex: shortcutIndex)
        }
        stripView.onReuseExistingCard = { [weak self] card, index, shortcutIndex in
            self?.reuseOrConfigureCard(card, at: index, shortcutIndex: shortcutIndex)
        }
        stripView.onSelectionUpdateCard = { [weak self] card, index, shortcutIndex in
            guard let self, self.items.indices.contains(index) else { return }
            let item = self.items[index]
            card.updateSelectionState(
                isSelected: index == self.activeIndex,
                isMultiSelected: self.selectedIDs.contains(item.id) && self.selectedIDs.count > 1,
                shortcutIndex: shortcutIndex
            )
        }
        stripView.onRecycleCard = { [weak self] card in
            self?.renderedCardSnapshots.removeValue(forKey: ObjectIdentifier(card))
        }
        stripView.onKeyFocusRequested = { [weak self] in
            guard let self else { return }
            self.panel.makeFirstResponder(self.stripView)
            self.updateSearchPillFocusState()
        }

        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: stripScrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isUpdatingLayout else { return }
                self.stripView.reloadVisibleCards(in: self.stripScrollView.contentView.bounds, forceReconfigure: false)
                self.maybeLoadNextPageForCurrentViewport()
            }
        }

        // Re-anchor and relayout the shelf whenever display resolution, Dock visibility, or monitor topology changes.
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersChanged()
            }
        }

        // Track in-process NSMenu sessions (context menus, popup filters, ⌘P menu) so outside-click monitors never dismiss them.
        menuBeginObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.activeMenuDepth += 1
            }
        }
        menuEndObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didEndTrackingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.activeMenuDepth = max(0, self.activeMenuDepth - 1)
            }
        }

        // Empty state overlay
        emptyStateView.isHidden = true
        visualEffectView.addSubview(emptyStateView)

        emptyIconView.symbolConfiguration = .init(pointSize: 28, weight: .light)
        emptyIconView.contentTintColor = .tertiaryLabelColor
        emptyStateView.addSubview(emptyIconView)

        emptyTitleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        emptyTitleLabel.textColor = .secondaryLabelColor
        emptyTitleLabel.alignment = .center
        emptyStateView.addSubview(emptyTitleLabel)

        emptySubtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        emptySubtitleLabel.textColor = .tertiaryLabelColor
        emptySubtitleLabel.alignment = .center
        emptyStateView.addSubview(emptySubtitleLabel)

        // Bottom hint bar
        statusBarView.wantsLayer = true
        visualEffectView.addSubview(statusBarView)

        statusDivider.wantsLayer = true
        statusBarView.addSubview(statusDivider)

        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.maximumNumberOfLines = 1
        refreshShortcutHintText()
        statusBarView.addSubview(hintLabel)

        selectionSummaryLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        selectionSummaryLabel.textColor = NSColor.controlAccentColor
        selectionSummaryLabel.alignment = .right
        selectionSummaryLabel.isHidden = true
        statusBarView.addSubview(selectionSummaryLabel)

        // Toast HUD pill
        toastView.wantsLayer = true
        toastView.layer?.cornerRadius = 15
        toastView.layer?.cornerCurve = .continuous
        toastView.layer?.borderWidth = 0.5
        toastView.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        toastView.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 0.90).cgColor
        toastView.layer?.shadowColor = NSColor.black.cgColor
        toastView.layer?.shadowOpacity = 0.35
        toastView.layer?.shadowRadius = 10
        toastView.layer?.shadowOffset = CGSize(width: 0, height: -3)
        toastView.alphaValue = 0.0
        toastView.isHidden = true
        visualEffectView.addSubview(toastView)

        toastLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.alignment = .center
        toastLabel.lineBreakMode = .byTruncatingTail
        toastView.addSubview(toastLabel)

        toastActionButton.isBordered = false
        toastActionButton.wantsLayer = true
        toastActionButton.layer?.cornerRadius = 10
        toastActionButton.layer?.cornerCurve = .continuous
        toastActionButton.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        toastActionButton.target = self
        toastActionButton.action = #selector(handleToastActionClicked)
        toastActionButton.isHidden = true
        toastView.addSubview(toastActionButton)

        layoutShelfContent()
    }

    private func configureToolbarIcon(_ button: ToolbarIconButton, symbol: String, tooltip: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
        button.baseTintColor = .secondaryLabelColor
        button.hoverTintColor = .labelColor
        button.toolTip = tooltip
        button.target = self
        button.action = action
    }

    private func applyAppearanceToChrome(rebuildTabs: Bool = true) {
        Theme.applyAppearance(settings.appearanceMode, to: panel)
        let isDark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        visualEffectView.material = isDark ? .hudWindow : .popover
        visualEffectView.appearance = panel.appearance

        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            let dividerColor = Theme.shelfDividerColor.cgColor
            topDivider.layer?.backgroundColor = dividerColor
            filterDivider.layer?.backgroundColor = dividerColor
            filterSeparator.layer?.backgroundColor = dividerColor
            accessibilityBannerDivider.layer?.backgroundColor = dividerColor
            accessibilityBannerView.layer?.backgroundColor = NSColor.systemOrange
                .withAlphaComponent(isDark ? 0.16 : 0.11).cgColor
            statusDivider.layer?.backgroundColor = dividerColor
            outerEdgeBorder.layer?.backgroundColor = Theme.shelfOuterBorderColor.cgColor
            outerEdgeHighlight.layer?.backgroundColor = Theme.shelfTopHighlightColor.cgColor
            countBadgeView.layer?.backgroundColor = Theme.pillBackgroundColor.cgColor
            countBadgeView.layer?.borderColor = Theme.pillBorderColor.cgColor
            refreshShortcutHintText()
        }
        datePopup.updateCapsuleAppearance()
        appPopup.updateCapsuleAppearance()
        updateSearchPillFocusState()
        if rebuildTabs {
            syncPinboardTabs(forceRebuild: true)
        }
        updateFilterChrome()
    }

    /// Updates the single-layer capsule search border cleanly without fuzzy halo bleed.
    private func updateSearchPillFocusState() {
        let focused = isSearchFieldFocused
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            searchPillContainer.layer?.backgroundColor = Theme.searchFieldSurfaceColor.cgColor
            searchPillContainer.layer?.shadowOpacity = 0
            if focused {
                searchPillContainer.layer?.borderWidth = 1.5
                searchPillContainer.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.78).cgColor
            } else {
                searchPillContainer.layer?.borderWidth = 0.5
                searchPillContainer.layer?.borderColor = Theme.searchFieldBorderColor.cgColor
            }
        }
    }

    private func layoutShelfContent(updateStrip: Bool = true) {
        isUpdatingLayout = true
        defer { isUpdatingLayout = false }

        let bounds = visualEffectView.bounds
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        let topBarH: CGFloat = 48
        let filterH: CGFloat = 32
        let statusH: CGFloat = 26
        let bannerBlockH: CGFloat = isAccessibilityBannerVisible ? (Self.accessibilityBannerHeight + 1) : 0
        let stripY = topBarH + 1 + filterH + 1 + bannerBlockH
        let stripH = max(120, h - stripY - statusH)

        // Subtle dual-layer specular glass edge facing the desktop interior.
        if settings.shelfEdge == .bottom {
            outerEdgeBorder.frame = NSRect(x: 0, y: h - 0.5, width: w, height: 0.5)
            outerEdgeHighlight.frame = NSRect(x: 0, y: h - 1.5, width: w, height: 1.0)
        } else {
            outerEdgeBorder.frame = NSRect(x: 0, y: 0, width: w, height: 0.5)
            outerEdgeHighlight.frame = NSRect(x: 0, y: 0.5, width: w, height: 1.0)
        }

        // VisualEffectView is non-flipped: y=0 at bottom.
        statusBarView.frame = NSRect(x: 0, y: 0, width: w, height: statusH)
        statusDivider.frame = NSRect(x: 0, y: statusH - 0.5, width: w, height: 0.5)
        layoutStatusBar()

        stripScrollView.frame = NSRect(x: 0, y: statusH, width: w, height: stripH)
        emptyStateView.frame = NSRect(x: (w - 300) * 0.5, y: statusH + (stripH - 104) * 0.5, width: 300, height: 104)
        emptyIconView.frame = NSRect(x: 132, y: 58, width: 36, height: 36)
        emptyTitleLabel.frame = NSRect(x: 0, y: 30, width: 300, height: 20)
        emptySubtitleLabel.frame = NSRect(x: 0, y: 8, width: 300, height: 18)

        if isAccessibilityBannerVisible {
            let bannerH = Self.accessibilityBannerHeight
            accessibilityBannerDivider.frame = NSRect(x: 0, y: statusH + stripH, width: w, height: 0.5)
            accessibilityBannerView.frame = NSRect(x: 0, y: statusH + stripH + 1, width: w, height: bannerH)

            accessibilityBannerIcon.frame = NSRect(x: 18, y: (bannerH - 13) * 0.5, width: 13, height: 13)
            let dismissW: CGFloat = 20
            accessibilityDismissButton.frame = NSRect(x: w - 18 - dismissW, y: (bannerH - 18) * 0.5, width: dismissW, height: 18)
            let grantW = min(132, max(78, ceil(accessibilityGrantButton.intrinsicContentSize.width) + 12))
            accessibilityGrantButton.frame = NSRect(
                x: accessibilityDismissButton.frame.minX - grantW - 8,
                y: (bannerH - 20) * 0.5,
                width: grantW,
                height: 20
            )
            let labelX: CGFloat = 37
            let labelW = max(60, accessibilityGrantButton.frame.minX - labelX - 10)
            accessibilityBannerLabel.frame = NSRect(x: labelX, y: (bannerH - 16) * 0.5, width: labelW, height: 16)
        }

        let filterY = statusH + stripH + bannerBlockH
        filterDivider.frame = NSRect(x: 0, y: filterY, width: w, height: 0.5)
        filterRowView.frame = NSRect(x: 0, y: filterY + 1, width: w, height: filterH)
        layoutFilterRow()

        let topDivY = filterY + 1 + filterH
        topDivider.frame = NSRect(x: 0, y: topDivY, width: w, height: 0.5)
        topBarView.frame = NSRect(x: 0, y: topDivY + 1, width: w, height: topBarH)

        let searchW = min(348, max(216, w * 0.25))
        let searchH: CGFloat = 28
        searchPillContainer.frame = NSRect(x: 18, y: (topBarH - searchH) * 0.5, width: searchW, height: searchH)
        let syntaxBtnSize: CGFloat = 20
        let syntaxBtnTrailingPad: CGFloat = 5
        searchSyntaxHelpButton.frame = NSRect(
            x: searchW - syntaxBtnSize - syntaxBtnTrailingPad,
            y: (searchH - syntaxBtnSize) * 0.5,
            width: syntaxBtnSize,
            height: syntaxBtnSize
        )
        searchField.frame = NSRect(
            x: 0,
            y: 0,
            width: max(80, searchW - syntaxBtnSize - syntaxBtnTrailingPad - 2),
            height: searchH
        )

        quitButton.frame = NSRect(x: w - 42, y: (topBarH - 28) * 0.5, width: 28, height: 28)
        settingsButton.frame = NSRect(x: w - 74, y: (topBarH - 28) * 0.5, width: 28, height: 28)
        stackButton.frame = NSRect(x: w - 106, y: (topBarH - 28) * 0.5, width: 28, height: 28)
        let countTextW = max(32, countLabel.intrinsicContentSize.width + 16)
        countBadgeView.frame = NSRect(x: w - 114 - countTextW, y: (topBarH - 21) * 0.5, width: countTextW, height: 21)
        countLabel.frame = NSRect(x: 0, y: 3, width: countTextW, height: 15)

        let tabsStartX = 18 + searchW + 14
        let tabsEndX = countBadgeView.frame.minX - 12
        tabScrollView.frame = NSRect(
            x: tabsStartX,
            y: (topBarH - 28) * 0.5,
            width: max(80, tabsEndX - tabsStartX),
            height: 28
        )
        layoutTabButtons()

        if updateStrip {
            let dims = Theme.cardDimensions(for: settings.cardSize)
            stripView.updateLayout(
                itemCount: items.count,
                cardWidth: dims.width,
                cardHeight: dims.height,
                stripHeight: stripH,
                mode: .preserveLayout
            )
        }
        layoutToast()
    }

    /// Coordinates the entire filter bar row so type chips scroll smoothly on narrow screens and
    /// date/app popups stay strictly left of dynamically measured trailing action buttons without overlap.
    private func layoutFilterRow() {
        let w = filterRowView.bounds.width > 0 ? filterRowView.bounds.width : visualEffectView.bounds.width
        let filterH = filterRowView.bounds.height
        guard w > 0, filterH > 0 else { return }

        // Stage 1: Lay out all type chips inside their horizontal scroll container to obtain exact natural width.
        var chipX: CGFloat = 0
        let orderedKeys: [ClipboardItemType?] = [nil, .text, .code, .link, .color, .image, .file, .richText]
        for key in orderedKeys {
            guard let chip = typeChipButtons[key] else { continue }
            let size = chip.intrinsicContentSize
            chip.frame = NSRect(x: chipX, y: floor((filterH - 23) * 0.5), width: size.width, height: 23)
            chipX += size.width + 6
        }
        let naturalChipsWidth = max(0, chipX - 4)

        // Stage 2: Measure and place visible trailing controls first so left-side controls share the remaining budget safely.
        let trailingBoundaryX = layoutFilterTrailingControls()
        let leadingX: CGFloat = 18
        let sepGapBefore: CGFloat = 8
        let sepW: CGFloat = 0.5
        let sepGapAfter: CGFloat = 8
        let popupGap: CGFloat = 7
        let chromeW = sepGapBefore + sepW + sepGapAfter + popupGap
        let availableW = max(140, trailingBoundaryX - leadingX)

        let desiredDateW = datePopup.preferredWidth(minWidth: 64, maxWidth: 138)
        let desiredAppW = appPopup.preferredWidth(minWidth: 68, maxWidth: 176)
        let desiredPopupsW = desiredDateW + desiredAppW

        // Give chips full width when room permits; on narrow displays let `typeChipScrollView` absorb overflow first.
        let minPreferredChipsW = min(naturalChipsWidth, max(140, floor(availableW * 0.45)))
        let maxChipsWForPopups = max(0, availableW - chromeW - desiredPopupsW)
        let chipsW: CGFloat
        if naturalChipsWidth <= maxChipsWForPopups {
            chipsW = naturalChipsWidth
        } else {
            chipsW = min(naturalChipsWidth, max(minPreferredChipsW, maxChipsWForPopups))
        }

        typeChipScrollView.frame = NSRect(x: leadingX, y: 0, width: chipsW, height: filterH)
        let containerW = max(naturalChipsWidth, chipsW)
        typeChipContainerView.frame = NSRect(x: 0, y: 0, width: containerW, height: filterH)
        let maxChipScrollX = max(0, containerW - typeChipScrollView.contentView.bounds.width)
        if typeChipScrollView.contentView.bounds.origin.x > maxChipScrollX {
            typeChipScrollView.cancelSmoothScroll()
            typeChipScrollView.contentView.scroll(to: NSPoint(x: maxChipScrollX, y: 0))
            typeChipScrollView.reflectScrolledClipView(typeChipScrollView.contentView)
        }

        filterSeparator.frame = NSRect(x: leadingX + chipsW + sepGapBefore, y: 8, width: sepW, height: filterH - 16)
        filterPopupsStartX = leadingX + chipsW + sepGapBefore + sepW + sepGapAfter
        filterPopupsMaxX = trailingBoundaryX
        layoutFilterPopups()
    }

    /// Positions and sizes the date and source-app filter capsules tightly around their active titles
    /// while constraining their combined width strictly within `filterPopupsStartX ..< filterPopupsMaxX`.
    private func layoutFilterPopups() {
        let filterH = filterRowView.bounds.height
        guard filterH > 0, filterPopupsStartX > 0 else { return }

        let pillH: CGFloat = 23
        let pillY = floor((filterH - pillH) * 0.5)
        let popupGap: CGFloat = 7
        let rowW = filterRowView.bounds.width > 0 ? filterRowView.bounds.width : visualEffectView.bounds.width
        let maxRightX = filterPopupsMaxX > filterPopupsStartX ? filterPopupsMaxX : (rowW - 18)
        let totalPopupBudget = max(76, maxRightX - filterPopupsStartX - popupGap)

        var dateW = datePopup.preferredWidth(minWidth: 64, maxWidth: 138)
        var appW = appPopup.preferredWidth(minWidth: 68, maxWidth: 176)

        if dateW + appW > totalPopupBudget {
            // Compress the app popup first (long app names ellipsize cleanly), then clamp date popup if still tight.
            let minDateW = min(64, floor(totalPopupBudget * 0.45))
            let minAppW = min(68, max(36, totalPopupBudget - minDateW))
            appW = max(minAppW, min(appW, totalPopupBudget - dateW))
            if dateW + appW > totalPopupBudget {
                dateW = max(minDateW, totalPopupBudget - appW)
            }
            if dateW + appW > totalPopupBudget {
                appW = max(36, totalPopupBudget - dateW)
            }
        }

        datePopup.frame = NSRect(x: filterPopupsStartX, y: pillY, width: floor(dateW), height: pillH)
        appPopup.frame = NSRect(x: datePopup.frame.maxX + popupGap, y: pillY, width: floor(appW), height: pillH)
    }

    /// Lays out the bottom shortcut bar dynamically so hints never clip unnecessarily when multi-select is inactive.
    private func layoutStatusBar() {
        let w = statusBarView.bounds.width
        let statusH = statusBarView.bounds.height
        guard w > 0, statusH > 0 else { return }

        let labelH: CGFloat = 17
        let labelY = (statusH - labelH) * 0.5

        if selectionSummaryLabel.isHidden {
            selectionSummaryLabel.frame = .zero
            hintLabel.frame = NSRect(x: 18, y: labelY, width: max(120, w - 36), height: labelH)
        } else {
            let summaryW = min(220, max(120, selectionSummaryLabel.intrinsicContentSize.width + 8))
            selectionSummaryLabel.frame = NSRect(x: w - summaryW - 18, y: labelY, width: summaryW, height: labelH)
            hintLabel.frame = NSRect(x: 18, y: labelY, width: max(100, w - summaryW - 48), height: labelH)
        }
    }

    private func layoutToast() {
        let w = visualEffectView.bounds.width
        let maxW = max(180, w - 40)

        if toastActionButton.isHidden {
            let toastH: CGFloat = 30
            toastView.layer?.cornerRadius = toastH * 0.5
            let labelW = min(max(120, toastLabel.intrinsicContentSize.width + 28), maxW)
            toastView.frame = NSRect(x: floor((w - labelW) * 0.5), y: 34, width: labelW, height: toastH)
            toastLabel.alignment = .center
            toastLabel.frame = NSRect(x: 0, y: 7, width: labelW, height: 16)
        } else {
            let toastH: CGFloat = 32
            toastView.layer?.cornerRadius = toastH * 0.5
            let leadingPad: CGFloat = 14
            let gap: CGFloat = 10
            let trailingPad: CGFloat = 6
            let buttonH: CGFloat = 22
            let buttonW = max(72, ceil(toastActionButton.intrinsicContentSize.width) + 18)
            let naturalLabelW = ceil(toastLabel.intrinsicContentSize.width) + 4
            let maxLabelW = max(60, maxW - leadingPad - gap - buttonW - trailingPad)
            let labelW = min(naturalLabelW, maxLabelW)
            let totalW = leadingPad + labelW + gap + buttonW + trailingPad

            toastView.frame = NSRect(x: floor((w - totalW) * 0.5), y: 34, width: totalW, height: toastH)
            toastLabel.alignment = .left
            toastLabel.frame = NSRect(x: leadingPad, y: floor((toastH - 16) * 0.5), width: labelW, height: 16)
            toastActionButton.frame = NSRect(
                x: leadingPad + labelW + gap,
                y: floor((toastH - buttonH) * 0.5),
                width: buttonW,
                height: buttonH
            )
        }
    }

    // MARK: - Pinboard Tabs & Facets

    /// Syncs top pinboard tabs without destroying and reallocating buttons when pinboards and locale are unchanged.
    /// - Parameter forceRebuild: Forces full button reconstruction (used on locale/appearance changes).
    private func syncPinboardTabs(forceRebuild: Bool = false) {
        let isChinese = L10n.isChinese
        if !forceRebuild,
           let cached = lastTabSignature,
           cached.isChinese == isChinese,
           cached.pinboards == pinboards,
           tabButtons.count == pinboards.count + 2 {
            // Fast path: update active highlight state in place without mutating the view hierarchy.
            tabButtons[0].isActive = (scope == .history)
            tabButtons[1].isActive = (scope == .pinned)
            for (index, pinboard) in pinboards.enumerated() {
                tabButtons[index + 2].isActive = (scope == .pinboard(pinboard.id))
            }
            return
        }

        lastTabSignature = (pinboards: pinboards, isChinese: isChinese)
        for button in tabButtons {
            button.removeFromSuperview()
        }
        addPinboardButton.removeFromSuperview()
        tabButtons.removeAll(keepingCapacity: true)

        let historyTab = PillButton()
        historyTab.applyTitle(L10n.text("History", zh: "历史"), foreground: .labelColor)
        historyTab.isActive = (scope == .history)
        historyTab.tag = -1
        historyTab.target = self
        historyTab.action = #selector(handleTabClicked(_:))
        tabContainerView.addSubview(historyTab)
        tabButtons.append(historyTab)

        let pinnedTab = PillButton()
        pinnedTab.applyTitle(L10n.text("Pinned", zh: "已固定"), foreground: .labelColor)
        pinnedTab.dotColor = .systemOrange
        pinnedTab.activeBackground = .systemOrange
        pinnedTab.isActive = (scope == .pinned)
        pinnedTab.tag = -2
        pinnedTab.target = self
        pinnedTab.action = #selector(handleTabClicked(_:))
        pinnedTab.toolTip = L10n.text("Pinned items (drop cards here to pin)", zh: "已固定记录（可拖入卡片快速固定）")
        pinnedTab.dropHighlightColor = .systemOrange
        pinnedTab.onAcceptItemIDsDrop = { [weak self, weak pinnedTab] ids in
            guard let self else { return false }
            let anchor: NSView = (pinnedTab?.visibleRect.isEmpty == false ? pinnedTab : nil) ?? self.tabScrollView
            return self.handleDropItemsOntoPinnedTab(ids, anchor: anchor)
        }
        pinnedTab.isDropGuideActive = isCardDragActive
        tabContainerView.addSubview(pinnedTab)
        tabButtons.append(pinnedTab)

        for (index, pinboard) in pinboards.enumerated() {
            let tab = PillButton()
            let title = pinboard.itemCount > 0 ? "\(pinboard.name) \(pinboard.itemCount)" : pinboard.name
            tab.dotColor = Theme.color(for: pinboard.color)
            tab.activeBackground = Theme.color(for: pinboard.color)
            tab.applyTitle(title, foreground: .labelColor)
            tab.isActive = (scope == .pinboard(pinboard.id))
            tab.tag = index
            tab.target = self
            tab.action = #selector(handleTabClicked(_:))
            tab.onRightClick = { [weak self, weak tab] _ in
                guard let self, let tab else { return nil }
                return self.makePinboardTabMenu(for: pinboard, anchor: tab)
            }
            tab.dropHighlightColor = Theme.color(for: pinboard.color)
            tab.onAcceptItemIDsDrop = { [weak self] ids in
                guard let self else { return false }
                return self.handleDropItems(ids, onto: pinboard)
            }
            tab.isDropGuideActive = isCardDragActive
            tabContainerView.addSubview(tab)
            tabButtons.append(tab)
        }

        addPinboardButton.isDropGuideActive = isCardDragActive
        tabContainerView.addSubview(addPinboardButton)
        layoutTabButtons()
    }

    private func layoutTabButtons() {
        var x: CGFloat = 2
        for button in tabButtons {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: x, y: 2.5, width: size.width, height: 23)
            x += size.width + 7
        }
        let addSize = addPinboardButton.intrinsicContentSize
        addPinboardButton.frame = NSRect(x: x, y: 2.5, width: addSize.width, height: 23)
        x += addPinboardButton.frame.width + 6
        tabContainerView.frame = NSRect(x: 0, y: 0, width: max(x, tabScrollView.bounds.width), height: 28)
    }

    /// Syncs source-app popup items, skipping menu rebuilds when cached facets and locale have not changed.
    /// - Parameter forceRebuild: Forces full menu reconstruction (used on locale switches).
    private func syncAppPopup(forceRebuild: Bool = false) {
        let isChinese = L10n.isChinese
        let selected = activeSourceBundleID
        let shouldRebuild = forceRebuild
            || lastAppFacetsSignature?.isChinese != isChinese
            || lastAppFacetsSignature?.facets != appFacets

        if shouldRebuild {
            lastAppFacetsSignature = (facets: appFacets, isChinese: isChinese)
            appPopup.removeAllItems()
            appPopup.addItem(withTitle: L10n.text("All Apps", zh: "全部应用"))
            appPopup.lastItem?.representedObject = nil

            for facet in appFacets.prefix(25) {
                appPopup.addItem(withTitle: "\(facet.appName) (\(facet.count))")
                appPopup.lastItem?.representedObject = facet.bundleID
            }
        }

        if let selected,
           let idx = appPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == selected }) {
            appPopup.selectItem(at: idx)
        } else {
            appPopup.selectItem(at: 0)
            if selected != nil {
                activeSourceBundleID = nil
            }
        }
        appPopup.isFilterActive = (activeSourceBundleID != nil)
        layoutFilterRow()
    }

    private func updateFilterChrome() {
        for (type, chip) in typeChipButtons {
            if let type {
                chip.isActive = activeTypes.contains(type)
            } else {
                chip.isActive = activeTypes.isEmpty
            }
        }
        let dateIndex = DateRangeFilter.allCases.firstIndex(of: activeDateRange) ?? 0
        datePopup.selectItem(at: dateIndex)
        datePopup.isFilterActive = (activeDateRange != .all)
        appPopup.isFilterActive = (activeSourceBundleID != nil)

        let hasFilters = hasAnyActiveFilter()
        resetFiltersButton.isHidden = !hasFilters
        jumpToHistoryButton.isHidden = !(isInContextWindowMode || scope != .history || hasFilters)
        updateJumpToHistoryButtonTitle()
        layoutFilterRow()
    }

    /// Updates the right-side history navigation button label according to whether history context mode is active.
    private func updateJumpToHistoryButtonTitle() {
        if isInContextWindowMode {
            jumpToHistoryButton.title = L10n.text("Back to Latest", zh: "返回最新历史")
        } else {
            jumpToHistoryButton.title = L10n.text("Jump to History", zh: "定位到历史")
        }
    }

    /// Refreshes `stackButton.toolTip` preserving both live recording state and the drag-and-drop hint.
    private func updateStackButtonTooltip() {
        if stackIsRecording {
            if stackBadgeCount > 0 {
                stackButton.toolTip = L10n.text(
                    "Paste Stack — Recording (\(stackBadgeCount) queued · drop cards here)",
                    zh: "粘贴队列 — 正在录制（已入队 \(stackBadgeCount) 项 · 可拖入卡片）"
                )
            } else {
                stackButton.toolTip = L10n.text(
                    "Paste Stack — Recording (drop cards here)",
                    zh: "粘贴队列 — 正在录制（可拖入卡片）"
                )
            }
        } else if stackBadgeCount > 0 {
            stackButton.toolTip = L10n.text(
                "Toggle Paste Stack (\(stackBadgeCount) queued · or drop cards here)",
                zh: "切换粘贴队列（已有 \(stackBadgeCount) 项 · 可拖入卡片）"
            )
        } else {
            stackButton.toolTip = L10n.text(
                "Toggle Paste Stack (or drop cards here)",
                zh: "切换粘贴队列（可拖入卡片）"
            )
        }
    }

    /// Dynamically measures and right-aligns visible filter action buttons, returning the safe X boundary
    /// to the left of the leftmost visible trailing control.
    @discardableResult
    private func layoutFilterTrailingControls() -> CGFloat {
        let w = filterRowView.bounds.width > 0 ? filterRowView.bounds.width : visualEffectView.bounds.width
        let filterH = filterRowView.bounds.height
        guard w > 0, filterH > 0 else { return max(0, w - 18) }

        var rightX = w - 18
        if !resetFiltersButton.isHidden {
            let rw = measuredFilterActionButtonWidth(resetFiltersButton)
            rightX -= rw
            resetFiltersButton.frame = NSRect(x: rightX, y: floor((filterH - 20) * 0.5), width: rw, height: 20)
            rightX -= 8
        }
        if !jumpToHistoryButton.isHidden {
            let jw = measuredFilterActionButtonWidth(jumpToHistoryButton)
            rightX -= jw
            jumpToHistoryButton.frame = NSRect(x: rightX, y: floor((filterH - 20) * 0.5), width: jw, height: 20)
            rightX -= 8
        }
        return rightX
    }

    /// Measures the rendered width of a recessed filter bar action button so localized labels never clip or overlap.
    private func measuredFilterActionButtonWidth(_ button: NSButton) -> CGFloat {
        let font = button.font ?? .systemFont(ofSize: 11, weight: .medium)
        let textW = ceil((button.title as NSString).size(withAttributes: [.font: font]).width)
        let intrinsicW = ceil(button.intrinsicContentSize.width)
        return min(156, max(64, max(intrinsicW + 4, textW + 18)))
    }

    private func hasAnyActiveFilter() -> Bool {
        !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !activeTypes.isEmpty
            || activeDateRange != .all
            || activeSourceBundleID != nil
    }

    private func buildSearchQuery(limit: Int? = nil, offset: Int = 0) -> SearchQuery {
        var base = SearchQuery(
            types: activeTypes,
            sourceBundleID: activeSourceBundleID,
            dateRange: activeDateRange,
            limit: limit ?? Self.initialPageSize,
            offset: offset
        )
        switch scope {
        case .history:
            break
        case .pinned:
            base.pinnedOnly = true
        case .pinboard(let pinboardID):
            base.pinboardID = pinboardID
        }
        return SearchQueryParser.parse(searchField.stringValue, baseQuery: base)
    }

    private func updateCountBadge() {
        let count = items.count
        let suffix = (!isInContextWindowMode && hasMorePages) ? "+" : ""
        if count >= 1_000 {
            countLabel.stringValue = String(format: "%.1fk%@", Double(count) / 1_000.0, suffix)
        } else {
            countLabel.stringValue = "\(count)\(suffix)"
        }
        let badgeW = max(32, ceil(countLabel.intrinsicContentSize.width) + 16)
        var f = countBadgeView.frame
        let rightEdge = f.maxX
        f.size.width = badgeW
        f.origin.x = rightEdge - badgeW
        countBadgeView.frame = f
        countLabel.frame = NSRect(x: 0, y: 3, width: badgeW, height: 15)

        // Keep top tab scroll area flush to the left of the resized count badge so wide `500+` labels never collide.
        if tabScrollView.frame.width > 0 {
            var tabFrame = tabScrollView.frame
            let targetWidth = max(80, countBadgeView.frame.minX - 12 - tabFrame.minX)
            if abs(tabFrame.width - targetWidth) > 0.5 {
                tabFrame.size.width = targetWidth
                tabScrollView.frame = tabFrame
                layoutTabButtons()
            }
        }
    }

    private func updateEmptyState() {
        let empty = items.isEmpty
        emptyStateView.isHidden = !empty
        guard empty else { return }

        if hasAnyActiveFilter() {
            emptyIconView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "No Results")
            emptyTitleLabel.stringValue = L10n.text("No matching clips", zh: "没有匹配的记录")
            emptySubtitleLabel.stringValue = L10n.text("Try adjusting your search or clearing filters", zh: "请尝试调整关键词或清除筛选条件")
        } else if case .pinboard = scope {
            emptyIconView.image = NSImage(systemSymbolName: "pin.slash", accessibilityDescription: "Empty Pinboard")
            emptyTitleLabel.stringValue = L10n.text("Pinboard is empty", zh: "此分类暂无内容")
            emptySubtitleLabel.stringValue = L10n.text("Press ⌘P on any clip to save it here", zh: "在任意卡片上按 ⌘P 即可固定到这里")
        } else if scope == .pinned {
            emptyIconView.image = NSImage(systemSymbolName: "pin", accessibilityDescription: "No Pinned Clips")
            emptyTitleLabel.stringValue = L10n.text("No pinned items yet", zh: "暂无已固定记录")
            emptySubtitleLabel.stringValue = L10n.text("Add clips to a pinboard to keep them forever", zh: "加入分类后的记录不会被自动清理")
        } else {
            emptyIconView.image = NSImage(systemSymbolName: "tray", accessibilityDescription: "Empty History")
            emptyTitleLabel.stringValue = L10n.text("Your clipboard shelf is empty", zh: "剪贴板面板为空")
            emptySubtitleLabel.stringValue = L10n.text("Copy text, code, links, images, or files to begin", zh: "复制文本、代码、链接、图片或文件即可开始记录")
        }
    }

    private func updateSelectionSummary() {
        if selectedIDs.count > 1 {
            selectionSummaryLabel.isHidden = false
            selectionSummaryLabel.stringValue = L10n.text(
                "\(selectedIDs.count) selected · ↩ Combine",
                zh: "已选 \(selectedIDs.count) 项 · ↩ 合并粘贴"
            )
        } else {
            selectionSummaryLabel.isHidden = true
        }
        layoutStatusBar()
    }

    // MARK: - Card Binding & Selection

    /// Builds the visual render snapshot for an item to detect whether an already-mounted card can be reused in place.
    private func cardRenderSnapshot(for item: ClipboardItem) -> CardRenderSnapshot {
        let activePinID: Int64?
        if case .pinboard(let pinID) = scope {
            activePinID = pinID
        } else {
            activePinID = nil
        }

        let matched: [PinboardVisualKey] = item.pinboardIDs.compactMap { pid in
            guard let pb = pinboards.first(where: { $0.id == pid }) else { return nil }
            return PinboardVisualKey(id: pb.id, name: pb.name, color: pb.color)
        }

        return CardRenderSnapshot(
            item: item,
            matchedPinboards: matched,
            activePinboardID: activePinID,
            renderEpoch: cardRenderEpoch
        )
    }

    /// Reuses an already-mounted `CardView` in place when its item content and visual metadata have not changed,
    /// updating only selection/shortcut state and index-bound closures to prevent thumbnail and syntax flicker.
    private func reuseOrConfigureCard(_ card: CardView, at index: Int, shortcutIndex: Int?) {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        let snapshot = cardRenderSnapshot(for: item)
        let key = ObjectIdentifier(card)

        if card.itemID == item.id, renderedCardSnapshots[key] == snapshot {
            card.updateSelectionState(
                isSelected: index == activeIndex,
                isMultiSelected: selectedIDs.contains(item.id) && selectedIDs.count > 1,
                shortcutIndex: shortcutIndex
            )
            bindCardCallbacks(card, item: item, index: index)
            return
        }

        configureCard(card, at: index, shortcutIndex: shortcutIndex)
    }

    private func configureCard(_ card: CardView, at index: Int, shortcutIndex: Int?) {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        let snapshot = cardRenderSnapshot(for: item)

        card.configure(
            item: item,
            shortcutIndex: shortcutIndex,
            isSelected: index == activeIndex,
            isMultiSelected: selectedIDs.contains(item.id) && selectedIDs.count > 1,
            pinboards: pinboards,
            thumbCache: thumbCache,
            store: store,
            activePinboardID: snapshot.activePinboardID
        )
        renderedCardSnapshots[ObjectIdentifier(card)] = snapshot
        bindCardCallbacks(card, item: item, index: index)
    }

    /// Attaches click, context menu, and drag closures bound to the card's current item and strip index.
    private func bindCardCallbacks(_ card: CardView, item: ClipboardItem, index: Int) {
        card.onSingleClick = { [weak self] event in
            self?.handleCardClick(itemID: item.id, index: index, event: event)
        }
        card.onSingleClickUp = { [weak self] event in
            self?.handleCardClickUp(itemID: item.id, index: index, event: event)
        }
        card.onDoubleClick = { [weak self] in
            self?.pasteSelectedItems(plainTextOnly: self?.settings.alwaysPastePlainText ?? false)
        }
        card.onContextMenu = { [weak self] in
            self?.makeContextMenu(for: item)
        }
        card.onDragPayload = { [weak self] in
            self?.makeDragPayload(forPrimaryItem: item) ?? ([], [])
        }
        card.onDragSessionBegan = { [weak self] in
            self?.setDropTargetsHighlighted(true)
        }
        card.onDragSessionEnded = { [weak self] in
            self?.setDropTargetsHighlighted(false)
        }
    }

    /// Toggles restrained dashed guide borders across all drop-capable top-bar targets during card drags.
    private func setDropTargetsHighlighted(_ active: Bool) {
        guard isCardDragActive != active else { return }
        isCardDragActive = active
        for button in tabButtons where button.onAcceptItemIDsDrop != nil {
            button.isDropGuideActive = active
        }
        addPinboardButton.isDropGuideActive = active
        stackButton.isDropGuideActive = active
    }

    private func handleCardClick(itemID: Int64, index: Int, event: NSEvent) {
        panel.makeFirstResponder(stripView)
        updateSearchPillFocusState()
        let flags = event.modifierFlags
        if flags.contains(.shift), items.indices.contains(selectionAnchorIndex) {
            let lower = min(selectionAnchorIndex, index)
            let upper = max(selectionAnchorIndex, index)
            selectedIDs = Set(items[lower...upper].map(\.id))
            activeIndex = index
        } else if flags.contains(.command) {
            if selectedIDs.contains(itemID) && selectedIDs.count > 1 {
                selectedIDs.remove(itemID)
            } else {
                selectedIDs.insert(itemID)
            }
            activeIndex = index
            selectionAnchorIndex = index
        } else {
            // Keep existing multi-selection on mouseDown (right-click or potential multi-card drag) and collapse on mouseUp if no drag occurs.
            if selectedIDs.contains(itemID) && selectedIDs.count > 1 && event.clickCount <= 1 {
                activeIndex = index
            } else {
                activeIndex = index
                selectionAnchorIndex = index
                selectedIDs = [itemID]
            }
        }
        updateSelectionSummary()
        stripView.refreshVisibleSelectionStates(in: stripScrollView.contentView.bounds)
    }

    private func handleCardClickUp(itemID: Int64, index: Int, event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.contains(.shift), !flags.contains(.command) else { return }
        // Collapse multi-selection to the clicked card only when the user completed a plain single click without dragging.
        guard selectedIDs.contains(itemID), selectedIDs.count > 1 else { return }
        activeIndex = index
        selectionAnchorIndex = index
        selectedIDs = [itemID]
        updateSelectionSummary()
        stripView.refreshVisibleSelectionStates(in: stripScrollView.contentView.bounds)
    }

    private func resetSelectionToFirst() {
        activeIndex = 0
        selectionAnchorIndex = 0
        if let first = items.first {
            selectedIDs = [first.id]
        } else {
            selectedIDs.removeAll()
        }
    }

    /// Updates the Shelf's active card index and optionally extends multi-selection from the anchor index.
    /// - Parameters:
    ///   - newIndex: Target card index in the current displayed list.
    ///   - extending: When `true`, selects the contiguous range between `selectionAnchorIndex` and `newIndex`.
    func moveSelection(to newIndex: Int, extending: Bool) {
        guard !items.isEmpty else { return }
        let clamped = min(max(newIndex, 0), items.count - 1)
        activeIndex = clamped
        if extending {
            let lower = min(selectionAnchorIndex, clamped)
            let upper = max(selectionAnchorIndex, clamped)
            selectedIDs = Set(items[lower...upper].map(\.id))
        } else {
            selectionAnchorIndex = clamped
            selectedIDs = [items[clamped].id]
        }
        updateSelectionSummary()
        stripView.scrollItemIntoView(at: clamped, animated: false)
        stripView.refreshVisibleSelectionStates(in: stripScrollView.contentView.bounds)
        if !isInContextWindowMode, hasMorePages, items.count - 1 - clamped <= 2 {
            loadNextPage()
        }
    }

    /// Centers the target card inside the horizontal strip viewport (used when locating an item in history context).
    private func scrollItemCenteredIntoView(at index: Int) {
        guard items.indices.contains(index) else { return }
        stripScrollView.cancelSmoothScroll()
        let targetFrame = stripView.frameForItem(at: index)
        let clipW = stripScrollView.contentView.bounds.width
        let maxOffsetX = max(0, stripView.bounds.width - clipW)
        let centeredX = min(max(targetFrame.midX - clipW * 0.5, 0), maxOffsetX)
        stripScrollView.contentView.scroll(to: NSPoint(x: centeredX, y: 0))
        stripScrollView.reflectScrolledClipView(stripScrollView.contentView)
    }

    private func orderedSelectedItems() -> [ClipboardItem] {
        let selected = items.filter { selectedIDs.contains($0.id) }
        if !selected.isEmpty {
            return selected
        }
        if items.indices.contains(activeIndex) {
            return [items[activeIndex]]
        }
        return []
    }

    // MARK: - Actions: Paste, Copy, Drag, Delete, Pinboard, Editor

    private func pasteSelectedItems(plainTextOnly: Bool) {
        let targets = orderedSelectedItems()
        guard !targets.isEmpty else { return }

        let targetApp = externalAppTracker.resolveTargetApp()
        let directPaste = settings.directPasteEnabled
        let playSound = settings.soundEffectsEnabled
        // Order out synchronously before reactivating targetApp so ClipJet never eats the synthetic Cmd+V.
        hide(immediate: true)
        resetTransientFiltersAfterPaste()

        if targets.count == 1, let item = targets.first {
            guard let payload = store.materialize(itemID: item.id) else { return }
            pasteService.paste(
                payload,
                plainTextOnly: plainTextOnly,
                directPaste: directPaste,
                targetApp: targetApp,
                playSound: playSound,
                completion: { [weak self] outcome in
                    Task { @MainActor in
                        self?.reportPasteOutcome(outcome, plainText: plainTextOnly)
                    }
                }
            )
        } else {
            let payloads = targets.compactMap { store.materialize(itemID: $0.id) }
            guard !payloads.isEmpty else { return }
            pasteService.pasteCombined(
                payloads,
                separator: "\n",
                directPaste: directPaste,
                targetApp: targetApp,
                playSound: playSound,
                completion: { [weak self] outcome in
                    Task { @MainActor in
                        self?.reportPasteOutcome(outcome, plainText: true)
                    }
                }
            )
        }
    }

    /// Clears transient search text and filter chips after pasting so subsequent openings start clean,
    /// while preserving the active tab or context window for quick follow-up pastes within 60 seconds.
    private func resetTransientFiltersAfterPaste() {
        cancelPendingSearchDebounce()
        let hadFilters = !searchField.stringValue.isEmpty
            || !activeTypes.isEmpty
            || activeDateRange != .all
            || activeSourceBundleID != nil
        searchField.stringValue = ""
        activeTypes.removeAll()
        activeDateRange = .all
        activeSourceBundleID = nil
        if hadFilters {
            updateFilterChrome()
        }
    }

    private func reportPasteOutcome(_ outcome: PasteOutcome, plainText: Bool) {
        switch outcome {
        case .pastedDirectly:
            break
        case .copiedOnlyNoAccessibility:
            if let onAccessibilityRequired {
                onAccessibilityRequired()
            } else {
                onToast?(L10n.text("Copied (enable Accessibility for direct paste)", zh: "已复制（开启辅助功能权限后可直接粘贴）"))
            }
        case .copiedOnlyDisabled:
            onToast?(plainText ? L10n.text("Copied as plain text", zh: "已复制为纯文本") : L10n.text("Copied", zh: "已复制"))
        case .copiedOnlyNoTargetApp:
            onToast?(L10n.text("Copied — switch to target app and press ⌘V", zh: "已复制 — 请切到目标应用后手动按 ⌘V"))
        case .emptyPayload:
            onToast?(L10n.text("Item has no pasteable content", zh: "该条目没有可粘贴的内容"))
        }
    }

    private func copySelectedItems(plainTextOnly: Bool) {
        let targets = orderedSelectedItems()
        guard !targets.isEmpty else { return }

        if targets.count == 1, let item = targets.first {
            guard let payload = store.materialize(itemID: item.id) else { return }
            pasteService.writeToPasteboard(payload, plainTextOnly: plainTextOnly)
            watcher.recordExpectedChangeCount(NSPasteboard.general.changeCount)
            showToast(plainTextOnly ? L10n.text("Copied as plain text", zh: "已复制为纯文本") : L10n.text("Copied", zh: "已复制"))
        } else {
            let payloads = targets.compactMap { store.materialize(itemID: $0.id) }
            guard !payloads.isEmpty else { return }
            pasteService.writeCombinedPlainText(payloads, separator: "\n")
            watcher.recordExpectedChangeCount(NSPasteboard.general.changeCount)
            showToast(L10n.text("Copied \(payloads.count) items combined", zh: "已合并复制 \(payloads.count) 项"))
        }
    }

    /// Extracts dragged ClipJet item IDs encoded under `CardView.itemIDsPasteboardType`.
    fileprivate static func extractDraggedItemIDs(from info: any NSDraggingInfo) -> [Int64] {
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

    private func handleDropItems(_ ids: [Int64], onto pinboard: Pinboard) -> Bool {
        guard !ids.isEmpty else { return false }
        do {
            try store.addItems(ids, toPinboard: pinboard.id)
            reloadData(preserveSelection: true)
            let message = ids.count == 1
                ? L10n.text("Pinned to \"\(pinboard.name)\"", zh: "已加入分类「\(pinboard.name)」")
                : L10n.text("Pinned \(ids.count) items to \"\(pinboard.name)\"", zh: "已将 \(ids.count) 项加入分类「\(pinboard.name)」")
            showToast(message)
            return true
        } catch {
            showToast(L10n.text("Pinboard error: \(error.localizedDescription)", zh: "分类操作失败：\(error.localizedDescription)"))
            return false
        }
    }

    /// Handles dropping card(s) onto the `Pinned` tab: adds to the first existing pinboard,
    /// or opens the New Pinboard popover to create one and auto-assign the dropped items.
    private func handleDropItemsOntoPinnedTab(_ ids: [Int64], anchor: NSView) -> Bool {
        guard !ids.isEmpty else { return false }
        if let firstPinboard = store.pinboards().first ?? pinboards.first {
            return handleDropItems(ids, onto: firstPinboard)
        }
        presentPinboardPopover(for: nil, relativeTo: anchor, assignItemIDsAfterCreate: ids)
        return true
    }

    /// Formats the toast message shown after adding one or more items into the Paste Stack,
    /// always surfacing the updated total queue count.
    /// - Parameters:
    ///   - addedCount: Number of items just added in this action.
    ///   - totalCount: Updated total number of items now queued in the Paste Stack.
    /// - Returns: Localized confirmation string including total queue depth.
    static func formatAddedToStackToast(addedCount: Int, totalCount: Int) -> String {
        let clampedTotal = max(0, totalCount)
        if addedCount <= 1 {
            return L10n.text(
                "Added to Paste Stack (\(clampedTotal) total)",
                zh: "已加入粘贴队列（当前共 \(clampedTotal) 项）"
            )
        }
        return L10n.text(
            "Added \(addedCount) items to Paste Stack (\(clampedTotal) total)",
            zh: "已将 \(addedCount) 项加入粘贴队列（当前共 \(clampedTotal) 项）"
        )
    }

    /// Sorts clipboard items into chronological copy order (oldest first: `lastCopiedAt ASC`, tie-broken by `id ASC`)
    /// so multi-selected items from the newest-first Shelf enter a FIFO Paste Stack in natural `A -> B -> C` order.
    /// - Parameter items: Selected items in Shelf display order (newest first).
    /// - Returns: Items sorted from oldest copy to newest copy.
    static func orderedForStackEnqueue(_ items: [ClipboardItem]) -> [ClipboardItem] {
        guard items.count > 1 else { return items }
        return items.sorted { lhs, rhs in
            if lhs.lastCopiedAt != rhs.lastCopiedAt {
                return lhs.lastCopiedAt < rhs.lastCopiedAt
            }
            return lhs.id < rhs.id
        }
    }

    /// Resolves dragged item identifiers from the store and orders them chronologically (oldest first:
    /// `lastCopiedAt ASC`, tie-broken by `id ASC`) so multi-card drags enter a FIFO Paste Stack in copy order.
    /// Any ID not found in `lookup` falls back to reversed input order after resolvable items.
    /// - Parameters:
    ///   - ids: Dragged item identifiers (typically newest-first from Shelf selection).
    ///   - lookup: Store lookup returning the `ClipboardItem` for a given ID.
    /// - Returns: Item IDs sorted oldest-to-newest for stack enqueueing.
    static func orderedItemIDsForStackEnqueue(
        _ ids: [Int64],
        lookup: (Int64) -> ClipboardItem?
    ) -> [Int64] {
        guard ids.count > 1 else { return ids }
        let indexed = ids.enumerated().map { (index: $0.offset, id: $0.element, item: lookup($0.element)) }
        return indexed.sorted { lhs, rhs in
            switch (lhs.item, rhs.item) {
            case let (lItem?, rItem?):
                if lItem.lastCopiedAt != rItem.lastCopiedAt {
                    return lItem.lastCopiedAt < rItem.lastCopiedAt
                }
                if lItem.id != rItem.id {
                    return lItem.id < rItem.id
                }
                // Fall back to reversing Shelf's newest-first display order when timestamps and IDs match.
                return lhs.index > rhs.index
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return lhs.index > rhs.index
            }
        }.map(\.id)
    }

    /// Enqueues dragged item identifiers into the Paste Stack in chronological copy order (oldest first)
    /// and updates the Shelf badge and confirmation toast with the latest queue total.
    /// - Parameter ids: Dragged clipboard item row identifiers.
    /// - Returns: `true` if all items were pushed to the stack successfully.
    @discardableResult
    func handleDropItemsToStack(_ ids: [Int64]) -> Bool {
        guard !ids.isEmpty else { return false }
        let orderedIDs = Self.orderedItemIDsForStackEnqueue(ids) { [store] itemID in
            store.item(id: itemID)
        }
        do {
            for id in orderedIDs {
                _ = try store.pushToStack(itemID: id)
            }
            let totalCount = store.stackEntries().count
            let latestSettings = store.settings()
            updateStackBadge(
                count: totalCount,
                isRecording: latestSettings.stackCaptureEnabled && !latestSettings.capturePaused
            )
            showToast(Self.formatAddedToStackToast(addedCount: orderedIDs.count, totalCount: totalCount))
            return true
        } catch {
            showToast(L10n.text("Stack update failed: \(error.localizedDescription)", zh: "队列更新失败：\(error.localizedDescription)"))
            return false
        }
    }

    private func makeDragPayload(forPrimaryItem primary: ClipboardItem) -> (writers: [NSPasteboardWriting], itemIDs: [Int64]) {
        let targets = selectedIDs.contains(primary.id) && selectedIDs.count > 1
            ? orderedSelectedItems()
            : [primary]
        let idsString = targets.map { String($0.id) }.joined(separator: ",")

        // Attach the private item-IDs UTI onto the first NSPasteboardItem so a single card produces
        // exactly 1 NSDraggingItem (preventing macOS from drawing a spurious red "2" drag badge).
        var writers: [NSPasteboardWriting] = []
        var attachedIDs = false

        func appendItem(_ pbItem: NSPasteboardItem) {
            if !attachedIDs {
                pbItem.setString(idsString, forType: CardView.itemIDsPasteboardType)
                attachedIDs = true
            }
            writers.append(pbItem)
        }

        for item in targets {
            guard let payload = store.materialize(itemID: item.id) else { continue }
            if !payload.filePaths.isEmpty {
                for path in payload.filePaths where !path.isEmpty {
                    let pbItem = NSPasteboardItem()
                    pbItem.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
                    pbItem.setString(path, forType: .string)
                    appendItem(pbItem)
                }
            } else if let imageData = payload.imageData, !imageData.isEmpty {
                let pbItem = NSPasteboardItem()
                pbItem.setData(imageData, forType: .png)
                if let image = NSImage(data: imageData), let tiff = image.tiffRepresentation {
                    pbItem.setData(tiff, forType: .tiff)
                }
                appendItem(pbItem)
            } else {
                let pbItem = NSPasteboardItem()
                var wrotePublic = false
                if let rtf = payload.rtfData, !rtf.isEmpty {
                    pbItem.setData(rtf, forType: .rtf)
                    wrotePublic = true
                }
                if let html = payload.htmlData, !html.isEmpty {
                    pbItem.setData(html, forType: .html)
                    wrotePublic = true
                }
                let text = (payload.plainText?.isEmpty == false ? payload.plainText : item.preview) ?? ""
                if !text.isEmpty {
                    pbItem.setString(text, forType: .string)
                    wrotePublic = true
                }
                if wrotePublic {
                    appendItem(pbItem)
                }
            }
        }

        if !attachedIDs, !targets.isEmpty {
            let fallback = NSPasteboardItem()
            fallback.setString(idsString, forType: CardView.itemIDsPasteboardType)
            writers.append(fallback)
        }

        return (writers: writers, itemIDs: targets.map(\.id))
    }

    /// Soft-deletes the currently selected card(s) from the shelf and starts (or extends) a 5-second undo window.
    /// Repeated deletions within 5 seconds merge into the same pending batch and refresh the 5-second commit timer
    /// so accidental rapid deletes can all be undone together without premature disk writes.
    private func deleteSelectedItems() {
        let targets = orderedSelectedItems()
        guard !targets.isEmpty else { return }
        let deletedIndex = activeIndex

        for item in targets {
            if pendingDeletionIDs.insert(item.id).inserted {
                pendingDeletionOrderedIDs.append(item.id)
            }
            pendingDeletedItems[item.id] = item
        }

        // Schedule or refresh the independent 5-second commit timer (continues ticking even if the shelf is hidden).
        pendingDeletionCommitWorkItem?.cancel()
        let commitWork = DispatchWorkItem { [weak self] in
            self?.flushPendingDeletions()
        }
        pendingDeletionCommitWorkItem = commitWork
        pendingDeletionDeadline = Date().addingTimeInterval(Self.undoDeletionWindow)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.undoDeletionWindow, execute: commitWork)

        reloadDataInternal(
            preserveSelection: false,
            resetScrollToLeading: false,
            preferredActiveIndex: deletedIndex
        )
        showUndoDeletionToast(remainingDuration: Self.undoDeletionWindow)
    }

    /// Cancels the active 5-second soft-delete window and restores all pending items back into the shelf.
    private func undoPendingDeletions() {
        guard !pendingDeletionOrderedIDs.isEmpty else { return }
        let restoredIDs = pendingDeletionOrderedIDs
        let restoredSet = Set(restoredIDs)

        pendingDeletionCommitWorkItem?.cancel()
        pendingDeletionCommitWorkItem = nil
        pendingDeletionDeadline = nil
        pendingDeletionIDs.removeAll()
        pendingDeletionOrderedIDs.removeAll()
        pendingDeletedItems.removeAll()
        dismissToastImmediately()

        reloadDataInternal(preserveSelection: false, resetScrollToLeading: false)

        // Highlight and scroll to the restored items when present in the active scope/filter.
        let matchingIndices = items.enumerated().compactMap { idx, item in
            restoredSet.contains(item.id) ? idx : nil
        }
        if let firstRestoredIndex = matchingIndices.first {
            activeIndex = firstRestoredIndex
            selectionAnchorIndex = firstRestoredIndex
            selectedIDs = Set(matchingIndices.map { items[$0].id })
            updateSelectionSummary()
            stripView.scrollItemIntoView(at: firstRestoredIndex, animated: false)
            stripView.refreshVisibleSelectionStates(in: stripScrollView.contentView.bounds)
        }

        let message = restoredIDs.count == 1
            ? L10n.text("Deletion undone", zh: "已撤销删除")
            : L10n.text("Restored \(restoredIDs.count) items", zh: "已恢复 \(restoredIDs.count) 项")
        showToast(message)
    }

    /// Pushes currently selected Shelf cards into the Paste Stack in chronological copy order (oldest first)
    /// and shows a toast reporting the updated total stack count.
    func addSelectedToStack() {
        let targets = Self.orderedForStackEnqueue(orderedSelectedItems())
        guard !targets.isEmpty else { return }
        do {
            for item in targets {
                _ = try store.pushToStack(itemID: item.id)
            }
            let totalCount = store.stackEntries().count
            let latestSettings = store.settings()
            updateStackBadge(
                count: totalCount,
                isRecording: latestSettings.stackCaptureEnabled && !latestSettings.capturePaused
            )
            showToast(Self.formatAddedToStackToast(addedCount: targets.count, totalCount: totalCount))
        } catch {
            showToast(L10n.text("Stack update failed: \(error.localizedDescription)", zh: "队列更新失败：\(error.localizedDescription)"))
        }
    }

    private func openQuickLookForSelected() {
        guard let item = orderedSelectedItems().first else { return }
        onRequestQuickLook?(item)
    }

    private func cycleTab(delta: Int) {
        var scopes: [ShelfScope] = [.history, .pinned]
        scopes.append(contentsOf: pinboards.map { .pinboard($0.id) })
        guard !scopes.isEmpty else { return }
        let currentIdx = scopes.firstIndex(of: scope) ?? 0
        let nextIdx = (currentIdx + delta + scopes.count) % scopes.count
        cancelPendingSearchDebounce()
        clearContextWindowMode()
        scope = scopes[nextIdx]
        reloadData(preserveSelection: false)
    }

    /// Locates `item` inside full History: highlights directly when within the latest 500 items,
    /// or loads a surrounding ±50 context window via `store.contextWindow(around:radius:)` for older items.
    private func jumpToHistory(for item: ClipboardItem?) {
        let targetID = item?.id ?? orderedSelectedItems().first?.id
        cancelPendingSearchDebounce()
        clearContextWindowMode()
        scope = .history
        activeTypes.removeAll()
        activeDateRange = .all
        activeSourceBundleID = nil
        searchField.stringValue = ""
        reloadDataInternal(preserveSelection: false, resetScrollToLeading: true)

        guard let targetID else { return }
        if let idx = items.firstIndex(where: { $0.id == targetID }) {
            moveSelection(to: idx, extending: false)
            showToast(L10n.text("Located in History", zh: "已在历史中定位"))
            return
        }

        // Fallback to a ±50 neighbor window around older items beyond the initial 500-card page.
        guard let context = store.contextWindow(around: targetID, radius: 50) else { return }
        var filtered = context.items
        if !pendingDeletionIDs.isEmpty {
            filtered.removeAll { pendingDeletionIDs.contains($0.id) }
        }
        guard !filtered.isEmpty else { return }

        let targetIdx = filtered.firstIndex(where: { $0.id == targetID })
            ?? min(max(context.selectedIndex, 0), filtered.count - 1)
        contextWindowAnchorID = targetID
        items = filtered
        hasMorePages = false
        nextPageOffset = filtered.count
        activeIndex = targetIdx
        selectionAnchorIndex = targetIdx
        selectedIDs = [filtered[targetIdx].id]

        updateFilterChrome()
        updateCountBadge()
        updateEmptyState()
        updateSelectionSummary()

        let wasUpdating = isUpdatingLayout
        isUpdatingLayout = true
        let dims = Theme.cardDimensions(for: settings.cardSize)
        stripView.updateLayout(
            itemCount: items.count,
            cardWidth: dims.width,
            cardHeight: dims.height,
            stripHeight: max(120, stripScrollView.bounds.height),
            mode: .reconcileItems
        )
        scrollItemCenteredIntoView(at: targetIdx)
        stripView.reloadVisibleCards(in: stripScrollView.contentView.bounds, forceReconfigure: false)
        stripView.refreshVisibleSelectionStates(in: stripScrollView.contentView.bounds)
        isUpdatingLayout = wasUpdating

        showToast(L10n.text("Located in history context", zh: "已在历史上下文中定位"))
    }

    /// Exits history context-window mode and restores the default newest-first History stream.
    private func exitContextWindowToLatestHistory() {
        cancelPendingSearchDebounce()
        clearContextWindowMode()
        scope = .history
        activeTypes.removeAll()
        activeDateRange = .all
        activeSourceBundleID = nil
        searchField.stringValue = ""
        reloadDataInternal(preserveSelection: false, resetScrollToLeading: true)
    }

    // MARK: - Menus & Popovers

    private func makeContextMenu(for item: ClipboardItem) -> NSMenu {
        let menu = NSMenu()
        let selectedTargets = orderedSelectedItems()
        let multiCount = selectedTargets.count

        let pasteItem = menu.addItem(withTitle: multiCount > 1 ? L10n.text("Paste \(multiCount) Combined", zh: "合并粘贴 \(multiCount) 项") : L10n.text("Paste", zh: "粘贴"), action: #selector(ctxPaste), keyEquivalent: "\r")
        pasteItem.target = self
        pasteItem.keyEquivalentModifierMask = []

        let pastePlainItem = menu.addItem(withTitle: L10n.text("Paste as Plain Text", zh: "粘贴为纯文本"), action: #selector(ctxPastePlain), keyEquivalent: "\r")
        pastePlainItem.target = self
        pastePlainItem.keyEquivalentModifierMask = [.shift]

        let copyItem = menu.addItem(withTitle: L10n.text("Copy", zh: "复制"), action: #selector(ctxCopy), keyEquivalent: "c")
        copyItem.target = self

        let qlItem = menu.addItem(withTitle: L10n.text("Quick Look", zh: "快速预览"), action: #selector(ctxQuickLook), keyEquivalent: "y")
        qlItem.target = self

        menu.addItem(.separator())

        if multiCount == 1 {
            if [.text, .code, .link, .color, .richText].contains(item.type) {
                let editItem = menu.addItem(withTitle: L10n.text("Edit Text…", zh: "编辑文本…"), action: #selector(ctxEditText(_:)), keyEquivalent: "")
                editItem.target = self
                editItem.representedObject = item
            }

            let renameItem = menu.addItem(withTitle: L10n.text("Rename…", zh: "重命名…"), action: #selector(ctxRenameItem(_:)), keyEquivalent: "")
            renameItem.target = self
            renameItem.representedObject = item
        }

        if scope != .history || hasAnyActiveFilter() {
            let jumpItem = menu.addItem(withTitle: L10n.text("Jump to History", zh: "定位到历史"), action: #selector(ctxJumpToHistory(_:)), keyEquivalent: "")
            jumpItem.target = self
            jumpItem.representedObject = item
        }

        let pinSubmenu = makeAddToPinboardSubmenu(for: selectedTargets)
        let pinParent = menu.addItem(withTitle: L10n.text("Add to Pinboard…", zh: "添加到分类…"), action: nil, keyEquivalent: "p")
        pinParent.submenu = pinSubmenu

        if case .pinboard(let pinboardID) = scope {
            let removeItem = menu.addItem(withTitle: L10n.text("Remove from Pinboard", zh: "从分类移除"), action: #selector(ctxRemoveFromPinboard(_:)), keyEquivalent: "")
            removeItem.target = self
            removeItem.representedObject = NSNumber(value: pinboardID)
        }

        let stackItem = menu.addItem(withTitle: L10n.text("Add to Paste Stack", zh: "加入粘贴队列"), action: #selector(ctxAddToStack), keyEquivalent: "s")
        stackItem.target = self
        stackItem.keyEquivalentModifierMask = [.command, .shift]

        if let bundleID = item.sourceBundleID, !bundleID.isEmpty {
            menu.addItem(.separator())
            let appLabel = item.sourceAppName ?? bundleID
            let ignoreItem = menu.addItem(withTitle: L10n.text("Ignore Source App (\(appLabel))", zh: "忽略来源应用（\(appLabel)）"), action: #selector(ctxIgnoreApp(_:)), keyEquivalent: "")
            ignoreItem.target = self
            ignoreItem.representedObject = item
        }

        if item.type == .file, let path = item.filePaths.first, !path.isEmpty {
            let revealItem = menu.addItem(withTitle: L10n.text("Reveal in Finder", zh: "在访达中显示"), action: #selector(ctxRevealInFinder(_:)), keyEquivalent: "")
            revealItem.target = self
            revealItem.representedObject = item.filePaths
        }

        menu.addItem(.separator())
        let deleteItem = menu.addItem(withTitle: multiCount > 1 ? L10n.text("Delete \(multiCount) Items", zh: "删除 \(multiCount) 项") : L10n.text("Delete", zh: "删除"), action: #selector(ctxDelete), keyEquivalent: "\u{08}")
        deleteItem.target = self
        return menu
    }

    private func makeAddToPinboardSubmenu(for targets: [ClipboardItem]) -> NSMenu {
        let submenu = NSMenu()
        for pinboard in pinboards {
            let menuItem = submenu.addItem(withTitle: pinboard.name, action: #selector(ctxTogglePinboardAssignment(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = NSNumber(value: pinboard.id)

            let allContained = !targets.isEmpty && targets.allSatisfy { $0.pinboardIDs.contains(pinboard.id) }
            menuItem.state = allContained ? .on : .off

            let dot = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
                Theme.color(for: pinboard.color).setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
            menuItem.image = dot
        }
        if !pinboards.isEmpty {
            submenu.addItem(.separator())
        }
        let newItem = submenu.addItem(withTitle: L10n.text("New Pinboard…", zh: "新建分类…"), action: #selector(ctxNewPinboardForSelection), keyEquivalent: "")
        newItem.target = self
        return submenu
    }

    private func makePinboardTabMenu(for pinboard: Pinboard, anchor: NSView) -> NSMenu {
        let menu = NSMenu()
        let editItem = menu.addItem(withTitle: L10n.text("Edit Pinboard…", zh: "编辑分类…"), action: #selector(ctxEditPinboard(_:)), keyEquivalent: "")
        editItem.target = self
        editItem.representedObject = PinboardTabContext(pinboard: pinboard, anchor: anchor)

        let deleteItem = menu.addItem(withTitle: L10n.text("Delete Pinboard", zh: "删除分类"), action: #selector(ctxDeletePinboard(_:)), keyEquivalent: "")
        deleteItem.target = self
        deleteItem.representedObject = NSNumber(value: pinboard.id)
        return menu
    }

    /// Presents an inline popover safely under a `.nonactivatingPanel`, registering `activePopover` before display
    /// and promoting the popover window/input control to key focus so keystrokes never leak into `searchField`.
    /// - Parameters:
    ///   - popover: Configured `NSPopover` instance to present.
    ///   - anchor: Anchor view within the shelf.
    ///   - preferredEdge: Preferred popover attachment edge.
    ///   - onAppearFocus: Main-actor closure that focuses the popover's primary text control.
    private func presentPopover(
        _ popover: NSPopover,
        relativeTo anchor: NSView,
        preferredEdge: NSRectEdge,
        onAppearFocus: @escaping @MainActor () -> Void
    ) {
        activePopover?.close()
        // Resign search field editing first so the shelf search pill never retains active editing state behind the popover.
        if isSearchFieldFocused {
            panel.makeFirstResponder(stripView)
            updateSearchPillFocusState()
        }
        popover.behavior = .transient
        popover.delegate = self
        // Store `activePopover` before calling `show` so `windowDidResignKey` and `handleKeyEvent` recognize it immediately.
        activePopover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: preferredEdge)
        onAppearFocus()
        DispatchQueue.main.async { [weak popover] in
            guard popover?.isShown == true else { return }
            onAppearFocus()
        }
    }

    private func presentPinboardPopover(
        for pinboard: Pinboard?,
        relativeTo anchor: NSView,
        assignSelectedAfterCreate: Bool = false,
        assignItemIDsAfterCreate: [Int64]? = nil
    ) {
        let popover = NSPopover()
        let vc = PinboardEditorViewController(
            pinboard: pinboard,
            onSave: { [weak self] name, color -> Result<Void, Error> in
                guard let self else { return .success(()) }
                do {
                    if let existing = pinboard {
                        _ = try self.store.renamePinboard(id: existing.id, name: name, color: color)
                        self.reloadData(preserveSelection: true)
                        self.showToast(L10n.text("Updated \"\(name)\"", zh: "已更新「\(name)」"))
                    } else {
                        let created = try self.store.createPinboard(name: name, color: color)
                        let idsToAssign = assignItemIDsAfterCreate
                            ?? (assignSelectedAfterCreate ? self.orderedSelectedItems().map(\.id) : [])
                        if !idsToAssign.isEmpty {
                            try self.store.addItems(idsToAssign, toPinboard: created.id)
                        }
                        self.reloadData(preserveSelection: true)
                        let message = idsToAssign.isEmpty
                            ? L10n.text("Created \"\(name)\"", zh: "已创建「\(name)」")
                            : L10n.text("Created \"\(name)\" & pinned \(idsToAssign.count)", zh: "已创建「\(name)」并加入 \(idsToAssign.count) 项")
                        self.showToast(message)
                    }
                    return .success(())
                } catch {
                    return .failure(error)
                }
            },
            onDelete: pinboard.map { existing in
                { [weak self] in
                    self?.requestDeletePinboard(id: existing.id)
                }
            },
            onClose: { [weak popover] in
                popover?.close()
            }
        )
        popover.contentViewController = vc
        // Account for flipped coordinate systems (e.g. CardView) so the popover always opens toward desktop interior.
        let preferredEdge: NSRectEdge = anchor.isFlipped
            ? (settings.shelfEdge == .bottom ? .minY : .maxY)
            : (settings.shelfEdge == .bottom ? .maxY : .minY)
        presentPopover(
            popover,
            relativeTo: anchor,
            preferredEdge: preferredEdge,
            onAppearFocus: { [weak vc] in
                vc?.focusNameField()
            }
        )
    }

    private func presentTextEditorPopover(for item: ClipboardItem) {
        guard let anchor = anchorViewForItem(id: item.id) else { return }
        let fullText = store.materialize(itemID: item.id)?.plainText ?? item.preview
        let popover = NSPopover()
        let vc = TextEditorViewController(
            title: item.displayTitle,
            initialText: fullText,
            isRichText: item.type == .richText,
            onSave: { [weak self] updated -> Result<Void, Error> in
                guard let self else { return .success(()) }
                do {
                    _ = try self.store.updateText(itemID: item.id, newText: updated)
                    self.reloadData(preserveSelection: true)
                    self.showToast(L10n.text("Saved changes", zh: "已保存修改"))
                    return .success(())
                } catch {
                    return .failure(error)
                }
            },
            onClose: { [weak popover] in
                popover?.close()
            }
        )
        popover.contentViewController = vc
        presentPopover(
            popover,
            relativeTo: anchor,
            preferredEdge: .maxY,
            onAppearFocus: { [weak vc] in
                vc?.focusTextView()
            }
        )
    }

    private func presentRenamePopover(for item: ClipboardItem) {
        guard let anchor = anchorViewForItem(id: item.id) else { return }
        let popover = NSPopover()
        let vc = RenameItemViewController(
            initialTitle: item.title ?? "",
            onSave: { [weak self] newTitle -> Result<Void, Error> in
                guard let self else { return .success(()) }
                do {
                    _ = try self.store.renameItem(itemID: item.id, title: newTitle)
                    self.reloadData(preserveSelection: true)
                    self.showToast(newTitle == nil ? L10n.text("Title reset", zh: "已恢复默认标题") : L10n.text("Renamed", zh: "已重命名"))
                    return .success(())
                } catch {
                    return .failure(error)
                }
            },
            onClose: { [weak popover] in
                popover?.close()
            }
        )
        popover.contentViewController = vc
        presentPopover(
            popover,
            relativeTo: anchor,
            preferredEdge: .maxY,
            onAppearFocus: { [weak vc] in
                vc?.focusField()
            }
        )
    }

    private func showPinboardMenuOnSelectedCard() {
        let targets = orderedSelectedItems()
        guard let primary = targets.first, let anchor = anchorViewForItem(id: primary.id) else { return }
        if pinboards.isEmpty {
            // Skip the single-entry "New Pinboard…" menu on first use and open the creator directly.
            presentPinboardPopover(for: nil, relativeTo: anchor, assignItemIDsAfterCreate: targets.map(\.id))
            return
        }
        let menu = makeAddToPinboardSubmenu(for: targets)
        let menuPoint = anchor is CardView
            ? NSPoint(x: 16, y: Theme.cardHeaderHeight + 4)
            : NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY)
        menu.popUp(positioning: nil, at: menuPoint, in: anchor)
    }

    @objc private func handleSearchSyntaxHelpClicked(_ sender: NSButton) {
        if let current = activePopover,
           current.isShown,
           current.contentViewController is SearchSyntaxPopoverViewController {
            current.close()
            return
        }

        // Gather up to 2 single-word source app names (whitespace-free so `SearchQueryParser` parses them cleanly).
        let singleWordApps = appFacets
            .map(\.appName)
            .filter { !$0.isEmpty && $0.rangeOfCharacter(from: .whitespacesAndNewlines) == nil }
            .prefix(4)
        let suggestions = Array(singleWordApps)

        let popover = NSPopover()
        let vc = SearchSyntaxPopoverViewController(
            appSuggestions: suggestions,
            onSelectToken: { [weak self] token in
                self?.appendSearchSyntaxToken(token)
            },
            onClose: { [weak popover] in
                popover?.close()
            }
        )
        popover.contentViewController = vc
        presentPopover(
            popover,
            relativeTo: sender,
            preferredEdge: settings.shelfEdge == .bottom ? .maxY : .minY,
            onAppearFocus: { [weak vc] in
                guard let vc, let popoverWindow = vc.view.window else { return }
                popoverWindow.makeKey()
                popoverWindow.makeFirstResponder(vc.view)
            }
        )
    }

    /// Appends a clickable filter token from the syntax cheat sheet to `searchField` and refreshes live results.
    private func appendSearchSyntaxToken(_ token: String) {
        cancelPendingSearchDebounce()
        clearContextWindowMode()
        let trimmed = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingTokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if !existingTokens.contains(where: { $0.caseInsensitiveCompare(token) == .orderedSame }) {
            searchField.stringValue = trimmed.isEmpty ? token : "\(trimmed) \(token)"
        }
        reloadData(preserveSelection: false)
    }

    private func anchorViewForItem(id: Int64) -> NSView? {
        if let idx = items.firstIndex(where: { $0.id == id }),
           let card = stripView.cardView(at: idx) {
            return card
        }
        return stripScrollView
    }

    // MARK: - Control Actions

    @objc private func handleTabClicked(_ sender: PillButton) {
        cancelPendingSearchDebounce()
        clearContextWindowMode()
        switch sender.tag {
        case -1: scope = .history
        case -2: scope = .pinned
        default:
            if pinboards.indices.contains(sender.tag) {
                scope = .pinboard(pinboards[sender.tag].id)
            }
        }
        reloadData(preserveSelection: false)
    }

    @objc private func handleNewPinboardClicked(_ sender: NSButton) {
        presentPinboardPopover(for: nil, relativeTo: sender, assignSelectedAfterCreate: false)
    }

    @objc private func handleOpenStack() {
        onRequestOpenStack?()
    }

    @objc private func handleOpenSettings() {
        onRequestOpenSettings?()
    }

    /// Presents a confirmation dialog shared by both the toolbar Quit button and `⌘Q` inside the shelf.
    @objc private func handleQuitApp() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.text("Quit ClipJet?", zh: "确认退出 ClipJet？")
        alert.informativeText = L10n.text(
            "Clipboard history capture will pause until you reopen ClipJet.",
            zh: "退出后将停止监听剪贴板，重新打开 ClipJet 即可恢复。"
        )
        alert.addButton(withTitle: L10n.text("Quit", zh: "退出"))
        let cancelButton = alert.addButton(withTitle: L10n.text("Cancel", zh: "取消"))
        cancelButton.keyEquivalent = "\u{1b}"

        // Keep confirmation alert strictly above the elevated shelf panel.
        alert.window.level = NSWindow.Level(rawValue: Theme.toastWindowLevel.rawValue + 1)
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            flushPendingDeletions()
            NSApp.terminate(nil)
        } else if isPanelShown && panel.isVisible {
            panel.makeKey()
        }
    }

    @objc private func handleTypeChipClicked(_ sender: PillButton) {
        let orderedKeys: [ClipboardItemType?] = [nil, .text, .code, .link, .color, .image, .file, .richText]
        guard orderedKeys.indices.contains(sender.tag) else { return }
        cancelPendingSearchDebounce()
        clearContextWindowMode()
        if let type = orderedKeys[sender.tag] {
            if activeTypes.contains(type) {
                activeTypes.remove(type)
            } else {
                activeTypes.insert(type)
            }
        } else {
            activeTypes.removeAll()
        }
        typeChipScrollView.contentView.scrollToVisible(sender.frame.insetBy(dx: -8, dy: 0))
        reloadData(preserveSelection: false)
    }

    @objc private func handleDateRangeChanged() {
        cancelPendingSearchDebounce()
        clearContextWindowMode()
        let idx = datePopup.indexOfSelectedItem
        if DateRangeFilter.allCases.indices.contains(idx) {
            activeDateRange = DateRangeFilter.allCases[idx]
        } else {
            activeDateRange = .all
        }
        reloadData(preserveSelection: false)
    }

    @objc private func handleAppFilterChanged() {
        cancelPendingSearchDebounce()
        clearContextWindowMode()
        activeSourceBundleID = appPopup.selectedItem?.representedObject as? String
        reloadData(preserveSelection: false)
    }

    @objc private func handleJumpToHistory() {
        if isInContextWindowMode {
            exitContextWindowToLatestHistory()
        } else {
            jumpToHistory(for: nil)
        }
    }

    @objc private func handleResetFilters() {
        cancelPendingSearchDebounce()
        clearContextWindowMode()
        searchField.stringValue = ""
        activeTypes.removeAll()
        activeDateRange = .all
        activeSourceBundleID = nil
        reloadData(preserveSelection: false)
    }

    @objc private func handleGrantAccessibilityClicked() {
        _ = PasteService.isAccessibilityTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func handleDismissAccessibilityBanner() {
        accessibilityBannerDismissed = true
        guard refreshAccessibilityBannerState(), isVisible,
              let screen = panel.screen ?? resolvedTargetScreen() else { return }
        let targetFrame = visiblePanelFrame(on: screen)
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
        }
        layoutShelfContent(updateStrip: false)
    }

    /// Re-evaluates Accessibility trust and toggles the inline direct-paste guidance banner.
    /// - Returns: `true` if banner visibility changed and panel height should be updated.
    @discardableResult
    private func refreshAccessibilityBannerState() -> Bool {
        let trusted = PasteService.isAccessibilityTrusted(prompt: false)
        // Re-surface the banner if trust was previously granted and later invalidated (e.g. after rebuild).
        if lastKnownAccessibilityTrusted == true && !trusted {
            accessibilityBannerDismissed = false
        }
        lastKnownAccessibilityTrusted = trusted

        let shouldShow = settings.directPasteEnabled && !trusted && !accessibilityBannerDismissed
        let changed = (shouldShow != isAccessibilityBannerVisible)
        isAccessibilityBannerVisible = shouldShow
        accessibilityBannerView.isHidden = !shouldShow
        accessibilityBannerDivider.isHidden = !shouldShow
        return changed
    }

    // Context menu actions
    @objc private func ctxPaste() { pasteSelectedItems(plainTextOnly: false) }
    @objc private func ctxPastePlain() { pasteSelectedItems(plainTextOnly: true) }
    @objc private func ctxCopy() { copySelectedItems(plainTextOnly: false) }
    @objc private func ctxQuickLook() { openQuickLookForSelected() }
    @objc private func ctxAddToStack() { addSelectedToStack() }
    @objc private func ctxDelete() { deleteSelectedItems() }

    @objc private func ctxEditText(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        presentTextEditorPopover(for: item)
    }

    @objc private func ctxRenameItem(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem else { return }
        presentRenamePopover(for: item)
    }

    @objc private func ctxJumpToHistory(_ sender: NSMenuItem) {
        jumpToHistory(for: sender.representedObject as? ClipboardItem)
    }

    @objc private func ctxTogglePinboardAssignment(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        let pinboardID = num.int64Value
        let targets = orderedSelectedItems()
        let ids = targets.map(\.id)
        guard !ids.isEmpty else { return }

        do {
            if sender.state == .on {
                try store.removeItems(ids, fromPinboard: pinboardID)
                showToast(L10n.text("Removed from pinboard", zh: "已从分类移除"))
            } else {
                try store.addItems(ids, toPinboard: pinboardID)
                showToast(L10n.text("Pinned to \(sender.title)", zh: "已固定到「\(sender.title)」"))
            }
            reloadData(preserveSelection: true)
        } catch {
            showToast(L10n.text("Pinboard error: \(error.localizedDescription)", zh: "分类操作失败：\(error.localizedDescription)"))
        }
    }

    @objc private func ctxRemoveFromPinboard(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        let ids = orderedSelectedItems().map(\.id)
        guard !ids.isEmpty else { return }
        do {
            try store.removeItems(ids, fromPinboard: num.int64Value)
            reloadData(preserveSelection: false)
            showToast(L10n.text("Removed from pinboard", zh: "已从分类移除"))
        } catch {
            showToast(L10n.text("Pinboard error: \(error.localizedDescription)", zh: "分类操作失败：\(error.localizedDescription)"))
        }
    }

    @objc private func ctxNewPinboardForSelection() {
        let anchor: NSView = addPinboardButton.visibleRect.isEmpty ? tabScrollView : addPinboardButton
        presentPinboardPopover(for: nil, relativeTo: anchor, assignSelectedAfterCreate: true)
    }

    @objc private func ctxEditPinboard(_ sender: NSMenuItem) {
        guard let context = sender.representedObject as? PinboardTabContext,
              let anchor = context.anchor else { return }
        presentPinboardPopover(for: context.pinboard, relativeTo: anchor, assignSelectedAfterCreate: false)
    }

    @objc private func ctxDeletePinboard(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        requestDeletePinboard(id: num.int64Value)
    }

    /// Deletes an empty pinboard immediately, or requests destructive confirmation before deleting a non-empty pinboard.
    /// - Parameter id: Target pinboard identifier.
    private func requestDeletePinboard(id: Int64) {
        let targetPinboard = store.pinboards().first(where: { $0.id == id })
            ?? pinboards.first(where: { $0.id == id })
        guard let targetPinboard else { return }

        if targetPinboard.itemCount > 0 {
            let count = targetPinboard.itemCount
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.text(
                "Delete Pinboard \"\(targetPinboard.name)\"?",
                zh: "确认删除分类「\(targetPinboard.name)」？"
            )
            alert.informativeText = L10n.text(
                "This pinboard contains \(count) \(count == 1 ? "item" : "items"). Deleting it will not delete the items themselves, but once unpinned they will be cleaned up automatically according to your history retention policy.",
                zh: "该分类下包含 \(count) 个条目。删除分类不会删除条目本身，但解除固定后将按历史保留策略自动清理。"
            )

            let deleteButton = alert.addButton(withTitle: L10n.text("Delete Pinboard", zh: "删除分类"))
            deleteButton.hasDestructiveAction = true
            // Clear the default Return key equivalent so pressing Enter cannot trigger destructive deletion accidentally.
            deleteButton.keyEquivalent = ""

            let cancelButton = alert.addButton(withTitle: L10n.text("Cancel", zh: "取消"))
            cancelButton.keyEquivalent = "\u{1b}"

            alert.window.level = NSWindow.Level(rawValue: Theme.toastWindowLevel.rawValue + 1)
            NSApp.activate(ignoringOtherApps: true)
            let response = alert.runModal()
            if isPanelShown && panel.isVisible {
                panel.makeKey()
            }
            guard response == .alertFirstButtonReturn else { return }
        }

        do {
            try store.deletePinboard(id: targetPinboard.id)
            if scope == .pinboard(targetPinboard.id) {
                scope = .history
            }
            reloadData(preserveSelection: false)
            showToast(L10n.text("Deleted \"\(targetPinboard.name)\"", zh: "已删除「\(targetPinboard.name)」"))
        } catch {
            showToast(L10n.text("Delete failed: \(error.localizedDescription)", zh: "删除失败：\(error.localizedDescription)"))
        }
    }

    @objc private func ctxIgnoreApp(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? ClipboardItem,
              let bundleID = item.sourceBundleID, !bundleID.isEmpty else { return }
        let name = item.sourceAppName ?? bundleID
        var added = false
        let updated = store.updateSettings { current in
            if !current.excludedApps.contains(where: { $0.bundleID == bundleID }) {
                current.excludedApps.append(ExcludedApp(bundleID: bundleID, displayName: name))
                added = true
            }
        }
        settings = updated
        showToast(added ? L10n.text("Ignored \(name)", zh: "已忽略 \(name)") : L10n.text("Already ignored", zh: "已在忽略列表中"))
    }

    @objc private func ctxRevealInFinder(_ sender: NSMenuItem) {
        guard let paths = sender.representedObject as? [String] else { return }
        let urls = paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else {
            showToast(L10n.text("File not found on disk", zh: "磁盘上找不到该文件"))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: - NSSearchFieldDelegate

    public func controlTextDidBeginEditing(_ obj: Notification) {
        guard obj.object as? NSSearchField === searchField else { return }
        updateSearchPillFocusState()
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSSearchField === searchField else { return }
        updateSearchPillFocusState()
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSSearchField === searchField else { return }
        cancelPendingSearchDebounce()
        if isInContextWindowMode {
            clearContextWindowMode()
        }

        // Refresh synchronously when the search query is cleared for instantaneous return to full results.
        if searchField.stringValue.isEmpty {
            reloadData(preserveSelection: false)
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.searchDebounceWorkItem = nil
            self.reloadData(preserveSelection: false)
        }
        searchDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.searchDebounceDelay, execute: work)
    }

    // MARK: - NSWindowDelegate & NSPopoverDelegate

    public func windowDidResignKey(_ notification: Notification) {
        // Keep the shelf open while a menu, modal alert, inline popover, or another ClipJet preview window holds focus.
        if activeMenuDepth > 0 || NSApp.modalWindow != nil {
            return
        }
        if activePopover?.isShown == true {
            return
        }
        if let keyWindow = NSApp.keyWindow, keyWindow !== panel, keyWindow.isVisible {
            return
        }
        hide()
    }

    public func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === activePopover else { return }
        activePopover = nil
        if isPanelShown && panel.isVisible {
            panel.makeKey()
            panel.makeFirstResponder(stripView)
            updateSearchPillFocusState()
        }
    }

    // MARK: - Event Monitors & Keyboard Handling

    /// Installs keyboard and lightweight outside-click monitors while the shelf is visible.
    private func installEventMonitorsIfNeeded() {
        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                // Local event monitors always execute on the main thread; return a Sendable Bool from assumeIsolated
                // so non-Sendable NSEvent never crosses the isolation boundary as a return value.
                let shouldConsume = MainActor.assumeIsolated {
                    self.handleKeyEvent(event) == nil
                }
                return shouldConsume ? nil : event
            }
        }

        // Global monitor detects clicks in other applications, desktop, or menu bar outside the shelf.
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                let clickPoint = NSEvent.mouseLocation
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.handleMouseDownOutsideShelf(at: clickPoint, localWindow: nil)
                    }
                }
            }
        }

        // Local monitor handles in-process clicks that fall outside `panel.frame` (excluding popovers, menus, and auxiliary windows).
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                let clickPoint = NSEvent.mouseLocation
                let targetWindow = event.window
                MainActor.assumeIsolated {
                    self?.handleMouseDownOutsideShelf(at: clickPoint, localWindow: targetWindow)
                }
                return event
            }
        }
    }

    /// Uninstalls all keyboard and mouse monitors immediately when the shelf hides (zero idle overhead).
    private func removeEventMonitors() {
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
    }

    /// Evaluates whether a mouse-down outside the shelf should dismiss the panel,
    /// honoring active popovers, menus, modal alerts, and exempted auxiliary windows (such as Paste Stack).
    /// - Parameters:
    ///   - screenPoint: Click position in global screen coordinates.
    ///   - localWindow: Target `NSWindow` for in-process clicks, or `nil` for global outside-app clicks.
    /// - Returns: `true` if the shelf should hide in response to this click; `false` if exempted.
    func shouldDismissForOutsideClick(at screenPoint: NSPoint, localWindow: NSWindow?) -> Bool {
        if panel.frame.contains(screenPoint) {
            return false
        }

        if shouldIgnoreOutsideClick?(screenPoint, localWindow) == true {
            return false
        }

        if let popover = activePopover, popover.isShown,
           let popoverWindow = popover.contentViewController?.view.window,
           popoverWindow.frame.contains(screenPoint) {
            return false
        }

        if let localWindow {
            if localWindow === panel
                || localWindow === activePopover?.contentViewController?.view.window
                || localWindow.level.rawValue >= NSWindow.Level.popUpMenu.rawValue
                || (localWindow.isVisible && localWindow.canBecomeKey) {
                return false
            }
        }

        return true
    }

    /// Closes the shelf when a mouse-down lands outside `panel.frame` and outside any active popover, menu, modal alert, or exempted window.
    /// - Parameters:
    ///   - screenPoint: Click position in global screen coordinates.
    ///   - localWindow: Target `NSWindow` for in-process clicks, or `nil` for global outside-app clicks.
    private func handleMouseDownOutsideShelf(at screenPoint: NSPoint, localWindow: NSWindow?) {
        guard isPanelShown, panel.isVisible else { return }
        guard activeMenuDepth == 0, NSApp.modalWindow == nil else { return }
        if RunLoop.current.currentMode == .eventTracking { return }

        guard shouldDismissForOutsideClick(at: screenPoint, localWindow: localWindow) else {
            return
        }

        hide()
    }

    private var isSearchFieldFocused: Bool {
        guard let responder = panel.firstResponder else { return false }
        if responder === searchField {
            return true
        }
        if let editor = searchField.currentEditor(), responder === editor {
            return true
        }
        if let textView = responder as? NSTextView,
           textView.isFieldEditor,
           textView.delegate === searchField {
            return true
        }
        return false
    }

    /// True when the search field, its field editor, or any `NSText`/`NSTextView` responder is actively editing text.
    private var isAnyTextEditingActive: Bool {
        if isSearchFieldFocused {
            return true
        }
        if let responder = panel.firstResponder, responder is NSText {
            return true
        }
        if let keyResponder = NSApp.keyWindow?.firstResponder, keyResponder is NSText {
            return true
        }
        return false
    }

    /// True when the search field's active field editor holds uncommitted IME composition text (e.g. Chinese Pinyin).
    private var isSearchFieldComposingIME: Bool {
        guard isSearchFieldFocused else { return false }
        if let textView = searchField.currentEditor() as? NSTextView {
            return textView.hasMarkedText()
        }
        if let inputClient = panel.firstResponder as? NSTextInputClient {
            return inputClient.hasMarkedText()
        }
        return false
    }

    /// Determines whether an unmodified/Shift key event on the card strip should focus `searchField`
    /// and pass through to AppKit's text/IME input pipeline instead of being treated as a navigation or function key.
    /// - Parameters:
    ///   - keyCode: Virtual key code from `NSEvent`.
    ///   - modifiers: Filtered modifier flags (`.command`, `.shift`, `.option`, `.control`).
    ///   - rawModifiers: Full `NSEvent.ModifierFlags` used to exclude `.function` keys (arrows, F1–F20, Home/End).
    ///   - characters: `event.characters` string, if present.
    ///   - charactersIgnoringModifiers: Optional fallback for dead-key sequences.
    /// - Returns: `true` when the keystroke represents printable text/IME input.
    public static func shouldTriggerTypeToSearch(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        rawModifiers: NSEvent.ModifierFlags,
        characters: String?,
        charactersIgnoringModifiers: String? = nil
    ) -> Bool {
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        if rawModifiers.contains(.function) { return false }

        // Exclude structural, editing, and navigation key codes even if a keyboard layout omits `.function`.
        let excludedKeyCodes: Set<UInt16> = [36, 48, 49, 51, 53, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126]
        if excludedKeyCodes.contains(keyCode) { return false }

        let candidate = (characters?.isEmpty == false ? characters : charactersIgnoringModifiers) ?? ""
        guard !candidate.isEmpty else { return false }

        return candidate.unicodeScalars.allSatisfy { scalar in
            if CharacterSet.controlCharacters.contains(scalar) {
                return false
            }
            // Reject macOS NSEvent function-key scalars in the Unicode Private Use Area (0xF700...0xF8FF).
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
                return false
            }
            return true
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        // Never steal typing/IME events while an inline popover is open; forward Edit shortcuts when app is inactive.
        if activePopover?.isShown == true {
            if StandardMainMenu.forwardKeyEquivalentIfInactive(event) {
                return nil
            }
            return event
        }
        // Only intercept events targeting the shelf panel itself so auxiliary windows handle typing normally.
        guard isVisible, event.window === panel else { return event }

        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // While an IME composition (e.g., Chinese/Japanese Pinyin) has marked text, pass Return, Esc, Space,
        // Tab, arrows, digits, and Backspace straight to NSTextInputContext without hijacking them.
        if isSearchFieldComposingIME && !mods.contains(.command) && !mods.contains(.control) {
            return event
        }

        // Pass Backspace, Forward Delete, Option+Delete, and Cmd+Delete directly to active text editors — never delete cards.
        if (keyCode == 51 || keyCode == 117) && isAnyTextEditingActive {
            return event
        }

        // Esc ladder: clear non-empty search -> clear filter chips / exit context window -> collapse multi-select -> close shelf.
        if keyCode == 53 {
            if !searchField.stringValue.isEmpty {
                cancelPendingSearchDebounce()
                searchField.stringValue = ""
                if isSearchFieldFocused {
                    panel.makeFirstResponder(stripView)
                    updateSearchPillFocusState()
                }
                reloadData(preserveSelection: false)
                return nil
            }
            if !activeTypes.isEmpty || activeDateRange != .all || activeSourceBundleID != nil || isInContextWindowMode {
                cancelPendingSearchDebounce()
                activeTypes.removeAll()
                activeDateRange = .all
                activeSourceBundleID = nil
                clearContextWindowMode()
                if isSearchFieldFocused {
                    panel.makeFirstResponder(stripView)
                    updateSearchPillFocusState()
                }
                reloadData(preserveSelection: false)
                return nil
            }
            if selectedIDs.count > 1 {
                if items.indices.contains(activeIndex) {
                    selectedIDs = [items[activeIndex].id]
                    selectionAnchorIndex = activeIndex
                    updateSelectionSummary()
                    stripView.refreshVisibleSelectionStates(in: stripScrollView.contentView.bounds)
                }
                return nil
            }
            hide()
            return nil
        }

        // ⌘Q uses the same confirmation dialog as the toolbar Quit button to prevent accidental termination.
        if mods == .command && chars == "q" {
            handleQuitApp()
            return nil
        }

        // ⌘Z restores pending soft-deleted cards when no text input is actively being edited.
        if mods == .command && chars == "z" && !isAnyTextEditingActive {
            if !pendingDeletionIDs.isEmpty {
                undoPendingDeletions()
                return nil
            }
        }

        // ⌘F focuses the search bar.
        if mods == .command && chars == "f" {
            panel.makeFirstResponder(searchField)
            searchField.selectText(nil)
            updateSearchPillFocusState()
            return nil
        }

        // ⌘Y always opens Quick Look regardless of focus.
        if mods == .command && chars == "y" {
            flushPendingSearchIfNeeded()
            openQuickLookForSelected()
            return nil
        }

        // ⌘P opens pinboard assignment menu anchored on selected card.
        if mods == .command && chars == "p" {
            flushPendingSearchIfNeeded()
            showPinboardMenuOnSelectedCard()
            return nil
        }

        // ⌘⇧S appends selected item(s) to Paste Stack.
        if mods == [.command, .shift] && chars == "s" {
            flushPendingSearchIfNeeded()
            addSelectedToStack()
            return nil
        }

        // ⌘[ and ⌘] cycle pinboard tabs.
        if mods == .command && chars == "[" {
            cycleTab(delta: -1)
            return nil
        }
        if mods == .command && chars == "]" {
            cycleTab(delta: 1)
            return nil
        }

        // ⌘1–⌘9 instant paste visible slot 0–8.
        if mods == .command, let digit = Int(chars), (1...9).contains(digit) {
            flushPendingSearchIfNeeded()
            let base = stripView.firstVisibleIndex(in: stripScrollView.contentView.bounds)
            let targetIndex = base + (digit - 1)
            if items.indices.contains(targetIndex) {
                moveSelection(to: targetIndex, extending: false)
                pasteSelectedItems(plainTextOnly: settings.alwaysPastePlainText)
            }
            return nil
        }

        // ⌘C copies selected card(s) without dismissing the shelf (let search field copy selected text if focused).
        if mods == .command && chars == "c" {
            if isSearchFieldFocused, let editor = searchField.currentEditor(), editor.selectedRange.length > 0 {
                return event
            }
            flushPendingSearchIfNeeded()
            copySelectedItems(plainTextOnly: false)
            return nil
        }

        // ⌘Delete / ⌘Forward Delete soft-deletes selected card(s) only when no text input is actively being edited.
        if mods == .command && (keyCode == 51 || keyCode == 117) {
            flushPendingSearchIfNeeded()
            deleteSelectedItems()
            return nil
        }

        // Return / Keypad Enter flushes any debounced search synchronously before pasting selected card(s).
        if keyCode == 36 || keyCode == 76 {
            flushPendingSearchIfNeeded()
            if mods.contains(.shift) {
                pasteSelectedItems(plainTextOnly: true)
            } else {
                pasteSelectedItems(plainTextOnly: settings.alwaysPastePlainText)
            }
            return nil
        }

        // Move focus from search field down to the card strip with Tab or Down Arrow.
        if isSearchFieldFocused && (keyCode == 48 || keyCode == 125) && mods.isEmpty {
            flushPendingSearchIfNeeded()
            panel.makeFirstResponder(stripView)
            updateSearchPillFocusState()
            return nil
        }

        // Space opens Quick Look when the strip is focused or when the search query is empty.
        if keyCode == 49 && mods.isEmpty {
            if !isSearchFieldFocused || searchField.stringValue.isEmpty {
                flushPendingSearchIfNeeded()
                openQuickLookForSelected()
                return nil
            }
            return event
        }

        // Left / Right / Home / End navigate cards when strip is focused (or with Shift for multi-select).
        if !isAnyTextEditingActive {
            let extending = mods.contains(.shift)
            switch keyCode {
            case 123: // Left arrow
                flushPendingSearchIfNeeded()
                moveSelection(to: activeIndex - 1, extending: extending)
                return nil
            case 124: // Right arrow
                flushPendingSearchIfNeeded()
                moveSelection(to: activeIndex + 1, extending: extending)
                return nil
            case 115: // Home
                flushPendingSearchIfNeeded()
                moveSelection(to: 0, extending: extending)
                return nil
            case 119: // End
                flushPendingSearchIfNeeded()
                moveSelection(to: items.count - 1, extending: extending)
                return nil
            case 51, 117: // Bare Delete / Forward Delete disabled to prevent accidental deletion on extra backspaces
                return nil
            default:
                break
            }

            // Type-to-search: focus `searchField` with caret at the end and pass the original NSEvent through
            // AppKit's responder chain so Chinese/Japanese IMEs receive the very first keystroke natively.
            if Self.shouldTriggerTypeToSearch(
                keyCode: keyCode,
                modifiers: mods,
                rawModifiers: event.modifierFlags,
                characters: event.characters,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers
            ) {
                panel.makeFirstResponder(searchField)
                if let editor = searchField.currentEditor() {
                    let end = (searchField.stringValue as NSString).length
                    editor.selectedRange = NSRange(location: end, length: 0)
                }
                updateSearchPillFocusState()
                return event
            }
        }

        return event
    }

    // MARK: - Multi-Monitor Frame Math

    /// Resolves the target screen using `preferredScreenProvider` first before falling back to the display under the cursor.
    private func resolvedTargetScreen() -> NSScreen? {
        preferredScreenProvider?() ?? screenContainingMouse()
    }

    /// Re-positions and re-layouts the visible shelf immediately when screen resolution, Dock bounds, or displays change.
    private func handleScreenParametersChanged() {
        guard isPanelShown || panel.isVisible else { return }
        let screens = NSScreen.screens
        let activeScreen: NSScreen?
        if let current = panel.screen, screens.contains(current) {
            activeScreen = current
        } else if let preferred = resolvedTargetScreen(), screens.contains(preferred) {
            activeScreen = preferred
        } else {
            activeScreen = NSScreen.main ?? screens.first
        }
        guard let activeScreen else { return }
        let targetFrame = visiblePanelFrame(on: activeScreen)
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
        }
        layoutShelfContent(updateStrip: true)
    }

    private func screenContainingMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func visiblePanelFrame(on screen: NSScreen) -> NSRect {
        let dims = Theme.cardDimensions(for: settings.cardSize)
        let extraBannerH: CGFloat = isAccessibilityBannerVisible ? (Self.accessibilityBannerHeight + 1) : 0
        let panelHeight = dims.panelHeight + extraBannerH
        let visible = screen.visibleFrame
        let originY = settings.shelfEdge == .bottom
            ? visible.minY
            : (visible.maxY - panelHeight)
        return NSRect(x: visible.minX, y: originY, width: visible.width, height: panelHeight)
    }
}
