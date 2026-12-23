import Darwin
import Foundation

/// Thread-safe in-memory index keeping the most recent clipboard entries (and all pinned items
/// when hydrated by `ClipJetStore`) ready for sub-millisecond interactive search and shelf rendering.
public final class HotIndex: @unchecked Sendable {
    private struct Entry {
        var item: ClipboardItem
        var searchBlobUTF8: [UInt8]
        var sourceAppUTF8: [UInt8]
        var sourceBundleLower: String?
        var pinboardSet: Set<Int64>
        var lastCopiedUnix: TimeInterval

        init(item: ClipboardItem) {
            self.item = item
            self.searchBlobUTF8 = Array(HotIndex.makeSearchBlob(for: item).utf8)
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
        let built = sorted.map(Entry.init)

        lock.lock()
        entries = built
        trimUnpinnedLocked()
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
        let newEntry = Entry(item: item)

        lock.lock()
        defer { lock.unlock() }

        if let existingIndex = entries.firstIndex(where: { $0.item.id == item.id }) {
            entries.remove(at: existingIndex)
        }
        insertSortedLocked(newEntry)
        trimUnpinnedLocked()
    }

    /// Updates metadata for an item already present in the index without dropping it if absent.
    /// - Parameter item: Updated clipboard item snapshot.
    public func update(_ item: ClipboardItem) {
        lock.lock()
        defer { lock.unlock() }

        guard let existingIndex = entries.firstIndex(where: { $0.item.id == item.id }) else {
            return
        }
        let updated = Entry(item: item)
        let orderUnchanged = entries[existingIndex].lastCopiedUnix == updated.lastCopiedUnix
        if orderUnchanged {
            entries[existingIndex] = updated
        } else {
            entries.remove(at: existingIndex)
            insertSortedLocked(updated)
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
            let bounds = query.dateRange.bounds()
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
        var idx = entries.count - 1
        while idx >= 0 && toDrop > 0 {
            if entries[idx].pinboardSet.isEmpty {
                entries.remove(at: idx)
                toDrop -= 1
            }
            idx -= 1
        }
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
