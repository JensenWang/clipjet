import Foundation

/// Identifies the semantic kind of a captured clipboard entry.
public enum ClipboardItemType: String, Codable, CaseIterable, Sendable {
    case text
    case code
    case link
    case color
    case image
    case file
    case richText

    /// Short human-readable label displayed on filter chips and card badges.
    public var displayName: String {
        switch self {
        case .text: return "Text"
        case .code: return "Code"
        case .link: return "Link"
        case .color: return "Color"
        case .image: return "Image"
        case .file: return "File"
        case .richText: return "Rich Text"
        }
    }

    /// SF Symbol name representing this content type in UI headers and menus.
    public var symbolName: String {
        switch self {
        case .text: return "doc.plaintext"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .link: return "link"
        case .color: return "paintpalette"
        case .image: return "photo"
        case .file: return "folder"
        case .richText: return "doc.richtext"
        }
    }
}

/// Curated accent palette used to visually distinguish user-created pinboards.
public enum PinboardColor: String, Codable, CaseIterable, Sendable {
    case blue
    case indigo
    case purple
    case pink
    case red
    case orange
    case green
    case teal

    /// Hex string representation (`#RRGGBB`) used by CLI, exports, and AppKit theme mapping.
    public var hexString: String {
        switch self {
        case .blue: return "#3B82F6"
        case .indigo: return "#6366F1"
        case .purple: return "#A855F7"
        case .pink: return "#EC4899"
        case .red: return "#EF4444"
        case .orange: return "#F97316"
        case .green: return "#22C55E"
        case .teal: return "#14B8A6"
        }
    }
}

/// Parsed color value attached to `.color` clipboard items for swatch rendering and format conversion.
public struct ColorInfo: Codable, Equatable, Sendable {
    /// Red channel normalized to `0...1`.
    public var red: Double
    /// Green channel normalized to `0...1`.
    public var green: Double
    /// Blue channel normalized to `0...1`.
    public var blue: Double
    /// Alpha channel normalized to `0...1`.
    public var alpha: Double

