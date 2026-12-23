import AppKit
import ClipJetCore
import ClipJetSystem
import Foundation
import QuartzCore

/// Borderless, non-activating floating panel that accepts key focus without stealing active-app status
/// from the destination application targeted by direct paste.
private final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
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
    var onAcceptItemIDsDrop: (([Int64]) -> Bool)? {
        didSet {
            if onAcceptItemIDsDrop != nil {
                registerForDraggedTypes([CardView.itemIDsPasteboardType])
            } else {
                unregisterDraggedTypes()
            }
        }
    }

    private let dotView = NSView()
    private let centerIconView = NonInteractiveIconView()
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

            if isDropTargeted {
                let dropColor = dropHighlightColor ?? dotColor ?? activeBackground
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
                layer?.borderWidth = 0.5
                layer?.borderColor = NSColor.white.withAlphaComponent(isDark ? 0.16 : 0.22).cgColor
                layer?.shadowOpacity = isDark ? 0.14 : 0.06
            } else if isHovered {
                layer?.backgroundColor = Theme.pillHoverColor.cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = Theme.cardHoverBorderColor.cgColor
                layer?.shadowOpacity = 0
            } else {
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
    var onAcceptItemIDsDrop: (([Int64]) -> Bool)? {
        didSet {
            if onAcceptItemIDsDrop != nil {
                registerForDraggedTypes([CardView.itemIDsPasteboardType])
            } else {
                unregisterDraggedTypes()
            }
        }
    }

    private var isHovered: Bool = false
    private var isDropTargeted: Bool = false
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .regularSquare
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        updateHoverStyle()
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
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            if animated {
                CATransaction.setAnimationDuration(0.11)
            } else {
                CATransaction.setDisableActions(true)
            }
            if isDropTargeted {
                let accent = NSColor.controlAccentColor
                layer?.backgroundColor = accent.withAlphaComponent(0.20).cgColor
                layer?.borderWidth = 1.5
                layer?.borderColor = accent.cgColor
            } else {
                layer?.backgroundColor = isHovered ? Theme.pillHoverColor.cgColor : NSColor.clear.cgColor
                layer?.borderWidth = 0
                layer?.borderColor = nil
            }
            CATransaction.commit()
            contentTintColor = isDropTargeted ? NSColor.controlAccentColor : (isHovered ? hoverTintColor : baseTintColor)
        }
    }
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

    var onConfigureCard: ((CardView, Int, Int?) -> Void)?
    var onSelectionUpdateCard: ((CardView, Int, Int?) -> Void)?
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

    func updateLayout(itemCount: Int, cardWidth: CGFloat, cardHeight: CGFloat, stripHeight: CGFloat, preserveCells: Bool) {
        self.itemCount = itemCount
        self.cardWidth = cardWidth
        self.cardHeight = cardHeight
        self.verticalCenterInset = max(10, (stripHeight - cardHeight) * 0.5)

        let totalWidth = totalContentWidth(for: itemCount)
        let targetFrame = NSRect(x: 0, y: 0, width: max(totalWidth, enclosingScrollView?.contentView.bounds.width ?? 0), height: stripHeight)
        if frame != targetFrame {
            frame = targetFrame
        }

        if !preserveCells {
            recycleAll()
        }
        reloadVisibleCards(in: enclosingScrollView?.contentView.bounds ?? bounds, forceReconfigure: !preserveCells)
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
            card.prepareForReuse()
            card.removeFromSuperview()
            reusablePool.append(card)
        }
        visibleCards.removeAll(keepingCapacity: true)
        lastBufferedRange = nil
    }
}

/// Inline popover controller for creating, renaming, recoloring, or deleting a user pinboard.
@MainActor
private final class PinboardEditorViewController: NSViewController, NSTextFieldDelegate {
    private let existingPinboard: Pinboard?
    private let onSave: (String, PinboardColor) -> Void
    private let onDelete: (() -> Void)?
    private let onClose: () -> Void

    private let nameField = NSTextField()
    private var selectedColor: PinboardColor
    private var swatchButtons: [PinboardColor: NSButton] = [:]

