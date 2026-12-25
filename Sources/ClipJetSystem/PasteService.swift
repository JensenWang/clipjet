import AppKit
import ApplicationServices
import ClipJetCore
import CoreGraphics
import Foundation

/// Outcome reported after attempting to copy or directly paste a clipboard payload.
public enum PasteOutcome: Equatable, Sendable {
    case pastedDirectly
    case copiedOnlyNoAccessibility
    case copiedOnlyDisabled
    case copiedOnlyNoTargetApp
    case emptyPayload
}

/// Specific reason why a materialized clipboard payload cannot be written to the pasteboard.
public enum PayloadValidationFailure: Error, Equatable, Sendable {
    /// Image items cannot be converted to plain text when plain-text-only mode is active.
    case imageInPlainTextMode
    /// Required binary or oversized text blob is missing or unreadable on disk.
    case missingBlob
    /// None of the referenced file paths still exist on disk.
    case missingFiles
    /// Payload has no non-empty writable representation.
    case emptyContent
}

/// System-boundary dependencies used by `PasteService` for Accessibility checks, filesystem probes,
/// audio feedback, workspace focus inspection, and synthetic `⌘V` posting.
/// Production uses `.live`; unit tests override individual closures or timing values on `PasteService.environment`.
internal struct PasteEnvironment {
    var isAccessibilityTrusted: () -> Bool
    var fileExists: (String) -> Bool
    var playFeedbackSound: () -> Void
    var hasConflictingKeys: (() -> Bool)?
    var frontmostApplication: () -> NSRunningApplication?
    var frontmostPIDOverride: (() -> pid_t?)?
    var isOwnKeyWindowActive: () -> Bool
    var activateTarget: (NSRunningApplication) -> Void
    var postCommandV: ((_ directTargetPID: pid_t?, _ completion: @escaping (Bool) -> Void) -> Void)?
    var activationSettleMs: Int
    var focusMaxWaitMs: Int
    var modifierReleaseMaxWaitMs: Int

    /// Live macOS environment backed by AppKit, CoreGraphics, and Accessibility APIs.
    static let live = PasteEnvironment(
        isAccessibilityTrusted: { PasteService.isAccessibilityTrusted(prompt: false) },
        fileExists: { FileManager.default.fileExists(atPath: $0) },
        playFeedbackSound: { NSSound(named: PasteService.feedbackSoundName)?.play() },
        hasConflictingKeys: nil,
        frontmostApplication: { NSWorkspace.shared.frontmostApplication },
        frontmostPIDOverride: nil,
        isOwnKeyWindowActive: { NSApp?.keyWindow != nil },
        activateTarget: { $0.activate() },
        postCommandV: nil,
        activationSettleMs: 25,
        focusMaxWaitMs: 300,
        modifierReleaseMaxWaitMs: 140
    )

    /// Returns the frontmost process identifier, honoring `frontmostPIDOverride` when provided
    /// and otherwise deriving it from `frontmostApplication()`.
    /// - Returns: Active frontmost PID, or `nil` when unavailable.
    func frontmostPID() -> pid_t? {
        if let frontmostPIDOverride {
            return frontmostPIDOverride()
        }
        return frontmostApplication()?.processIdentifier
    }
}

/// Writes materialized clipboard payloads to `NSPasteboard.general` and optionally
/// dispatches a synthetic `⌘V` keystroke to the target application.
public final class PasteService {
    /// Validated, ready-to-write pasteboard representation shared by `validatePayload` and `writeToPasteboard`.
    private enum PreparedPayload {
        case plainText(String)
        case fileURLs([NSURL])
        case image(Data)
        case richOrText(rtf: Data?, html: Data?, plainText: String?)
    }

    private static let pasteVirtualKeyCode: CGKeyCode = 9
    private static let focusPollIntervalMs = 4
    private static let keyPressDurationMs = 2
    fileprivate static let feedbackSoundName = NSSound.Name("Pop")
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let tiffLittleEndianSignature: [UInt8] = [0x49, 0x49, 0x2A, 0x00]
    private static let tiffBigEndianSignature: [UInt8] = [0x4D, 0x4D, 0x00, 0x2A]