    /// Creates a normalized RGBA color record.
    /// - Parameters:
    ///   - red: Red component clamped to `0...1`.
    ///   - green: Green component clamped to `0...1`.
    ///   - blue: Blue component clamped to `0...1`.
    ///   - alpha: Alpha component clamped to `0...1`.
    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = min(max(red, 0.0), 1.0)
        self.green = min(max(green, 0.0), 1.0)
        self.blue = min(max(blue, 0.0), 1.0)
        self.alpha = min(max(alpha, 0.0), 1.0)
    }

    /// Formats the color as `#RRGGBB` or `#RRGGBBAA` when translucent.
    public var hexString: String {
        let r = Int((red * 255.0).rounded())
        let g = Int((green * 255.0).rounded())
        let b = Int((blue * 255.0).rounded())
        if alpha < 0.999 {
            let a = Int((alpha * 255.0).rounded())
            return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Formats the color as a CSS `rgb(...)` or `rgba(...)` expression.
    public var cssRGBString: String {
        let r = Int((red * 255.0).rounded())
        let g = Int((green * 255.0).rounded())
        let b = Int((blue * 255.0).rounded())
        if alpha < 0.999 {
            return String(format: "rgba(%d, %d, %d, %.2f)", r, g, b, alpha)
        }
        return "rgb(\(r), \(g), \(b))"
    }

    /// Formats the color as a CSS `hsl(...)` or `hsla(...)` expression.
    public var cssHSLString: String {
        let maxC = max(red, max(green, blue))
        let minC = min(red, min(green, blue))
        let delta = maxC - minC
        let lightness = (maxC + minC) / 2.0
        var hue = 0.0
        var sat = 0.0
        if delta > 0.0001 {
            sat = delta / (1.0 - abs(2.0 * lightness - 1.0))
            if maxC == red {
                hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxC == green {
                hue = ((blue - red) / delta) + 2.0
            } else {
                hue = ((red - green) / delta) + 4.0
            }
            hue *= 60.0
            if hue < 0.0 { hue += 360.0 }
        }
        let h = Int(hue.rounded())
        let s = Int((sat * 100.0).rounded())
        let l = Int((lightness * 100.0).rounded())
        if alpha < 0.999 {
            return String(format: "hsla(%d, %d%%, %d%%, %.2f)", h, s, l, alpha)
        }
        return "hsl(\(h), \(s)%, \(l)%)"
    }

    /// Formats the color as a SwiftUI `Color(red:green:blue:opacity:)` literal.
    public var swiftUIString: String {
        if alpha < 0.999 {
            return String(format: "Color(red: %.3f, green: %.3f, blue: %.3f, opacity: %.2f)", red, green, blue, alpha)
        }
        return String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", red, green, blue)
    }
}

/// Persistent metadata describing a single clipboard history or pinboard item.
/// Large binary assets (images, RTF, HTML) live out-of-line in the content-addressed blob store.
public struct ClipboardItem: Identifiable, Codable, Equatable, Sendable {
    public var id: Int64
    public var contentHash: String
    public var type: ClipboardItemType
    public var title: String?
    /// Compact text snippet (capped for fast rendering and memory-resident search).
    public var preview: String
    /// Full plain text for searchable text/code/link/color items; nil when stored solely as a blob.
    public var textBlobHash: String?
    public var richBlobHash: String?
    public var richFormat: String?
    public var imageBlobHash: String?
    public var thumbnailHash: String?
    public var filePaths: [String]
    public var sourceBundleID: String?
    public var sourceAppName: String?
    public var charCount: Int
    public var byteSize: Int64
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var colorHex: String?
    public var copyCount: Int
    public var createdAt: Date
    public var lastCopiedAt: Date
    /// Identifiers of pinboards containing this item; non-empty items are exempt from history pruning.
    public var pinboardIDs: [Int64]

    /// Creates a clipboard item record.
    public init(
        id: Int64 = 0,
        contentHash: String,
        type: ClipboardItemType,
        title: String? = nil,
        preview: String,
        textBlobHash: String? = nil,
        richBlobHash: String? = nil,
        richFormat: String? = nil,
        imageBlobHash: String? = nil,
        thumbnailHash: String? = nil,
        filePaths: [String] = [],
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        charCount: Int = 0,
        byteSize: Int64 = 0,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        colorHex: String? = nil,
        copyCount: Int = 1,
        createdAt: Date = Date(),
        lastCopiedAt: Date = Date(),
        pinboardIDs: [Int64] = []
    ) {
        self.id = id
        self.contentHash = contentHash
        self.type = type
        self.title = title
        self.preview = preview
        self.textBlobHash = textBlobHash
        self.richBlobHash = richBlobHash
        self.richFormat = richFormat
        self.imageBlobHash = imageBlobHash
        self.thumbnailHash = thumbnailHash
        self.filePaths = filePaths
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.charCount = charCount
        self.byteSize = byteSize
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.colorHex = colorHex
        self.copyCount = copyCount
        self.createdAt = createdAt
        self.lastCopiedAt = lastCopiedAt
        self.pinboardIDs = pinboardIDs
    }

    /// True when the item belongs to at least one permanent pinboard.
    public var isPinned: Bool {
        !pinboardIDs.isEmpty
    }

    /// Display header title preferring user rename, falling back to concise metadata.
    public var displayTitle: String {
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        return sourceAppName ?? type.displayName
    }
}

/// Raw payload captured from `NSPasteboard` or created programmatically before persistence.
public struct CapturedPayload: Sendable {
    public var plainText: String?
    public var rtfData: Data?
    public var htmlData: Data?
    public var imageData: Data?
    public var imageExtension: String
    public var filePaths: [String]
    public var sourceBundleID: String?
    public var sourceAppName: String?
    public var copiedAt: Date
    public var forcedType: ClipboardItemType?

    /// Creates a captured payload ready to be classified, deduplicated, and stored.
    public init(
        plainText: String? = nil,
        rtfData: Data? = nil,
        htmlData: Data? = nil,
        imageData: Data? = nil,
        imageExtension: String = "png",
        filePaths: [String] = [],
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        copiedAt: Date = Date(),
        forcedType: ClipboardItemType? = nil
    ) {
        self.plainText = plainText
        self.rtfData = rtfData
        self.htmlData = htmlData
        self.imageData = imageData
        self.imageExtension = imageExtension
        self.filePaths = filePaths
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.copiedAt = copiedAt
        self.forcedType = forcedType
    }
}

/// Full hydrated content loaded on demand when pasting or inspecting an item in Quick Look.
public struct MaterializedPayload: Sendable {
    public var item: ClipboardItem
    public var plainText: String?
    public var rtfData: Data?
    public var htmlData: Data?
    public var imageData: Data?
    public var filePaths: [String]

    /// Creates a materialized payload containing full text or binary data loaded from disk.
    public init(
        item: ClipboardItem,
        plainText: String? = nil,
        rtfData: Data? = nil,
        htmlData: Data? = nil,
        imageData: Data? = nil,
        filePaths: [String] = []
    ) {
        self.item = item
        self.plainText = plainText
        self.rtfData = rtfData
        self.htmlData = htmlData
        self.imageData = imageData
        self.filePaths = filePaths
    }
}

/// User-defined permanent collection for organizing clipboard snippets, links, images, and files.
public struct Pinboard: Identifiable, Codable, Equatable, Sendable {
    public var id: Int64
    public var name: String
    public var color: PinboardColor
    public var sortOrder: Int
    public var itemCount: Int
    public var createdAt: Date

    /// Creates a pinboard record.
    public init(
        id: Int64 = 0,
        name: String,
        color: PinboardColor = .blue,
        sortOrder: Int = 0,
        itemCount: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.sortOrder = sortOrder
        self.itemCount = itemCount
        self.createdAt = createdAt
    }
}

/// Relative date filters exposed in Power Search.
public enum DateRangeFilter: String, Codable, CaseIterable, Sendable {
    case all
    case today
    case yesterday
    case last7Days
    case last30Days

    /// Short display label for filter menus and chips.
    public var displayName: String {
        switch self {
        case .all: return "All Time"
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .last7Days: return "Last 7 Days"
        case .last30Days: return "Last 30 Days"
        }
    }

    /// Computes inclusive lower and exclusive upper bounds relative to `now`.
    /// - Parameters:
    ///   - now: Reference timestamp.
    ///   - calendar: Calendar used for local day boundaries.
    /// - Returns: Optional `(start, end)` range where `nil` means unbounded.
    public func bounds(now: Date = Date(), calendar: Calendar = .current) -> (start: Date?, end: Date?) {
        let startOfToday = calendar.startOfDay(for: now)
        switch self {
        case .all:
            return (nil, nil)
        case .today:
            return (startOfToday, nil)
        case .yesterday:
            let start = calendar.date(byAdding: .day, value: -1, to: startOfToday)
            return (start, startOfToday)
        case .last7Days:
            let start = calendar.date(byAdding: .day, value: -6, to: startOfToday)
            return (start, nil)
        case .last30Days:
            let start = calendar.date(byAdding: .day, value: -29, to: startOfToday)
            return (start, nil)
        }
    }
}

/// Structured query combining free-text search with multi-facet filters.
public struct SearchQuery: Equatable, Sendable {
    public var text: String
    public var types: Set<ClipboardItemType>
    public var sourceBundleID: String?
    public var sourceAppQuery: String?
    public var dateRange: DateRangeFilter
    public var pinboardID: Int64?
    public var pinnedOnly: Bool
    public var limit: Int
    public var offset: Int

    /// Creates a search query with optional facet filters and pagination.
    public init(
        text: String = "",
        types: Set<ClipboardItemType> = [],
        sourceBundleID: String? = nil,
        sourceAppQuery: String? = nil,
        dateRange: DateRangeFilter = .all,
        pinboardID: Int64? = nil,
        pinnedOnly: Bool = false,
        limit: Int = 200,
        offset: Int = 0
    ) {
        self.text = text
        self.types = types
        self.sourceBundleID = sourceBundleID
        self.sourceAppQuery = sourceAppQuery
        self.dateRange = dateRange
        self.pinboardID = pinboardID
        self.pinnedOnly = pinnedOnly
        self.limit = limit
        self.offset = offset
    }

    /// True when no text or facet constraints are active.
    public var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && types.isEmpty
            && sourceBundleID == nil
            && (sourceAppQuery?.isEmpty ?? true)
            && dateRange == .all
            && !pinnedOnly
    }
}

/// Application excluded from clipboard capture by bundle identifier.
public struct ExcludedApp: Identifiable, Codable, Equatable, Sendable {
    public var id: String { bundleID }
    public var bundleID: String
    public var displayName: String

    /// Creates an exclusion rule for the given application bundle ID.
    public init(bundleID: String, displayName: String) {
        self.bundleID = bundleID
        self.displayName = displayName
    }
}

/// Retention duration for unpinned clipboard history items.
public enum RetentionPolicy: String, Codable, CaseIterable, Sendable {
    case oneDay
    case oneWeek
    case oneMonth
    case oneYear
    case unlimited

    /// Human-readable label for settings UI.
    public var displayName: String {
        switch self {
        case .oneDay: return "1 Day"
        case .oneWeek: return "1 Week"
        case .oneMonth: return "1 Month"
        case .oneYear: return "1 Year"
        case .unlimited: return "Unlimited"
        }
    }

    /// Age cutoff in seconds, or `nil` when retention is unlimited.
    public var maxAgeSeconds: TimeInterval? {
        switch self {
        case .oneDay: return 86_400
        case .oneWeek: return 7 * 86_400
        case .oneMonth: return 30 * 86_400
        case .oneYear: return 365 * 86_400
        case .unlimited: return nil
        }
    }
}

/// Screen edge where the shelf drawer anchors.
public enum ShelfEdge: String, Codable, CaseIterable, Sendable {
    case bottom
    case top

    /// Human-readable display label.
    public var displayName: String {
        switch self {
        case .bottom: return "Bottom"
        case .top: return "Top"
        }
    }
}

/// Strategy selecting which display hosts the shelf panel when summoned.
public enum ShelfScreenMode: String, Codable, CaseIterable, Sendable {
    case mouse
    case focusedWindow

    /// Human-readable display label.
    public var displayName: String {
        switch self {
        case .mouse: return "Mouse Screen"
        case .focusedWindow: return "Focused Window"
        }
    }
}

/// Visual card density preset for the shelf strip.
public enum CardSizePreset: String, Codable, CaseIterable, Sendable {
    case compact
    case normal
    case large

    /// Human-readable display label.
    public var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .normal: return "Normal"
        case .large: return "Large"
        }
    }
}

