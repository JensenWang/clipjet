import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// High-throughput local SQLite persistence layer backed by WAL mode, 256 MB mmap,
/// external-content FTS5 indexing, and hybrid CJK/substring `LIKE` matching.
public final class SQLiteDatabase: @unchecked Sendable {
    /// Maximum UTF-8 byte length stored inline in `items.full_text` for FTS5 indexing.
    /// Larger texts are stored out-of-line in `BlobStore` to avoid bloating database pages.
    public static let maxInlineTextBytes = 65_536

    /// Filesystem path of the SQLite database (or `":memory:"`).
    public let path: String

    private var db: OpaquePointer?
    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    /// Opens or creates a SQLite database at the given file URL and applies WAL/performance pragmas.
    /// - Parameter url: Destination `.sqlite` file URL.
    public convenience init(url: URL) throws {
        try self.init(path: url.path)
    }

    /// Opens or creates a SQLite database at the given path and initializes the schema.
    /// - Parameter path: Filesystem path or `":memory:"`.
    public init(path: String) throws {
        self.path = path

        if path != ":memory:" {
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                throw ClipJetError.databaseOpenFailed("Cannot create database directory: \(error.localizedDescription)")
            }
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK, let openedDB = handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite error \(status)"
            if let handle {
                sqlite3_close_v2(handle)
            }
            throw ClipJetError.databaseOpenFailed(message)
        }
        self.db = openedDB

