import AppKit
import ClipJetCore
import Foundation

/// Asynchronously loads, decodes, and caches clipboard image thumbnails from `BlobStore`
/// while deduplicating concurrent requests for the same content hash.
public final class ImageThumbCache: @unchecked Sendable {
    private let blobStore: BlobStore
    private let cache = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(label: "com.clipjet.image-thumb-cache", qos: .utility, attributes: .concurrent)
    private let lock = NSLock()
    private var inFlight: [String: [@MainActor (NSImage?) -> Void]] = [:]
    private var generation: UInt64 = 0

    /// Creates a thumbnail cache backed by `blobStore`.
    /// - Parameters:
    ///   - blobStore: Content-addressed store supplying thumbnail bytes.
    ///   - countLimit: Maximum number of decoded thumbnails retained in memory.
    public init(blobStore: BlobStore, countLimit: Int = 300) {
        self.blobStore = blobStore
        self.cache.countLimit = max(countLimit, 1)
    }

    /// Returns a thumbnail synchronously if it is already resident in memory.
    /// - Parameter hash: Thumbnail blob hash.
    /// - Returns: Cached `NSImage`, or `nil` on a cache miss.
    public func cachedThumbnail(hash: String) -> NSImage? {
        guard !hash.isEmpty else { return nil }
        return cache.object(forKey: hash as NSString)
    }

    /// Fetches a thumbnail off the main thread and delivers the result on `@MainActor`.
    /// Concurrent requests for the same `hash` share a single disk read and decode pass.
    /// - Parameters:
    ///   - hash: Thumbnail blob hash.
    ///   - completion: Main-actor callback receiving the decoded `NSImage`, or `nil` if unavailable.
    public func loadThumbnail(hash: String, completion: @escaping @MainActor (NSImage?) -> Void) {
        guard !hash.isEmpty else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    completion(nil)
                }
            }
            return
        }

        if let cached = cache.object(forKey: hash as NSString) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    completion(cached)
                }
            }
            return
        }

        let requestGeneration: UInt64
        lock.lock()
        if inFlight[hash] != nil {
            inFlight[hash]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[hash] = [completion]
        requestGeneration = generation
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            let image = self.blobStore.readThumbnail(hash: hash).flatMap { NSImage(data: $0) }

            self.lock.lock()
            let callbacks = self.inFlight.removeValue(forKey: hash) ?? []
            // Avoid repopulating the cache with work that started before `clear()` ran.
            if let image, self.generation == requestGeneration {
                self.cache.setObject(image, forKey: hash as NSString)
            }
            self.lock.unlock()

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for callback in callbacks {
                        callback(image)
                    }
                }
            }
        }
    }

    /// Evicts all cached thumbnails and prevents in-flight loads from repopulating them.
    public func clear() {
        lock.lock()
        generation &+= 1
        cache.removeAllObjects()
        lock.unlock()
    }
}