    init(
        pinboard: Pinboard?,
        onSave: @escaping (String, PinboardColor) -> Void,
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
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: existingPinboard == nil ? 142 : 172))
        self.view = root

        let heading = NSTextField(labelWithString: existingPinboard == nil ? L10n.text("New Pinboard", zh: "新建分类") : L10n.text("Edit Pinboard", zh: "编辑分类"))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.frame = NSRect(x: 16, y: root.bounds.height - 30, width: 248, height: 18)
        root.addSubview(heading)

        nameField.placeholderString = L10n.text("Pinboard name", zh: "分类名称")
        nameField.stringValue = existingPinboard?.name ?? ""
        nameField.delegate = self
        nameField.frame = NSRect(x: 16, y: root.bounds.height - 62, width: 248, height: 24)
        root.addSubview(nameField)

        var x: CGFloat = 16
        let swatchY = root.bounds.height - 96
        for color in PinboardColor.allCases {
            let button = NSButton(frame: NSRect(x: x, y: swatchY, width: 24, height: 24))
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
            x += 32
        }
        updateSwatchSelection()

        let saveButton = NSButton(title: existingPinboard == nil ? L10n.text("Create", zh: "创建") : L10n.text("Save", zh: "保存"), target: self, action: #selector(handleSave))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.frame = NSRect(x: 192, y: 12, width: 72, height: 28)
        root.addSubview(saveButton)

        let cancelButton = NSButton(title: L10n.text("Cancel", zh: "取消"), target: self, action: #selector(handleCancel))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: 114, y: 12, width: 72, height: 28)
        root.addSubview(cancelButton)

        if onDelete != nil {
            let deleteButton = NSButton(title: L10n.text("Delete Pinboard", zh: "删除分类"), target: self, action: #selector(handleDelete))
            deleteButton.bezelStyle = .rounded
            deleteButton.contentTintColor = .systemRed
            deleteButton.frame = NSRect(x: 16, y: 44, width: 128, height: 24)
            root.addSubview(deleteButton)
        }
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

    @objc private func handleSave() {
        let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            NSSound.beep()
            return
        }
        onSave(trimmed, selectedColor)
        onClose()
    }

    @objc private func handleCancel() {
        onClose()
    }

    @objc private func handleDelete() {
        onDelete?()
        onClose()
    }
}

/// Inline popover controller providing a monospaced editor for modifying text, code, or link items in place.
@MainActor
private final class TextEditorViewController: NSViewController {
    private let initialText: String
    private let itemTitle: String
    private let onSave: (String) -> Void
    private let onClose: () -> Void
    private let textView = NSTextView()

    init(title: String, initialText: String, onSave: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.itemTitle = title
        self.initialText = initialText
        self.onSave = onSave
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
        self.view = root

        let heading = NSTextField(labelWithString: L10n.text("Edit — \(itemTitle)", zh: "编辑 — \(itemTitle)"))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        heading.frame = NSRect(x: 16, y: 230, width: 388, height: 18)
        root.addSubview(heading)

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 50, width: 388, height: 172))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.string = initialText
        textView.frame = NSRect(x: 0, y: 0, width: 388, height: 172)
        scroll.documentView = textView
        root.addSubview(scroll)

        let hint = NSTextField(labelWithString: L10n.text("⌘↩ Save", zh: "⌘↩ 保存"))
        hint.font = .systemFont(ofSize: 11, weight: .regular)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 16, y: 18, width: 120, height: 16)
        root.addSubview(hint)

        let saveButton = NSButton(title: L10n.text("Save", zh: "保存"), target: self, action: #selector(handleSave))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.keyEquivalentModifierMask = .command
        saveButton.frame = NSRect(x: 332, y: 12, width: 72, height: 28)
        root.addSubview(saveButton)

        let cancelButton = NSButton(title: L10n.text("Cancel", zh: "取消"), target: self, action: #selector(handleCancel))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: 254, y: 12, width: 72, height: 28)
        root.addSubview(cancelButton)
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

    @objc private func handleSave() {
        onSave(textView.string)
        onClose()
    }

    @objc private func handleCancel() {
        onClose()
    }
}

/// Compact inline popover for renaming a clipboard card without blocking the non-activating shelf.
@MainActor
private final class RenameItemViewController: NSViewController, NSTextFieldDelegate {
    private let initialTitle: String
    private let onSave: (String?) -> Void
    private let onClose: () -> Void
    private let field = NSTextField()

    init(initialTitle: String, onSave: @escaping (String?) -> Void, onClose: @escaping () -> Void) {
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
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 108))
        self.view = root

        let heading = NSTextField(labelWithString: L10n.text("Rename Item", zh: "重命名条目"))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.frame = NSRect(x: 16, y: 78, width: 248, height: 18)
        root.addSubview(heading)

        field.placeholderString = L10n.text("Custom title (blank to reset)", zh: "自定义标题（留空恢复默认）")
        field.stringValue = initialTitle
        field.delegate = self
        field.frame = NSRect(x: 16, y: 46, width: 248, height: 24)
        root.addSubview(field)

        let saveButton = NSButton(title: L10n.text("Save", zh: "保存"), target: self, action: #selector(handleSave))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.frame = NSRect(x: 192, y: 10, width: 72, height: 28)
        root.addSubview(saveButton)

        let cancelButton = NSButton(title: L10n.text("Cancel", zh: "取消"), target: self, action: #selector(handleCancel))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: 114, y: 10, width: 72, height: 28)
        root.addSubview(cancelButton)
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

    @objc private func handleSave() {
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        onSave(trimmed.isEmpty ? nil : trimmed)
        onClose()
    }

    @objc private func handleCancel() {
        onClose()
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
    /// Invoked to surface brief notifications outside the shelf when the panel is hidden.
    public var onToast: ((String) -> Void)?

    private let store: ClipJetStore
    private let pasteService: PasteService
    private let watcher: PasteboardWatcher
    private let thumbCache: ImageThumbCache

    private let panel: ShelfPanel
    private let visualEffectView = NSVisualEffectView()
    private let outerEdgeBorder = NSView()
    private let outerEdgeHighlight = NSView()

    // Top bar chrome
    private let topBarView = NSView()
    private let searchPillContainer = NSView()
    private let searchField = NSSearchField()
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
    private var typeChipButtons: [ClipboardItemType?: PillButton] = [:]
    private let filterSeparator = NSView()
    private let datePopup = FilterPopUpButton(frame: .zero, pullsDown: false)
    private let appPopup = FilterPopUpButton(frame: .zero, pullsDown: false)
    private let jumpToHistoryButton = NSButton(title: "", target: nil, action: nil)
    private let resetFiltersButton = NSButton(title: "", target: nil, action: nil)
    private let filterDivider = NSView()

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

    // Floating toast HUD
    private let toastView = NSView()
    private let toastLabel = NSTextField(labelWithString: "")
    private var toastDismissWorkItem: DispatchWorkItem?

    // Popovers and transient menus
    private var activePopover: NSPopover?

    // Event monitors (installed while shelf is visible; cleaned up strictly in hide() and deinit)
    nonisolated(unsafe) private var localKeyMonitor: Any?
    nonisolated(unsafe) private var globalMouseMonitor: Any?
    nonisolated(unsafe) private var localMouseMonitor: Any?
    nonisolated(unsafe) private var boundsObserver: NSObjectProtocol?
    nonisolated(unsafe) private var menuBeginObserver: NSObjectProtocol?
    nonisolated(unsafe) private var menuEndObserver: NSObjectProtocol?
    private var activeMenuDepth: Int = 0

    // Runtime state
    private var settings: AppSettings
    private var isPanelShown: Bool = false
    private var isUpdatingLayout: Bool = false
    private weak var previousActiveApp: NSRunningApplication?
    private var items: [ClipboardItem] = []
    private var pinboards: [Pinboard] = []
    private var appFacets: [SourceAppFacet] = []
    private var lastTabSignature: (pinboards: [Pinboard], isChinese: Bool)?
    private var lastAppFacetsSignature: (facets: [SourceAppFacet], isChinese: Bool)?
    private var filterPopupsStartX: CGFloat = 0
    private var scope: ShelfScope = .history
    private var activeTypes: Set<ClipboardItemType> = []
    private var activeDateRange: DateRangeFilter = .all
    private var activeSourceBundleID: String?
    private var activeIndex: Int = 0
    private var selectionAnchorIndex: Int = 0
    private var selectedIDs: Set<Int64> = []
    private var animationGeneration: UInt64 = 0

    private static let slideAnimationKey = "clipjet.shelf.slide"

    /// True while the floating shelf drawer is visible on screen.
    public var isVisible: Bool {
        isPanelShown && panel.isVisible
    }

    /// Creates a shelf controller wired to ClipJet's persistent store, paste service, watcher, and thumbnail cache.
    /// - Parameters:
    ///   - store: Central SQLite + blob store.
    ///   - pasteService: Service writing payloads and synthesizing `⌘V`.
    ///   - watcher: Pasteboard watcher notified of ClipJet-initiated writes.
    ///   - thumbCache: Shared thumbnail image cache.
    public init(
        store: ClipJetStore,
        pasteService: PasteService,
        watcher: PasteboardWatcher,
        thumbCache: ImageThumbCache
    ) {
        self.store = store
        self.pasteService = pasteService
        self.watcher = watcher
        self.thumbCache = thumbCache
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

    /// Displays the shelf anchored to the screen currently containing the mouse cursor,
    /// always selecting the newest entry at the leading edge (`x = 0`) and animating via GPU layer compositing.
    public func show() {
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousActiveApp = frontmost
        }

        settings = store.settings()
        applyAppearanceToChrome(rebuildTabs: false)

        guard let targetScreen = screenContainingMouse() else { return }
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

        // Stage 2: Force selection to newest entry (index 0) and reset horizontal scroll to x = 0 before binding visible cards.
        reloadDataInternal(preserveSelection: false, resetScrollToLeading: true)
        activeIndex = 0
        selectionAnchorIndex = 0
        selectedIDs = items.first.map { [$0.id] } ?? []
        stripView.scrollToLeadingEdge()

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
    }

    /// Hides the shelf gracefully, closes active popovers, and removes active keyboard and outside-click monitors.
    /// - Parameter immediate: When `true`, orders the panel out synchronously with zero delay (required before direct paste).
    public func hide(immediate: Bool = false) {
        guard isPanelShown || panel.isVisible else { return }
        // Mark hidden before closing popovers so `popoverDidClose` does not restore focus to the dismissing shelf.
        isPanelShown = false
        toastDismissWorkItem?.cancel()
        toastDismissWorkItem = nil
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

    /// Re-queries pinboards, cached source-app facets, and matching items, optionally keeping current selection.
    /// - Parameter preserveSelection: When `true`, attempts to keep the previously selected item IDs.
    public func reloadData(preserveSelection: Bool = false) {
        // Avoid rebuilding hidden cards/tabs on background clipboard captures; `show()` always loads fresh data.
        guard isPanelShown || panel.isVisible else { return }
        reloadDataInternal(preserveSelection: preserveSelection, resetScrollToLeading: !preserveSelection)
    }

    /// Performs the hot-path shelf query using zero-disk-I/O cached source-app facets and updates mounted cards.
    /// - Parameters:
    ///   - preserveSelection: When `true`, preserves existing selected item IDs if still present.
    ///   - resetScrollToLeading: When `true`, resets horizontal scroll origin to `x = 0` before mounting cards.
    private func reloadDataInternal(preserveSelection: Bool, resetScrollToLeading: Bool) {
        let previousSelected = preserveSelection ? selectedIDs : []
        let previousActiveID = preserveSelection && items.indices.contains(activeIndex) ? items[activeIndex].id : nil

        pinboards = store.pinboards()
        appFacets = store.distinctSourceApps(limit: 25)

        // Fall back to History if the active pinboard was deleted externally.
        if case .pinboard(let id) = scope, !pinboards.contains(where: { $0.id == id }) {
            scope = .history
        }

        syncPinboardTabs()
        syncAppPopup()

        let query = buildSearchQuery()
        items = store.search(query)

        if preserveSelection, !previousSelected.isEmpty {
            let validIDs = Set(items.map(\.id))
            selectedIDs = previousSelected.intersection(validIDs)
            if let prevID = previousActiveID, let idx = items.firstIndex(where: { $0.id == prevID }) {
                activeIndex = idx
                selectionAnchorIndex = idx
            } else if let firstID = selectedIDs.first, let idx = items.firstIndex(where: { $0.id == firstID }) {
                activeIndex = idx
                selectionAnchorIndex = idx
            } else {
                resetSelectionToFirst()
            }
        } else {
            resetSelectionToFirst()
        }

        updateFilterChrome()
        updateCountBadge()
        updateEmptyState()
        updateSelectionSummary()

        if resetScrollToLeading {
            stripView.scrollToLeadingEdge()
        }

        let dims = Theme.cardDimensions(for: settings.cardSize)
        stripView.updateLayout(
            itemCount: items.count,
            cardWidth: dims.width,
            cardHeight: dims.height,
            stripHeight: max(120, stripScrollView.bounds.height),
            preserveCells: false
        )
        if !items.isEmpty && !resetScrollToLeading {
            stripView.scrollItemIntoView(at: activeIndex, animated: false)
        }
    }

    /// Updates appearance mode, language, shelf edge, card size, and animation behavior immediately.
    /// - Parameter settings: Latest user preferences snapshot.
    public func applySettings(_ settings: AppSettings) {
        self.settings = settings
        lastTabSignature = nil
        lastAppFacetsSignature = nil
        applyAppearanceToChrome(rebuildTabs: false)
        applyLocalization()
        let dims = Theme.cardDimensions(for: settings.cardSize)

        if isVisible, let screen = screenContainingMouse() ?? panel.screen ?? NSScreen.main {
            let target = visiblePanelFrame(on: screen)
            if panel.frame != target {
                panel.setFrame(target, display: true)
            }
        } else {
            var frame = panel.frame
            if frame.size.height != dims.panelHeight {
                frame.size.height = dims.panelHeight
                panel.setFrame(frame, display: false)
            }
        }

        syncPinboardTabs(forceRebuild: true)
        syncAppPopup(forceRebuild: true)
        updateEmptyState()
        updateSelectionSummary()
        layoutShelfContent(updateStrip: false)

        if isPanelShown || panel.isVisible {
            // Rebind and refresh visible cards so syntax-highlighted code and rich previews immediately adopt the new palette/locale.
            stripView.updateLayout(
                itemCount: items.count,
                cardWidth: dims.width,
                cardHeight: dims.height,
                stripHeight: max(120, stripScrollView.bounds.height),
                preserveCells: false
            )
            stripView.refreshVisibleAppearances()
        }
    }

    private func applyLocalization() {
        searchField.placeholderString = L10n.text(
            "Search history… (type:code app:Safari date:today)",
            zh: "搜索历史…（支持 type:code app:Safari date:today）"
        )
        addPinboardButton.toolTip = L10n.text("New Pinboard", zh: "新建分类")
        stackButton.toolTip = L10n.text("Toggle Paste Stack", zh: "切换粘贴队列")
        settingsButton.toolTip = L10n.text("Settings", zh: "设置")
        quitButton.toolTip = L10n.text("Quit ClipJet (⌘Q)", zh: "退出 ClipJet (⌘Q)")
        jumpToHistoryButton.title = L10n.text("Jump to History", zh: "定位到历史")
        resetFiltersButton.title = L10n.text("Reset Filters", zh: "重置筛选")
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

        toastDismissWorkItem?.cancel()
        toastLabel.stringValue = message
        layoutToast()

        toastView.isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            toastView.animator().alphaValue = 1.0
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                self.toastView.animator().alphaValue = 0.0
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    self?.toastView.isHidden = true
                }
            }
        }
        toastDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    // MARK: - Panel & UI Construction

    private func configurePanel() {
        panel.level = .statusBar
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
            filterRowView.addSubview(chip)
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

        stripView.onConfigureCard = { [weak self] card, index, shortcutIndex in
            self?.configureCard(card, at: index, shortcutIndex: shortcutIndex)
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
        toastView.addSubview(toastLabel)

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
        let stripY = topBarH + 1 + filterH + 1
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

        let filterY = statusH + stripH
        filterDivider.frame = NSRect(x: 0, y: filterY, width: w, height: 0.5)
        filterRowView.frame = NSRect(x: 0, y: filterY + 1, width: w, height: filterH)

        var chipX: CGFloat = 18
        let orderedKeys: [ClipboardItemType?] = [nil, .text, .code, .link, .color, .image, .file, .richText]
        for key in orderedKeys {
            guard let chip = typeChipButtons[key] else { continue }
            let size = chip.intrinsicContentSize
            chip.frame = NSRect(x: chipX, y: (filterH - 23) * 0.5, width: size.width, height: 23)
            chipX += size.width + 6
        }

        filterSeparator.frame = NSRect(x: chipX + 4, y: 8, width: 0.5, height: filterH - 16)
        filterPopupsStartX = chipX + 14
        layoutFilterPopups()
        layoutFilterTrailingControls()

        let topDivY = filterY + 1 + filterH
        topDivider.frame = NSRect(x: 0, y: topDivY, width: w, height: 0.5)
        topBarView.frame = NSRect(x: 0, y: topDivY + 1, width: w, height: topBarH)

        let searchW = min(348, max(216, w * 0.25))
        let searchH: CGFloat = 28
        searchPillContainer.frame = NSRect(x: 18, y: (topBarH - searchH) * 0.5, width: searchW, height: searchH)
        searchField.frame = searchPillContainer.bounds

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
                preserveCells: true
            )
        }
        layoutToast()
    }

    /// Positions and sizes the date and source-app filter capsules tightly around their active titles.
    private func layoutFilterPopups() {
        let filterH = filterRowView.bounds.height
        guard filterH > 0, filterPopupsStartX > 0 else { return }

        let pillH: CGFloat = 23
        let pillY = (filterH - pillH) * 0.5

        let dateW = datePopup.preferredWidth(minWidth: 64, maxWidth: 138)
        datePopup.frame = NSRect(x: filterPopupsStartX, y: pillY, width: dateW, height: pillH)

        let appW = appPopup.preferredWidth(minWidth: 68, maxWidth: 176)
        appPopup.frame = NSRect(x: filterPopupsStartX + dateW + 7, y: pillY, width: appW, height: pillH)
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
        let labelW = min(max(120, toastLabel.intrinsicContentSize.width + 28), max(160, w - 40))
        toastView.frame = NSRect(x: (w - labelW) * 0.5, y: 34, width: labelW, height: 30)
        toastLabel.frame = NSRect(x: 0, y: 7, width: labelW, height: 16)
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
            tabContainerView.addSubview(tab)
            tabButtons.append(tab)
        }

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
        layoutFilterPopups()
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
        layoutFilterPopups()

        let hasFilters = hasAnyActiveFilter()
        resetFiltersButton.isHidden = !hasFilters
        jumpToHistoryButton.isHidden = !(scope != .history || hasFilters)
        layoutFilterTrailingControls()
    }

    private func layoutFilterTrailingControls() {
        let w = visualEffectView.bounds.width
        let filterH = filterRowView.bounds.height
        guard filterH > 0 else { return }
        var rightX = w - 18
        if !resetFiltersButton.isHidden {
            let rw: CGFloat = 92
            rightX -= rw
            resetFiltersButton.frame = NSRect(x: rightX, y: (filterH - 20) * 0.5, width: rw, height: 20)
            rightX -= 8
        }
        if !jumpToHistoryButton.isHidden {
            let jw: CGFloat = 112
            rightX -= jw
            jumpToHistoryButton.frame = NSRect(x: rightX, y: (filterH - 20) * 0.5, width: jw, height: 20)
        }
    }

    private func hasAnyActiveFilter() -> Bool {
        !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !activeTypes.isEmpty
            || activeDateRange != .all
            || activeSourceBundleID != nil
    }

    private func buildSearchQuery() -> SearchQuery {
        var base = SearchQuery(
            types: activeTypes,
            sourceBundleID: activeSourceBundleID,
            dateRange: activeDateRange,
            limit: 500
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
        if count >= 1_000 {
            countLabel.stringValue = String(format: "%.1fk", Double(count) / 1_000.0)
        } else {
            countLabel.stringValue = "\(count)"
        }
        let badgeW = max(32, countLabel.intrinsicContentSize.width + 16)
        var f = countBadgeView.frame
        let rightEdge = f.maxX
        f.size.width = badgeW
        f.origin.x = rightEdge - badgeW
        countBadgeView.frame = f
        countLabel.frame = NSRect(x: 0, y: 3, width: badgeW, height: 15)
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

    private func configureCard(_ card: CardView, at index: Int, shortcutIndex: Int?) {
        guard items.indices.contains(index) else { return }
        let item = items[index]
        let activePinID: Int64?
        if case .pinboard(let pinID) = scope {
            activePinID = pinID
        } else {
            activePinID = nil
        }

        card.configure(
            item: item,
            shortcutIndex: shortcutIndex,
            isSelected: index == activeIndex,
            isMultiSelected: selectedIDs.contains(item.id) && selectedIDs.count > 1,
            pinboards: pinboards,
            thumbCache: thumbCache,
            store: store,
            activePinboardID: activePinID
        )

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

    private func moveSelection(to newIndex: Int, extending: Bool) {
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

        let targetApp = previousActiveApp
        let directPaste = settings.directPasteEnabled
        let playSound = settings.soundEffectsEnabled
        // Order out synchronously before reactivating targetApp so ClipJet never eats the synthetic Cmd+V.
        hide(immediate: true)

        if targets.count == 1, let item = targets.first {
            guard let payload = store.materialize(itemID: item.id) else { return }
            pasteService.paste(
                payload,
                plainTextOnly: plainTextOnly,
                directPaste: directPaste,
                targetApp: targetApp,
                playSound: playSound
            ) { [weak self] outcome in
                Task { @MainActor in
                    self?.reportPasteOutcome(outcome, plainText: plainTextOnly)
                }
            }
        } else {
            let payloads = targets.compactMap { store.materialize(itemID: $0.id) }
            guard !payloads.isEmpty else { return }
            pasteService.pasteCombined(
                payloads,
                separator: "\n",
                directPaste: directPaste,
                targetApp: targetApp,
                playSound: playSound
            ) { [weak self] outcome in
                Task { @MainActor in
                    self?.reportPasteOutcome(outcome, plainText: true)
                }
            }
        }
    }

    private func reportPasteOutcome(_ outcome: PasteOutcome, plainText: Bool) {
        switch outcome {
        case .pastedDirectly:
            break
        case .copiedOnlyNoAccessibility:
            onToast?(L10n.text("Copied (enable Accessibility for direct paste)", zh: "已复制（开启辅助功能权限后可直接粘贴）"))
        case .copiedOnlyDisabled:
            onToast?(plainText ? L10n.text("Copied as plain text", zh: "已复制为纯文本") : L10n.text("Copied", zh: "已复制"))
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

    private func handleDropItemsToStack(_ ids: [Int64]) -> Bool {
        guard !ids.isEmpty else { return false }
        do {
            for id in ids {
                _ = try store.pushToStack(itemID: id)
            }
            let message = ids.count == 1
                ? L10n.text("Added to Paste Stack", zh: "已加入粘贴队列")
                : L10n.text("Added \(ids.count) items to Paste Stack", zh: "已将 \(ids.count) 项加入粘贴队列")
            showToast(message)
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

    private func deleteSelectedItems() {
        let targets = orderedSelectedItems()
        guard !targets.isEmpty else { return }
        let ids = targets.map(\.id)
        let deletedIndex = activeIndex

        do {
            try store.deleteItems(ids: ids)
            reloadDataInternal(preserveSelection: false, resetScrollToLeading: false)
            if !items.isEmpty {
                moveSelection(to: min(deletedIndex, items.count - 1), extending: false)
            }
            showToast(ids.count == 1 ? L10n.text("Deleted", zh: "已删除") : L10n.text("Deleted \(ids.count) items", zh: "已删除 \(ids.count) 项"))
        } catch {
            showToast(L10n.text("Delete failed: \(error.localizedDescription)", zh: "删除失败：\(error.localizedDescription)"))
        }
    }

    private func addSelectedToStack() {
        let targets = orderedSelectedItems()
        guard !targets.isEmpty else { return }
        do {
            for item in targets {
                _ = try store.pushToStack(itemID: item.id)
            }
            showToast(targets.count == 1 ? L10n.text("Added to Paste Stack", zh: "已加入粘贴队列") : L10n.text("Added \(targets.count) items to Paste Stack", zh: "已将 \(targets.count) 项加入粘贴队列"))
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
        scope = scopes[nextIdx]
        reloadData(preserveSelection: false)
    }

    private func jumpToHistory(for item: ClipboardItem?) {
        let targetID = item?.id ?? orderedSelectedItems().first?.id
        scope = .history
        activeTypes.removeAll()
        activeDateRange = .all
        activeSourceBundleID = nil
        searchField.stringValue = ""
        reloadData(preserveSelection: false)

        if let targetID, let idx = items.firstIndex(where: { $0.id == targetID }) {
            moveSelection(to: idx, extending: false)
            showToast(L10n.text("Located in History", zh: "已在历史中定位"))
        }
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
            onSave: { [weak self, weak popover] name, color in
                guard let self else { return }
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
                } catch {
                    self.showToast(L10n.text("Pinboard error: \(error.localizedDescription)", zh: "分类操作失败：\(error.localizedDescription)"))
                }
                popover?.close()
            },
            onDelete: pinboard.map { existing in
                { [weak self, weak popover] in
                    guard let self else { return }
                    do {
                        try self.store.deletePinboard(id: existing.id)
                        if self.scope == .pinboard(existing.id) {
                            self.scope = .history
                        }
                        self.reloadData(preserveSelection: false)
                        self.showToast(L10n.text("Deleted \"\(existing.name)\"", zh: "已删除「\(existing.name)」"))
                    } catch {
                        self.showToast(L10n.text("Delete failed: \(error.localizedDescription)", zh: "删除失败：\(error.localizedDescription)"))
                    }
                    popover?.close()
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
            preferredEdge: settings.shelfEdge == .bottom ? .maxY : .minY,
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
            onSave: { [weak self, weak popover] updated in
                guard let self else { return }
                do {
                    _ = try self.store.updateText(itemID: item.id, newText: updated)
                    self.reloadData(preserveSelection: true)
                    self.showToast(L10n.text("Saved changes", zh: "已保存修改"))
                } catch {
                    self.showToast(L10n.text("Save failed: \(error.localizedDescription)", zh: "保存失败：\(error.localizedDescription)"))
                }
                popover?.close()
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
            onSave: { [weak self, weak popover] newTitle in
                guard let self else { return }
                do {
                    _ = try self.store.renameItem(itemID: item.id, title: newTitle)
                    self.reloadData(preserveSelection: true)
                    self.showToast(newTitle == nil ? L10n.text("Title reset", zh: "已恢复默认标题") : L10n.text("Renamed", zh: "已重命名"))
                } catch {
                    self.showToast(L10n.text("Rename failed: \(error.localizedDescription)", zh: "重命名失败：\(error.localizedDescription)"))
                }
                popover?.close()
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
        let menu = makeAddToPinboardSubmenu(for: targets)
        let menuPoint = anchor is CardView
            ? NSPoint(x: 16, y: Theme.cardHeaderHeight + 4)
            : NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY)
        menu.popUp(positioning: nil, at: menuPoint, in: anchor)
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

    @objc private func handleQuitApp() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.text("Quit ClipJet?", zh: "确认退出 ClipJet？")
        alert.informativeText = L10n.text(
            "Clipboard history capture will pause until you reopen ClipJet.",
            zh: "退出后将停止监听剪贴板，重新打开 ClipJet 即可恢复。"
        )
        alert.addButton(withTitle: L10n.text("Quit", zh: "退出"))
        alert.addButton(withTitle: L10n.text("Cancel", zh: "取消"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSApp.terminate(nil)
        }
    }

    @objc private func handleTypeChipClicked(_ sender: PillButton) {
        let orderedKeys: [ClipboardItemType?] = [nil, .text, .code, .link, .color, .image, .file, .richText]
        guard orderedKeys.indices.contains(sender.tag) else { return }
        if let type = orderedKeys[sender.tag] {
            if activeTypes.contains(type) {
                activeTypes.remove(type)
            } else {
                activeTypes.insert(type)
            }
        } else {
            activeTypes.removeAll()
        }
        reloadData(preserveSelection: false)
    }

    @objc private func handleDateRangeChanged() {
        let idx = datePopup.indexOfSelectedItem
        if DateRangeFilter.allCases.indices.contains(idx) {
            activeDateRange = DateRangeFilter.allCases[idx]
        } else {
            activeDateRange = .all
        }
        reloadData(preserveSelection: false)
    }

    @objc private func handleAppFilterChanged() {
        activeSourceBundleID = appPopup.selectedItem?.representedObject as? String
        reloadData(preserveSelection: false)
    }

    @objc private func handleJumpToHistory() {
        jumpToHistory(for: nil)
    }

    @objc private func handleResetFilters() {
        searchField.stringValue = ""
        activeTypes.removeAll()
        activeDateRange = .all
        activeSourceBundleID = nil
        reloadData(preserveSelection: false)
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
        let id = num.int64Value
        do {
            try store.deletePinboard(id: id)
            if scope == .pinboard(id) {
                scope = .history
            }
            reloadData(preserveSelection: false)
            showToast(L10n.text("Pinboard deleted", zh: "分类已删除"))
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
        reloadData(preserveSelection: false)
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

    /// Closes the shelf when a mouse-down lands outside `panel.frame` and outside any active popover, menu, or modal alert.
    /// - Parameters:
    ///   - screenPoint: Click position in global screen coordinates.
    ///   - localWindow: Target `NSWindow` for in-process clicks, or `nil` for global outside-app clicks.
    private func handleMouseDownOutsideShelf(at screenPoint: NSPoint, localWindow: NSWindow?) {
        guard isPanelShown, panel.isVisible else { return }
        guard activeMenuDepth == 0, NSApp.modalWindow == nil else { return }
        if RunLoop.current.currentMode == .eventTracking { return }

        if panel.frame.contains(screenPoint) {
            return
        }

        if let popover = activePopover, popover.isShown,
           let popoverWindow = popover.contentViewController?.view.window,
           popoverWindow.frame.contains(screenPoint) {
            return
        }

        if let localWindow {
            if localWindow === panel
                || localWindow === activePopover?.contentViewController?.view.window
                || localWindow.level.rawValue >= NSWindow.Level.popUpMenu.rawValue
                || (localWindow.isVisible && localWindow.canBecomeKey) {
                return
            }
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

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        // Never steal key events (typing, Backspace, Return, Esc, arrows) while any inline popover is open.
        if activePopover?.isShown == true {
            return event
        }
        // Only intercept events targeting the shelf panel itself so auxiliary windows handle typing normally.
        guard isVisible, event.window === panel else { return event }

        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Pass Backspace, Forward Delete, Option+Delete, and Cmd+Delete directly to active text editors — never delete cards.
        if (keyCode == 51 || keyCode == 117) && isAnyTextEditingActive {
            return event
        }

        // Esc: clear search -> collapse multi-select -> close shelf.
        if keyCode == 53 {
            if !searchField.stringValue.isEmpty {
                searchField.stringValue = ""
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

        // ⌘Q quits ClipJet cleanly from the shelf (especially helpful when the menu bar icon is crowded).
        if mods == .command && chars == "q" {
            NSApp.terminate(nil)
            return nil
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
            openQuickLookForSelected()
            return nil
        }

        // ⌘P opens pinboard assignment menu anchored on selected card.
        if mods == .command && chars == "p" {
            showPinboardMenuOnSelectedCard()
            return nil
        }

        // ⌘⇧S appends selected item(s) to Paste Stack.
        if mods == [.command, .shift] && chars == "s" {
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
            copySelectedItems(plainTextOnly: false)
            return nil
        }

        // ⌘Delete deletes selected card(s) only when no text input is actively being edited (handled above).
        if mods == .command && keyCode == 51 {
            deleteSelectedItems()
            return nil
        }

        // Return / Keypad Enter pastes selected card(s); Shift forces plain text.
        if keyCode == 36 || keyCode == 76 {
            if mods.contains(.shift) {
                pasteSelectedItems(plainTextOnly: true)
            } else {
                pasteSelectedItems(plainTextOnly: settings.alwaysPastePlainText)
            }
            return nil
        }

        // Move focus from search field down to the card strip with Tab or Down Arrow.
        if isSearchFieldFocused && (keyCode == 48 || keyCode == 125) && mods.isEmpty {
            panel.makeFirstResponder(stripView)
            updateSearchPillFocusState()
            return nil
        }

        // Space opens Quick Look when the strip is focused or when the search query is empty.
        if keyCode == 49 && mods.isEmpty {
            if !isSearchFieldFocused || searchField.stringValue.isEmpty {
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
                moveSelection(to: activeIndex - 1, extending: extending)
                return nil
            case 124: // Right arrow
                moveSelection(to: activeIndex + 1, extending: extending)
                return nil
            case 115: // Home
                moveSelection(to: 0, extending: extending)
                return nil
            case 119: // End
                moveSelection(to: items.count - 1, extending: extending)
                return nil
            case 51, 117: // Bare Delete / Forward Delete
                // Prevent accidental card deletion when a search query is present; require ⌘Delete unless search is empty.
                if searchField.stringValue.isEmpty {
                    deleteSelectedItems()
                }
                return nil
            default:
                break
            }

            // Type-to-search: update `stringValue` BEFORE focusing so `setStringValue:` does not abort the field editor,
            // leaving the field editor active with the caret at the end so an immediate Backspace edits text instead of deleting cards.
            if mods.isEmpty || mods == .shift,
               let typed = event.characters,
               !typed.isEmpty,
               typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                let updatedText = searchField.stringValue + typed
                searchField.stringValue = updatedText
                panel.makeFirstResponder(searchField)
                if searchField.currentEditor() == nil {
                    searchField.selectText(nil)
                }
                if let editor = searchField.currentEditor() {
                    let end = (updatedText as NSString).length
                    editor.selectedRange = NSRange(location: end, length: 0)
                }
                updateSearchPillFocusState()
                reloadData(preserveSelection: false)
                return nil
            }
        }

        return event
    }

    // MARK: - Multi-Monitor Frame Math

    private func screenContainingMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func visiblePanelFrame(on screen: NSScreen) -> NSRect {
        let dims = Theme.cardDimensions(for: settings.cardSize)
        let panelHeight = dims.panelHeight
        let visible = screen.visibleFrame
        let originY = settings.shelfEdge == .bottom
            ? visible.minY
            : (visible.maxY - panelHeight)
        return NSRect(x: visible.minX, y: originY, width: visible.width, height: panelHeight)
    }
}
