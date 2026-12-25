import AppKit
import ClipJetCore
import ClipJetSystem

/// Lightweight, layer-backed reusable card view rendered inside ClipJet's virtualized horizontal shelf strip.
/// Uses manual frame layout inside `layout()` and `FlippedView` top-left coordinates to sustain smooth 120 Hz scrolling.
public final class CardView: NSView, NSDraggingSource {
    /// Private pasteboard type carrying dragged ClipJet item IDs for drop-onto-pinboard and drop-onto-stack workflows.
    public static let itemIDsPasteboardType = NSPasteboard.PasteboardType("dev.clipjet.item-ids")

    /// Fired on mouse-down with the triggering event so the shelf can handle modifier-based selection.
    public var onSingleClick: ((NSEvent) -> Void)?
    /// Fired on mouse-up when a single click finishes without starting a drag or double-click,
    /// allowing multi-selection to remain intact during multi-card drags (Finder pattern).
    public var onSingleClickUp: ((NSEvent) -> Void)?
    /// Fired when the user double-clicks the card to paste immediately.
    public var onDoubleClick: (() -> Void)?
    /// Supplies a right-click context menu tailored to the card's current item.
    public var onContextMenu: (() -> NSMenu?)?
    /// Supplies external drag writers and dragged item IDs when the user drags one or more cards.
    public var onDragPayload: (() -> (writers: [NSPasteboardWriting], itemIDs: [Int64]))?
    /// Fired when a card drag session begins so the shelf can highlight valid drop targets.
    public var onDragSessionBegan: (() -> Void)?
    /// Fired when a card drag session completes or cancels so the shelf can reset drop-target highlights.
    public var onDragSessionEnded: (() -> Void)?

    /// Identifier of the item currently bound to this reusable cell.
    public private(set) var itemID: Int64?

    private static let bodyHorizontalPadding: CGFloat = 13
    private static let bodyVerticalPadding: CGFloat = 10
    private static let bodyBottomMargin: CGFloat = 8
    private static let bodyFadeHeight: CGFloat = 28
    private static let bodyFontSize: CGFloat = 12.5
    private static let codeFontSize: CGFloat = 11.0
    /// Inset reserving space inside `CardView.bounds` for the concentric outer selection ring so it never clips or overlaps header corners.
    private static let selectionRingInset: CGFloat = 2.5

    /// Semantic tint categories for the compact format/language badge rendered in the footer.
    private enum FormatBadgeStyle {
        case none
        case code
        case markdown
        case richText
    }

    private var currentItem: ClipboardItem?
    private weak var currentStore: ClipJetStore?
    private var isCardSelected: Bool = false
    private var isCardMultiSelected: Bool = false
    private var isHovered: Bool = false
    private var usesAppIcon: Bool = false
    private var isPreparedForReuse: Bool = true
    private var hasConfiguredCheckerboard: Bool = false
    private var lastLayoutSize: CGSize = .zero
    private var lastFadeState: (isCode: Bool, isDark: Bool, pinColorKey: String)?
    private var currentHeaderColor: NSColor = Theme.color(for: .text)
    private var currentSecondaryHeaderColor: NSColor?
    private var currentHeaderForeground: NSColor = .white
    private var currentPinboardTintColor: NSColor?
    private var matchedPinboards: [Pinboard] = []
    private var currentFormatBadgeStyle: FormatBadgeStyle = .none
    private var currentColorSwatchInfo: ColorInfo?
    private var lastRenderedIsDark: Bool?
    private var representedHash: String?
    private var hoverTrackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?
    private var hasStartedDrag: Bool = false
    private var pendingDoubleClick: Bool = false
    private var cachedPinboardColors: [NSColor] = []

    // Outer rounded container clipping header/body/footer while a concentric outer view draws crisp non-overlapping focus rings.
    // All internal layout containers use FlippedView so top-left frame coordinates render right-side up.
    private let cardContainer = FlippedView()
    private let selectionRingView = NonInteractiveFlippedView()
    private let headerView = FlippedView()
    private let headerGradientLayer = CAGradientLayer()
    private let headerTopHighlight = NSView()
    private let headerDivider = NSView()
    private let appIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let shortcutBadge = FlippedView()
    private let shortcutLabel = NSTextField(labelWithString: "")

    // Body container and reusable per-type preview views.
    private let bodyView = FlippedView()

    // Generic multi-line plain text, Markdown, and rich text preview rendered via RichPreviewRenderer.
    private let textPreviewLabel = NSTextField(wrappingLabelWithString: "")

    // Seamless full-bleed code editor canvas without nested card chrome.
    private let codeCanvasView = FlippedView()
    private let codePreviewLabel = NSTextField(wrappingLabelWithString: "")

    // Link preview with domain pill and URL.
    private let linkPillView = FlippedView()
    private let linkGlobeIcon = NSImageView()
    private let linkDomainLabel = NSTextField(labelWithString: "")
    private let linkURLLabel = NSTextField(wrappingLabelWithString: "")

    // Full-bleed color swatch preview over checkerboard with frosted translucent caption capsule.
    private let colorSwatchBackdrop = FlippedView()
    private let colorSwatchView = FlippedView()
    private let colorInfoPill = FlippedView()
    private let colorHexLabel = NSTextField(labelWithString: "")
    private let colorRGBLabel = NSTextField(labelWithString: "")

    // Image thumbnail layer (GPU aspect-fill) + dimension pill.
    private let imageCanvasView = FlippedView()
    private let imagePlaceholderIcon = NSImageView()
    private let imageDimBadge = FlippedView()
    private let imageDimLabel = NSTextField(labelWithString: "")

    // File icon, filename, optional "+N more" badge, and parent path.
    private let fileIconView = NSImageView()
    private let fileNameLabel = NSTextField(wrappingLabelWithString: "")
    private let fileMoreBadge = FlippedView()
    private let fileMoreLabel = NSTextField(labelWithString: "")
    private let filePathLabel = NSTextField(labelWithString: "")

    // Soft 28pt bottom fade overlay replacing harsh text clipping at the lower body edge.
    private let bodyFadeView = NonInteractiveFlippedView()
    private let bodyFadeGradientLayer = CAGradientLayer()

    // Multi-select checkmark pill anchored at top-right of body so it never collides with shortcut badge.
    private let multiSelectBadge = NSImageView()

    // Footer strip hosting metadata, compact format/language badge, copy counter, and named pinboard tag.
    private let footerView = FlippedView()
    private let footerDivider = NSView()
    private let footerMetaLabel = NSTextField(labelWithString: "")
    private let footerFormatBadge = FlippedView()
    private let footerFormatLabel = NSTextField(labelWithString: "")
    private let copyCountBadge = FlippedView()
    private let copyCountLabel = NSTextField(labelWithString: "")
    private let pinTagBadge = FlippedView()
    private let pinTagDot = NSView()
    private let pinTagLabel = NSTextField(labelWithString: "")
    private let pinDotsContainer = FlippedView()
    private var pinDotViews: [NSView] = []
    private let pinOverflowLabel = NSTextField(labelWithString: "")

    /// Uses a top-left coordinate system so header, body, and footer layout math is direct.
    public override var isFlipped: Bool { true }

    /// Creates a reusable card view with pre-allocated subviews for zero-jank recycling.
    /// - Parameter frameRect: Initial card bounds.
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupHierarchy()
        updateDynamicColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setupHierarchy() {
        // Outer card layer casts a constant neutral shadow; inner container is inset 2.5pt for a crisp concentric focus ring.
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: -2.5)

        cardContainer.wantsLayer = true
        cardContainer.layer?.cornerRadius = Theme.cardCornerRadius
        cardContainer.layer?.cornerCurve = .continuous
        cardContainer.layer?.masksToBounds = true
        addSubview(cardContainer)

        // Concentric outer focus ring strictly inside `CardView.bounds` avoids both view clipping and header-corner aliasing.
        selectionRingView.wantsLayer = true
        selectionRingView.layer?.backgroundColor = nil
        selectionRingView.layer?.cornerCurve = .continuous
        selectionRingView.layer?.masksToBounds = false
        selectionRingView.isHidden = true
        addSubview(selectionRingView)

