import Foundation

/// High-level local clipboard storage coordinator combining `HotIndex`, `SQLiteDatabase`,
/// `BlobStore`, and JSON-persisted `AppSettings`.
public final class ClipJetStore: @unchecked Sendable {
    /// Default Application Support directory for ClipJet's local database, blobs, and settings.
    public static var defaultStorageDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("ClipJet", isDirectory: true)
    }

    /// Active root storage directory containing `clipjet.sqlite`, `settings.json`, `blobs/`, and `thumbs/`.
    public let storageDirectory: URL
    /// Content-addressed store for images, rich text, oversized text blobs, and PNG thumbnails.
    public let blobStore: BlobStore
    /// `true` when `settings.json` did not yet exist before this store initialized (brand-new install).
    public let isFirstLaunch: Bool

    /// Optional callback invoked whenever stored items, pinboards, stack entries, or settings change.
    public var onChange: (@Sendable () -> Void)? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _onChange
        }
        set {
            stateLock.lock()
            _onChange = newValue
            stateLock.unlock()
        }
    }

    let database: SQLiteDatabase

    /// Maximum number of unmatched oversized HotIndex overflow entries to probe in SQLite by rowid
    /// before falling back directly to full SQLite FTS5/LIKE search.
    private static let maxHotOverflowProbeCount = 256

    private let hotIndex: HotIndex
    private let hotIndexCapacity: Int
    private let asynchronousPersistence: Bool
    private let settingsURL: URL
    private let backgroundQueue = DispatchQueue(label: "com.clipjet.core.persistence", qos: .utility)
    private let stateLock = NSLock()
    private var _onChange: (@Sendable () -> Void)?
    private var currentSettings: AppSettings
    private var cachedTotalCount: Int
    private var cachedPinboards: [Pinboard]?
    private var pinboardsCacheVersion: UInt64 = 0
    private var cachedSourceApps: (limit: Int, facets: [SourceAppFacet])?
    private var sourceAppsCacheVersion: UInt64 = 0

    /// Opens or creates a ClipJet store at `storageDirectory`, loading settings and hydrating the hot index.
    /// - Parameters:
    ///   - storageDirectory: Root directory for SQLite, blobs, thumbnails, and settings JSON.
    ///   - hotIndexCapacity: Number of recent unpinned entries kept resident in memory.
    ///   - asynchronousPersistence: When `true`, large image thumbnails are generated on a background utility queue.
    public init(
        storageDirectory: URL = ClipJetStore.defaultStorageDirectory,
        hotIndexCapacity: Int = 5_000,
        asynchronousPersistence: Bool = true
    ) throws {
        self.storageDirectory = storageDirectory
        self.hotIndexCapacity = max(1, hotIndexCapacity)
        self.asynchronousPersistence = asynchronousPersistence
        self.settingsURL = storageDirectory.appendingPathComponent("settings.json", isDirectory: false)
        let settingsExisted = FileManager.default.fileExists(atPath: self.settingsURL.path)
        self.isFirstLaunch = !settingsExisted

        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        self.blobStore = try BlobStore(rootURL: storageDirectory)
        self.currentSettings = Self.loadSettings(from: settingsURL)
        self.database = try SQLiteDatabase(url: storageDirectory.appendingPathComponent("clipjet.sqlite", isDirectory: false))
        self.hotIndex = HotIndex(capacity: self.hotIndexCapacity)

        let totalCount = database.countItems()
        let hydrationEntries = database.fetchHydrationEntries(
            limit: self.hotIndexCapacity,
            maxSearchBytes: HotIndex.maxEntrySearchBytes
        )
        hotIndex.replaceAll(hydrationEntries, totalDBCount: totalCount)
        hotIndex.setAllPinnedLoaded(true)

        self.cachedTotalCount = totalCount

        // Persist default settings once on first launch so subsequent launches observe `isFirstLaunch == false`.
        if !settingsExisted {
            persistSettings(self.currentSettings)
        }
    }

    /// Classifies, deduplicates, persists, and indexes a newly captured payload.
    /// When `asynchronousPersistence` is enabled, large image thumbnails are encoded in the background
    /// so this method returns the persisted item with its real row `id` immediately.
    /// - Parameters:
    ///   - payload: Raw captured pasteboard or programmatic payload.
    ///   - appendToStackIfEnabled: Appends the item to the Paste Stack when `settings.stackCaptureEnabled` is `true`.
    /// - Returns: Stored or duplicate-bumped `ClipboardItem`.
    @discardableResult
    public func capture(_ payload: CapturedPayload, appendToStackIfEnabled: Bool = true) throws -> ClipboardItem {
        let classified = ContentClassifier.classify(payload: payload)
        let hash = ContentClassifier.contentHash(for: payload, type: classified.type)
        let fullText = classified.normalizedText

        var textBlobHash: String?
        if let fullText, fullText.utf8.count > SQLiteDatabase.maxInlineTextBytes {
            textBlobHash = try blobStore.writeBlob(Data(fullText.utf8), fileExtension: "txt")
        }

        var richBlobHash: String?
        var richFormat: String?
        if let rtf = payload.rtfData, !rtf.isEmpty {
            richBlobHash = try blobStore.writeBlob(rtf, fileExtension: "rtf")
            richFormat = "rtf"
        } else if let html = payload.htmlData, !html.isEmpty {
            richBlobHash = try blobStore.writeBlob(html, fileExtension: "html")
            richFormat = "html"
        }

        var imageBlobHash: String?
        var imageExt: String?
        var thumbnailHash: String?
        var imageWidth: Int?
        var imageHeight: Int?
        var pendingThumbnailData: Data?

        if let imageData = payload.imageData, !imageData.isEmpty {
            let ext = payload.imageExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
            imageExt = ext.isEmpty ? "png" : ext
            imageBlobHash = try blobStore.writeBlob(imageData, fileExtension: imageExt)

            if asynchronousPersistence {
                pendingThumbnailData = imageData
            } else {
                let result = blobStore.writeThumbnail(from: imageData, hash: imageBlobHash!)
                thumbnailHash = result.thumbnailHash
                imageWidth = result.width
                imageHeight = result.height
            }
        }

        let charCount = fullText?.count ?? 0
        let byteSize = Int64(fullText?.utf8.count ?? 0)
            + Int64(payload.rtfData?.count ?? 0)
            + Int64(payload.htmlData?.count ?? 0)
            + Int64(payload.imageData?.count ?? 0)

        let candidate = ClipboardItem(
            id: 0,
            contentHash: hash,
            type: classified.type,
            title: nil,
            preview: classified.preview,
            textBlobHash: textBlobHash,
            richBlobHash: richBlobHash,
            richFormat: richFormat,
            imageBlobHash: imageBlobHash,
            thumbnailHash: thumbnailHash,
            filePaths: payload.filePaths,
            sourceBundleID: payload.sourceBundleID,
            sourceAppName: payload.sourceAppName,
            charCount: charCount,
            byteSize: byteSize,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            colorHex: classified.color?.hexString,
            copyCount: 1,
            createdAt: payload.copiedAt,
            lastCopiedAt: payload.copiedAt,
            pinboardIDs: []
        )

        let upserted = try database.upsertItemWithSearchLower(candidate, fullText: fullText, imageExtension: imageExt)
        let storedItem = upserted.item

        stateLock.lock()
        if !upserted.wasDuplicate {
            cachedTotalCount += 1
        }
        // New items or duplicate metadata merges can change source-app facet counts; pinboards are unaffected by capture.
        cachedSourceApps = nil
        sourceAppsCacheVersion &+= 1
        let shouldAppendStack = appendToStackIfEnabled && currentSettings.stackCaptureEnabled
        stateLock.unlock()

        hotIndex.upsertTop(storedItem, searchLower: upserted.searchLower)

        if shouldAppendStack {
            _ = try? database.pushToStack(itemID: storedItem.id)
        }

        // Offload ImageIO decoding/encoding so large screenshots never stall pasteboard polling or UI updates.
        if let pendingThumbnailData, let imageHash = imageBlobHash, storedItem.thumbnailHash == nil {
            let itemID = storedItem.id
            backgroundQueue.async { [weak self] in
                guard let self else { return }
                let result = self.blobStore.writeThumbnail(from: pendingThumbnailData, hash: imageHash)
                guard result.thumbnailHash != nil || result.width != nil || result.height != nil else { return }
                try? self.database.updateThumbnail(
                    itemID: itemID,
                    thumbnailHash: result.thumbnailHash,
                    width: result.width,
                    height: result.height
                )
                if let refreshed = self.database.fetchItem(id: itemID) {
                    self.hotIndex.update(refreshed)
                }
                self.notifyChange()
            }
        }

        notifyChange()
        return storedItem
    }

    /// Blocks until all queued background persistence tasks (such as thumbnail generation) finish.
    public func flushPendingWrites() {
        backgroundQueue.sync {}
    }

    /// Executes a query against `HotIndex` whenever resident memory guarantees exact SQLite parity
    /// (complete resident universe, pinned-only views, or hot-head hits filling `offset + limit`),
    /// probing SQLite only for unmatched oversized overflow items or falling back to SQLite FTS5/LIKE.
    /// - Parameter query: Structured query combining text and facet filters.
    /// - Returns: Matching clipboard items ordered by recency.
    public func search(_ query: SearchQuery) -> [ClipboardItem] {
        guard query.limit > 0, query.offset >= 0 else { return [] }

        stateLock.lock()
        let totalCount = cachedTotalCount
        stateLock.unlock()

        // Capture a single reference timestamp so HotIndex and any SQLite overflow probe agree on date bounds.
        let now = Date()
        switch hotIndex.searchWithOverflow(query, totalDBCount: totalCount, now: now) {
        case .exact(let items):
            return items
        case .needsOverflowCheck(let hotMatches, let overflowIDs):
            guard overflowIDs.count <= Self.maxHotOverflowProbeCount else {
                return database.search(query, now: now)
            }
            let (needed, didOverflow) = query.offset.addingReportingOverflow(query.limit)
            guard !didOverflow else {
                return database.search(query, now: now)
            }
            var probeQuery = query
            probeQuery.offset = 0
            probeQuery.limit = needed
            let overflowMatches = database.search(probeQuery, restrictedToItemIDs: overflowIDs, now: now)
            if overflowMatches.isEmpty {
                return Self.paginate(hotMatches, offset: query.offset, limit: query.limit)
            }
            let merged = Self.mergeByRecency(hotMatches, overflowMatches)
            return Self.paginate(merged, offset: query.offset, limit: query.limit)
        case .fallbackToDatabase:
            return database.search(query, now: now)
        }
    }

    /// Fetches a single clipboard item by ID.
    /// - Parameter id: Row identifier.
    /// - Returns: Hydrated `ClipboardItem` if present; otherwise `nil`.
    public func item(id: Int64) -> ClipboardItem? {
        database.fetchItem(id: id)
    }

    /// Loads full plain text, rich data, image bytes, and file paths for pasting or Quick Look preview.
    /// - Parameter itemID: Item row identifier.
    /// - Returns: Full `MaterializedPayload` or `nil` if the item no longer exists.
    public func materialize(itemID: Int64) -> MaterializedPayload? {
        guard let item = database.fetchItem(id: itemID) else { return nil }

        let plainText: String?
        if let textHash = item.textBlobHash {
            // Avoid silently returning a truncated 64 KB inline search prefix when the full text blob is missing on disk.
            if let data = blobStore.readBlob(hash: textHash, fileExtension: "txt") {
                plainText = String(data: data, encoding: .utf8)
            } else {
                plainText = nil
            }
        } else {
            plainText = database.fetchFullText(itemID: itemID)
        }

        var rtfData: Data?
        var htmlData: Data?
        if let richHash = item.richBlobHash {
            if item.richFormat == "rtf" {
                rtfData = blobStore.readBlob(hash: richHash, fileExtension: "rtf")
            } else if item.richFormat == "html" {
                htmlData = blobStore.readBlob(hash: richHash, fileExtension: "html")
            } else {
                rtfData = blobStore.readBlob(hash: richHash)
            }
        }

        var imageData: Data?
        if let imageHash = item.imageBlobHash {
            let ext = database.fetchImageExtension(itemID: itemID)
            imageData = blobStore.readBlob(hash: imageHash, fileExtension: ext)
        }

        return MaterializedPayload(
            item: item,
            plainText: plainText,
            rtfData: rtfData,
            htmlData: htmlData,
            imageData: imageData,
            filePaths: item.filePaths
        )
    }

    /// Returns a window of neighboring history items surrounding `itemID`.
    /// - Parameters:
    ///   - itemID: Anchor item identifier.
    ///   - radius: Neighbor count before and after the anchor.
    /// - Returns: Surrounding items and the anchor's index within that slice, or `nil`.
    public func contextWindow(around itemID: Int64, radius: Int = 25) -> (items: [ClipboardItem], selectedIndex: Int)? {
        database.contextWindow(around: itemID, radius: radius)
    }

    /// Updates an item's text content, reclassifies it, refreshes its hash and blob storage, and updates indexes.
    /// - Parameters:
    ///   - itemID: Target item identifier.
    ///   - newText: Replacement plain text.
    /// - Returns: Updated `ClipboardItem`.
    public func updateText(itemID: Int64, newText: String) throws -> ClipboardItem {
        guard let existing = database.fetchItem(id: itemID) else {
            throw ClipJetError.itemNotFound(itemID)
        }

        let payload = CapturedPayload(
            plainText: newText,
            sourceBundleID: existing.sourceBundleID,
            sourceAppName: existing.sourceAppName,
            copiedAt: existing.lastCopiedAt
        )
        let classified = ContentClassifier.classify(payload: payload)
        let newHash = ContentClassifier.contentHash(for: payload, type: classified.type)

        var newTextBlobHash: String?
        if newText.utf8.count > SQLiteDatabase.maxInlineTextBytes {
            newTextBlobHash = try blobStore.writeBlob(Data(newText.utf8), fileExtension: "txt")
        }

        let updatedResult = try database.updateItemTextWithSearchLower(
            itemID: itemID,
            newContentHash: newHash,
            newType: classified.type,
            newPreview: classified.preview,
            newFullText: classified.normalizedText ?? newText,
            newTextBlobHash: newTextBlobHash,
            newColorHex: classified.color?.hexString,
            newCharCount: (classified.normalizedText ?? newText).count,
            newByteSize: Int64((classified.normalizedText ?? newText).utf8.count)
        )

        hotIndex.update(updatedResult.item, searchLower: updatedResult.searchLower)
        notifyChange()
        return updatedResult.item
    }

    /// Assigns or clears a custom display title for an item.
    /// - Parameters:
    ///   - itemID: Target item identifier.
    ///   - title: New display title, or `nil`/whitespace to clear.
    /// - Returns: Updated `ClipboardItem`.
    public func renameItem(itemID: Int64, title: String?) throws -> ClipboardItem {
        let updatedResult = try database.updateItemTitleWithSearchLower(itemID: itemID, title: title)
        hotIndex.update(updatedResult.item, searchLower: updatedResult.searchLower)
        notifyChange()
        return updatedResult.item
    }

    /// Deletes the specified items and collects unreferenced blobs when any deleted row had assets.
    /// - Parameter ids: Item IDs to delete.
    public func deleteItems(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        let hadAssets = try database.deleteItems(ids: ids)
        hotIndex.remove(ids: Set(ids))
        // Deleting items cascades into pinboard_items, so both source-app and pinboard caches must be invalidated.
        refreshCachedStateAfterBulkMutation(rehydrateIndex: false, invalidatePinboards: true)

        if hadAssets {
            flushPendingWrites()
            let refs = database.referencedHashes()
            blobStore.removeUnreferenced(keepHashes: refs.blobHashes, keepThumbHashes: refs.thumbHashes)
        }
        notifyChange()
    }

    /// Deletes clipboard history, preserving pinned items unless `includePinned` is `true`.
    /// - Parameter includePinned: When `true`, also removes items belonging to pinboards.
    public func clearHistory(includePinned: Bool = false) throws {
        flushPendingWrites()
        try database.clearHistory(includePinned: includePinned)
        if includePinned {
            hotIndex.replaceAll([])
            hotIndex.setAllPinnedLoaded(true)
        } else {
            hotIndex.clearUnpinned()
        }
        refreshCachedStateAfterBulkMutation(rehydrateIndex: !includePinned, invalidatePinboards: includePinned)
        let refs = database.referencedHashes()
        blobStore.removeUnreferenced(keepHashes: refs.blobHashes, keepThumbHashes: refs.thumbHashes)
        notifyChange()
    }

    // MARK: - Pinboards

    /// Returns all pinboards sorted in display order with live item counts.
    /// Results are served from an in-memory cache and invalidated on any pinboard or membership mutation.
    /// - Returns: Pinboards ordered by `sortOrder` ascending.
    public func pinboards() -> [Pinboard] {
        stateLock.lock()
        if let cached = cachedPinboards {
            stateLock.unlock()
            return cached
        }
        let readVersion = pinboardsCacheVersion
        stateLock.unlock()

        let fetched = database.fetchPinboards()

        stateLock.lock()
        // Only populate the cache when no concurrent invalidation occurred during the SQLite read.
        if pinboardsCacheVersion == readVersion {
            cachedPinboards = fetched
        }
        stateLock.unlock()
        return fetched
    }

    /// Creates a new pinboard.
    public func createPinboard(name: String, color: PinboardColor = .blue) throws -> Pinboard {
        let created = try database.createPinboard(name: name, color: color)
        invalidatePinboardsCache()
        notifyChange()
        return created
    }

    /// Renames and recolors an existing pinboard.
    public func renamePinboard(id: Int64, name: String, color: PinboardColor) throws -> Pinboard {
        let updated = try database.renamePinboard(id: id, name: name, color: color)
        invalidatePinboardsCache()
        notifyChange()
        return updated
    }

    /// Reorders pinboards according to `orderedIDs`.
    public func reorderPinboards(orderedIDs: [Int64]) throws {
        try database.reorderPinboards(orderedIDs: orderedIDs)
        invalidatePinboardsCache()
        notifyChange()
    }

    /// Deletes a pinboard and updates pinboard membership tags in `HotIndex`.
    public func deletePinboard(id: Int64) throws {
        let affectedIDs = try database.deletePinboard(id: id)
        if !affectedIDs.isEmpty {
            for refreshed in database.fetchItems(ids: affectedIDs) {
                hotIndex.update(refreshed)
            }
        }
        invalidatePinboardsCache()
        notifyChange()
    }

    /// Adds items to a pinboard and syncs the updated pinned status into `HotIndex`.
    public func addItems(_ itemIDs: [Int64], toPinboard pinboardID: Int64) throws {
        try database.addItems(itemIDs, toPinboard: pinboardID)
        if !itemIDs.isEmpty {
            let refreshed = database.fetchItemsWithSearchLower(ids: itemIDs, maxSearchBytes: HotIndex.maxEntrySearchBytes)
            for entry in refreshed {
                hotIndex.upsertTop(entry.item, searchLower: entry.searchLower, hasUnindexedTail: entry.hasUnindexedTail)
            }
            invalidatePinboardsCache()
        }
        notifyChange()
    }

    /// Removes items from a pinboard and syncs the updated pinned status into `HotIndex`.
    public func removeItems(_ itemIDs: [Int64], fromPinboard pinboardID: Int64) throws {
        try database.removeItems(itemIDs, fromPinboard: pinboardID)
        if !itemIDs.isEmpty {
            for refreshed in database.fetchItems(ids: itemIDs) {
                hotIndex.update(refreshed)
            }
            invalidatePinboardsCache()
        }
        notifyChange()
    }

    // MARK: - Paste Stack

    /// Returns queued Paste Stack entries in active execution order (index 0 is always the next item to paste).
    /// - Returns: Entries ordered by `sort_order ASC` in FIFO mode or `sort_order DESC` in LIFO mode.
    public func stackEntries() -> [PasteStackEntry] {
        database.fetchStackEntries(lifo: settings().stackLIFO)
    }

    /// Enqueues an item into the Paste Stack (tail in FIFO mode, top/next in LIFO mode).
    /// - Parameter itemID: Clipboard item row identifier to enqueue.
    /// - Returns: Newly persisted `PasteStackEntry`.
    public func pushToStack(itemID: Int64) throws -> PasteStackEntry {
        let entry = try database.pushToStack(itemID: itemID)
        notifyChange()
        return entry
    }

    /// Persists a user-visible execution order where index 0 is the next entry to paste under the active FIFO/LIFO mode.
    /// - Parameter orderedEntryIDs: Entry IDs ordered from top (next to paste) to bottom.
    public func reorderStack(orderedEntryIDs: [Int64]) throws {
        // In LIFO mode, `sort_order DESC` selects the next item, so index 0 must receive the highest `sort_order`.
        let persistedOrder = settings().stackLIFO ? Array(orderedEntryIDs.reversed()) : orderedEntryIDs
        try database.reorderStack(orderedEntryIDs: persistedOrder)
        notifyChange()
    }

    /// Inspects and materializes the next Paste Stack entry according to `settings.stackLIFO` without removing it.
    /// - Returns: Tuple of `(entry, payload)` for the next queued entry, or `nil` when the queue is empty.
    public func peekNextStackEntry() -> (entry: PasteStackEntry, payload: MaterializedPayload?)? {
        let lifo = settings().stackLIFO
        guard let entry = database.peekNextStackEntry(lifo: lifo) else {
            return nil
        }
        return (entry: entry, payload: materialize(itemID: entry.itemID))
    }

    /// Pops and materializes the next Paste Stack entry according to `settings.stackLIFO`.
    /// - Returns: Materialized payload ready to paste, or `nil` when the stack is empty.
    public func popNextStackEntry() throws -> MaterializedPayload? {
        let lifo = settings().stackLIFO
        guard let popped = try database.popNextStackEntry(lifo: lifo) else {
            return nil
        }
        notifyChange()
        return materialize(itemID: popped.itemID)
    }

    /// Removes a specific Paste Stack entry by its exact entry ID and notifies listeners when a row was deleted.
    /// - Parameter entryID: Unique `paste_stack.id` identifier to remove.
    /// - Returns: `true` if the entry was present and removed; `false` if it was already absent.
    @discardableResult
    public func removeStackEntry(entryID: Int64) throws -> Bool {
        let removed = try database.removeStackEntry(entryID: entryID)
        if removed {
            notifyChange()
        }
        return removed
    }

    /// Removes multiple specific Paste Stack entries atomically while leaving all other queued entries intact.
    /// - Parameter entryIDs: Queue entry identifiers to remove.
    /// - Returns: Number of entries actually deleted.
    @discardableResult
    public func removeStackEntries(entryIDs: [Int64]) throws -> Int {
        let removed = try database.removeStackEntries(entryIDs: entryIDs)
        if removed > 0 {
            notifyChange()
        }
        return removed
    }

    /// Empties the Paste Stack queue.
    public func clearStack() throws {
        try database.clearStack()
        notifyChange()
    }

    // MARK: - Settings

    /// Returns the currently active `AppSettings` snapshot.
    public func settings() -> AppSettings {
        stateLock.lock()
        defer { stateLock.unlock() }
        return currentSettings
    }

    /// Mutates settings atomically, persists `settings.json`, and notifies listeners.
    /// - Parameter transform: In-place mutation closure.
    /// - Returns: Updated `AppSettings`.
    @discardableResult
    public func updateSettings(_ transform: (inout AppSettings) -> Void) -> AppSettings {
        stateLock.lock()
        transform(&currentSettings)
        let updated = currentSettings
        stateLock.unlock()

        persistSettings(updated)
        notifyChange()
        return updated
    }

    /// Replaces and persists the entire `AppSettings` object.
    /// - Parameter newSettings: Complete settings record to store.
    public func replaceSettings(_ newSettings: AppSettings) {
        stateLock.lock()
        currentSettings = newSettings
        stateLock.unlock()

        persistSettings(newSettings)
        notifyChange()
    }

    // MARK: - Diagnostics & Maintenance

    /// Returns distinct source applications ordered by descending item count without touching blob storage.
    /// Results are cached in memory under `stateLock` and invalidated on item mutations (`capture`,
    /// `deleteItems`, `clearHistory`, `pruneExpiredItems`, `importBackup`, `seedSyntheticItems`).
    /// - Parameter limit: Maximum number of facets to return (defaults to `25`); non-positive values return `[]`.
    /// - Returns: Source-application facets ordered by descending item count.
    public func distinctSourceApps(limit: Int = 25) -> [SourceAppFacet] {
        guard limit > 0 else { return [] }

        stateLock.lock()
        // Reuse the cached snapshot when it covers `limit` or already captured every distinct app in SQLite.
        if let cached = cachedSourceApps,
           limit <= cached.limit || cached.facets.count < cached.limit {
            let result = cached.facets.count <= limit
                ? cached.facets
                : Array(cached.facets.prefix(limit))
            stateLock.unlock()
            return result
        }
        let readVersion = sourceAppsCacheVersion
        stateLock.unlock()

        let fetched = database.distinctSourceApps(limit: limit)

        stateLock.lock()
        if sourceAppsCacheVersion == readVersion {
            // Avoid shrinking a wider snapshot populated concurrently by another reader.
            if let existing = cachedSourceApps,
               existing.limit > limit,
               existing.facets.count >= fetched.count {
                // Keep wider cached slice.
            } else {
                cachedSourceApps = (limit: limit, facets: fetched)
            }
        }
        stateLock.unlock()
        return fetched
    }

    /// Collects live counts, disk usage, and source-application facets.
    public func stats() -> StorageStats {
        let usage = blobStore.diskUsage()
        return StorageStats(
            totalItems: database.countItems(),
            pinnedItems: database.countPinnedItems(),
            pinboardCount: pinboards().count,
            stackCount: database.fetchStackEntries().count,
            hotIndexCount: hotIndex.count,
            databaseBytes: database.databaseFileBytes(),
            blobBytes: usage.blobBytes,
            thumbnailBytes: usage.thumbnailBytes,
            distinctSourceApps: distinctSourceApps(limit: 100)
        )
    }

    /// Applies the active retention policy and `maxHistoryCount` cap to unpinned items.
    /// - Parameter now: Reference date for computing retention cutoff.
    /// - Returns: Number of expired or capped items deleted.
    @discardableResult
    public func pruneExpiredItems(now: Date = Date()) throws -> Int {
        let activeSettings = settings()
        let cutoff = activeSettings.retentionPolicy.maxAgeSeconds.map { now.addingTimeInterval(-$0) }
        let deleted = try database.pruneExpiredItems(olderThan: cutoff, maxHistoryCount: activeSettings.maxHistoryCount)
        if deleted > 0 {
            flushPendingWrites()
            refreshCachedStateAfterBulkMutation(rehydrateIndex: true, invalidatePinboards: false)
            let refs = database.referencedHashes()
            blobStore.removeUnreferenced(keepHashes: refs.blobHashes, keepThumbHashes: refs.thumbHashes)
            notifyChange()
        }
        return deleted
    }

    /// Garbage-collects unreferenced blobs and thumbnails, truncates the WAL journal, and vacuums SQLite.
    public func vacuum() throws {
        flushPendingWrites()
        let refs = database.referencedHashes()
        blobStore.removeUnreferenced(keepHashes: refs.blobHashes, keepThumbHashes: refs.thumbHashes)
        try database.vacuum()
    }

    // MARK: - Backup & Restore

    /// Exports settings, pinboards, metadata, and optional binary payloads into a portable JSON archive.
    /// - Parameters:
    ///   - url: Destination JSON file URL.
    ///   - includeImages: When `true`, embeds image blobs encoded as base64.
    /// - Returns: Number of items written to the archive.
    @discardableResult
    public func exportBackup(to url: URL, includeImages: Bool = true) throws -> Int {
        flushPendingWrites()
        let pinboards = database.fetchPinboards()
        let pinboardNamesByID = Dictionary(uniqueKeysWithValues: pinboards.map { ($0.id, $0.name) })
        let allItems = database.fetchAllItemsForBackup()

        var records: [BackupItemRecord] = []
        records.reserveCapacity(allItems.count)

        for item in allItems {
            let materialized = materialize(itemID: item.id)
            let names = item.pinboardIDs.compactMap { pinboardNamesByID[$0] }
            records.append(BackupItemRecord(
                item: item,
                pinboardNames: names,
                plainText: materialized?.plainText,
                rtfBase64: materialized?.rtfData?.base64EncodedString(),
                htmlBase64: materialized?.htmlData?.base64EncodedString(),
                imageBase64: includeImages ? materialized?.imageData?.base64EncodedString() : nil
            ))
        }

        let archive = BackupArchive(
            version: 1,
            exportedAt: Date(),
            settings: settings(),
            pinboards: pinboards,
            items: records
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        do {
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let data = try encoder.encode(archive)
            try data.write(to: url, options: .atomic)
            return records.count
        } catch {
            throw ClipJetError.blobIOFailed("Backup export failed: \(error.localizedDescription)")
        }
    }

    /// Restores pinboards, items, and embedded blobs from a JSON `BackupArchive`.
    /// - Parameter url: Source backup archive URL.
    /// - Returns: Number of items imported.
    @discardableResult
    public func importBackup(from url: URL) throws -> Int {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ClipJetError.backupCorrupted("Unable to read backup file: \(error.localizedDescription)")
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive: BackupArchive
        do {
            archive = try decoder.decode(BackupArchive.self, from: data)
        } catch {
            throw ClipJetError.backupCorrupted("Invalid JSON archive: \(error.localizedDescription)")
        }

        guard archive.version == 1 else {
            throw ClipJetError.backupCorrupted("Unsupported backup version \(archive.version).")
        }

        // Map pinboard names case-insensitively to avoid duplicating existing pinboards on repeated imports.
        var didMutatePinboards = false
        var didMutateItems = false
        var completedBulkRefresh = false
        defer {
            // Ensure caches cannot remain stale if an error aborts import partway through.
            if !completedBulkRefresh && (didMutatePinboards || didMutateItems) {
                stateLock.lock()
                if didMutateItems {
                    cachedSourceApps = nil
                    sourceAppsCacheVersion &+= 1
                }
                if didMutatePinboards {
                    cachedPinboards = nil
                    pinboardsCacheVersion &+= 1
                }
                stateLock.unlock()
            }
        }

        var pinboardIDByName: [String: Int64] = [:]
        for existing in database.fetchPinboards() {
            pinboardIDByName[existing.name.lowercased()] = existing.id
        }
        for backupPinboard in archive.pinboards {
            let key = backupPinboard.name.lowercased()
            if pinboardIDByName[key] == nil {
                let created = try database.createPinboard(name: backupPinboard.name, color: backupPinboard.color)
                pinboardIDByName[key] = created.id
                didMutatePinboards = true
            }
        }

        var importedCount = 0
        for record in archive.items {
            var item = record.item
            item.id = 0
            item.pinboardIDs = []

            let fullText = record.plainText
            if let fullText, fullText.utf8.count > SQLiteDatabase.maxInlineTextBytes {
                item.textBlobHash = try blobStore.writeBlob(Data(fullText.utf8), fileExtension: "txt")
            }

            if let rtfBase64 = record.rtfBase64, let rtfData = Data(base64Encoded: rtfBase64), !rtfData.isEmpty {
                item.richBlobHash = try blobStore.writeBlob(rtfData, fileExtension: "rtf")
                item.richFormat = "rtf"
            } else if let htmlBase64 = record.htmlBase64, let htmlData = Data(base64Encoded: htmlBase64), !htmlData.isEmpty {
                item.richBlobHash = try blobStore.writeBlob(htmlData, fileExtension: "html")
                item.richFormat = "html"
            }

            var imageExt: String?
            if let imageBase64 = record.imageBase64, let imageData = Data(base64Encoded: imageBase64), !imageData.isEmpty {
                imageExt = "png"
                let hash = try blobStore.writeBlob(imageData, fileExtension: imageExt)
                item.imageBlobHash = hash
                let thumb = blobStore.writeThumbnail(from: imageData, hash: hash)
                item.thumbnailHash = thumb.thumbnailHash
                item.imageWidth = thumb.width ?? item.imageWidth
                item.imageHeight = thumb.height ?? item.imageHeight
            }

            let upserted = try database.upsertItem(
                item,
                fullText: fullText,
                imageExtension: imageExt,
                preserveMetadataOnConflict: true
            )
            didMutateItems = true
            let storedID = upserted.item.id

            for name in record.pinboardNames {
                if let pinboardID = pinboardIDByName[name.lowercased()] {
                    try database.addItems([storedID], toPinboard: pinboardID)
                    didMutatePinboards = true
                }
            }
            importedCount += 1
        }

        refreshCachedStateAfterBulkMutation(rehydrateIndex: true, invalidatePinboards: true)
        completedBulkRefresh = true
        notifyChange()
        return importedCount
    }

    /// Populates the database with realistic mixed English, Chinese, code, URL, and color entries.
    /// - Parameter count: Number of synthetic items to insert.
    public func seedSyntheticItems(count: Int) throws {
        guard count > 0 else { return }
        let entries = Self.makeSyntheticBatch(count: count, startingIndex: 0)
        try database.upsertBatch(entries)
        refreshCachedStateAfterBulkMutation(rehydrateIndex: true, invalidatePinboards: false)
        notifyChange()
    }

    // MARK: - Internal Helpers

    static func makeSyntheticBatch(
        count: Int,
        startingIndex: Int,
        baseDate: Date = Date()
    ) -> [(item: ClipboardItem, fullText: String?, imageExtension: String?)] {
        let apps: [(bundle: String, name: String)] = [
            ("com.apple.dt.Xcode", "Xcode"),
            ("com.apple.Safari", "Safari"),
            ("com.googlecode.iterm2", "iTerm2"),
            ("com.microsoft.VSCode", "VS Code"),
            ("com.tinyspeck.slackmacgap", "Slack"),
            ("com.linear", "Linear")
        ]
        let colors = ["#3B82F6", "#10B981", "#F97316", "#EF4444", "#8B5CF6", "#14B8A6", "#EC4899"]

        var batch: [(item: ClipboardItem, fullText: String?, imageExtension: String?)] = []
        batch.reserveCapacity(count)

        for offset in 0..<count {
            let idx = startingIndex + offset
            let app = apps[idx % apps.count]
            let copiedAt = baseDate.addingTimeInterval(-Double(offset) * 18.0)
            let payload: CapturedPayload

            switch idx % 6 {
            case 0:
                payload = CapturedPayload(
                    plainText: "Release checklist #\(idx): verify WAL checkpoint, FTS5 search latency, and backup archive integrity before shipping v1.\(idx % 9).",
                    sourceBundleID: app.bundle,
                    sourceAppName: app.name,
                    copiedAt: copiedAt
                )
            case 1:
                payload = CapturedPayload(
                    plainText: "排查记录 #\(idx)：优化数据库慢查询索引，确认剪贴板历史搜索在中文关键词与混合筛选下保持毫秒级响应。",
                    sourceBundleID: app.bundle,
                    sourceAppName: app.name,
                    copiedAt: copiedAt
                )
            case 2:
                payload = CapturedPayload(
                    plainText: """
                    func fetchSnippet\(idx)(limit: Int) -> [ClipboardItem] {
                        let query = SearchQuery(text: "checkpoint", types: [.code], limit: limit)
                        return store.search(query)
                    }
                    """,
                    sourceBundleID: "com.apple.dt.Xcode",
                    sourceAppName: "Xcode",
                    copiedAt: copiedAt
                )
            case 3:
                payload = CapturedPayload(
                    plainText: "SELECT id, type, source_app, last_copied_at FROM items WHERE id > \(idx) ORDER BY last_copied_at DESC LIMIT 50;",
                    sourceBundleID: "com.googlecode.iterm2",
                    sourceAppName: "iTerm2",
                    copiedAt: copiedAt
                )
            case 4:
                payload = CapturedPayload(
                    plainText: "https://docs.clipjet.local/releases/\(idx)?tab=benchmark&mode=wal",
                    sourceBundleID: "com.apple.Safari",
                    sourceAppName: "Safari",
                    copiedAt: copiedAt
                )
            default:
                let hex = colors[idx % colors.count]
                if idx % 12 == 5 {
                    payload = CapturedPayload(
                        plainText: """
                        {"id": \(idx), "service": "clipjet", "status": "ok", "region": "local", "wal": true}
                        """,
                        sourceBundleID: "com.microsoft.VSCode",
                        sourceAppName: "VS Code",
                        copiedAt: copiedAt
                    )
                } else {
                    payload = CapturedPayload(
                        plainText: hex,
                        sourceBundleID: app.bundle,
                        sourceAppName: app.name,
                        copiedAt: copiedAt
                    )
                }
            }

            let classified = ContentClassifier.classify(payload: payload)
            let hash = ContentClassifier.contentHash(for: payload, type: classified.type)
            let text = classified.normalizedText
            let item = ClipboardItem(
                id: 0,
                contentHash: hash,
                type: classified.type,
                title: nil,
                preview: classified.preview,
                filePaths: payload.filePaths,
                sourceBundleID: payload.sourceBundleID,
                sourceAppName: payload.sourceAppName,
                charCount: text?.count ?? 0,
                byteSize: Int64(text?.utf8.count ?? 0),
                colorHex: classified.color?.hexString,
                copyCount: 1,
                createdAt: copiedAt,
                lastCopiedAt: copiedAt,
                pinboardIDs: []
            )
            batch.append((item: item, fullText: text, imageExtension: nil))
        }
        return batch
    }

    /// Invalidates the cached pinboards snapshot and advances its generation counter.
    private func invalidatePinboardsCache() {
        stateLock.lock()
        cachedPinboards = nil
        pinboardsCacheVersion &+= 1
        stateLock.unlock()
    }

    /// Invalidates derived caches and refreshes aggregate counters after bulk item mutations.
    /// - Parameters:
    ///   - rehydrateIndex: When `true`, reloads `HotIndex` from SQLite.
    ///   - invalidatePinboards: When `true`, also clears the cached pinboards list.
    private func refreshCachedStateAfterBulkMutation(rehydrateIndex: Bool, invalidatePinboards: Bool) {
        // Clear read caches before rehydrating so concurrent readers cannot observe pre-mutation snapshots.
        stateLock.lock()
        cachedSourceApps = nil
        sourceAppsCacheVersion &+= 1
        if invalidatePinboards {
            cachedPinboards = nil
            pinboardsCacheVersion &+= 1
        }
        stateLock.unlock()

        let total = database.countItems()
        if rehydrateIndex {
            let hydrated = database.fetchHydrationEntries(
                limit: hotIndexCapacity,
                maxSearchBytes: HotIndex.maxEntrySearchBytes
            )
            hotIndex.replaceAll(hydrated, totalDBCount: total)
            hotIndex.setAllPinnedLoaded(true)
        }
        stateLock.lock()
        cachedTotalCount = total
        stateLock.unlock()
    }

    /// Merges two descending-recency sorted item arrays without duplicates.
    private static func mergeByRecency(_ lhs: [ClipboardItem], _ rhs: [ClipboardItem]) -> [ClipboardItem] {
        var result: [ClipboardItem] = []
        result.reserveCapacity(lhs.count + rhs.count)
        var seen = Set<Int64>()
        seen.reserveCapacity(lhs.count + rhs.count)

        var i = 0
        var j = 0
        while i < lhs.count && j < rhs.count {
            let left = lhs[i]
            let right = rhs[j]
            let pickLeft: Bool
            let leftTime = left.lastCopiedAt.timeIntervalSince1970
            let rightTime = right.lastCopiedAt.timeIntervalSince1970
            if leftTime != rightTime {
                pickLeft = leftTime > rightTime
            } else {
                pickLeft = left.id >= right.id
            }

            if pickLeft {
                if seen.insert(left.id).inserted { result.append(left) }
                i += 1
            } else {
                if seen.insert(right.id).inserted { result.append(right) }
                j += 1
            }
        }
        while i < lhs.count {
            if seen.insert(lhs[i].id).inserted { result.append(lhs[i]) }
            i += 1
        }
        while j < rhs.count {
            if seen.insert(rhs[j].id).inserted { result.append(rhs[j]) }
            j += 1
        }
        return result
    }

    /// Applies `(offset, limit)` pagination to an ordered item slice.
    private static func paginate(_ items: [ClipboardItem], offset: Int, limit: Int) -> [ClipboardItem] {
        guard limit > 0, offset >= 0, offset < items.count else { return [] }
        let end = min(offset + limit, items.count)
        return Array(items[offset..<end])
    }

    private func notifyChange() {
        onChange?()
    }

    private static func loadSettings(from url: URL) -> AppSettings {
        guard let data = try? Data(contentsOf: url) else {
            return AppSettings()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    private func persistSettings(_ settings: AppSettings) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: settingsURL, options: .atomic)
    }
}
