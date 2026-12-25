import ClipJetCore
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// Isolated unit and integration test suite covering `ClipJetCore` classification, privacy,
/// search parsing, blob deduplication/GC, SQLite persistence, pinboards, Paste Stack, backups,
/// and hot-index fallback semantics.
@Suite("ClipJetCore Unit & Integration Tests")
struct ClipJetCoreTests {
    /// Creates an isolated temporary directory for a single test case.
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipJetCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Creates an isolated synchronous `ClipJetStore` rooted under `tempDirectory`.
    private func makeStore(in tempDirectory: URL, subdirectory: String = "store", hotIndexCapacity: Int = 500) throws -> ClipJetStore {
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

    @Test func testContentClassifierAllTypes() {
        // URL + domain extraction
        let linkPayload = CapturedPayload(plainText: "https://example.com/docs/clipjet?ref=test")
        #expect(ContentClassifier.classify(payload: linkPayload).type == .link)
        #expect(ContentClassifier.domain(from: "https://example.com/docs/clipjet?ref=test") == "example.com")

        // Color detection and format conversions across HEX, RGB, and HSL inputs
        let hexPayload = CapturedPayload(plainText: "#3B82F6")
        let rgbPayload = CapturedPayload(plainText: "rgb(59, 130, 246)")
        let hslPayload = CapturedPayload(plainText: "hsl(217, 91%, 60%)")
        #expect(ContentClassifier.classify(payload: hexPayload).type == .color)
        #expect(ContentClassifier.classify(payload: rgbPayload).type == .color)
        #expect(ContentClassifier.classify(payload: hslPayload).type == .color)

        let parsedHex = ContentClassifier.parseColor("#3B82F6")
        #expect(parsedHex != nil)
        #expect(parsedHex?.hexString == "#3B82F6")
        #expect(parsedHex?.cssRGBString == "rgb(59, 130, 246)")
        #expect(parsedHex?.cssHSLString == "hsl(217, 91%, 60%)")

        let parsedRGB = ContentClassifier.parseColor("rgb(59, 130, 246)")
        #expect(parsedRGB?.hexString == "#3B82F6")

        let parsedHSL = ContentClassifier.parseColor("hsl(217, 91%, 60%)")
        #expect(parsedHSL != nil)
        if let parsedHSL {
            #expect(abs(parsedHSL.red - 59.0 / 255.0) <= 0.02)
            #expect(abs(parsedHSL.green - 130.0 / 255.0) <= 0.02)
            #expect(abs(parsedHSL.blue - 246.0 / 255.0) <= 0.02)
        }

        // Code detection across Swift, JSON, and SQL snippets
        let swiftPayload = CapturedPayload(plainText: "func greet(name: String) -> String {\n    return \"Hello, \\(name)\"\n}")
        let jsonPayload = CapturedPayload(plainText: "{\"name\": \"clipjet\", \"localOnly\": true}")
        let sqlPayload = CapturedPayload(plainText: "SELECT id, preview FROM items WHERE id = 42 ORDER BY last_copied_at DESC;")
        #expect(ContentClassifier.classify(payload: swiftPayload).type == .code)
        #expect(ContentClassifier.classify(payload: jsonPayload).type == .code)
        #expect(ContentClassifier.classify(payload: sqlPayload).type == .code)

        // File URLs
        let filePayload = CapturedPayload(filePaths: ["/tmp/clipjet-sample.txt"])
        #expect(ContentClassifier.classify(payload: filePayload).type == .file)

        // Rich text (RTF payload alongside plain text)
        let rtfSample = Data("{\\rtf1\\ansi Hello}".utf8)
        let richPayload = CapturedPayload(plainText: "Hello", rtfData: rtfSample)
        #expect(ContentClassifier.classify(payload: richPayload).type == .richText)

        // Plain text fallback
        let textPayload = CapturedPayload(plainText: "Quick reminder to buy coffee beans tomorrow morning.")
        #expect(ContentClassifier.classify(payload: textPayload).type == .text)

        // Shell command wrapped in Chromium/Electron boilerplate HTML must classify as .code, not .richText.
        let wrapperHTML = Data("<meta charset=\"utf-8\"><span style=\"color: rgb(255,255,255);\">wrapped</span>".utf8)
        let shellPayload = CapturedPayload(
            plainText: "cp -R /Users/jensen/Documents/code/person/clipjet/dist/ClipJet.app /Applications/ && open /Applications/ClipJet.app",
            htmlData: wrapperHTML
        )
        #expect(ContentClassifier.classify(payload: shellPayload).type == .code)

        // Markdown table wrapped in Obsidian boilerplate HTML must classify as .code (monospace), not .richText.
        let mdTablePayload = CapturedPayload(
            plainText: "| 文档版本 | 作者 | 编写时间 |\n| -------- | ---- | -------- |\n| v1.0 | Jensen | 2026-12-22 |",
            htmlData: wrapperHTML
        )
        #expect(ContentClassifier.classify(payload: mdTablePayload).type == .code)

        // Markdown prose wrapped in boilerplate HTML must stay .text, not .richText.
        let mdProsePayload = CapturedPayload(
            plainText: "# Release Checklist\n- [x] Verify build\n- [ ] Ship update",
            htmlData: wrapperHTML
        )
        #expect(ContentClassifier.classify(payload: mdProsePayload).type == .text)

        // Plain cookie/text wrapped in boilerplate <span> HTML must stay .text, not .richText.
        let cookiePayload = CapturedPayload(
            plainText: "cookie username_encode=abc; TB_GTA=xyz",
            htmlData: wrapperHTML
        )
        #expect(ContentClassifier.classify(payload: cookiePayload).type == .text)

        // Natural English sentences starting with verbs like "open" or "cat" must stay .text.
        let proseOpen = CapturedPayload(plainText: "open the door when you arrive tonight")
        #expect(ContentClassifier.classify(payload: proseOpen).type == .text)

        // Genuine semantic HTML formatting (bold + link) remains .richText.
        let semanticHTML = Data("<p>Hello <b>world</b> and <a href=\"https://example.com\">docs</a></p>".utf8)
        let realRichPayload = CapturedPayload(plainText: "Hello world and docs", htmlData: semanticHTML)
        #expect(ContentClassifier.classify(payload: realRichPayload).type == .richText)

        // Multi-line Java enum constant and Java/Kotlin/Swift/JS constructor invocations must classify as .code.
        let javaEnumConstant = """
        IOTDA_CONFIG_GROUP(
         "iotda_config_group",
         ValueType.STRING,
         "default",
         "...")
        """
        #expect(ContentClassifier.classify(payload: CapturedPayload(plainText: javaEnumConstant)).type == .code)

        let javaEnumWithTrailingComma = """
        IOTDA_CONFIG_GROUP(
            "iotda_config_group",
            ValueType.STRING,
            "default",
            "配置组"
        ),
        """
        #expect(ContentClassifier.classify(payload: CapturedPayload(plainText: javaEnumWithTrailingComma)).type == .code)

        let swiftConstructor = """
        ClipJetItem(
            id: UUID(),
            type: .code,
            preview: "sample"
        )
        """
        #expect(ContentClassifier.classify(payload: CapturedPayload(plainText: swiftConstructor)).type == .code)

        let kotlinConstructor = """
        UserConfig(
            id = "cfg-1",
            role = UserRole.ADMIN,
            enabled = true
        )
        """
        #expect(ContentClassifier.classify(payload: CapturedPayload(plainText: kotlinConstructor)).type == .code)

        let jsInvocation = """
        createClient(
          "https://api.example.com",
          RetryPolicy.EXPONENTIAL,
          3000
        )
        """
        #expect(ContentClassifier.classify(payload: CapturedPayload(plainText: jsInvocation)).type == .code)

        // Parenthesized prose must not be misclassified as .code.
        let proseParens = "Note(\nfirst item,\nsecond item,\nthird item)"
        #expect(ContentClassifier.classify(payload: CapturedPayload(plainText: proseParens)).type == .text)
        let proseChinese = "项目同步说明（第一阶段）\n请在周五前确认预算与排期。"
        #expect(ContentClassifier.classify(payload: CapturedPayload(plainText: proseChinese)).type == .text)

        // Public Markdown helper
        #expect(ContentClassifier.looksLikeMarkdown("# Release Checklist\n- [x] Verify build"))
        #expect(ContentClassifier.looksLikeMarkdown("| Col A | Col B |\n| --- | --- |\n| 1 | 2 |"))
        #expect(!ContentClassifier.looksLikeMarkdown("Quick reminder to buy coffee beans tomorrow morning."))
    }

    @Test func testDetectCodeLanguageLabelsAndBoundaries() {
        let javaEnum = """
        IOTDA_CONFIG_GROUP(
         "iotda_config_group",
         ValueType.STRING,
         "default",
         "...")
        """
        #expect(ContentClassifier.detectCodeLanguage(javaEnum) == "JAVA")
        #expect(
            ContentClassifier.detectCodeLanguage("public class Demo {\n    public static void main(String[] args) {\n        System.out.println(\"ok\");\n    }\n}") == "JAVA"
        )

        #expect(
            ContentClassifier.detectCodeLanguage("SELECT id, preview FROM items WHERE status = 'active' ORDER BY id DESC;") == "SQL"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("import Foundation\nlet sql = \"SELECT id FROM items WHERE id = 1\"") == "SWIFT"
        )