/// Appearance mode override for ClipJet panels.
public enum AppearanceMode: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case dark

    /// Human-readable display label.
    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/// Serialized global hotkey chord using Carbon virtual key codes and Cocoa-style modifier masks.
public struct HotkeyChord: Codable, Equatable, Sendable {
    /// macOS virtual key code (e.g. `9` for `V`, `8` for `C`).
    public var keyCode: UInt32
    /// Carbon modifier flags bitmask (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`).
    public var carbonModifiers: UInt32
    /// Human-readable shortcut label (e.g. `⌘⇧V`).
    public var displayString: String

    /// Creates a hotkey chord definition.
    public init(keyCode: UInt32, carbonModifiers: UInt32, displayString: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.displayString = displayString
    }

    // Standard Carbon modifier bits repeated here so ClipJetCore stays free of Carbon imports.
    public static let defaultShelf = HotkeyChord(keyCode: 9, carbonModifiers: 0x0100 | 0x0200, displayString: "⌘⇧V")
    public static let defaultStackToggle = HotkeyChord(keyCode: 8, carbonModifiers: 0x0100 | 0x0200 | 0x0800, displayString: "⌘⌥⇧C")
    public static let defaultStackPasteNext = HotkeyChord(keyCode: 9, carbonModifiers: 0x0100 | 0x0800, displayString: "⌘⌥V")
}

