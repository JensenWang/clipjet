import ClipJetCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Isolated unit and integration test suite covering `ClipJetCore` classification, privacy,
/// search parsing, blob deduplication/GC, SQLite persistence, pinboards, Paste Stack, backups,
/// and hot-index fallback semantics.
final class ClipJetCoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipJetCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDirectory = base
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try super.tearDownWithError()
    }

    /// Creates an isolated synchronous `ClipJetStore` rooted under `tempDirectory`.
    private func makeStore(subdirectory: String = "store", hotIndexCapacity: Int = 500) throws -> ClipJetStore {
        let dir = tempDirectory.appendingPathComponent(subdirectory, isDirectory: true)
        return try ClipJetStore(
            storageDirectory: dir,
            hotIndexCapacity: hotIndexCapacity,
            asynchronousPersistence: false
        )
    }

    /// Generates an in-memory PNG image of exact pixel dimensions using CoreGraphics and ImageIO.
    private func makePNGData(width: Int, height: Int, r: CGFloat = 0.25, g: CGFloat = 0.55, b: CGFloat = 0.95) throws -> Data {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw NSError(domain: "ClipJetCoreTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap context"])
        }
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else {
            throw NSError(domain: "ClipJetCoreTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGImage"])
        }
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "ClipJetCoreTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination"])
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "ClipJetCoreTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG data"])
        }
        return mutableData as Data
    }

    /// Reads pixel width and height directly from encoded image data via ImageIO.
    private func imageDimensions(data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (width, height)
    }

    func testContentClassifierAllTypes() {
        // URL + domain extraction
        let linkPayload = CapturedPayload(plainText: "https://example.com/docs/clipjet?ref=test")
        XCTAssertEqual(ContentClassifier.classify(payload: linkPayload).type, .link)
        XCTAssertEqual(ContentClassifier.domain(from: "https://example.com/docs/clipjet?ref=test"), "example.com")

        // Color detection and format conversions across HEX, RGB, and HSL inputs
        let hexPayload = CapturedPayload(plainText: "#3B82F6")
        let rgbPayload = CapturedPayload(plainText: "rgb(59, 130, 246)")
        let hslPayload = CapturedPayload(plainText: "hsl(217, 91%, 60%)")
        XCTAssertEqual(ContentClassifier.classify(payload: hexPayload).type, .color)
        XCTAssertEqual(ContentClassifier.classify(payload: rgbPayload).type, .color)
        XCTAssertEqual(ContentClassifier.classify(payload: hslPayload).type, .color)

        let parsedHex = ContentClassifier.parseColor("#3B82F6")
        XCTAssertNotNil(parsedHex)
        XCTAssertEqual(parsedHex?.hexString, "#3B82F6")
        XCTAssertEqual(parsedHex?.cssRGBString, "rgb(59, 130, 246)")
        XCTAssertEqual(parsedHex?.cssHSLString, "hsl(217, 91%, 60%)")

        let parsedRGB = ContentClassifier.parseColor("rgb(59, 130, 246)")
        XCTAssertEqual(parsedRGB?.hexString, "#3B82F6")

        let parsedHSL = ContentClassifier.parseColor("hsl(217, 91%, 60%)")
        XCTAssertNotNil(parsedHSL)
        if let parsedHSL {
            XCTAssertEqual(parsedHSL.red, 59.0 / 255.0, accuracy: 0.02)
            XCTAssertEqual(parsedHSL.green, 130.0 / 255.0, accuracy: 0.02)
            XCTAssertEqual(parsedHSL.blue, 246.0 / 255.0, accuracy: 0.02)
        }

        // Code detection across Swift, JSON, and SQL snippets
        let swiftPayload = CapturedPayload(plainText: "func greet(name: String) -> String {\n    return \"Hello, \\(name)\"\n}")
        let jsonPayload = CapturedPayload(plainText: "{\"name\": \"clipjet\", \"localOnly\": true}")
        let sqlPayload = CapturedPayload(plainText: "SELECT id, preview FROM items WHERE id = 42 ORDER BY last_copied_at DESC;")
        XCTAssertEqual(ContentClassifier.classify(payload: swiftPayload).type, .code)
        XCTAssertEqual(ContentClassifier.classify(payload: jsonPayload).type, .code)
        XCTAssertEqual(ContentClassifier.classify(payload: sqlPayload).type, .code)

        // File URLs
        let filePayload = CapturedPayload(filePaths: ["/tmp/clipjet-sample.txt"])
        XCTAssertEqual(ContentClassifier.classify(payload: filePayload).type, .file)

        // Rich text (RTF payload alongside plain text)
        let rtfSample = Data("{\\rtf1\\ansi Hello}".utf8)
        let richPayload = CapturedPayload(plainText: "Hello", rtfData: rtfSample)
        XCTAssertEqual(ContentClassifier.classify(payload: richPayload).type, .richText)

        // Plain text fallback
        let textPayload = CapturedPayload(plainText: "Quick reminder to buy coffee beans tomorrow morning.")
        XCTAssertEqual(ContentClassifier.classify(payload: textPayload).type, .text)

        // Shell command wrapped in Chromium/Electron boilerplate HTML must classify as .code, not .richText.
        let wrapperHTML = Data("<meta charset=\"utf-8\"><span style=\"color: rgb(255,255,255);\">wrapped</span>".utf8)
        let shellPayload = CapturedPayload(
            plainText: "cp -R /Users/jensen/Documents/code/person/clipjet/dist/ClipJet.app /Applications/ && open /Applications/ClipJet.app",
            htmlData: wrapperHTML
        )
        XCTAssertEqual(ContentClassifier.classify(payload: shellPayload).type, .code)

        // Markdown table wrapped in Obsidian boilerplate HTML must classify as .code (monospace), not .richText.
        let mdTablePayload = CapturedPayload(
            plainText: "| 文档版本 | 作者 | 编写时间 |\n| -------- | ---- | -------- |\n| v1.0 | Jensen | 2026-12-22 |",
            htmlData: wrapperHTML
        )
        XCTAssertEqual(ContentClassifier.classify(payload: mdTablePayload).type, .code)

        // Markdown prose wrapped in boilerplate HTML must stay .text, not .richText.
        let mdProsePayload = CapturedPayload(
            plainText: "# Release Checklist\n- [x] Verify build\n- [ ] Ship update",
            htmlData: wrapperHTML
        )
        XCTAssertEqual(ContentClassifier.classify(payload: mdProsePayload).type, .text)

        // Plain cookie/text wrapped in boilerplate <span> HTML must stay .text, not .richText.
        let cookiePayload = CapturedPayload(
            plainText: "cookie username_encode=abc; TB_GTA=xyz",
            htmlData: wrapperHTML
        )
        XCTAssertEqual(ContentClassifier.classify(payload: cookiePayload).type, .text)

        // Natural English sentences starting with verbs like "open" or "cat" must stay .text.
        let proseOpen = CapturedPayload(plainText: "open the door when you arrive tonight")
        XCTAssertEqual(ContentClassifier.classify(payload: proseOpen).type, .text)

        // Genuine semantic HTML formatting (bold + link) remains .richText.
        let semanticHTML = Data("<p>Hello <b>world</b> and <a href=\"https://example.com\">docs</a></p>".utf8)
        let realRichPayload = CapturedPayload(plainText: "Hello world and docs", htmlData: semanticHTML)
        XCTAssertEqual(ContentClassifier.classify(payload: realRichPayload).type, .richText)

        // Multi-line Java enum constant and Java/Kotlin/Swift/JS constructor invocations must classify as .code.
        let javaEnumConstant = """
        IOTDA_CONFIG_GROUP(
         "iotda_config_group",
         ValueType.STRING,
         "default",
         "...")
        """
        XCTAssertEqual(ContentClassifier.classify(payload: CapturedPayload(plainText: javaEnumConstant)).type, .code)

        let javaEnumWithTrailingComma = """
        IOTDA_CONFIG_GROUP(
            "iotda_config_group",
            ValueType.STRING,
            "default",
            "配置组"
        ),
        """
        XCTAssertEqual(ContentClassifier.classify(payload: CapturedPayload(plainText: javaEnumWithTrailingComma)).type, .code)

        let swiftConstructor = """
        ClipJetItem(
            id: UUID(),
            type: .code,
            preview: "sample"
        )
        """
        XCTAssertEqual(ContentClassifier.classify(payload: CapturedPayload(plainText: swiftConstructor)).type, .code)

        let kotlinConstructor = """
        UserConfig(
            id = "cfg-1",
            role = UserRole.ADMIN,
            enabled = true
        )
        """
        XCTAssertEqual(ContentClassifier.classify(payload: CapturedPayload(plainText: kotlinConstructor)).type, .code)

        let jsInvocation = """
        createClient(
          "https://api.example.com",
          RetryPolicy.EXPONENTIAL,
          3000
        )
        """
        XCTAssertEqual(ContentClassifier.classify(payload: CapturedPayload(plainText: jsInvocation)).type, .code)

        // Parenthesized prose must not be misclassified as .code.
        let proseParens = "Note(\nfirst item,\nsecond item,\nthird item)"
        XCTAssertEqual(ContentClassifier.classify(payload: CapturedPayload(plainText: proseParens)).type, .text)
        let proseChinese = "项目同步说明（第一阶段）\n请在周五前确认预算与排期。"
        XCTAssertEqual(ContentClassifier.classify(payload: CapturedPayload(plainText: proseChinese)).type, .text)

        // Public Markdown helper
        XCTAssertTrue(ContentClassifier.looksLikeMarkdown("# Release Checklist\n- [x] Verify build"))
        XCTAssertTrue(ContentClassifier.looksLikeMarkdown("| Col A | Col B |\n| --- | --- |\n| 1 | 2 |"))
        XCTAssertFalse(ContentClassifier.looksLikeMarkdown("Quick reminder to buy coffee beans tomorrow morning."))
    }

    func testDetectCodeLanguageLabelsAndBoundaries() {
        // Java enum constant & class
        let javaEnum = """
        IOTDA_CONFIG_GROUP(
         "iotda_config_group",
         ValueType.STRING,
         "default",
         "...")
        """
        XCTAssertEqual(ContentClassifier.detectCodeLanguage(javaEnum), "JAVA")
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("public class Demo {\n    public static void main(String[] args) {\n        System.out.println(\"ok\");\n    }\n}"),
            "JAVA"
        )

        // SQL (and host language wrapping a SQL literal stays its host language)
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("SELECT id, preview FROM items WHERE status = 'active' ORDER BY id DESC;"),
            "SQL"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("import Foundation\nlet sql = \"SELECT id FROM items WHERE id = 1\""),
            "SWIFT"
        )

        // Swift, TypeScript, JavaScript, Python, Go, Rust
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("func greet(name: String) -> String {\n    return \"Hello, \\(name)\"\n}"),
            "SWIFT"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("export interface ClipItem {\n  id: string;\n  pinned: boolean;\n}"),
            "TS"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("export const format = (name) => console.log(`Hi ${name}`);"),
            "JS"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("from pathlib import Path\n\ndef load_text(path: Path) -> str:\n    return path.read_text()"),
            "PYTHON"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("package main\n\nimport \"fmt\"\n\nfunc main() {\n    fmt.Println(\"clipjet\")\n}"),
            "GO"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("fn main() {\n    let mut count = 0;\n    println!(\"{}\", count);\n}"),
            "RUST"
        )

        // Shell, JSON, XML, YAML, Markdown
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("cp -R /Users/jensen/dist/ClipJet.app /Applications/ && open /Applications/ClipJet.app"),
            "SHELL"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("{\"name\": \"clipjet\", \"localOnly\": true}"),
            "JSON"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("<?xml version=\"1.0\"?>\n<config><item id=\"1\"/></config>"),
            "XML"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("services:\n  web:\n    image: nginx:alpine\n    ports:\n      - \"8080:80\""),
            "YAML"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("| 文档版本 | 作者 |\n| --- | --- |\n| v1.0 | Jensen |"),
            "MD"
        )
        XCTAssertEqual(
            ContentClassifier.detectCodeLanguage("# Release Checklist\n- [x] Verify build\n- [ ] Ship update"),
            "MD"
        )

        // Natural language and ambiguous one-liners return nil
        XCTAssertNil(ContentClassifier.detectCodeLanguage("open the door when you arrive tonight"))
        XCTAssertNil(ContentClassifier.detectCodeLanguage("Quick reminder to buy coffee beans tomorrow morning."))
        XCTAssertNil(ContentClassifier.detectCodeLanguage("x = 42"))
    }

    func testPrivacyRulesConcealedAndExcludedApps() {
        var settings = AppSettings(
            ignoreSensitiveMarkers: true,
            ignorePasswordManagers: true,
            excludedApps: [ExcludedApp(bundleID: "com.example.secret", displayName: "Secret Notes")]
        )

        // Concealed pasteboard marker should be rejected while enabled
        let concealedType = PrivacyRules.concealedPasteboardTypes.first ?? "org.nspasteboard.ConcealedType"
        XCTAssertTrue(
            PrivacyRules.shouldIgnore(
                bundleID: "com.apple.Safari",
                pasteboardTypes: [concealedType],
                settings: settings
            )
        )

        // Default password manager bundle IDs should be blocked while enabled
        XCTAssertFalse(PrivacyRules.defaultExcludedApps().isEmpty)
        let passwordManagerID = PrivacyRules.defaultExcludedBundleIDs.first ?? "com.1password.1password"
        XCTAssertTrue(
            PrivacyRules.shouldIgnore(
                bundleID: passwordManagerID,
                pasteboardTypes: ["public.utf8-plain-text"],
                settings: settings
            )
        )

        // User-configured excluded app should always be blocked regardless of password manager toggle
        XCTAssertTrue(
            PrivacyRules.shouldIgnore(
                bundleID: "com.example.secret",
                pasteboardTypes: ["public.utf8-plain-text"],
                settings: settings
            )
        )

        // Disabling the privacy toggles overrides concealed markers and default password managers
        settings.ignoreSensitiveMarkers = false
        settings.ignorePasswordManagers = false
        XCTAssertFalse(
            PrivacyRules.shouldIgnore(
                bundleID: "com.apple.Safari",
                pasteboardTypes: [concealedType],
                settings: settings
            )
        )
        XCTAssertFalse(
            PrivacyRules.shouldIgnore(
                bundleID: passwordManagerID,
                pasteboardTypes: ["public.utf8-plain-text"],
                settings: settings
            )
        )
        // Normal explicit exclusion remains active
        XCTAssertTrue(
            PrivacyRules.shouldIgnore(
                bundleID: "com.example.secret",
                pasteboardTypes: ["public.utf8-plain-text"],
                settings: settings
            )
        )
    }

    func testSearchQueryParserInlineDirectives() {
        let parsed = SearchQueryParser.parse("type:code app:Safari date:today auth token")
        XCTAssertEqual(parsed.types, [.code])
        XCTAssertEqual(parsed.sourceAppQuery, "Safari")
        XCTAssertEqual(parsed.dateRange, .today)
        XCTAssertEqual(parsed.text, "auth token")

        // Additional directive aliases and unrecognised colon tokens stay predictable
        let pinned = SearchQueryParser.parse("is:pinned when:week https://example.com")
        XCTAssertTrue(pinned.pinnedOnly)
        XCTAssertEqual(pinned.dateRange, .last7Days)
        XCTAssertEqual(pinned.text, "https://example.com")
    }

    func testBlobStoreDedupThumbnailAndGC() throws {
        let blobRoot = tempDirectory.appendingPathComponent("blobs", isDirectory: true)
        let blobStore = try BlobStore(rootURL: blobRoot)

        // Identical content hashes to the same location (deduplication)
        let imageData = try makePNGData(width: 160, height: 120)
        let hash1 = try blobStore.writeBlob(imageData, fileExtension: "png")
        let hash2 = try blobStore.writeBlob(imageData, fileExtension: "png")
        XCTAssertEqual(hash1, hash2)
        XCTAssertEqual(blobStore.readBlob(hash: hash1, fileExtension: "png"), imageData)

        // Thumbnail downscaling respects maxPixelSize (BlobStore enforces minimum floor of 64px)
        let thumbResult = blobStore.writeThumbnail(from: imageData, hash: hash1, maxPixelSize: 80)
        XCTAssertNotNil(thumbResult.thumbnailHash)
        XCTAssertEqual(thumbResult.width, 160)
        XCTAssertEqual(thumbResult.height, 120)
        if let thumbHash = thumbResult.thumbnailHash {
            let thumbData = blobStore.readThumbnail(hash: thumbHash)
            XCTAssertNotNil(thumbData)
            if let thumbData, let dims = imageDimensions(data: thumbData) {
                XCTAssertLessThanOrEqual(max(dims.width, dims.height), 80)
                XCTAssertGreaterThan(dims.width, 0)
                XCTAssertGreaterThan(dims.height, 0)
            } else {
                XCTFail("Expected readable thumbnail PNG with valid pixel dimensions")
            }
        }

        // Write an unreferenced orphan blob and verify garbage collection removes only the orphan
        let orphanData = try makePNGData(width: 1, height: 1, r: 1, g: 0, b: 0)
        let orphanHash = try blobStore.writeBlob(orphanData, fileExtension: "png")
        XCTAssertNotEqual(orphanHash, hash1)
        XCTAssertNotNil(blobStore.readBlob(hash: orphanHash, fileExtension: "png"))

        let usageBeforeGC = blobStore.diskUsage()
        let keepThumbs: Set<String> = thumbResult.thumbnailHash.map { [$0] } ?? []
        blobStore.removeUnreferenced(keepHashes: [hash1], keepThumbHashes: keepThumbs)
        let usageAfterGC = blobStore.diskUsage()

        XCTAssertNotNil(blobStore.readBlob(hash: hash1, fileExtension: "png"))
        XCTAssertNil(blobStore.readBlob(hash: orphanHash, fileExtension: "png"))
        XCTAssertLessThan(usageAfterGC.blobBytes, usageBeforeGC.blobBytes)
    }

    func testStoreCaptureDedupAndBumpToTop() throws {
        let store = try makeStore()
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = t1.addingTimeInterval(60)
        let t3 = t1.addingTimeInterval(120)

        let first = try store.capture(CapturedPayload(plainText: "alpha snippet", copiedAt: t1), appendToStackIfEnabled: false)
        let second = try store.capture(CapturedPayload(plainText: "beta snippet", copiedAt: t2), appendToStackIfEnabled: false)
        let duplicate = try store.capture(CapturedPayload(plainText: "alpha snippet", copiedAt: t3), appendToStackIfEnabled: false)
        store.flushPendingWrites()

        XCTAssertEqual(duplicate.id, first.id)
        XCTAssertEqual(duplicate.copyCount, 2)
        XCTAssertEqual(duplicate.lastCopiedAt.timeIntervalSince1970, t3.timeIntervalSince1970, accuracy: 0.01)

        let results = store.search(SearchQuery(limit: 10))
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results.first?.id, first.id)
        XCTAssertEqual(results.last?.id, second.id)
    }

    func testHybridSearchASCIIAndCJK() throws {
        let defaultStore = try makeStore(subdirectory: "hybrid-hot", hotIndexCapacity: 500)
        let tinyStore = try makeStore(subdirectory: "hybrid-cold", hotIndexCapacity: 2)

        let samples = [
            "项目发布方案剪贴板测试",
            "季度预算汇总报告",
            "Swift concurrency async await guide",
            "SQLite FTS5 indexing performance notes"
        ]

        for (idx, text) in samples.enumerated() {
            let payload = CapturedPayload(
                plainText: text,
                sourceBundleID: "com.apple.Terminal",
                sourceAppName: "Terminal",
                copiedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(idx * 10))
            )
            _ = try defaultStore.capture(payload, appendToStackIfEnabled: false)
            _ = try tinyStore.capture(payload, appendToStackIfEnabled: false)
        }
        defaultStore.flushPendingWrites()
        tinyStore.flushPendingWrites()

        for store in [defaultStore, tinyStore] {
            // English FTS5 token search
            let ftsHits = store.search(SearchQuery(text: "concurrency"))
            XCTAssertEqual(ftsHits.count, 1)
            XCTAssertTrue(ftsHits[0].preview.contains("Swift concurrency"))

            // Prefix / substring search
            let prefixHits = store.search(SearchQuery(text: "index"))
            XCTAssertEqual(prefixHits.count, 1)
            XCTAssertTrue(prefixHits[0].preview.contains("SQLite FTS5"))

            // Chinese CJK substring searches across both hot index and SQLite fallback
            let cjkClipHits = store.search(SearchQuery(text: "剪贴板"))
            XCTAssertEqual(cjkClipHits.count, 1)
            XCTAssertTrue(cjkClipHits[0].preview.contains("剪贴板"))

            let cjkBudgetHits = store.search(SearchQuery(text: "预算"))
            XCTAssertEqual(cjkBudgetHits.count, 1)
            XCTAssertTrue(cjkBudgetHits[0].preview.contains("预算"))
        }
    }

    func testPinboardsCRUDAndPruningExemption() throws {
        let store = try makeStore()
        var settings = store.settings()
        settings.retentionPolicy = .oneMonth
        store.replaceSettings(settings)

        // Create, rename, reorder, and delete pinboards
        let boardA = try store.createPinboard(name: "Work", color: .indigo)
        let boardB = try store.createPinboard(name: "Temp", color: .orange)
        _ = try store.renamePinboard(id: boardA.id, name: "Work Core", color: .purple)
        try store.reorderPinboards(orderedIDs: [boardB.id, boardA.id])
        var boards = store.pinboards()
        XCTAssertEqual(boards.map(\.id), [boardB.id, boardA.id])
        XCTAssertEqual(boards.last?.name, "Work Core")
        XCTAssertEqual(boards.last?.color, .purple)

        try store.deletePinboard(id: boardB.id)
        boards = store.pinboards()
        XCTAssertEqual(boards.map(\.id), [boardA.id])

        // Insert old unpinned item and old pinned item beyond 30-day retention window
        let now = Date()
        let oldDate = now.addingTimeInterval(-60 * 86_400)
        let oldUnpinned = try store.capture(CapturedPayload(plainText: "old disposable note", copiedAt: oldDate), appendToStackIfEnabled: false)
        let oldPinned = try store.capture(CapturedPayload(plainText: "old permanent reference", copiedAt: oldDate), appendToStackIfEnabled: false)
        try store.addItems([oldPinned.id], toPinboard: boardA.id)

        let prunedCount = try store.pruneExpiredItems(now: now)
        XCTAssertEqual(prunedCount, 1)
        XCTAssertNil(store.item(id: oldUnpinned.id))

        let survivor = store.item(id: oldPinned.id)
        XCTAssertNotNil(survivor)
        XCTAssertTrue(survivor?.pinboardIDs.contains(boardA.id) ?? false)
    }

    func testPasteStackFIFOAndLIFOAndReorder() throws {
        let store = try makeStore()
        let item1 = try store.capture(CapturedPayload(plainText: "stack-one"), appendToStackIfEnabled: false)
        let item2 = try store.capture(CapturedPayload(plainText: "stack-two"), appendToStackIfEnabled: false)
        let item3 = try store.capture(CapturedPayload(plainText: "stack-three"), appendToStackIfEnabled: false)

        let entry1 = try store.pushToStack(itemID: item1.id)
        let entry2 = try store.pushToStack(itemID: item2.id)
        let entry3 = try store.pushToStack(itemID: item3.id)

        // Reorder and verify persisted order
        try store.reorderStack(orderedEntryIDs: [entry3.id, entry1.id, entry2.id])
        XCTAssertEqual(store.stackEntries().map(\.id), [entry3.id, entry1.id, entry2.id])

        // FIFO pop follows explicit reordered sequence
        var settings = store.settings()
        settings.stackLIFO = false
        store.replaceSettings(settings)
        XCTAssertEqual(try store.popNextStackEntry()?.item.id, item3.id)
        XCTAssertEqual(try store.popNextStackEntry()?.item.id, item1.id)
        XCTAssertEqual(try store.popNextStackEntry()?.item.id, item2.id)
        XCTAssertNil(try store.popNextStackEntry())

        // LIFO pop returns the most recently pushed entry first
        settings.stackLIFO = true
        store.replaceSettings(settings)
        _ = try store.pushToStack(itemID: item1.id)
        _ = try store.pushToStack(itemID: item2.id)
        _ = try store.pushToStack(itemID: item3.id)
        XCTAssertEqual(try store.popNextStackEntry()?.item.id, item3.id)
        XCTAssertEqual(try store.popNextStackEntry()?.item.id, item2.id)
        XCTAssertEqual(try store.popNextStackEntry()?.item.id, item1.id)
        XCTAssertNil(try store.popNextStackEntry())
    }

    func testJumpToHistoryContextWindow() throws {
        let store = try makeStore()
        var inserted: [ClipboardItem] = []
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        for idx in 0..<30 {
            let item = try store.capture(
                CapturedPayload(plainText: String(format: "history-item-%02d", idx), copiedAt: start.addingTimeInterval(Double(idx))),
                appendToStackIfEnabled: false
            )
            inserted.append(item)
        }
        store.flushPendingWrites()

        let target = inserted[15]
        let window = try XCTUnwrap(store.contextWindow(around: target.id, radius: 4))
        XCTAssertEqual(window.items.count, 9)
        XCTAssertEqual(window.selectedIndex, 4)
        XCTAssertEqual(window.items[window.selectedIndex].id, target.id)

        // Confirm returned window stays ordered consistently around the target
        let expectedIDs = Set(inserted[11...19].map(\.id))
        XCTAssertEqual(Set(window.items.map(\.id)), expectedIDs)
    }

    func testUpdateTextAndRenameItem() throws {
        let store = try makeStore()
        let original = try store.capture(CapturedPayload(plainText: "old draft text"), appendToStackIfEnabled: false)

        _ = try store.renameItem(itemID: original.id, title: "Release Note")
        let updated = try store.updateText(itemID: original.id, newText: "updated final release checklist")
        store.flushPendingWrites()

        XCTAssertEqual(updated.title, "Release Note")
        XCTAssertTrue(updated.preview.contains("checklist"))
        XCTAssertEqual(updated.charCount, "updated final release checklist".count)

        let materialized = try XCTUnwrap(store.materialize(itemID: original.id))
        XCTAssertEqual(materialized.plainText, "updated final release checklist")
        XCTAssertEqual(store.search(SearchQuery(text: "checklist")).map(\.id), [original.id])
        XCTAssertTrue(store.search(SearchQuery(text: "old")).isEmpty)
    }

    func testExportAndImportBackup() throws {
        let storeA = try makeStore(subdirectory: "store-a")
        let board = try storeA.createPinboard(name: "Reference", color: .teal)
        let itemText = try storeA.capture(CapturedPayload(plainText: "Backup verification text 剪贴板"), appendToStackIfEnabled: false)
        let itemCode = try storeA.capture(CapturedPayload(plainText: "let answer = 42"), appendToStackIfEnabled: false)
        try storeA.addItems([itemText.id], toPinboard: board.id)
        storeA.flushPendingWrites()

        let archiveURL = tempDirectory.appendingPathComponent("clipjet-backup.json")
        try storeA.exportBackup(to: archiveURL, includeImages: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveURL.path))

        let storeB = try makeStore(subdirectory: "store-b")
        _ = try storeB.importBackup(from: archiveURL)

        let boardsB = storeB.pinboards()
        XCTAssertEqual(boardsB.map(\.name), ["Reference"])

        let itemsB = storeB.search(SearchQuery(limit: 20))
        XCTAssertEqual(itemsB.count, 2)

        let restoredText = itemsB.first { $0.preview.contains("Backup verification") }
        XCTAssertNotNil(restoredText)
        XCTAssertTrue(restoredText?.isPinned ?? false)
        if let restoredText {
            XCTAssertEqual(storeB.materialize(itemID: restoredText.id)?.plainText, "Backup verification text 剪贴板")
        }

        let restoredCode = itemsB.first { $0.preview.contains("let answer = 42") }
        XCTAssertNotNil(restoredCode)
        _ = itemCode
    }

    func testHotIndexCapacityAndFallback() throws {
        let store = try makeStore(subdirectory: "tiny-hot", hotIndexCapacity: 5)
        var inserted: [ClipboardItem] = []
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        for idx in 0..<20 {
            let item = try store.capture(
                CapturedPayload(plainText: String(format: "history-entry-%02d", idx), copiedAt: start.addingTimeInterval(Double(idx))),
                appendToStackIfEnabled: false
            )
            inserted.append(item)
        }
        store.flushPendingWrites()

        let stats = store.stats()
        XCTAssertEqual(stats.totalItems, 20)
        XCTAssertLessThanOrEqual(stats.hotIndexCount, 5)

        // Oldest item is evicted from the hot index yet remains searchable and materializable via SQLite fallback
        let oldest = inserted[0]
        let hits = store.search(SearchQuery(text: "history-entry-00"))
        XCTAssertEqual(hits.map(\.id), [oldest.id])
        XCTAssertEqual(store.item(id: oldest.id)?.id, oldest.id)
        XCTAssertEqual(store.materialize(itemID: oldest.id)?.plainText, "history-entry-00")
    }

    func testDistinctSourceAppsCacheAndInvalidation() throws {
        let store = try makeStore(subdirectory: "source-apps-cache")
        XCTAssertTrue(store.distinctSourceApps().isEmpty)
        XCTAssertTrue(store.distinctSourceApps(limit: 0).isEmpty)

        let now = Date()
        let oldDate = now.addingTimeInterval(-60 * 86_400)

        let safari1 = try store.capture(
            CapturedPayload(plainText: "safari-1", sourceBundleID: "com.apple.Safari", sourceAppName: "Safari", copiedAt: now.addingTimeInterval(-30)),
            appendToStackIfEnabled: false
        )
        _ = try store.capture(
            CapturedPayload(plainText: "safari-2", sourceBundleID: "com.apple.Safari", sourceAppName: "Safari", copiedAt: now.addingTimeInterval(-20)),
            appendToStackIfEnabled: false
        )
        let xcode1 = try store.capture(
            CapturedPayload(plainText: "xcode-1", sourceBundleID: "com.apple.dt.Xcode", sourceAppName: "Xcode", copiedAt: now.addingTimeInterval(-10)),
            appendToStackIfEnabled: false
        )
        _ = try store.capture(
            CapturedPayload(plainText: "old-terminal", sourceBundleID: "com.apple.Terminal", sourceAppName: "Terminal", copiedAt: oldDate),
            appendToStackIfEnabled: false
        )

        // Smaller limit slices cleanly (Safari=2 first, then Terminal=1 before Xcode=1 alphabetically)
        // without truncating a subsequent wider query.
        let topTwo = store.distinctSourceApps(limit: 2)
        XCTAssertEqual(topTwo.map(\.bundleID), ["com.apple.Safari", "com.apple.Terminal"])
        XCTAssertEqual(topTwo.map(\.count), [2, 1])

        let allThree = store.distinctSourceApps(limit: 25)
        XCTAssertEqual(allThree.count, 3)
        XCTAssertEqual(allThree.first?.bundleID, "com.apple.Safari")
        XCTAssertEqual(allThree.first?.count, 2)

        // Capturing another item invalidates the cache immediately.
        _ = try store.capture(
            CapturedPayload(plainText: "xcode-2", sourceBundleID: "com.apple.dt.Xcode", sourceAppName: "Xcode", copiedAt: now),
            appendToStackIfEnabled: false
        )
        let afterCapture = store.distinctSourceApps(limit: 25)
        XCTAssertEqual(afterCapture.first(where: { $0.bundleID == "com.apple.dt.Xcode" })?.count, 2)

        // Deleting an item invalidates the cache.
        try store.deleteItems(ids: [safari1.id])
        let afterDelete = store.distinctSourceApps(limit: 25)
        XCTAssertEqual(afterDelete.first(where: { $0.bundleID == "com.apple.Safari" })?.count, 1)

        // Pruning expired items invalidates the cache and drops Terminal.
        var settings = store.settings()
        settings.retentionPolicy = .oneMonth
        store.replaceSettings(settings)
        let pruned = try store.pruneExpiredItems(now: now)
        XCTAssertEqual(pruned, 1)
        let afterPrune = store.distinctSourceApps(limit: 25)
        XCTAssertNil(afterPrune.first(where: { $0.bundleID == "com.apple.Terminal" }))
        XCTAssertEqual(afterPrune.count, 2)

        // Export before clear, then verify clearHistory and importBackup both invalidate cached facets.
        let backupURL = tempDirectory.appendingPathComponent("facets-backup.json")
        try store.exportBackup(to: backupURL, includeImages: false)

        try store.clearHistory(includePinned: true)
        XCTAssertTrue(store.distinctSourceApps(limit: 25).isEmpty)

        _ = try store.importBackup(from: backupURL)
        let afterImport = store.distinctSourceApps(limit: 25)
        XCTAssertEqual(afterImport.count, 2)
        XCTAssertEqual(afterImport.first(where: { $0.bundleID == "com.apple.dt.Xcode" })?.count, 2)
        _ = xcode1
    }

    func testPinboardsCacheInvalidationAcrossMutations() throws {
        let store = try makeStore(subdirectory: "pinboards-cache")
        XCTAssertTrue(store.pinboards().isEmpty)

        // Create, rename, and reorder must each invalidate the cached pinboards array.
        let boardA = try store.createPinboard(name: "Alpha", color: .blue)
        XCTAssertEqual(store.pinboards().map(\.name), ["Alpha"])

        let boardB = try store.createPinboard(name: "Beta", color: .green)
        XCTAssertEqual(store.pinboards().map(\.id), [boardA.id, boardB.id])

        _ = try store.renamePinboard(id: boardA.id, name: "Alpha Renamed", color: .purple)
        XCTAssertEqual(store.pinboards().first?.name, "Alpha Renamed")
        XCTAssertEqual(store.pinboards().first?.color, .purple)

        try store.reorderPinboards(orderedIDs: [boardB.id, boardA.id])
        XCTAssertEqual(store.pinboards().map(\.id), [boardB.id, boardA.id])

        // Membership changes update cached itemCount accurately.
        let item1 = try store.capture(CapturedPayload(plainText: "pinned-one"), appendToStackIfEnabled: false)
        let item2 = try store.capture(CapturedPayload(plainText: "pinned-two"), appendToStackIfEnabled: false)
        try store.addItems([item1.id, item2.id], toPinboard: boardA.id)
        XCTAssertEqual(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount, 2)

        // Capturing an unpinned item does not corrupt cached pinboard counts.
        _ = try store.capture(CapturedPayload(plainText: "unpinned-noise"), appendToStackIfEnabled: false)
        XCTAssertEqual(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount, 2)

        try store.removeItems([item1.id], fromPinboard: boardA.id)
        XCTAssertEqual(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount, 1)

        // Deleting a pinned item cascades into pinboard_items and must refresh cached itemCount.
        try store.deleteItems(ids: [item2.id])
        XCTAssertEqual(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount, 0)

        // Re-pin item1, then verify clearHistory(includePinned: false vs true) and importBackup.
        try store.addItems([item1.id], toPinboard: boardA.id)
        XCTAssertEqual(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount, 1)

        let backupURL = tempDirectory.appendingPathComponent("pinboards-backup.json")
        try store.exportBackup(to: backupURL, includeImages: false)

        try store.clearHistory(includePinned: false)
        XCTAssertEqual(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount, 1)

        try store.clearHistory(includePinned: true)
        XCTAssertEqual(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount, 0)

        try store.deletePinboard(id: boardB.id)
        XCTAssertEqual(store.pinboards().map(\.id), [boardA.id])

        // Importing the backup into a clean store invalidates its cached empty pinboards list.
        let restoredStore = try makeStore(subdirectory: "pinboards-cache-restored")
        XCTAssertTrue(restoredStore.pinboards().isEmpty)
        _ = try restoredStore.importBackup(from: backupURL)
        let restoredBoards = restoredStore.pinboards()
        XCTAssertEqual(Set(restoredBoards.map(\.name)), Set(["Alpha Renamed", "Beta"]))
        XCTAssertEqual(restoredBoards.first(where: { $0.name == "Alpha Renamed" })?.itemCount, 1)
    }

    func testSearchFiltersHotIndexAndSQLiteParity() throws {
        let hotStore = try makeStore(subdirectory: "parity-hot", hotIndexCapacity: 500)
        let coldStore = try makeStore(subdirectory: "parity-cold", hotIndexCapacity: 1)

        let now = Date()
        let oldDate = now.addingTimeInterval(-10 * 86_400)
        let longBody = Array(repeating: "line of diagnostic output for search parity", count: 15).joined(separator: "\n")

        for store in [hotStore, coldStore] {
            let board = try store.createPinboard(name: "Pinned", color: .indigo)
            let codeItem = try store.capture(
                CapturedPayload(
                    plainText: "func verifyParity() -> Bool { return true }",
                    sourceBundleID: "com.apple.dt.Xcode",
                    sourceAppName: "Xcode",
                    copiedAt: now.addingTimeInterval(-5)
                ),
                appendToStackIfEnabled: false
            )
            let oldSafari = try store.capture(
                CapturedPayload(
                    plainText: "https://example.com/archive/parity",
                    sourceBundleID: "com.apple.Safari",
                    sourceAppName: "Safari",
                    copiedAt: oldDate
                ),
                appendToStackIfEnabled: false
            )
            _ = try store.capture(
                CapturedPayload(
                    plainText: longBody,
                    sourceBundleID: "com.apple.Safari",
                    sourceAppName: "Safari",
                    copiedAt: now.addingTimeInterval(-2)
                ),
                appendToStackIfEnabled: false
            )
            try store.addItems([codeItem.id], toPinboard: board.id)

            // Case-insensitive bundle filter hits NOCASE index in SQLite and precomputed lowercase in HotIndex.
            let safariHits = store.search(SearchQuery(sourceBundleID: "COM.APPLE.SAFARI", limit: 20))
            XCTAssertEqual(safariHits.count, 2)

            // Type + dateRange filter returns only recent code items.
            let recentCode = store.search(SearchQuery(types: [.code], dateRange: .today, limit: 20))
            XCTAssertEqual(recentCode.map(\.id), [codeItem.id])

            // Pinboard + text search returns only matching pinned items via IN subquery / HotIndex.
            let pinnedMatch = store.search(SearchQuery(text: "verifyParity", pinboardID: board.id, limit: 20))
            XCTAssertEqual(pinnedMatch.map(\.id), [codeItem.id])

            // Pinned-only without pinboardID.
            let pinnedOnly = store.search(SearchQuery(pinnedOnly: true, limit: 20))
            XCTAssertEqual(pinnedOnly.map(\.id), [codeItem.id])

            _ = oldSafari
        }
    }

    func testMonotonicRecallAcrossTwoToThreeCharBoundary() throws {
        let hotStore = try makeStore(subdirectory: "mono-hot", hotIndexCapacity: 500)
        let coldStore = try makeStore(subdirectory: "mono-cold", hotIndexCapacity: 1)

        let payloads = [
            "func getAuthToken(for user: String) -> String { return user }",
            "let refresh_token_cache = [String: String]()",
            "const target = \"toaster_oven\"",
            "排查记录：剪贴板历史搜索单调性验证",
            "unrelated swift snippet without match"
        ]

        let baseTime = Date(timeIntervalSince1970: 1_700_100_000)
        for store in [hotStore, coldStore] {
            for (idx, text) in payloads.enumerated() {
                _ = try store.capture(
                    CapturedPayload(plainText: text, copiedAt: baseTime.addingTimeInterval(Double(idx * 10))),
                    appendToStackIfEnabled: false
                )
            }
            store.flushPendingWrites()
        }

        // Progressive ASCII infix queries on camelCase (`getAuthToken`) must stay strictly monotonic.
        let progressiveASCII = ["t", "to", "tok", "toke", "token"]
        for store in [hotStore, coldStore] {
            var previousIDs: Set<Int64>?
            for term in progressiveASCII {
                let hits = store.search(SearchQuery(text: term, limit: 50))
                let ids = Set(hits.map(\.id))
                XCTAssertTrue(
                    hits.contains(where: { $0.preview.contains("getAuthToken") }),
                    "Expected 'getAuthToken' to match query '\(term)'"
                )
                if let prev = previousIDs {
                    XCTAssertTrue(
                        ids.isSubset(of: prev),
                        "Expected results for '\(term)' to be a subset of the shorter prefix query"
                    )
                }
                previousIDs = ids
            }

            // Progressive CJK substring queries stay strictly monotonic across the 2->3 char boundary too.
            let progressiveCJK = ["剪", "剪贴", "剪贴板"]
            var prevCJK: Set<Int64>?
            for term in progressiveCJK {
                let hits = store.search(SearchQuery(text: term, limit: 50))
                let ids = Set(hits.map(\.id))
                XCTAssertEqual(hits.count, 1, "Expected 1 CJK hit for '\(term)'")
                if let prev = prevCJK {
                    XCTAssertTrue(ids.isSubset(of: prev))
                }
                prevCJK = ids
            }
        }

        // Exact order and result parity between HotIndex and SQLite FTS5/LIKE across every step.
        for term in progressiveASCII + ["getAuthToken", "refresh_token", "剪贴", "剪贴板"] {
            let hotPreviews = hotStore.search(SearchQuery(text: term, limit: 50)).map(\.preview)
            let coldPreviews = coldStore.search(SearchQuery(text: term, limit: 50)).map(\.preview)
            XCTAssertEqual(hotPreviews, coldPreviews, "HotIndex and SQLite diverged for '\(term)'")
        }
    }

    func testOversizedTextOver64KBIndexedPrefixAndFullMaterialize() throws {
        let hotStore = try makeStore(subdirectory: "large-hot", hotIndexCapacity: 500)
        let coldStore = try makeStore(subdirectory: "large-cold", hotIndexCapacity: 1)

        // >64KB ASCII payload with deep keyword inside first 64KB and tail marker beyond 64KB.
        let asciiHead = String(repeating: "a", count: 50_000)
        let asciiMid = " deepCamelCaseNeedle50KB "
        let asciiTail = String(repeating: "b", count: 25_000) + " TAIL_MARKER_BEYOND_64KB"
        let largeASCII = asciiHead + asciiMid + asciiTail
        XCTAssertGreaterThan(largeASCII.utf8.count, SQLiteDatabase.maxInlineTextBytes)

        // >64KB multi-byte UTF-8 payload (3-byte CJK + 4-byte emoji) straddling the 65,536-byte boundary.
        let cjkBlock = String(repeating: "汉", count: 18_000) // 54,000 UTF-8 bytes
        let cjkNeedle = " 边界检索关键词 "
        let emojiTail = String(repeating: "🚀", count: 5_000) + " END_EMOJI_TAIL" // 20,000+ UTF-8 bytes
        let largeUTF8 = cjkBlock + cjkNeedle + emojiTail
        XCTAssertGreaterThan(largeUTF8.utf8.count, SQLiteDatabase.maxInlineTextBytes)

        for store in [hotStore, coldStore] {
            let asciiItem = try store.capture(CapturedPayload(plainText: largeASCII), appendToStackIfEnabled: false)
            let utf8Item = try store.capture(CapturedPayload(plainText: largeUTF8), appendToStackIfEnabled: false)
            store.flushPendingWrites()

            XCTAssertNotNil(asciiItem.textBlobHash)
            XCTAssertNotNil(utf8Item.textBlobHash)

            // Search finds infix keyword deep inside first 64KB (well past 400-char preview).
            XCTAssertEqual(store.search(SearchQuery(text: "CamelCaseNeedle")).map(\.id), [asciiItem.id])
            XCTAssertEqual(store.search(SearchQuery(text: "边界检索关键词")).map(\.id), [utf8Item.id])

            // Materialize still reads the complete unmodified text from BlobStore.
            XCTAssertEqual(store.materialize(itemID: asciiItem.id)?.plainText, largeASCII)
            XCTAssertEqual(store.materialize(itemID: utf8Item.id)?.plainText, largeUTF8)

            // Renaming an oversized item must retain its indexed 64KB searchable prefix.
            _ = try store.renameItem(itemID: asciiItem.id, title: "Large Log")
            XCTAssertEqual(store.search(SearchQuery(text: "CamelCaseNeedle")).map(\.id), [asciiItem.id])
            XCTAssertEqual(store.search(SearchQuery(text: "Large Log")).map(\.id), [asciiItem.id])
        }
    }

    func testHotIndexRetainsFastPathAndParityWithLongAndOverflowItems() throws {
        let hotStore = try makeStore(subdirectory: "overflow-hot", hotIndexCapacity: 500)
        let coldStore = try makeStore(subdirectory: "overflow-cold", hotIndexCapacity: 1)

        // Medium item (>400 chars preview, <= 8KB HotIndex budget) + giant item (>8KB overflow probe).
        let mediumBody = String(repeating: "alpha ", count: 150) + "MEDIUM_DEEP_TOKEN " + String(repeating: "beta ", count: 50)
        let giantBody = String(repeating: "gamma ", count: 2_500) + "GIANT_OVERFLOW_TOKEN " + String(repeating: "delta ", count: 200)
        let baseTime = Date(timeIntervalSince1970: 1_700_200_000)

        for store in [hotStore, coldStore] {
            _ = try store.capture(CapturedPayload(plainText: "recent common match 1", copiedAt: baseTime.addingTimeInterval(10)), appendToStackIfEnabled: false)
            _ = try store.capture(CapturedPayload(plainText: mediumBody + " common", copiedAt: baseTime.addingTimeInterval(20)), appendToStackIfEnabled: false)
            _ = try store.capture(CapturedPayload(plainText: giantBody + " common", copiedAt: baseTime.addingTimeInterval(30)), appendToStackIfEnabled: false)
            _ = try store.capture(CapturedPayload(plainText: "recent common match 2", copiedAt: baseTime.addingTimeInterval(40)), appendToStackIfEnabled: false)
            store.flushPendingWrites()
        }

        for query in [
            SearchQuery(text: "MEDIUM_DEEP_TOKEN", limit: 20),
            SearchQuery(text: "GIANT_OVERFLOW_TOKEN", limit: 20),
            SearchQuery(text: "common", limit: 2, offset: 0),
            SearchQuery(text: "common", limit: 2, offset: 1),
            SearchQuery(text: "common", limit: 2, offset: 2)
        ] {
            let hotPreviews = hotStore.search(query).map(\.preview)
            let coldPreviews = coldStore.search(query).map(\.preview)
            XCTAssertEqual(hotPreviews, coldPreviews, "Mismatch for query '\(query.text)' offset=\(query.offset) limit=\(query.limit)")
        }
    }

    func testFirstLaunchFlagAndDefaultStackHotkeyCompatibility() throws {
        // Brand-new default shortcut avoids Chrome DevTools / VS Code Cmd+Shift+C conflict.
        XCTAssertEqual(HotkeyChord.defaultStackToggle.keyCode, 8)
        XCTAssertEqual(HotkeyChord.defaultStackToggle.carbonModifiers, 0x0100 | 0x0200 | 0x0800)
        XCTAssertEqual(HotkeyChord.defaultStackToggle.displayString, "⌘⌥⇧C")
        XCTAssertEqual(AppSettings().stackHotkey, .defaultStackToggle)

        // Fresh directory reports isFirstLaunch == true; reopening reports false.
        let freshDir = tempDirectory.appendingPathComponent("first-launch", isDirectory: true)
        let firstStore = try ClipJetStore(storageDirectory: freshDir, hotIndexCapacity: 50, asynchronousPersistence: false)
        XCTAssertTrue(firstStore.isFirstLaunch)
        XCTAssertEqual(firstStore.settings().stackHotkey, .defaultStackToggle)

        let secondStore = try ClipJetStore(storageDirectory: freshDir, hotIndexCapacity: 50, asynchronousPersistence: false)
        XCTAssertFalse(secondStore.isFirstLaunch)

        // Pre-existing settings.json with legacy Cmd+Shift+C must deserialize without breaking user overrides.
        let legacyDir = tempDirectory.appendingPathComponent("legacy-settings", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyJSON = """
        {
          "stackHotkey": {
            "keyCode": 8,
            "carbonModifiers": 768,
            "displayString": "⌘⇧C"
          }
        }
        """
        try Data(legacyJSON.utf8).write(to: legacyDir.appendingPathComponent("settings.json"))

        let legacyStore = try ClipJetStore(storageDirectory: legacyDir, hotIndexCapacity: 50, asynchronousPersistence: false)
        XCTAssertFalse(legacyStore.isFirstLaunch)
        XCTAssertEqual(legacyStore.settings().stackHotkey.displayString, "⌘⇧C")
        XCTAssertEqual(legacyStore.settings().stackHotkey.carbonModifiers, 0x0100 | 0x0200)
        XCTAssertEqual(legacyStore.settings().shelfHotkey, .defaultShelf)
        XCTAssertEqual(legacyStore.settings().shelfScreenMode, .mouse)
    }

    /// Verifies `ShelfScreenMode` defaults, Codable round-trip, and fallback for legacy `settings.json` files.
    func testShelfScreenModeDefaultsAndLegacyJSONCompatibility() throws {
        // Default configuration positions the shelf on the screen containing the mouse cursor.
        XCTAssertEqual(ShelfScreenMode.allCases, [.mouse, .focusedWindow])
        XCTAssertFalse(ShelfScreenMode.mouse.displayName.isEmpty)
        XCTAssertFalse(ShelfScreenMode.focusedWindow.displayName.isEmpty)
        XCTAssertEqual(AppSettings().shelfScreenMode, .mouse)

        // Explicit `.focusedWindow` persists cleanly across JSON encode/decode.
        var custom = AppSettings()
        custom.shelfScreenMode = .focusedWindow
        let encoded = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(AppSettings.self, from: encoded)
        XCTAssertEqual(roundTripped.shelfScreenMode, .focusedWindow)

        // Legacy JSON missing `shelfScreenMode` decodes without error and falls back to `.mouse`.
        let legacyJSON = """
        {
          "shelfEdge": "top",
          "language": "zhHans"
        }
        """
        let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.shelfEdge, .top)
        XCTAssertEqual(decodedLegacy.language, .zhHans)
        XCTAssertEqual(decodedLegacy.shelfScreenMode, .mouse)
    }
}