    private let pasteboard: NSPasteboard
    private weak var watcher: PasteboardWatcher?

    /// System-boundary dependency container defaulting to live macOS APIs.
    var environment: PasteEnvironment = .live

    /// Creates a paste service optionally coordinated with a `PasteboardWatcher`
    /// so ClipJet's own writes update `lastChangeCount` without polluting history.
    /// - Parameters:
    ///   - watcher: Watcher to notify after writing to the pasteboard.
    ///   - pasteboard: Destination pasteboard (defaults to `NSPasteboard.general`).
    public init(watcher: PasteboardWatcher? = nil, pasteboard: NSPasteboard = .general) {
        self.watcher = watcher
        self.pasteboard = pasteboard
    }

    /// Checks whether the current process has Accessibility permission to post synthetic keyboard events.
    /// - Parameter prompt: When `true`, asks macOS to display the system Accessibility prompt.
    /// - Returns: `true` if Accessibility access is granted.
    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Validates whether `payload` can be written to the pasteboard under the requested mode
    /// without mutating the system pasteboard.
    /// - Parameters:
    ///   - payload: Full hydrated clipboard payload to inspect.
    ///   - plainTextOnly: When `true`, requires a valid plain-text or existing-file-path representation.
    /// - Returns: `.success(())` if writable, or `.failure(PayloadValidationFailure)` explaining why writing is blocked.
    public func validatePayload(_ payload: MaterializedPayload, plainTextOnly: Bool) -> Result<Void, PayloadValidationFailure> {
        preparePayload(payload, plainTextOnly: plainTextOnly).map { _ in () }
    }

    /// Reports whether `payload` can contribute text to a combined Paste All operation.
    /// Rejects images, payloads with missing blobs, and file items whose paths no longer exist on disk.
    /// - Parameter payload: Materialized payload to inspect.
    /// - Returns: `true` if the payload yields valid plain text for combined pasting.
    public func canMergeIntoCombinedPlainText(_ payload: MaterializedPayload) -> Bool {
        if case .success = preparePayload(payload, plainTextOnly: true) {
            return true
        }
        return false
    }

    /// Validates, prepares, and writes a single materialized payload to `pasteboard`, recording `changeCount`.
    /// Empty or invalid payloads are ignored without mutating the existing pasteboard contents.
    /// - Parameters:
    ///   - payload: Full hydrated clipboard payload to write.
    ///   - plainTextOnly: When `true`, strips rich/binary formats and writes `.string` only.
    /// - Returns: `true` if validation passed and the payload was written to the pasteboard.
    @discardableResult
    public func writeToPasteboard(_ payload: MaterializedPayload, plainTextOnly: Bool) -> Bool {
        guard case .success(let prepared) = preparePayload(payload, plainTextOnly: plainTextOnly) else {
            return false
        }

        pasteboard.clearContents()
        let wrote: Bool
        switch prepared {
        case .plainText(let text):
            wrote = pasteboard.setString(text, forType: .string)
        case .fileURLs(let urls):
            wrote = pasteboard.writeObjects(urls)
        case .image(let data):
            wrote = writeImageData(data)
        case .richOrText(let rtf, let html, let text):
            var wroteAny = false
            if let rtf { wroteAny = pasteboard.setData(rtf, forType: .rtf) || wroteAny }
            if let html { wroteAny = pasteboard.setData(html, forType: .html) || wroteAny }
            if let text { wroteAny = pasteboard.setString(text, forType: .string) || wroteAny }
            wrote = wroteAny
        }
        watcher?.recordExpectedChangeCount(pasteboard.changeCount)
        return wrote
    }

