import AppKit
import ClipJetCore
import Foundation

/// Centralized visual tokens, color palettes, sizing presets, and fast formatters for ClipJet's native AppKit UI.
public enum Theme {
    /// Corner radius applied to clipboard card containers (paired with `.continuous` superellipse curves).
    public static let cardCornerRadius: CGFloat = 16
    /// Height of the accent gradient header strip at the top of each card.
    public static let cardHeaderHeight: CGFloat = 48
    /// Height of the compact metadata footer at the bottom of each card.
    public static let cardFooterHeight: CGFloat = 26
    /// Horizontal gap between adjacent cards in the shelf strip.
    public static let cardSpacing: CGFloat = 14
    /// Horizontal inset before the first card and after the last card.
    public static let stripHorizontalPadding: CGFloat = 18

    // MARK: - Window Z-Order Hierarchy

    /// Window level for the non-activating shelf drawer (above regular app windows and Dock).
    public static let shelfWindowLevel: NSWindow.Level = .statusBar
    /// Window level for auxiliary floating panels (Quick Look, Paste Stack) strictly above the shelf.
    public static let auxiliaryPanelWindowLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    /// Window level for transient global toast HUDs strictly above both the shelf and auxiliary panels.
    public static let toastWindowLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)

    // MARK: - Dynamic Surface & Chrome Colors

    /// Card body background adapting automatically between crisp ceramic light and obsidian dark appearances.
    /// Kept fully opaque so bottom text fade overlays match the card surface seamlessly without glass bleed seams.
    public static let cardSurfaceColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 0.122, green: 0.128, blue: 0.148, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.994, green: 0.995, blue: 0.998, alpha: 1.0)
    }

    /// Subtle footer band tint providing quiet visual separation beneath the card body.
    public static let cardFooterSurfaceColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 0.104, green: 0.110, blue: 0.130, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.968, green: 0.973, blue: 0.982, alpha: 1.0)
    }

    /// Delicate 0.5pt hairline border encircling resting unselected cards.
    public static let cardBorderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.11)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.09)
    }

    /// Crisp 0.5pt inner rim separating a selected card's clipped surface from its outset accent selection ring.
    public static let cardSelectedInnerRimColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.18)
        }
        return NSColor(calibratedWhite: 1.0, alpha: 0.72)
    }

    /// Brightened border tint revealed when the pointer hovers over an unselected card.
    public static let cardHoverBorderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.25)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.19)
    }

    /// Subtle 0.5pt inner specular rim along top edges to evoke machined Apple glass/metal surfaces.
    public static let cardInnerHighlightColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.18)
        }
        return NSColor(calibratedWhite: 1.0, alpha: 0.58)
    }

    /// Internal 0.5pt divider separating header and footer bands from the card body.
    public static let cardDividerColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.075)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.065)
    }

    /// Seamless editor-inspired surface filling `.code` card bodies without nested box borders.
    public static let codeWellColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 0.092, green: 0.100, blue: 0.120, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.962, green: 0.970, blue: 0.982, alpha: 1.0)
    }

    /// Shelf horizontal rule separating chrome rows.
    public static let shelfDividerColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.08)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.075)
    }

    /// Luminous edge highlight running along the desktop-facing rim of the floating shelf panel.
    public static let shelfTopHighlightColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.20)
        }
        return NSColor(calibratedWhite: 1.0, alpha: 0.72)
    }

    /// Outer hairline stroke framing the shelf panel edge in light and dark appearances.
    public static let shelfOuterBorderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 0.0, alpha: 0.45)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.10)
    }

    /// Soft translucent fill for the capsule Power Search input container.
    public static let searchFieldSurfaceColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.075)
        }
        return NSColor(calibratedWhite: 1.0, alpha: 0.72)
    }

    /// Elevated translucent fill used while the capsule Power Search input holds keyboard focus.
    public static let searchFieldFocusedSurfaceColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.11)
        }
        return NSColor(calibratedWhite: 1.0, alpha: 0.94)
    }

    /// Delicate 0.5pt border framing the unfocused capsule Power Search input.
    public static let searchFieldBorderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.12)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.10)
    }

    /// Recessed translucent capsule track enclosing the centered segmented scope tabs.
    public static let segmentedTrackBackgroundColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.065)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.048)
    }

    /// Subtle 0.5pt hairline border encircling the centered segmented scope track.
    public static let segmentedTrackBorderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.075)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.055)
    }

    /// Elevated liquid-glass sliding thumb highlighting the active scope tab inside the segmented track.
    public static let segmentedThumbBackgroundColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.145)
        }
        return NSColor(calibratedWhite: 1.0, alpha: 0.96)
    }

    /// Crisp 0.5pt specular rim framing the sliding segmented thumb.
    public static let segmentedThumbBorderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.14)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.06)
    }

    /// Quiet rounded hover fill for borderless ghost filter chips and compact toolbar controls.
    public static let ghostHoverBackgroundColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.085)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.058)
    }

    /// Soft tinted fill indicating an active ghost filter chip, filter toggle, or dropdown filter.
    public static let ghostActiveBackgroundColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor.controlAccentColor.withAlphaComponent(0.24)
        }
        return NSColor.controlAccentColor.withAlphaComponent(0.12)
    }

    /// Subtle accent hairline stroke framing an active ghost filter control.
    public static let ghostActiveBorderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor.controlAccentColor.withAlphaComponent(0.42)
        }
        return NSColor.controlAccentColor.withAlphaComponent(0.24)
    }

    /// High-contrast accent ink for active ghost filter chips and dropdowns across Aqua and Dark Aqua.
    /// Lightens `controlAccentColor` under Dark Aqua so active labels and SF Symbols stay crisp over dark tinted glass.
    public static let ghostActiveForegroundColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor.controlAccentColor.blended(withFraction: 0.42, of: .white) ?? NSColor(hex: "#60A5FA")
        }
        return NSColor.controlAccentColor
    }

    /// Restrained fill for inline keyboard shortcut keycap hints (such as `⌘F`).
    public static let keycapBackgroundColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.085)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.055)
    }

    /// Delicate 0.5pt border framing inline keyboard shortcut keycap hints.
    public static let keycapBorderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.11)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.09)
    }

    /// Subtle translucent pill surface used by inactive filter chips and tabs.
    public static let pillBackgroundColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.075)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.05)
    }

    /// Hover/pressed tint for pill controls and toolbar icon buttons.
    public static let pillHoverColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.145)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.095)
    }

    /// Delicate 0.5pt hairline border giving inactive pill tabs and filter chips tactile depth.
    public static let pillBorderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.095)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.07)
    }

    /// Subtle backdrop for image thumbnails before loading finishes.
    public static let imagePlaceholderColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(calibratedWhite: 1.0, alpha: 0.045)
        }
        return NSColor(calibratedWhite: 0.0, alpha: 0.038)
    }

    /// High-contrast focus ring and active selection color.
    public static var focusRingColor: NSColor {
        NSColor.controlAccentColor
    }

    // MARK: - Content & Pinboard Colors

    /// Returns a restrained, saturated semantic fallback accent color for a clipboard item type.
    /// Used when a source application has no resolvable dominant icon hue.
    /// - Parameter type: Semantic clipboard item category.
    /// - Returns: Balanced accent color with comfortable contrast for header typography.
    public static func color(for type: ClipboardItemType) -> NSColor {
        switch type {
        case .text: return NSColor(hex: "#3B5B8C")
        case .code: return NSColor(hex: "#0E7C5B")
        case .link: return NSColor(hex: "#0B74B8")
        case .color: return NSColor(hex: "#C22E6E")
        case .image: return NSColor(hex: "#C26D10")
        case .file: return NSColor(hex: "#6441C4")
        case .richText: return NSColor(hex: "#0D7682")
        }
    }

    /// Returns the theme color for a user pinboard accent choice.
    /// - Parameter pinboardColor: Curated pinboard color enum.
    /// - Returns: `NSColor` parsed from the canonical hex value.
    public static func color(for pinboardColor: PinboardColor) -> NSColor {
        NSColor(hex: pinboardColor.hexString)
    }

    /// Returns a curated, WCAG-AA-balanced header base color for a pinboard so white card header typography
    /// stays crisp and jewel-like on bright hues such as orange, green, and teal.
    /// - Parameter pinboardColor: Curated pinboard color enum.
    /// - Returns: Rich header accent color suitable for `headerGradientColors`.
    public static func pinboardHeaderColor(for pinboardColor: PinboardColor) -> NSColor {
        switch pinboardColor {
        case .blue: return NSColor(hex: "#2563EB")
        case .indigo: return NSColor(hex: "#4F46E5")
        case .purple: return NSColor(hex: "#8B3CF0")
        case .pink: return NSColor(hex: "#DB2777")
        case .red: return NSColor(hex: "#DC2626")
        case .orange: return NSColor(hex: "#D95D0B")
        case .green: return NSColor(hex: "#15803D")
        case .teal: return NSColor(hex: "#0D8A7B")
        }
    }

    /// Blends an opaque card surface gently with a pinboard accent color while keeping full opacity
    /// so body fade overlays remain completely seamless.
    /// - Parameters:
    ///   - base: Resolved opaque card or footer surface color.
    ///   - accent: Pinboard accent color.
    ///   - fraction: Subtle blend factor (`0.03...0.09`).
    /// - Returns: Opaque tinted sRGB `NSColor`.
    public static func tintedSurface(base: NSColor, accent: NSColor, fraction: CGFloat) -> NSColor {
        guard let b = base.usingColorSpace(.sRGB), let a = accent.usingColorSpace(.sRGB) else {
            return base
        }
        let t = min(max(fraction, 0.0), 1.0)
        return NSColor(
            srgbRed: b.redComponent * (1.0 - t) + a.redComponent * t,
            green: b.greenComponent * (1.0 - t) + a.greenComponent * t,
            blue: b.blueComponent * (1.0 - t) + a.blueComponent * t,
            alpha: 1.0
        )
    }

    /// Derives a subtle two-stop luminous-to-grounded gradient for card header strips, optionally
    /// blending smoothly into a secondary pinboard hue when an item belongs to multiple pinboards.
    /// - Parameters:
    ///   - baseColor: Primary header accent color.
    ///   - secondaryColor: Optional second pinboard color for multi-categorized cards.
    /// - Returns: Two `CGColor` stops ordered across the header gradient axis.
    public static func headerGradientColors(for baseColor: NSColor, secondaryColor: NSColor? = nil) -> [CGColor] {
        guard let srgb = baseColor.usingColorSpace(.sRGB) else {
            return [baseColor.cgColor, baseColor.cgColor]
        }
        let alpha = srgb.alphaComponent
        let top = NSColor(
            srgbRed: min(1.0, srgb.redComponent * 0.90 + 0.12),
            green: min(1.0, srgb.greenComponent * 0.90 + 0.12),
            blue: min(1.0, srgb.blueComponent * 0.90 + 0.12),
            alpha: alpha
        )
        if let secondary = secondaryColor?.usingColorSpace(.sRGB) {
            let bottom = NSColor(
                srgbRed: max(0.0, secondary.redComponent * 0.88),
                green: max(0.0, secondary.greenComponent * 0.88),
                blue: max(0.0, secondary.blueComponent * 0.88),
                alpha: alpha
            )
            return [top.cgColor, bottom.cgColor]
        }
        let bottom = NSColor(
            srgbRed: max(0.0, srgb.redComponent * 0.84),
            green: max(0.0, srgb.greenComponent * 0.84),
            blue: max(0.0, srgb.blueComponent * 0.84),
            alpha: alpha
        )
        return [top.cgColor, bottom.cgColor]
    }

    /// Computes a high-contrast black or white foreground color for text placed over `background`.
    /// - Parameter background: Arbitrary swatch or header background color.
    /// - Returns: Dark charcoal for bright backgrounds, pure white for dark or saturated backgrounds.
    public static func contrastingForeground(for background: NSColor) -> NSColor {
        guard let srgb = background.usingColorSpace(.sRGB) else {
            return .white
        }
        // Standard relative luminance formula (ITU-R BT.709 / WCAG) for legible swatch labels.
        let luminance = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
        return luminance > 0.60 ? NSColor(hex: "#14181F") : .white
    }

    // MARK: - Sizing

    /// Returns card width, card height, and collapsed single-row shelf panel height for a user density preset,
    /// sized with generous vertical breathing room for hover elevation and diffused focus halos.
    /// Expanding the collapsible filter bar adds its 33pt block height dynamically on top of `panelHeight`.
    /// - Parameter preset: Selected card size preset.
    /// - Returns: Tuple `(width, height, panelHeight)` in points.
    public static func cardDimensions(for preset: CardSizePreset) -> (width: CGFloat, height: CGFloat, panelHeight: CGFloat) {
        switch preset {
        case .compact:
            return (width: 224, height: 184, panelHeight: 286)
        case .normal:
            return (width: 272, height: 228, panelHeight: 332)
        case .large:
            return (width: 328, height: 272, panelHeight: 378)
        }
    }

    // MARK: - Formatting

    private static let dateFormatterLock = NSLock()
    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter
    }()

    /// Formats a date as a compact relative timestamp (`now`/`刚刚`, `12s`/`12秒前`, `4m`/`4分钟前`, `2h`/`2小时前`, `3d`/`3天前`, `Mar 4`/`3月4日`).
    /// - Parameters:
    ///   - date: Timestamp to format.
    ///   - now: Reference current time (defaults to `Date()`).
    /// - Returns: Compact human-readable label.
    public static func relativeTimestamp(from date: Date, now: Date = Date()) -> String {
        let elapsed = Int(now.timeIntervalSince(date))
        if elapsed < 5 {
            return L10n.text("now", zh: "刚刚")
        }
        if elapsed < 60 {
            return L10n.text("\(elapsed)s", zh: "\(elapsed)秒前")
        }
        if elapsed < 3_600 {
            let mins = elapsed / 60
            return L10n.text("\(mins)m", zh: "\(mins)分钟前")
        }
        if elapsed < 86_400 {
            let hours = elapsed / 3_600
            return L10n.text("\(hours)h", zh: "\(hours)小时前")
        }
        if elapsed < 7 * 86_400 {
            let days = elapsed / 86_400
            return L10n.text("\(days)d", zh: "\(days)天前")
        }
        dateFormatterLock.lock()
        shortDateFormatter.locale = Locale(identifier: L10n.isChinese ? "zh_CN" : "en_US_POSIX")
        shortDateFormatter.setLocalizedDateFormatFromTemplate("MMM d")
        let formatted = shortDateFormatter.string(from: date)
        dateFormatterLock.unlock()
        return formatted
    }

    /// Formats a byte count into a short unit label (`512 B`, `14 KB`, `2.4 MB`, `1.2 GB`).
    /// - Parameter bytes: Byte count.
    /// - Returns: Compact formatted size string.
    public static func formatBytes(_ bytes: Int64) -> String {
        let clamped = max(bytes, 0)
        if clamped < 1_024 {
            return "\(clamped) B"
        }
        let kb = Double(clamped) / 1_024.0
        if kb < 1_024.0 {
            return kb < 10.0 ? String(format: "%.1f KB", kb) : String(format: "%.0f KB", kb)
        }
        let mb = kb / 1_024.0
        if mb < 1_024.0 {
            return mb < 10.0 ? String(format: "%.1f MB", mb) : String(format: "%.0f MB", mb)
        }
        let gb = mb / 1_024.0
        return String(format: "%.1f GB", gb)
    }

    // MARK: - Window Appearance

    /// Applies ClipJet's configured light, dark, or system appearance mode to a window.
    /// - Parameters:
    ///   - mode: Preferred appearance mode.
    ///   - window: Target `NSWindow` or `NSPanel`.
    public static func applyAppearance(_ mode: AppearanceMode, to window: NSWindow) {
        switch mode {
        case .system:
            window.appearance = nil
        case .light:
            window.appearance = NSAppearance(named: .aqua)
        case .dark:
            window.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: - Checkerboard Pattern Helper

    private static let checkerboardLock = NSLock()
    private static var checkerboardCache: [Int: NSColor] = [:]

    /// Generates (and caches) a subtle repeating checkerboard pattern image used behind translucent color swatches.
    /// - Parameter tileSize: Dimension of each alternating square in points.
    /// - Returns: `NSColor` pattern suitable for layer backgrounds or view fills.
    public static func checkerboardPatternColor(tileSize: CGFloat = 8) -> NSColor {
        let key = max(1, Int((tileSize * 2).rounded()))
        checkerboardLock.lock()
        if let cached = checkerboardCache[key] {
            checkerboardLock.unlock()
            return cached
        }
        checkerboardLock.unlock()

        let size = NSSize(width: tileSize * 2, height: tileSize * 2)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(calibratedWhite: 0.92, alpha: 1.0).setFill()
            rect.fill()
            NSColor(calibratedWhite: 0.80, alpha: 1.0).setFill()
            NSRect(x: 0, y: 0, width: tileSize, height: tileSize).fill()
            NSRect(x: tileSize, y: tileSize, width: tileSize, height: tileSize).fill()
            return true
        }
        let pattern = NSColor(patternImage: image)

        checkerboardLock.lock()
        checkerboardCache[key] = pattern
        checkerboardLock.unlock()
        return pattern
    }
}

