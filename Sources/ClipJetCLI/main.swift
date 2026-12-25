import AppKit
import ClipJetCore
import Darwin
import Foundation

/// Structured error raised when CLI arguments or target resources are invalid.
private enum CLIError: LocalizedError {
    case invalidArguments(String)
    case boardNotFound(String)
    case invalidItemType(String)
    case emptyInput(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let message): return message
        case .boardNotFound(let query): return "Pinboard not found: \(query)"
        case .invalidItemType(let raw): return "Unknown item type: \(raw)"
        case .emptyInput(let message): return message
        }
    }
}

/// Global flags stripped before dispatching the subcommand.
private struct GlobalOptions {
    var storagePath: String?
    var jsonOutput: Bool = false
    var remainingArgs: [String] = []
}

/// JSON-serializable wrapper for `MaterializedPayload` (which carries raw `Data` fields).
private struct MaterializedOutput: Codable {
    let item: ClipboardItem
    let plainText: String?
    let filePaths: [String]
    let hasRTF: Bool
    let hasHTML: Bool
    let hasImage: Bool
    let imageByteCount: Int
}

/// JSON-serializable confirmation returned by mutating CLI commands (`add`, `pin`, `prune`, `vacuum`, `export`, `import`).
private struct CommandStatusOutput: Codable {
    let ok: Bool
    let message: String
    let itemID: Int64?
    let pinboardID: Int64?
    let count: Int?
}

/// Lightweight local-only Model Context Protocol server communicating via newline-delimited JSON-RPC 2.0 over stdio.
private final class ClipJetMCPServer {
    private let store: ClipJetStore
    private let encoder: JSONEncoder

    /// Creates a read-only MCP server bound to the provided local `ClipJetStore`.
    init(store: ClipJetStore) {
        self.store = store
        self.encoder = ClipJetCLI.makeJSONEncoder(prettyPrinted: false)
    }