    /// Extracts validated plain text from each mergeable payload in a single pass and writes the joined string.
    /// - Parameters:
    ///   - payloads: Ordered payloads to combine.
    ///   - separator: Delimiter inserted between non-empty item texts.
    /// - Returns: `true` if at least one mergeable payload was written.
    @discardableResult
    public func writeCombinedPlainText(_ payloads: [MaterializedPayload], separator: String = "\n") -> Bool {
        let parts = payloads.compactMap { payload -> String? in
            guard case .success(.plainText(let text)) = preparePayload(payload, plainTextOnly: true) else {
                return nil
            }
            return text
        }
        guard !parts.isEmpty else { return false }
        pasteboard.clearContents()
        let wrote = pasteboard.setString(parts.joined(separator: separator), forType: .string)
        watcher?.recordExpectedChangeCount(pasteboard.changeCount)
        return wrote
    }

    /// Writes a payload to the pasteboard and optionally reactivates `targetApp` and posts `⌘V`.
    /// - Parameters:
    ///   - payload: Full hydrated clipboard payload to paste.
    ///   - plainTextOnly: When `true`, writes plain text only.
    ///   - directPaste: When `true` and Accessibility is trusted, sends `⌘V` after focus handoff.
    ///   - targetApp: Previously active application to reactivate before sending `⌘V`.
    ///   - playSound: When `true`, plays a subtle feedback sound strictly when `.pastedDirectly` succeeds.
    ///   - forceReactivateTarget: When `true` (e.g. after a non-activating panel held key focus), forces
    ///     `targetApp` activation and waits for ClipJet's key window to resign before posting `⌘V`.
    ///   - onClipboardWritten: Optional synchronous callback invoked immediately after the payload passes
    ///     validation and is written to the pasteboard (never called when validation or writing fails).
    ///   - completion: Optional callback receiving the resulting `PasteOutcome`.
    public func paste(
        _ payload: MaterializedPayload,
        plainTextOnly: Bool,
        directPaste: Bool,
        targetApp: NSRunningApplication?,
        playSound: Bool,
        forceReactivateTarget: Bool = false,
        onClipboardWritten: (() -> Void)? = nil,
        completion: ((PasteOutcome) -> Void)? = nil
    ) {
        guard writeToPasteboard(payload, plainTextOnly: plainTextOnly) else {
            completion?(.emptyPayload)
            return
        }
        onClipboardWritten?()
        finishPaste(
            directPaste: directPaste,
            targetApp: targetApp,
            playSound: playSound,
            forceReactivateTarget: forceReactivateTarget,
            completion: completion
        )
    }

    /// Combines multiple payloads as plain text, writes the result, and optionally posts `⌘V`.
    /// - Parameters:
    ///   - payloads: Ordered payloads to combine.
    ///   - separator: Delimiter inserted between non-empty item texts.
    ///   - directPaste: When `true` and Accessibility is trusted, sends `⌘V` after focus handoff.
    ///   - targetApp: Previously active application to reactivate before sending `⌘V`.
    ///   - playSound: When `true`, plays a subtle feedback sound strictly when `.pastedDirectly` succeeds.
    ///   - forceReactivateTarget: When `true`, forces `targetApp` reactivation to release any key panel focus.
    ///   - onClipboardWritten: Optional synchronous callback invoked after writing combined text succeeds.
    ///   - completion: Optional callback receiving the resulting `PasteOutcome`.
    public func pasteCombined(
        _ payloads: [MaterializedPayload],
        separator: String = "\n",
        directPaste: Bool,
        targetApp: NSRunningApplication?,
        playSound: Bool,
        forceReactivateTarget: Bool = false,
        onClipboardWritten: (() -> Void)? = nil,
        completion: ((PasteOutcome) -> Void)? = nil
    ) {
        guard writeCombinedPlainText(payloads, separator: separator) else {
            completion?(.emptyPayload)
            return
        }
        onClipboardWritten?()
        finishPaste(
            directPaste: directPaste,
            targetApp: targetApp,
            playSound: playSound,
            forceReactivateTarget: forceReactivateTarget,
            completion: completion
        )
    }

