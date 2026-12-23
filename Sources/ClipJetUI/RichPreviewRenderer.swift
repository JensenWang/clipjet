import AppKit
import ClipJetCore
import Foundation

/// High-performance native rich-text renderer for ClipJet shelf cards and Quick Look previews.
/// Provides single-pass syntax highlighting, Markdown formatting, pure-Swift semantic HTML parsing
/// (with zero WebKit main-thread blocking), and readability-normalized RTF rendering backed by a bounded LRU cache.
@MainActor
public final class RichPreviewRenderer {
    /// Process-wide shared renderer instance with bounded LRU cache.
    public static let shared = RichPreviewRenderer()

    private nonisolated static let cardRichBlobMaxBytes = 512 * 1024
    private nonisolated static let quickLookRichBlobMaxBytes = 4 * 1024 * 1024
    private nonisolated static let cardPreviewMaxCharacters = 2_000
    private nonisolated static let maxHighlightedUTF16Length = 36_000
    private nonisolated static let maxHTMLScanCharacters = 120_000
    private nonisolated static let maxRawCacheInputBytes = 128 * 1024

    private let cache = NSCache<NSString, NSAttributedString>()
    private var codeLanguageCache: [String: String] = [:]
    private var markdownFlagCache: [String: Bool] = [:]
    private let renderQueue = DispatchQueue(
        label: "com.clipjet.ui.rich-preview-renderer",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private var inFlight: [String: [@MainActor (NSAttributedString) -> Void]] = [:]
    private var cacheGeneration: UInt64 = 0

    /// Creates a renderer configured with bounded entry count and memory cost limits.
    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    /// Evicts all cached attributed previews and prevents in-flight work from repopulating stale entries.
    public func clearCache() {
        cacheGeneration &+= 1
        cache.removeAllObjects()
        codeLanguageCache.removeAll(keepingCapacity: true)
        markdownFlagCache.removeAll(keepingCapacity: true)
    }

    // MARK: - Public Rendering API

    /// Highlights source code, SQL, Shell, JSON, XML, or Markdown tables in a single linear lexical pass.
    /// - Parameters:
    ///   - text: Source code text to render.
    ///   - language: Optional language hint (case-insensitive); inferred automatically when `nil`.
    ///   - isDark: `true` for dark-mode palette, `false` for light-mode palette.
    ///   - fontSize: Base monospaced font size in points (defaults to `11`).
    /// - Returns: Syntax-highlighted `NSAttributedString` using monospaced typography and `lineSpacing: 3`.
    public func renderCode(
        _ text: String,
        language: String?,
        isDark: Bool,
        fontSize: CGFloat = 11
    ) -> NSAttributedString {
        guard !text.isEmpty else { return NSAttributedString() }

        let resolvedLang = Self.resolveCodeLanguage(hint: language, text: text)
        let shouldCache = text.utf8.count <= Self.maxRawCacheInputBytes
        let key: NSString?
        if shouldCache {
            let fingerprint = Self.fnv1a64Hex(text.utf8)
            let rawKey = Self.makeCacheKey(
                contentHash: "raw:\(fingerprint)_\(text.utf8.count)",
                isDark: isDark,
                kind: "code:\(resolvedLang.rawValue)",
                fontSize: fontSize
            ) as NSString
            if let cached = cache.object(forKey: rawKey) {
                return cached
            }
            key = rawKey
        } else {
            key = nil
        }

        let rendered = Self.buildCodeAttributedString(
            text,
            language: resolvedLang,
            isDark: isDark,
            fontSize: fontSize
        )
        if let key {
            storeInCache(rendered, forKey: key)
        }
        return rendered
    }

    /// Renders Markdown prose into clean rich text by formatting headings, emphasis, inline code,
    /// fenced code blocks, links, blockquotes, task lists, and bullet markers while removing raw syntax noise.
    /// - Parameters:
    ///   - text: Raw Markdown source text.
    ///   - isDark: `true` for dark-mode palette, `false` for light-mode palette.
    ///   - fontSize: Base body font size in points (defaults to `12`).
    /// - Returns: Formatted `NSAttributedString`.
    public func renderMarkdown(
        _ text: String,
        isDark: Bool,
        fontSize: CGFloat = 12
    ) -> NSAttributedString {
        guard !text.isEmpty else { return NSAttributedString() }

        let shouldCache = text.utf8.count <= Self.maxRawCacheInputBytes
        let key: NSString?
        if shouldCache {
            let fingerprint = Self.fnv1a64Hex(text.utf8)
            let rawKey = Self.makeCacheKey(
                contentHash: "raw:\(fingerprint)_\(text.utf8.count)",
                isDark: isDark,
                kind: "md",
                fontSize: fontSize
            ) as NSString
            if let cached = cache.object(forKey: rawKey) {
                return cached
            }
            key = rawKey
        } else {
            key = nil
        }

        let rendered = Self.buildMarkdownAttributedString(
            text,
            isDark: isDark,
            fontSize: fontSize
        )
        if let key {
            storeInCache(rendered, forKey: key)
        }
        return rendered
    }

    /// Renders plain text with crisp Apple system typography, comfortable line spacing, and theme-aware ink color.
    /// - Parameters:
    ///   - text: Plain text to format.
    ///   - isDark: `true` for dark-mode foreground color, `false` for light-mode foreground color.
    ///   - fontSize: Font size in points (defaults to `12`).
    /// - Returns: Styled `NSAttributedString`.
    public func renderPlainText(
        _ text: String,
        isDark: Bool,
        fontSize: CGFloat = 12
    ) -> NSAttributedString {
        guard !text.isEmpty else { return NSAttributedString() }

        let shouldCache = text.utf8.count <= Self.maxRawCacheInputBytes
        let key: NSString?
        if shouldCache {
            let fingerprint = Self.fnv1a64Hex(text.utf8)
            let rawKey = Self.makeCacheKey(
                contentHash: "raw:\(fingerprint)_\(text.utf8.count)",
                isDark: isDark,
                kind: "plain",
                fontSize: fontSize
            ) as NSString
            if let cached = cache.object(forKey: rawKey) {
                return cached
            }
            key = rawKey
        } else {
            key = nil
        }

        let rendered = Self.buildPlainTextAttributedString(
            text,
            isDark: isDark,
            fontSize: fontSize
        )
        if let key {
            storeInCache(rendered, forKey: key)
        }
        return rendered
    }

    /// Parses HTML bytes into formatted rich text using a lightweight pure-Swift semantic parser.
    /// Skips `<style>`, `<script>`, `<head>`, and `<meta>` blocks and never invokes WebKit.
    /// - Parameters:
    ///   - data: Raw HTML payload bytes.
    ///   - fallbackText: Plain text rendered when `data` is empty or yields no visible text.
    ///   - isDark: `true` for dark-mode palette, `false` for light-mode palette.
    ///   - fontSize: Base body font size in points (defaults to `12`).
    /// - Returns: Formatted `NSAttributedString`.
    public func renderHTML(
        _ data: Data,
        fallbackText: String,
        isDark: Bool,
        fontSize: CGFloat = 12
    ) -> NSAttributedString {
        guard !data.isEmpty else {
            return renderPlainText(fallbackText, isDark: isDark, fontSize: fontSize)
        }

        let shouldCache = data.count <= Self.maxRawCacheInputBytes
        let key: NSString?
        if shouldCache {
            let fingerprint = Self.fnv1a64Hex(data)
            let rawKey = Self.makeCacheKey(
                contentHash: "raw:\(fingerprint)_\(data.count)",
                isDark: isDark,
                kind: "html",
                fontSize: fontSize
            ) as NSString
            if let cached = cache.object(forKey: rawKey) {
                return cached
            }
            key = rawKey
        } else {
            key = nil
        }

        let rendered = Self.buildHTMLAttributedString(
            data,
            fallbackText: fallbackText,
            isDark: isDark,
            fontSize: fontSize,
            maxOutputCharacters: nil
        )
        if let key {
            storeInCache(rendered, forKey: key)
        }
        return rendered
    }

    /// Parses RTF bytes and normalizes font sizes (`10.5...15pt`), foreground luminance, background blocks,
    /// and paragraph metrics for legible light and dark previews.
    /// - Parameters:
    ///   - data: Raw RTF payload bytes.
    ///   - fallbackText: Plain text rendered when RTF decoding fails or yields empty output.
    ///   - isDark: `true` for dark-mode normalization, `false` for light-mode normalization.
    ///   - fontSize: Target reference body font size in points (defaults to `12`).
    /// - Returns: Readability-normalized `NSAttributedString`.
    public func renderRTF(
        _ data: Data,
        fallbackText: String,
        isDark: Bool,
        fontSize: CGFloat = 12
    ) -> NSAttributedString {
        guard !data.isEmpty else {
            return renderPlainText(fallbackText, isDark: isDark, fontSize: fontSize)
        }

        let shouldCache = data.count <= Self.maxRawCacheInputBytes
        let key: NSString?
        if shouldCache {
            let fingerprint = Self.fnv1a64Hex(data)
            let rawKey = Self.makeCacheKey(
                contentHash: "raw:\(fingerprint)_\(data.count)",
                isDark: isDark,
                kind: "rtf",
                fontSize: fontSize
            ) as NSString
            if let cached = cache.object(forKey: rawKey) {
                return cached
            }
            key = rawKey
        } else {
            key = nil
        }

        let rendered = Self.buildRTFAttributedString(
            data,
            fallbackText: fallbackText,
            isDark: isDark,
            fontSize: fontSize,
            maxOutputCharacters: nil
        )
        if let key {
            storeInCache(rendered, forKey: key)
        }
        return rendered
    }

    /// Returns a previously rendered preview synchronously if resident in the bounded LRU cache.
    /// - Parameters:
    ///   - item: Clipboard item whose preview is requested.
    ///   - isDark: Active appearance polarity.
    ///   - fontSize: Target preview font size in points.
    /// - Returns: Cached `NSAttributedString`, or `nil` on a cache miss.
    public func cachedPreview(
        for item: ClipboardItem,
        isDark: Bool,
        fontSize: CGFloat
    ) -> NSAttributedString? {
        let kind = Self.previewKind(for: item)
        let key = Self.makeCacheKey(
            contentHash: item.contentHash,
            isDark: isDark,
            kind: kind.cacheTag,
            fontSize: fontSize
        ) as NSString
        return cache.object(forKey: key)
    }

    /// Loads and renders a clipboard item preview off the main thread, coalescing concurrent requests
    /// for identical `(contentHash, isDark, kind, fontSize)` keys and delivering the result on `@MainActor`.
    /// - Parameters:
    ///   - item: Clipboard item to render.
    ///   - store: Store providing `BlobStore` access for `.richText` HTML/RTF payloads.
    ///   - isDark: Active appearance polarity.
    ///   - fontSize: Target preview font size in points.
    ///   - completion: Main-actor closure receiving the rendered `NSAttributedString`.
    public func loadPreview(
        for item: ClipboardItem,
        store: ClipJetStore,
        isDark: Bool,
        fontSize: CGFloat,
        completion: @escaping @MainActor (NSAttributedString) -> Void
    ) {
        let kind = Self.previewKind(for: item)
        let key = Self.makeCacheKey(
            contentHash: item.contentHash,
            isDark: isDark,
            kind: kind.cacheTag,
            fontSize: fontSize
        )
        let nsKey = key as NSString

        if let cached = cache.object(forKey: nsKey) {
            completion(cached)
            return
        }

        // Coalesce duplicate requests while a background decode or highlight pass is already in flight.
        if inFlight[key] != nil {
            inFlight[key]?.append(completion)
            return
        }
        inFlight[key] = [completion]

        let requestGeneration = cacheGeneration
        let previewText = item.preview
        let richBlobHash = item.richBlobHash
        let richFormat = item.richFormat?.lowercased()
        let blobStore = store.blobStore

        renderQueue.async { [weak self] in
            let rendered: NSAttributedString
            switch kind {
            case .code:
                let cleaned = previewText
                    .trimmingCharacters(in: .newlines)
                    .replacingOccurrences(of: "\t", with: "  ")
                let lang = Self.resolveCodeLanguage(hint: nil, text: cleaned)
                rendered = Self.buildCodeAttributedString(
                    cleaned,
                    language: lang,
                    isDark: isDark,
                    fontSize: fontSize
                )

            case .markdown:
                let trimmed = previewText.trimmingCharacters(in: .whitespacesAndNewlines)
                rendered = Self.buildMarkdownAttributedString(
                    trimmed,
                    isDark: isDark,
                    fontSize: fontSize
                )

            case .html:
                let fallback = previewText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let hash = richBlobHash,
                   let data = blobStore.readBlob(hash: hash, fileExtension: richFormat ?? "html"),
                   !data.isEmpty,
                   data.count <= Self.cardRichBlobMaxBytes {
                    rendered = Self.buildHTMLAttributedString(
                        data,
                        fallbackText: fallback,
                        isDark: isDark,
                        fontSize: fontSize,
                        maxOutputCharacters: Self.cardPreviewMaxCharacters
                    )
                } else {
                    rendered = Self.buildPlainTextAttributedString(
                        fallback,
                        isDark: isDark,
                        fontSize: fontSize
                    )
                }

            case .rtf:
                let fallback = previewText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let hash = richBlobHash,
                   let data = blobStore.readBlob(hash: hash, fileExtension: richFormat ?? "rtf"),
                   !data.isEmpty,
                   data.count <= Self.cardRichBlobMaxBytes {
                    rendered = Self.buildRTFAttributedString(
                        data,
                        fallbackText: fallback,
                        isDark: isDark,
                        fontSize: fontSize,
                        maxOutputCharacters: Self.cardPreviewMaxCharacters
                    )
                } else {
                    rendered = Self.buildPlainTextAttributedString(
                        fallback,
                        isDark: isDark,
                        fontSize: fontSize
                    )
                }

            case .plain:
                let trimmed = previewText.trimmingCharacters(in: .whitespacesAndNewlines)
                rendered = Self.buildPlainTextAttributedString(
                    trimmed,
                    isDark: isDark,
                    fontSize: fontSize
                )
            }

            let box = SendableAttributedString(value: rendered)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let callbacks = self.inFlight.removeValue(forKey: key) ?? []
                    if self.cacheGeneration == requestGeneration {
                        self.storeInCache(box.value, forKey: key as NSString)
                    }
                    for callback in callbacks {
                        callback(box.value)
                    }
                }
            }
        }
    }

    // MARK: - Internal Fast Card Preview Helpers (120 Hz Scrolling)

    /// Returns a syntax-highlighted attributed preview and optional uppercase language badge for a `.code` card,
    /// caching both language classification and rendered `NSAttributedString` by `item.contentHash` for O(1) scroll reuse.
    /// - Parameters:
    ///   - item: Clipboard item to render.
    ///   - isDark: Active appearance polarity.
    ///   - fontSize: Base monospaced font size in points.
    /// - Returns: Tuple `(attributed, languageBadge)` ready to assign to the card label and footer badge.
    func cardCodePreview(
        for item: ClipboardItem,
        isDark: Bool,
        fontSize: CGFloat
    ) -> (attributed: NSAttributedString, languageBadge: String?) {
        let hash = item.contentHash
        let cacheKey = Self.makeCacheKey(
            contentHash: hash,
            isDark: isDark,
            kind: "card_code",
            fontSize: fontSize
        ) as NSString

        if let cachedAttr = cache.object(forKey: cacheKey),
           let cachedTag = codeLanguageCache[hash] {
            return (cachedAttr, cachedTag.isEmpty ? nil : cachedTag)
        }

        let cleaned = item.preview
            .trimmingCharacters(in: .newlines)
            .replacingOccurrences(of: "\t", with: "  ")
        let detectedLanguage: String?
        if let cachedTag = codeLanguageCache[hash] {
            detectedLanguage = cachedTag.isEmpty ? nil : cachedTag
        } else {
            let detected = ContentClassifier.detectCodeLanguage(cleaned)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            let normalized = (detected?.isEmpty == false) ? detected : nil
            if codeLanguageCache.count >= 600 {
                codeLanguageCache.removeAll(keepingCapacity: true)
            }
            codeLanguageCache[hash] = normalized ?? ""
            detectedLanguage = normalized
        }

        let resolvedLang = Self.resolveCodeLanguage(hint: detectedLanguage, text: cleaned)
        let rendered = Self.buildCodeAttributedString(
            cleaned,
            language: resolvedLang,
            isDark: isDark,
            fontSize: fontSize
        )
        storeInCache(rendered, forKey: cacheKey)
        return (rendered, detectedLanguage)
    }

    /// Returns a Markdown-formatted or plain-text attributed preview for a `.text` card,
    /// caching both Markdown classification and rendered `NSAttributedString` by `item.contentHash` for O(1) scroll reuse.
    /// - Parameters:
    ///   - item: Clipboard item to render.
    ///   - isDark: Active appearance polarity.
    ///   - fontSize: Base body font size in points.
    /// - Returns: Tuple `(attributed, isMarkdown)` indicating whether the `MD` footer badge should be displayed.
    func cardTextPreview(
        for item: ClipboardItem,
        isDark: Bool,
        fontSize: CGFloat
    ) -> (attributed: NSAttributedString, isMarkdown: Bool) {
        let hash = item.contentHash
        let isMarkdown: Bool
        if let cachedFlag = markdownFlagCache[hash] {
            isMarkdown = cachedFlag
        } else {
            let trimmed = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)
            let detected = ContentClassifier.looksLikeMarkdown(trimmed)
            if markdownFlagCache.count >= 600 {
                markdownFlagCache.removeAll(keepingCapacity: true)
            }
            markdownFlagCache[hash] = detected
            isMarkdown = detected
        }

        let cacheKey = Self.makeCacheKey(
            contentHash: hash,
            isDark: isDark,
            kind: isMarkdown ? "card_md" : "card_plain",
            fontSize: fontSize
        ) as NSString

        if let cachedAttr = cache.object(forKey: cacheKey) {
            return (cachedAttr, isMarkdown)
        }

        let trimmed = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        let rendered = isMarkdown
            ? Self.buildMarkdownAttributedString(trimmed, isDark: isDark, fontSize: fontSize)
            : Self.buildPlainTextAttributedString(trimmed, isDark: isDark, fontSize: fontSize)
        storeInCache(rendered, forKey: cacheKey)
        return (rendered, isMarkdown)
    }

    // MARK: - Internal Async Helper for Quick Look

    /// Renders full HTML or RTF payloads asynchronously off the main thread for `QuickLookController`,
    /// preserving full text without card truncation while protecting against multi-megabyte stalls.
    /// - Parameters:
    ///   - rtfData: Optional RTF payload bytes (preferred over HTML when both exist).
    ///   - htmlData: Optional HTML payload bytes.
    ///   - fallbackText: Plain text rendered when rich payloads are missing, oversized, or empty.
    ///   - isDark: Active appearance polarity.
    ///   - fontSize: Base font size in points.
    ///   - completion: Main-actor callback receiving the rendered `NSAttributedString`.
    func renderFullRichAsync(
        rtfData: Data?,
        htmlData: Data?,
        fallbackText: String,
        isDark: Bool,
        fontSize: CGFloat,
        completion: @escaping @MainActor (NSAttributedString) -> Void
    ) {
        renderQueue.async {
            let rendered: NSAttributedString
            if let rtfData, !rtfData.isEmpty, rtfData.count <= Self.quickLookRichBlobMaxBytes {
                rendered = Self.buildRTFAttributedString(
                    rtfData,
                    fallbackText: fallbackText,
                    isDark: isDark,
                    fontSize: fontSize,
                    maxOutputCharacters: nil
                )
            } else if let htmlData, !htmlData.isEmpty, htmlData.count <= Self.quickLookRichBlobMaxBytes {
                rendered = Self.buildHTMLAttributedString(
                    htmlData,
                    fallbackText: fallbackText,
                    isDark: isDark,
                    fontSize: fontSize,
                    maxOutputCharacters: nil
                )
            } else if ContentClassifier.looksLikeMarkdown(fallbackText) {
                rendered = Self.buildMarkdownAttributedString(
                    fallbackText,
                    isDark: isDark,
                    fontSize: fontSize
                )
            } else {
                rendered = Self.buildPlainTextAttributedString(
                    fallbackText,
                    isDark: isDark,
                    fontSize: fontSize
                )
            }

            let box = SendableAttributedString(value: rendered)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    completion(box.value)
                }
            }
        }
    }

    // MARK: - Cache & Classification Helpers

    private func storeInCache(_ value: NSAttributedString, forKey key: NSString) {
        let estimatedCost = max(64, value.length * 4)
        cache.setObject(value, forKey: key, cost: estimatedCost)
    }

    private enum PreviewKind {
        case code
        case markdown
        case html
        case rtf
        case plain

        var cacheTag: String {
            switch self {
            case .code: return "code"
            case .markdown: return "md"
            case .html: return "rich_html"
            case .rtf: return "rich_rtf"
            case .plain: return "plain"
            }
        }
    }

    private nonisolated static func previewKind(for item: ClipboardItem) -> PreviewKind {
        switch item.type {
        case .code:
            return .code
        case .richText:
            if item.richBlobHash != nil {
                return item.richFormat?.lowercased() == "html" ? .html : .rtf
            }
            return ContentClassifier.looksLikeMarkdown(item.preview) ? .markdown : .plain
        case .text:
            return ContentClassifier.looksLikeMarkdown(item.preview) ? .markdown : .plain
        default:
            return .plain
        }
    }

    private nonisolated static func makeCacheKey(
        contentHash: String,
        isDark: Bool,
        kind: String,
        fontSize: CGFloat
    ) -> String {
        let sizeTenths = Int((fontSize * 10.0).rounded())
        return "\(contentHash)|\(isDark ? "d" : "l")|\(kind)|\(sizeTenths)"
    }

    /// Computes a fast 64-bit FNV-1a hex digest for caching direct `render*` calls without SHA-256 overhead.
    private nonisolated static func fnv1a64Hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    // MARK: - Color Palettes (Apple Xcode / GitHub Style)

    private struct RenderPalette {
        let body: NSColor
        let secondary: NSColor
        let muted: NSColor
        let link: NSColor
        let inlineCodeText: NSColor
        let inlineCodeBackground: NSColor
        let quoteBar: NSColor
        let rule: NSColor
        let checkDone: NSColor
        let bullet: NSColor
        let markBackground: NSColor

        // Syntax highlighting tokens
        let codePlain: NSColor
        let keyword: NSColor
        let string: NSColor
        let backtickIdent: NSColor
        let comment: NSColor
        let number: NSColor
        let type: NSColor
        let annotation: NSColor
        let shellFlag: NSColor
        let shellCommand: NSColor
        let jsonKey: NSColor
        let xmlTag: NSColor
        let xmlAttr: NSColor
        let tablePipe: NSColor
        let tableDivider: NSColor
        let codeBlockBackground: NSColor

        nonisolated static func forMode(isDark: Bool) -> RenderPalette {
            if isDark {
                return RenderPalette(
                    body: NSColor(srgbRed: 0.925, green: 0.933, blue: 0.949, alpha: 1.0),
                    secondary: NSColor(srgbRed: 0.655, green: 0.690, blue: 0.745, alpha: 1.0),
                    muted: NSColor(srgbRed: 0.498, green: 0.541, blue: 0.600, alpha: 1.0),
                    link: NSColor(srgbRed: 0.345, green: 0.651, blue: 1.000, alpha: 1.0),
                    inlineCodeText: NSColor(srgbRed: 0.945, green: 0.569, blue: 0.643, alpha: 1.0),
                    inlineCodeBackground: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.095),
                    quoteBar: NSColor(srgbRed: 0.345, green: 0.651, blue: 1.000, alpha: 0.75),
                    rule: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.22),
                    checkDone: NSColor(srgbRed: 0.247, green: 0.725, blue: 0.314, alpha: 1.0),
                    bullet: NSColor(srgbRed: 0.490, green: 0.650, blue: 0.880, alpha: 0.95),
                    markBackground: NSColor(srgbRed: 0.953, green: 0.769, blue: 0.255, alpha: 0.24),
                    codePlain: NSColor(srgbRed: 0.902, green: 0.929, blue: 0.953, alpha: 1.0),
                    keyword: NSColor(srgbRed: 0.988, green: 0.373, blue: 0.639, alpha: 1.0),
                    string: NSColor(srgbRed: 0.988, green: 0.416, blue: 0.365, alpha: 1.0),
                    backtickIdent: NSColor(srgbRed: 0.404, green: 0.835, blue: 0.910, alpha: 1.0),
                    comment: NSColor(srgbRed: 0.498, green: 0.549, blue: 0.596, alpha: 1.0),
                    number: NSColor(srgbRed: 0.816, green: 0.749, blue: 0.412, alpha: 1.0),
                    type: NSColor(srgbRed: 0.365, green: 0.847, blue: 1.000, alpha: 1.0),
                    annotation: NSColor(srgbRed: 0.992, green: 0.561, blue: 0.247, alpha: 1.0),
                    shellFlag: NSColor(srgbRed: 0.475, green: 0.753, blue: 1.000, alpha: 1.0),
                    shellCommand: NSColor(srgbRed: 0.337, green: 0.827, blue: 0.392, alpha: 1.0),
                    jsonKey: NSColor(srgbRed: 0.475, green: 0.753, blue: 1.000, alpha: 1.0),
                    xmlTag: NSColor(srgbRed: 0.494, green: 0.906, blue: 0.529, alpha: 1.0),
                    xmlAttr: NSColor(srgbRed: 0.475, green: 0.753, blue: 1.000, alpha: 1.0),
                    tablePipe: NSColor(srgbRed: 0.247, green: 0.725, blue: 0.314, alpha: 0.92),
                    tableDivider: NSColor(srgbRed: 0.431, green: 0.463, blue: 0.506, alpha: 1.0),
                    codeBlockBackground: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.06)
                )
            }

            return RenderPalette(
                body: NSColor(srgbRed: 0.114, green: 0.118, blue: 0.129, alpha: 1.0),
                secondary: NSColor(srgbRed: 0.361, green: 0.392, blue: 0.435, alpha: 1.0),
                muted: NSColor(srgbRed: 0.510, green: 0.545, blue: 0.592, alpha: 1.0),
                link: NSColor(srgbRed: 0.035, green: 0.412, blue: 0.855, alpha: 1.0),
                inlineCodeText: NSColor(srgbRed: 0.690, green: 0.153, blue: 0.341, alpha: 1.0),
                inlineCodeBackground: NSColor(srgbRed: 0.431, green: 0.463, blue: 0.506, alpha: 0.13),
                quoteBar: NSColor(srgbRed: 0.035, green: 0.412, blue: 0.855, alpha: 0.65),
                rule: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.18),
                checkDone: NSColor(srgbRed: 0.043, green: 0.541, blue: 0.373, alpha: 1.0),
                bullet: NSColor(srgbRed: 0.035, green: 0.412, blue: 0.855, alpha: 0.85),
                markBackground: NSColor(srgbRed: 1.0, green: 0.875, blue: 0.369, alpha: 0.34),
                codePlain: NSColor(srgbRed: 0.122, green: 0.137, blue: 0.157, alpha: 1.0),
                keyword: NSColor(srgbRed: 0.608, green: 0.137, blue: 0.576, alpha: 1.0),
                string: NSColor(srgbRed: 0.769, green: 0.102, blue: 0.086, alpha: 1.0),
                backtickIdent: NSColor(srgbRed: 0.043, green: 0.431, blue: 0.471, alpha: 1.0),
                comment: NSColor(srgbRed: 0.431, green: 0.467, blue: 0.506, alpha: 1.0),
                number: NSColor(srgbRed: 0.106, green: 0.310, blue: 0.847, alpha: 1.0),
                type: NSColor(srgbRed: 0.043, green: 0.310, blue: 0.475, alpha: 1.0),
                annotation: NSColor(srgbRed: 0.541, green: 0.294, blue: 0.031, alpha: 1.0),
                shellFlag: NSColor(srgbRed: 0.035, green: 0.412, blue: 0.855, alpha: 1.0),
                shellCommand: NSColor(srgbRed: 0.059, green: 0.482, blue: 0.345, alpha: 1.0),
                jsonKey: NSColor(srgbRed: 0.020, green: 0.314, blue: 0.682, alpha: 1.0),
                xmlTag: NSColor(srgbRed: 0.067, green: 0.388, blue: 0.161, alpha: 1.0),
                xmlAttr: NSColor(srgbRed: 0.020, green: 0.314, blue: 0.682, alpha: 1.0),
                tablePipe: NSColor(srgbRed: 0.043, green: 0.541, blue: 0.373, alpha: 0.88),
                tableDivider: NSColor(srgbRed: 0.549, green: 0.584, blue: 0.624, alpha: 1.0),
                codeBlockBackground: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.045)
            )
        }
    }

    // MARK: - Plain Text Builder

    private nonisolated static func buildPlainTextAttributedString(
        _ text: String,
        isDark: Bool,
        fontSize: CGFloat
    ) -> NSAttributedString {
        guard !text.isEmpty else { return NSAttributedString() }
        let palette = RenderPalette.forMode(isDark: isDark)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping

        return NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: palette.body,
                .paragraphStyle: paragraph
            ]
        )
    }

    // MARK: - Single-Pass Lexical Code Highlighter

    private enum CodeLanguage: String {
        case sql
        case java
        case swift
        case javascript
        case typescript
        case python
        case go
        case rust
        case shell
        case json
        case xml
        case yaml
        case markdownTable
        case generic

        nonisolated static func fromHint(_ raw: String?) -> CodeLanguage? {
            guard let raw else { return nil }
            let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !normalized.isEmpty else { return nil }

            switch normalized {
            case "sql", "mysql", "postgres", "postgresql", "sqlite", "tsql", "plsql", "hive", "odps":
                return .sql
            case "java", "kotlin", "kt", "scala", "c", "cpp", "c++", "objc", "objective-c", "csharp", "cs":
                return .java
            case "swift":
                return .swift
            case "js", "javascript", "jsx", "mjs", "cjs":
                return .javascript
            case "ts", "typescript", "tsx":
                return .typescript
            case "py", "python", "python3":
                return .python
            case "go", "golang":
                return .go
            case "rust", "rs":
                return .rust
            case "sh", "bash", "zsh", "shell", "fish", "terminal", "console", "cli":
                return .shell
            case "json", "jsonc", "jsonl":
                return .json
            case "xml", "html", "xhtml", "svg", "plist", "xaml":
                return .xml
            case "yaml", "yml":
                return .yaml
            case "markdown", "md", "table", "markdown-table", "markdown_table", "md-table", "markdown table":
                return .markdownTable
            default:
                return nil
            }
        }
    }

    private nonisolated static func resolveCodeLanguage(hint: String?, text: String) -> CodeLanguage {
        if let explicit = CodeLanguage.fromHint(hint) {
            return explicit
        }
        if let detected = ContentClassifier.detectCodeLanguage(text),
           let mapped = CodeLanguage.fromHint(detected) {
            return mapped
        }
        return inferCodeLanguageFast(text)
    }

    /// Ultra-fast structural fallback when no explicit or classifier language hint matched.
    private nonisolated static func inferCodeLanguageFast(_ text: String) -> CodeLanguage {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .generic }

        if trimmed.hasPrefix("#!/") || trimmed.hasPrefix("$ ") {
            return .shell
        }
        if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")), trimmed.contains("\":") {
            return .json
        }
        if trimmed.hasPrefix("<"), trimmed.contains(">") {
            return .xml
        }
        if trimmed.contains("|"), trimmed.contains("---"), hasMarkdownTableDividerLine(trimmed) {
            return .markdownTable
        }

        let upperPrefix = trimmed.prefix(96).uppercased()
        if upperPrefix.hasPrefix("SELECT ") || upperPrefix.hasPrefix("WITH ")
            || upperPrefix.hasPrefix("INSERT ") || upperPrefix.hasPrefix("UPDATE ")
            || upperPrefix.hasPrefix("DELETE ") || upperPrefix.hasPrefix("CREATE ")
            || upperPrefix.hasPrefix("ALTER ") || upperPrefix.hasPrefix("DROP ") {
            return .sql
        }

        return .generic
    }

    private nonisolated static func hasMarkdownTableDividerLine(_ text: String) -> Bool {
        for line in text.split(whereSeparator: { $0.isNewline }).prefix(8) {
            if isTableDividerLine(line) {
                return true
            }
        }
        return false
    }

    private nonisolated static func isTableDividerLine<S: StringProtocol>(_ line: S) -> Bool {
        var dashCount = 0
        var hasPipe = false
        for ch in line {
            switch ch {
            case "-":
                dashCount += 1
            case "|":
                hasPipe = true
            case ":", " ", "\t":
                continue
            default:
                return false
            }
        }
        return hasPipe && dashCount >= 2
    }

    private nonisolated static func buildCodeAttributedString(
        _ text: String,
        language: CodeLanguage,
        isDark: Bool,
        fontSize: CGFloat
    ) -> NSAttributedString {
        let palette = RenderPalette.forMode(isDark: isDark)
        let regularFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let mediumFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
        let semiboldFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping

        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: regularFont,
                .foregroundColor: palette.codePlain,
                .paragraphStyle: paragraph
            ]
        )

        let units = ContiguousArray(text.utf16)
        let limit = min(units.count, Self.maxHighlightedUTF16Length)
        guard limit > 0 else { return attributed }

        switch language {
        case .json:
            highlightJSON(
                units: units,
                limit: limit,
                into: attributed,
                palette: palette,
                mediumFont: mediumFont
            )
        case .xml:
            highlightXML(
                units: units,
                limit: limit,
                into: attributed,
                palette: palette,
                mediumFont: mediumFont
            )
        case .yaml:
            highlightYAML(
                units: units,
                limit: limit,
                into: attributed,
                palette: palette,
                mediumFont: mediumFont
            )
        case .markdownTable:
            highlightMarkdownTable(
                units: units,
                limit: limit,
                into: attributed,
                palette: palette,
                semiboldFont: semiboldFont
            )
        case .shell:
            highlightShell(
                units: units,
                limit: limit,
                into: attributed,
                palette: palette,
                mediumFont: mediumFont
            )
        case .sql:
            highlightSQL(
                units: units,
                limit: limit,
                into: attributed,
                palette: palette,
                mediumFont: mediumFont
            )
        case .swift, .java, .javascript, .typescript, .python, .go, .rust, .generic:
            highlightProgrammingLanguage(
                language: language,
                units: units,
                limit: limit,
                into: attributed,
                palette: palette,
                mediumFont: mediumFont
            )
        }

        return attributed
    }

    // MARK: - Specialized Code Scanners (UTF-16 Single Pass)

    private nonisolated static func highlightJSON(
        units: ContiguousArray<UInt16>,
        limit: Int,
        into attributed: NSMutableAttributedString,
        palette: RenderPalette,
        mediumFont: NSFont
    ) {
        var i = 0
        while i < limit {
            let c = units[i]

            // Optional JSONC comments (`//` and `/* ... */`).
            if c == 0x2F, i + 1 < limit {
                let next = units[i + 1]
                if next == 0x2F {
                    let end = scanLineEnd(units, from: i + 2, limit: limit)
                    attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                    i = end
                    continue
                }
                if next == 0x2A {
                    let end = scanBlockComment(units, from: i + 2, limit: limit, nested: false)
                    attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                    i = end
                    continue
                }
            }

            // Quoted strings: distinguish object keys (`"key":`) from string values.
            if c == 0x22 {
                let end = scanQuoted(units, from: i, quote: 0x22, limit: limit, allowNewline: false)
                var probe = end
                while probe < limit, isASCIIWhitespace(units[probe]) {
                    probe += 1
                }
                let range = NSRange(location: i, length: end - i)
                if probe < limit, units[probe] == 0x3A {
                    attributed.addAttributes([.foregroundColor: palette.jsonKey, .font: mediumFont], range: range)
                } else {
                    attributed.addAttribute(.foregroundColor, value: palette.string, range: range)
                }
                i = end
                continue
            }

            // Numeric literals including negative sign.
            if isASCIIDigit(c) || (c == 0x2D && i + 1 < limit && isASCIIDigit(units[i + 1])) {
                let start = i
                if c == 0x2D { i += 1 }
                let end = scanNumber(units, from: i, limit: limit)
                attributed.addAttribute(.foregroundColor, value: palette.number, range: NSRange(location: start, length: end - start))
                i = end
                continue
            }

            // JSON literals (`true`, `false`, `null`).
            if isASCIIIdentStart(c) {
                let end = scanIdentifier(units, from: i, limit: limit)
                let len = end - i
                if len == 4 || len == 5 {
                    let word = String(decoding: units[i..<end], as: UTF16.self)
                    if word == "true" || word == "false" || word == "null" {
                        attributed.addAttributes(
                            [.foregroundColor: palette.keyword, .font: mediumFont],
                            range: NSRange(location: i, length: len)
                        )
                    }
                }
                i = end
                continue
            }

            i += 1
        }
    }

    private nonisolated static func highlightXML(
        units: ContiguousArray<UInt16>,
        limit: Int,
        into attributed: NSMutableAttributedString,
        palette: RenderPalette,
        mediumFont: NSFont
    ) {
        var i = 0
        while i < limit {
            let c = units[i]
            guard c == 0x3C else { // '<'
                i += 1
                continue
            }

            // XML comment `<!-- ... -->`.
            if i + 3 < limit, units[i + 1] == 0x21, units[i + 2] == 0x2D, units[i + 3] == 0x2D {
                var end = i + 4
                while end + 2 < limit {
                    if units[end] == 0x2D, units[end + 1] == 0x2D, units[end + 2] == 0x3E {
                        end += 3
                        break
                    }
                    end += 1
                }
                if end + 2 >= limit { end = limit }
                attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Processing instructions `<?...?>` or declarations `<!DOCTYPE ...>`.
            if i + 1 < limit, (units[i + 1] == 0x3F || units[i + 1] == 0x21) {
                var end = i + 2
                while end < limit, units[end] != 0x3E {
                    end += 1
                }
                if end < limit { end += 1 }
                attributed.addAttribute(.foregroundColor, value: palette.annotation, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Opening or closing tag `<tag attr="val">`.
            var cursor = i + 1
            if cursor < limit, units[cursor] == 0x2F { // '/'
                cursor += 1
            }
            guard cursor < limit, isASCIIAlpha(units[cursor]) else {
                i += 1
                continue
            }

            // Dim '<' or '</'.
            attributed.addAttribute(.foregroundColor, value: palette.muted, range: NSRange(location: i, length: cursor - i))

            let nameStart = cursor
            while cursor < limit, isXMLNameChar(units[cursor]) {
                cursor += 1
            }
            attributed.addAttributes(
                [.foregroundColor: palette.xmlTag, .font: mediumFont],
                range: NSRange(location: nameStart, length: cursor - nameStart)
            )

            // Scan attributes inside the tag until '>'.
            while cursor < limit {
                let ch = units[cursor]
                if ch == 0x3E { // '>'
                    attributed.addAttribute(.foregroundColor, value: palette.muted, range: NSRange(location: cursor, length: 1))
                    cursor += 1
                    break
                }
                if ch == 0x2F, cursor + 1 < limit, units[cursor + 1] == 0x3E { // '/>'
                    attributed.addAttribute(.foregroundColor, value: palette.muted, range: NSRange(location: cursor, length: 2))
                    cursor += 2
                    break
                }
                if ch == 0x22 || ch == 0x27 {
                    let end = scanQuoted(units, from: cursor, quote: ch, limit: limit, allowNewline: true)
                    attributed.addAttribute(.foregroundColor, value: palette.string, range: NSRange(location: cursor, length: end - cursor))
                    cursor = end
                    continue
                }
                if isASCIIAlpha(ch) || ch == 0x5F {
                    let attrStart = cursor
                    while cursor < limit, isXMLNameChar(units[cursor]) {
                        cursor += 1
                    }
                    attributed.addAttribute(
                        .foregroundColor,
                        value: palette.xmlAttr,
                        range: NSRange(location: attrStart, length: cursor - attrStart)
                    )
                    continue
                }
                cursor += 1
            }
            i = cursor
        }
    }

    private nonisolated static func highlightYAML(
        units: ContiguousArray<UInt16>,
        limit: Int,
        into attributed: NSMutableAttributedString,
        palette: RenderPalette,
        mediumFont: NSFont
    ) {
        var pos = 0
        while pos < limit {
            let lineEnd = scanLineEnd(units, from: pos, limit: limit)
            var i = pos
            while i < lineEnd, (units[i] == 0x20 || units[i] == 0x09) { i += 1 }

            // Whole-line comment `# ...` or document separator `---`.
            if i < lineEnd, units[i] == 0x23 {
                attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: lineEnd - i))
                pos = lineEnd < limit ? lineEnd + 1 : limit
                continue
            }
            if i + 2 < lineEnd, units[i] == 0x2D, units[i + 1] == 0x2D, units[i + 2] == 0x2D {
                attributed.addAttribute(.foregroundColor, value: palette.muted, range: NSRange(location: i, length: lineEnd - i))
                pos = lineEnd < limit ? lineEnd + 1 : limit
                continue
            }

            // Optional list dash `- `.
            if i < lineEnd, units[i] == 0x2D, (i + 1 == lineEnd || units[i + 1] == 0x20) {
                attributed.addAttribute(.foregroundColor, value: palette.keyword, range: NSRange(location: i, length: 1))
                i += 1
                while i < lineEnd, units[i] == 0x20 { i += 1 }
            }

            // Detect `key:` mapping prefix before scanning the value region.
            let keyStart = i
            var colonIdx: Int?
            var probe = keyStart
            while probe < lineEnd {
                let c = units[probe]
                if c == 0x22 || c == 0x27 || c == 0x23 { break }
                if c == 0x3A, (probe + 1 == lineEnd || units[probe + 1] == 0x20 || units[probe + 1] == 0x09) {
                    colonIdx = probe
                    break
                }
                probe += 1
            }

            if let colon = colonIdx, colon > keyStart {
                attributed.addAttributes(
                    [.foregroundColor: palette.jsonKey, .font: mediumFont],
                    range: NSRange(location: keyStart, length: colon - keyStart)
                )
                i = colon + 1
            }

            // Scan value tokens on the remainder of the line.
            while i < lineEnd {
                let c = units[i]
                if c == 0x23, (i == pos || isASCIIWhitespace(units[i - 1])) {
                    attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: lineEnd - i))
                    break
                }
                if c == 0x22 || c == 0x27 {
                    let end = scanQuoted(units, from: i, quote: c, limit: lineEnd, allowNewline: false)
                    attributed.addAttribute(.foregroundColor, value: palette.string, range: NSRange(location: i, length: end - i))
                    i = end
                    continue
                }
                if isASCIIDigit(c), (i == pos || !isASCIIIdentContinue(units[i - 1])) {
                    let end = scanNumber(units, from: i, limit: lineEnd)
                    if end == lineEnd || isASCIIWhitespace(units[end]) || units[end] == 0x2C || units[end] == 0x5D {
                        attributed.addAttribute(.foregroundColor, value: palette.number, range: NSRange(location: i, length: end - i))
                        i = end
                        continue
                    }
                }
                if isASCIIIdentStart(c) {
                    let end = scanIdentifier(units, from: i, limit: lineEnd)
                    let len = end - i
                    if len >= 2 && len <= 5 {
                        let lower = String(decoding: units[i..<end], as: UTF16.self).lowercased()
                        if lower == "true" || lower == "false" || lower == "null" || lower == "yes" || lower == "no" {
                            attributed.addAttributes(
                                [.foregroundColor: palette.keyword, .font: mediumFont],
                                range: NSRange(location: i, length: len)
                            )
                        }
                    }
                    i = end
                    continue
                }
                i += 1
            }

            pos = lineEnd < limit ? lineEnd + 1 : limit
        }
    }

    private nonisolated static func highlightMarkdownTable(
        units: ContiguousArray<UInt16>,
        limit: Int,
        into attributed: NSMutableAttributedString,
        palette: RenderPalette,
        semiboldFont: NSFont
    ) {
        var lineRanges: [(start: Int, end: Int, isDivider: Bool)] = []
        lineRanges.reserveCapacity(16)

        var pos = 0
        while pos < limit {
            let lineEnd = scanLineEnd(units, from: pos, limit: limit)
            let isDiv = isTableDividerUTF16(units, start: pos, end: lineEnd)
            lineRanges.append((pos, lineEnd, isDiv))
            pos = lineEnd < limit ? lineEnd + 1 : limit
        }

        for idx in 0..<lineRanges.count {
            let line = lineRanges[idx]
            let length = line.end - line.start
            guard length > 0 else { continue }

            if line.isDivider {
                attributed.addAttribute(
                    .foregroundColor,
                    value: palette.tableDivider,
                    range: NSRange(location: line.start, length: length)
                )
                for p in line.start..<line.end where units[p] == 0x7C || units[p] == 0x3A { // '|' or ':'
                    attributed.addAttribute(.foregroundColor, value: palette.tablePipe, range: NSRange(location: p, length: 1))
                }
                continue
            }

            // Highlight header row immediately preceding a divider row.
            let isHeaderRow = (idx + 1 < lineRanges.count) && lineRanges[idx + 1].isDivider
            if isHeaderRow {
                attributed.addAttribute(.font, value: semiboldFont, range: NSRange(location: line.start, length: length))
            }

            var p = line.start
            while p < line.end {
                let c = units[p]
                if c == 0x7C { // '|'
                    attributed.addAttribute(.foregroundColor, value: palette.tablePipe, range: NSRange(location: p, length: 1))
                    p += 1
                    continue
                }
                if c == 0x60 { // inline `code`
                    let end = scanQuoted(units, from: p, quote: 0x60, limit: line.end, allowNewline: false)
                    attributed.addAttribute(.foregroundColor, value: palette.backtickIdent, range: NSRange(location: p, length: end - p))
                    p = end
                    continue
                }
                if !isHeaderRow, isASCIIDigit(c), (p == line.start || !isASCIIIdentContinue(units[p - 1])) {
                    let end = scanNumber(units, from: p, limit: line.end)
                    attributed.addAttribute(.foregroundColor, value: palette.number, range: NSRange(location: p, length: end - p))
                    p = end
                    continue
                }
                p += 1
            }
        }
    }

    private nonisolated static func highlightShell(
        units: ContiguousArray<UInt16>,
        limit: Int,
        into attributed: NSMutableAttributedString,
        palette: RenderPalette,
        mediumFont: NSFont
    ) {
        var i = 0
        var expectCommand = true

        while i < limit {
            let c = units[i]

            if c == 0x0A || c == 0x0D { // newline
                expectCommand = true
                i += 1
                continue
            }
            if c == 0x20 || c == 0x09 { // space or tab
                i += 1
                continue
            }

            // Shell comment `# ...` when starting a token.
            if c == 0x23, (i == 0 || isASCIIWhitespace(units[i - 1])) {
                let end = scanLineEnd(units, from: i + 1, limit: limit)
                attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Prompt prefix `$ ` at line start.
            if expectCommand, c == 0x24, i + 1 < limit, units[i + 1] == 0x20 {
                attributed.addAttribute(.foregroundColor, value: palette.muted, range: NSRange(location: i, length: 1))
                i += 2
                continue
            }

            // Strings `'...'`, `"..."`, and backticks.
            if c == 0x22 || c == 0x27 || c == 0x60 {
                let end = scanQuoted(units, from: i, quote: c, limit: limit, allowNewline: true)
                let color = (c == 0x60) ? palette.backtickIdent : palette.string
                attributed.addAttribute(.foregroundColor, value: color, range: NSRange(location: i, length: end - i))
                expectCommand = false
                i = end
                continue
            }

            // Variable / command substitution `$VAR`, `${VAR}`, `$(...)`.
            if c == 0x24 {
                let start = i
                i += 1
                if i < limit, units[i] == 0x7B { // '${...}'
                    i += 1
                    while i < limit, units[i] != 0x7D, units[i] != 0x0A { i += 1 }
                    if i < limit, units[i] == 0x7D { i += 1 }
                } else if i < limit, (isASCIIIdentStart(units[i]) || isASCIIDigit(units[i]) || units[i] == 0x3F || units[i] == 0x40 || units[i] == 0x2A) {
                    while i < limit, isASCIIIdentContinue(units[i]) { i += 1 }
                }
                attributed.addAttribute(.foregroundColor, value: palette.annotation, range: NSRange(location: start, length: i - start))
                expectCommand = false
                continue
            }

            // Command chain & pipe operators reset command-position expectation.
            if c == 0x7C || c == 0x26 || c == 0x3B { // '|', '&', ';'
                var end = i + 1
                if end < limit, (units[end] == c) {
                    end += 1
                }
                attributed.addAttribute(.foregroundColor, value: palette.keyword, range: NSRange(location: i, length: end - i))
                expectCommand = true
                i = end
                continue
            }

            // Redirections `>>`, `>`, `<`, `2>&1`.
            if c == 0x3E || c == 0x3C {
                var end = i + 1
                if end < limit, units[end] == c || units[end] == 0x26 {
                    end += 1
                }
                attributed.addAttribute(.foregroundColor, value: palette.keyword, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Shell flags like `-la` or `--no-cache`.
            if c == 0x2D, (i == 0 || isASCIIWhitespace(units[i - 1])), i + 1 < limit,
               (isASCIIAlpha(units[i + 1]) || units[i + 1] == 0x2D) {
                var end = i + 1
                while end < limit, !isASCIIWhitespace(units[end]), units[end] != 0x3D, units[end] != 0x3B, units[end] != 0x7C {
                    end += 1
                }
                attributed.addAttribute(.foregroundColor, value: palette.shellFlag, range: NSRange(location: i, length: end - i))
                expectCommand = false
                i = end
                continue
            }

            // Standalone numeric token.
            if isASCIIDigit(c), (i == 0 || isASCIIWhitespace(units[i - 1]) || units[i - 1] == 0x3D) {
                let end = scanNumber(units, from: i, limit: limit)
                if end == limit || isASCIIWhitespace(units[end]) || units[end] == 0x3B || units[end] == 0x29 || units[end] == 0x7C {
                    attributed.addAttribute(.foregroundColor, value: palette.number, range: NSRange(location: i, length: end - i))
                    expectCommand = false
                    i = end
                    continue
                }
            }

            // Bare word token: keyword, inline env assignment, or leading command name.
            if isShellWordChar(c) {
                let start = i
                while i < limit, isShellWordChar(units[i]) {
                    i += 1
                }
                let wordLen = i - start
                let range = NSRange(location: start, length: wordLen)

                // Inline environment variable assignment like `JAVA_HOME=/path` keeps `expectCommand` true.
                if i < limit, units[i] == 0x3D {
                    attributed.addAttribute(.foregroundColor, value: palette.annotation, range: range)
                    i += 1
                    continue
                }

                if wordLen <= 24 {
                    let word = String(decoding: units[start..<i], as: UTF16.self)
                    if Self.shellKeywords.contains(word) {
                        attributed.addAttributes([.foregroundColor: palette.keyword, .font: mediumFont], range: range)
                        // Commands like `sudo`, `env`, `do`, `then` are immediately followed by another command.
                        expectCommand = (word == "sudo" || word == "env" || word == "then" || word == "do" || word == "else")
                        continue
                    }
                    if expectCommand {
                        attributed.addAttributes([.foregroundColor: palette.shellCommand, .font: mediumFont], range: range)
                        expectCommand = false
                        continue
                    }
                }
                expectCommand = false
                continue
            }

            i += 1
        }
    }

    private nonisolated static func highlightSQL(
        units: ContiguousArray<UInt16>,
        limit: Int,
        into attributed: NSMutableAttributedString,
        palette: RenderPalette,
        mediumFont: NSFont
    ) {
        var i = 0
        while i < limit {
            let c = units[i]

            // Line comment `-- ...`.
            if c == 0x2D, i + 1 < limit, units[i + 1] == 0x2D {
                let end = scanLineEnd(units, from: i + 2, limit: limit)
                attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // MySQL `# ...` line comment.
            if c == 0x23 {
                let end = scanLineEnd(units, from: i + 1, limit: limit)
                attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Block comment `/* ... */`.
            if c == 0x2F, i + 1 < limit, units[i + 1] == 0x2A {
                let end = scanBlockComment(units, from: i + 2, limit: limit, nested: false)
                attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Single-quoted SQL string literal (handles doubled `''` and `\'`).
            if c == 0x27 {
                let end = scanSQLString(units, from: i, limit: limit)
                attributed.addAttribute(.foregroundColor, value: palette.string, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Backtick or double-quoted SQL table/column identifiers.
            if c == 0x60 || c == 0x22 {
                let end = scanQuoted(units, from: i, quote: c, limit: limit, allowNewline: false)
                attributed.addAttribute(.foregroundColor, value: palette.backtickIdent, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Named parameter or variable (`:id`, `@user`, `$1`).
            if (c == 0x3A || c == 0x40 || c == 0x24), i + 1 < limit, isASCIIIdentContinue(units[i + 1]) {
                let start = i
                i += 1
                while i < limit, isASCIIIdentContinue(units[i]) { i += 1 }
                attributed.addAttribute(.foregroundColor, value: palette.annotation, range: NSRange(location: start, length: i - start))
                continue
            }

            // Numeric literal.
            if isASCIIDigit(c), (i == 0 || !isASCIIIdentContinue(units[i - 1])) {
                let end = scanNumber(units, from: i, limit: limit)
                attributed.addAttribute(.foregroundColor, value: palette.number, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Case-insensitive SQL keywords, types, and aggregate/window functions.
            if isASCIIIdentStart(c) {
                let end = scanIdentifier(units, from: i, limit: limit)
                let len = end - i
                if len >= 2 && len <= 24 {
                    let upper = String(decoding: units[i..<end], as: UTF16.self).uppercased()
                    let range = NSRange(location: i, length: len)
                    if Self.sqlKeywords.contains(upper) {
                        attributed.addAttributes([.foregroundColor: palette.keyword, .font: mediumFont], range: range)
                    } else if Self.sqlTypesAndBuiltins.contains(upper) {
                        attributed.addAttribute(.foregroundColor, value: palette.type, range: range)
                    }
                }
                i = end
                continue
            }

            i += 1
        }
    }

    private nonisolated static func highlightProgrammingLanguage(
        language: CodeLanguage,
        units: ContiguousArray<UInt16>,
        limit: Int,
        into attributed: NSMutableAttributedString,
        palette: RenderPalette,
        mediumFont: NSFont
    ) {
        let keywords = Self.keywordSet(for: language)
        let builtins = Self.builtinTypeSet(for: language)
        let isPython = (language == .python)
        let isSwift = (language == .swift)
        let isRust = (language == .rust)

        var i = 0
        while i < limit {
            let c = units[i]

            // Hash comments (Python or shebang) and preprocessor/Rust attributes (`#if`, `#[derive]`).
            if c == 0x23 {
                if isPython || (i == 0 && i + 1 < limit && units[i + 1] == 0x21) {
                    let end = scanLineEnd(units, from: i + 1, limit: limit)
                    attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                    i = end
                    continue
                }
                if isRust, i + 1 < limit, (units[i + 1] == 0x5B || (units[i + 1] == 0x21 && i + 2 < limit && units[i + 2] == 0x5B)) {
                    var end = i + 2
                    var depth = 0
                    while end < limit {
                        if units[end] == 0x5B { depth += 1 }
                        else if units[end] == 0x5D {
                            depth -= 1
                            if depth <= 0 { end += 1; break }
                        }
                        end += 1
                    }
                    attributed.addAttribute(.foregroundColor, value: palette.annotation, range: NSRange(location: i, length: end - i))
                    i = end
                    continue
                }
                if i + 1 < limit, isASCIIAlpha(units[i + 1]) {
                    let end = scanIdentifier(units, from: i + 1, limit: limit)
                    attributed.addAttribute(.foregroundColor, value: palette.annotation, range: NSRange(location: i, length: end - i))
                    i = end
                    continue
                }
            }

            // C-style `//` and `/* ... */` comments.
            if !isPython, c == 0x2F, i + 1 < limit {
                let next = units[i + 1]
                if next == 0x2F {
                    let end = scanLineEnd(units, from: i + 2, limit: limit)
                    attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                    i = end
                    continue
                }
                if next == 0x2A {
                    let end = scanBlockComment(units, from: i + 2, limit: limit, nested: isSwift || isRust)
                    attributed.addAttribute(.foregroundColor, value: palette.comment, range: NSRange(location: i, length: end - i))
                    i = end
                    continue
                }
            }

            // Annotations & decorators (`@MainActor`, `@Override`, `@dataclass`).
            if c == 0x40, i + 1 < limit, isASCIIIdentStart(units[i + 1]) {
                let end = scanIdentifier(units, from: i + 1, limit: limit)
                attributed.addAttribute(.foregroundColor, value: palette.annotation, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Triple-quoted strings (`"""..."""` or Python `'''...'''`).
            if (c == 0x22 || (isPython && c == 0x27)),
               i + 2 < limit, units[i + 1] == c, units[i + 2] == c {
                let end = scanTripleQuoted(units, from: i + 3, quote: c, limit: limit)
                attributed.addAttribute(.foregroundColor, value: palette.string, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Double-quoted strings.
            if c == 0x22 {
                let end = scanQuoted(units, from: i, quote: 0x22, limit: limit, allowNewline: false)
                attributed.addAttribute(.foregroundColor, value: palette.string, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Single-quoted strings, char literals, or Rust lifetimes (`'a`, `'static`).
            if c == 0x27 {
                if isRust, i + 1 < limit, isASCIIIdentStart(units[i + 1]) {
                    let identEnd = scanIdentifier(units, from: i + 1, limit: limit)
                    if identEnd >= limit || units[identEnd] != 0x27 {
                        attributed.addAttribute(.foregroundColor, value: palette.annotation, range: NSRange(location: i, length: identEnd - i))
                        i = identEnd
                        continue
                    }
                }
                let end = scanQuoted(units, from: i, quote: 0x27, limit: limit, allowNewline: false)
                attributed.addAttribute(.foregroundColor, value: palette.string, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Backtick template/raw strings (JS/TS/Go) or escaped identifiers (Swift).
            if c == 0x60 {
                let end = scanQuoted(units, from: i, quote: 0x60, limit: limit, allowNewline: !isSwift)
                let color = isSwift ? palette.backtickIdent : palette.string
                attributed.addAttribute(.foregroundColor, value: color, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Numbers.
            if isASCIIDigit(c), (i == 0 || !isASCIIIdentContinue(units[i - 1])) {
                let end = scanNumber(units, from: i, limit: limit)
                attributed.addAttribute(.foregroundColor, value: palette.number, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }

            // Identifiers: keywords, built-ins, Rust macros (`println!`), PascalCase types, and ALL_CAPS constants.
            if isASCIIIdentStart(c) {
                // Python prefixed strings (`f"..."`, `r'...'`, `b"""..."""`).
                if isPython, i + 1 < limit, (units[i + 1] == 0x22 || units[i + 1] == 0x27),
                   (c == 0x66 || c == 0x46 || c == 0x72 || c == 0x52 || c == 0x62 || c == 0x42 || c == 0x75 || c == 0x55) {
                    let q = units[i + 1]
                    let end: Int
                    if i + 3 < limit, units[i + 2] == q, units[i + 3] == q {
                        end = scanTripleQuoted(units, from: i + 4, quote: q, limit: limit)
                    } else {
                        end = scanQuoted(units, from: i + 1, quote: q, limit: limit, allowNewline: false)
                    }
                    attributed.addAttribute(.foregroundColor, value: palette.string, range: NSRange(location: i, length: end - i))
                    i = end
                    continue
                }

                let end = scanIdentifier(units, from: i, limit: limit)
                let len = end - i

                // Rust macro invocation like `println!` or `vec!`.
                if isRust, end < limit, units[end] == 0x21 {
                    attributed.addAttribute(.foregroundColor, value: palette.annotation, range: NSRange(location: i, length: len + 1))
                    i = end + 1
                    continue
                }

                if len >= 2 && len <= 32 {
                    let word = String(decoding: units[i..<end], as: UTF16.self)
                    let range = NSRange(location: i, length: len)
                    if keywords.contains(word) {
                        attributed.addAttributes([.foregroundColor: palette.keyword, .font: mediumFont], range: range)
                    } else if builtins.contains(word) || isPascalCaseType(units, start: i, end: end) || isConstantName(units, start: i, end: end) {
                        attributed.addAttribute(.foregroundColor, value: palette.type, range: range)
                    }
                }
                i = end
                continue
            }

            i += 1
        }
    }

    // MARK: - UTF-16 Lexical Primitive Scanners

    private nonisolated static func scanLineEnd(_ units: ContiguousArray<UInt16>, from start: Int, limit: Int) -> Int {
        var i = start
        while i < limit, units[i] != 0x0A, units[i] != 0x0D {
            i += 1
        }
        return i
    }

    private nonisolated static func scanBlockComment(
        _ units: ContiguousArray<UInt16>,
        from start: Int,
        limit: Int,
        nested: Bool
    ) -> Int {
        var i = start
        var depth = 1
        while i < limit {
            if nested, units[i] == 0x2F, i + 1 < limit, units[i + 1] == 0x2A {
                depth += 1
                i += 2
                continue
            }
            if units[i] == 0x2A, i + 1 < limit, units[i + 1] == 0x2F {
                depth -= 1
                i += 2
                if depth <= 0 {
                    return i
                }
                continue
            }
            i += 1
        }
        return limit
    }

    private nonisolated static func scanQuoted(
        _ units: ContiguousArray<UInt16>,
        from start: Int,
        quote: UInt16,
        limit: Int,
        allowNewline: Bool
    ) -> Int {
        var i = start + 1
        while i < limit {
            let c = units[i]
            if c == 0x5C { // '\'
                i += 2
                continue
            }
            if c == quote {
                return i + 1
            }
            if !allowNewline && (c == 0x0A || c == 0x0D) {
                return i
            }
            i += 1
        }
        return limit
    }

    private nonisolated static func scanTripleQuoted(
        _ units: ContiguousArray<UInt16>,
        from start: Int,
        quote: UInt16,
        limit: Int
    ) -> Int {
        var i = start
        while i < limit {
            if units[i] == 0x5C {
                i += 2
                continue
            }
            if i + 2 < limit, units[i] == quote, units[i + 1] == quote, units[i + 2] == quote {
                return i + 3
            }
            i += 1
        }
        return limit
    }

    private nonisolated static func scanSQLString(_ units: ContiguousArray<UInt16>, from start: Int, limit: Int) -> Int {
        var i = start + 1
        while i < limit {
            let c = units[i]
            if c == 0x5C {
                i += 2
                continue
            }
            if c == 0x27 {
                // SQL escapes embedded single quotes by doubling them (`''`).
                if i + 1 < limit, units[i + 1] == 0x27 {
                    i += 2
                    continue
                }
                return i + 1
            }
            i += 1
        }
        return limit
    }

    private nonisolated static func scanNumber(_ units: ContiguousArray<UInt16>, from start: Int, limit: Int) -> Int {
        var i = start
        if i + 1 < limit, units[i] == 0x30 {
            let next = units[i + 1]
            if next == 0x78 || next == 0x58 || next == 0x62 || next == 0x42 || next == 0x6F || next == 0x4F {
                i += 2
                while i < limit, (isASCIIHexDigit(units[i]) || units[i] == 0x5F) {
                    i += 1
                }
                return i
            }
        }
        while i < limit, (isASCIIDigit(units[i]) || units[i] == 0x5F) {
            i += 1
        }
        if i + 1 < limit, units[i] == 0x2E, isASCIIDigit(units[i + 1]) {
            i += 1
            while i < limit, (isASCIIDigit(units[i]) || units[i] == 0x5F) {
                i += 1
            }
        }
        if i < limit, (units[i] == 0x65 || units[i] == 0x45) {
            var exp = i + 1
            if exp < limit, (units[exp] == 0x2B || units[exp] == 0x2D) {
                exp += 1
            }
            if exp < limit, isASCIIDigit(units[exp]) {
                i = exp + 1
                while i < limit, (isASCIIDigit(units[i]) || units[i] == 0x5F) {
                    i += 1
                }
            }
        }
        // Optional numeric type suffix (e.g. `42u64`, `3.14f`, `100L`, `10n`).
        while i < limit, isASCIIAlpha(units[i]) || isASCIIDigit(units[i]) {
            i += 1
        }
        return i
    }

    private nonisolated static func scanIdentifier(_ units: ContiguousArray<UInt16>, from start: Int, limit: Int) -> Int {
        var i = start + 1
        while i < limit, isASCIIIdentContinue(units[i]) {
            i += 1
        }
        return i
    }

    private nonisolated static func isTableDividerUTF16(_ units: ContiguousArray<UInt16>, start: Int, end: Int) -> Bool {
        var dashCount = 0
        var hasPipe = false
        for idx in start..<end {
            switch units[idx] {
            case 0x2D: dashCount += 1 // '-'
            case 0x7C: hasPipe = true // '|'
            case 0x3A, 0x20, 0x09: continue // ':', ' ', '\t'
            default: return false
            }
        }
        return hasPipe && dashCount >= 2
    }

    private nonisolated static func isPascalCaseType(_ units: ContiguousArray<UInt16>, start: Int, end: Int) -> Bool {
        let len = end - start
        guard len >= 2, units[start] >= 0x41 && units[start] <= 0x5A else { return false }
        for idx in (start + 1)..<end {
            let c = units[idx]
            if c >= 0x61 && c <= 0x7A {
                return true
            }
        }
        return false
    }

    private nonisolated static func isConstantName(_ units: ContiguousArray<UInt16>, start: Int, end: Int) -> Bool {
        let len = end - start
        guard len >= 3 else { return false }
        var hasUpper = false
        var hasUnderscore = false
        for idx in start..<end {
            let c = units[idx]
            if c >= 0x41 && c <= 0x5A {
                hasUpper = true
            } else if c == 0x5F {
                hasUnderscore = true
            } else if c >= 0x30 && c <= 0x39 {
                continue
            } else {
                return false
            }
        }
        return hasUpper && hasUnderscore
    }

    private nonisolated static func isASCIIWhitespace(_ u: UInt16) -> Bool {
        u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D
    }

    private nonisolated static func isASCIIDigit(_ u: UInt16) -> Bool {
        u >= 0x30 && u <= 0x39
    }

    private nonisolated static func isASCIIHexDigit(_ u: UInt16) -> Bool {
        (u >= 0x30 && u <= 0x39) || (u >= 0x41 && u <= 0x46) || (u >= 0x61 && u <= 0x66)
    }

    private nonisolated static func isASCIIAlpha(_ u: UInt16) -> Bool {
        (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A)
    }

    private nonisolated static func isASCIIIdentStart(_ u: UInt16) -> Bool {
        isASCIIAlpha(u) || u == 0x5F || u == 0x24
    }

    private nonisolated static func isASCIIIdentContinue(_ u: UInt16) -> Bool {
        isASCIIAlpha(u) || isASCIIDigit(u) || u == 0x5F || u == 0x24
    }

    private nonisolated static func isXMLNameChar(_ u: UInt16) -> Bool {
        isASCIIAlpha(u) || isASCIIDigit(u) || u == 0x5F || u == 0x2D || u == 0x3A || u == 0x2E
    }

    private nonisolated static func isShellWordChar(_ u: UInt16) -> Bool {
        isASCIIAlpha(u) || isASCIIDigit(u) || u == 0x5F || u == 0x2D || u == 0x2E || u == 0x2F || u == 0x7E
    }

    // MARK: - Keyword & Built-in Tables

    private nonisolated static let sqlKeywords: Set<String> = [
        "SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "FULL", "CROSS",
        "ON", "AS", "AND", "OR", "NOT", "IN", "IS", "NULL", "TRUE", "FALSE", "LIKE", "ILIKE",
        "RLIKE", "REGEXP", "BETWEEN", "EXISTS", "CASE", "WHEN", "THEN", "ELSE", "END",
        "GROUP", "BY", "ORDER", "ASC", "DESC", "HAVING", "LIMIT", "OFFSET", "FETCH", "FIRST",
        "UNION", "ALL", "DISTINCT", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE",
        "CREATE", "ALTER", "DROP", "TABLE", "VIEW", "INDEX", "DATABASE", "SCHEMA", "TEMP",
        "TEMPORARY", "WITH", "RECURSIVE", "OVER", "PARTITION", "ROWS", "RANGE", "UNBOUNDED",
        "PRECEDING", "FOLLOWING", "CURRENT", "ROW", "PRIMARY", "KEY", "FOREIGN", "REFERENCES",
        "UNIQUE", "DEFAULT", "CONSTRAINT", "CHECK", "IF", "REPLACE", "TRUNCATE", "EXPLAIN",
        "ANALYZE", "DESCRIBE", "SHOW", "USE", "BEGIN", "COMMIT", "ROLLBACK", "TRANSACTION",
        "GRANT", "REVOKE", "COMMENT", "ENGINE", "AUTO_INCREMENT", "CASCADE", "RESTRICT", "USING"
    ]

    private nonisolated static let sqlTypesAndBuiltins: Set<String> = [
        "INT", "INTEGER", "BIGINT", "SMALLINT", "TINYINT", "MEDIUMINT", "VARCHAR", "NVARCHAR",
        "CHAR", "TEXT", "MEDIUMTEXT", "LONGTEXT", "STRING", "BOOLEAN", "BOOL", "DECIMAL",
        "NUMERIC", "FLOAT", "DOUBLE", "REAL", "DATE", "TIME", "DATETIME", "TIMESTAMP", "JSON",
        "JSONB", "UUID", "BLOB", "BINARY", "VARBINARY", "ARRAY", "MAP", "STRUCT",
        "COUNT", "SUM", "AVG", "MIN", "MAX", "COALESCE", "IFNULL", "NVL", "NULLIF", "CONCAT",
        "CONCAT_WS", "SUBSTR", "SUBSTRING", "TRIM", "LOWER", "UPPER", "LENGTH", "CAST", "CONVERT",
        "NOW", "CURRENT_TIMESTAMP", "CURRENT_DATE", "DATE_FORMAT", "FROM_UNIXTIME", "UNIX_TIMESTAMP",
        "ROW_NUMBER", "RANK", "DENSE_RANK", "LAG", "LEAD", "FIRST_VALUE", "LAST_VALUE", "ROUND"
    ]

    private nonisolated static let shellKeywords: Set<String> = [
        "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until",
        "case", "esac", "function", "select", "export", "local", "readonly", "declare",
        "typeset", "unset", "return", "exit", "break", "continue", "source", "eval",
        "exec", "sudo", "env", "set", "shift", "trap"
    ]

    private nonisolated static let swiftKeywords: Set<String> = [
        "import", "struct", "class", "enum", "protocol", "extension", "actor", "func", "init",
        "deinit", "let", "var", "typealias", "associatedtype", "public", "private", "fileprivate",
        "internal", "open", "static", "final", "override", "mutating", "nonmutating", "lazy",
        "weak", "unowned", "inout", "some", "any", "async", "await", "throws", "rethrows",
        "throw", "try", "catch", "do", "if", "else", "guard", "switch", "case", "default",
        "where", "for", "in", "while", "repeat", "break", "continue", "return", "defer",
        "fallthrough", "as", "is", "nonisolated", "isolated", "convenience", "required",
        "indirect", "prefix", "postfix", "infix", "operator", "precedencegroup", "get", "set",
        "willSet", "didSet", "consuming", "borrowing"
    ]

    private nonisolated static let javaKeywords: Set<String> = [
        "package", "import", "public", "private", "protected", "class", "interface", "enum",
        "record", "extends", "implements", "abstract", "final", "static", "synchronized",
        "volatile", "transient", "native", "strictfp", "sealed", "permits", "void", "return",
        "if", "else", "switch", "case", "default", "for", "while", "do", "break", "continue",
        "try", "catch", "finally", "throw", "throws", "new", "instanceof", "assert", "yield",
        "var", "val", "fun", "object", "companion", "data", "override", "const", "struct",
        "namespace", "template", "typename", "using", "auto", "virtual", "constexpr", "noexcept"
    ]

    private nonisolated static let jsKeywords: Set<String> = [
        "import", "export", "from", "default", "const", "let", "var", "function", "class",
        "extends", "new", "return", "if", "else", "switch", "case", "break", "continue",
        "for", "of", "in", "while", "do", "try", "catch", "finally", "throw", "async", "await",
        "yield", "typeof", "instanceof", "delete", "void", "static", "get", "set", "with", "debugger"
    ]

    private nonisolated static let tsKeywords: Set<String> = jsKeywords.union([
        "interface", "type", "enum", "namespace", "implements", "public", "private", "protected",
        "readonly", "abstract", "override", "declare", "as", "is", "keyof", "infer", "satisfies",
        "module", "asserts"
    ])

    private nonisolated static let pythonKeywords: Set<String> = [
        "import", "from", "as", "def", "class", "return", "yield", "lambda", "if", "elif", "else",
        "for", "in", "while", "break", "continue", "pass", "try", "except", "finally", "raise",
        "with", "assert", "del", "global", "nonlocal", "and", "or", "not", "is", "async", "await",
        "match", "case"
    ]

    private nonisolated static let goKeywords: Set<String> = [
        "package", "import", "func", "type", "struct", "interface", "map", "chan", "var", "const",
        "if", "else", "switch", "case", "default", "for", "range", "break", "continue", "return",
        "go", "defer", "select", "fallthrough", "goto"
    ]

    private nonisolated static let rustKeywords: Set<String> = [
        "use", "mod", "pub", "crate", "super", "fn", "struct", "enum", "trait", "impl", "type",
        "let", "mut", "const", "static", "ref", "move", "async", "await", "unsafe", "extern",
        "where", "if", "else", "match", "for", "in", "while", "loop", "break", "continue",
        "return", "as", "dyn", "box"
    ]

    private nonisolated static let genericKeywords: Set<String> = swiftKeywords
        .union(javaKeywords)
        .union(tsKeywords)
        .union(pythonKeywords)
        .union(goKeywords)
        .union(rustKeywords)

    private nonisolated static func keywordSet(for language: CodeLanguage) -> Set<String> {
        switch language {
        case .swift: return swiftKeywords
        case .java: return javaKeywords
        case .javascript: return jsKeywords
        case .typescript: return tsKeywords
        case .python: return pythonKeywords
        case .go: return goKeywords
        case .rust: return rustKeywords
        default: return genericKeywords
        }
    }

    private nonisolated static func builtinTypeSet(for language: CodeLanguage) -> Set<String> {
        switch language {
        case .swift:
            return ["true", "false", "nil", "self", "Self", "super", "String", "Int", "Int64", "UInt", "Double", "Float", "CGFloat", "Bool", "Data", "Date", "URL", "Void", "Never", "Error", "Result", "Optional", "Array", "Dictionary", "Set"]
        case .java:
            return ["true", "false", "null", "this", "super", "int", "long", "short", "byte", "char", "float", "double", "boolean", "String", "Object", "Integer", "Long", "Boolean", "List", "Map", "Set", "Optional"]
        case .javascript, .typescript:
            return ["true", "false", "null", "undefined", "this", "super", "NaN", "Infinity", "string", "number", "boolean", "symbol", "bigint", "object", "any", "unknown", "never", "Promise", "Array", "Record", "Map", "Set", "Date", "Error", "RegExp", "console", "window", "document", "process"]
        case .python:
            return ["True", "False", "None", "self", "cls", "int", "float", "str", "bool", "bytes", "list", "dict", "set", "tuple", "object", "Exception", "print", "len", "range", "enumerate", "isinstance"]
        case .go:
            return ["true", "false", "nil", "iota", "string", "bool", "int", "int8", "int16", "int32", "int64", "uint", "uint8", "uint16", "uint32", "uint64", "uintptr", "float32", "float64", "byte", "rune", "error", "any", "make", "new", "len", "cap", "append", "copy", "delete", "panic", "recover"]
        case .rust:
            return ["true", "false", "self", "Self", "i8", "i16", "i32", "i64", "i128", "isize", "u8", "u16", "u32", "u64", "u128", "usize", "f32", "f64", "bool", "char", "str", "String", "Vec", "Option", "Result", "Some", "None", "Ok", "Err", "Box", "Rc", "Arc"]
        default:
            return ["true", "false", "True", "False", "nil", "null", "None", "undefined", "self", "Self", "this", "super", "String", "Int", "Bool", "Double", "Float", "Void", "Error"]
        }
    }

    // MARK: - Markdown Rich Text Renderer

    private nonisolated static func buildMarkdownAttributedString(
        _ text: String,
        isDark: Bool,
        fontSize: CGFloat
    ) -> NSAttributedString {
        let unified = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let palette = RenderPalette.forMode(isDark: isDark)
        let lines = unified.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        let result = NSMutableAttributedString()
        var inCodeFence = false
        var fenceLanguage: String?
        var fenceLines: [String] = []
        var consecutiveBlankLines = 0

        func appendNewlineIfNeeded() {
            if result.length > 0 {
                result.append(NSAttributedString(string: "\n"))
            }
        }

        func flushCodeFence() {
            let codeText = fenceLines.joined(separator: "\n")
            fenceLines.removeAll(keepingCapacity: true)
            let codeSize = max(10, fontSize - 1)
            let highlighted = NSMutableAttributedString(
                attributedString: buildCodeAttributedString(
                    codeText,
                    language: resolveCodeLanguage(hint: fenceLanguage, text: codeText),
                    isDark: isDark,
                    fontSize: codeSize
                )
            )
            let blockParagraph = NSMutableParagraphStyle()
            blockParagraph.lineSpacing = 2.5
            blockParagraph.firstLineHeadIndent = 10
            blockParagraph.headIndent = 10
            blockParagraph.paragraphSpacingBefore = 3
            blockParagraph.paragraphSpacing = 4
            let fullRange = NSRange(location: 0, length: highlighted.length)
            highlighted.addAttributes(
                [
                    .paragraphStyle: blockParagraph,
                    .backgroundColor: palette.codeBlockBackground
                ],
                range: fullRange
            )
            appendNewlineIfNeeded()
            result.append(highlighted)
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            // Handle fenced code blocks (```lang or ~~~lang).
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                if inCodeFence {
                    flushCodeFence()
                    inCodeFence = false
                    fenceLanguage = nil
                } else {
                    inCodeFence = true
                    let marker = trimmed.hasPrefix("```") ? "```" : "~~~"
                    let langPart = String(trimmed.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                    fenceLanguage = langPart.isEmpty ? nil : langPart
                }
                consecutiveBlankLines = 0
                continue
            }

            if inCodeFence {
                fenceLines.append(rawLine)
                continue
            }

            // Collapse multiple consecutive blank lines to maintain clean rhythm.
            if trimmed.isEmpty {
                consecutiveBlankLines += 1
                if consecutiveBlankLines == 1, result.length > 0 {
                    result.append(NSAttributedString(string: "\n"))
                }
                continue
            }
            consecutiveBlankLines = 0

            // Horizontal rules (`---`, `***`, `___`).
            if isMarkdownHorizontalRule(trimmed) {
                appendNewlineIfNeeded()
                let ruleParagraph = NSMutableParagraphStyle()
                ruleParagraph.paragraphSpacingBefore = 4
                ruleParagraph.paragraphSpacing = 4
                result.append(NSAttributedString(
                    string: "──────────────",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: max(9, fontSize - 2), weight: .regular),
                        .foregroundColor: palette.rule,
                        .paragraphStyle: ruleParagraph
                    ]
                ))
                continue
            }

            // Headings (`#` through `######`).
            if let heading = parseMarkdownHeading(trimmed) {
                appendNewlineIfNeeded()
                let scale: CGFloat
                let weight: NSFont.Weight
                let spacingBefore: CGFloat
                switch heading.level {
                case 1:
                    scale = 1.28; weight = .bold; spacingBefore = 4
                case 2:
                    scale = 1.16; weight = .bold; spacingBefore = 3
                case 3:
                    scale = 1.07; weight = .semibold; spacingBefore = 2
                default:
                    scale = 1.00; weight = .semibold; spacingBefore = 1
                }
                let headingSize = min(max(fontSize * scale, fontSize), fontSize * 1.32)
                let headingFont = NSFont.systemFont(ofSize: headingSize, weight: weight)
                let para = NSMutableParagraphStyle()
                para.lineSpacing = 2.5
                para.paragraphSpacingBefore = result.length > 0 ? spacingBefore : 0
                para.paragraphSpacing = 3
                para.lineBreakMode = .byWordWrapping

                let styled = parseMarkdownInline(
                    heading.content,
                    baseFont: headingFont,
                    baseColor: palette.body,
                    baseSize: headingSize,
                    palette: palette,
                    paragraphStyle: para,
                    depth: 0
                )
                result.append(styled)
                continue
            }

            // Blockquote lines (`> ...`).
            if trimmed.hasPrefix(">") {
                appendNewlineIfNeeded()
                var content = String(trimmed.dropFirst())
                if content.hasPrefix(" ") { content.removeFirst() }
                let para = NSMutableParagraphStyle()
                para.lineSpacing = 3
                para.firstLineHeadIndent = 4
                para.headIndent = 16
                para.paragraphSpacing = 3
                para.lineBreakMode = .byWordWrapping

                result.append(NSAttributedString(
                    string: "▎ ",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                        .foregroundColor: palette.quoteBar,
                        .paragraphStyle: para
                    ]
                ))
                let styled = parseMarkdownInline(
                    content,
                    baseFont: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                    baseColor: palette.secondary,
                    baseSize: fontSize,
                    palette: palette,
                    paragraphStyle: para,
                    depth: 0
                )
                result.append(styled)
                continue
            }

            // Task list items (`- [x] ...`, `- [ ] ...`).
            if let task = parseMarkdownTaskList(rawLine) {
                appendNewlineIfNeeded()
                let indent = CGFloat(min(task.indentLevel, 4)) * 14
                let para = NSMutableParagraphStyle()
                para.lineSpacing = 3
                para.firstLineHeadIndent = indent
                para.headIndent = indent + 16
                para.paragraphSpacing = 2.5
                para.lineBreakMode = .byWordWrapping

                let marker = task.isChecked ? "☑ " : "☐ "
                let markerColor = task.isChecked ? palette.checkDone : palette.muted
                result.append(NSAttributedString(
                    string: marker,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
                        .foregroundColor: markerColor,
                        .paragraphStyle: para
                    ]
                ))
                let contentColor = task.isChecked ? palette.secondary : palette.body
                let styled = parseMarkdownInline(
                    task.content,
                    baseFont: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                    baseColor: contentColor,
                    baseSize: fontSize,
                    palette: palette,
                    paragraphStyle: para,
                    depth: 0
                )
                result.append(styled)
                continue
            }

            // Unordered list items (`- `, `* `, `+ `).
            if let bullet = parseMarkdownUnorderedList(rawLine) {
                appendNewlineIfNeeded()
                let indent = CGFloat(min(bullet.indentLevel, 4)) * 14
                let para = NSMutableParagraphStyle()
                para.lineSpacing = 3
                para.firstLineHeadIndent = indent
                para.headIndent = indent + 13
                para.paragraphSpacing = 2.5
                para.lineBreakMode = .byWordWrapping

                result.append(NSAttributedString(
                    string: "• ",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                        .foregroundColor: palette.bullet,
                        .paragraphStyle: para
                    ]
                ))
                let styled = parseMarkdownInline(
                    bullet.content,
                    baseFont: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                    baseColor: palette.body,
                    baseSize: fontSize,
                    palette: palette,
                    paragraphStyle: para,
                    depth: 0
                )
                result.append(styled)
                continue
            }

            // Ordered list items (`1. `, `2. `).
            if let ordered = parseMarkdownOrderedList(rawLine) {
                appendNewlineIfNeeded()
                let indent = CGFloat(min(ordered.indentLevel, 4)) * 14
                let para = NSMutableParagraphStyle()
                para.lineSpacing = 3
                para.firstLineHeadIndent = indent
                para.headIndent = indent + 18
                para.paragraphSpacing = 2.5
                para.lineBreakMode = .byWordWrapping

                result.append(NSAttributedString(
                    string: "\(ordered.number). ",
                    attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium),
                        .foregroundColor: palette.secondary,
                        .paragraphStyle: para
                    ]
                ))
                let styled = parseMarkdownInline(
                    ordered.content,
                    baseFont: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                    baseColor: palette.body,
                    baseSize: fontSize,
                    palette: palette,
                    paragraphStyle: para,
                    depth: 0
                )
                result.append(styled)
                continue
            }

            // Regular prose line.
            appendNewlineIfNeeded()
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 3
            para.paragraphSpacing = 3
            para.lineBreakMode = .byWordWrapping
            let styled = parseMarkdownInline(
                trimmed,
                baseFont: NSFont.systemFont(ofSize: fontSize, weight: .regular),
                baseColor: palette.body,
                baseSize: fontSize,
                palette: palette,
                paragraphStyle: para,
                depth: 0
            )
            result.append(styled)
        }

        // Flush an unclosed trailing code fence gracefully.
        if inCodeFence, !fenceLines.isEmpty {
            flushCodeFence()
        }

        trimBoundaryNewlines(in: result)
        return result
    }

    private nonisolated static func parseMarkdownInline(
        _ text: String,
        baseFont: NSFont,
        baseColor: NSColor,
        baseSize: CGFloat,
        palette: RenderPalette,
        paragraphStyle: NSParagraphStyle,
        depth: Int
    ) -> NSMutableAttributedString {
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: baseColor,
            .paragraphStyle: paragraphStyle
        ]
        guard !text.isEmpty, depth < 4 else {
            return NSMutableAttributedString(string: text, attributes: baseAttrs)
        }

        let chars = Array(text)
        let count = chars.count
        let output = NSMutableAttributedString()
        var plainBuffer = ""
        plainBuffer.reserveCapacity(count)

        func flushPlain() {
            guard !plainBuffer.isEmpty else { return }
            output.append(NSAttributedString(string: plainBuffer, attributes: baseAttrs))
            plainBuffer.removeAll(keepingCapacity: true)
        }

        var i = 0
        while i < count {
            let ch = chars[i]

            // Backslash escape for Markdown punctuation.
            if ch == "\\", i + 1 < count, isMarkdownEscapable(chars[i + 1]) {
                plainBuffer.append(chars[i + 1])
                i += 2
                continue
            }

            // Inline code (`code` or ``code``).
            if ch == "`" {
                var tickCount = 1
                while i + tickCount < count, chars[i + tickCount] == "`" {
                    tickCount += 1
                }
                if let closeIdx = findClosingTicks(chars, from: i + tickCount, tickCount: tickCount) {
                    flushPlain()
                    let codeContent = String(chars[(i + tickCount)..<closeIdx])
                        .trimmingCharacters(in: tickCount > 1 ? .whitespaces : CharacterSet())
                    let monoFont = NSFont.monospacedSystemFont(ofSize: max(9.5, baseSize - 0.8), weight: .regular)
                    output.append(NSAttributedString(
                        string: codeContent,
                        attributes: [
                            .font: monoFont,
                            .foregroundColor: palette.inlineCodeText,
                            .backgroundColor: palette.inlineCodeBackground,
                            .paragraphStyle: paragraphStyle
                        ]
                    ))
                    i = closeIdx + tickCount
                    continue
                }
            }

            // Image `![alt](url)` -> render clean alt text without syntax brackets.
            if ch == "!", i + 1 < count, chars[i + 1] == "[",
               let parsed = parseMarkdownBracketLink(chars, openBracketIndex: i + 1) {
                flushPlain()
                let label = parsed.label.isEmpty ? "Image" : parsed.label
                output.append(NSAttributedString(
                    string: label,
                    attributes: [
                        .font: baseFont,
                        .foregroundColor: palette.secondary,
                        .paragraphStyle: paragraphStyle
                    ]
                ))
                i = parsed.nextIndex
                continue
            }

            // Hyperlink `[text](url)` -> theme blue without raw brackets or URL noise.
            if ch == "[", let parsed = parseMarkdownBracketLink(chars, openBracketIndex: i) {
                flushPlain()
                let displayLabel = parsed.label.isEmpty ? parsed.urlString : parsed.label
                let linkSpan = parseMarkdownInline(
                    displayLabel,
                    baseFont: baseFont,
                    baseColor: palette.link,
                    baseSize: baseSize,
                    palette: palette,
                    paragraphStyle: paragraphStyle,
                    depth: depth + 1
                )
                let spanRange = NSRange(location: 0, length: linkSpan.length)
                linkSpan.addAttribute(.foregroundColor, value: palette.link, range: spanRange)
                if let url = URL(string: parsed.urlString),
                   let scheme = url.scheme?.lowercased(),
                   (scheme == "http" || scheme == "https" || scheme == "mailto") {
                    linkSpan.addAttribute(.link, value: url, range: spanRange)
                }
                output.append(linkSpan)
                i = parsed.nextIndex
                continue
            }

            // Strikethrough `~~text~~`.
            if ch == "~", i + 1 < count, chars[i + 1] == "~",
               let closeIdx = findClosingDoubleDelimiter(chars, from: i + 2, delimiter: "~") {
                flushPlain()
                let inner = String(chars[(i + 2)..<closeIdx])
                let innerAttr = parseMarkdownInline(
                    inner,
                    baseFont: baseFont,
                    baseColor: palette.secondary,
                    baseSize: baseSize,
                    palette: palette,
                    paragraphStyle: paragraphStyle,
                    depth: depth + 1
                )
                innerAttr.addAttribute(
                    .strikethroughStyle,
                    value: NSUnderlineStyle.single.rawValue,
                    range: NSRange(location: 0, length: innerAttr.length)
                )
                output.append(innerAttr)
                i = closeIdx + 2
                continue
            }

            // Bold + italic `***text***` or `___text___`.
            if (ch == "*" || ch == "_"),
               i + 2 < count, chars[i + 1] == ch, chars[i + 2] == ch,
               (ch == "*" || isValidUnderscoreBoundary(chars, index: i, isOpening: true)),
               let closeIdx = findClosingTripleDelimiter(chars, from: i + 3, delimiter: ch) {
                flushPlain()
                let inner = String(chars[(i + 3)..<closeIdx])
                let boldItalicFont = deriveFont(from: baseFont, size: baseSize, bold: true, italic: true)
                output.append(parseMarkdownInline(
                    inner,
                    baseFont: boldItalicFont,
                    baseColor: baseColor,
                    baseSize: baseSize,
                    palette: palette,
                    paragraphStyle: paragraphStyle,
                    depth: depth + 1
                ))
                i = closeIdx + 3
                continue
            }

            // Bold `**text**` or `__text__`.
            if (ch == "*" || ch == "_"),
               i + 1 < count, chars[i + 1] == ch,
               (ch == "*" || isValidUnderscoreBoundary(chars, index: i, isOpening: true)),
               let closeIdx = findClosingDoubleDelimiter(chars, from: i + 2, delimiter: ch) {
                flushPlain()
                let inner = String(chars[(i + 2)..<closeIdx])
                let boldFont = deriveFont(from: baseFont, size: baseSize, bold: true, italic: false)
                output.append(parseMarkdownInline(
                    inner,
                    baseFont: boldFont,
                    baseColor: baseColor,
                    baseSize: baseSize,
                    palette: palette,
                    paragraphStyle: paragraphStyle,
                    depth: depth + 1
                ))
                i = closeIdx + 2
                continue
            }

            // Italic `*text*` or `_text_` (guarded against intraword `snake_case`).
            if (ch == "*" || ch == "_"),
               i + 1 < count, !chars[i + 1].isWhitespace, chars[i + 1] != ch,
               (ch == "*" || isValidUnderscoreBoundary(chars, index: i, isOpening: true)),
               let closeIdx = findClosingSingleDelimiter(chars, from: i + 1, delimiter: ch) {
                flushPlain()
                let inner = String(chars[(i + 1)..<closeIdx])
                let italicFont = deriveFont(from: baseFont, size: baseSize, bold: false, italic: true)
                output.append(parseMarkdownInline(
                    inner,
                    baseFont: italicFont,
                    baseColor: baseColor,
                    baseSize: baseSize,
                    palette: palette,
                    paragraphStyle: paragraphStyle,
                    depth: depth + 1
                ))
                i = closeIdx + 1
                continue
            }

            plainBuffer.append(ch)
            i += 1
        }

        flushPlain()
        return output
    }

    private nonisolated static func parseMarkdownHeading(_ trimmed: String) -> (level: Int, content: String)? {
        var hashes = 0
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx] == "#", hashes < 6 {
            hashes += 1
            idx = trimmed.index(after: idx)
        }
        guard hashes > 0, idx < trimmed.endIndex, trimmed[idx] == " " else {
            return nil
        }
        var content = String(trimmed[idx...]).trimmingCharacters(in: .whitespaces)
        // Strip optional closing ATX hashes (`## Title ##`).
        while content.hasSuffix("#") {
            let withoutHash = content.dropLast()
            if withoutHash.isEmpty || withoutHash.last == " " || withoutHash.last == "#" {
                content = String(withoutHash).trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }
        return content.isEmpty ? nil : (hashes, content)
    }

    private nonisolated static func parseMarkdownTaskList(_ rawLine: String) -> (indentLevel: Int, isChecked: Bool, content: String)? {
        let (indent, rest) = stripLeadingIndent(rawLine)
        let chars = Array(rest)
        guard chars.count >= 6,
              (chars[0] == "-" || chars[0] == "*" || chars[0] == "+"),
              chars[1] == " ",
              chars[2] == "[",
              (chars[3] == " " || chars[3] == "x" || chars[3] == "X"),
              chars[4] == "]",
              chars[5] == " " else {
            return nil
        }
        let isChecked = (chars[3] == "x" || chars[3] == "X")
        let content = String(chars[6...]).trimmingCharacters(in: .whitespaces)
        return (indent / 2, isChecked, content)
    }

    private nonisolated static func parseMarkdownUnorderedList(_ rawLine: String) -> (indentLevel: Int, content: String)? {
        let (indent, rest) = stripLeadingIndent(rawLine)
        guard rest.count >= 2 else { return nil }
        let first = rest[rest.startIndex]
        let secondIdx = rest.index(after: rest.startIndex)
        guard (first == "-" || first == "*" || first == "+"), rest[secondIdx] == " " else {
            return nil
        }
        let content = String(rest[rest.index(after: secondIdx)...]).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return (indent / 2, content)
    }

    private nonisolated static func parseMarkdownOrderedList(_ rawLine: String) -> (indentLevel: Int, number: String, content: String)? {
        let (indent, rest) = stripLeadingIndent(rawLine)
        var idx = rest.startIndex
        while idx < rest.endIndex, rest[idx].isASCII, rest[idx].isNumber {
            idx = rest.index(after: idx)
        }
        guard idx > rest.startIndex, idx < rest.endIndex, rest[idx] == "." else {
            return nil
        }
        let afterDot = rest.index(after: idx)
        guard afterDot < rest.endIndex, rest[afterDot] == " " else {
            return nil
        }
        let number = String(rest[..<idx])
        let content = String(rest[rest.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return (indent / 2, number, content)
    }

    private nonisolated static func isMarkdownHorizontalRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        var marker: Character?
        var count = 0
        for ch in trimmed {
            if ch == " " || ch == "\t" { continue }
            if ch == "-" || ch == "*" || ch == "_" {
                if let existing = marker, existing != ch { return false }
                marker = ch
                count += 1
            } else {
                return false
            }
        }
        return count >= 3
    }

    private nonisolated static func stripLeadingIndent(_ line: String) -> (spaces: Int, remainder: Substring) {
        var spaces = 0
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == " " {
                spaces += 1
            } else if ch == "\t" {
                spaces += 2
            } else {
                break
            }
            idx = line.index(after: idx)
        }
        return (spaces, line[idx...])
    }

    private nonisolated static func isMarkdownEscapable(_ ch: Character) -> Bool {
        switch ch {
        case "\\", "`", "*", "_", "{", "}", "[", "]", "(", ")", "#", "+", "-", ".", "!", "~":
            return true
        default:
            return false
        }
    }

    private nonisolated static func findClosingTicks(_ chars: [Character], from start: Int, tickCount: Int) -> Int? {
        var i = start
        let limit = chars.count
        while i + tickCount <= limit {
            if chars[i] == "`" {
                var run = 1
                while i + run < limit, chars[i + run] == "`" {
                    run += 1
                }
                if run == tickCount {
                    return i
                }
                i += run
                continue
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func parseMarkdownBracketLink(
        _ chars: [Character],
        openBracketIndex: Int
    ) -> (label: String, urlString: String, nextIndex: Int)? {
        let count = chars.count
        var i = openBracketIndex + 1
        var bracketDepth = 1
        while i < count, bracketDepth > 0 {
            if chars[i] == "\\", i + 1 < count {
                i += 2
                continue
            }
            if chars[i] == "[" { bracketDepth += 1 }
            else if chars[i] == "]" { bracketDepth -= 1 }
            if bracketDepth == 0 { break }
            i += 1
        }
        guard bracketDepth == 0, i + 1 < count, chars[i + 1] == "(" else {
            return nil
        }
        let closeBracket = i
        var j = i + 2
        var parenDepth = 1
        while j < count, parenDepth > 0 {
            if chars[j] == "\\", j + 1 < count {
                j += 2
                continue
            }
            if chars[j] == "(" { parenDepth += 1 }
            else if chars[j] == ")" { parenDepth -= 1 }
            if parenDepth == 0 { break }
            j += 1
        }
        guard parenDepth == 0 else { return nil }
        let label = String(chars[(openBracketIndex + 1)..<closeBracket])
        let rawURL = String(chars[(closeBracket + 2)..<j]).trimmingCharacters(in: .whitespaces)
        guard !rawURL.isEmpty else { return nil }
        // Strip optional title attribute (`https://example.com "Title"`).
        let cleanURL = rawURL.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? rawURL
        return (label, cleanURL, j + 1)
    }

    private nonisolated static func findClosingTripleDelimiter(
        _ chars: [Character],
        from start: Int,
        delimiter: Character
    ) -> Int? {
        guard start < chars.count, !chars[start].isWhitespace else { return nil }
        var i = start
        while i + 2 < chars.count {
            if chars[i] == "\\", i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == delimiter, chars[i + 1] == delimiter, chars[i + 2] == delimiter,
               i > start, !chars[i - 1].isWhitespace,
               (delimiter == "*" || isValidUnderscoreBoundary(chars, index: i + 2, isOpening: false)) {
                return i
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func findClosingDoubleDelimiter(
        _ chars: [Character],
        from start: Int,
        delimiter: Character
    ) -> Int? {
        guard start < chars.count, !chars[start].isWhitespace else { return nil }
        var i = start
        while i + 1 < chars.count {
            if chars[i] == "\\", i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == delimiter, chars[i + 1] == delimiter,
               i > start, !chars[i - 1].isWhitespace,
               (delimiter == "*" || isValidUnderscoreBoundary(chars, index: i + 1, isOpening: false)) {
                return i
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func findClosingSingleDelimiter(
        _ chars: [Character],
        from start: Int,
        delimiter: Character
    ) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == delimiter, i > start, !chars[i - 1].isWhitespace,
               (delimiter == "*" || isValidUnderscoreBoundary(chars, index: i, isOpening: false)) {
                return i
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func isValidUnderscoreBoundary(_ chars: [Character], index: Int, isOpening: Bool) -> Bool {
        if isOpening {
            guard index > 0 else { return true }
            let prev = chars[index - 1]
            return !(prev.isLetter || prev.isNumber)
        }
        guard index + 1 < chars.count else { return true }
        let next = chars[index + 1]
        return !(next.isLetter || next.isNumber)
    }

    // MARK: - Pure-Swift Semantic HTML Parser (Zero WebKit)

    private struct HTMLStyleState {
        var boldDepth = 0
        var italicDepth = 0
        var underlineDepth = 0
        var strikethroughDepth = 0
        var codeDepth = 0
        var preDepth = 0
        var blockquoteDepth = 0
        var markDepth = 0
        var supDepth = 0
        var subDepth = 0
        var headingStack: [Int] = []
        var linkStack: [URL?] = []
        var listStack: [ListState] = []
        var inlineOverrides: [(bold: Bool, italic: Bool, underline: Bool, strike: Bool)] = []

        enum ListState {
            case unordered
            case ordered(nextIndex: Int)
        }

        var isBold: Bool { boldDepth > 0 || !headingStack.isEmpty }
        var isItalic: Bool { italicDepth > 0 }
        var isUnderlined: Bool { underlineDepth > 0 }
        var isStrikethrough: Bool { strikethroughDepth > 0 }
        var isMonospace: Bool { codeDepth > 0 || preDepth > 0 }
        var activeHeadingLevel: Int? { headingStack.last }
        var activeLink: URL? { linkStack.reversed().compactMap { $0 }.first }
        var isInLink: Bool { !linkStack.isEmpty }
    }

    private nonisolated static func buildHTMLAttributedString(
        _ data: Data,
        fallbackText: String,
        isDark: Bool,
        fontSize: CGFloat,
        maxOutputCharacters: Int?
    ) -> NSAttributedString {
        guard let rawHTML = decodeHTMLString(data), !rawHTML.isEmpty else {
            return buildPlainTextAttributedString(fallbackText, isDark: isDark, fontSize: fontSize)
        }

        let palette = RenderPalette.forMode(isDark: isDark)
        let boundedHTML = rawHTML.count > Self.maxHTMLScanCharacters
            ? String(rawHTML.prefix(Self.maxHTMLScanCharacters))
            : rawHTML
        let chars = Array(boundedHTML)
        let count = chars.count

        let output = NSMutableAttributedString()
        var state = HTMLStyleState()
        var pendingSpace = false
        var trailingNewlines = 2 // Prevent leading newlines before first visible token.
        var needBlockquotePrefix = false
        var isInTableRowWithCell = false

        func reachedOutputCap() -> Bool {
            if let cap = maxOutputCharacters {
                return output.length >= cap
            }
            return false
        }

        func appendRawNewline() {
            guard output.length > 0, trailingNewlines < 2, !reachedOutputCap() else { return }
            output.append(NSAttributedString(string: "\n"))
            trailingNewlines += 1
            pendingSpace = false
            if state.blockquoteDepth > 0 {
                needBlockquotePrefix = true
            }
        }

        func ensureBlockBreak(blankLine: Bool = false) {
            guard output.length > 0, !reachedOutputCap() else { return }
            if trailingNewlines == 0 {
                appendRawNewline()
            }
            if blankLine && trailingNewlines == 1 {
                appendRawNewline()
            }
        }

        func appendStyledText(_ rawChunk: String) {
            guard !rawChunk.isEmpty, !reachedOutputCap() else { return }
            let decoded = decodeHTMLEntities(rawChunk)
            guard !decoded.isEmpty else { return }

            let textToInsert: String
            if state.preDepth > 0 {
                textToInsert = decoded
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
            } else {
                var normalized = ""
                normalized.reserveCapacity(decoded.count)
                for ch in decoded {
                    if ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "\u{00A0}" {
                        if !normalized.isEmpty {
                            if !normalized.hasSuffix(" ") {
                                normalized.append(" ")
                            }
                        } else if trailingNewlines == 0 {
                            pendingSpace = true
                        }
                    } else {
                        if pendingSpace && trailingNewlines == 0 && normalized.isEmpty {
                            normalized.append(" ")
                        }
                        pendingSpace = false
                        normalized.append(ch)
                    }
                }
                if normalized.hasSuffix(" ") {
                    normalized.removeLast()
                    pendingSpace = true
                }
                textToInsert = normalized
            }

            guard !textToInsert.isEmpty else { return }

            if needBlockquotePrefix {
                needBlockquotePrefix = false
                let qPara = makeHTMLParagraphStyle(state: state)
                output.append(NSAttributedString(
                    string: "▎ ",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                        .foregroundColor: palette.quoteBar,
                        .paragraphStyle: qPara
                    ]
                ))
            }

            let attrs = makeHTMLAttributes(state: state, baseSize: fontSize, palette: palette)
            if let cap = maxOutputCharacters, output.length + textToInsert.count > cap {
                let remaining = max(0, cap - output.length)
                let slice = String(textToInsert.prefix(remaining))
                output.append(NSAttributedString(string: slice, attributes: attrs))
            } else {
                output.append(NSAttributedString(string: textToInsert, attributes: attrs))
            }

            if let last = textToInsert.last, last == "\n" {
                trailingNewlines = textToInsert.hasSuffix("\n\n") ? 2 : 1
            } else {
                trailingNewlines = 0
            }
        }

        // Single-pass HTML tokenizer.
        var i = 0
        var textStart = 0

        while i < count, !reachedOutputCap() {
            if chars[i] != "<" {
                i += 1
                continue
            }

            // Flush accumulated text node before the tag.
            if i > textStart {
                appendStyledText(String(chars[textStart..<i]))
            }

            // HTML comment `<!-- ... -->`.
            if i + 3 < count, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                var end = i + 4
                while end + 2 < count {
                    if chars[end] == "-", chars[end + 1] == "-", chars[end + 2] == ">" {
                        end += 3
                        break
                    }
                    end += 1
                }
                i = end + 2 >= count ? count : end
                textStart = i
                continue
            }

            // Declarations `<!DOCTYPE ...>` or processing instructions `<?xml ...?>`.
            if i + 1 < count, (chars[i + 1] == "!" || chars[i + 1] == "?") {
                var end = i + 2
                while end < count, chars[end] != ">" { end += 1 }
                i = end < count ? end + 1 : count
                textStart = i
                continue
            }

            // Find matching closing '>' while respecting quoted attribute values.
            guard let tagEnd = findHTMLTagEnd(chars, from: i) else {
                // Lone '<' not starting a valid tag: treat literally.
                appendStyledText("<")
                i += 1
                textStart = i
                continue
            }

            let parsedTag = parseHTMLTag(chars, start: i + 1, end: tagEnd)
            i = tagEnd + 1
            textStart = i

            guard !parsedTag.name.isEmpty else { continue }

            // Skip complete non-visual subtrees (`<style>`, `<script>`, `<head>`, etc.).
            if !parsedTag.isClosing, !parsedTag.isSelfClosing, isIgnoredHTMLContainerTag(parsedTag.name) {
                i = skipUntilClosingHTMLTag(chars, from: i, tagName: parsedTag.name)
                textStart = i
                continue
            }

            if isIgnoredHTMLVoidTag(parsedTag.name) {
                continue
            }

            // Apply semantic tag transitions.
            switch parsedTag.name {
            case "br":
                if output.length > 0 {
                    output.append(NSAttributedString(string: "\n"))
                    trailingNewlines = min(trailingNewlines + 1, 2)
                    pendingSpace = false
                    if state.blockquoteDepth > 0 { needBlockquotePrefix = true }
                }

            case "hr":
                ensureBlockBreak()
                let para = NSMutableParagraphStyle()
                para.paragraphSpacingBefore = 4
                para.paragraphSpacing = 4
                output.append(NSAttributedString(
                    string: "──────────────",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: max(9, fontSize - 2), weight: .regular),
                        .foregroundColor: palette.rule,
                        .paragraphStyle: para
                    ]
                ))
                trailingNewlines = 0
                ensureBlockBreak()

            case "b", "strong":
                state.boldDepth = max(0, state.boldDepth + (parsedTag.isClosing ? -1 : 1))

            case "i", "em":
                state.italicDepth = max(0, state.italicDepth + (parsedTag.isClosing ? -1 : 1))

            case "u", "ins":
                state.underlineDepth = max(0, state.underlineDepth + (parsedTag.isClosing ? -1 : 1))

            case "s", "del", "strike":
                state.strikethroughDepth = max(0, state.strikethroughDepth + (parsedTag.isClosing ? -1 : 1))

            case "code", "kbd", "samp", "tt":
                state.codeDepth = max(0, state.codeDepth + (parsedTag.isClosing ? -1 : 1))

            case "pre":
                if parsedTag.isClosing {
                    state.preDepth = max(0, state.preDepth - 1)
                    ensureBlockBreak()
                } else {
                    ensureBlockBreak()
                    state.preDepth += 1
                }

            case "mark":
                state.markDepth = max(0, state.markDepth + (parsedTag.isClosing ? -1 : 1))

            case "sup":
                state.supDepth = max(0, state.supDepth + (parsedTag.isClosing ? -1 : 1))

            case "sub":
                state.subDepth = max(0, state.subDepth + (parsedTag.isClosing ? -1 : 1))

            case "h1", "h2", "h3", "h4", "h5", "h6":
                if parsedTag.isClosing {
                    if !state.headingStack.isEmpty { state.headingStack.removeLast() }
                    ensureBlockBreak()
                } else {
                    ensureBlockBreak(blankLine: output.length > 0)
                    let level = Int(String(parsedTag.name.dropFirst())) ?? 3
                    state.headingStack.append(level)
                }

            case "a":
                if parsedTag.isClosing {
                    if !state.linkStack.isEmpty { state.linkStack.removeLast() }
                } else {
                    let href = extractHTMLAttribute(named: "href", from: parsedTag.rawAttributes)
                    let url: URL?
                    if let href,
                       let parsed = URL(string: decodeHTMLEntities(href).trimmingCharacters(in: .whitespacesAndNewlines)),
                       let scheme = parsed.scheme?.lowercased(),
                       (scheme == "http" || scheme == "https" || scheme == "mailto") {
                        url = parsed
                    } else {
                        url = nil
                    }
                    state.linkStack.append(url)
                }

            case "blockquote":
                if parsedTag.isClosing {
                    state.blockquoteDepth = max(0, state.blockquoteDepth - 1)
                    needBlockquotePrefix = false
                    ensureBlockBreak()
                } else {
                    ensureBlockBreak()
                    state.blockquoteDepth += 1
                    needBlockquotePrefix = true
                }

            case "ul":
                if parsedTag.isClosing {
                    if !state.listStack.isEmpty { state.listStack.removeLast() }
                    ensureBlockBreak()
                } else {
                    ensureBlockBreak()
                    state.listStack.append(.unordered)
                }

            case "ol":
                if parsedTag.isClosing {
                    if !state.listStack.isEmpty { state.listStack.removeLast() }
                    ensureBlockBreak()
                } else {
                    ensureBlockBreak()
                    let startNum = extractHTMLAttribute(named: "start", from: parsedTag.rawAttributes)
                        .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 1
                    state.listStack.append(.ordered(nextIndex: max(1, startNum)))
                }

            case "li":
                if parsedTag.isClosing {
                    ensureBlockBreak()
                } else {
                    ensureBlockBreak()
                    let markerText: String
                    let markerColor: NSColor
                    let markerFont: NSFont
                    if let lastIdx = state.listStack.indices.last {
                        switch state.listStack[lastIdx] {
                        case .unordered:
                            markerText = "• "
                            markerColor = palette.bullet
                            markerFont = NSFont.systemFont(ofSize: fontSize, weight: .bold)
                        case .ordered(let nextIndex):
                            markerText = "\(nextIndex). "
                            markerColor = palette.secondary
                            markerFont = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
                            state.listStack[lastIdx] = .ordered(nextIndex: nextIndex + 1)
                        }
                    } else {
                        markerText = "• "
                        markerColor = palette.bullet
                        markerFont = NSFont.systemFont(ofSize: fontSize, weight: .bold)
                    }
                    let para = makeHTMLParagraphStyle(state: state)
                    output.append(NSAttributedString(
                        string: markerText,
                        attributes: [
                            .font: markerFont,
                            .foregroundColor: markerColor,
                            .paragraphStyle: para
                        ]
                    ))
                    trailingNewlines = 0
                    pendingSpace = false
                }

            case "p":
                ensureBlockBreak(blankLine: parsedTag.isClosing && output.length > 0)

            case "div", "section", "article", "header", "footer", "main", "aside", "nav", "dt", "dd", "figure", "figcaption":
                ensureBlockBreak()

            case "tr":
                if parsedTag.isClosing {
                    ensureBlockBreak()
                    isInTableRowWithCell = false
                } else {
                    ensureBlockBreak()
                    isInTableRowWithCell = false
                }

            case "th":
                if parsedTag.isClosing {
                    state.boldDepth = max(0, state.boldDepth - 1)
                } else {
                    if isInTableRowWithCell {
                        appendStyledText("  ·  ")
                    }
                    isInTableRowWithCell = true
                    state.boldDepth += 1
                }

            case "td":
                if !parsedTag.isClosing {
                    if isInTableRowWithCell {
                        appendStyledText("  ·  ")
                    }
                    isInTableRowWithCell = true
                }

            case "span", "font":
                // Honor inline CSS bold/italic/underline/strikethrough emitted by Notion, Docs, and browsers.
                if parsedTag.isClosing {
                    if let popped = state.inlineOverrides.popLast() {
                        if popped.bold { state.boldDepth = max(0, state.boldDepth - 1) }
                        if popped.italic { state.italicDepth = max(0, state.italicDepth - 1) }
                        if popped.underline { state.underlineDepth = max(0, state.underlineDepth - 1) }
                        if popped.strike { state.strikethroughDepth = max(0, state.strikethroughDepth - 1) }
                    }
                } else if !parsedTag.isSelfClosing {
                    let styleVal = extractHTMLAttribute(named: "style", from: parsedTag.rawAttributes)?.lowercased() ?? ""
                    let bold = styleVal.contains("font-weight:bold") || styleVal.contains("font-weight: bold")
                        || styleVal.contains("font-weight:600") || styleVal.contains("font-weight: 600")
                        || styleVal.contains("font-weight:700") || styleVal.contains("font-weight: 700")
                        || styleVal.contains("font-weight:800") || styleVal.contains("font-weight: 800")
                    let italic = styleVal.contains("font-style:italic") || styleVal.contains("font-style: italic")
                    let underline = styleVal.contains("underline")
                    let strike = styleVal.contains("line-through")
                    if bold { state.boldDepth += 1 }
                    if italic { state.italicDepth += 1 }
                    if underline { state.underlineDepth += 1 }
                    if strike { state.strikethroughDepth += 1 }
                    state.inlineOverrides.append((bold, italic, underline, strike))
                }

            default:
                break
            }
        }

        if textStart < count, !reachedOutputCap() {
            appendStyledText(String(chars[textStart..<count]))
        }

        trimBoundaryNewlines(in: output)
        if output.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return buildPlainTextAttributedString(fallbackText, isDark: isDark, fontSize: fontSize)
        }
        return output
    }

    private nonisolated static func makeHTMLParagraphStyle(state: HTMLStyleState) -> NSParagraphStyle {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        para.paragraphSpacing = state.activeHeadingLevel != nil ? 3.5 : 3
        para.lineBreakMode = .byWordWrapping

        var indent: CGFloat = 0
        if !state.listStack.isEmpty {
            indent += CGFloat(min(state.listStack.count - 1, 4)) * 14
            para.firstLineHeadIndent = indent
            para.headIndent = indent + 14
        } else if state.blockquoteDepth > 0 {
            indent += CGFloat(min(state.blockquoteDepth, 3)) * 6
            para.firstLineHeadIndent = indent
            para.headIndent = indent + 14
        } else if state.preDepth > 0 {
            para.firstLineHeadIndent = 8
            para.headIndent = 8
        }
        return para
    }

    private nonisolated static func makeHTMLAttributes(
        state: HTMLStyleState,
        baseSize: CGFloat,
        palette: RenderPalette
    ) -> [NSAttributedString.Key: Any] {
        var resolvedSize = baseSize
        if let heading = state.activeHeadingLevel {
            switch heading {
            case 1: resolvedSize = min(baseSize * 1.28, baseSize + 4)
            case 2: resolvedSize = min(baseSize * 1.18, baseSize + 2.5)
            case 3: resolvedSize = min(baseSize * 1.08, baseSize + 1.5)
            default: resolvedSize = baseSize
            }
        } else if state.isMonospace {
            resolvedSize = max(9.5, baseSize - 0.8)
        } else if state.supDepth > 0 || state.subDepth > 0 {
            resolvedSize = max(9.0, baseSize * 0.82)
        }

        let font: NSFont
        if state.isMonospace {
            font = NSFont.monospacedSystemFont(ofSize: resolvedSize, weight: state.isBold ? .semibold : .regular)
        } else {
            let weight: NSFont.Weight = state.isBold ? .bold : .regular
            let base = NSFont.systemFont(ofSize: resolvedSize, weight: weight)
            font = state.isItalic ? deriveFont(from: base, size: resolvedSize, bold: false, italic: true) : base
        }

        var foreground = palette.body
        if state.isInLink {
            foreground = palette.link
        } else if state.codeDepth > 0 && state.preDepth == 0 {
            foreground = palette.inlineCodeText
        } else if state.blockquoteDepth > 0 {
            foreground = palette.secondary
        } else if state.isStrikethrough {
            foreground = palette.secondary
        }

        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: foreground,
            .paragraphStyle: makeHTMLParagraphStyle(state: state)
        ]

        if state.isUnderlined {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if state.isStrikethrough {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if let url = state.activeLink {
            attrs[.link] = url
        }
        if state.markDepth > 0 {
            attrs[.backgroundColor] = palette.markBackground
        } else if state.preDepth > 0 {
            attrs[.backgroundColor] = palette.codeBlockBackground
        } else if state.codeDepth > 0 {
            attrs[.backgroundColor] = palette.inlineCodeBackground
        }
        if state.supDepth > 0 {
            attrs[.baselineOffset] = baseSize * 0.30
        } else if state.subDepth > 0 {
            attrs[.baselineOffset] = -baseSize * 0.18
        }

        return attrs
    }

    private nonisolated static func decodeHTMLString(_ data: Data) -> String? {
        // Respect UTF-16 BOM when emitted by legacy macOS pasteboard providers.
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(after: data.startIndex)]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                if let utf16 = String(data: data, encoding: .utf16) {
                    return utf16
                }
            }
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private nonisolated static func findHTMLTagEnd(_ chars: [Character], from openIndex: Int) -> Int? {
        var i = openIndex + 1
        var activeQuote: Character?
        let limit = min(chars.count, openIndex + 2_048)
        while i < limit {
            let ch = chars[i]
            if let q = activeQuote {
                if ch == q { activeQuote = nil }
            } else {
                if ch == "\"" || ch == "'" {
                    activeQuote = ch
                } else if ch == ">" {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    private nonisolated static func parseHTMLTag(
        _ chars: [Character],
        start: Int,
        end: Int
    ) -> (name: String, isClosing: Bool, isSelfClosing: Bool, rawAttributes: String) {
        var i = start
        while i < end, chars[i].isWhitespace { i += 1 }
        var isClosing = false
        if i < end, chars[i] == "/" {
            isClosing = true
            i += 1
        }
        let nameStart = i
        while i < end, !chars[i].isWhitespace, chars[i] != "/" {
            i += 1
        }
        let name = String(chars[nameStart..<i]).lowercased()

        var attrEnd = end
        while attrEnd > i, chars[attrEnd - 1].isWhitespace { attrEnd -= 1 }
        var isSelfClosing = false
        if attrEnd > i, chars[attrEnd - 1] == "/" {
            isSelfClosing = true
            attrEnd -= 1
        }
        let rawAttrs = i < attrEnd ? String(chars[i..<attrEnd]) : ""
        return (name, isClosing, isSelfClosing, rawAttrs)
    }

    private nonisolated static func isIgnoredHTMLContainerTag(_ name: String) -> Bool {
        switch name {
        case "style", "script", "head", "title", "noscript", "template", "svg", "iframe":
            return true
        default:
            return false
        }
    }

    private nonisolated static func isIgnoredHTMLVoidTag(_ name: String) -> Bool {
        switch name {
        case "meta", "link", "base", "input", "img", "source", "track", "param", "area", "col", "colgroup", "wbr":
            return true
        default:
            return false
        }
    }

    private nonisolated static func skipUntilClosingHTMLTag(
        _ chars: [Character],
        from start: Int,
        tagName: String
    ) -> Int {
        let count = chars.count
        let needle = Array(tagName)
        let needleLen = needle.count
        var i = start

        while i < count {
            if chars[i] == "<", i + 2 + needleLen <= count, chars[i + 1] == "/" {
                var matched = true
                for k in 0..<needleLen {
                    if chars[i + 2 + k].lowercased() != String(needle[k]) {
                        matched = false
                        break
                    }
                }
                if matched {
                    var j = i + 2 + needleLen
                    while j < count, chars[j] != ">" { j += 1 }
                    return j < count ? j + 1 : count
                }
            }
            i += 1
        }
        return count
    }

    private nonisolated static func extractHTMLAttribute(named target: String, from rawAttributes: String) -> String? {
        guard !rawAttributes.isEmpty else { return nil }
        let chars = Array(rawAttributes)
        let count = chars.count
        var i = 0

        while i < count {
            while i < count, chars[i].isWhitespace { i += 1 }
            let nameStart = i
            while i < count, !chars[i].isWhitespace, chars[i] != "=" { i += 1 }
            let attrName = String(chars[nameStart..<i]).lowercased()

            while i < count, chars[i].isWhitespace { i += 1 }
            guard i < count, chars[i] == "=" else {
                continue
            }
            i += 1
            while i < count, chars[i].isWhitespace { i += 1 }
            guard i < count else { break }

            let value: String
            if chars[i] == "\"" || chars[i] == "'" {
                let quote = chars[i]
                i += 1
                let valStart = i
                while i < count, chars[i] != quote { i += 1 }
                value = String(chars[valStart..<i])
                if i < count { i += 1 }
            } else {
                let valStart = i
                while i < count, !chars[i].isWhitespace { i += 1 }
                value = String(chars[valStart..<i])
            }

            if attrName == target {
                return value
            }
        }
        return nil
    }

    private nonisolated static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let chars = Array(text)
        let count = chars.count
        var result = ""
        result.reserveCapacity(count)

        var i = 0
        while i < count {
            if chars[i] == "&" {
                var semi = i + 1
                let maxSearch = min(count, i + 12)
                while semi < maxSearch, chars[semi] != ";", chars[semi] != "&" {
                    semi += 1
                }
                if semi < maxSearch, chars[semi] == ";" {
                    let entity = String(chars[(i + 1)..<semi])
                    if let decoded = resolveHTMLEntity(entity) {
                        result.append(decoded)
                        i = semi + 1
                        continue
                    }
                }
            }
            result.append(chars[i])
            i += 1
        }
        return result
    }

    private nonisolated static func resolveHTMLEntity(_ entity: String) -> String? {
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            guard let code = UInt32(entity.dropFirst(2), radix: 16),
                  let scalar = UnicodeScalar(code) else { return nil }
            return String(scalar)
        }
        if entity.hasPrefix("#") {
            guard let code = UInt32(entity.dropFirst(1), radix: 10),
                  let scalar = UnicodeScalar(code) else { return nil }
            return String(scalar)
        }

        switch entity {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos", "#39": return "'"
        case "nbsp": return " "
        case "mdash": return "—"
        case "ndash": return "–"
        case "hellip": return "…"
        case "bull": return "•"
        case "middot": return "·"
        case "copy": return "©"
        case "reg": return "®"
        case "trade": return "™"
        case "lsquo": return "‘"
        case "rsquo": return "’"
        case "ldquo": return "“"
        case "rdquo": return "”"
        case "times": return "×"
        case "divide": return "÷"
        case "rarr": return "→"
        case "larr": return "←"
        default: return nil
        }
    }

    // MARK: - RTF Parsing & Readability Normalization

    private nonisolated static func buildRTFAttributedString(
        _ data: Data,
        fallbackText: String,
        isDark: Bool,
        fontSize: CGFloat,
        maxOutputCharacters: Int?
    ) -> NSAttributedString {
        guard let decoded = NSAttributedString(rtf: data, documentAttributes: nil),
              decoded.length > 0 else {
            return buildPlainTextAttributedString(fallbackText, isDark: isDark, fontSize: fontSize)
        }

        let palette = RenderPalette.forMode(isDark: isDark)
        let mutable = NSMutableAttributedString(attributedString: decoded)

        // Strip object-replacement characters left by embedded RTF image attachments.
        let attachmentChar = "\u{FFFC}"
        while true {
            let range = (mutable.string as NSString).range(of: attachmentChar)
            guard range.location != NSNotFound else { break }
            mutable.deleteCharacters(in: range)
        }

        if let cap = maxOutputCharacters, mutable.length > cap {
            mutable.deleteCharacters(in: NSRange(location: cap, length: mutable.length - cap))
        }

        trimBoundaryNewlines(in: mutable)
        guard mutable.length > 0,
              !mutable.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return buildPlainTextAttributedString(fallbackText, isDark: isDark, fontSize: fontSize)
        }

        let fullRange = NSRange(location: 0, length: mutable.length)
        let sizeScale = max(0.85, min(fontSize / 12.0, 1.35))
        let minFontSize: CGFloat = 10.5
        let maxFontSize: CGFloat = 15.0

        // 1. Clamp font sizes to 10.5–15pt while preserving bold, italic, and monospace traits.
        mutable.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
            let normalizedFont: NSFont
            if let existing = value as? NSFont {
                let scaled = existing.pointSize * sizeScale
                let clamped = min(max(scaled, minFontSize), maxFontSize)
                let traits = existing.fontDescriptor.symbolicTraits
                let isBold = traits.contains(.bold)
                let isItalic = traits.contains(.italic)
                let isMono = traits.contains(.monoSpace)

                if isMono {
                    normalizedFont = NSFont.monospacedSystemFont(
                        ofSize: clamped,
                        weight: isBold ? .semibold : .regular
                    )
                } else if let resized = NSFont(descriptor: existing.fontDescriptor, size: clamped) {
                    normalizedFont = resized
                } else {
                    let base = NSFont.systemFont(ofSize: clamped, weight: isBold ? .bold : .regular)
                    normalizedFont = isItalic ? deriveFont(from: base, size: clamped, bold: false, italic: true) : base
                }
            } else {
                let clamped = min(max(fontSize, minFontSize), maxFontSize)
                normalizedFont = NSFont.systemFont(ofSize: clamped, weight: .regular)
            }
            mutable.addAttribute(.font, value: normalizedFont, range: range)
        }

        // 2. Normalize foreground ink contrast so dark-mode black text or light-mode white text remains crisp.
        mutable.enumerateAttribute(.foregroundColor, in: fullRange, options: []) { value, range, _ in
            let normalized = normalizeForegroundColor(value as? NSColor, isDark: isDark, palette: palette)
            mutable.addAttribute(.foregroundColor, value: normalized, range: range)
        }

        // 3. Remove solid opaque neutral backdrops copied from editors/browsers and soften semantic highlights.
        mutable.enumerateAttribute(.backgroundColor, in: fullRange, options: []) { value, range, _ in
            guard let color = value as? NSColor else { return }
            if let softened = normalizeBackgroundColor(color, isDark: isDark) {
                mutable.addAttribute(.backgroundColor, value: softened, range: range)
            } else {
                mutable.removeAttribute(.backgroundColor, range: range)
            }
        }

        // 4. Normalize paragraph metrics so oversized RTF line heights or indents never clip text.
        mutable.enumerateAttribute(.paragraphStyle, in: fullRange, options: []) { value, range, _ in
            let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                ?? NSMutableParagraphStyle()
            style.minimumLineHeight = 0
            style.maximumLineHeight = 0
            style.lineHeightMultiple = 0
            style.lineSpacing = min(max(style.lineSpacing > 0 ? style.lineSpacing : 3, 2), 5)
            style.paragraphSpacing = min(max(style.paragraphSpacing, 0), 6)
            style.paragraphSpacingBefore = min(max(style.paragraphSpacingBefore, 0), 6)
            style.firstLineHeadIndent = min(max(style.firstLineHeadIndent, 0), 28)
            style.headIndent = min(max(style.headIndent, 0), 28)
            style.tailIndent = 0
            style.lineBreakMode = .byWordWrapping
            mutable.addAttribute(.paragraphStyle, value: style, range: range)
        }

        // Remove any lingering attachment attributes after stripping attachment glyphs.
        mutable.removeAttribute(.attachment, range: fullRange)
        return mutable
    }

    private nonisolated static func normalizeForegroundColor(
        _ color: NSColor?,
        isDark: Bool,
        palette: RenderPalette
    ) -> NSColor {
        guard let color, let srgb = color.usingColorSpace(.sRGB) else {
            return palette.body
        }

        let r = srgb.redComponent
        let g = srgb.greenComponent
        let b = srgb.blueComponent
        let alpha = srgb.alphaComponent < 0.45 ? 0.92 : srgb.alphaComponent

        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let chroma = maxC - minC
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b

        if isDark {
            // Near-achromatic dark ink (such as default black RTF text) maps cleanly to dark-mode label ink.
            if chroma < 0.14 && luminance < 0.42 {
                return luminance > 0.22 ? palette.secondary : palette.body
            }
            // Dark saturated colors are lifted in HSB space so semantic hues stay legible on dark surfaces.
            if luminance < 0.36 {
                var hue: CGFloat = 0
                var sat: CGFloat = 0
                var bri: CGFloat = 0
                var a: CGFloat = 1
                srgb.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &a)
                return NSColor(
                    hue: hue,
                    saturation: min(max(sat, 0.42), 0.76),
                    brightness: max(bri, 0.84),
                    alpha: alpha
                )
            }
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
        }

        // Light mode: remap white/near-white ink copied from dark editors to crisp dark ink.
        if chroma < 0.14 && luminance > 0.68 {
            return luminance < 0.82 ? palette.secondary : palette.body
        }
        // Light mode: darken overly bright pastel/neon ink for WCAG readability.
        if luminance > 0.68 {
            var hue: CGFloat = 0
            var sat: CGFloat = 0
            var bri: CGFloat = 0
            var a: CGFloat = 1
            srgb.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &a)
            return NSColor(
                hue: hue,
                saturation: min(max(sat, 0.50), 0.88),
                brightness: min(bri, 0.56),
                alpha: alpha
            )
        }
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    private nonisolated static func normalizeBackgroundColor(_ color: NSColor, isDark: Bool) -> NSColor? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        guard srgb.alphaComponent > 0.03 else { return nil }

        let maxC = max(srgb.redComponent, max(srgb.greenComponent, srgb.blueComponent))
        let minC = min(srgb.redComponent, min(srgb.greenComponent, srgb.blueComponent))
        let chroma = maxC - minC

        // Drop opaque neutral black/white/gray editor backgrounds so card & popover surfaces shine through.
        if chroma < 0.12 {
            return nil
        }

        let targetAlpha: CGFloat = isDark ? min(srgb.alphaComponent, 0.25) : min(srgb.alphaComponent, 0.22)
        return NSColor(
            srgbRed: srgb.redComponent,
            green: srgb.greenComponent,
            blue: srgb.blueComponent,
            alpha: targetAlpha
        )
    }

    // MARK: - Shared Typography & Trimming Utilities

    private nonisolated static func deriveFont(
        from base: NSFont,
        size: CGFloat,
        bold: Bool,
        italic: Bool
    ) -> NSFont {
        var traits = base.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }

        let descriptor = base.fontDescriptor.withSymbolicTraits(traits)
        if let converted = NSFont(descriptor: descriptor, size: size) {
            return converted
        }
        if bold {
            return NSFont.systemFont(ofSize: size, weight: .bold)
        }
        return base
    }

    private nonisolated static func trimBoundaryNewlines(in attributed: NSMutableAttributedString) {
        let whitespaceAndNewlines = CharacterSet.whitespacesAndNewlines
        while attributed.length > 0 {
            let head = (attributed.string as NSString).substring(to: 1)
            if head == "\n" || head == "\r" || (head.rangeOfCharacter(from: whitespaceAndNewlines) != nil && head != " ") {
                attributed.deleteCharacters(in: NSRange(location: 0, length: 1))
            } else {
                break
            }
        }
        while attributed.length > 0 {
            let tailIndex = attributed.length - 1
            let tail = (attributed.string as NSString).substring(from: tailIndex)
            if tail.rangeOfCharacter(from: whitespaceAndNewlines) != nil {
                attributed.deleteCharacters(in: NSRange(location: tailIndex, length: 1))
            } else {
                break
            }
        }
    }
}

/// Transfers an immutable `NSAttributedString` built on a background queue back to `@MainActor`.
private struct SendableAttributedString: @unchecked Sendable {
    let value: NSAttributedString
}