    /// Runs the blocking stdin read loop until EOF, emitting one JSON-RPC response line per request with an `id`.
    func run() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }
            guard let data = trimmed.data(using: .utf8) else {
                writeError(id: NSNull(), code: -32700, message: "Invalid UTF-8 input")
                continue
            }
            guard let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                writeError(id: NSNull(), code: -32700, message: "Parse error")
                continue
            }

            let id = payload["id"]
            guard let method = payload["method"] as? String else {
                if let id {
                    writeError(id: id, code: -32600, message: "Invalid Request: missing method")
                }
                continue
            }

            // JSON-RPC notifications omit `id` and must not receive a response.
            if id == nil || method.hasPrefix("notifications/") {
                continue
            }
            let requestID = id!
            let params = payload["params"] as? [String: Any] ?? [:]

            handleRequest(id: requestID, method: method, params: params)
        }
    }

    /// Routes an incoming JSON-RPC request method to its local handler.
    private func handleRequest(id: Any, method: String, params: [String: Any]) {
        switch method {
        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": "2024-11-05",
                "capabilities": [
                    "tools": [:]
                ],
                "serverInfo": [
                    "name": "clipjet-cli",
                    "version": "1.1.0"
                ]
            ]
            writeResult(id: id, result: result)

        case "ping":
            writeResult(id: id, result: [:])

        case "tools/list":
            writeResult(id: id, result: ["tools": toolDefinitions()])

        case "tools/call":
            guard let name = params["name"] as? String else {
                writeError(id: id, code: -32602, message: "Missing tool name")
                return
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try executeTool(name: name, arguments: arguments)
                writeResult(
                    id: id,
                    result: [
                        "content": [
                            ["type": "text", "text": text]
                        ],
                        "isError": false
                    ]
                )
            } catch {
                writeResult(
                    id: id,
                    result: [
                        "content": [
                            ["type": "text", "text": "Error: \(error.localizedDescription)"]
                        ],
                        "isError": true
                    ]
                )
            }

        default:
            writeError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    /// Executes one of ClipJet's read-only local MCP tools and returns JSON text for the client model.
    private func executeTool(name: String, arguments: [String: Any]) throws -> String {
        switch name {
        case "clipjet_recent":
            let limit = parseInt(arguments["limit"], defaultValue: 20, minValue: 1, maxValue: 200)
            var query = SearchQuery(limit: limit)
            if let rawType = arguments["type"] as? String, !rawType.isEmpty {
                query.types.insert(try ClipJetCLI.parseItemType(rawType))
            }
            if let boardRef = arguments["board"] as? String, !boardRef.isEmpty {
                query.pinboardID = try ClipJetCLI.resolvePinboard(boardRef, in: store).id
            }
            let items = store.search(query)
            return try encodeJSONString(items)

        case "clipjet_search":
            guard let rawQuery = arguments["query"] as? String, !rawQuery.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw CLIError.invalidArguments("Missing required string argument 'query'")
            }
            let limit = parseInt(arguments["limit"], defaultValue: 20, minValue: 1, maxValue: 200)
            var parsed = SearchQueryParser.parse(rawQuery)
            parsed.limit = limit
            let items = store.search(parsed)
            return try encodeJSONString(items)

        case "clipjet_get":
            guard let itemID = parseInt64(arguments["id"]) else {
                throw CLIError.invalidArguments("Missing required integer argument 'id'")
            }
            guard let payload = store.materialize(itemID: itemID) else {
                throw CLIError.invalidArguments("Clipboard item \(itemID) not found")
            }
            let output = MaterializedOutput(
                item: payload.item,
                plainText: payload.plainText,
                filePaths: payload.filePaths,
                hasRTF: payload.rtfData != nil,
                hasHTML: payload.htmlData != nil,
                hasImage: payload.imageData != nil,
                imageByteCount: payload.imageData?.count ?? 0
            )
            return try encodeJSONString(output)

        case "clipjet_boards":
            let boards = store.pinboards()
            return try encodeJSONString(boards)

        case "clipjet_stats":
            let stats = store.stats()
            return try encodeJSONString(stats)

        default:
            throw CLIError.invalidArguments("Unknown read-only tool: \(name)")
        }
    }

    /// Declares the schema list returned by `tools/list`.
    private func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "clipjet_recent",
                "description": "List recent local clipboard items with optional type or pinboard filters.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "description": "Maximum number of items (default 20, max 200)."],
                        "type": ["type": "string", "description": "Optional content type (text, code, link, color, image, file, richText)."],
                        "board": ["type": "string", "description": "Optional pinboard name or numeric ID."]
                    ],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "clipjet_search",
                "description": "Search local clipboard history using full-text terms and inline filters (type:, app:, date:, is:pinned).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Search text and optional inline filters."],
                        "limit": ["type": "integer", "description": "Maximum number of matches (default 20, max 200)."]
                    ],
                    "required": ["query"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "clipjet_get",
                "description": "Fetch full materialized text and metadata for a clipboard item by ID.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id": ["type": "integer", "description": "Clipboard item identifier."]
                    ],
                    "required": ["id"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "clipjet_boards",
                "description": "List all local pinboards and their item counts.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "clipjet_stats",
                "description": "Return local ClipJet database, blob storage, and source-app statistics.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:],
                    "additionalProperties": false
                ]
            ]
        ]
    }

    private func parseInt(_ raw: Any?, defaultValue: Int, minValue: Int, maxValue: Int) -> Int {
        let value: Int
        if let intVal = raw as? Int {
            value = intVal
        } else if let doubleVal = raw as? Double {
            value = Int(doubleVal)
        } else {
            return defaultValue
        }
        return min(max(value, minValue), maxValue)
    }

    private func parseInt64(_ raw: Any?) -> Int64? {
        if let intVal = raw as? Int64 { return intVal }
        if let intVal = raw as? Int { return Int64(intVal) }
        if let numVal = raw as? NSNumber { return numVal.int64Value }
        return nil
    }

    private func encodeJSONString<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    private func writeResult(id: Any, result: [String: Any]) {
        writeLine([
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ])
    }

    private func writeError(id: Any, code: Int, message: String) {
        writeLine([
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ])
    }

    private func writeLine(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else {
            return
        }
        fputs(line + "\n", stdout)
        // Flush immediately so MCP clients reading line-by-line never stall on buffered stdio.
        fflush(stdout)
    }
}

