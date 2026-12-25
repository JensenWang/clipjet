import Darwin
import Foundation

/// Thread-safe in-memory index keeping the most recent clipboard entries (and all pinned items
/// when hydrated by `ClipJetStore`) ready for sub-millisecond interactive search and shelf rendering.
public final class HotIndex: @unchecked Sendable {
    /// Maximum UTF-8 byte length of `search_lower` retained in memory per resident entry.
    /// Entries at or below this limit are searched completely in memory; larger entries retain their
    /// compact preview/metadata and set `hasUnindexedTail = true` so `ClipJetStore` only probes SQLite
    /// for those few unmatched oversized candidates.
    static let maxEntrySearchBytes = 8_192

    /// Result of attempting to answer a structured search query from resident memory.
    enum SearchAttempt {
        /// Exact paginated results matching SQLite ordering and filtering without hitting disk.
        case exact([ClipboardItem])
        /// Scan covered all relevant rows except `overflowIDs`, whose full text exceeded
        /// `maxEntrySearchBytes` and did not match in their compact preview/metadata.
        /// `hotMatches` contains up to `query.offset + query.limit` matched items in recency order.
        case needsOverflowCheck(hotMatches: [ClipboardItem], overflowIDs: [Int64])
        /// Resident data cannot guarantee completeness; caller must execute against SQLite.
        case fallbackToDatabase
    }

    private struct OrderKey: Equatable {
        var unix: TimeInterval
        var id: Int64

        /// Returns `true` when `lhs` sorts before (is more recent than) `rhs` in descending recency order.
        @inline(__always)
        static func isOrderedBefore(_ lhs: OrderKey, _ rhs: OrderKey) -> Bool {
            if lhs.unix != rhs.unix {
                return lhs.unix > rhs.unix
            }
            return lhs.id > rhs.id
        }

        /// Returns `true` when `lhs` is at least as recent as `rhs`.
        @inline(__always)
        static func isAtLeastAsRecent(_ lhs: OrderKey, as rhs: OrderKey) -> Bool {
            lhs == rhs || isOrderedBefore(lhs, rhs)
        }
    }

    private struct Entry {
        var item: ClipboardItem
        var searchBlobUTF8: [UInt8]
        var hasUnindexedTail: Bool
        var sourceAppUTF8: [UInt8]
        var sourceBundleLower: String?
        var pinboardSet: Set<Int64>
        var lastCopiedUnix: TimeInterval

        init(item: ClipboardItem, searchLower: String? = nil, hasUnindexedTail: Bool? = nil) {
            self.item = item
            if let searchLower, searchLower.utf8.count <= HotIndex.maxEntrySearchBytes {
                self.searchBlobUTF8 = Array(searchLower.utf8)
                self.hasUnindexedTail = hasUnindexedTail ?? false
            } else {
                self.searchBlobUTF8 = Array(HotIndex.makeSearchBlob(for: item).utf8)
                if let hasUnindexedTail {
                    self.hasUnindexedTail = hasUnindexedTail
                } else if let searchLower {
                    self.hasUnindexedTail = searchLower.utf8.count > HotIndex.maxEntrySearchBytes
                } else {
                    // Without SQLite's `search_lower`, conservatively flag items whose full text outgrew preview.
                    self.hasUnindexedTail = item.charCount > item.preview.count
                }
            }
            self.sourceAppUTF8 = Array(HotIndex.makeSourceAppBlob(for: item).utf8)
            self.sourceBundleLower = item.sourceBundleID?.lowercased()
            self.pinboardSet = Set(item.pinboardIDs)
            self.lastCopiedUnix = item.lastCopiedAt.timeIntervalSince1970
        }

        /// Rebuilds metadata fields while preserving an already-hydrated `searchBlobUTF8` and tail flag.
        init(item: ClipboardItem, preservingSearchBlobFrom previous: Entry) {
            self.item = item
            self.searchBlobUTF8 = previous.searchBlobUTF8
            self.hasUnindexedTail = previous.hasUnindexedTail
            self.sourceAppUTF8 = Array(HotIndex.makeSourceAppBlob(for: item).utf8)
            self.sourceBundleLower = item.sourceBundleID?.lowercased()
            self.pinboardSet = Set(item.pinboardIDs)
            self.lastCopiedUnix = item.lastCopiedAt.timeIntervalSince1970
        }
    }