/// UI display language override for ClipJet panels and menus.
public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case system
    case en
    case zhHans

    /// Default English label; UI controls render localized names via `L10n`.
    public var displayName: String {
        switch self {
        case .system: return "Follow System"
        case .en: return "English"
        case .zhHans: return "简体中文"
        }
    }
}

/// Persistent user configuration stored locally as JSON alongside the SQLite database.
public struct AppSettings: Codable, Equatable, Sendable {
    public var shelfHotkey: HotkeyChord
    public var stackHotkey: HotkeyChord
    public var stackPasteNextHotkey: HotkeyChord
    public var directPasteEnabled: Bool
    public var alwaysPastePlainText: Bool
    public var ignoreSensitiveMarkers: Bool
    public var ignorePasswordManagers: Bool
    public var excludedApps: [ExcludedApp]
    public var retentionPolicy: RetentionPolicy
    public var maxHistoryCount: Int
    public var shelfEdge: ShelfEdge
    /// Display selection strategy used when positioning the shelf panel.
    public var shelfScreenMode: ShelfScreenMode = .mouse
    public var cardSize: CardSizePreset
    public var appearanceMode: AppearanceMode
    public var language: AppLanguage
    public var instantShowNoAnimation: Bool
    public var soundEffectsEnabled: Bool
    public var capturePaused: Bool
    public var stackCaptureEnabled: Bool
    public var stackLIFO: Bool
    public var pollIntervalMilliseconds: Int
    public var launchAtLogin: Bool