        do {
            try applyPragmasLocked()
            try createSchemaLocked()
        } catch {
            sqlite3_close_v2(openedDB)
            self.db = nil
            throw error
        }
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    /// Executes `body` inside an immediate SQLite transaction, rolling back automatically on error.
    /// - Parameter body: Work performed atomically against the database.
    /// - Returns: Value returned by `body`.
    public func inTransaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try inTransactionLocked(body)
    }

    /// Inserts a new item or bumps an existing duplicate matching `content_hash`.
    /// - Parameters:
    ///   - item: Item metadata to insert or refresh.
    ///   - fullText: Optional full plain text (stored inline when `<= 65_536` UTF-8 bytes).
    ///   - imageExtension: Optional image blob file extension (e.g. `"png"`).
    ///   - preserveMetadataOnConflict: When `true` (used by backup import), retains imported timestamps and copy count.
    /// - Returns: Hydrated `ClipboardItem` and whether an existing duplicate row was updated.
    public func upsertItem(
        _ item: ClipboardItem,
        fullText: String?,
        imageExtension: String?,
        preserveMetadataOnConflict: Bool = false
    ) throws -> (item: ClipboardItem, wasDuplicate: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return try upsertItemLocked(
            item,
            fullText: fullText,
            imageExtension: imageExtension,
            preserveMetadataOnConflict: preserveMetadataOnConflict
        )
    }

    /// Inserts a batch of items inside a single transaction for fast seeding or backup restore.
    /// - Parameter entries: Tuples of `(item, fullText, imageExtension)`.
    public func upsertBatch(_ entries: [(item: ClipboardItem, fullText: String?, imageExtension: String?)]) throws {
        guard !entries.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        try inTransactionLocked {
            for entry in entries {
                _ = try upsertItemLocked(
                    entry.item,
                    fullText: entry.fullText,
                    imageExtension: entry.imageExtension,
                    preserveMetadataOnConflict: false
                )
            }
        }
    }

    /// Fetches a single hydrated item including its pinboard memberships.
    /// - Parameter id: Item row identifier.
    /// - Returns: `ClipboardItem` if present; otherwise `nil`.
    public func fetchItem(id: Int64) -> ClipboardItem? {
        lock.lock()
        defer { lock.unlock() }
        return fetchItemLocked(id: id)
    }

    /// Reads the inline `full_text` column for an item if present.
    /// - Parameter itemID: Item row identifier.
    /// - Returns: Stored plain text when inlined in SQLite; otherwise `nil`.
    public func fetchFullText(itemID: Int64) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let stmt = try? prepareLocked("SELECT full_text FROM items WHERE id = ? LIMIT 1;") else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, itemID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readOptionalText(stmt, column: 0)
    }

    /// Reads the internal image blob file extension associated with an item.
    /// - Parameter itemID: Item row identifier.
    /// - Returns: Extension string (without leading dot) or `nil`.
    public func fetchImageExtension(itemID: Int64) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let stmt = try? prepareLocked("SELECT image_ext FROM items WHERE id = ? LIMIT 1;") else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, itemID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readOptionalText(stmt, column: 0)
    }

    /// Fetches the most recent items ordered by `last_copied_at DESC, id DESC`.
    /// - Parameters:
    ///   - limit: Maximum rows to return.
    ///   - offset: Rows to skip before returning results.
    /// - Returns: Hydrated items.
    public func fetchRecentItems(limit: Int, offset: Int = 0) -> [ClipboardItem] {
        guard limit > 0, offset >= 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }

        let sql = """
        SELECT \(Self.itemColumns) FROM items
        ORDER BY last_copied_at DESC, id DESC
        LIMIT ? OFFSET ?;
        """
        guard let stmt = try? prepareLocked(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(limit))
        sqlite3_bind_int64(stmt, 2, Int64(offset))
        return collectHydratedItemsLocked(stmt)
    }

    /// Fetches all items belonging to at least one pinboard.
    /// - Returns: Pinned items ordered by `last_copied_at DESC, id DESC`.
    public func fetchAllPinnedItems() -> [ClipboardItem] {
        lock.lock()
        defer { lock.unlock() }
        return fetchAllPinnedItemsLocked()
    }

    /// Fetches the newest `limit` items unioned with any older pinned items so `HotIndex` stays exact.
    /// - Parameter limit: Target recent window size.
    /// - Returns: Deduplicated items ordered by `last_copied_at DESC, id DESC`.
    public func fetchHydrationItems(limit: Int) -> [ClipboardItem] {
        lock.lock()
        defer { lock.unlock() }

        let sql = """
        SELECT \(Self.itemColumns) FROM items
        WHERE id IN (
            SELECT id FROM (
                SELECT id FROM items ORDER BY last_copied_at DESC, id DESC LIMIT ?
            )
            UNION
            SELECT item_id FROM pinboard_items
        )
        ORDER BY last_copied_at DESC, id DESC;
        """
        guard let stmt = try? prepareLocked(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(max(0, limit)))
        return collectHydratedItemsLocked(stmt)
    }

    /// Fetches all stored items ordered oldest-first for portable backup export.
    /// - Returns: Complete list of hydrated items.
    public func fetchAllItemsForBackup() -> [ClipboardItem] {
        lock.lock()
        defer { lock.unlock() }

        let sql = "SELECT \(Self.itemColumns) FROM items ORDER BY last_copied_at ASC, id ASC;"
        guard let stmt = try? prepareLocked(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        return collectHydratedItemsLocked(stmt)
    }

    /// Searches items using FTS5 prefix matching for ASCII word terms and `LIKE` fallback for CJK/short/symbol terms.
    /// - Parameters:
    ///   - query: Structured search query with text and facet filters.
    ///   - now: Reference timestamp used to resolve relative date filters.
    /// - Returns: Matching hydrated items ordered by `last_copied_at DESC, id DESC`.
    public func search(_ query: SearchQuery, now: Date = Date()) -> [ClipboardItem] {
        guard query.limit > 0, query.offset >= 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }

        var clauses: [String] = []
        var bindings: [SQLBinding] = []

        // Drive pinboard-scoped queries from pinboard_items via IN so SQLite probes only pinned rows by rowid
        // instead of scanning all items with a correlated EXISTS check.
        if let pinboardID = query.pinboardID {
            clauses.append("items.id IN (SELECT item_id FROM pinboard_items WHERE pinboard_id = ?)")
            bindings.append(.int64(pinboardID))
        } else if query.pinnedOnly {
            clauses.append("items.id IN (SELECT item_id FROM pinboard_items)")
        }

        if query.types.count == 1, let onlyType = query.types.first {
            clauses.append("items.type = ?")
            bindings.append(.text(onlyType.rawValue))
        } else if !query.types.isEmpty {
            let placeholders = Array(repeating: "?", count: query.types.count).joined(separator: ",")
            clauses.append("items.type IN (\(placeholders))")
            for type in query.types.sorted(by: { $0.rawValue < $1.rawValue }) {
                bindings.append(.text(type.rawValue))
            }
        }

        if let bundleID = query.sourceBundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !bundleID.isEmpty {
            // Match the LOWER(source_bundle_id) expression index so SQLite seeks idx_items_source_bundle_lower_recent directly.
            clauses.append("LOWER(items.source_bundle_id) = ?")
            bindings.append(.text(bundleID.lowercased()))
        }

        if let appQuery = query.sourceAppQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !appQuery.isEmpty {
            let pattern = "%\(escapeLike(appQuery.lowercased()))%"
            clauses.append("(lower(COALESCE(items.source_app, '')) LIKE ? ESCAPE '\\' OR lower(COALESCE(items.source_bundle_id, '')) LIKE ? ESCAPE '\\')")
            bindings.append(.text(pattern))
            bindings.append(.text(pattern))
        }

        // Skip Calendar.current day-boundary calculation when no date filter is active.
        if query.dateRange != .all {
            let bounds = query.dateRange.bounds(now: now)
            if let start = bounds.start {
                clauses.append("items.last_copied_at >= ?")
                bindings.append(.double(start.timeIntervalSince1970))
            }
            if let end = bounds.end {
                clauses.append("items.last_copied_at < ?")
                bindings.append(.double(end.timeIntervalSince1970))
            }
        }

        let rawTerms = query.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        var ftsTerms: [String] = []
        var likeTerms: [String] = []
        for term in rawTerms {
            // Route pure ASCII word tokens >= 3 chars to FTS5; CJK, short terms, and symbols use LIKE for exactness.
            if term.count >= 3 && term.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
                ftsTerms.append("\"\(term.lowercased())\"*")
            } else {
                likeTerms.append(term.lowercased())
            }
        }

        if !ftsTerms.isEmpty {
            clauses.append("items.id IN (SELECT rowid FROM items_fts WHERE items_fts MATCH ?)")
            bindings.append(.text(ftsTerms.joined(separator: " AND ")))
        }
        for term in likeTerms {
            clauses.append("items.search_lower LIKE ? ESCAPE '\\'")
            bindings.append(.text("%\(escapeLike(term))%"))
        }

        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
        SELECT \(Self.itemColumns) FROM items
        \(whereClause)
        ORDER BY items.last_copied_at DESC, items.id DESC
        LIMIT ? OFFSET ?;
        """
        bindings.append(.int64(Int64(query.limit)))
        bindings.append(.int64(Int64(query.offset)))

        guard let stmt = try? prepareLocked(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        bind(bindings, to: stmt)
        return collectHydratedItemsLocked(stmt, expectedCount: min(query.limit, 256))
    }

    /// Returns total item count in the `items` table.
    public func countItems() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return scalarIntLocked("SELECT COUNT(*) FROM items;")
    }

    /// Returns count of distinct items belonging to at least one pinboard.
    public func countPinnedItems() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return scalarIntLocked("SELECT COUNT(DISTINCT item_id) FROM pinboard_items;")
    }

    /// Checks whether any stored item has plain text longer than its preview snippet.
    public func hasItemsExceedingPreview() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return scalarIntLocked("SELECT 1 FROM items WHERE char_count > length(preview) LIMIT 1;") > 0
    }

    /// Updates generated thumbnail metadata for an existing item without triggering FTS5 re-indexing.
    /// - Parameters:
    ///   - itemID: Target item identifier.
    ///   - thumbnailHash: Generated thumbnail hash, if available.
    ///   - width: Original upright pixel width.
    ///   - height: Original upright pixel height.
    public func updateThumbnail(itemID: Int64, thumbnailHash: String?, width: Int?, height: Int?) throws {
        lock.lock()
        defer { lock.unlock() }

        let stmt = try prepareLocked("""
            UPDATE items
            SET thumbnail_hash = ?, image_width = ?, image_height = ?
            WHERE id = ?;
        """)
        defer { sqlite3_finalize(stmt) }
        bindOptionalText(stmt, index: 1, value: thumbnailHash)
        bindOptionalInt(stmt, index: 2, value: width)
        bindOptionalInt(stmt, index: 3, value: height)
        sqlite3_bind_int64(stmt, 4, itemID)
        try stepDoneLocked(stmt)
    }

    /// Replaces an item's text content, type classification, preview, and inline/out-of-line text storage.
    /// - Returns: Updated hydrated `ClipboardItem`.
    public func updateItemText(
        itemID: Int64,
        newContentHash: String,
        newType: ClipboardItemType,
        newPreview: String,
        newFullText: String?,
        newTextBlobHash: String?,
        newColorHex: String?,
        newCharCount: Int,
        newByteSize: Int64
    ) throws -> ClipboardItem {
        lock.lock()
        defer { lock.unlock() }

        guard let existing = fetchItemLocked(id: itemID) else {
            throw ClipJetError.itemNotFound(itemID)
        }

        // Reject duplicates explicitly instead of exposing a raw UNIQUE constraint failure.
        let dupStmt = try prepareLocked("SELECT id FROM items WHERE content_hash = ? AND id != ? LIMIT 1;")
        defer { sqlite3_finalize(dupStmt) }
        bindText(dupStmt, index: 1, value: newContentHash)
        sqlite3_bind_int64(dupStmt, 2, itemID)
        if sqlite3_step(dupStmt) == SQLITE_ROW {
            throw ClipJetError.invalidInput("Another clipboard item already has identical content.")
        }

        let searchLower = Self.buildSearchLower(
            title: existing.title,
            preview: newPreview,
            fullText: newFullText,
            filePaths: existing.filePaths,
            sourceApp: existing.sourceAppName,
            sourceBundleID: existing.sourceBundleID,
            colorHex: newColorHex
        )
        let inlineText = Self.inlineTextOrNil(newFullText)

        let stmt = try prepareLocked("""
            UPDATE items
            SET content_hash = ?, type = ?, preview = ?, full_text = ?, search_lower = ?,
                text_blob_hash = ?, rich_blob_hash = NULL, rich_format = NULL,
                color_hex = ?, char_count = ?, byte_size = ?
            WHERE id = ?;
        """)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: newContentHash)
        bindText(stmt, index: 2, value: newType.rawValue)
        bindText(stmt, index: 3, value: newPreview)
        bindOptionalText(stmt, index: 4, value: inlineText)
        bindText(stmt, index: 5, value: searchLower)
        bindOptionalText(stmt, index: 6, value: newTextBlobHash)
        bindOptionalText(stmt, index: 7, value: newColorHex)
        sqlite3_bind_int64(stmt, 8, Int64(newCharCount))
        sqlite3_bind_int64(stmt, 9, newByteSize)
        sqlite3_bind_int64(stmt, 10, itemID)
        try stepDoneLocked(stmt)

        guard let updated = fetchItemLocked(id: itemID) else {
            throw ClipJetError.itemNotFound(itemID)
        }
        return updated
    }

    /// Updates or clears the user-assigned display title of an item.
    /// - Parameters:
    ///   - itemID: Target item identifier.
    ///   - title: New title, or `nil`/empty to clear.
    /// - Returns: Updated hydrated `ClipboardItem`.
    public func updateItemTitle(itemID: Int64, title: String?) throws -> ClipboardItem {
        lock.lock()
        defer { lock.unlock() }

        guard let existing = fetchItemLocked(id: itemID) else {
            throw ClipJetError.itemNotFound(itemID)
        }
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = (cleaned?.isEmpty == false) ? cleaned : nil
        let existingFullText = fetchFullTextLocked(itemID: itemID)
        let searchLower = Self.buildSearchLower(
            title: finalTitle,
            preview: existing.preview,
            fullText: existingFullText,
            filePaths: existing.filePaths,
            sourceApp: existing.sourceAppName,
            sourceBundleID: existing.sourceBundleID,
            colorHex: existing.colorHex
        )

        let stmt = try prepareLocked("UPDATE items SET title = ?, search_lower = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindOptionalText(stmt, index: 1, value: finalTitle)
        bindText(stmt, index: 2, value: searchLower)
        sqlite3_bind_int64(stmt, 3, itemID)
        try stepDoneLocked(stmt)

        guard let updated = fetchItemLocked(id: itemID) else {
            throw ClipJetError.itemNotFound(itemID)
        }
        return updated
    }

    /// Deletes the specified items (cascading pinboard and paste-stack references).
    /// - Parameter ids: Item identifiers to remove.
    /// - Returns: `true` if any deleted row referenced a blob or thumbnail file.
    @discardableResult
    public func deleteItems(ids: [Int64]) throws -> Bool {
        guard !ids.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }

        var hadAssets = false
        try inTransactionLocked {
            for chunk in ids.chunked(into: 400) {
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let checkStmt = try prepareLocked("""
                    SELECT 1 FROM items
                    WHERE id IN (\(placeholders))
                      AND (text_blob_hash IS NOT NULL OR rich_blob_hash IS NOT NULL
                           OR image_blob_hash IS NOT NULL OR thumbnail_hash IS NOT NULL)
                    LIMIT 1;
                """)
                defer { sqlite3_finalize(checkStmt) }
                for (offset, id) in chunk.enumerated() {
                    sqlite3_bind_int64(checkStmt, Int32(offset + 1), id)
                }
                if sqlite3_step(checkStmt) == SQLITE_ROW {
                    hadAssets = true
                }

                let delStmt = try prepareLocked("DELETE FROM items WHERE id IN (\(placeholders));")
                defer { sqlite3_finalize(delStmt) }
                for (offset, id) in chunk.enumerated() {
                    sqlite3_bind_int64(delStmt, Int32(offset + 1), id)
                }
                try stepDoneLocked(delStmt)
            }
        }
        return hadAssets
    }

    /// Clears history rows, optionally keeping items that belong to any pinboard.
    /// - Parameter includePinned: When `true`, deletes all items including pinned ones.
    public func clearHistory(includePinned: Bool) throws {
        lock.lock()
        defer { lock.unlock() }

        if includePinned {
            try execLocked("DELETE FROM items;")
        } else {
            try execLocked("""
                DELETE FROM items
                WHERE id NOT IN (SELECT item_id FROM pinboard_items);
            """)
        }
    }

    /// Prunes unpinned items older than `cutoff` and enforces `maxHistoryCount` on unpinned rows.
    /// Items belonging to any pinboard are never deleted.
    /// - Parameters:
    ///   - cutoff: Optional lower timestamp bound; unpinned rows older than this are removed.
    ///   - maxHistoryCount: Maximum total history count retained for unpinned rows when `> 0`.
    /// - Returns: Number of rows deleted.
    public func pruneExpiredItems(olderThan cutoff: Date?, maxHistoryCount: Int) throws -> Int {
        lock.lock()
        defer { lock.unlock() }

        var deleted = 0
        try inTransactionLocked {
            if let cutoff {
                let stmt = try prepareLocked("""
                    DELETE FROM items
                    WHERE last_copied_at < ?
                      AND id NOT IN (SELECT item_id FROM pinboard_items);
                """)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
                try stepDoneLocked(stmt)
                deleted += Int(sqlite3_changes(db))
            }

            if maxHistoryCount > 0 {
                let stmt = try prepareLocked("""
                    DELETE FROM items
                    WHERE id IN (
                        SELECT id FROM items
                        WHERE id NOT IN (SELECT item_id FROM pinboard_items)
                        ORDER BY last_copied_at DESC, id DESC
                        LIMIT -1 OFFSET ?
                    );
                """)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, Int64(maxHistoryCount))
                try stepDoneLocked(stmt)
                deleted += Int(sqlite3_changes(db))
            }
        }
        return deleted
    }

    /// Collects every blob and thumbnail hash currently referenced by rows in `items`.
    /// - Returns: Sets of active blob hashes and thumbnail hashes.
    public func referencedHashes() -> (blobHashes: Set<String>, thumbHashes: Set<String>) {
        lock.lock()
        defer { lock.unlock() }

        var blobs = Set<String>()
        var thumbs = Set<String>()
        let sql = "SELECT text_blob_hash, rich_blob_hash, image_blob_hash, thumbnail_hash FROM items;"
        guard let stmt = try? prepareLocked(sql) else { return (blobs, thumbs) }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            if let h = readOptionalText(stmt, column: 0) { blobs.insert(h.lowercased()) }
            if let h = readOptionalText(stmt, column: 1) { blobs.insert(h.lowercased()) }
            if let h = readOptionalText(stmt, column: 2) { blobs.insert(h.lowercased()) }
            if let h = readOptionalText(stmt, column: 3) { thumbs.insert(h.lowercased()) }
        }
        return (blobs, thumbs)
    }

    /// Returns a contiguous slice of items surrounding `itemID` in recency order.
    /// - Parameters:
    ///   - itemID: Anchor item identifier.
    ///   - radius: Number of neighbors to load before and after the anchor.
    /// - Returns: Surrounding items ordered `last_copied_at DESC, id DESC` and the anchor index, or `nil`.
    public func contextWindow(around itemID: Int64, radius: Int) -> (items: [ClipboardItem], selectedIndex: Int)? {
        let clampedRadius = max(0, radius)
        lock.lock()
        defer { lock.unlock() }

        guard let anchor = fetchItemLocked(id: itemID) else { return nil }
        let anchorTime = anchor.lastCopiedAt.timeIntervalSince1970

        var newer: [ClipboardItem] = []
        if clampedRadius > 0 {
            let newerSQL = """
            SELECT \(Self.itemColumns) FROM items
            WHERE (last_copied_at > ?) OR (last_copied_at = ? AND id > ?)
            ORDER BY last_copied_at ASC, id ASC
            LIMIT ?;
            """
            if let stmt = try? prepareLocked(newerSQL) {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_double(stmt, 1, anchorTime)
                sqlite3_bind_double(stmt, 2, anchorTime)
                sqlite3_bind_int64(stmt, 3, itemID)
                sqlite3_bind_int64(stmt, 4, Int64(clampedRadius))
                newer = collectHydratedItemsLocked(stmt).reversed()
            }
        }

        var older: [ClipboardItem] = []
        if clampedRadius > 0 {
            let olderSQL = """
            SELECT \(Self.itemColumns) FROM items
            WHERE (last_copied_at < ?) OR (last_copied_at = ? AND id < ?)
            ORDER BY last_copied_at DESC, id DESC
            LIMIT ?;
            """
            if let stmt = try? prepareLocked(olderSQL) {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_double(stmt, 1, anchorTime)
                sqlite3_bind_double(stmt, 2, anchorTime)
                sqlite3_bind_int64(stmt, 3, itemID)
                sqlite3_bind_int64(stmt, 4, Int64(clampedRadius))
                older = collectHydratedItemsLocked(stmt)
            }
        }

        let window = newer + [anchor] + older
        return (window, newer.count)
    }

    // MARK: - Pinboards

    /// Returns all pinboards sorted by `sort_order ASC, id ASC` with live item counts.
    public func fetchPinboards() -> [Pinboard] {
        lock.lock()
        defer { lock.unlock() }
        return fetchPinboardsLocked()
    }

    /// Creates a new pinboard appended at the end of the sort order.
    public func createPinboard(name: String, color: PinboardColor) throws -> Pinboard {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ClipJetError.invalidInput("Pinboard name cannot be empty.")
        }

        lock.lock()
        defer { lock.unlock() }

        let nextOrder = scalarIntLocked("SELECT COALESCE(MAX(sort_order) + 1, 0) FROM pinboards;")
        let now = Date()
        let stmt = try prepareLocked("INSERT INTO pinboards (name, color, sort_order, created_at) VALUES (?, ?, ?, ?);")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: trimmed)
        bindText(stmt, index: 2, value: color.rawValue)
        sqlite3_bind_int64(stmt, 3, Int64(nextOrder))
        sqlite3_bind_double(stmt, 4, now.timeIntervalSince1970)
        try stepDoneLocked(stmt)

        let id = sqlite3_last_insert_rowid(db)
        return Pinboard(id: id, name: trimmed, color: color, sortOrder: nextOrder, itemCount: 0, createdAt: now)
    }

    /// Renames and recolors an existing pinboard.
    public func renamePinboard(id: Int64, name: String, color: PinboardColor) throws -> Pinboard {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ClipJetError.invalidInput("Pinboard name cannot be empty.")
        }

        lock.lock()
        defer { lock.unlock() }

        let stmt = try prepareLocked("UPDATE pinboards SET name = ?, color = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: trimmed)
        bindText(stmt, index: 2, value: color.rawValue)
        sqlite3_bind_int64(stmt, 3, id)
        try stepDoneLocked(stmt)

        guard let updated = fetchPinboardsLocked().first(where: { $0.id == id }) else {
            throw ClipJetError.pinboardNotFound(id)
        }
        return updated
    }

    /// Reassigns `sort_order` across pinboards matching the supplied identifier order.
    public func reorderPinboards(orderedIDs: [Int64]) throws {
        lock.lock()
        defer { lock.unlock() }

        try inTransactionLocked {
            let stmt = try prepareLocked("UPDATE pinboards SET sort_order = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            for (index, id) in orderedIDs.enumerated() {
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, Int64(index))
                sqlite3_bind_int64(stmt, 2, id)
                try stepDoneLocked(stmt)
            }
        }
    }

    /// Deletes a pinboard and returns the IDs of items whose `pinboardIDs` changed.
    @discardableResult
    public func deletePinboard(id: Int64) throws -> [Int64] {
        lock.lock()
        defer { lock.unlock() }

        var affectedIDs: [Int64] = []
        try inTransactionLocked {
            let selectStmt = try prepareLocked("SELECT item_id FROM pinboard_items WHERE pinboard_id = ?;")
            defer { sqlite3_finalize(selectStmt) }
            sqlite3_bind_int64(selectStmt, 1, id)
            while sqlite3_step(selectStmt) == SQLITE_ROW {
                affectedIDs.append(sqlite3_column_int64(selectStmt, 0))
            }

            let delStmt = try prepareLocked("DELETE FROM pinboards WHERE id = ?;")
            defer { sqlite3_finalize(delStmt) }
            sqlite3_bind_int64(delStmt, 1, id)
            try stepDoneLocked(delStmt)
        }
        return affectedIDs
    }

    /// Adds the specified items to a pinboard (idempotent).
    public func addItems(_ itemIDs: [Int64], toPinboard pinboardID: Int64) throws {
        guard !itemIDs.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        guard scalarIntLocked("SELECT 1 FROM pinboards WHERE id = \(pinboardID) LIMIT 1;") == 1 else {
            throw ClipJetError.pinboardNotFound(pinboardID)
        }

        let now = Date().timeIntervalSince1970
        try inTransactionLocked {
            let stmt = try prepareLocked("""
                INSERT OR IGNORE INTO pinboard_items (pinboard_id, item_id, added_at)
                VALUES (?, ?, ?);
            """)
            defer { sqlite3_finalize(stmt) }
            for itemID in itemIDs {
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, pinboardID)
                sqlite3_bind_int64(stmt, 2, itemID)
                sqlite3_bind_double(stmt, 3, now)
                try stepDoneLocked(stmt)
            }
        }
    }

    /// Removes the specified items from a pinboard.
    public func removeItems(_ itemIDs: [Int64], fromPinboard pinboardID: Int64) throws {
        guard !itemIDs.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        try inTransactionLocked {
            for chunk in itemIDs.chunked(into: 400) {
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let stmt = try prepareLocked("""
                    DELETE FROM pinboard_items
                    WHERE pinboard_id = ? AND item_id IN (\(placeholders));
                """)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, pinboardID)
                for (offset, itemID) in chunk.enumerated() {
                    sqlite3_bind_int64(stmt, Int32(offset + 2), itemID)
                }
                try stepDoneLocked(stmt)
            }
        }
    }

    /// Fetches hydrated items for the provided IDs (used to sync `HotIndex` after pinboard edits).
    public func fetchItems(ids: [Int64]) -> [ClipboardItem] {
        guard !ids.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }

        var results: [ClipboardItem] = []
        for chunk in ids.chunked(into: 400) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = "SELECT \(Self.itemColumns) FROM items WHERE id IN (\(placeholders));"
            guard let stmt = try? prepareLocked(sql) else { continue }
            defer { sqlite3_finalize(stmt) }
            for (offset, id) in chunk.enumerated() {
                sqlite3_bind_int64(stmt, Int32(offset + 1), id)
            }
            results.append(contentsOf: collectHydratedItemsLocked(stmt))
        }
        return results
    }

    // MARK: - Paste Stack

    /// Returns all entries currently queued in the Paste Stack ordered by `sort_order ASC, id ASC`.
    public func fetchStackEntries() -> [PasteStackEntry] {
        lock.lock()
        defer { lock.unlock() }

        let stmt = try? prepareLocked("SELECT id, item_id, sort_order, added_at FROM paste_stack ORDER BY sort_order ASC, id ASC;")
        guard let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var rawEntries: [PasteStackEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rawEntries.append(PasteStackEntry(
                id: sqlite3_column_int64(stmt, 0),
                itemID: sqlite3_column_int64(stmt, 1),
                sortOrder: Int(sqlite3_column_int64(stmt, 2)),
                addedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
            ))
        }

        let itemIDs = Array(Set(rawEntries.map(\.itemID)))
        var itemsByID: [Int64: ClipboardItem] = [:]
        for chunk in itemIDs.chunked(into: 400) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = "SELECT \(Self.itemColumns) FROM items WHERE id IN (\(placeholders));"
            guard let itemStmt = try? prepareLocked(sql) else { continue }
            defer { sqlite3_finalize(itemStmt) }
            for (offset, id) in chunk.enumerated() {
                sqlite3_bind_int64(itemStmt, Int32(offset + 1), id)
            }
            for item in collectHydratedItemsLocked(itemStmt) {
                itemsByID[item.id] = item
            }
        }

        return rawEntries.map { entry in
            var copy = entry
            copy.item = itemsByID[entry.itemID]
            return copy
        }
    }

    /// Appends an item to the tail of the Paste Stack queue.
    public func pushToStack(itemID: Int64) throws -> PasteStackEntry {
        lock.lock()
        defer { lock.unlock() }

        guard let item = fetchItemLocked(id: itemID) else {
            throw ClipJetError.itemNotFound(itemID)
        }
        let nextOrder = scalarIntLocked("SELECT COALESCE(MAX(sort_order) + 1, 0) FROM paste_stack;")
        let now = Date()
        let stmt = try prepareLocked("INSERT INTO paste_stack (item_id, sort_order, added_at) VALUES (?, ?, ?);")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, itemID)
        sqlite3_bind_int64(stmt, 2, Int64(nextOrder))
        sqlite3_bind_double(stmt, 3, now.timeIntervalSince1970)
        try stepDoneLocked(stmt)

        let entryID = sqlite3_last_insert_rowid(db)
        return PasteStackEntry(id: entryID, itemID: itemID, sortOrder: nextOrder, addedAt: now, item: item)
    }

    /// Reassigns `sort_order` across paste-stack entries.
    public func reorderStack(orderedEntryIDs: [Int64]) throws {
        lock.lock()
        defer { lock.unlock() }

        try inTransactionLocked {
            let stmt = try prepareLocked("UPDATE paste_stack SET sort_order = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            for (index, entryID) in orderedEntryIDs.enumerated() {
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, Int64(index))
                sqlite3_bind_int64(stmt, 2, entryID)
                try stepDoneLocked(stmt)
            }
        }
    }

    /// Pops either the head (FIFO) or tail (LIFO) entry from the Paste Stack queue.
    /// - Parameter lifo: `true` to pop the most recently appended entry; `false` for FIFO order.
    /// - Returns: Popped entry with hydrated item, or `nil` when the queue is empty.
    public func popNextStackEntry(lifo: Bool) throws -> PasteStackEntry? {
        lock.lock()
        defer { lock.unlock() }

        let direction = lifo ? "DESC" : "ASC"
        var popped: PasteStackEntry?
        try inTransactionLocked {
            let selectStmt = try prepareLocked("""
                SELECT id, item_id, sort_order, added_at
                FROM paste_stack
                ORDER BY sort_order \(direction), id \(direction)
                LIMIT 1;
            """)
            defer { sqlite3_finalize(selectStmt) }
            guard sqlite3_step(selectStmt) == SQLITE_ROW else { return }

            let entryID = sqlite3_column_int64(selectStmt, 0)
            let itemID = sqlite3_column_int64(selectStmt, 1)
            let sortOrder = Int(sqlite3_column_int64(selectStmt, 2))
            let addedAt = Date(timeIntervalSince1970: sqlite3_column_double(selectStmt, 3))

            let delStmt = try prepareLocked("DELETE FROM paste_stack WHERE id = ?;")
            defer { sqlite3_finalize(delStmt) }
            sqlite3_bind_int64(delStmt, 1, entryID)
            try stepDoneLocked(delStmt)

            popped = PasteStackEntry(
                id: entryID,
                itemID: itemID,
                sortOrder: sortOrder,
                addedAt: addedAt,
                item: fetchItemLocked(id: itemID)
            )
        }
        return popped
    }

    /// Removes a single entry from the Paste Stack queue.
    public func removeStackEntry(entryID: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepareLocked("DELETE FROM paste_stack WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, entryID)
        try stepDoneLocked(stmt)
    }

    /// Removes all entries from the Paste Stack queue.
    public func clearStack() throws {
        lock.lock()
        defer { lock.unlock() }
        try execLocked("DELETE FROM paste_stack;")
    }

    // MARK: - Facets & Maintenance

    /// Returns distinct source applications ordered by descending item count.
    public func distinctSourceApps(limit: Int = 100) -> [SourceAppFacet] {
        lock.lock()
        defer { lock.unlock() }

        let sql = """
        SELECT COALESCE(source_bundle_id, ''), COALESCE(source_app, source_bundle_id, 'Unknown'), COUNT(*) AS cnt
        FROM items
        WHERE COALESCE(source_bundle_id, '') != '' OR COALESCE(source_app, '') != ''
        GROUP BY source_bundle_id, source_app
        ORDER BY cnt DESC, source_app ASC, source_bundle_id ASC
        LIMIT ?;
        """
        guard let stmt = try? prepareLocked(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(max(1, limit)))

        var facets: [SourceAppFacet] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let bundle = readOptionalText(stmt, column: 0) ?? ""
            let appName = readOptionalText(stmt, column: 1) ?? bundle
            let count = Int(sqlite3_column_int64(stmt, 2))
            let id = bundle.isEmpty ? appName : bundle
            facets.append(SourceAppFacet(bundleID: id, appName: appName, count: count))
        }
        return facets
    }

    /// Sums the on-disk byte size of the main SQLite file plus any `-wal` and `-shm` sidecars.
    public func databaseFileBytes() -> Int64 {
        guard path != ":memory:" else { return 0 }
        let fm = FileManager.default
        let candidates = [path, path + "-wal", path + "-shm"]
        var total: Int64 = 0
        for candidate in candidates {
            if let attrs = try? fm.attributesOfItem(atPath: candidate),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    /// Checkpoints and truncates the WAL journal, then compacts database pages via `VACUUM`.
    public func vacuum() throws {
        lock.lock()
        defer { lock.unlock() }
        try execLocked("PRAGMA wal_checkpoint(TRUNCATE);")
        try execLocked("VACUUM;")
    }

    // MARK: - Schema & Low-Level Helpers

    private static let itemColumns = """
    items.id, items.content_hash, items.type, items.title, items.preview,
    items.text_blob_hash, items.rich_blob_hash, items.rich_format, items.image_blob_hash,
    items.thumbnail_hash, items.file_paths_json, items.source_bundle_id, items.source_app,
    items.char_count, items.byte_size, items.image_width, items.image_height,
    items.color_hex, items.copy_count, items.created_at, items.last_copied_at
    """

    private enum SQLBinding {
        case text(String)
        case int64(Int64)
        case double(Double)
    }

    private func applyPragmasLocked() throws {
        try execLocked("PRAGMA journal_mode = WAL;")
        try execLocked("PRAGMA synchronous = NORMAL;")
        try execLocked("PRAGMA temp_store = MEMORY;")
        try execLocked("PRAGMA mmap_size = 268435456;")
        try execLocked("PRAGMA cache_size = -65536;")
        try execLocked("PRAGMA foreign_keys = ON;")
        try execLocked("PRAGMA busy_timeout = 5000;")
    }

    private func createSchemaLocked() throws {
        let ddl = """
        CREATE TABLE IF NOT EXISTS items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            content_hash TEXT NOT NULL UNIQUE,
            type TEXT NOT NULL,
            title TEXT,
            preview TEXT NOT NULL,
            full_text TEXT,
            search_lower TEXT NOT NULL,
            text_blob_hash TEXT,
            rich_blob_hash TEXT,
            rich_format TEXT,
            image_blob_hash TEXT,
            image_ext TEXT,
            thumbnail_hash TEXT,
            file_paths_json TEXT NOT NULL DEFAULT '[]',
            source_bundle_id TEXT,
            source_app TEXT,
            char_count INTEGER NOT NULL DEFAULT 0,
            byte_size INTEGER NOT NULL DEFAULT 0,
            image_width INTEGER,
            image_height INTEGER,
            color_hex TEXT,
            copy_count INTEGER NOT NULL DEFAULT 1,
            created_at REAL NOT NULL,
            last_copied_at REAL NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_items_last_copied ON items(last_copied_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS idx_items_type_recent ON items(type, last_copied_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS idx_items_source_bundle_app ON items(source_bundle_id, source_app);
        DROP INDEX IF EXISTS idx_items_source_bundle_nocase_recent;
        CREATE INDEX IF NOT EXISTS idx_items_source_bundle_lower_recent ON items(LOWER(source_bundle_id), last_copied_at DESC, id DESC);

        CREATE TABLE IF NOT EXISTS pinboards (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            color TEXT NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS pinboard_items (
            pinboard_id INTEGER NOT NULL,
            item_id INTEGER NOT NULL,
            added_at REAL NOT NULL,
            PRIMARY KEY (pinboard_id, item_id),
            FOREIGN KEY (pinboard_id) REFERENCES pinboards(id) ON DELETE CASCADE,
            FOREIGN KEY (item_id) REFERENCES items(id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_pinboard_items_item ON pinboard_items(item_id);

        CREATE TABLE IF NOT EXISTS paste_stack (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            item_id INTEGER NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            added_at REAL NOT NULL,
            FOREIGN KEY (item_id) REFERENCES items(id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_paste_stack_order ON paste_stack(sort_order ASC, id ASC);

        CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
            title,
            preview,
            full_text,
            source_app,
            content='items',
            content_rowid='id',
            tokenize='unicode61'
        );

        CREATE TRIGGER IF NOT EXISTS items_ai AFTER INSERT ON items BEGIN
            INSERT INTO items_fts(rowid, title, preview, full_text, source_app)
            VALUES (new.id, COALESCE(new.title, ''), new.preview, COALESCE(new.full_text, ''), COALESCE(new.source_app, ''));
        END;

        CREATE TRIGGER IF NOT EXISTS items_ad AFTER DELETE ON items BEGIN
            INSERT INTO items_fts(items_fts, rowid, title, preview, full_text, source_app)
            VALUES ('delete', old.id, COALESCE(old.title, ''), old.preview, COALESCE(old.full_text, ''), COALESCE(old.source_app, ''));
        END;

        CREATE TRIGGER IF NOT EXISTS items_au AFTER UPDATE OF title, preview, full_text, source_app ON items BEGIN
            INSERT INTO items_fts(items_fts, rowid, title, preview, full_text, source_app)
            VALUES ('delete', old.id, COALESCE(old.title, ''), old.preview, COALESCE(old.full_text, ''), COALESCE(old.source_app, ''));
            INSERT INTO items_fts(rowid, title, preview, full_text, source_app)
            VALUES (new.id, COALESCE(new.title, ''), new.preview, COALESCE(new.full_text, ''), COALESCE(new.source_app, ''));
        END;
        """
        try execLocked(ddl)
    }

    private func inTransactionLocked<T>(_ body: () throws -> T) throws -> T {
        try execLocked("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execLocked("COMMIT;")
            return result
        } catch {
            try? execLocked("ROLLBACK;")
            throw error
        }
    }

    private func upsertItemLocked(
        _ item: ClipboardItem,
        fullText: String?,
        imageExtension: String?,
        preserveMetadataOnConflict: Bool
    ) throws -> (item: ClipboardItem, wasDuplicate: Bool) {
        let existsStmt = try prepareLocked("SELECT 1 FROM items WHERE content_hash = ? LIMIT 1;")
        bindText(existsStmt, index: 1, value: item.contentHash)
        let existedBefore = sqlite3_step(existsStmt) == SQLITE_ROW
        sqlite3_finalize(existsStmt)

        let filePathsJSON = item.filePaths.isEmpty
            ? "[]"
            : ((try? String(data: encoder.encode(item.filePaths), encoding: .utf8)) ?? "[]")
        let inlineText = Self.inlineTextOrNil(fullText)
        let searchLower = Self.buildSearchLower(
            title: item.title,
            preview: item.preview,
            fullText: fullText,
            filePaths: item.filePaths,
            sourceApp: item.sourceAppName,
            sourceBundleID: item.sourceBundleID,
            colorHex: item.colorHex
        )

        let conflictUpdate = preserveMetadataOnConflict
            ? """
            title = COALESCE(excluded.title, items.title),
            last_copied_at = MAX(items.last_copied_at, excluded.last_copied_at),
            copy_count = MAX(items.copy_count, excluded.copy_count),
            source_bundle_id = COALESCE(excluded.source_bundle_id, items.source_bundle_id),
            source_app = COALESCE(excluded.source_app, items.source_app),
            thumbnail_hash = COALESCE(items.thumbnail_hash, excluded.thumbnail_hash),
            image_width = COALESCE(items.image_width, excluded.image_width),
            image_height = COALESCE(items.image_height, excluded.image_height)
            """
            : """
            last_copied_at = excluded.last_copied_at,
            copy_count = items.copy_count + 1,
            source_bundle_id = COALESCE(excluded.source_bundle_id, items.source_bundle_id),
            source_app = COALESCE(excluded.source_app, items.source_app),
            thumbnail_hash = COALESCE(items.thumbnail_hash, excluded.thumbnail_hash),
            image_width = COALESCE(items.image_width, excluded.image_width),
            image_height = COALESCE(items.image_height, excluded.image_height)
            """

        let sql = """
        INSERT INTO items (
            content_hash, type, title, preview, full_text, search_lower,
            text_blob_hash, rich_blob_hash, rich_format, image_blob_hash, image_ext,
            thumbnail_hash, file_paths_json, source_bundle_id, source_app,
            char_count, byte_size, image_width, image_height, color_hex,
            copy_count, created_at, last_copied_at
        ) VALUES (
            ?, ?, ?, ?, ?, ?,
            ?, ?, ?, ?, ?,
            ?, ?, ?, ?,
            ?, ?, ?, ?, ?,
            ?, ?, ?
        )
        ON CONFLICT(content_hash) DO UPDATE SET
            \(conflictUpdate)
        RETURNING id;
        """

        let stmt = try prepareLocked(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: item.contentHash)
        bindText(stmt, index: 2, value: item.type.rawValue)
        bindOptionalText(stmt, index: 3, value: item.title)
        bindText(stmt, index: 4, value: item.preview)
        bindOptionalText(stmt, index: 5, value: inlineText)
        bindText(stmt, index: 6, value: searchLower)
        bindOptionalText(stmt, index: 7, value: item.textBlobHash)
        bindOptionalText(stmt, index: 8, value: item.richBlobHash)
        bindOptionalText(stmt, index: 9, value: item.richFormat)
        bindOptionalText(stmt, index: 10, value: item.imageBlobHash)
        bindOptionalText(stmt, index: 11, value: imageExtension)
        bindOptionalText(stmt, index: 12, value: item.thumbnailHash)
        bindText(stmt, index: 13, value: filePathsJSON)
        bindOptionalText(stmt, index: 14, value: item.sourceBundleID)
        bindOptionalText(stmt, index: 15, value: item.sourceAppName)
        sqlite3_bind_int64(stmt, 16, Int64(item.charCount))
        sqlite3_bind_int64(stmt, 17, item.byteSize)
        bindOptionalInt(stmt, index: 18, value: item.imageWidth)
        bindOptionalInt(stmt, index: 19, value: item.imageHeight)
        bindOptionalText(stmt, index: 20, value: item.colorHex)
        sqlite3_bind_int64(stmt, 21, Int64(max(1, item.copyCount)))
        sqlite3_bind_double(stmt, 22, item.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 23, item.lastCopiedAt.timeIntervalSince1970)

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw ClipJetError.databaseQueryFailed(lastErrorMessageLocked())
        }
        let rowID = sqlite3_column_int64(stmt, 0)
        guard let stored = fetchItemLocked(id: rowID) else {
            throw ClipJetError.itemNotFound(rowID)
        }
        return (stored, existedBefore)
    }

    private func fetchItemLocked(id: Int64) -> ClipboardItem? {
        let sql = "SELECT \(Self.itemColumns) FROM items WHERE id = ? LIMIT 1;"
        guard let stmt = try? prepareLocked(sql) else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        return collectHydratedItemsLocked(stmt).first
    }

    private func fetchFullTextLocked(itemID: Int64) -> String? {
        guard let stmt = try? prepareLocked("SELECT full_text FROM items WHERE id = ? LIMIT 1;") else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, itemID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readOptionalText(stmt, column: 0)
    }

    private func fetchAllPinnedItemsLocked() -> [ClipboardItem] {
        let sql = """
        SELECT \(Self.itemColumns) FROM items
        WHERE id IN (SELECT DISTINCT item_id FROM pinboard_items)
        ORDER BY last_copied_at DESC, id DESC;
        """
        guard let stmt = try? prepareLocked(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        return collectHydratedItemsLocked(stmt)
    }

    private func fetchPinboardsLocked() -> [Pinboard] {
        let sql = """
        SELECT p.id, p.name, p.color, p.sort_order, p.created_at, COUNT(pi.item_id) AS item_count
        FROM pinboards p
        LEFT JOIN pinboard_items pi ON pi.pinboard_id = p.id
        GROUP BY p.id
        ORDER BY p.sort_order ASC, p.id ASC;
        """
        guard let stmt = try? prepareLocked(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }

        var result: [Pinboard] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let colorRaw = readOptionalText(stmt, column: 2) ?? PinboardColor.blue.rawValue
            result.append(Pinboard(
                id: sqlite3_column_int64(stmt, 0),
                name: readOptionalText(stmt, column: 1) ?? "",
                color: PinboardColor(rawValue: colorRaw) ?? .blue,
                sortOrder: Int(sqlite3_column_int64(stmt, 3)),
                itemCount: Int(sqlite3_column_int64(stmt, 5)),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            ))
        }
        return result
    }

    private func collectHydratedItemsLocked(_ stmt: OpaquePointer, expectedCount: Int = 0) -> [ClipboardItem] {
        var items: [ClipboardItem] = []
        if expectedCount > 0 {
            items.reserveCapacity(expectedCount)
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let hash = readOptionalText(stmt, column: 1) ?? ""
            let typeRaw = readOptionalText(stmt, column: 2) ?? ClipboardItemType.text.rawValue
            let type = ClipboardItemType(rawValue: typeRaw) ?? .text
            let title = readOptionalText(stmt, column: 3)
            let preview = readOptionalText(stmt, column: 4) ?? ""
            let textBlobHash = readOptionalText(stmt, column: 5)
            let richBlobHash = readOptionalText(stmt, column: 6)
            let richFormat = readOptionalText(stmt, column: 7)
            let imageBlobHash = readOptionalText(stmt, column: 8)
            let thumbnailHash = readOptionalText(stmt, column: 9)
            // Avoid Data allocation and JSONDecoder overhead on non-file items whose column is the literal "[]".
            let filePaths: [String]
            if let pathsJSON = readOptionalText(stmt, column: 10),
               !pathsJSON.isEmpty,
               pathsJSON != "[]" {
                filePaths = (try? decoder.decode([String].self, from: Data(pathsJSON.utf8))) ?? []
            } else {
                filePaths = []
            }
            let sourceBundleID = readOptionalText(stmt, column: 11)
            let sourceApp = readOptionalText(stmt, column: 12)
            let charCount = Int(sqlite3_column_int64(stmt, 13))
            let byteSize = sqlite3_column_int64(stmt, 14)
            let imageWidth = readOptionalInt(stmt, column: 15)
            let imageHeight = readOptionalInt(stmt, column: 16)
            let colorHex = readOptionalText(stmt, column: 17)
            let copyCount = Int(sqlite3_column_int64(stmt, 18))
            let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 19))
            let lastCopiedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 20))

            items.append(ClipboardItem(
                id: id,
                contentHash: hash,
                type: type,
                title: title,
                preview: preview,
                textBlobHash: textBlobHash,
                richBlobHash: richBlobHash,
                richFormat: richFormat,
                imageBlobHash: imageBlobHash,
                thumbnailHash: thumbnailHash,
                filePaths: filePaths,
                sourceBundleID: sourceBundleID,
                sourceAppName: sourceApp,
                charCount: charCount,
                byteSize: byteSize,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                colorHex: colorHex,
                copyCount: copyCount,
                createdAt: createdAt,
                lastCopiedAt: lastCopiedAt,
                pinboardIDs: []
            ))
        }

        guard !items.isEmpty else { return items }
        let memberships = fetchPinboardMembershipsLocked(itemIDs: items.map(\.id))
        for index in items.indices {
            items[index].pinboardIDs = memberships[items[index].id] ?? []
        }
        return items
    }

    private func fetchPinboardMembershipsLocked(itemIDs: [Int64]) -> [Int64: [Int64]] {
        var map: [Int64: [Int64]] = [:]
        // Batch IN-clause queries below SQLite's bind parameter limit.
        for chunk in itemIDs.chunked(into: 400) {
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = "SELECT item_id, pinboard_id FROM pinboard_items WHERE item_id IN (\(placeholders)) ORDER BY added_at ASC;"
            guard let stmt = try? prepareLocked(sql) else { continue }
            defer { sqlite3_finalize(stmt) }
            for (offset, id) in chunk.enumerated() {
                sqlite3_bind_int64(stmt, Int32(offset + 1), id)
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let itemID = sqlite3_column_int64(stmt, 0)
                let pinboardID = sqlite3_column_int64(stmt, 1)
                map[itemID, default: []].append(pinboardID)
            }
        }
        return map
    }

    private func execLocked(_ sql: String) throws {
        guard let db else {
            throw ClipJetError.databaseQueryFailed("Database is closed.")
        }
        var errMsg: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if status != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? lastErrorMessageLocked()
            sqlite3_free(errMsg)
            throw ClipJetError.databaseQueryFailed(message)
        }
    }

    private func prepareLocked(_ sql: String) throws -> OpaquePointer {
        guard let db else {
            throw ClipJetError.databaseQueryFailed("Database is closed.")
        }
        var stmt: OpaquePointer?
        let status = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard status == SQLITE_OK, let prepared = stmt else {
            throw ClipJetError.databaseQueryFailed(lastErrorMessageLocked())
        }
        return prepared
    }

    private func stepDoneLocked(_ stmt: OpaquePointer) throws {
        let status = sqlite3_step(stmt)
        guard status == SQLITE_DONE else {
            throw ClipJetError.databaseQueryFailed(lastErrorMessageLocked())
        }
    }

    private func scalarIntLocked(_ sql: String) -> Int {
        guard let stmt = try? prepareLocked(sql) else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func lastErrorMessageLocked() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func bind(_ bindings: [SQLBinding], to stmt: OpaquePointer) {
        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            switch binding {
            case .text(let value):
                bindText(stmt, index: index, value: value)
            case .int64(let value):
                sqlite3_bind_int64(stmt, index, value)
            case .double(let value):
                sqlite3_bind_double(stmt, index, value)
            }
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        let byteCount = Int32(value.utf8.count)
        _ = value.withCString { cString in
            sqlite3_bind_text(stmt, index, cString, byteCount, sqliteTransient)
        }
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func readOptionalText(_ stmt: OpaquePointer, column: Int32) -> String? {
        guard sqlite3_column_type(stmt, column) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, column) else {
            return nil
        }
        return String(cString: ptr)
    }

    private func readOptionalInt(_ stmt: OpaquePointer, column: Int32) -> Int? {
        guard sqlite3_column_type(stmt, column) != SQLITE_NULL else {
            return nil
        }
        return Int(sqlite3_column_int64(stmt, column))
    }

    private func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private static func inlineTextOrNil(_ text: String?) -> String? {
        guard let text, text.utf8.count <= maxInlineTextBytes else { return nil }
        return text
    }

    private static func buildSearchLower(
        title: String?,
        preview: String,
        fullText: String?,
        filePaths: [String],
        sourceApp: String?,
        sourceBundleID: String?,
        colorHex: String?
    ) -> String {
        var parts: [String] = []
        parts.reserveCapacity(7)
        if let title, !title.isEmpty { parts.append(title) }
        if !preview.isEmpty { parts.append(preview) }
        if let fullText, !fullText.isEmpty {
            // Cap indexed lowercase text so oversized pastes never inflate SQLite pages.
            if fullText.utf8.count <= maxInlineTextBytes {
                parts.append(fullText)
            } else {
                parts.append(String(fullText.prefix(maxInlineTextBytes / 2)))
            }
        }
        if !filePaths.isEmpty { parts.append(filePaths.joined(separator: "\n")) }
        if let colorHex, !colorHex.isEmpty { parts.append(colorHex) }
        if let sourceApp, !sourceApp.isEmpty { parts.append(sourceApp) }
        if let sourceBundleID, !sourceBundleID.isEmpty { parts.append(sourceBundleID) }
        return parts.joined(separator: "\n").lowercased()
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return [] }
        var chunks: [[Element]] = []
        chunks.reserveCapacity((count + size - 1) / size)
        var index = 0
        while index < count {
            let end = Swift.min(index + size, count)
            chunks.append(Array(self[index..<end]))
            index = end
        }
        return chunks
    }
}
