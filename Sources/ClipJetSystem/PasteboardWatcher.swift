import AppKit
import ClipJetCore
import Foundation

/// Monitors `NSPasteboard.general` on the main queue using a lightweight polling timer.
/// When the clipboard has not changed, each tick performs only an integer `changeCount`
/// comparison with zero heap allocations.
public final class PasteboardWatcher {
    /// Internal marker type written by callers that want ClipJet to ignore a pasteboard update.
    private static let selfIgnorePasteboardType = NSPasteboard.PasteboardType("com.clipjet.internal.ignore")
    /// Legacy filename array pasteboard type still emitted by some macOS applications and Finder flows.
    private static let legacyFilenamesPasteboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    /// Upper bound for captured image payloads (25 MiB).
    private static let maxImageBytes = 25 * 1024 * 1024
    private static let minPollIntervalMs = 50
    private static let maxPollIntervalMs = 1_000

    /// Invoked on the main thread whenever a new non-ignored clipboard payload is captured.
    public var onCapture: ((CapturedPayload) -> Void)?

    private let settingsProvider: () -> AppSettings
    private let pasteboard: NSPasteboard
    private var timer: DispatchSourceTimer?
    private var lastChangeCount: Int
    private var skipNextChange = false

    /// Creates a pasteboard watcher reading privacy and polling settings lazily from `settingsProvider`.
    /// - Parameter settingsProvider: Closure returning the current `AppSettings` snapshot.
    public init(settingsProvider: @escaping () -> AppSettings) {
        self.settingsProvider = settingsProvider
        self.pasteboard = NSPasteboard.general
        self.lastChangeCount = pasteboard.changeCount
    }

    deinit {
        stop()
    }

    /// Starts polling `NSPasteboard.general.changeCount` on the main queue.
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

    /// Stops polling and releases the underlying dispatch timer.
    public func stop() {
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

    /// Synchronizes `lastChangeCount` after ClipJet writes directly to `NSPasteboard.general`
    /// so self-initiated writes are not re-captured as new history items.
    /// - Parameter count: The pasteboard `changeCount` observed immediately after writing.
    public func recordExpectedChangeCount(_ count: Int) {
        lastChangeCount = count
    }

    /// Checks for a new pasteboard revision, enforces privacy rules, extracts content, and emits `onCapture`.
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

        let filePaths = readFilePaths()
        // Finder places file-icon TIFFs and bare filenames alongside file URLs; capture files alone
        // so copying a document does not record its preview icon as an image item.
        let imagePayload = filePaths.isEmpty ? readImageData() : nil
        let plainText = nonEmptyString(pasteboard.string(forType: .string))
        let rtfData = nonEmptyData(pasteboard.data(forType: .rtf))
        let htmlData = nonEmptyData(pasteboard.data(forType: .html))

        let hasContent = !filePaths.isEmpty
            || imagePayload != nil
            || plainText != nil
            || rtfData != nil
            || htmlData != nil
        guard hasContent else { return }

        let payload = CapturedPayload(
            plainText: filePaths.isEmpty ? plainText : nil,
            rtfData: filePaths.isEmpty ? rtfData : nil,
            htmlData: filePaths.isEmpty ? htmlData : nil,
            imageData: imagePayload?.data,
            imageExtension: imagePayload?.fileExtension ?? "png",
            filePaths: filePaths,
            sourceBundleID: sourceBundleID,
            sourceAppName: sourceAppName,
            copiedAt: Date()
        )
        onCapture?(payload)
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

    /// Reads PNG data directly when present; otherwise converts TIFF data into compact PNG when possible.
    private func readImageData() -> (data: Data, fileExtension: String)? {
        if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
            return pngData.count <= Self.maxImageBytes ? (pngData, "png") : nil
        }
        guard let tiffData = pasteboard.data(forType: .tiff), !tiffData.isEmpty else {
            return nil
        }
        // Allow uncompressed TIFF buffers up to 4x the cap to be transcoded down to <= 25 MiB PNG.
        if tiffData.count <= Self.maxImageBytes * 4,
           let bitmap = NSBitmapImageRep(data: tiffData),
           let pngData = bitmap.representation(using: .png, properties: [:]),
           !pngData.isEmpty {
            return pngData.count <= Self.maxImageBytes ? (pngData, "png") : nil
        }
        return tiffData.count <= Self.maxImageBytes ? (tiffData, "tiff") : nil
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