    private let capacity: Int
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var allPinnedLoaded: Bool = false
    /// Lower recency bound `(lastCopiedUnix, id)` above which `entries` contains every database row
    /// with zero gaps. `nil` when all database rows fit in memory or no contiguous bound is established.
    private var contiguousFloor: OrderKey?

    /// Creates a bounded hot index.
    /// - Parameter capacity: Maximum number of unpinned recent entries kept resident in memory.
    public init(capacity: Int = 5_000) {
        self.capacity = max(1, capacity)
    }

    /// Number of entries currently stored in the hot index.
    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Replaces the entire index contents with items sorted by `lastCopiedAt DESC, id DESC`.
    /// - Parameter items: Items to load into memory.
    public func replaceAll(_ items: [ClipboardItem]) {
        let sorted = items.sorted(by: Self.isOrderedBefore)
        let built = sorted.map { Entry(item: $0) }

        lock.lock()
        entries = built
        contiguousFloor = nil
        trimUnpinnedLocked()
        lock.unlock()
    }

    /// Replaces the entire index contents using pre-fetched SQLite `search_lower` payloads and records
    /// the contiguous recency floor when the backing database has more rows than resident capacity.
    /// - Parameters:
    ///   - hydrated: Tuples of `(item, searchLower, hasUnindexedTail)` fetched from SQLite.
    ///   - totalDBCount: Total row count currently stored in SQLite.
    func replaceAll(
        _ hydrated: [(item: ClipboardItem, searchLower: String?, hasUnindexedTail: Bool)],
        totalDBCount: Int
    ) {
        var built = hydrated.map {
            Entry(item: $0.item, searchLower: $0.searchLower, hasUnindexedTail: $0.hasUnindexedTail)
        }
        built.sort(by: Self.isEntryOrderedBefore)

        lock.lock()
        entries = built
        contiguousFloor = nil
        trimUnpinnedLocked()

        // When SQLite holds older unpinned rows outside memory, anchor the gapless head floor at
        // the oldest entry within the top `capacity` recent window returned by hydration.
        if entries.count < totalDBCount && !entries.isEmpty {
            let floorIndex = min(capacity, entries.count) - 1
            let floorEntry = entries[floorIndex]
            contiguousFloor = OrderKey(unix: floorEntry.lastCopiedUnix, id: floorEntry.item.id)
        }
        lock.unlock()
    }

    /// Records whether every pinned item in the backing database is currently resident.
    func setAllPinnedLoaded(_ loaded: Bool) {
        lock.lock()
        allPinnedLoaded = loaded
        lock.unlock()
    }

    /// Inserts or updates an item at its sorted recency position and trims unpinned tail entries past capacity.
    /// - Parameter item: Newly captured or bumped clipboard item.
    public func upsertTop(_ item: ClipboardItem) {
        upsertTop(item, searchLower: nil, hasUnindexedTail: nil)
    }

    /// Inserts or updates an item along with its SQLite `search_lower` text so medium-length items
    /// (up to `maxEntrySearchBytes`) stay fully searchable in memory.
    /// - Parameters:
    ///   - item: Newly captured, bumped, or pinned clipboard item.
    ///   - searchLower: Pre-lowercased SQLite search blob if within budget or available.
    ///   - hasUnindexedTail: Optional explicit tail flag overriding byte-size inference.
    func upsertTop(_ item: ClipboardItem, searchLower: String?, hasUnindexedTail: Bool? = nil) {
        let newEntry = Entry(item: item, searchLower: searchLower, hasUnindexedTail: hasUnindexedTail)

        lock.lock()
        defer { lock.unlock() }

        if let existingIndex = entries.firstIndex(where: { $0.item.id == item.id }) {
            entries.remove(at: existingIndex)
        }
        insertSortedLocked(newEntry)
        trimUnpinnedLocked()
    }