public extension NSColor {
    /// Creates an sRGB `NSColor` from a hex string (`#RGB`, `#RGBA`, `#RRGGBB`, or `#RRGGBBAA`).
    /// Falls back to neutral gray if the input cannot be parsed.
    /// - Parameter hex: Hex color string with or without leading `#`.
    convenience init(hex: String) {
        var sanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if sanitized.hasPrefix("#") {
            sanitized.removeFirst()
        }

        var value: UInt64 = 0
        guard Scanner(string: sanitized).scanHexInt64(&value) else {
            self.init(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1.0)
            return
        }

        let r, g, b, a: CGFloat
        switch sanitized.count {
        case 3:
            r = CGFloat((value >> 8) & 0xF) / 15.0
            g = CGFloat((value >> 4) & 0xF) / 15.0
            b = CGFloat(value & 0xF) / 15.0
            a = 1.0
        case 4:
            r = CGFloat((value >> 12) & 0xF) / 15.0
            g = CGFloat((value >> 8) & 0xF) / 15.0
            b = CGFloat((value >> 4) & 0xF) / 15.0
            a = CGFloat(value & 0xF) / 15.0
        case 6:
            r = CGFloat((value >> 16) & 0xFF) / 255.0
            g = CGFloat((value >> 8) & 0xFF) / 255.0
            b = CGFloat(value & 0xFF) / 255.0
            a = 1.0
        case 8:
            r = CGFloat((value >> 24) & 0xFF) / 255.0
            g = CGFloat((value >> 16) & 0xFF) / 255.0
            b = CGFloat((value >> 8) & 0xFF) / 255.0
            a = CGFloat(value & 0xFF) / 255.0
        default:
            r = 0.5; g = 0.5; b = 0.5; a = 1.0
        }

        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