    /// Single validation-and-preparation pipeline shared by `validatePayload`, `writeToPasteboard`, and `writeCombinedPlainText`
    /// so validation rules and pasteboard serialization can never diverge.
    /// - Parameters:
    ///   - payload: Full hydrated clipboard payload to validate and prepare.
    ///   - plainTextOnly: When `true`, produces `.plainText` or rejects non-text/image payloads.
    /// - Returns: Ready-to-write `PreparedPayload`, or the specific `PayloadValidationFailure` blocking writes.
    private func preparePayload(
        _ payload: MaterializedPayload,
        plainTextOnly: Bool
    ) -> Result<PreparedPayload, PayloadValidationFailure> {
        if payload.item.type == .file || !payload.filePaths.isEmpty {
            let nonEmptyPaths = payload.filePaths.filter { !$0.isEmpty }
            guard !nonEmptyPaths.isEmpty else { return .failure(.emptyContent) }
            let existingPaths = nonEmptyPaths.filter { environment.fileExists($0) }
            guard !existingPaths.isEmpty else { return .failure(.missingFiles) }
            if plainTextOnly {
                return .success(.plainText(existingPaths.joined(separator: "\n")))
            }
            return .success(.fileURLs(existingPaths.map { NSURL(fileURLWithPath: $0) }))
        }

        if payload.item.type == .image {
            if plainTextOnly { return .failure(.imageInPlainTextMode) }
            guard let imageData = payload.imageData, !imageData.isEmpty else {
                return .failure(.missingBlob)
            }
            return .success(.image(imageData))
        }

        // Detect missing out-of-line blobs before falling back to partial or empty content.
        if payload.item.textBlobHash != nil && payload.plainText == nil {
            return .failure(.missingBlob)
        }
        let rtfData = payload.rtfData.flatMap { $0.isEmpty ? nil : $0 }
        let htmlData = payload.htmlData.flatMap { $0.isEmpty ? nil : $0 }
        let plainText = payload.plainText.flatMap { $0.isEmpty ? nil : $0 }
        let imageData = payload.imageData.flatMap { $0.isEmpty ? nil : $0 }
        let hasRichData = (rtfData != nil) || (htmlData != nil)

        if payload.item.richBlobHash != nil && !hasRichData {
            if !plainTextOnly || plainText == nil {
                return .failure(.missingBlob)
            }
        }
        if payload.item.imageBlobHash != nil && imageData == nil && plainText == nil {
            return .failure(.missingBlob)
        }

        if plainTextOnly {
            if let text = extractNonFilePlainText(plainText: plainText, rtfData: rtfData, htmlData: htmlData) {
                return .success(.plainText(text))
            }
            if payload.imageData != nil || payload.item.imageBlobHash != nil {
                return .failure(.imageInPlainTextMode)
            }
            return .failure(.emptyContent)
        }

        if let imageData {
            return .success(.image(imageData))
        }
        guard hasRichData || plainText != nil else {
            return .failure(.emptyContent)
        }
        return .success(.richOrText(rtf: rtfData, html: htmlData, plainText: plainText))
    }

    /// Writes PNG or TIFF bytes preserving their native pasteboard representation when detectable.
    private func writeImageData(_ data: Data) -> Bool {
        if hasPrefix(data, signature: Self.pngSignature) {
            return pasteboard.setData(data, forType: .png)
        }
        if hasPrefix(data, signature: Self.tiffLittleEndianSignature)
            || hasPrefix(data, signature: Self.tiffBigEndianSignature) {
            return pasteboard.setData(data, forType: .tiff)
        }
        if let bitmap = NSBitmapImageRep(data: data),
           let pngData = bitmap.representation(using: .png, properties: [:]),
           !pngData.isEmpty {
            return pasteboard.setData(pngData, forType: .png)
        }
        return pasteboard.setData(data, forType: .png)
    }