        // Header with smooth vertical/diagonal accent gradient and 0.5pt top specular rim.
        headerView.wantsLayer = true
        headerGradientLayer.startPoint = CGPoint(x: 0.15, y: 0.0)
        headerGradientLayer.endPoint = CGPoint(x: 0.85, y: 1.0)
        headerView.layer?.insertSublayer(headerGradientLayer, at: 0)
        cardContainer.addSubview(headerView)

        headerTopHighlight.wantsLayer = true
        headerView.addSubview(headerTopHighlight)

        headerDivider.wantsLayer = true
        cardContainer.addSubview(headerDivider)

        // Source app icon rendered directly without an artificial rectangular shadow box so native squircles blend smoothly.
        appIconView.imageScaling = .scaleProportionallyUpOrDown
        appIconView.wantsLayer = true
        appIconView.layer?.cornerCurve = .continuous
        headerView.addSubview(appIconView)

        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.truncatesLastVisibleLine = true
        headerView.addSubview(titleLabel)

        subtitleLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        headerView.addSubview(subtitleLabel)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        timeLabel.alignment = .right
        timeLabel.lineBreakMode = .byClipping
        headerView.addSubview(timeLabel)

        shortcutBadge.wantsLayer = true
        shortcutBadge.layer?.cornerRadius = 5.5
        shortcutBadge.layer?.cornerCurve = .continuous
        shortcutBadge.layer?.borderWidth = 0.5
        headerView.addSubview(shortcutBadge)

        shortcutLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        shortcutLabel.alignment = .center
        shortcutBadge.addSubview(shortcutLabel)

        // Body container clips overflowing preview lines cleanly behind the 18pt bottom fade.
        bodyView.wantsLayer = true
        bodyView.layer?.masksToBounds = true
        cardContainer.addSubview(bodyView)

        // Text / Markdown / Rich Text preview (styled via RichPreviewRenderer attributed strings).
        textPreviewLabel.font = .systemFont(ofSize: Self.bodyFontSize, weight: .regular)
        textPreviewLabel.lineBreakMode = .byWordWrapping
        textPreviewLabel.cell?.truncatesLastVisibleLine = false
        textPreviewLabel.allowsDefaultTighteningForTruncation = false
        textPreviewLabel.isEditable = false
        textPreviewLabel.isSelectable = false
        bodyView.addSubview(textPreviewLabel)

        // Seamless full-bleed code editor canvas (no nested box border or heavy accent bar).
        codeCanvasView.wantsLayer = true
        codeCanvasView.layer?.masksToBounds = true
        bodyView.addSubview(codeCanvasView)

        codePreviewLabel.font = .monospacedSystemFont(ofSize: Self.codeFontSize, weight: .regular)
        codePreviewLabel.lineBreakMode = .byWordWrapping
        codePreviewLabel.cell?.truncatesLastVisibleLine = false
        codePreviewLabel.allowsDefaultTighteningForTruncation = false
        codePreviewLabel.isEditable = false
        codePreviewLabel.isSelectable = false
        codeCanvasView.addSubview(codePreviewLabel)

        // Link preview
        linkPillView.wantsLayer = true
        linkPillView.layer?.cornerRadius = 7
        linkPillView.layer?.cornerCurve = .continuous
        linkPillView.layer?.borderWidth = 0.5
        bodyView.addSubview(linkPillView)

        linkGlobeIcon.image = NSImage(systemSymbolName: "globe", accessibilityDescription: "Website")
        linkGlobeIcon.contentTintColor = Theme.color(for: .link)
        linkPillView.addSubview(linkGlobeIcon)

        linkDomainLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        linkDomainLabel.lineBreakMode = .byTruncatingMiddle
        linkDomainLabel.maximumNumberOfLines = 1
        linkPillView.addSubview(linkDomainLabel)

        linkURLLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        linkURLLabel.lineBreakMode = .byCharWrapping
        linkURLLabel.cell?.truncatesLastVisibleLine = false
        linkURLLabel.isEditable = false
        linkURLLabel.isSelectable = false
        bodyView.addSubview(linkURLLabel)

        // Full-bleed color swatch with translucent capsule badge (checkerboard pattern is assigned lazily on `.color` items).
        colorSwatchBackdrop.wantsLayer = true
        colorSwatchBackdrop.layer?.masksToBounds = true
        bodyView.addSubview(colorSwatchBackdrop)

        colorSwatchView.wantsLayer = true
        colorSwatchBackdrop.addSubview(colorSwatchView)

        colorInfoPill.wantsLayer = true
        colorInfoPill.layer?.cornerRadius = 10
        colorInfoPill.layer?.cornerCurve = .continuous
        colorInfoPill.layer?.borderWidth = 0.5
        colorSwatchView.addSubview(colorInfoPill)

        colorHexLabel.font = .monospacedSystemFont(ofSize: 15.5, weight: .bold)
        colorHexLabel.alignment = .center
        colorInfoPill.addSubview(colorHexLabel)

        colorRGBLabel.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        colorRGBLabel.alignment = .center
        colorInfoPill.addSubview(colorRGBLabel)

        // Image preview
        imageCanvasView.wantsLayer = true
        imageCanvasView.layer?.cornerRadius = 10
        imageCanvasView.layer?.cornerCurve = .continuous
        imageCanvasView.layer?.masksToBounds = true
        imageCanvasView.layer?.contentsGravity = .resizeAspectFill
        bodyView.addSubview(imageCanvasView)

        imagePlaceholderIcon.image = NSImage(systemSymbolName: "photo", accessibilityDescription: "Image")
        imagePlaceholderIcon.symbolConfiguration = .init(pointSize: 22, weight: .regular)
        imagePlaceholderIcon.contentTintColor = .tertiaryLabelColor
        imageCanvasView.addSubview(imagePlaceholderIcon)

