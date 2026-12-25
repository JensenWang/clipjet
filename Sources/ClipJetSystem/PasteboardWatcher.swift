import AppKit
import ClipJetCore
import Foundation
import os

/// Monitors `NSPasteboard.general` on the main queue using a lightweight polling timer.
/// When the clipboard has not changed, each tick performs only an integer `changeCount`
/// comparison with zero heap allocations. Heavy TIFF-to-PNG transcoding runs off the main
/// thread on a dedicated serial queue while preserving capture ordering.
public final class PasteboardWatcher {
    /// Internal marker type written by callers that want ClipJet to ignore a pasteboard update.
    private static let selfIgnorePasteboardType = NSPasteboard.PasteboardType("com.clipjet.internal.ignore")
    /// Legacy filename array pasteboard type still emitted by some macOS applications and Finder flows.
    private static let legacyFilenamesPasteboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    /// JPEG UTI pasteboard type emitted by browsers and image editors.
    private static let jpegPasteboardType = NSPasteboard.PasteboardType("public.jpeg")
    /// HEIC UTI pasteboard type emitted by Photos and modern Apple apps.
    private static let heicPasteboardType = NSPasteboard.PasteboardType("public.heic")
    /// Upper bound for captured image payloads (25 MiB).
    private static let maxImageBytes = 25 * 1024 * 1024
    /// Maximum uncompressed TIFF buffer eligible for background PNG transcoding (100 MiB).
    private static let maxTranscodableTiffBytes = maxImageBytes * 4
    private static let minPollIntervalMs = 50
    private static let maxPollIntervalMs = 1_000

    /// Lifecycle state synchronized across main-thread polling, background transcoding, and `stop()`.
    private struct LifecycleState {
        var generation: UInt64 = 0
        var pendingAsyncCaptures: Int = 0
    }

    /// Snapshot of non-image pasteboard content and source metadata copied synchronously on the main thread.
    private struct CapturedSnapshot: Sendable {
        let plainText: String?
        let rtfData: Data?
        let htmlData: Data?
        let filePaths: [String]
        let sourceBundleID: String?
        let sourceAppName: String?
        let copiedAt: Date
    }

    /// Classification of raw image bytes copied on the main thread before any heavy decoding.
    private enum RawImageCandidate {
        case none
        case ready(data: Data, fileExtension: String)
        case needsTranscode(tiffData: Data)
        case oversized(originalBytes: Int)
    }

    /// Final image payload state ready for main-thread callback delivery.
    private enum ImageResolution: Sendable {
        case none
        case ready(data: Data, fileExtension: String)
        case oversized(originalBytes: Int)
    }

    /// Invoked on the main thread whenever a new non-ignored clipboard payload is captured.
    public var onCapture: ((CapturedPayload) -> Void)?
    /// Invoked on the main thread when a copied image exceeds the 25 MiB cap and is skipped.
    /// The argument reports the original raw image byte count.
    public var onOversizedImageSkipped: ((Int) -> Void)?

    private let settingsProvider: () -> AppSettings
    private let pasteboard: NSPasteboard
    /// Serial background queue performing TIFF transcoding and preserving FIFO delivery ordering.
    private let imageTranscodeQueue = DispatchQueue(
        label: "com.clipjet.pasteboard.image-transcode",
        qos: .userInitiated
    )
    private let lifecycleState = OSAllocatedUnfairLock(initialState: LifecycleState())
    private var timer: DispatchSourceTimer?
    private var lastChangeCount: Int
    private var skipNextChange = false

    /// Creates a pasteboard watcher reading privacy and polling settings lazily from `settingsProvider`.
    /// - Parameters:
    ///   - pasteboard: Pasteboard instance to monitor; defaults to `NSPasteboard.general`.
    ///   - settingsProvider: Closure returning the current `AppSettings` snapshot.
    public init(
        pasteboard: NSPasteboard = .general,
        settingsProvider: @escaping () -> AppSettings
    ) {
        self.settingsProvider = settingsProvider
        self.pasteboard = pasteboard
        self.lastChangeCount = pasteboard.changeCount
    }

