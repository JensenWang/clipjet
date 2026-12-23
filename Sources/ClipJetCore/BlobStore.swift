import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Content-addressed disk store for large clipboard payloads (images, RTF, HTML, oversized text)
/// and downscaled PNG thumbnails. Files are sharded by the first two hex characters of SHA-256.
public final class BlobStore: @unchecked Sendable {
    /// Root storage directory containing `blobs/` and `thumbs/` subdirectories.
    public let rootURL: URL

    private let blobsDirectory: URL
    private let thumbsDirectory: URL
    private let fileManager = FileManager.default
    private let ioLock = NSLock()

    /// Initializes the blob store and ensures `blobs/` and `thumbs/` root directories exist.
    /// - Parameter rootURL: Base directory where sharded assets will be stored.
    public init(rootURL: URL) throws {
        self.rootURL = rootURL
        self.blobsDirectory = rootURL.appendingPathComponent("blobs", isDirectory: true)
        self.thumbsDirectory = rootURL.appendingPathComponent("thumbs", isDirectory: true)

        do {
            try fileManager.createDirectory(at: blobsDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: thumbsDirectory, withIntermediateDirectories: true)
        } catch {
            throw ClipJetError.blobIOFailed("Unable to initialize blob directories: \(error.localizedDescription)")
        }
    }

    /// Writes a binary payload to `blobs/<first2>/<sha256>[.<ext>]` atomically, skipping rewrite if already stored.
    /// - Parameters:
    ///   - data: Raw payload bytes.
    ///   - fileExtension: Optional file extension without leading dot.
    /// - Returns: Lowercase SHA-256 hex digest identifying the stored blob.
    public func writeBlob(_ data: Data, fileExtension: String? = nil) throws -> String {
        let hash = ContentClassifier.sha256Hex(data: data)
        let targetURL = blobURL(hash: hash, fileExtension: fileExtension)

        ioLock.lock()
        defer { ioLock.unlock() }

        if fileManager.fileExists(atPath: targetURL.path) {
            return hash
        }

        do {
            let parent = targetURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            try data.write(to: targetURL, options: .atomic)
            return hash
        } catch {
            throw ClipJetError.blobIOFailed("Failed to write blob \(hash): \(error.localizedDescription)")
        }
    }