/// Zero-dependency command-line interface and local MCP server entrypoint for ClipJet.
private enum ClipJetCLI {
    /// Parses arguments, opens the target local store, and executes the requested subcommand.
    /// - Parameter rawArgs: `CommandLine.arguments` excluding the executable path.
    static func main(_ rawArgs: [String]) throws {
        let options = try parseGlobalOptions(rawArgs)
        guard let command = options.remainingArgs.first else {
            printUsage()
            return
        }
        let subArgs = Array(options.remainingArgs.dropFirst())

        if command == "help" || command == "--help" || command == "-h" {
            printUsage()
            return
        }

        // Benchmark runs in its own isolated temp directory and does not need the user's live store.
        if command == "bench" {
            try handleBench(args: subArgs, jsonOutput: options.jsonOutput)
            return
        }

        let storageURL: URL
        if let customPath = options.storagePath {
            let expanded = (customPath as NSString).expandingTildeInPath
            storageURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        } else {
            storageURL = ClipJetStore.defaultStorageDirectory
        }

        // Synchronous persistence keeps short-lived CLI commands deterministic and avoids losing trailing writes.
        let store = try ClipJetStore(
            storageDirectory: storageURL,
            hotIndexCapacity: 2_000,
            asynchronousPersistence: false
        )

        switch command {
        case "list":
            try handleList(args: subArgs, store: store, jsonOutput: options.jsonOutput)
        case "search":
            try handleSearch(args: subArgs, store: store, jsonOutput: options.jsonOutput)
        case "get":
            try handleGet(args: subArgs, store: store, jsonOutput: options.jsonOutput)
        case "copy":
            try handleCopy(args: subArgs, store: store, jsonOutput: options.jsonOutput)
        case "add":
            try handleAdd(args: subArgs, store: store, jsonOutput: options.jsonOutput)
        case "pin":
            try handlePin(args: subArgs, store: store, jsonOutput: options.jsonOutput)
        case "boards":
            try handleBoards(store: store, jsonOutput: options.jsonOutput)
        case "stats":
            try handleStats(store: store, jsonOutput: options.jsonOutput)
        case "prune":
            try handlePrune(store: store, jsonOutput: options.jsonOutput)
        case "vacuum":
            try handleVacuum(store: store, jsonOutput: options.jsonOutput)
        case "export":
            try handleExport(args: subArgs, store: store, jsonOutput: options.jsonOutput)
        case "import":
            try handleImport(args: subArgs, store: store, jsonOutput: options.jsonOutput)
        case "mcp":
            ClipJetMCPServer(store: store).run()
        default:
            throw CLIError.invalidArguments("Unknown command '\(command)'. Run 'clipjet-cli help' for usage.")
        }
    }

    /// Extracts `--storage <path>` and `--json` from any position in the argument vector.
    private static func parseGlobalOptions(_ args: [String]) throws -> GlobalOptions {
        var options = GlobalOptions()
        var index = 0
        while index < args.count {
            let token = args[index]
            if token == "--json" {
                options.jsonOutput = true
                index += 1
            } else if token == "--storage" {
                guard index + 1 < args.count else {
                    throw CLIError.invalidArguments("Missing path after --storage")
                }
                options.storagePath = args[index + 1]
                index += 2
            } else if token == "--" {
                // Stop interpreting flags after `--` so commands like `add -- -text` remain literal.
                options.remainingArgs.append(contentsOf: args[(index + 1)...])
                break
            } else {
                options.remainingArgs.append(token)
                index += 1
            }
        }
        return options
    }