    /// Returns ClipJet's default local-only, high-speed configuration.
    public init(
        shelfHotkey: HotkeyChord = .defaultShelf,
        stackHotkey: HotkeyChord = .defaultStackToggle,
        stackPasteNextHotkey: HotkeyChord = .defaultStackPasteNext,
        directPasteEnabled: Bool = true,
        alwaysPastePlainText: Bool = false,
        ignoreSensitiveMarkers: Bool = true,
        ignorePasswordManagers: Bool = true,
        excludedApps: [ExcludedApp] = [],
        retentionPolicy: RetentionPolicy = .oneMonth,
        maxHistoryCount: Int = 50_000,
        shelfEdge: ShelfEdge = .bottom,
        shelfScreenMode: ShelfScreenMode = .mouse,
        cardSize: CardSizePreset = .normal,
        appearanceMode: AppearanceMode = .system,
        language: AppLanguage = .system,
        instantShowNoAnimation: Bool = false,
        soundEffectsEnabled: Bool = false,
        capturePaused: Bool = false,
        stackCaptureEnabled: Bool = false,
        stackLIFO: Bool = false,
        pollIntervalMilliseconds: Int = 150,
        launchAtLogin: Bool = false
    ) {
        self.shelfHotkey = shelfHotkey
        self.stackHotkey = stackHotkey
        self.stackPasteNextHotkey = stackPasteNextHotkey
        self.directPasteEnabled = directPasteEnabled
        self.alwaysPastePlainText = alwaysPastePlainText
        self.ignoreSensitiveMarkers = ignoreSensitiveMarkers
        self.ignorePasswordManagers = ignorePasswordManagers
        self.excludedApps = excludedApps
        self.retentionPolicy = retentionPolicy
        self.maxHistoryCount = maxHistoryCount
        self.shelfEdge = shelfEdge
        self.shelfScreenMode = shelfScreenMode
        self.cardSize = cardSize
        self.appearanceMode = appearanceMode
        self.language = language
        self.instantShowNoAnimation = instantShowNoAnimation
        self.soundEffectsEnabled = soundEffectsEnabled
        self.capturePaused = capturePaused
        self.stackCaptureEnabled = stackCaptureEnabled
        self.stackLIFO = stackLIFO
        self.pollIntervalMilliseconds = pollIntervalMilliseconds
        self.launchAtLogin = launchAtLogin
    }