    /// Reads raw bytes for a previously stored blob hash.
    /// When `fileExtension` is omitted and the extensionless path is missing, scans the hash shard for `<hash>.*`.
    /// - Parameters:
    ///   - hash: SHA-256 digest returned by `writeBlob`.
    ///   - fileExtension: Optional known file extension to hit the path in O(1).
    /// - Returns: Blob bytes if present on disk; otherwise `nil`.
    public func readBlob(hash: String, fileExtension: String? = nil) -> Data? {
        let directURL = blobURL(hash: hash, fileExtension: fileExtension)
        if let data = try? Data(contentsOf: directURL) {
            return data
        }

        guard sanitizeExtension(fileExtension) == nil else {
            return nil
        }

        // Fall back to matching `<hash>.*` inside the two-character shard when callers omit extension.
        let shardDir = directURL.deletingLastPathComponent()
        guard let entries = try? fileManager.contentsOfDirectory(
            at: shardDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let prefix = hash.lowercased() + "."
        for entry in entries where entry.lastPathComponent.lowercased().hasPrefix(prefix) {
            if let data = try? Data(contentsOf: entry) {
                return data
            }
        }
        return nil
    }

    /// Computes the canonical URL for a content-addressed blob.
    /// - Parameters:
    ///   - hash: Lowercase SHA-256 hex digest.
    ///   - fileExtension: Optional extension without leading dot.
    /// - Returns: Destination URL inside `rootURL/blobs/<first2>/`.
    public func blobURL(hash: String, fileExtension: String? = nil) -> URL {
        let normalizedHash = hash.lowercased()
        let shard = shardPrefix(for: normalizedHash)
        let filename: String
        if let ext = sanitizeExtension(fileExtension) {
            filename = "\(normalizedHash).\(ext)"
        } else {
            filename = normalizedHash
        }
        return blobsDirectory
            .appendingPathComponent(shard, isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }

    /// Generates and persists a PNG thumbnail without decoding the full source bitmap into memory,
    /// and extracts the upright original pixel dimensions.
    /// - Parameters:
    ///   - imageData: Source image bytes in any ImageIO-supported format.
    ///   - hash: Content hash identifying the thumbnail file.
    ///   - maxPixelSize: Maximum edge length in pixels for the generated thumbnail.
    /// - Returns: Stored thumbnail hash (if created or already present) and original pixel width/height.
    public func writeThumbnail(
        from imageData: Data,
        hash: String,
        maxPixelSize: Int = 520
    ) -> (thumbnailHash: String?, width: Int?, height: Int?) {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(imageData as CFData, sourceOptions as CFDictionary) else {
            return (nil, nil, nil)
        }

        let dimensions = extractUprightDimensions(from: source)
        let targetURL = thumbnailURL(hash: hash)

        ioLock.lock()
        let alreadyExists = fileManager.fileExists(atPath: targetURL.path)
        ioLock.unlock()

        if alreadyExists {
            return (hash.lowercased(), dimensions.width, dimensions.height)
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return (nil, dimensions.width, dimensions.height)
        }

        let pngBuffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            pngBuffer,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return (nil, dimensions.width, dimensions.height)
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            return (nil, dimensions.width, dimensions.height)
        }

        ioLock.lock()
        defer { ioLock.unlock() }

        do {
            let parent = targetURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            try (pngBuffer as Data).write(to: targetURL, options: .atomic)
            return (hash.lowercased(), dimensions.width, dimensions.height)
        } catch {
            return (nil, dimensions.width, dimensions.height)
        }
    }

    /// Reads PNG thumbnail bytes for the specified hash.
    /// - Parameter hash: Content hash matching a thumbnail stored under `thumbs/`.
    /// - Returns: PNG data when present; otherwise `nil`.
    public func readThumbnail(hash: String) -> Data? {
        try? Data(contentsOf: thumbnailURL(hash: hash))
    }

    /// Computes the canonical PNG thumbnail URL for a content hash.
    /// - Parameter hash: Lowercase SHA-256 hex digest.
    /// - Returns: Destination URL inside `rootURL/thumbs/<first2>/<hash>.png`.
    public func thumbnailURL(hash: String) -> URL {
        let normalizedHash = hash.lowercased()
        let shard = shardPrefix(for: normalizedHash)
        return thumbsDirectory
            .appendingPathComponent(shard, isDirectory: true)
            .appendingPathComponent("\(normalizedHash).png", isDirectory: false)
    }

    /// Removes blob and thumbnail files not referenced by the provided hash sets, pruning empty shard folders.
    /// - Parameters:
    ///   - keepHashes: Set of blob SHA-256 hashes still referenced by database rows.
    ///   - keepThumbHashes: Set of thumbnail hashes still referenced by database rows.
    public func removeUnreferenced(keepHashes: Set<String>, keepThumbHashes: Set<String>) {
        let normalizedBlobs = Set(keepHashes.map { $0.lowercased() })
        let normalizedThumbs = Set(keepThumbHashes.map { $0.lowercased() })

        ioLock.lock()
        defer { ioLock.unlock() }

        purgeDirectory(blobsDirectory, keepStems: normalizedBlobs)
        purgeDirectory(thumbsDirectory, keepStems: normalizedThumbs)
    }

    /// Computes total regular-file disk consumption for blobs and thumbnails.
    /// - Returns: Byte counts for `blobs/` and `thumbs/`.
    public func diskUsage() -> (blobBytes: Int64, thumbnailBytes: Int64) {
        (directorySize(at: blobsDirectory), directorySize(at: thumbsDirectory))
    }

    // MARK: - Private Helpers

    private func shardPrefix(for normalizedHash: String) -> String {
        if normalizedHash.count >= 2 {
            return String(normalizedHash.prefix(2))
        }
        return normalizedHash.padding(toLength: 2, withPad: "0", startingAt: 0)
    }

    private func sanitizeExtension(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let stripped = raw.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        let filtered = stripped.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return filtered.isEmpty ? nil : filtered
    }

    private func extractUprightDimensions(from source: CGImageSource) -> (width: Int?, height: Int?) {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return (nil, nil)
        }
        let rawWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let rawHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1

        // EXIF orientations 5..8 rotate the image 90 or 270 degrees.
        if (5...8).contains(orientation) {
            return (rawHeight, rawWidth)
        }
        return (rawWidth, rawHeight)
    }

    private func purgeDirectory(_ directory: URL, keepStems: Set<String>) {
        guard let shardDirs = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for shardURL in shardDirs {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: shardURL.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            guard let files = try? fileManager.contentsOfDirectory(
                at: shardURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for fileURL in files {
                let stem = fileURL.lastPathComponent.split(separator: ".", maxSplits: 1).first.map { String($0).lowercased() } ?? ""
                if !keepStems.contains(stem) {
                    try? fileManager.removeItem(at: fileURL)
                }
            }
            if let remaining = try? fileManager.contentsOfDirectory(atPath: shardURL.path), remaining.isEmpty {
                try? fileManager.removeItem(at: shardURL)
            }
        }
    }

    private func directorySize(at directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }
}