    /// Updates metadata for an item already present in the index without dropping it if absent.
    /// Preserves an existing full-text search blob when searchable text fields did not change.
    /// - Parameter item: Updated clipboard item snapshot.
    public func update(_ item: ClipboardItem) {
        update(item, searchLower: nil, hasUnindexedTail: nil)
    }

    /// Updates an already-resident entry with optional refreshed `search_lower` content.
    /// - Parameters:
    ///   - item: Updated clipboard item snapshot.
    ///   - searchLower: Refreshed SQLite `search_lower` string when searchable text or metadata changed.
    ///   - hasUnindexedTail: Optional explicit overflow tail flag.
    func update(_ item: ClipboardItem, searchLower: String?, hasUnindexedTail: Bool? = nil) {
        lock.lock()
        defer { lock.unlock() }

        guard let existingIndex = entries.firstIndex(where: { $0.item.id == item.id }) else {
            return
        }
        let previous = entries[existingIndex]
        let updated: Entry
        if searchLower != nil || hasUnindexedTail != nil {
            updated = Entry(item: item, searchLower: searchLower, hasUnindexedTail: hasUnindexedTail)
        } else if Self.hasIdenticalSearchFields(previous.item, item) {
            updated = Entry(item: item, preservingSearchBlobFrom: previous)
        } else {
            updated = Entry(item: item)
        }

        let becameUnpinned = !previous.pinboardSet.isEmpty && updated.pinboardSet.isEmpty
        let orderUnchanged = previous.lastCopiedUnix == updated.lastCopiedUnix
        if orderUnchanged {
            entries[existingIndex] = updated
        } else {
            entries.remove(at: existingIndex)
            insertSortedLocked(updated)
        }
        // Unpinning an older pinned item can push unpinned count above capacity; evict the tail cleanly.
        if becameUnpinned {
            trimUnpinnedLocked()
        }
    }

    /// Removes all entries matching the supplied item identifiers.
    /// - Parameter ids: Item IDs to evict.
    public func remove(ids: Set<Int64>) {
        guard !ids.isEmpty else { return }
        lock.lock()
        entries.removeAll { ids.contains($0.item.id) }
        lock.unlock()
    }

    /// Evicts all unpinned entries while keeping pinned entries resident.
    public func clearUnpinned() {
        lock.lock()
        entries.removeAll { $0.pinboardSet.isEmpty }
        contiguousFloor = nil
        lock.unlock()
    }

    /// Returns the most recent items optionally scoped to a single pinboard.
    /// - Parameters:
    ///   - limit: Maximum number of items to return.
    ///   - pinboardID: Optional pinboard filter.
    /// - Returns: Items ordered by `lastCopiedAt DESC, id DESC`.
    public func recent(limit: Int, pinboardID: Int64?) -> [ClipboardItem] {
        guard limit > 0 else { return [] }

        lock.lock()
        defer { lock.unlock() }

        var result: [ClipboardItem] = []
        result.reserveCapacity(min(limit, entries.count))
        for entry in entries {
            if let pinboardID, !entry.pinboardSet.contains(pinboardID) {
                continue
            }
            result.append(entry.item)
            if result.count >= limit {
                break
            }
        }
        return result
    }

    /// Executes a linear sub-millisecond multi-term and multi-facet scan over resident entries.
    /// - Parameter query: Structured search query supporting ASCII and CJK substring AND terms.
    /// - Returns: Matching clipboard items paginated by `offset` and `limit`.
    public func search(_ query: SearchQuery) -> [ClipboardItem] {
        search(query, now: Date())
    }