    /// Handles `list [--limit N] [--board <name|id>] [--type <t>]`.
    private static func handleList(args: [String], store: ClipJetStore, jsonOutput: Bool) throws {
        var limit = 20
        var boardRef: String?
        var rawType: String?
        var index = 0

        while index < args.count {
            switch args[index] {
            case "--limit":
                guard index + 1 < args.count, let parsed = Int(args[index + 1]), parsed > 0 else {
                    throw CLIError.invalidArguments("--limit requires a positive integer")
                }
                limit = parsed
                index += 2
            case "--board":
                guard index + 1 < args.count else {
                    throw CLIError.invalidArguments("Missing value after --board")
                }
                boardRef = args[index + 1]
                index += 2
            case "--type":
                guard index + 1 < args.count else {
                    throw CLIError.invalidArguments("Missing value after --type")
                }
                rawType = args[index + 1]
                index += 2
            default:
                throw CLIError.invalidArguments("Unexpected argument in list: \(args[index])")
            }
        }

        var query = SearchQuery(limit: limit)
        if let boardRef {
            query.pinboardID = try resolvePinboard(boardRef, in: store).id
        }
        if let rawType {
            query.types.insert(try parseItemType(rawType))
        }

        let items = store.search(query)
        if jsonOutput {
            try printJSON(items)
        } else {
            printItemTable(items)
        }
    }

    /// Handles `search <query> [--limit N]` using `SearchQueryParser.parse`.
    private static func handleSearch(args: [String], store: ClipJetStore, jsonOutput: Bool) throws {
        var limit = 20
        var terms: [String] = []
        var index = 0

        while index < args.count {
            if args[index] == "--limit" {
                guard index + 1 < args.count, let parsed = Int(args[index + 1]), parsed > 0 else {
                    throw CLIError.invalidArguments("--limit requires a positive integer")
                }
                limit = parsed
                index += 2
            } else {
                terms.append(args[index])
                index += 1
            }
        }

        let rawQuery = terms.joined(separator: " ")
        var parsedQuery = SearchQueryParser.parse(rawQuery)
        parsedQuery.limit = limit

        let items = store.search(parsedQuery)
        if jsonOutput {
            try printJSON(items)
        } else {
            printItemTable(items)
        }
    }

    /// Handles `get <id>` and prints full materialized text or metadata.
    private static func handleGet(args: [String], store: ClipJetStore, jsonOutput: Bool) throws {
        guard args.count == 1, let itemID = Int64(args[0]) else {
            throw CLIError.invalidArguments("Usage: clipjet-cli get <id>")
        }

        guard let payload = store.materialize(itemID: itemID) else {
                throw CLIError.invalidArguments("Clipboard item \(itemID) not found")
            }
        if jsonOutput {
            let output = MaterializedOutput(
                item: payload.item,
                plainText: payload.plainText,
                filePaths: payload.filePaths,
                hasRTF: payload.rtfData != nil,
                hasHTML: payload.htmlData != nil,
                hasImage: payload.imageData != nil,
                imageByteCount: payload.imageData?.count ?? 0
            )
            try printJSON(output)
            return
        }

        if let text = payload.plainText, !text.isEmpty {
            print(text)
        } else if !payload.filePaths.isEmpty {
            for path in payload.filePaths {
                print(path)
            }
        } else {
            let item = payload.item
            print("ID: \(item.id)")
            print("Type: \(item.type.displayName)")
            print("Title: \(item.displayTitle)")
            if let width = item.imageWidth, let height = item.imageHeight {
                print("Dimensions: \(width)x\(height)")
            }
            if let hex = item.colorHex {
                print("Color: \(hex)")
            }
            print("Bytes: \(item.byteSize)")
            if !item.preview.isEmpty {
                print("Preview: \(item.preview)")
            }
        }
    }