    /// Extracts plain text from non-file payload fields without synthesizing placeholder text for images.
    /// - Parameters:
    ///   - plainText: Non-empty plain text if present.
    ///   - rtfData: Non-empty RTF bytes if present.
    ///   - htmlData: Non-empty HTML bytes if present.
    /// - Returns: Resolved non-empty plain-text representation, or `nil`.
    private func extractNonFilePlainText(plainText: String?, rtfData: Data?, htmlData: Data?) -> String? {
        if let plainText { return plainText }
        if let rtfData,
           let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil),
           !attributed.string.isEmpty {
            return attributed.string
        }
        if let htmlData,
           let attributed = NSAttributedString(html: htmlData, documentAttributes: nil),
           !attributed.string.isEmpty {
            return attributed.string
        }
        return nil
    }

    /// Completes a paste operation after clipboard writing succeeds by validating permissions/target app,
    /// coordinating focus handoff whenever an in-process key window or non-frontmost target app is detected,
    /// and dispatching synthetic `⌘V`.
    /// - Parameters:
    ///   - directPaste: Whether automatic synthetic `⌘V` posting is enabled.
    ///   - targetApp: External application intended to receive `⌘V`.
    ///   - playSound: Plays the Pop sound strictly when `.pastedDirectly` succeeds.
    ///   - forceReactivateTarget: Forces target reactivation even when `targetApp` is already frontmost.
    ///   - completion: Optional callback delivering the resulting `PasteOutcome`.
    private func finishPaste(
        directPaste: Bool,
        targetApp: NSRunningApplication?,
        playSound: Bool,
        forceReactivateTarget: Bool,
        completion: ((PasteOutcome) -> Void)?
    ) {
        guard directPaste else {
            completion?(.copiedOnlyDisabled)
            return
        }

        guard environment.isAccessibilityTrusted() else {
            completion?(.copiedOnlyNoAccessibility)
            return
        }

        // Prefer the caller's target app, falling back to the live external frontmost app so callers whose
        // cached target is nil (e.g. after closing Settings or launching) still auto-paste whenever an
        // external app is active. Only refuse when no live external application exists at all.
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let resolvedTargetApp: NSRunningApplication? = {
            if let targetApp,
               !targetApp.isTerminated,
               targetApp.processIdentifier != selfPID {
                return targetApp
            }
            if let liveFrontmost = environment.frontmostApplication(),
               !liveFrontmost.isTerminated,
               liveFrontmost.processIdentifier != selfPID {
                return liveFrontmost
            }
            return nil
        }()
        guard let effectiveTargetApp = resolvedTargetApp else {
            completion?(.copiedOnlyNoTargetApp)
            return
        }

        let currentFrontPID = environment.frontmostPID()
        let expectedPID = effectiveTargetApp.processIdentifier
        let hasOwnKeyWindow = environment.isOwnKeyWindowActive()
        let needsActivationSettle: Bool
        // Reactivate effectiveTargetApp whenever it is not frontmost, reactivation was requested, or any in-process window holds key focus.
        if currentFrontPID != expectedPID || forceReactivateTarget || hasOwnKeyWindow {
            environment.activateTarget(effectiveTargetApp)
            needsActivationSettle = true
        } else {
            needsActivationSettle = false
        }

        // Wait for focus handoff (when switching apps or relinquishing key focus) and release of conflicting hotkey keys.
        let now = DispatchTime.now()
        let focusDeadline = now + .milliseconds(environment.focusMaxWaitMs)
        let modifierDeadline = now + .milliseconds(environment.modifierReleaseMaxWaitMs)
        let settleDelay = needsActivationSettle ? environment.activationSettleMs : 0
        if settleDelay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(settleDelay)) { [weak self] in
                self?.pollUntilReadyThenPaste(
                    expectedPID: expectedPID,
                    focusDeadline: focusDeadline,
                    modifierDeadline: modifierDeadline,
                    playSound: playSound,
                    completion: completion
                )
            }
        } else {
            pollUntilReadyThenPaste(
                expectedPID: expectedPID,
                focusDeadline: focusDeadline,
                modifierDeadline: modifierDeadline,
                playSound: playSound,
                completion: completion
            )
        }
    }

    /// Polls until `expectedPID` is frontmost, no in-process ClipJet window retains key focus,
    /// and conflicting physical modifier keys lift (bounded by deadlines), then posts `⌘V`.
    /// Falls back to `postToPid(expectedPID)` whenever conflicting modifiers or an in-process key window
    /// remain active at deadline so synthetic `⌘V` is never swallowed by ClipJet itself.
    private func pollUntilReadyThenPaste(
        expectedPID: pid_t,
        focusDeadline: DispatchTime,
        modifierDeadline: DispatchTime,
        playSound: Bool,
        completion: ((PasteOutcome) -> Void)?
    ) {
        let now = DispatchTime.now()
        let frontPID = environment.frontmostPID()
        // Always guard against any in-process key window (Shelf, Paste Stack, Settings) regardless of caller flags.
        let ownKeyWindowActive = environment.isOwnKeyWindowActive()
        let focusReady = (frontPID == expectedPID) && !ownKeyWindowActive
        let waitingForFocus = !focusReady && now < focusDeadline
        let keysStillDown = hasConflictingPhysicalKeysDown()
        let waitingForKeys = keysStillDown && now < modifierDeadline

        if waitingForFocus || waitingForKeys {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.focusPollIntervalMs)) { [weak self] in
                self?.pollUntilReadyThenPaste(
                    expectedPID: expectedPID,
                    focusDeadline: focusDeadline,
                    modifierDeadline: modifierDeadline,
                    playSound: playSound,
                    completion: completion
                )
            }
            return
        }

        // If Option/Shift/Control stayed held or an in-process window still held key focus at deadline,
        // post directly to `expectedPID` so neither HID modifiers nor a ClipJet window swallow synthetic ⌘V.
        let directPID: pid_t? = (keysStillDown || ownKeyWindowActive) ? expectedPID : nil
        let dispatchPaste: (pid_t?, @escaping (Bool) -> Void) -> Void = environment.postCommandV ?? { [weak self] pid, done in
            self?.postCommandV(directTargetPID: pid, completion: done)
        }
        dispatchPaste(directPID) { [weak self] posted in
            let outcome: PasteOutcome = posted ? .pastedDirectly : .copiedOnlyNoAccessibility
            // Only play the Pop success sound when synthetic ⌘V was actually dispatched.
            if outcome == .pastedDirectly && playSound {
                self?.environment.playFeedbackSound()
            }
            completion?(outcome)
        }
    }

    /// Detects whether Option, Shift, Control, or the `V` key is still physically depressed on the HID keyboard.
    /// Posting synthetic `⌘V` before these keys lift can corrupt the chord into `⌘⌥V` or drop `V` keyDown.
    private func hasConflictingPhysicalKeysDown() -> Bool {
        if let override = environment.hasConflictingKeys {
            return override()
        }
        let hidFlags = CGEventSource.flagsState(.hidSystemState)
        if !hidFlags.intersection([.maskAlternate, .maskShift, .maskControl]).isEmpty {
            return true
        }
        return CGEventSource.keyState(.hidSystemState, key: Self.pasteVirtualKeyCode)
    }

    private func postCommandV(directTargetPID: pid_t?, completion: @escaping (Bool) -> Void) {
        // Use a private event state so residual Shift/Option keys from the global hotkey cannot turn Cmd+V into Cmd+Shift+V.
        guard let source = CGEventSource(stateID: .privateState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: Self.pasteVirtualKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: Self.pasteVirtualKeyCode, keyDown: false) else {
            completion(false)
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        let postEvent: (CGEvent) -> Void = { event in
            if let pid = directTargetPID, pid > 0 {
                event.postToPid(pid)
            } else {
                event.post(tap: .cgSessionEventTap)
            }
        }

        postEvent(keyDown)
        // Small non-blocking gap between keyDown and keyUp prevents Electron/Chromium/Java apps from dropping the chord.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.keyPressDurationMs)) {
            postEvent(keyUp)
            completion(true)
        }
    }

    private func hasPrefix(_ data: Data, signature: [UInt8]) -> Bool {
        guard data.count >= signature.count else { return false }
        return data.prefix(signature.count).elementsEqual(signature)
    }
}