    /// Decodes persisted settings while tolerating older `settings.json` files missing newer fields (e.g. `language`).
    public init(from decoder: Decoder) throws {
        let defaults = AppSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.shelfHotkey = try c.decodeIfPresent(HotkeyChord.self, forKey: .shelfHotkey) ?? defaults.shelfHotkey
        self.stackHotkey = try c.decodeIfPresent(HotkeyChord.self, forKey: .stackHotkey) ?? defaults.stackHotkey
        self.stackPasteNextHotkey = try c.decodeIfPresent(HotkeyChord.self, forKey: .stackPasteNextHotkey) ?? defaults.stackPasteNextHotkey
        self.directPasteEnabled = try c.decodeIfPresent(Bool.self, forKey: .directPasteEnabled) ?? defaults.directPasteEnabled
        self.alwaysPastePlainText = try c.decodeIfPresent(Bool.self, forKey: .alwaysPastePlainText) ?? defaults.alwaysPastePlainText
        self.ignoreSensitiveMarkers = try c.decodeIfPresent(Bool.self, forKey: .ignoreSensitiveMarkers) ?? defaults.ignoreSensitiveMarkers
        self.ignorePasswordManagers = try c.decodeIfPresent(Bool.self, forKey: .ignorePasswordManagers) ?? defaults.ignorePasswordManagers
        self.excludedApps = try c.decodeIfPresent([ExcludedApp].self, forKey: .excludedApps) ?? defaults.excludedApps
        self.retentionPolicy = try c.decodeIfPresent(RetentionPolicy.self, forKey: .retentionPolicy) ?? defaults.retentionPolicy
        self.maxHistoryCount = try c.decodeIfPresent(Int.self, forKey: .maxHistoryCount) ?? defaults.maxHistoryCount
        self.shelfEdge = try c.decodeIfPresent(ShelfEdge.self, forKey: .shelfEdge) ?? defaults.shelfEdge
        self.shelfScreenMode = try c.decodeIfPresent(ShelfScreenMode.self, forKey: .shelfScreenMode) ?? defaults.shelfScreenMode
        self.cardSize = try c.decodeIfPresent(CardSizePreset.self, forKey: .cardSize) ?? defaults.cardSize
        self.appearanceMode = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode) ?? defaults.appearanceMode
        self.language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? defaults.language
        self.instantShowNoAnimation = try c.decodeIfPresent(Bool.self, forKey: .instantShowNoAnimation) ?? defaults.instantShowNoAnimation
        self.soundEffectsEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundEffectsEnabled) ?? defaults.soundEffectsEnabled
        self.capturePaused = try c.decodeIfPresent(Bool.self, forKey: .capturePaused) ?? defaults.capturePaused
        self.stackCaptureEnabled = try c.decodeIfPresent(Bool.self, forKey: .stackCaptureEnabled) ?? defaults.stackCaptureEnabled
        self.stackLIFO = try c.decodeIfPresent(Bool.self, forKey: .stackLIFO) ?? defaults.stackLIFO
        self.pollIntervalMilliseconds = try c.decodeIfPresent(Int.self, forKey: .pollIntervalMilliseconds) ?? defaults.pollIntervalMilliseconds
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
    }
}

/// Ordered entry inside the floating Paste Stack queue.
public struct PasteStackEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: Int64
    public var itemID: Int64
    public var sortOrder: Int
    public var addedAt: Date
    public var item: ClipboardItem?

    /// Creates a paste stack queue entry.
    public init(id: Int64 = 0, itemID: Int64, sortOrder: Int = 0, addedAt: Date = Date(), item: ClipboardItem? = nil) {
        self.id = id
        self.itemID = itemID
        self.sortOrder = sortOrder
        self.addedAt = addedAt
        self.item = item
    }
}

/// Summary statistics for local database diagnostics and the Settings storage tab.
public struct StorageStats: Codable, Equatable, Sendable {
    public var totalItems: Int
    public var pinnedItems: Int
    public var pinboardCount: Int
    public var stackCount: Int
    public var hotIndexCount: Int
    public var databaseBytes: Int64
    public var blobBytes: Int64
    public var thumbnailBytes: Int64
    public var distinctSourceApps: [SourceAppFacet]