        #expect(
            ContentClassifier.detectCodeLanguage("func greet(name: String) -> String {\n    return \"Hello, \\(name)\"\n}") == "SWIFT"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("export interface ClipItem {\n  id: string;\n  pinned: boolean;\n}") == "TS"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("export const format = (name) => console.log(`Hi ${name}`);") == "JS"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("from pathlib import Path\n\ndef load_text(path: Path) -> str:\n    return path.read_text()") == "PYTHON"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("package main\n\nimport \"fmt\"\n\nfunc main() {\n    fmt.Println(\"clipjet\")\n}") == "GO"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("fn main() {\n    let mut count = 0;\n    println!(\"{}\", count);\n}") == "RUST"
        )

        #expect(
            ContentClassifier.detectCodeLanguage("cp -R /Users/jensen/dist/ClipJet.app /Applications/ && open /Applications/ClipJet.app") == "SHELL"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("{\"name\": \"clipjet\", \"localOnly\": true}") == "JSON"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("<?xml version=\"1.0\"?>\n<config><item id=\"1\"/></config>") == "XML"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("services:\n  web:\n    image: nginx:alpine\n    ports:\n      - \"8080:80\"") == "YAML"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("| 文档版本 | 作者 |\n| --- | --- |\n| v1.0 | Jensen |") == "MD"
        )
        #expect(
            ContentClassifier.detectCodeLanguage("# Release Checklist\n- [x] Verify build\n- [ ] Ship update") == "MD"
        )

        #expect(ContentClassifier.detectCodeLanguage("open the door when you arrive tonight") == nil)
        #expect(ContentClassifier.detectCodeLanguage("Quick reminder to buy coffee beans tomorrow morning.") == nil)
        #expect(ContentClassifier.detectCodeLanguage("x = 42") == nil)
    }

    @Test func testPrivacyRulesConcealedAndExcludedApps() {
        var settings = AppSettings(
            ignoreSensitiveMarkers: true,
            ignorePasswordManagers: true,
            excludedApps: [ExcludedApp(bundleID: "com.example.secret", displayName: "Secret Notes")]
        )

        let concealedType = PrivacyRules.concealedPasteboardTypes.first ?? "org.nspasteboard.ConcealedType"
        #expect(
            PrivacyRules.shouldIgnore(
                bundleID: "com.apple.Safari",
                pasteboardTypes: [concealedType],
                settings: settings
            )
        )

        #expect(!PrivacyRules.defaultExcludedApps().isEmpty)
        let passwordManagerID = PrivacyRules.defaultExcludedBundleIDs.first ?? "com.1password.1password"
        #expect(
            PrivacyRules.shouldIgnore(
                bundleID: passwordManagerID,
                pasteboardTypes: ["public.utf8-plain-text"],
                settings: settings
            )
        )

        #expect(
            PrivacyRules.shouldIgnore(
                bundleID: "com.example.secret",
                pasteboardTypes: ["public.utf8-plain-text"],
                settings: settings
            )
        )

        settings.ignoreSensitiveMarkers = false
        settings.ignorePasswordManagers = false
        #expect(
            !PrivacyRules.shouldIgnore(
                bundleID: "com.apple.Safari",
                pasteboardTypes: [concealedType],
                settings: settings
            )
        )
        #expect(
            !PrivacyRules.shouldIgnore(
                bundleID: passwordManagerID,
                pasteboardTypes: ["public.utf8-plain-text"],
                settings: settings
            )
        )
        #expect(
            PrivacyRules.shouldIgnore(
                bundleID: "com.example.secret",
                pasteboardTypes: ["public.utf8-plain-text"],
                settings: settings
            )
        )
    }

    @Test func testSearchQueryParserInlineDirectives() {
        let parsed = SearchQueryParser.parse("type:code app:Safari date:today auth token")
        #expect(parsed.types == [.code])
        #expect(parsed.sourceAppQuery == "Safari")
        #expect(parsed.dateRange == .today)
        #expect(parsed.text == "auth token")

        let pinned = SearchQueryParser.parse("is:pinned when:week https://example.com")
        #expect(pinned.pinnedOnly)
        #expect(pinned.dateRange == .last7Days)
        #expect(pinned.text == "https://example.com")

        // Quoted source-app values preserve spaces inside app names (e.g. `app:"ego lite"`).
        let quotedDouble = SearchQueryParser.parse("app:\"ego lite\" type:code alert")
        #expect(quotedDouble.sourceAppQuery == "ego lite")
        #expect(quotedDouble.types == [.code])
        #expect(quotedDouble.text == "alert")

        let quotedSingle = SearchQueryParser.parse("app:'Google Chrome' date:7d")
        #expect(quotedSingle.sourceAppQuery == "Google Chrome")
        #expect(quotedSingle.dateRange == .last7Days)
        #expect(quotedSingle.text == "")
    }

    @Test func testBlobStoreDedupThumbnailAndGC() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let blobRoot = tempDirectory.appendingPathComponent("blobs", isDirectory: true)
        let blobStore = try BlobStore(rootURL: blobRoot)

        let imageData = try makePNGData(width: 160, height: 120)
        let hash1 = try blobStore.writeBlob(imageData, fileExtension: "png")
        let hash2 = try blobStore.writeBlob(imageData, fileExtension: "png")
        #expect(hash1 == hash2)
        #expect(blobStore.readBlob(hash: hash1, fileExtension: "png") == imageData)

        let thumbResult = blobStore.writeThumbnail(from: imageData, hash: hash1, maxPixelSize: 80)
        #expect(thumbResult.thumbnailHash != nil)
        #expect(thumbResult.width == 160)
        #expect(thumbResult.height == 120)
        let thumbHash = try #require(thumbResult.thumbnailHash)
        let thumbData = try #require(blobStore.readThumbnail(hash: thumbHash))
        let dims = try #require(imageDimensions(data: thumbData))
        #expect(max(dims.width, dims.height) <= 80)
        #expect(dims.width > 0)
        #expect(dims.height > 0)

        let orphanData = try makePNGData(width: 1, height: 1, r: 1, g: 0, b: 0)
        let orphanHash = try blobStore.writeBlob(orphanData, fileExtension: "png")
        #expect(orphanHash != hash1)
        #expect(blobStore.readBlob(hash: orphanHash, fileExtension: "png") != nil)

        let usageBeforeGC = blobStore.diskUsage()
        blobStore.removeUnreferenced(keepHashes: [hash1], keepThumbHashes: [thumbHash])
        let usageAfterGC = blobStore.diskUsage()

        #expect(blobStore.readBlob(hash: hash1, fileExtension: "png") != nil)
        #expect(blobStore.readBlob(hash: orphanHash, fileExtension: "png") == nil)
        #expect(usageAfterGC.blobBytes < usageBeforeGC.blobBytes)
    }

    @Test func testStoreCaptureDedupAndBumpToTop() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try makeStore(in: tempDirectory)
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = t1.addingTimeInterval(60)
        let t3 = t1.addingTimeInterval(120)

        let first = try store.capture(CapturedPayload(plainText: "alpha snippet", copiedAt: t1), appendToStackIfEnabled: false)
        let second = try store.capture(CapturedPayload(plainText: "beta snippet", copiedAt: t2), appendToStackIfEnabled: false)
        let duplicate = try store.capture(CapturedPayload(plainText: "alpha snippet", copiedAt: t3), appendToStackIfEnabled: false)
        store.flushPendingWrites()

        #expect(duplicate.id == first.id)
        #expect(duplicate.copyCount == 2)
        #expect(abs(duplicate.lastCopiedAt.timeIntervalSince1970 - t3.timeIntervalSince1970) <= 0.01)

        let results = store.search(SearchQuery(limit: 10))
        #expect(results.count == 2)
        #expect(results.first?.id == first.id)
        #expect(results.last?.id == second.id)
    }

    @Test func testHybridSearchASCIIAndCJK() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let defaultStore = try makeStore(in: tempDirectory, subdirectory: "hybrid-hot", hotIndexCapacity: 500)
        let tinyStore = try makeStore(in: tempDirectory, subdirectory: "hybrid-cold", hotIndexCapacity: 2)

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
            let ftsHits = store.search(SearchQuery(text: "concurrency"))
            #expect(ftsHits.count == 1)
            #expect(ftsHits[0].preview.contains("Swift concurrency"))

            let prefixHits = store.search(SearchQuery(text: "index"))
            #expect(prefixHits.count == 1)
            #expect(prefixHits[0].preview.contains("SQLite FTS5"))

            let cjkClipHits = store.search(SearchQuery(text: "剪贴板"))
            #expect(cjkClipHits.count == 1)
            #expect(cjkClipHits[0].preview.contains("剪贴板"))

            let cjkBudgetHits = store.search(SearchQuery(text: "预算"))
            #expect(cjkBudgetHits.count == 1)
            #expect(cjkBudgetHits[0].preview.contains("预算"))
        }
    }

    @Test func testPinboardsCRUDAndPruningExemption() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try makeStore(in: tempDirectory)
        var settings = store.settings()
        settings.retentionPolicy = .oneMonth
        store.replaceSettings(settings)

        let boardA = try store.createPinboard(name: "Work", color: .indigo)
        let boardB = try store.createPinboard(name: "Temp", color: .orange)
        _ = try store.renamePinboard(id: boardA.id, name: "Work Core", color: .purple)
        try store.reorderPinboards(orderedIDs: [boardB.id, boardA.id])
        var boards = store.pinboards()
        #expect(boards.map(\.id) == [boardB.id, boardA.id])
        #expect(boards.last?.name == "Work Core")
        #expect(boards.last?.color == .purple)

        try store.deletePinboard(id: boardB.id)
        boards = store.pinboards()
        #expect(boards.map(\.id) == [boardA.id])

        let now = Date()
        let oldDate = now.addingTimeInterval(-60 * 86_400)
        let oldUnpinned = try store.capture(CapturedPayload(plainText: "old disposable note", copiedAt: oldDate), appendToStackIfEnabled: false)
        let oldPinned = try store.capture(CapturedPayload(plainText: "old permanent reference", copiedAt: oldDate), appendToStackIfEnabled: false)
        try store.addItems([oldPinned.id], toPinboard: boardA.id)

        let prunedCount = try store.pruneExpiredItems(now: now)
        #expect(prunedCount == 1)
        #expect(store.item(id: oldUnpinned.id) == nil)

        let survivor = store.item(id: oldPinned.id)
        #expect(survivor != nil)
        #expect(survivor?.pinboardIDs.contains(boardA.id) == true)
    }

    @Test func testPasteStackFIFOAndLIFOAndReorder() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try makeStore(in: tempDirectory)
        let item1 = try store.capture(CapturedPayload(plainText: "stack-one"), appendToStackIfEnabled: false)
        let item2 = try store.capture(CapturedPayload(plainText: "stack-two"), appendToStackIfEnabled: false)
        let item3 = try store.capture(CapturedPayload(plainText: "stack-three"), appendToStackIfEnabled: false)

        let entry1 = try store.pushToStack(itemID: item1.id)
        let entry2 = try store.pushToStack(itemID: item2.id)
        let entry3 = try store.pushToStack(itemID: item3.id)

        // Reorder and verify persisted order in FIFO mode
        try store.reorderStack(orderedEntryIDs: [entry3.id, entry1.id, entry2.id])
        #expect(store.stackEntries().map(\.id) == [entry3.id, entry1.id, entry2.id])

        // FIFO pop follows explicit reordered sequence
        var settings = store.settings()
        settings.stackLIFO = false
        store.replaceSettings(settings)
        #expect(try store.popNextStackEntry()?.item.id == item3.id)
        #expect(try store.popNextStackEntry()?.item.id == item1.id)
        #expect(try store.popNextStackEntry()?.item.id == item2.id)
        #expect(try store.popNextStackEntry() == nil)

        // LIFO returns execution order (newest first at index 0) and pops newest first
        settings.stackLIFO = true
        store.replaceSettings(settings)
        let lifo1 = try store.pushToStack(itemID: item1.id)
        let lifo2 = try store.pushToStack(itemID: item2.id)
        let lifo3 = try store.pushToStack(itemID: item3.id)
        #expect(store.stackEntries().map(\.id) == [lifo3.id, lifo2.id, lifo1.id])
        #expect(try store.popNextStackEntry()?.item.id == item3.id)
        #expect(try store.popNextStackEntry()?.item.id == item2.id)
        #expect(try store.popNextStackEntry()?.item.id == item1.id)
        #expect(try store.popNextStackEntry() == nil)
    }

    @Test func testJumpToHistoryContextWindow() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try makeStore(in: tempDirectory)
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
        let window = try #require(store.contextWindow(around: target.id, radius: 4))
        #expect(window.items.count == 9)
        #expect(window.selectedIndex == 4)
        #expect(window.items[window.selectedIndex].id == target.id)

        let expectedIDs = Set(inserted[11...19].map(\.id))
        #expect(Set(window.items.map(\.id)) == expectedIDs)
    }

    @Test func testUpdateTextAndRenameItem() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try makeStore(in: tempDirectory)
        let original = try store.capture(CapturedPayload(plainText: "old draft text"), appendToStackIfEnabled: false)

        _ = try store.renameItem(itemID: original.id, title: "Release Note")
        let updated = try store.updateText(itemID: original.id, newText: "updated final release checklist")
        store.flushPendingWrites()

        #expect(updated.title == "Release Note")
        #expect(updated.preview.contains("checklist"))
        #expect(updated.charCount == "updated final release checklist".count)

        let materialized = try #require(store.materialize(itemID: original.id))
        #expect(materialized.plainText == "updated final release checklist")
        #expect(store.search(SearchQuery(text: "checklist")).map(\.id) == [original.id])
        #expect(store.search(SearchQuery(text: "old")).isEmpty)
    }

    @Test func testExportAndImportBackup() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let storeA = try makeStore(in: tempDirectory, subdirectory: "store-a")
        let board = try storeA.createPinboard(name: "Reference", color: .teal)
        let itemText = try storeA.capture(CapturedPayload(plainText: "Backup verification text 剪贴板"), appendToStackIfEnabled: false)
        let itemCode = try storeA.capture(CapturedPayload(plainText: "let answer = 42"), appendToStackIfEnabled: false)
        try storeA.addItems([itemText.id], toPinboard: board.id)
        storeA.flushPendingWrites()

        let archiveURL = tempDirectory.appendingPathComponent("clipjet-backup.json")
        try storeA.exportBackup(to: archiveURL, includeImages: true)
        #expect(FileManager.default.fileExists(atPath: archiveURL.path))

        let storeB = try makeStore(in: tempDirectory, subdirectory: "store-b")
        _ = try storeB.importBackup(from: archiveURL)

        let boardsB = storeB.pinboards()
        #expect(boardsB.map(\.name) == ["Reference"])

        let itemsB = storeB.search(SearchQuery(limit: 20))
        #expect(itemsB.count == 2)

        let restoredText = try #require(itemsB.first { $0.preview.contains("Backup verification") })
        #expect(restoredText.isPinned)
        #expect(storeB.materialize(itemID: restoredText.id)?.plainText == "Backup verification text 剪贴板")

        let restoredCode = itemsB.first { $0.preview.contains("let answer = 42") }
        #expect(restoredCode != nil)
        _ = itemCode
    }

    @Test func testHotIndexCapacityAndFallback() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try makeStore(in: tempDirectory, subdirectory: "tiny-hot", hotIndexCapacity: 5)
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
        #expect(stats.totalItems == 20)
        #expect(stats.hotIndexCount <= 5)

        let oldest = inserted[0]
        let hits = store.search(SearchQuery(text: "history-entry-00"))
        #expect(hits.map(\.id) == [oldest.id])
        #expect(store.item(id: oldest.id)?.id == oldest.id)
        #expect(store.materialize(itemID: oldest.id)?.plainText == "history-entry-00")
    }

    @Test func testDistinctSourceAppsCacheAndInvalidation() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try makeStore(in: tempDirectory, subdirectory: "source-apps-cache")
        #expect(store.distinctSourceApps().isEmpty)
        #expect(store.distinctSourceApps(limit: 0).isEmpty)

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

        let topTwo = store.distinctSourceApps(limit: 2)
        #expect(topTwo.map(\.bundleID) == ["com.apple.Safari", "com.apple.Terminal"])
        #expect(topTwo.map(\.count) == [2, 1])

        let allThree = store.distinctSourceApps(limit: 25)
        #expect(allThree.count == 3)
        #expect(allThree.first?.bundleID == "com.apple.Safari")
        #expect(allThree.first?.count == 2)

        _ = try store.capture(
            CapturedPayload(plainText: "xcode-2", sourceBundleID: "com.apple.dt.Xcode", sourceAppName: "Xcode", copiedAt: now),
            appendToStackIfEnabled: false
        )
        let afterCapture = store.distinctSourceApps(limit: 25)
        #expect(afterCapture.first(where: { $0.bundleID == "com.apple.dt.Xcode" })?.count == 2)

        try store.deleteItems(ids: [safari1.id])
        let afterDelete = store.distinctSourceApps(limit: 25)
        #expect(afterDelete.first(where: { $0.bundleID == "com.apple.Safari" })?.count == 1)

        var settings = store.settings()
        settings.retentionPolicy = .oneMonth
        store.replaceSettings(settings)
        let pruned = try store.pruneExpiredItems(now: now)
        #expect(pruned == 1)
        let afterPrune = store.distinctSourceApps(limit: 25)
        #expect(afterPrune.first(where: { $0.bundleID == "com.apple.Terminal" }) == nil)
        #expect(afterPrune.count == 2)

        let backupURL = tempDirectory.appendingPathComponent("facets-backup.json")
        try store.exportBackup(to: backupURL, includeImages: false)

        try store.clearHistory(includePinned: true)
        #expect(store.distinctSourceApps(limit: 25).isEmpty)

        _ = try store.importBackup(from: backupURL)
        let afterImport = store.distinctSourceApps(limit: 25)
        #expect(afterImport.count == 2)
        #expect(afterImport.first(where: { $0.bundleID == "com.apple.dt.Xcode" })?.count == 2)
        _ = xcode1
    }

    @Test func testPinboardsCacheInvalidationAcrossMutations() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = try makeStore(in: tempDirectory, subdirectory: "pinboards-cache")
        #expect(store.pinboards().isEmpty)

        let boardA = try store.createPinboard(name: "Alpha", color: .blue)
        #expect(store.pinboards().map(\.name) == ["Alpha"])

        let boardB = try store.createPinboard(name: "Beta", color: .green)
        #expect(store.pinboards().map(\.id) == [boardA.id, boardB.id])

        _ = try store.renamePinboard(id: boardA.id, name: "Alpha Renamed", color: .purple)
        #expect(store.pinboards().first?.name == "Alpha Renamed")
        #expect(store.pinboards().first?.color == .purple)

        try store.reorderPinboards(orderedIDs: [boardB.id, boardA.id])
        #expect(store.pinboards().map(\.id) == [boardB.id, boardA.id])

        let item1 = try store.capture(CapturedPayload(plainText: "pinned-one"), appendToStackIfEnabled: false)
        let item2 = try store.capture(CapturedPayload(plainText: "pinned-two"), appendToStackIfEnabled: false)
        try store.addItems([item1.id, item2.id], toPinboard: boardA.id)
        #expect(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount == 2)

        _ = try store.capture(CapturedPayload(plainText: "unpinned-noise"), appendToStackIfEnabled: false)
        #expect(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount == 2)

        try store.removeItems([item1.id], fromPinboard: boardA.id)
        #expect(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount == 1)

        try store.deleteItems(ids: [item2.id])
        #expect(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount == 0)

        try store.addItems([item1.id], toPinboard: boardA.id)
        #expect(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount == 1)

        let backupURL = tempDirectory.appendingPathComponent("pinboards-backup.json")
        try store.exportBackup(to: backupURL, includeImages: false)

        try store.clearHistory(includePinned: false)
        #expect(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount == 1)

        try store.clearHistory(includePinned: true)
        #expect(store.pinboards().first(where: { $0.id == boardA.id })?.itemCount == 0)

        try store.deletePinboard(id: boardB.id)
        #expect(store.pinboards().map(\.id) == [boardA.id])

        let restoredStore = try makeStore(in: tempDirectory, subdirectory: "pinboards-cache-restored")
        #expect(restoredStore.pinboards().isEmpty)
        _ = try restoredStore.importBackup(from: backupURL)
        let restoredBoards = restoredStore.pinboards()
        #expect(Set(restoredBoards.map(\.name)) == Set(["Alpha Renamed", "Beta"]))
        #expect(restoredBoards.first(where: { $0.name == "Alpha Renamed" })?.itemCount == 1)
    }

    @Test func testSearchFiltersHotIndexAndSQLiteParity() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let hotStore = try makeStore(in: tempDirectory, subdirectory: "parity-hot", hotIndexCapacity: 500)
        let coldStore = try makeStore(in: tempDirectory, subdirectory: "parity-cold", hotIndexCapacity: 1)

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

            let safariHits = store.search(SearchQuery(sourceBundleID: "COM.APPLE.SAFARI", limit: 20))
            #expect(safariHits.count == 2)

            let recentCode = store.search(SearchQuery(types: [.code], dateRange: .today, limit: 20))
            #expect(recentCode.map(\.id) == [codeItem.id])

            let pinnedMatch = store.search(SearchQuery(text: "verifyParity", pinboardID: board.id, limit: 20))
            #expect(pinnedMatch.map(\.id) == [codeItem.id])

            let pinnedOnly = store.search(SearchQuery(pinnedOnly: true, limit: 20))
            #expect(pinnedOnly.map(\.id) == [codeItem.id])

            _ = oldSafari
        }
    }

    @Test func testMonotonicRecallAcrossTwoToThreeCharBoundary() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let hotStore = try makeStore(in: tempDirectory, subdirectory: "mono-hot", hotIndexCapacity: 500)
        let coldStore = try makeStore(in: tempDirectory, subdirectory: "mono-cold", hotIndexCapacity: 1)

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

        let progressiveASCII = ["t", "to", "tok", "toke", "token"]
        for store in [hotStore, coldStore] {
            var previousIDs: Set<Int64>?
            for term in progressiveASCII {
                let hits = store.search(SearchQuery(text: term, limit: 50))
                let ids = Set(hits.map(\.id))
                #expect(hits.contains(where: { $0.preview.contains("getAuthToken") }))
                if let prev = previousIDs {
                    #expect(ids.isSubset(of: prev))
                }
                previousIDs = ids
            }

            let progressiveCJK = ["剪", "剪贴", "剪贴板"]
            var prevCJK: Set<Int64>?
            for term in progressiveCJK {
                let hits = store.search(SearchQuery(text: term, limit: 50))
                let ids = Set(hits.map(\.id))
                #expect(hits.count == 1)
                if let prev = prevCJK {
                    #expect(ids.isSubset(of: prev))
                }
                prevCJK = ids
            }
        }

        for term in progressiveASCII + ["getAuthToken", "refresh_token", "剪贴", "剪贴板"] {
            let hotPreviews = hotStore.search(SearchQuery(text: term, limit: 50)).map(\.preview)
            let coldPreviews = coldStore.search(SearchQuery(text: term, limit: 50)).map(\.preview)
            #expect(hotPreviews == coldPreviews)
        }
    }

    @Test func testOversizedTextOver64KBIndexedPrefixAndFullMaterialize() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let hotStore = try makeStore(in: tempDirectory, subdirectory: "large-hot", hotIndexCapacity: 500)
        let coldStore = try makeStore(in: tempDirectory, subdirectory: "large-cold", hotIndexCapacity: 1)

        let asciiHead = String(repeating: "a", count: 50_000)
        let asciiMid = " deepCamelCaseNeedle50KB "
        let asciiTail = String(repeating: "b", count: 25_000) + " TAIL_MARKER_BEYOND_64KB"
        let largeASCII = asciiHead + asciiMid + asciiTail
        #expect(largeASCII.utf8.count > SQLiteDatabase.maxInlineTextBytes)

        let cjkBlock = String(repeating: "汉", count: 18_000)
        let cjkNeedle = " 边界检索关键词 "
        let emojiTail = String(repeating: "🚀", count: 5_000) + " END_EMOJI_TAIL"
        let largeUTF8 = cjkBlock + cjkNeedle + emojiTail
        #expect(largeUTF8.utf8.count > SQLiteDatabase.maxInlineTextBytes)

        for store in [hotStore, coldStore] {
            let asciiItem = try store.capture(CapturedPayload(plainText: largeASCII), appendToStackIfEnabled: false)
            let utf8Item = try store.capture(CapturedPayload(plainText: largeUTF8), appendToStackIfEnabled: false)
            store.flushPendingWrites()

            #expect(asciiItem.textBlobHash != nil)
            #expect(utf8Item.textBlobHash != nil)

            #expect(store.search(SearchQuery(text: "CamelCaseNeedle")).map(\.id) == [asciiItem.id])
            #expect(store.search(SearchQuery(text: "边界检索关键词")).map(\.id) == [utf8Item.id])

            #expect(store.materialize(itemID: asciiItem.id)?.plainText == largeASCII)
            #expect(store.materialize(itemID: utf8Item.id)?.plainText == largeUTF8)

            _ = try store.renameItem(itemID: asciiItem.id, title: "Large Log")
            #expect(store.search(SearchQuery(text: "CamelCaseNeedle")).map(\.id) == [asciiItem.id])
            #expect(store.search(SearchQuery(text: "Large Log")).map(\.id) == [asciiItem.id])
        }
    }

    @Test func testHotIndexRetainsFastPathAndParityWithLongAndOverflowItems() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let hotStore = try makeStore(in: tempDirectory, subdirectory: "overflow-hot", hotIndexCapacity: 500)
        let coldStore = try makeStore(in: tempDirectory, subdirectory: "overflow-cold", hotIndexCapacity: 1)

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
            #expect(hotPreviews == coldPreviews)
        }
    }

    @Test func testFirstLaunchFlagAndDefaultStackHotkeyCompatibility() throws {
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        #expect(HotkeyChord.defaultStackToggle.keyCode == 8)
        #expect(HotkeyChord.defaultStackToggle.carbonModifiers == 0x0100 | 0x0200 | 0x0800)
        #expect(HotkeyChord.defaultStackToggle.displayString == "⌘⌥⇧C")
        #expect(AppSettings().stackHotkey == .defaultStackToggle)

        let freshDir = tempDirectory.appendingPathComponent("first-launch", isDirectory: true)
        let firstStore = try ClipJetStore(storageDirectory: freshDir, hotIndexCapacity: 50, asynchronousPersistence: false)
        #expect(firstStore.isFirstLaunch)
        #expect(firstStore.settings().stackHotkey == .defaultStackToggle)

        let secondStore = try ClipJetStore(storageDirectory: freshDir, hotIndexCapacity: 50, asynchronousPersistence: false)
        #expect(!secondStore.isFirstLaunch)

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
        #expect(!legacyStore.isFirstLaunch)
        #expect(legacyStore.settings().stackHotkey.displayString == "⌘⇧C")
        #expect(legacyStore.settings().stackHotkey.carbonModifiers == 0x0100 | 0x0200)
        #expect(legacyStore.settings().shelfHotkey == .defaultShelf)
        #expect(legacyStore.settings().shelfScreenMode == .mouse)
    }

    /// Verifies `ShelfScreenMode` defaults, Codable round-trip, and fallback for legacy `settings.json` files.
    @Test func testShelfScreenModeDefaultsAndLegacyJSONCompatibility() throws {
        #expect(ShelfScreenMode.allCases == [.mouse, .focusedWindow])
        #expect(!ShelfScreenMode.mouse.displayName.isEmpty)
        #expect(!ShelfScreenMode.focusedWindow.displayName.isEmpty)
        #expect(AppSettings().shelfScreenMode == .mouse)

        var custom = AppSettings()
        custom.shelfScreenMode = .focusedWindow
        let encoded = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(AppSettings.self, from: encoded)
        #expect(roundTripped.shelfScreenMode == .focusedWindow)

        let legacyJSON = """
        {
          "shelfEdge": "top",
          "language": "zhHans"
        }
        """
        let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.shelfEdge == .top)
        #expect(decodedLegacy.language == .zhHans)
        #expect(decodedLegacy.shelfScreenMode == .mouse)
    }
}