    /// Handles `copy <id> [--plain]` by writing the materialized payload directly onto `NSPasteboard.general`.
    private static func handleCopy(args: [String], store: ClipJetStore, jsonOutput: Bool) throws {
        var plainOnly = false
        var positional: [String] = []
        for arg in args {
            if arg == "--plain" {
                plainOnly = true
            } else {
                positional.append(arg)
            }
        }

        guard positional.count == 1, let itemID = Int64(positional[0]) else {
            throw CLIError.invalidArguments("Usage: clipjet-cli copy <id> [--plain]")
        }

        guard let payload = store.materialize(itemID: itemID) else {
                throw CLIError.invalidArguments("Clipboard item \(itemID) not found")
            }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        if plainOnly {
            let fallbackText: String
            if let plain = payload.plainText {
                fallbackText = plain
            } else if !payload.filePaths.isEmpty {
                fallbackText = payload.filePaths.joined(separator: "\n")
            } else {
                fallbackText = payload.item.preview
            }
            pasteboard.setString(fallbackText, forType: .string)
        } else if payload.item.type == .file && !payload.filePaths.isEmpty {
            let urls = payload.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
            pasteboard.writeObjects(urls)
        } else if payload.item.type == .image, let imageData = payload.imageData {
            if let image = NSImage(data: imageData) {
                pasteboard.writeObjects([image])
            } else {
                pasteboard.setData(imageData, forType: .png)
            }
        } else {
            if let rtf = payload.rtfData {
                pasteboard.setData(rtf, forType: .rtf)
            }
            if let html = payload.htmlData {
                pasteboard.setData(html, forType: .html)
            }
            if let plain = payload.plainText {
                pasteboard.setString(plain, forType: .string)
            }
        }

        let mode = plainOnly ? "plain text" : payload.item.type.rawValue
        let message = "Copied item \(itemID) (\(mode)) to pasteboard."
        if jsonOutput {
            try printJSON(CommandStatusOutput(ok: true, message: message, itemID: itemID, pinboardID: nil, count: nil))
        } else {
            print(message)
        }
    }

    /// Handles `add <text>` (reading full UTF-8 stdin when `-` is passed), then flushes pending writes.
    private static func handleAdd(args: [String], store: ClipJetStore, jsonOutput: Bool) throws {
        guard !args.isEmpty else {
            throw CLIError.invalidArguments("Usage: clipjet-cli add <text|->")
        }

        let text: String
        if args == ["-"] {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            guard let decoded = String(data: data, encoding: .utf8) else {
                throw CLIError.invalidArguments("stdin is not valid UTF-8")
            }
            text = decoded
        } else {
            text = args.joined(separator: " ")
        }

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError.emptyInput("Refusing to add empty text.")
        }

        let payload = CapturedPayload(
            plainText: text,
            sourceBundleID: "dev.clipjet.cli",
            sourceAppName: "clipjet-cli",
            copiedAt: Date()
        )
        let captured = try store.capture(payload, appendToStackIfEnabled: false)
        store.flushPendingWrites()