    /// Executes a linear sub-millisecond multi-term and multi-facet scan over resident entries using an explicit reference date.
    /// - Parameters:
    ///   - query: Structured search query supporting ASCII and CJK substring AND terms.
    ///   - now: Reference timestamp used to resolve relative date bounds consistently with SQLite.
    /// - Returns: Matching clipboard items paginated by `offset` and `limit`.
    func search(_ query: SearchQuery, now: Date) -> [ClipboardItem] {
        guard query.limit > 0, query.offset >= 0 else { return [] }

        let termBytes: [[UInt8]] = query.text.isEmpty
            ? []
            : query.text
                .lowercased()
                .split(whereSeparator: { $0.isWhitespace })
                .map { Array($0.utf8) }
        let bundleFilter: String? = query.sourceBundleID.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed.lowercased()
        }
        let appFilterBytes: [UInt8]? = query.sourceAppQuery.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : Array(trimmed.lowercased().utf8)
        }
        // Skip Calendar.current day-boundary calculation when no date filter is active.
        let minUnix: TimeInterval?
        let maxUnix: TimeInterval?
        if query.dateRange == .all {
            minUnix = nil
            maxUnix = nil
        } else {
            let bounds = query.dateRange.bounds(now: now)
            minUnix = bounds.start?.timeIntervalSince1970
            maxUnix = bounds.end?.timeIntervalSince1970
        }
        let typeFilter = query.types
        let pinboardID = query.pinboardID
        let pinnedOnly = query.pinnedOnly

        lock.lock()
        defer { lock.unlock() }

        let hasFilters = pinnedOnly
            || pinboardID != nil
            || !typeFilter.isEmpty
            || minUnix != nil
            || maxUnix != nil
            || bundleFilter != nil
            || appFilterBytes != nil
            || !termBytes.isEmpty

        // Fast path for unfiltered shelf opening and pagination: slice directly without per-entry checks.
        if !hasFilters {
            guard query.offset < entries.count else { return [] }
            let end = min(query.offset + query.limit, entries.count)
            var matched: [ClipboardItem] = []
            matched.reserveCapacity(end - query.offset)
            for idx in query.offset..<end {
                matched.append(entries[idx].item)
            }
            return matched
        }

        var matched: [ClipboardItem] = []
        matched.reserveCapacity(min(query.limit, 128))
        var skipped = 0

        // Borrow each Entry through UnsafeBufferPointer to avoid copying its ARC-managed fields on non-matches.
        entries.withUnsafeBufferPointer { buffer in
            for idx in 0..<buffer.count {
                if let minUnix, buffer[idx].lastCopiedUnix < minUnix {
                    // Entries are strictly ordered by lastCopiedUnix DESC, so no later entry can match.
                    break
                }
                if let maxUnix, buffer[idx].lastCopiedUnix >= maxUnix {
                    continue
                }
                if pinnedOnly && buffer[idx].pinboardSet.isEmpty {
                    continue
                }
                if let pinboardID, !buffer[idx].pinboardSet.contains(pinboardID) {
                    continue
                }
                if !typeFilter.isEmpty && !typeFilter.contains(buffer[idx].item.type) {
                    continue
                }
                if let bundleFilter {
                    guard buffer[idx].sourceBundleLower == bundleFilter else { continue }
                }
                if let appFilterBytes {
                    guard Self.utf8Contains(buffer[idx].sourceAppUTF8, needle: appFilterBytes) else { continue }
                }
                if !termBytes.isEmpty {
                    var allMatched = true
                    for needle in termBytes where !Self.utf8Contains(buffer[idx].searchBlobUTF8, needle: needle) {
                        allMatched = false
                        break
                    }
                    if !allMatched {
                        continue
                    }
                }

                if skipped < query.offset {
                    skipped += 1
                    continue
                }
                matched.append(buffer[idx].item)
                if matched.count >= query.limit {
                    break
                }
            }
        }
        return matched
    }

    /// Attempts to satisfy `query` with exact SQLite parity from memory, supporting both
    /// complete-universe queries (when all rows or all pinned rows are resident) and hot-head queries
    /// (when the contiguous recent window already yields `offset + limit` matches).
    /// - Parameters:
    ///   - query: Structured search query combining optional text and facet filters.
    ///   - totalDBCount: Total item count currently persisted in SQLite.
    ///   - now: Reference timestamp for relative date bounds.
    /// - Returns: Exact results, a bounded overflow probe list, or `.fallbackToDatabase`.
    func searchWithOverflow(_ query: SearchQuery, totalDBCount: Int, now: Date) -> SearchAttempt {
        guard query.limit > 0, query.offset >= 0 else { return .exact([]) }
        let (needed, didOverflow) = query.offset.addingReportingOverflow(query.limit)
        guard !didOverflow else { return .fallbackToDatabase }

        let termBytes: [[UInt8]] = query.text.isEmpty
            ? []
            : query.text
                .lowercased()
                .split(whereSeparator: { $0.isWhitespace })
                .map { Array($0.utf8) }
        let bundleFilter: String? = query.sourceBundleID.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed.lowercased()
        }
        let appFilterBytes: [UInt8]? = query.sourceAppQuery.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : Array(trimmed.lowercased().utf8)
        }
        let minUnix: TimeInterval?
        let maxUnix: TimeInterval?
        if query.dateRange == .all {
            minUnix = nil
            maxUnix = nil
        } else {
            let bounds = query.dateRange.bounds(now: now)
            minUnix = bounds.start?.timeIntervalSince1970
            maxUnix = bounds.end?.timeIntervalSince1970
        }
        let typeFilter = query.types
        let pinboardID = query.pinboardID
        let pinnedOnly = query.pinnedOnly
        let hasText = !termBytes.isEmpty

        lock.lock()
        defer { lock.unlock() }

        let isCompleteUniverse = (totalDBCount <= entries.count)
            || ((pinnedOnly || pinboardID != nil) && allPinnedLoaded)

        if !isCompleteUniverse && contiguousFloor == nil {
            return .fallbackToDatabase
        }

        let hasFilters = pinnedOnly
            || pinboardID != nil
            || !typeFilter.isEmpty
            || minUnix != nil
            || maxUnix != nil
            || bundleFilter != nil
            || appFilterBytes != nil
            || hasText

        // O(1) unfiltered slice path for opening the shelf and paginating within the contiguous head.
        if !hasFilters {
            if isCompleteUniverse {
                guard query.offset < entries.count else { return .exact([]) }
                let end = min(needed, entries.count)
                var matched: [ClipboardItem] = []
                matched.reserveCapacity(end - query.offset)
                for idx in query.offset..<end {
                    matched.append(entries[idx].item)
                }
                return .exact(matched)
            }
            if let floor = contiguousFloor, needed <= entries.count {
                let tailEntry = entries[needed - 1]
                let tailKey = OrderKey(unix: tailEntry.lastCopiedUnix, id: tailEntry.item.id)
                if OrderKey.isAtLeastAsRecent(tailKey, as: floor) {
                    var matched: [ClipboardItem] = []
                    matched.reserveCapacity(query.limit)
                    for idx in query.offset..<needed {
                        matched.append(entries[idx].item)
                    }
                    return .exact(matched)
                }
            }
            return .fallbackToDatabase
        }

        var matched: [ClipboardItem] = []
        matched.reserveCapacity(min(needed, 128))
        var unmatchedOverflowIDs: [Int64] = []
        var crossedContiguousFloor = false
        let floor = isCompleteUniverse ? nil : contiguousFloor

        entries.withUnsafeBufferPointer { buffer in
            for idx in 0..<buffer.count {
                if let floor {
                    let key = OrderKey(unix: buffer[idx].lastCopiedUnix, id: buffer[idx].item.id)
                    if !OrderKey.isAtLeastAsRecent(key, as: floor) {
                        crossedContiguousFloor = true
                        break
                    }
                }
                if let minUnix, buffer[idx].lastCopiedUnix < minUnix {
                    break
                }
                if let maxUnix, buffer[idx].lastCopiedUnix >= maxUnix {
                    continue
                }
                if pinnedOnly && buffer[idx].pinboardSet.isEmpty {
                    continue
                }
                if let pinboardID, !buffer[idx].pinboardSet.contains(pinboardID) {
                    continue
                }
                if !typeFilter.isEmpty && !typeFilter.contains(buffer[idx].item.type) {
                    continue
                }
                if let bundleFilter {
                    guard buffer[idx].sourceBundleLower == bundleFilter else { continue }
                }
                if let appFilterBytes {
                    guard Self.utf8Contains(buffer[idx].sourceAppUTF8, needle: appFilterBytes) else { continue }
                }
                if hasText {
                    var allMatched = true
                    for needle in termBytes where !Self.utf8Contains(buffer[idx].searchBlobUTF8, needle: needle) {
                        allMatched = false
                        break
                    }
                    if !allMatched {
                        // Record only oversized entries that passed all non-text facets and rank ahead of the
                        // N-th in-memory match, because only those can enter the final top-(offset + limit) slice.
                        if buffer[idx].hasUnindexedTail {
                            unmatchedOverflowIDs.append(buffer[idx].item.id)
                        }
                        continue
                    }
                }

                matched.append(buffer[idx].item)
                if matched.count >= needed {
                    break
                }
            }
        }

        // If `minUnix` is strictly newer than the contiguous floor, no omitted row in SQLite can satisfy the date bound.
        let exhaustedByDateCutoff: Bool
        if let minUnix, let floor, floor.unix < minUnix {
            exhaustedByDateCutoff = true
        } else {
            exhaustedByDateCutoff = false
        }

        let scanIsComplete = isCompleteUniverse
            || matched.count >= needed
            || (exhaustedByDateCutoff && !crossedContiguousFloor)

        guard scanIsComplete else {
            return .fallbackToDatabase
        }

        if unmatchedOverflowIDs.isEmpty {
            guard query.offset < matched.count else { return .exact([]) }
            let end = min(needed, matched.count)
            return .exact(Array(matched[query.offset..<end]))
        }
        return .needsOverflowCheck(hotMatches: matched, overflowIDs: unmatchedOverflowIDs)
    }

    /// Reports whether the hot index holds enough items to answer `query` with exact parity against SQLite.
    /// - Parameters:
    ///   - query: Structured search query being routed.
    ///   - totalDBCount: Total row count currently stored in SQLite.
    /// - Returns: `true` when answering from memory cannot omit older matching rows.
    public func canFullySatisfy(_ query: SearchQuery, totalDBCount: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        // If every database row fits in the resident set, no older rows can be missed.
        if totalDBCount <= capacity && entries.count >= totalDBCount {
            return true
        }
        if totalDBCount <= entries.count {
            return true
        }
        // Pinboard and pinned-only queries stay exact when all pinned rows are hydrated.
        if (query.pinnedOnly || query.pinboardID != nil) && allPinnedLoaded {
            return true
        }
        // Unfiltered pagination is exact as long as the requested slice stays within the contiguous recent head.
        if query.isEmpty && query.pinboardID == nil {
            let contiguousHead = min(capacity, entries.count)
            return query.offset >= 0 && query.offset + query.limit <= contiguousHead
        }
        return false
    }

    // MARK: - Private Helpers

    private static func isOrderedBefore(_ lhs: ClipboardItem, _ rhs: ClipboardItem) -> Bool {
        let lhsTime = lhs.lastCopiedAt.timeIntervalSince1970
        let rhsTime = rhs.lastCopiedAt.timeIntervalSince1970
        if lhsTime != rhsTime {
            return lhsTime > rhsTime
        }
        return lhs.id > rhs.id
    }

    private func insertSortedLocked(_ entry: Entry) {
        if entries.isEmpty || Self.isEntryOrderedBefore(entry, entries[0]) {
            entries.insert(entry, at: 0)
            return
        }
        // Binary search keeps occasional backdated inserts fast.
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if Self.isEntryOrderedBefore(entry, entries[mid]) {
                high = mid
            } else {
                low = mid + 1
            }
        }
        entries.insert(entry, at: low)
    }

    private static func isEntryOrderedBefore(_ lhs: Entry, _ rhs: Entry) -> Bool {
        if lhs.lastCopiedUnix != rhs.lastCopiedUnix {
            return lhs.lastCopiedUnix > rhs.lastCopiedUnix
        }
        return lhs.item.id > rhs.item.id
    }

    private func trimUnpinnedLocked() {
        var unpinnedCount = 0
        for entry in entries where entry.pinboardSet.isEmpty {
            unpinnedCount += 1
        }
        guard unpinnedCount > capacity else { return }

        var toDrop = unpinnedCount - capacity
        var highestEvictedKey: OrderKey?
        var idx = entries.count - 1
        while idx >= 0 && toDrop > 0 {
            if entries[idx].pinboardSet.isEmpty {
                let evictedKey = OrderKey(unix: entries[idx].lastCopiedUnix, id: entries[idx].item.id)
                if let current = highestEvictedKey {
                    if OrderKey.isOrderedBefore(evictedKey, current) {
                        highestEvictedKey = evictedKey
                    }
                } else {
                    highestEvictedKey = evictedKey
                }
                entries.remove(at: idx)
                toDrop -= 1
            }
            idx -= 1
        }

        guard let evicted = highestEvictedKey else { return }
        // Advance `contiguousFloor` whenever an eviction reaches or crosses the previous floor (or
        // happens for the first time), anchoring it at the oldest remaining item strictly newer than `evicted`.
        let needsFloorUpdate: Bool
        if let floor = contiguousFloor {
            needsFloorUpdate = OrderKey.isAtLeastAsRecent(evicted, as: floor)
        } else {
            needsFloorUpdate = true
        }
        if needsFloorUpdate {
            var newFloor: OrderKey?
            for entry in entries.reversed() {
                let key = OrderKey(unix: entry.lastCopiedUnix, id: entry.item.id)
                if OrderKey.isOrderedBefore(key, evicted) {
                    newFloor = key
                    break
                }
            }
            contiguousFloor = newFloor
        }
    }

    private static func hasIdenticalSearchFields(_ lhs: ClipboardItem, _ rhs: ClipboardItem) -> Bool {
        lhs.title == rhs.title
            && lhs.preview == rhs.preview
            && lhs.charCount == rhs.charCount
            && lhs.filePaths == rhs.filePaths
            && lhs.colorHex == rhs.colorHex
            && lhs.sourceAppName == rhs.sourceAppName
            && lhs.sourceBundleID == rhs.sourceBundleID
    }

    private static func makeSearchBlob(for item: ClipboardItem) -> String {
        var parts: [String] = []
        parts.reserveCapacity(6)
        if let title = item.title, !title.isEmpty { parts.append(title) }
        if !item.preview.isEmpty { parts.append(item.preview) }
        if !item.filePaths.isEmpty { parts.append(item.filePaths.joined(separator: "\n")) }
        if let colorHex = item.colorHex, !colorHex.isEmpty { parts.append(colorHex) }
        if let sourceApp = item.sourceAppName, !sourceApp.isEmpty { parts.append(sourceApp) }
        if let bundleID = item.sourceBundleID, !bundleID.isEmpty { parts.append(bundleID) }
        return parts.joined(separator: "\n").lowercased()
    }

    private static func makeSourceAppBlob(for item: ClipboardItem) -> String {
        let name = item.sourceAppName ?? ""
        let bundle = item.sourceBundleID ?? ""
        return (name + "\n" + bundle).lowercased()
    }

    // UTF-8 is self-synchronizing, so byte-level memmem over pre-lowercased buffers matches exact
    // substrings for both ASCII and CJK without incurring ICU grapheme normalization overhead.
    @inline(__always)
    private static func utf8Contains(_ haystack: [UInt8], needle: [UInt8]) -> Bool {
        if needle.isEmpty { return true }
        if needle.count > haystack.count { return false }
        return haystack.withUnsafeBufferPointer { hBuf in
            needle.withUnsafeBufferPointer { nBuf in
                guard let hBase = hBuf.baseAddress, let nBase = nBuf.baseAddress else { return false }
                return memmem(hBase, hBuf.count, nBase, nBuf.count) != nil
            }
        }
    }
}