    /// Creates a storage statistics snapshot.
    public init(
        totalItems: Int,
        pinnedItems: Int,
        pinboardCount: Int,
        stackCount: Int,
        hotIndexCount: Int,
        databaseBytes: Int64,
        blobBytes: Int64,
        thumbnailBytes: Int64,
        distinctSourceApps: [SourceAppFacet]
    ) {
        self.totalItems = totalItems
        self.pinnedItems = pinnedItems
        self.pinboardCount = pinboardCount
        self.stackCount = stackCount
        self.hotIndexCount = hotIndexCount
        self.databaseBytes = databaseBytes
        self.blobBytes = blobBytes
        self.thumbnailBytes = thumbnailBytes
        self.distinctSourceApps = distinctSourceApps
    }
}

/// Facet entry summarizing items captured from a single source application.
public struct SourceAppFacet: Identifiable, Codable, Equatable, Sendable {
    public var id: String { bundleID }
    public var bundleID: String
    public var appName: String
    public var count: Int

    /// Creates a source-application facet counter.
    public init(bundleID: String, appName: String, count: Int) {
        self.bundleID = bundleID
        self.appName = appName
        self.count = count
    }
}

/// Portable local JSON backup archive containing metadata, pinboards, and base64-encoded small blobs.
public struct BackupArchive: Codable, Sendable {
    public var version: Int
    public var exportedAt: Date
    public var settings: AppSettings
    public var pinboards: [Pinboard]
    public var items: [BackupItemRecord]

    /// Creates an exportable backup archive.
    public init(version: Int = 1, exportedAt: Date = Date(), settings: AppSettings, pinboards: [Pinboard], items: [BackupItemRecord]) {
        self.version = version
        self.exportedAt = exportedAt
        self.settings = settings
        self.pinboards = pinboards
        self.items = items
    }
}

/// Item record inside a `BackupArchive`, carrying optional inline text/binary payloads.
public struct BackupItemRecord: Codable, Sendable {
    public var item: ClipboardItem
    public var pinboardNames: [String]
    public var plainText: String?
    public var rtfBase64: String?
    public var htmlBase64: String?
    public var imageBase64: String?

    /// Creates a portable backup item entry.
    public init(
        item: ClipboardItem,
        pinboardNames: [String] = [],
        plainText: String? = nil,
        rtfBase64: String? = nil,
        htmlBase64: String? = nil,
        imageBase64: String? = nil
    ) {
        self.item = item
        self.pinboardNames = pinboardNames
        self.plainText = plainText
        self.rtfBase64 = rtfBase64
        self.htmlBase64 = htmlBase64
        self.imageBase64 = imageBase64
    }
}

/// Single timing measurement produced by `BenchmarkRunner`.
public struct BenchmarkMetric: Codable, Sendable {
    public var name: String
    public var iterations: Int
    public var p50Ms: Double
    public var p95Ms: Double
    public var p99Ms: Double
    public var meanMs: Double
    public var opsPerSecond: Double

    /// Creates a benchmark timing summary.
    public init(name: String, iterations: Int, p50Ms: Double, p95Ms: Double, p99Ms: Double, meanMs: Double, opsPerSecond: Double) {
        self.name = name
        self.iterations = iterations
        self.p50Ms = p50Ms
        self.p95Ms = p95Ms
        self.p99Ms = p99Ms
        self.meanMs = meanMs
        self.opsPerSecond = opsPerSecond
    }
}

/// Full result returned by `BenchmarkRunner`.
public struct BenchmarkReport: Codable, Sendable {
    public var datasetSize: Int
    public var databaseBytes: Int64
    public var blobBytes: Int64
    public var metrics: [BenchmarkMetric]
    public var generatedAt: Date

    /// Creates a benchmark report snapshot.
    public init(datasetSize: Int, databaseBytes: Int64, blobBytes: Int64, metrics: [BenchmarkMetric], generatedAt: Date = Date()) {
        self.datasetSize = datasetSize
        self.databaseBytes = databaseBytes
        self.blobBytes = blobBytes
        self.metrics = metrics
        self.generatedAt = generatedAt
    }
}

/// Errors emitted by ClipJetCore persistence, backup, and validation paths.
public enum ClipJetError: LocalizedError, Sendable {
    case databaseOpenFailed(String)
    case databaseQueryFailed(String)
    case blobIOFailed(String)
    case itemNotFound(Int64)
    case pinboardNotFound(Int64)
    case invalidInput(String)
    case backupCorrupted(String)