        if jsonOutput {
            try printJSON(captured)
        } else {
            print("Saved item \(captured.id) [\(captured.type.rawValue)] (\(captured.charCount) chars)")
        }
    }

    /// Handles `pin <id> <boardName>`, creating the board on demand if no case-insensitive match exists.
    private static func handlePin(args: [String], store: ClipJetStore, jsonOutput: Bool) throws {
        guard args.count >= 2, let itemID = Int64(args[0]) else {
            throw CLIError.invalidArguments("Usage: clipjet-cli pin <id> <boardName>")
        }
        let boardName = args.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !boardName.isEmpty else {
            throw CLIError.invalidArguments("Pinboard name cannot be empty.")
        }

        let existing = store.pinboards().first {
            $0.name.caseInsensitiveCompare(boardName) == .orderedSame
        }
        let board: Pinboard
        if let existing {
            board = existing
        } else {
            board = try store.createPinboard(name: boardName, color: .blue)
        }

        try store.addItems([itemID], toPinboard: board.id)
        let message = "Pinned item \(itemID) to board '\(board.name)' (id: \(board.id))."
        if jsonOutput {
            try printJSON(CommandStatusOutput(ok: true, message: message, itemID: itemID, pinboardID: board.id, count: nil))
        } else {
            print(message)
        }
    }

    /// Handles `boards`, listing all pinboards and their item counts.
    private static func handleBoards(store: ClipJetStore, jsonOutput: Bool) throws {
        let boards = store.pinboards()
        if jsonOutput {
            try printJSON(boards)
            return
        }
        if boards.isEmpty {
            print("No pinboards found.")
            return
        }
        for board in boards {
            print("#\(board.id)\t\(board.name)\t[\(board.color.rawValue)]\t\(board.itemCount) items")
        }
    }

    /// Handles `stats`, printing storage footprints, counts, and top source applications.
    private static func handleStats(store: ClipJetStore, jsonOutput: Bool) throws {
        let stats = store.stats()
        if jsonOutput {
            try printJSON(stats)
            return
        }
        print("Total items:     \(stats.totalItems)")
        print("Pinned items:    \(stats.pinnedItems)")
        print("Pinboards:       \(stats.pinboardCount)")
        print("Stack entries:   \(stats.stackCount)")
        print("Hot index items: \(stats.hotIndexCount)")
        print("Database size:   \(formatBytes(stats.databaseBytes))")
        print("Blob size:       \(formatBytes(stats.blobBytes))")
        print("Thumbnail size:  \(formatBytes(stats.thumbnailBytes))")
        if !stats.distinctSourceApps.isEmpty {
            print("Top source apps:")
            for app in stats.distinctSourceApps.prefix(10) {
                print("  \(app.appName) (\(app.bundleID)): \(app.count)")
            }
        }
    }

    /// Handles `prune`, removing expired unpinned items according to the configured retention policy.
    private static func handlePrune(store: ClipJetStore, jsonOutput: Bool) throws {
        let removed = try store.pruneExpiredItems(now: Date())
        let message = "Pruned \(removed) expired unpinned item(s)."
        if jsonOutput {
            try printJSON(CommandStatusOutput(ok: true, message: message, itemID: nil, pinboardID: nil, count: removed))
        } else {
            print(message)
        }
    }

    /// Handles `vacuum`, compacting SQLite and garbage-collecting orphaned blobs.
    private static func handleVacuum(store: ClipJetStore, jsonOutput: Bool) throws {
        try store.vacuum()
        let message = "Vacuumed database and cleaned unreferenced blobs."
        if jsonOutput {
            try printJSON(CommandStatusOutput(ok: true, message: message, itemID: nil, pinboardID: nil, count: nil))
        } else {
            print(message)
        }
    }

    /// Handles `export <file.json> [--no-images]`.
    private static func handleExport(args: [String], store: ClipJetStore, jsonOutput: Bool) throws {
        var includeImages = true
        var paths: [String] = []
        for arg in args {
            if arg == "--no-images" {
                includeImages = false
            } else {
                paths.append(arg)
            }
        }
        guard paths.count == 1 else {
            throw CLIError.invalidArguments("Usage: clipjet-cli export <file.json> [--no-images]")
        }
        let expanded = (paths[0] as NSString).expandingTildeInPath
        let destination = URL(fileURLWithPath: expanded).standardizedFileURL
        try store.exportBackup(to: destination, includeImages: includeImages)
        let message = "Exported backup to \(destination.path) (includeImages: \(includeImages))."
        if jsonOutput {
            try printJSON(CommandStatusOutput(ok: true, message: message, itemID: nil, pinboardID: nil, count: nil))
        } else {
            print(message)
        }
    }

    /// Handles `import <file.json>`.
    private static func handleImport(args: [String], store: ClipJetStore, jsonOutput: Bool) throws {
        guard args.count == 1 else {
            throw CLIError.invalidArguments("Usage: clipjet-cli import <file.json>")
        }
        let expanded = (args[0] as NSString).expandingTildeInPath
        let source = URL(fileURLWithPath: expanded).standardizedFileURL
        let imported = try store.importBackup(from: source)
        let message = "Imported backup from \(source.path) (\(imported) item(s))."
        if jsonOutput {
            try printJSON(CommandStatusOutput(ok: true, message: message, itemID: nil, pinboardID: nil, count: imported))
        } else {
            print(message)
        }
    }

    /// Handles `bench [--size N] [--json]`, printing a markdown summary table or structured JSON report.
    private static func handleBench(args: [String], jsonOutput: Bool) throws {
        var size = 1_000
        var localJSON = jsonOutput
        var index = 0
        while index < args.count {
            switch args[index] {
            case "--size":
                guard index + 1 < args.count, let parsed = Int(args[index + 1]), parsed > 0 else {
                    throw CLIError.invalidArguments("--size requires a positive integer")
                }
                size = parsed
                index += 2
            case "--json":
                localJSON = true
                index += 1
            default:
                throw CLIError.invalidArguments("Unexpected argument in bench: \(args[index])")
            }
        }

        let report = try BenchmarkRunner.run(datasetSize: size, tempDirectory: nil)
        if localJSON {
            try printJSON(report)
        } else {
            print(BenchmarkRunner.formatMarkdown(report))
        }
    }

    /// Resolves a pinboard by numeric ID first, then by case-insensitive exact name.
    static func resolvePinboard(_ reference: String, in store: ClipJetStore) throws -> Pinboard {
        let boards = store.pinboards()
        if let boardID = Int64(reference), let byID = boards.first(where: { $0.id == boardID }) {
            return byID
        }
        if let byName = boards.first(where: { $0.name.caseInsensitiveCompare(reference) == .orderedSame }) {
            return byName
        }
        throw CLIError.boardNotFound(reference)
    }

    /// Maps CLI type aliases consistently with `SearchQueryParser`.
    static func parseItemType(_ raw: String) throws -> ClipboardItemType {
        switch raw.lowercased() {
        case "text", "plain": return .text
        case "code", "snippet": return .code
        case "link", "url": return .link
        case "color", "hex": return .color
        case "image", "img", "photo": return .image
        case "file", "files", "path": return .file
        case "rich", "richtext", "rtf", "html": return .richText
        default: throw CLIError.invalidItemType(raw)
        }
    }

    /// Creates a consistent JSON encoder with ISO-8601 dates.
    static func makeJSONEncoder(prettyPrinted: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        return encoder
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let data = try makeJSONEncoder(prettyPrinted: true).encode(value)
        print(String(decoding: data, as: UTF8.self))
    }

    private static func printItemTable(_ items: [ClipboardItem]) {
        if items.isEmpty {
            print("No matching clipboard items.")
            return
        }
        let formatter = ISO8601DateFormatter()
        for item in items {
            let compactPreview = item.preview
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
            let clipped = compactPreview.count > 80
                ? String(compactPreview.prefix(77)) + "..."
                : compactPreview
            let pinFlag = item.isPinned ? "*" : " "
            let app = item.sourceAppName ?? "-"
            let timestamp = formatter.string(from: item.lastCopiedAt)
            print("\(pinFlag)#\(item.id)\t[\(item.type.rawValue)]\t\(timestamp)\t\(app)\t\(clipped)")
        }
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private static func printUsage() {
        let text = """
        ClipJet CLI (local-only clipboard history & MCP server)

        Usage:
          clipjet-cli [--storage <path>] [--json] <command> [options]

        Commands:
          list [--limit N] [--board <name|id>] [--type <t>]   List recent items
          search <query> [--limit N]                          Search history (supports type:, app:, date:, is:pinned)
          get <id>                                            Print full materialized text or item metadata
          copy <id> [--plain]                                 Copy item to NSPasteboard.general
          add <text|->                                        Capture text (or stdin with '-') and flush
          pin <id> <boardName>                                Pin item to board (creates board if missing)
          boards                                              List pinboards and item counts
          stats                                               Show database, blob, and source-app stats
          prune                                               Remove expired unpinned items
          vacuum                                              Compact SQLite database and clean orphan blobs
          export <file.json> [--no-images]                    Export portable JSON backup
          import <file.json>                                  Import JSON backup archive
          bench [--size N] [--json]                           Run isolated performance benchmark
          mcp                                                 Start read-only stdio JSON-RPC 2.0 MCP server
          help                                                Show this help text
        """
        print(text)
    }
}

do {
    try ClipJetCLI.main(Array(CommandLine.arguments.dropFirst()))
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