    deinit {
        stop()
    }

    /// Starts polling `pasteboard.changeCount` on the main queue.
    /// Calling `start()` while already running is a no-op.
    public func start() {
        guard timer == nil else { return }

        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { [weak self] in
            self?.pollNow()
        }
        schedule(source)
        timer = source
        source.resume()
    }

    /// Stops polling, releases the underlying dispatch timer, and invalidates any in-flight
    /// background image transcode jobs so stale callbacks are never delivered after stopping.
    public func stop() {
        lifecycleState.withLock { state in
            state.generation &+= 1
            state.pendingAsyncCaptures = 0
        }
        guard let source = timer else { return }
        timer = nil
        source.cancel()
    }

    /// Reapplies the clamped polling interval (`50...1000` ms) from `settingsProvider()` to the active timer.
    public func restartPolling() {
        guard let source = timer else { return }
        schedule(source)
    }

    /// Marks the watcher to discard the next single `changeCount` increment.
    public func ignoreNextChange() {
        skipNextChange = true
    }

    /// Synchronizes `lastChangeCount` after ClipJet writes directly to the monitored pasteboard
    /// so self-initiated writes are not re-captured as new history items.
    /// - Parameter count: The pasteboard `changeCount` observed immediately after writing.
    public func recordExpectedChangeCount(_ count: Int) {
        lastChangeCount = count
    }

    /// Checks for a new pasteboard revision, enforces privacy rules, copies raw content on the
    /// main thread, offloads TIFF transcoding to the serial background queue, and emits callbacks
    /// on the main thread in capture order.
    /// Must be called on the main thread alongside `AppKit` pasteboard access.
    public func pollNow() {
        // Fast path: keep steady-state polling strictly to a single integer comparison.
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        if skipNextChange {
            skipNextChange = false
            return
        }

        let settings = settingsProvider()
        guard !settings.capturePaused else { return }

        let rawTypes = pasteboard.types?.map(\.rawValue) ?? []
        guard !rawTypes.isEmpty else { return }

        // Skip payloads tagged with ClipJet's internal self-ignore marker before reading heavy data.
        if rawTypes.contains(Self.selfIgnorePasteboardType.rawValue) {
            return
        }

        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let sourceBundleID = frontmostApp?.bundleIdentifier
        let sourceAppName = frontmostApp?.localizedName

        guard !PrivacyRules.shouldIgnore(bundleID: sourceBundleID, pasteboardTypes: rawTypes, settings: settings) else {
            return
        }

        // Copy raw pasteboard data quickly on the main thread; never run image encoders here.
        let filePaths = readFilePaths()
        let rawImage = filePaths.isEmpty ? readRawImageCandidate(availableTypes: Set(rawTypes)) : .none
        let plainText = filePaths.isEmpty ? nonEmptyString(pasteboard.string(forType: .string)) : nil
        let rtfData = filePaths.isEmpty ? nonEmptyData(pasteboard.data(forType: .rtf)) : nil
        let htmlData = filePaths.isEmpty ? nonEmptyData(pasteboard.data(forType: .html)) : nil

        let snapshot = CapturedSnapshot(
            plainText: plainText,
            rtfData: rtfData,
            htmlData: htmlData,
            filePaths: filePaths,
            sourceBundleID: sourceBundleID,
            sourceAppName: sourceAppName,
            copiedAt: Date()
        )

        switch rawImage {
        case .needsTranscode(let tiffData):
            // Offload heavy TIFF-to-PNG encoding to the serial background queue so UI never stutters.
            let generation = lifecycleState.withLock { state -> UInt64 in
                state.pendingAsyncCaptures += 1
                return state.generation
            }
            imageTranscodeQueue.async { [weak self] in
                guard let self, self.isCurrentGeneration(generation) else { return }
                let resolution = Self.transcodeTiffData(tiffData)
                DispatchQueue.main.async { [weak self] in
                    self?.completeAsyncDelivery(
                        generation: generation,
                        snapshot: snapshot,
                        imageResolution: resolution
                    )
                }
            }

        case .none, .ready, .oversized:
            let resolution: ImageResolution
            switch rawImage {
            case .none:
                resolution = .none
            case .ready(let data, let fileExtension):
                resolution = .ready(data: data, fileExtension: fileExtension)
            case .oversized(let originalBytes):
                resolution = .oversized(originalBytes: originalBytes)
            case .needsTranscode:
                return
            }

            guard hasDeliverableWork(snapshot: snapshot, imageResolution: resolution) else {
                return
            }

            // If earlier async transcodes are still in flight, route this lightweight capture
            // through the same serial queue so callbacks arrive strictly in copy order.
            let deliveryPlan: (generation: UInt64, shouldQueue: Bool) = lifecycleState.withLock { state in
                if state.pendingAsyncCaptures > 0 {
                    state.pendingAsyncCaptures += 1
                    return (state.generation, true)
                }
                return (state.generation, false)
            }

            if deliveryPlan.shouldQueue {
                let generation = deliveryPlan.generation
                imageTranscodeQueue.async { [weak self] in
                    guard let self, self.isCurrentGeneration(generation) else { return }
                    DispatchQueue.main.async { [weak self] in
                        self?.completeAsyncDelivery(
                            generation: generation,
                            snapshot: snapshot,
                            imageResolution: resolution
                        )
                    }
                }
            } else {
                deliverOnMain(
                    generation: deliveryPlan.generation,
                    snapshot: snapshot,
                    imageResolution: resolution
                )
            }
        }
    }