    public var errorDescription: String? {
        switch self {
        case .databaseOpenFailed(let msg): return "Database open failed: \(msg)"
        case .databaseQueryFailed(let msg): return "Database query failed: \(msg)"
        case .blobIOFailed(let msg): return "Blob I/O failed: \(msg)"
        case .itemNotFound(let id): return "Clipboard item \(id) not found"
        case .pinboardNotFound(let id): return "Pinboard \(id) not found"
        case .invalidInput(let msg): return "Invalid input: \(msg)"
        case .backupCorrupted(let msg): return "Backup archive corrupted: \(msg)"
        }
    }
}

/// Query token parser converting shorthand filters (e.g. `type:code app:"ego lite" date:today`) into a `SearchQuery`.
public enum SearchQueryParser {
    /// Parses inline facet directives out of a user search string while preserving free-text terms
    /// and quoted directive values containing spaces (such as `app:"ego lite"`).
    /// - Parameters:
    ///   - rawInput: Raw search bar input text.
    ///   - baseQuery: Existing facet filters selected via UI chips.
    /// - Returns: A normalized `SearchQuery` combining UI chips and inline directives.
    public static func parse(_ rawInput: String, baseQuery: SearchQuery = SearchQuery()) -> SearchQuery {
        var result = baseQuery
        var remainingTerms: [String] = []
        let tokens = tokenizeRespectingQuotes(rawInput)

        for token in tokens {
            guard let colonIndex = token.firstIndex(of: ":") else {
                remainingTerms.append(token)
                continue
            }
            let key = token[..<colonIndex].lowercased()
            let rawValue = String(token[token.index(after: colonIndex)...])
            let value = stripEnclosingQuotes(rawValue)
            guard !value.isEmpty else {
                remainingTerms.append(token)
                continue
            }

            switch key {
            case "type", "is":
                if let parsed = parseType(value) {
                    result.types.insert(parsed)
                } else if value.lowercased() == "pinned" {
                    result.pinnedOnly = true
                } else {
                    remainingTerms.append(token)
                }
            case "app", "source":
                result.sourceAppQuery = value
            case "date", "when":
                switch value.lowercased() {
                case "today": result.dateRange = .today
                case "yesterday": result.dateRange = .yesterday
                case "week", "7d": result.dateRange = .last7Days
                case "month", "30d": result.dateRange = .last30Days
                case "all": result.dateRange = .all
                default: remainingTerms.append(token)
                }
            default:
                remainingTerms.append(token)
            }
        }

        result.text = remainingTerms.joined(separator: " ")
        return result
    }

    /// Splits a raw query on whitespace while keeping quoted segments intact inside a token
    /// (for example, `app:"ego lite"` stays a single token instead of splitting on the inner space).
    /// - Parameter input: Raw search input string.
    /// - Returns: Ordered array of non-empty token substrings.
    private static func tokenizeRespectingQuotes(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var activeQuote: Character?

        for ch in input {
            if let quote = activeQuote {
                current.append(ch)
                if ch == quote {
                    activeQuote = nil
                }
            } else if ch == "\"" || ch == "'" {
                activeQuote = ch
                current.append(ch)
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    /// Removes matching surrounding single or double quotes from a parsed directive value.
    /// - Parameter value: Raw substring after the directive colon.
    /// - Returns: Unquoted value string (trimmed of surrounding whitespace inside quotes).
    private static func stripEnclosingQuotes(_ value: String) -> String {
        guard value.count >= 2 else { return value }
        if (value.hasPrefix("\"") && value.hasSuffix("\""))
            || (value.hasPrefix("'") && value.hasSuffix("'")) {
            return String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }

    private static func parseType(_ raw: String) -> ClipboardItemType? {
        switch raw.lowercased() {
        case "text", "plain": return .text
        case "code", "snippet": return .code
        case "link", "url": return .link
        case "color", "hex": return .color
        case "image", "img", "photo": return .image
        case "file", "files", "path": return .file
        case "rich", "rtf", "html": return .richText
        default: return nil
        }
    }
}