        imageDimBadge.wantsLayer = true
        imageDimBadge.layer?.cornerRadius = 6
        imageDimBadge.layer?.cornerCurve = .continuous
        imageDimBadge.layer?.borderWidth = 0.5
        imageDimBadge.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        imageDimBadge.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.60).cgColor
        imageCanvasView.addSubview(imageDimBadge)

        imageDimLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        imageDimLabel.textColor = .white
        imageDimLabel.alignment = .center
        imageDimBadge.addSubview(imageDimLabel)

        // File preview
        fileIconView.imageScaling = .scaleProportionallyUpOrDown
        bodyView.addSubview(fileIconView)

        fileNameLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        fileNameLabel.cell?.truncatesLastVisibleLine = true
        fileNameLabel.isEditable = false
        fileNameLabel.isSelectable = false
        bodyView.addSubview(fileNameLabel)

        fileMoreBadge.wantsLayer = true
        fileMoreBadge.layer?.cornerRadius = 5.5
        fileMoreBadge.layer?.cornerCurve = .continuous
        bodyView.addSubview(fileMoreBadge)

        fileMoreLabel.font = .systemFont(ofSize: 9.5, weight: .bold)
        fileMoreLabel.alignment = .center
        fileMoreBadge.addSubview(fileMoreLabel)

        filePathLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        filePathLabel.textColor = .secondaryLabelColor
        filePathLabel.lineBreakMode = .byTruncatingHead
        filePathLabel.maximumNumberOfLines = 1
        bodyView.addSubview(filePathLabel)

        // 28pt bottom fade overlay reaching 100% surface opacity right at the text bottom margin (8pt above footer).
        bodyFadeView.wantsLayer = true
        bodyFadeGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        bodyFadeGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        bodyFadeGradientLayer.locations = [0.0, 0.45, 0.71, 1.0]
        bodyFadeView.layer?.addSublayer(bodyFadeGradientLayer)
        bodyFadeView.isHidden = true
        bodyView.addSubview(bodyFadeView)

        // Multi-select checkmark badge
        let checkConfig = NSImage.SymbolConfiguration(pointSize: 17, weight: .bold)
            .applying(.init(paletteColors: [.white, NSColor.controlAccentColor]))
        multiSelectBadge.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Selected")?
            .withSymbolConfiguration(checkConfig)
        multiSelectBadge.isHidden = true
        bodyView.addSubview(multiSelectBadge)

        // Footer band with quiet tint, 0.5pt hairline divider, metadata, compact format badge, copy counter, and pin dots.
        footerView.wantsLayer = true
        cardContainer.addSubview(footerView)

        footerDivider.wantsLayer = true
        cardContainer.addSubview(footerDivider)

        footerMetaLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        footerMetaLabel.textColor = .secondaryLabelColor
        footerMetaLabel.lineBreakMode = .byTruncatingTail
        footerView.addSubview(footerMetaLabel)

        footerFormatBadge.wantsLayer = true
        footerFormatBadge.layer?.cornerRadius = 4.5
        footerFormatBadge.layer?.cornerCurve = .continuous
        footerFormatBadge.layer?.borderWidth = 0.5
        footerFormatBadge.isHidden = true
        footerView.addSubview(footerFormatBadge)

        footerFormatLabel.font = .monospacedSystemFont(ofSize: 8.5, weight: .bold)
        footerFormatLabel.alignment = .center
        footerFormatBadge.addSubview(footerFormatLabel)

        copyCountBadge.wantsLayer = true
        copyCountBadge.layer?.cornerRadius = 4.5
        copyCountBadge.layer?.cornerCurve = .continuous
        copyCountBadge.isHidden = true
        footerView.addSubview(copyCountBadge)

        copyCountLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        copyCountLabel.textColor = .secondaryLabelColor
        copyCountLabel.alignment = .center
        copyCountBadge.addSubview(copyCountLabel)

        // Named pinboard capsule pill giving immediate category recognition right in the footer.
        pinTagBadge.wantsLayer = true
        pinTagBadge.layer?.cornerRadius = 7.5
        pinTagBadge.layer?.cornerCurve = .continuous
        pinTagBadge.layer?.borderWidth = 0.5
        pinTagBadge.isHidden = true
        footerView.addSubview(pinTagBadge)

        pinTagDot.wantsLayer = true
        pinTagDot.layer?.cornerRadius = 3
        pinTagDot.layer?.cornerCurve = .continuous
        pinTagBadge.addSubview(pinTagDot)

        pinTagLabel.font = .systemFont(ofSize: 9.5, weight: .semibold)
        pinTagLabel.lineBreakMode = .byTruncatingTail
        pinTagLabel.maximumNumberOfLines = 1
        pinTagBadge.addSubview(pinTagLabel)

        pinDotsContainer.wantsLayer = true
        footerView.addSubview(pinDotsContainer)

        pinOverflowLabel.font = .monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        pinOverflowLabel.textColor = .secondaryLabelColor
        pinOverflowLabel.isHidden = true
        pinDotsContainer.addSubview(pinOverflowLabel)

        for _ in 0..<5 {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 3.5
            dot.layer?.cornerCurve = .continuous
            dot.layer?.borderWidth = 0.75
            dot.isHidden = true
            pinDotsContainer.addSubview(dot)
            pinDotViews.append(dot)
        }

        hideAllBodyPreviews()
    }

    /// Resets transient preview content, hover state, and stale async request correlation before reuse.
    public override func prepareForReuse() {
        super.prepareForReuse()
        guard !isPreparedForReuse else { return }
        isPreparedForReuse = true

        itemID = nil
        currentItem = nil
        currentStore = nil
        representedHash = nil
        currentColorSwatchInfo = nil
        currentFormatBadgeStyle = .none
        lastRenderedIsDark = nil
        isCardSelected = false
        isCardMultiSelected = false
        isHovered = false
        usesAppIcon = false
        mouseDownPoint = nil
        hasStartedDrag = false
        pendingDoubleClick = false
        cachedPinboardColors.removeAll(keepingCapacity: true)
        matchedPinboards.removeAll(keepingCapacity: true)
        currentSecondaryHeaderColor = nil
        currentPinboardTintColor = nil
        lastFadeState = nil

        selectionRingView.isHidden = true

        imageCanvasView.layer?.contents = nil
        imagePlaceholderIcon.isHidden = false
        appIconView.image = nil
        appIconView.layer?.backgroundColor = nil
        appIconView.layer?.borderWidth = 0
        multiSelectBadge.isHidden = true
        copyCountBadge.isHidden = true
        footerFormatBadge.isHidden = true
        pinTagBadge.isHidden = true
        pinTagBadge.toolTip = nil
        shortcutBadge.isHidden = true
        bodyFadeView.isHidden = true
        for dot in pinDotViews {
            dot.isHidden = true
        }
        pinOverflowLabel.isHidden = true
        hideAllBodyPreviews()
    }

    /// Configures all visual bands of the card for a clipboard item and selection state.
    /// - Parameters:
    ///   - item: Clipboard entry metadata to display.
    ///   - shortcutIndex: Zero-based visible slot index (`0...8` renders `⌘1`–`⌘9`), or `nil`.
    ///   - isSelected: Whether this card is the active keyboard-focused card.
    ///   - isMultiSelected: Whether this card participates in a multi-selection set.
    ///   - pinboards: Current user pinboards used to resolve footer dot colors.
    ///   - thumbCache: Shared thumbnail cache for asynchronous `.image` loading.
    ///   - store: Optional persistent store used to load asynchronous HTML/RTF rich previews.
    public func configure(
        item: ClipboardItem,
        shortcutIndex: Int?,
        isSelected: Bool,
        isMultiSelected: Bool,
        pinboards: [Pinboard],
        thumbCache: ImageThumbCache,
        store: ClipJetStore? = nil,
        activePinboardID: Int64? = nil
    ) {
        if !isPreparedForReuse {
            prepareForReuse()
        }
        isPreparedForReuse = false

        currentItem = item
        currentStore = store
        itemID = item.id
        isCardSelected = isSelected
        isCardMultiSelected = isMultiSelected

        // Resolve matched pinboards first so categorized cards reflect their pinboard's curated color across header, border, surface, and footer pill.
        matchedPinboards.removeAll(keepingCapacity: true)
        cachedPinboardColors.removeAll(keepingCapacity: true)
        if !item.pinboardIDs.isEmpty {
            var resolved: [Pinboard] = []
            for pinboardID in item.pinboardIDs {
                if let match = pinboards.first(where: { $0.id == pinboardID }) {
                    resolved.append(match)
                }
            }
            if let activePinboardID,
               let activeIdx = resolved.firstIndex(where: { $0.id == activePinboardID }),
               activeIdx > 0 {
                let prioritized = resolved.remove(at: activeIdx)
                resolved.insert(prioritized, at: 0)
            }
            matchedPinboards = resolved
            cachedPinboardColors = resolved.map { Theme.color(for: $0.color) }
        }

        // Resolve header accent: `.color` mirrors its swatch; categorized cards take their pinboard color; unpinned cards use source-app accent.
        let parsedColorInfo: ColorInfo? = item.type == .color
            ? ContentClassifier.parseColor(item.colorHex ?? item.preview)
            : nil
        currentColorSwatchInfo = parsedColorInfo
        currentPinboardTintColor = matchedPinboards.first.map { Theme.color(for: $0.color) }
        currentSecondaryHeaderColor = nil

        if let info = parsedColorInfo {
            currentHeaderColor = NSColor(
                srgbRed: info.red,
                green: info.green,
                blue: info.blue,
                alpha: max(info.alpha, 0.90)
            )
        } else if let primaryPinboard = matchedPinboards.first {
            currentHeaderColor = Theme.pinboardHeaderColor(for: primaryPinboard.color)
            if matchedPinboards.count > 1 {
                currentSecondaryHeaderColor = Theme.pinboardHeaderColor(for: matchedPinboards[1].color)
            }
        } else if let appAccent = AppIconCache.shared.accentColor(forBundleID: item.sourceBundleID) {
            currentHeaderColor = appAccent
        } else {
            currentHeaderColor = Theme.color(for: item.type)
        }
        currentHeaderForeground = Theme.contrastingForeground(for: currentHeaderColor)

        // Header typography, source icon, and quick-paste slot badge.
        titleLabel.stringValue = item.displayTitle
        subtitleLabel.stringValue = headerSubtitle(for: item)
        timeLabel.stringValue = Theme.relativeTimestamp(from: item.lastCopiedAt)

        if let bundleID = item.sourceBundleID, !bundleID.isEmpty {
            usesAppIcon = true
            appIconView.imageScaling = .scaleProportionallyUpOrDown
            appIconView.image = AppIconCache.shared.icon(forBundleID: bundleID, size: 28)
            appIconView.contentTintColor = nil
            appIconView.layer?.backgroundColor = nil
            appIconView.layer?.borderWidth = 0
            appIconView.layer?.cornerRadius = 0
            appIconView.layer?.masksToBounds = false
        } else {
            usesAppIcon = false
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
            appIconView.imageScaling = .scaleNone
            appIconView.image = NSImage(
                systemSymbolName: item.type.symbolName,
                accessibilityDescription: L10n.label(for: item.type)
            )?.withSymbolConfiguration(symbolConfig)
            appIconView.contentTintColor = currentHeaderForeground
            appIconView.layer?.backgroundColor = currentHeaderForeground.withAlphaComponent(0.16).cgColor
            appIconView.layer?.borderWidth = 0.5
            appIconView.layer?.borderColor = currentHeaderForeground.withAlphaComponent(0.22).cgColor
            appIconView.layer?.cornerRadius = 6.5
            appIconView.layer?.masksToBounds = true
        }

        if let index = shortcutIndex, (0..<9).contains(index) {
            shortcutBadge.isHidden = false
            shortcutLabel.stringValue = "⌘\(index + 1)"
        } else {
            shortcutBadge.isHidden = true
        }

        // Body content per semantic item type.
        configureBody(for: item, colorInfo: parsedColorInfo, thumbCache: thumbCache, store: store)

        // Footer metadata, copy counter, and pinboard indicators.
        footerMetaLabel.stringValue = footerMetadata(for: item)
        if item.copyCount > 1 {
            copyCountBadge.isHidden = false
            copyCountLabel.stringValue = "×\(item.copyCount)"
        } else {
            copyCountBadge.isHidden = true
        }

        // Named primary pinboard pill + extra color dots for multi-pinboard items.
        if let primary = matchedPinboards.first {
            pinTagBadge.isHidden = false
            pinTagLabel.stringValue = primary.name
            pinTagBadge.toolTip = matchedPinboards.map(\.name).joined(separator: " · ")
        } else {
            pinTagBadge.isHidden = true
            pinTagLabel.stringValue = ""
            pinTagBadge.toolTip = nil
        }

        let extraColors = Array(cachedPinboardColors.dropFirst())
        for (idx, dot) in pinDotViews.enumerated() {
            if idx < extraColors.count {
                dot.isHidden = false
                dot.layer?.backgroundColor = extraColors[idx].cgColor
            } else {
                dot.isHidden = true
            }
        }
        if extraColors.count > pinDotViews.count {
            pinOverflowLabel.isHidden = false
            pinOverflowLabel.stringValue = "+\(extraColors.count - pinDotViews.count)"
        } else {
            pinOverflowLabel.isHidden = true
        }

        multiSelectBadge.isHidden = !isMultiSelected
        updateDynamicColors()
        needsLayout = true
    }

    /// Updates only selection ring & shortcut badge without reloading thumbnails or re-highlighting rich text.
    /// - Parameters:
    ///   - isSelected: Active focus state.
    ///   - isMultiSelected: Multi-selection checkmark state.
    ///   - shortcutIndex: Zero-based visible slot index (`0...8`) or `nil`.
    public func updateSelectionState(isSelected: Bool, isMultiSelected: Bool, shortcutIndex: Int?) {
        let nextShortcutHidden = !(shortcutIndex.map { (0..<9).contains($0) } ?? false)
        let nextShortcutText = nextShortcutHidden ? "" : "⌘\((shortcutIndex ?? 0) + 1)"

        let selectionChanged = (isCardSelected != isSelected) || (isCardMultiSelected != isMultiSelected)
        let shortcutVisibilityChanged = (shortcutBadge.isHidden != nextShortcutHidden)
        let shortcutTextChanged = !nextShortcutHidden && (shortcutLabel.stringValue != nextShortcutText)
        guard selectionChanged || shortcutVisibilityChanged || shortcutTextChanged else { return }

        isCardSelected = isSelected
        isCardMultiSelected = isMultiSelected
        multiSelectBadge.isHidden = !isMultiSelected
        shortcutBadge.isHidden = nextShortcutHidden
        if !nextShortcutHidden {
            shortcutLabel.stringValue = nextShortcutText
        }
        if selectionChanged {
            updateSelectionAndHoverAppearance(animated: false)
        }
        // Only invalidate layout if the shortcut pill appeared or disappeared (text swaps keep identical fixed pill bounds).
        if shortcutVisibilityChanged {
            needsLayout = true
        }
    }

    /// Re-resolves dynamic chrome colors and re-renders syntax/Markdown/rich previews for the current appearance.
    /// Call after programmatic light/dark switches so already-visible cards refresh immediately.
    public func refreshAppearance() {
        updateDynamicColors()
        if let item = currentItem, resolvedIsDarkAppearance() != lastRenderedIsDark {
            rerenderTextualPreviewIfNeeded(for: item, store: currentStore)
        }
    }

    private func configureBody(
        for item: ClipboardItem,
        colorInfo: ColorInfo?,
        thumbCache: ImageThumbCache,
        store: ClipJetStore?
    ) {
        let isDark = resolvedIsDarkAppearance()

        switch item.type {
        case .color:
            if !hasConfiguredCheckerboard {
                hasConfiguredCheckerboard = true
                colorSwatchBackdrop.layer?.backgroundColor = Theme.checkerboardPatternColor(tileSize: 7).cgColor
            }
            colorSwatchBackdrop.isHidden = false
            bodyFadeView.isHidden = true
            configureFormatBadge(text: nil, style: .none)
            applyColorSwatch(item: item, colorInfo: colorInfo)

        case .image:
            imageCanvasView.isHidden = false
            bodyFadeView.isHidden = true
            configureFormatBadge(text: nil, style: .none)
            if let w = item.imageWidth, let h = item.imageHeight, w > 0, h > 0 {
                imageDimBadge.isHidden = false
                imageDimLabel.stringValue = "\(w) × \(h)"
            } else {
                imageDimBadge.isHidden = true
            }
            if let hash = item.thumbnailHash ?? item.imageBlobHash {
                representedHash = hash
                if let cached = thumbCache.cachedThumbnail(hash: hash) {
                    imageCanvasView.layer?.contents = cached
                    imagePlaceholderIcon.isHidden = true
                } else {
                    imagePlaceholderIcon.isHidden = false
                    thumbCache.loadThumbnail(hash: hash) { [weak self] image in
                        // Verify card was not recycled for a different image before assigning contents.
                        guard let self, self.representedHash == hash, let image else { return }
                        self.imageCanvasView.layer?.contents = image
                        self.imagePlaceholderIcon.isHidden = true
                    }
                }
            }

        case .link:
            linkPillView.isHidden = false
            linkURLLabel.isHidden = false
            bodyFadeView.isHidden = false
            configureFormatBadge(text: nil, style: .none)
            let domain = ContentClassifier.domain(from: item.preview) ?? "Link"
            linkDomainLabel.stringValue = domain
            linkURLLabel.stringValue = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)

        case .code:
            codeCanvasView.isHidden = false
            bodyFadeView.isHidden = false
            renderCodeBody(for: item, isDark: isDark)

        case .file:
            fileIconView.isHidden = false
            fileNameLabel.isHidden = false
            filePathLabel.isHidden = false
            bodyFadeView.isHidden = true
            configureFormatBadge(text: nil, style: .none)
            let firstPath = item.filePaths.first ?? item.preview
            let fileURL = URL(fileURLWithPath: firstPath)
            fileNameLabel.stringValue = fileURL.lastPathComponent.isEmpty ? firstPath : fileURL.lastPathComponent
            let parent = fileURL.deletingLastPathComponent().path
            filePathLabel.stringValue = parent.isEmpty ? "" : parent

            if FileManager.default.fileExists(atPath: firstPath) {
                fileIconView.image = NSWorkspace.shared.icon(forFile: firstPath)
                fileIconView.contentTintColor = nil
            } else {
                let isLikelyFolder = firstPath.hasSuffix("/")
                let symbol = isLikelyFolder ? "folder.fill" : "doc.fill"
                fileIconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "File")
                fileIconView.contentTintColor = Theme.color(for: .file)
            }

            if item.filePaths.count > 1 {
                fileMoreBadge.isHidden = false
                fileMoreLabel.stringValue = L10n.text("+\(item.filePaths.count - 1) more", zh: "另 \(item.filePaths.count - 1) 项")
            } else {
                fileMoreBadge.isHidden = true
            }

        case .text, .richText:
            textPreviewLabel.isHidden = false
            bodyFadeView.isHidden = false
            renderTextOrRichBody(for: item, store: store, isDark: isDark)
        }
    }

    private func renderCodeBody(for item: ClipboardItem, isDark: Bool) {
        let preview = RichPreviewRenderer.shared.cardCodePreview(
            for: item,
            isDark: isDark,
            fontSize: Self.codeFontSize
        )
        configureFormatBadge(
            text: preview.languageBadge,
            style: preview.languageBadge == nil ? .none : .code
        )
        codePreviewLabel.attributedStringValue = preview.attributed
        lastRenderedIsDark = isDark
    }

    private func renderTextOrRichBody(for item: ClipboardItem, store: ClipJetStore?, isDark: Bool) {
        lastRenderedIsDark = isDark

        if item.type == .richText {
            let trimmed = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)
            let formatText = item.richFormat?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            configureFormatBadge(
                text: (formatText?.isEmpty == false) ? formatText : nil,
                style: .richText
            )

            let expectedID = item.id
            let expectedHash = item.richBlobHash ?? item.contentHash
            representedHash = expectedHash

            if let cached = RichPreviewRenderer.shared.cachedPreview(for: item, isDark: isDark, fontSize: Self.bodyFontSize) {
                textPreviewLabel.attributedStringValue = cached
            } else {
                // Render clean plain text synchronously so scrolling never flashes blank while HTML/RTF decodes.
                textPreviewLabel.attributedStringValue = RichPreviewRenderer.shared.renderPlainText(
                    trimmed,
                    isDark: isDark,
                    fontSize: Self.bodyFontSize
                )
                if let store {
                    RichPreviewRenderer.shared.loadPreview(
                        for: item,
                        store: store,
                        isDark: isDark,
                        fontSize: Self.bodyFontSize
                    ) { [weak self] rendered in
                        guard let self,
                              self.itemID == expectedID,
                              self.representedHash == expectedHash,
                              self.resolvedIsDarkAppearance() == isDark else { return }
                        self.textPreviewLabel.attributedStringValue = rendered
                    }
                }
            }
            return
        }

        // Cached plain text vs. Markdown rendering keyed by `item.contentHash` for zero-regex scroll reuse.
        let preview = RichPreviewRenderer.shared.cardTextPreview(
            for: item,
            isDark: isDark,
            fontSize: Self.bodyFontSize
        )
        configureFormatBadge(
            text: preview.isMarkdown ? "MD" : nil,
            style: preview.isMarkdown ? .markdown : .none
        )
        textPreviewLabel.attributedStringValue = preview.attributed
    }

    private func rerenderTextualPreviewIfNeeded(for item: ClipboardItem, store: ClipJetStore?) {
        let isDark = resolvedIsDarkAppearance()
        switch item.type {
        case .code:
            renderCodeBody(for: item, isDark: isDark)
        case .text, .richText:
            renderTextOrRichBody(for: item, store: store, isDark: isDark)
        default:
            break
        }
    }

    private func applyColorSwatch(item: ClipboardItem, colorInfo: ColorInfo?) {
        if let info = colorInfo {
            let swatch = NSColor(srgbRed: info.red, green: info.green, blue: info.blue, alpha: info.alpha)
            let isTranslucent = info.alpha < 0.5
            let textFG = isTranslucent ? NSColor(hex: "#14181F") : Theme.contrastingForeground(for: swatch)
            let isLightFG = textFG == .white

            colorSwatchView.layer?.backgroundColor = swatch.cgColor
            colorHexLabel.stringValue = info.hexString
            colorRGBLabel.stringValue = info.cssRGBString
            colorHexLabel.textColor = textFG
            colorRGBLabel.textColor = textFG.withAlphaComponent(0.82)

            // Translucent capsule preserves high contrast across bright, dark, and checkerboard-backed swatches.
            if isTranslucent {
                colorInfoPill.layer?.backgroundColor = NSColor(calibratedWhite: 1.0, alpha: 0.78).cgColor
                colorInfoPill.layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.12).cgColor
            } else if isLightFG {
                colorInfoPill.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.24).cgColor
                colorInfoPill.layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.22).cgColor
            } else {
                colorInfoPill.layer?.backgroundColor = NSColor(calibratedWhite: 1.0, alpha: 0.44).cgColor
                colorInfoPill.layer?.borderColor = NSColor(calibratedWhite: 0.0, alpha: 0.12).cgColor
            }
        } else {
            let fallback = Theme.color(for: .color)
            colorSwatchView.layer?.backgroundColor = fallback.cgColor
            colorHexLabel.stringValue = item.colorHex ?? item.preview
            colorRGBLabel.stringValue = ""
            colorHexLabel.textColor = .white
            colorRGBLabel.textColor = .white
            colorInfoPill.layer?.backgroundColor = NSColor(calibratedWhite: 0.0, alpha: 0.24).cgColor
            colorInfoPill.layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.22).cgColor
        }
    }

    private func configureFormatBadge(text: String?, style: FormatBadgeStyle) {
        currentFormatBadgeStyle = style
        if let text, !text.isEmpty, style != .none {
            footerFormatBadge.isHidden = false
            footerFormatLabel.stringValue = text
        } else {
            footerFormatBadge.isHidden = true
            footerFormatLabel.stringValue = ""
        }
    }

    private func hideAllBodyPreviews() {
        textPreviewLabel.isHidden = true
        codeCanvasView.isHidden = true
        linkPillView.isHidden = true
        linkURLLabel.isHidden = true
        colorSwatchBackdrop.isHidden = true
        imageCanvasView.isHidden = true
        imageDimBadge.isHidden = true
        fileIconView.isHidden = true
        fileNameLabel.isHidden = true
        fileMoreBadge.isHidden = true
        filePathLabel.isHidden = true
        bodyFadeView.isHidden = true
    }

    private func headerSubtitle(for item: ClipboardItem) -> String {
        let typeText = L10n.label(for: item.type)
        if let title = item.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let app = item.sourceAppName, !app.isEmpty {
            return "\(app) · \(typeText)"
        }
        return typeText
    }

    private func footerMetadata(for item: ClipboardItem) -> String {
        switch item.type {
        case .file:
            let count = max(item.filePaths.count, 1)
            return count == 1 ? L10n.text("1 file", zh: "1 个文件") : L10n.text("\(count) files", zh: "\(count) 个文件")
        case .image:
            return Theme.formatBytes(item.byteSize)
        default:
            if item.charCount >= 1_000 {
                return "\(L10n.text("\(item.charCount) chars", zh: "\(item.charCount) 字符")) · \(Theme.formatBytes(item.byteSize))"
            }
            return item.charCount == 1 ? L10n.text("1 char", zh: "1 字符") : L10n.text("\(item.charCount) chars", zh: "\(item.charCount) 字符")
        }
    }

    private func resolvedAppearance() -> NSAppearance {
        window?.effectiveAppearance ?? effectiveAppearance
    }

    private func resolvedIsDarkAppearance() -> Bool {
        resolvedAppearance().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        // `.activeAlways` is required because the floating shelf is a non-activating NSPanel.
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    private func updateDynamicColors() {
        // Resolve dynamic NSColors inside the current effective appearance so CGColors stay crisp on theme switch.
        let appearance = resolvedAppearance()
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        appearance.performAsCurrentDrawingAppearance {
            let isColorCard = (currentItem?.type == .color)
            let bodyTintFraction: CGFloat = isDark ? 0.08 : 0.036
            let footerTintFraction: CGFloat = isDark ? 0.11 : 0.055
            let resolvedCardSurface: NSColor
            let resolvedCodeSurface: NSColor
            let resolvedFooterSurface: NSColor
            if let pinTint = currentPinboardTintColor, !isColorCard {
                resolvedCardSurface = Theme.tintedSurface(base: Theme.cardSurfaceColor, accent: pinTint, fraction: bodyTintFraction)
                resolvedCodeSurface = Theme.tintedSurface(base: Theme.codeWellColor, accent: pinTint, fraction: bodyTintFraction)
                resolvedFooterSurface = Theme.tintedSurface(base: Theme.cardFooterSurfaceColor, accent: pinTint, fraction: footerTintFraction)
            } else if let pinTint = currentPinboardTintColor {
                resolvedCardSurface = Theme.cardSurfaceColor
                resolvedCodeSurface = Theme.codeWellColor
                resolvedFooterSurface = Theme.tintedSurface(base: Theme.cardFooterSurfaceColor, accent: pinTint, fraction: footerTintFraction)
            } else {
                resolvedCardSurface = Theme.cardSurfaceColor
                resolvedCodeSurface = Theme.codeWellColor
                resolvedFooterSurface = Theme.cardFooterSurfaceColor
            }

            cardContainer.layer?.backgroundColor = resolvedCardSurface.cgColor
            footerView.layer?.backgroundColor = resolvedFooterSurface.cgColor

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            headerGradientLayer.colors = Theme.headerGradientColors(
                for: currentHeaderColor,
                secondaryColor: currentSecondaryHeaderColor
            )
            CATransaction.commit()

            headerTopHighlight.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.26).cgColor
            titleLabel.textColor = currentHeaderForeground
            subtitleLabel.textColor = currentHeaderForeground.withAlphaComponent(0.84)
            timeLabel.textColor = currentHeaderForeground.withAlphaComponent(0.88)
            shortcutBadge.layer?.backgroundColor = currentHeaderForeground.withAlphaComponent(0.18).cgColor
            shortcutBadge.layer?.borderColor = currentHeaderForeground.withAlphaComponent(0.24).cgColor
            shortcutLabel.textColor = currentHeaderForeground
            if !usesAppIcon {
                appIconView.layer?.backgroundColor = currentHeaderForeground.withAlphaComponent(0.16).cgColor
                appIconView.layer?.borderColor = currentHeaderForeground.withAlphaComponent(0.22).cgColor
            }

            headerDivider.layer?.backgroundColor = currentHeaderForeground.withAlphaComponent(0.14).cgColor
            if let pinTint = currentPinboardTintColor {
                footerDivider.layer?.backgroundColor = pinTint.withAlphaComponent(isDark ? 0.24 : 0.16).cgColor
            } else {
                footerDivider.layer?.backgroundColor = Theme.cardDividerColor.cgColor
            }

            codeCanvasView.layer?.backgroundColor = resolvedCodeSurface.cgColor

            let linkAccent = Theme.color(for: .link)
            linkPillView.layer?.backgroundColor = linkAccent.withAlphaComponent(isDark ? 0.18 : 0.11).cgColor
            linkPillView.layer?.borderColor = linkAccent.withAlphaComponent(isDark ? 0.30 : 0.20).cgColor
            linkDomainLabel.textColor = isDark ? NSColor(hex: "#60B5F7") : linkAccent
            linkURLLabel.textColor = .secondaryLabelColor

            imageCanvasView.layer?.backgroundColor = Theme.imagePlaceholderColor.cgColor
            let fileAccent = Theme.color(for: .file)
            fileMoreBadge.layer?.backgroundColor = fileAccent.withAlphaComponent(isDark ? 0.22 : 0.14).cgColor
            fileMoreLabel.textColor = isDark ? NSColor(hex: "#B59BFF") : fileAccent

            // Footer format/language micro-badge palette tailored to dark and light backgrounds.
            switch currentFormatBadgeStyle {
            case .code:
                let tint = isDark ? NSColor(hex: "#52D6A7") : Theme.color(for: .code)
                footerFormatBadge.layer?.backgroundColor = tint.withAlphaComponent(isDark ? 0.16 : 0.11).cgColor
                footerFormatBadge.layer?.borderColor = tint.withAlphaComponent(isDark ? 0.28 : 0.20).cgColor
                footerFormatLabel.textColor = tint
            case .markdown:
                let tint = isDark ? NSColor(hex: "#8BB4F8") : Theme.color(for: .text)
                footerFormatBadge.layer?.backgroundColor = tint.withAlphaComponent(isDark ? 0.18 : 0.11).cgColor
                footerFormatBadge.layer?.borderColor = tint.withAlphaComponent(isDark ? 0.30 : 0.20).cgColor
                footerFormatLabel.textColor = tint
            case .richText:
                let tint = isDark ? NSColor(hex: "#5CD2DC") : Theme.color(for: .richText)
                footerFormatBadge.layer?.backgroundColor = tint.withAlphaComponent(isDark ? 0.16 : 0.11).cgColor
                footerFormatBadge.layer?.borderColor = tint.withAlphaComponent(isDark ? 0.28 : 0.20).cgColor
                footerFormatLabel.textColor = tint
            case .none:
                break
            }

            copyCountBadge.layer?.backgroundColor = Theme.pillBackgroundColor.cgColor
            if let primaryPin = matchedPinboards.first {
                let pinColor = Theme.color(for: primaryPin.color)
                let headerHue = Theme.pinboardHeaderColor(for: primaryPin.color)
                pinTagDot.layer?.backgroundColor = pinColor.cgColor
                pinTagBadge.layer?.backgroundColor = pinColor.withAlphaComponent(isDark ? 0.22 : 0.13).cgColor
                pinTagBadge.layer?.borderColor = pinColor.withAlphaComponent(isDark ? 0.36 : 0.25).cgColor
                pinTagLabel.textColor = isDark ? (pinColor.blended(withFraction: 0.28, of: .white) ?? pinColor) : headerHue
            }
            for dot in pinDotViews {
                dot.layer?.borderColor = resolvedFooterSurface.cgColor
            }

            // Match bottom fade gradient stops to the exact opaque card body surface color (including pinboard tint).
            let isCodeSurface = (currentItem?.type == .code)
            let pinColorKey = isColorCard ? "none" : (matchedPinboards.first?.color.rawValue ?? "none")
            if lastFadeState?.isCode != isCodeSurface || lastFadeState?.isDark != isDark || lastFadeState?.pinColorKey != pinColorKey {
                lastFadeState = (isCode: isCodeSurface, isDark: isDark, pinColorKey: pinColorKey)
                let fadeBase = isCodeSurface ? resolvedCodeSurface : resolvedCardSurface
                let resolvedBase = fadeBase.usingColorSpace(.sRGB) ?? fadeBase
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                bodyFadeGradientLayer.colors = [
                    resolvedBase.withAlphaComponent(0.0).cgColor,
                    resolvedBase.withAlphaComponent(0.56).cgColor,
                    resolvedBase.withAlphaComponent(1.0).cgColor,
                    resolvedBase.withAlphaComponent(1.0).cgColor
                ]
                CATransaction.commit()
            }
        }

        updateSelectionAndHoverAppearance(animated: false)
    }

    /// Updates lightweight border and outset focus-ring chrome without rebuilding shadow paths or re-blurring shadows on hover.
    /// - Parameter animated: When `true`, smoothly eases border tint changes during pointer hover transitions.
    private func updateSelectionAndHoverAppearance(animated: Bool) {
        let appearance = resolvedAppearance()
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        appearance.performAsCurrentDrawingAppearance {
            let accent = currentPinboardTintColor ?? Theme.focusRingColor

            CATransaction.begin()
            if animated {
                CATransaction.setAnimationDuration(0.10)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            } else {
                CATransaction.setDisableActions(true)
            }

            if isCardSelected {
                selectionRingView.isHidden = false
                selectionRingView.layer?.cornerRadius = Theme.cardCornerRadius + Self.selectionRingInset
                selectionRingView.layer?.borderWidth = 2.0
                selectionRingView.layer?.borderColor = accent.cgColor
                cardContainer.layer?.borderWidth = 0.5
                cardContainer.layer?.borderColor = Theme.cardSelectedInnerRimColor.cgColor
                layer?.shadowOpacity = isDark ? 0.38 : 0.14
            } else if isCardMultiSelected {
                selectionRingView.isHidden = false
                selectionRingView.layer?.cornerRadius = Theme.cardCornerRadius + Self.selectionRingInset
                selectionRingView.layer?.borderWidth = 1.5
                selectionRingView.layer?.borderColor = accent.withAlphaComponent(0.75).cgColor
                cardContainer.layer?.borderWidth = 0.5
                cardContainer.layer?.borderColor = Theme.cardSelectedInnerRimColor.cgColor
                layer?.shadowOpacity = isDark ? 0.35 : 0.12
            } else if isHovered {
                selectionRingView.isHidden = true
                cardContainer.layer?.borderWidth = 1.0
                if let pinTint = currentPinboardTintColor {
                    cardContainer.layer?.borderColor = pinTint.withAlphaComponent(isDark ? 0.62 : 0.52).cgColor
                } else {
                    cardContainer.layer?.borderColor = Theme.cardHoverBorderColor.cgColor
                }
                layer?.shadowOpacity = isDark ? 0.32 : 0.11
            } else {
                selectionRingView.isHidden = true
                if let pinTint = currentPinboardTintColor {
                    cardContainer.layer?.borderWidth = 0.9
                    cardContainer.layer?.borderColor = pinTint.withAlphaComponent(isDark ? 0.42 : 0.32).cgColor
                } else {
                    cardContainer.layer?.borderWidth = 0.5
                    cardContainer.layer?.borderColor = Theme.cardBorderColor.cgColor
                }
                layer?.shadowOpacity = isDark ? 0.32 : 0.11
            }

            CATransaction.commit()
        }
    }

    public override func layout() {
        super.layout()
        let ringInset = Self.selectionRingInset
        let cardFrame = bounds.insetBy(dx: ringInset, dy: ringInset)
        let w = cardFrame.width
        let h = cardFrame.height
        guard w > 0, h > 0 else { return }

        let headerH = Theme.cardHeaderHeight
        let footerH = Theme.cardFooterHeight
        let bodyH = max(0, h - headerH - footerH)
        let padH = Self.bodyHorizontalPadding
        let padV = Self.bodyVerticalPadding
        let innerW = max(0, w - padH * 2)
        let textAreaH = max(0, bodyH - padV - Self.bodyBottomMargin)

        // Keep shadow paths and gradient sublayers synchronized with implicit animations disabled for 120 Hz scrolling.
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Stage 1: Size-dependent structural geometry — skipped whenever recycled cards keep identical bounds.
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            cardContainer.frame = cardFrame
            selectionRingView.frame = bounds
            layer?.shadowPath = CGPath(
                roundedRect: cardFrame,
                cornerWidth: Theme.cardCornerRadius,
                cornerHeight: Theme.cardCornerRadius,
                transform: nil
            )

            headerView.frame = NSRect(x: 0, y: 0, width: w, height: headerH)
            headerGradientLayer.frame = headerView.bounds
            headerTopHighlight.frame = NSRect(x: 0, y: 0, width: w, height: 0.5)
            headerDivider.frame = NSRect(x: 0, y: headerH - 0.5, width: w, height: 0.5)

            bodyView.frame = NSRect(x: 0, y: headerH, width: w, height: bodyH)
            textPreviewLabel.frame = NSRect(x: padH, y: padV, width: innerW, height: textAreaH)
            codeCanvasView.frame = bodyView.bounds
            codePreviewLabel.frame = NSRect(x: padH, y: padV, width: innerW, height: textAreaH)
            colorSwatchBackdrop.frame = bodyView.bounds
            colorSwatchView.frame = colorSwatchBackdrop.bounds

            let imgRect = NSRect(x: 8, y: 8, width: max(0, w - 16), height: max(0, bodyH - 16))
            imageCanvasView.frame = imgRect
            imagePlaceholderIcon.frame = NSRect(x: (imgRect.width - 28) * 0.5, y: (imgRect.height - 28) * 0.5, width: 28, height: 28)

            let fadeH = min(Self.bodyFadeHeight, bodyH)
            bodyFadeView.frame = NSRect(x: 0, y: max(0, bodyH - fadeH), width: w, height: fadeH)
            bodyFadeGradientLayer.frame = bodyFadeView.bounds

            multiSelectBadge.frame = NSRect(x: w - 27, y: 8, width: 20, height: 20)

            footerView.frame = NSRect(x: 0, y: h - footerH, width: w, height: footerH)
            footerDivider.frame = NSRect(x: 0, y: h - footerH, width: w, height: 0.5)
        }

        // Stage 2: Dynamic header elements (icon framing, title/subtitle, shortcut badge, and non-clipping timestamp).
        if usesAppIcon {
            let iconSize: CGFloat = 28
            appIconView.frame = NSRect(x: 11, y: (headerH - iconSize) * 0.5, width: iconSize, height: iconSize)
        } else {
            let iconSize: CGFloat = 24
            appIconView.frame = NSRect(x: 13, y: (headerH - iconSize) * 0.5, width: iconSize, height: iconSize)
        }

        let timeFont = timeLabel.font ?? .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let measuredTimeW = ceil((timeLabel.stringValue as NSString).size(withAttributes: [.font: timeFont]).width) + 6
        let rightColW = min(74, max(shortcutBadge.isHidden ? 44 : 46, measuredTimeW))
        let textX: CGFloat = 46
        let textW = max(20, w - textX - rightColW - 12)

        titleLabel.frame = NSRect(x: textX, y: 8, width: textW, height: 17)
        subtitleLabel.frame = NSRect(x: textX, y: 26, width: textW, height: 14)

        if shortcutBadge.isHidden {
            timeLabel.frame = NSRect(x: w - rightColW - 10, y: (headerH - 14) * 0.5, width: rightColW, height: 14)
        } else {
            let pillW: CGFloat = 30
            let pillH: CGFloat = 16
            shortcutBadge.frame = NSRect(x: w - pillW - 10, y: 8.5, width: pillW, height: pillH)
            shortcutLabel.frame = NSRect(x: 0, y: 1.5, width: pillW, height: pillH - 3)
            timeLabel.frame = NSRect(x: w - rightColW - 10, y: 26.5, width: rightColW, height: 14)
        }

        // Stage 3: Active body preview dynamic subviews (skip hidden body modes to minimize per-bind work).
        switch currentItem?.type {
        case .link:
            let domainFont = linkDomainLabel.font ?? .systemFont(ofSize: 11.5, weight: .semibold)
            let domainTextW = ceil((linkDomainLabel.stringValue as NSString).size(withAttributes: [.font: domainFont]).width)
            // Reserve 8pt leading + 13pt globe + 5pt gap + text + 6pt cell inset slack + 8pt trailing = 40pt chrome.
            let domainPillW = min(innerW, max(78, domainTextW + 40))
            linkPillView.frame = NSRect(x: padH, y: padV, width: domainPillW, height: 24)
            linkGlobeIcon.frame = NSRect(x: 8, y: 5.5, width: 13, height: 13)
            linkDomainLabel.frame = NSRect(x: 25, y: 4, width: max(10, domainPillW - 32), height: 16)
            linkURLLabel.frame = NSRect(x: padH, y: padV + 32, width: innerW, height: max(0, textAreaH - 32))

        case .color:
            let hasRGB = !colorRGBLabel.stringValue.isEmpty
            let hexTextW = colorHexLabel.intrinsicContentSize.width
            let rgbTextW = hasRGB ? colorRGBLabel.intrinsicContentSize.width : 0
            let pillW = min(max(116, max(hexTextW, rgbTextW) + 28), max(116, w - 24))
            let pillH: CGFloat = hasRGB ? 50 : 34
            colorInfoPill.frame = NSRect(
                x: (w - pillW) * 0.5,
                y: (bodyH - pillH) * 0.5,
                width: pillW,
                height: pillH
            )
            if hasRGB {
                colorHexLabel.frame = NSRect(x: 8, y: 7, width: pillW - 16, height: 20)
                colorRGBLabel.frame = NSRect(x: 8, y: 28, width: pillW - 16, height: 14)
            } else {
                colorHexLabel.frame = NSRect(x: 8, y: 7, width: pillW - 16, height: 20)
            }

        case .image:
            if !imageDimBadge.isHidden {
                let imgRect = imageCanvasView.frame
                let dimW = min(max(56, imgRect.width - 14), max(56, imageDimLabel.intrinsicContentSize.width + 14))
                imageDimBadge.frame = NSRect(x: 8, y: max(8, imgRect.height - 24), width: dimW, height: 17)
                imageDimLabel.frame = NSRect(x: 0, y: 2, width: dimW, height: 13)
            }

        case .file:
            let innerH = max(0, bodyH - padV * 2)
            fileIconView.frame = NSRect(x: padH, y: padV + 4, width: 40, height: 40)
            let fileTextX = padH + 50
            let fileTextW = max(20, w - fileTextX - padH)
            fileNameLabel.frame = NSRect(x: fileTextX, y: padV + 4, width: fileTextW, height: min(46, max(20, innerH - 38)))
            if !fileMoreBadge.isHidden {
                let moreW = max(52, fileMoreLabel.intrinsicContentSize.width + 14)
                fileMoreBadge.frame = NSRect(x: fileTextX, y: min(bodyH - 42, padV + 52), width: moreW, height: 17)
                fileMoreLabel.frame = NSRect(x: 0, y: 2, width: moreW, height: 13)
            }
            filePathLabel.frame = NSRect(x: padH, y: max(padV, bodyH - 22), width: innerW, height: 14)

        case .text, .code, .richText, .none:
            break
        }

        // Stage 4: Footer trailing indicators (extra pinboard dots, named pinboard pill, copy count, format pill) and metadata label.
        var trailingX = w - 11
        let extraDotsCount = min(max(0, cachedPinboardColors.count - 1), pinDotViews.count)
        let overflowW: CGFloat = pinOverflowLabel.isHidden ? 0 : 18
        let dotsW: CGFloat = extraDotsCount > 0 ? CGFloat(extraDotsCount) * 8 + overflowW : 0
        if dotsW > 0 {
            trailingX -= dotsW
            pinDotsContainer.frame = NSRect(x: trailingX, y: (footerH - 12) * 0.5, width: dotsW, height: 12)
            for idx in 0..<extraDotsCount {
                pinDotViews[idx].frame = NSRect(x: CGFloat(idx) * 8, y: 2.5, width: 7, height: 7)
            }
            if !pinOverflowLabel.isHidden {
                pinOverflowLabel.frame = NSRect(x: CGFloat(extraDotsCount) * 8 + 1, y: 0, width: 18, height: 12)
            }
            trailingX -= 4
        } else {
            pinDotsContainer.frame = .zero
        }

        if !pinTagBadge.isHidden {
            let maxTagW = min(112, max(56, w * 0.45))
            // Add AppKit NSTextField cell inset slack (+6pt) so short CJK/Latin names never ellipsize prematurely.
            let textW = ceil(pinTagLabel.intrinsicContentSize.width) + 6
            let tagW = min(maxTagW, max(44, 14 + textW + 6))
            trailingX -= tagW
            pinTagBadge.frame = NSRect(x: trailingX, y: (footerH - 16) * 0.5, width: tagW, height: 16)
            pinTagDot.frame = NSRect(x: 6, y: 5, width: 6, height: 6)
            pinTagLabel.frame = NSRect(x: 14, y: 1.5, width: max(16, tagW - 17), height: 13)
            trailingX -= 5
        }

        if !copyCountBadge.isHidden {
            let copyBadgeW = max(24, copyCountLabel.intrinsicContentSize.width + 10)
            trailingX -= copyBadgeW
            copyCountBadge.frame = NSRect(x: trailingX, y: (footerH - 15) * 0.5, width: copyBadgeW, height: 15)
            copyCountLabel.frame = NSRect(x: 0, y: 1, width: copyBadgeW, height: 13)
            trailingX -= 5
        }

        if !footerFormatBadge.isHidden {
            let formatW = min(76, max(26, footerFormatLabel.intrinsicContentSize.width + 10))
            trailingX -= formatW
            footerFormatBadge.frame = NSRect(x: trailingX, y: (footerH - 15) * 0.5, width: formatW, height: 15)
            footerFormatLabel.frame = NSRect(x: 0, y: 1.5, width: formatW, height: 12)
            trailingX -= 6
        }

        let metaW = max(24, trailingX - 12)
        footerMetaLabel.frame = NSRect(x: 12, y: (footerH - 14) * 0.5, width: metaW, height: 14)

        CATransaction.commit()
    }

    // MARK: - Pointer, Hover & Context Menu Handling

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard !isHovered else { return }
        isHovered = true
        updateSelectionAndHoverAppearance(animated: true)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard isHovered else { return }
        isHovered = false
        updateSelectionAndHoverAppearance(animated: true)
    }

    public override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        hasStartedDrag = false
        pendingDoubleClick = (event.clickCount == 2)
        onSingleClick?(event)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard !hasStartedDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance > 5.0 else { return }
        pendingDoubleClick = false

        guard let dragPayload = onDragPayload?(), !dragPayload.writers.isEmpty else { return }
        hasStartedDrag = true

        let compactGhost = makeCompactDragGhostImage()
        let ghostSize = compactGhost.size
        // Place compact ghost neatly to the bottom-right of the cursor hotspot so macOS's multi-item
        // badge rests cleanly at the capsule's top-left corner without covering the app icon or title.
        let ghostFrame = NSRect(
            x: current.x + 10,
            y: current.y + 10,
            width: ghostSize.width,
            height: ghostSize.height
        )

        let draggingItems: [NSDraggingItem] = dragPayload.writers.enumerated().map { idx, writer in
            let dragItem = NSDraggingItem(pasteboardWriter: writer)
            dragItem.setDraggingFrame(ghostFrame, contents: idx == 0 ? compactGhost : nil)
            return dragItem
        }
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    public override func mouseUp(with event: NSEvent) {
        let shouldFireDoubleClick = pendingDoubleClick && !hasStartedDrag
        let didDrag = hasStartedDrag
        mouseDownPoint = nil
        hasStartedDrag = false
        pendingDoubleClick = false
        // Fire on mouseUp so synthetic Cmd+V is never dispatched while the mouse button is still held down.
        if shouldFireDoubleClick {
            onDoubleClick?()
        } else if !didDrag {
            onSingleClickUp?(event)
        }
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        onSingleClick?(event)
        return onContextMenu?()
    }

    public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    /// Notifies observers when a card drag session starts so drop targets can display guide borders.
    public func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        onDragSessionBegan?()
    }

    /// Notifies observers when a card drag session finishes or cancels so drop targets clear guide borders.
    public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragSessionEnded?()
    }

    /// Renders a sleek, compact floating drag-chip ghost so the pointer tip stays completely unobstructed
    /// when aiming at Pinboard tabs, the `+` button, or the Paste Stack button.
    private func makeCompactDragGhostImage() -> NSImage {
        let size = NSSize(width: 176, height: 42)
        let accent = currentHeaderColor
        let fg = currentHeaderForeground
        let titleText = currentItem?.displayTitle ?? "Clip"
        let rawSnippet = (currentItem?.preview ?? "")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let snippetText = rawSnippet.isEmpty ? headerSubtitle(for: currentItem ?? ClipboardItem(contentHash: "", type: .text, preview: "")) : rawSnippet
        let icon = appIconView.image

        return NSImage(size: size, flipped: true) { rect in
            let cardRect = rect.insetBy(dx: 1, dy: 1)
            let path = NSBezierPath(roundedRect: cardRect, xRadius: 11, yRadius: 11)
            accent.withAlphaComponent(0.94).setFill()
            path.fill()

            NSColor.white.withAlphaComponent(0.28).setStroke()
            path.lineWidth = 1
            path.stroke()

            if let icon {
                icon.draw(in: NSRect(x: 9, y: 10, width: 22, height: 22))
            }

            let textX: CGFloat = icon != nil ? 37 : 12
            let textW = max(20, rect.width - textX - 10)

            let titleStyle = NSMutableParagraphStyle()
            titleStyle.lineBreakMode = .byTruncatingTail
            (titleText as NSString).draw(
                in: NSRect(x: textX, y: 6, width: textW, height: 15),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                    .foregroundColor: fg,
                    .paragraphStyle: titleStyle
                ]
            )
            (snippetText as NSString).draw(
                in: NSRect(x: textX, y: 21, width: textW, height: 14),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 10, weight: .regular),
                    .foregroundColor: fg.withAlphaComponent(0.84),
                    .paragraphStyle: titleStyle
                ]
            )
            return true
        }
    }
}

/// Top-left coordinate container ensuring AppKit subviews match `CardView`'s flipped layout math.
private class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Flipped overlay container that passes all pointer hit-tests through to underlying card content.
private final class NonInteractiveFlippedView: FlippedView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