    /// Configures the dispatch timer interval and leeway using the latest clamped settings value.
    private func schedule(_ source: DispatchSourceTimer) {
        let intervalMs = clampedPollIntervalMs()
        let leewayMs = min(intervalMs / 4, 50)
        source.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(leewayMs)
        )
    }

    /// Clamps the configured polling interval to `50...1000` milliseconds.
    private func clampedPollIntervalMs() -> Int {
        min(max(settingsProvider().pollIntervalMilliseconds, Self.minPollIntervalMs), Self.maxPollIntervalMs)
    }

    /// Extracts file-system paths using modern `NSURL` reading with a legacy `NSFilenamesPboardType` fallback.
    private func readFilePaths() -> [String] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] {
            let paths = urls.map(\.path).filter { !$0.isEmpty }
            if !paths.isEmpty {
                return paths
            }
        }
        if let legacyPaths = pasteboard.propertyList(forType: Self.legacyFilenamesPasteboardType) as? [String] {
            return legacyPaths.filter { !$0.isEmpty }
        }
        return []
    }

    /// Copies raw image bytes on the main thread without decoding or transcoding.
    /// Prefers already-compressed PNG/JPEG/HEIC representations before falling back to TIFF.
    /// - Parameter availableTypes: Pasteboard type identifiers currently advertised by the clipboard.
    /// - Returns: A raw image candidate ready for immediate delivery, background transcoding, or skipping.
    private func readRawImageCandidate(availableTypes: Set<String>) -> RawImageCandidate {
        var firstOversizedBytes: Int?

        let directFormats: [(type: NSPasteboard.PasteboardType, fileExtension: String)] = [
            (.png, "png"),
            (Self.jpegPasteboardType, "jpeg"),
            (Self.heicPasteboardType, "heic")
        ]
        for format in directFormats where availableTypes.contains(format.type.rawValue) {
            guard let data = pasteboard.data(forType: format.type), !data.isEmpty else {
                continue
            }
            if data.count <= Self.maxImageBytes {
                return .ready(data: data, fileExtension: format.fileExtension)
            }
            if firstOversizedBytes == nil {
                firstOversizedBytes = data.count
            }
        }

        // Avoid copying a much larger uncompressed TIFF when a compressed image already exceeded the cap.
        if let firstOversizedBytes {
            return .oversized(originalBytes: firstOversizedBytes)
        }

        guard availableTypes.contains(NSPasteboard.PasteboardType.tiff.rawValue),
              let tiffData = pasteboard.data(forType: .tiff),
              !tiffData.isEmpty else {
            return .none
        }

        // Allow uncompressed TIFF buffers up to 4x the cap for background PNG compression;
        // skip larger buffers immediately without allocating a bitmap decoder.
        if tiffData.count > Self.maxTranscodableTiffBytes {
            return .oversized(originalBytes: tiffData.count)
        }
        return .needsTranscode(tiffData: tiffData)
    }

    /// Transcodes raw TIFF bytes into PNG on the background queue and enforces the 25 MiB limit.
    /// - Parameter tiffData: Raw TIFF bytes copied from the pasteboard (capped at `maxTranscodableTiffBytes`).
    /// - Returns: Encoded PNG (or original TIFF fallback when decoding fails) if within budget, or `.oversized`.
    private static func transcodeTiffData(_ tiffData: Data) -> ImageResolution {
        autoreleasepool {
            if let bitmap = NSBitmapImageRep(data: tiffData),
               let pngData = bitmap.representation(using: .png, properties: [:]),
               !pngData.isEmpty {
                if pngData.count <= maxImageBytes {
                    return .ready(data: pngData, fileExtension: "png")
                }
                return .oversized(originalBytes: tiffData.count)
            }
            if tiffData.count <= maxImageBytes {
                return .ready(data: tiffData, fileExtension: "tiff")
            }
            return .oversized(originalBytes: tiffData.count)
        }
    }

    /// Completes a queued background job on the main thread, dropping stale results after `stop()`.
    private func completeAsyncDelivery(
        generation: UInt64,
        snapshot: CapturedSnapshot,
        imageResolution: ImageResolution
    ) {
        let shouldDeliver = lifecycleState.withLock { state -> Bool in
            guard state.generation == generation else { return false }
            state.pendingAsyncCaptures = max(0, state.pendingAsyncCaptures - 1)
            return true
        }
        guard shouldDeliver else { return }
        deliverOnMain(generation: generation, snapshot: snapshot, imageResolution: imageResolution)
    }

    /// Emits oversize skip notifications and captured payloads on the main thread.
    private func deliverOnMain(
        generation: UInt64,
        snapshot: CapturedSnapshot,
        imageResolution: ImageResolution
    ) {
        var resolvedImage: (data: Data, fileExtension: String)?
        switch imageResolution {
        case .none:
            break
        case .ready(let data, let fileExtension):
            resolvedImage = (data, fileExtension)
        case .oversized(let originalBytes):
            onOversizedImageSkipped?(originalBytes)
            // Stop further callbacks if the listener stopped the watcher inside the oversize handler.
            guard isCurrentGeneration(generation) else { return }
        }

        let hasContent = !snapshot.filePaths.isEmpty
            || resolvedImage != nil
            || snapshot.plainText != nil
            || snapshot.rtfData != nil
            || snapshot.htmlData != nil
        guard hasContent else { return }

        let payload = CapturedPayload(
            plainText: snapshot.plainText,
            rtfData: snapshot.rtfData,
            htmlData: snapshot.htmlData,
            imageData: resolvedImage?.data,
            imageExtension: resolvedImage?.fileExtension ?? "png",
            filePaths: snapshot.filePaths,
            sourceBundleID: snapshot.sourceBundleID,
            sourceAppName: snapshot.sourceAppName,
            copiedAt: snapshot.copiedAt
        )
        onCapture?(payload)
    }

    /// Returns whether the snapshot or image resolution will invoke at least one callback.
    private func hasDeliverableWork(snapshot: CapturedSnapshot, imageResolution: ImageResolution) -> Bool {
        switch imageResolution {
        case .ready, .oversized:
            return true
        case .none:
            return !snapshot.filePaths.isEmpty
                || snapshot.plainText != nil
                || snapshot.rtfData != nil
                || snapshot.htmlData != nil
        }
    }

    /// Checks whether `generation` still matches the active lifecycle epoch.
    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        lifecycleState.withLock { $0.generation == generation }
    }

    private func nonEmptyString(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private func nonEmptyData(_ value: Data?) -> Data? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
