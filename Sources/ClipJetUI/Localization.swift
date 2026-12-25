import ClipJetCore
import Foundation

/// Lightweight, thread-safe runtime localization helper supporting live switching
/// between system locale, English, and Simplified Chinese with zero external resource bundles.
public enum L10n {
    private static let lock = NSLock()
    private static var storedLanguage: AppLanguage = .system
    private static var storedIsChinese: Bool = detectSystemIsChinese()

    /// Updates the active UI language immediately for subsequent string lookups.
    /// - Parameter language: User-selected language mode (`system`, `en`, or `zhHans`).
    public static func setLanguage(_ language: AppLanguage) {
        let resolvedChinese: Bool
        switch language {
        case .system:
            resolvedChinese = detectSystemIsChinese()
        case .en:
            resolvedChinese = false
        case .zhHans:
            resolvedChinese = true
        }
        lock.lock()
        storedLanguage = language
        storedIsChinese = resolvedChinese
        lock.unlock()
    }

    /// Returns the currently configured language preference.
    public static var currentLanguage: AppLanguage {
        lock.lock()
        defer { lock.unlock() }
        return storedLanguage
    }

    /// Whether UI strings should currently render in Simplified Chinese.
    public static var isChinese: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedIsChinese
    }

    /// Selects either the English or Simplified Chinese variant according to active language.
    /// - Parameters:
    ///   - english: English string.
    ///   - zh: Simplified Chinese string.
    /// - Returns: Localized string for the active language.
    public static func text(_ english: String, zh: String) -> String {
        isChinese ? zh : english
    }

    /// Localized display label for an `AppLanguage` choice.
    public static func label(for language: AppLanguage) -> String {
        switch language {
        case .system: return text("Follow System", zh: "跟随系统")
        case .en: return "English"
        case .zhHans: return "简体中文"
        }
    }

    /// Localized display label for a clipboard item type.
    public static func label(for type: ClipboardItemType, short: Bool = false) -> String {
        switch type {
        case .text: return text("Text", zh: "文本")
        case .code: return text("Code", zh: "代码")
        case .link: return text("Link", zh: "链接")
        case .color: return text("Color", zh: "颜色")
        case .image: return text("Image", zh: "图片")
        case .file: return text("File", zh: "文件")
        case .richText:
            return short ? text("Rich", zh: "富文本") : text("Rich Text", zh: "富文本")
        }
    }

    /// Localized display label for a relative date filter.
    public static func label(for range: DateRangeFilter) -> String {
        switch range {
        case .all: return text("All Time", zh: "全部时间")
        case .today: return text("Today", zh: "今天")
        case .yesterday: return text("Yesterday", zh: "昨天")
        case .last7Days: return text("Last 7 Days", zh: "近 7 天")
        case .last30Days: return text("Last 30 Days", zh: "近 30 天")
        }
    }

    /// Localized display label for a retention duration option.
    public static func label(for policy: RetentionPolicy) -> String {
        switch policy {
        case .oneDay: return text("1 Day", zh: "1 天")
        case .oneWeek: return text("1 Week", zh: "1 周")
        case .oneMonth: return text("1 Month", zh: "1 个月")
        case .oneYear: return text("1 Year", zh: "1 年")
        case .unlimited: return text("Unlimited", zh: "永久保留")
        }
    }

    /// Localized display label for shelf edge placement.
    public static func label(for edge: ShelfEdge) -> String {
        switch edge {
        case .bottom: return text("Bottom", zh: "底部")
        case .top: return text("Top", zh: "顶部")
        }
    }

    /// Localized display label for multi-monitor shelf screen selection modes.
    public static func label(for screenMode: ShelfScreenMode) -> String {
        switch screenMode {
        case .mouse: return text("Follow Mouse", zh: "跟随鼠标")
        case .focusedWindow: return text("Active Window Screen", zh: "当前焦点窗口所在屏")
        }
    }

    /// Localized display label for card size presets.
    public static func label(for preset: CardSizePreset) -> String {
        switch preset {
        case .compact: return text("Compact", zh: "紧凑")
        case .normal: return text("Normal", zh: "标准")
        case .large: return text("Large", zh: "大图")
        }
    }

    /// Localized display label for appearance modes.
    public static func label(for mode: AppearanceMode) -> String {
        switch mode {
        case .system: return text("System", zh: "跟随系统")
        case .light: return text("Light", zh: "浅色")
        case .dark: return text("Dark", zh: "深色")
        }
    }

    private static func detectSystemIsChinese() -> Bool {
        guard let preferred = Locale.preferredLanguages.first?.lowercased() else {
            return false
        }
        return preferred.hasPrefix("zh")
    }
}
