import AppKit
import ApplicationServices
import ClipJetCore
import CoreGraphics
import Foundation

/// Outcome reported after attempting to copy or directly paste a clipboard payload.
public enum PasteOutcome: Sendable {
    case pastedDirectly
    case copiedOnlyNoAccessibility
    case copiedOnlyDisabled
    case emptyPayload
}

/// Writes materialized clipboard payloads to `NSPasteboard.general` and optionally
/// dispatches a synthetic `⌘V` keystroke to the target application.
public final class PasteService {
    private static let pasteVirtualKeyCode: CGKeyCode = 9
    private static let activationSettleDelayMs = 25
    private static let focusPollIntervalMs = 4
    private static let focusMaxWaitMs = 300
    private static let modifierReleaseMaxWaitMs = 140
    private static let keyPressDurationMs = 2
    private static let feedbackSoundName = NSSound.Name("Pop")
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let tiffLittleEndianSignature: [UInt8] = [0x49, 0x49, 0x2A, 0x00]
    private static let tiffBigEndianSignature: [UInt8] = [0x4D, 0x4D, 0x00, 0x2A]

    private let pasteboard = NSPasteboard.general
    private weak var watcher: PasteboardWatcher?

    /// Creates a paste service optionally coordinated with a `PasteboardWatcher`
    /// so ClipJet's own writes update `lastChangeCount` without polluting history.
    /// - Parameter watcher: Watcher to notify after writing to the pasteboard.
    public init(watcher: PasteboardWatcher? = nil) {
        self.watcher = watcher
    }

    /// Checks whether the current process has Accessibility permission to post synthetic keyboard events.
    /// - Parameter prompt: When `true`, asks macOS to display the system Accessibility prompt.
    /// - Returns: `true` if Accessibility access is granted.
    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Writes a single materialized payload to `NSPasteboard.general`.
    /// Empty payloads are ignored without clearing the existing pasteboard contents.
    /// - Parameters:
    ///   - payload: Full hydrated clipboard payload to write.
    ///   - plainTextOnly: When `true`, strips rich/binary formats and writes `.string` only.
    public func writeToPasteboard(_ payload: MaterializedPayload, plainTextOnly: Bool) {
        _ = writePayload(payload, plainTextOnly: plainTextOnly)
    }

    /// Concatenates the plain-text representations of multiple payloads and writes the result as `.string`.
    /// - Parameters:
    ///   - payloads: Ordered payloads to combine.
    ///   - separator: Delimiter inserted between non-empty item texts.
    public func writeCombinedPlainText(_ payloads: [MaterializedPayload], separator: String = "\n") {
        _ = writeCombinedString(payloads, separator: separator)
    }

    /// Writes a payload to the pasteboard and optionally reactivates `targetApp` and posts `⌘V`.
    /// - Parameters:
    ///   - payload: Full hydrated clipboard payload to paste.
    ///   - plainTextOnly: When `true`, writes plain text only.
    ///   - directPaste: When `true` and Accessibility is trusted, sends `⌘V` after focus handoff.
    ///   - targetApp: Previously active application to reactivate before sending `⌘V`.
    ///   - playSound: When `true`, plays a subtle feedback sound on success.
    ///   - completion: Optional callback receiving the resulting `PasteOutcome`.
    public func paste(
        _ payload: MaterializedPayload,
        plainTextOnly: Bool,
        directPaste: Bool,
        targetApp: NSRunningApplication?,
        playSound: Bool,
        completion: ((PasteOutcome) -> Void)? = nil
    ) {
        guard writePayload(payload, plainTextOnly: plainTextOnly) else {
            completion?(.emptyPayload)
            return
        }
        finishPaste(directPaste: directPaste, targetApp: targetApp, playSound: playSound, completion: completion)
    }

    /// Combines multiple payloads as plain text, writes the result, and optionally posts `⌘V`.
    /// - Parameters:
    ///   - payloads: Ordered payloads to combine.
    ///   - separator: Delimiter inserted between non-empty item texts.
    ///   - directPaste: When `true` and Accessibility is trusted, sends `⌘V` after focus handoff.
    ///   - targetApp: Previously active application to reactivate before sending `⌘V`.
    ///   - playSound: When `true`, plays a subtle feedback sound on success.
    ///   - completion: Optional callback receiving the resulting `PasteOutcome`.
    public func pasteCombined(
        _ payloads: [MaterializedPayload],
        separator: String = "\n",
        directPaste: Bool,
        targetApp: NSRunningApplication?,
        playSound: Bool,
        completion: ((PasteOutcome) -> Void)? = nil
    ) {
        guard writeCombinedString(payloads, separator: separator) else {
            completion?(.emptyPayload)
            return
        }
        finishPaste(directPaste: directPaste, targetApp: targetApp, playSound: playSound, completion: completion)
    }

    /// Writes `payload` to the pasteboard and records the resulting `changeCount`.
    /// Returns `false` if the payload contains no writable data for the requested mode.
    private func writePayload(_ payload: MaterializedPayload, plainTextOnly: Bool) -> Bool {
        if plainTextOnly {
            guard let text = extractPlainText(from: payload) else {
                return false
            }
            pasteboard.clearContents()
            let wrote = pasteboard.setString(text, forType: .string)
            watcher?.recordExpectedChangeCount(pasteboard.changeCount)
            return wrote
        }

        if !payload.filePaths.isEmpty {
            let urls = payload.filePaths
                .filter { !$0.isEmpty }
                .map { NSURL(fileURLWithPath: $0) }
            guard !urls.isEmpty else { return false }
            pasteboard.clearContents()
            let wrote = pasteboard.writeObjects(urls)
            watcher?.recordExpectedChangeCount(pasteboard.changeCount)
            return wrote
        }

        if let imageData = payload.imageData, !imageData.isEmpty {
            pasteboard.clearContents()
            let wrote = writeImageData(imageData)
            watcher?.recordExpectedChangeCount(pasteboard.changeCount)
            return wrote
        }

        let rtfData = payload.rtfData.flatMap { $0.isEmpty ? nil : $0 }
        let htmlData = payload.htmlData.flatMap { $0.isEmpty ? nil : $0 }
        let plainText = payload.plainText.flatMap { $0.isEmpty ? nil : $0 }
        guard rtfData != nil || htmlData != nil || plainText != nil else {
            return false
        }

        pasteboard.clearContents()
        var wroteAny = false
        if let rtfData {
            wroteAny = pasteboard.setData(rtfData, forType: .rtf) || wroteAny
        }
        if let htmlData {
            wroteAny = pasteboard.setData(htmlData, forType: .html) || wroteAny
        }
        if let plainText {
            wroteAny = pasteboard.setString(plainText, forType: .string) || wroteAny
        }
        watcher?.recordExpectedChangeCount(pasteboard.changeCount)
        return wroteAny
    }

    private func writeCombinedString(_ payloads: [MaterializedPayload], separator: String) -> Bool {
        let parts = payloads.compactMap(extractPlainText(from:))
        guard !parts.isEmpty else { return false }
        let combined = parts.joined(separator: separator)
        pasteboard.clearContents()
        let wrote = pasteboard.setString(combined, forType: .string)
        watcher?.recordExpectedChangeCount(pasteboard.changeCount)
        return wrote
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

    /// Resolves the best available plain-text representation without synthesizing placeholder text for images.
    private func extractPlainText(from payload: MaterializedPayload) -> String? {
        if let plainText = payload.plainText, !plainText.isEmpty {
            return plainText
        }
        if !payload.filePaths.isEmpty {
            let paths = payload.filePaths.filter { !$0.isEmpty }
            return paths.isEmpty ? nil : paths.joined(separator: "\n")
        }
        if let rtfData = payload.rtfData, !rtfData.isEmpty,
           let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil),
           !attributed.string.isEmpty {
            return attributed.string
        }
        if let htmlData = payload.htmlData, !htmlData.isEmpty,
           let attributed = NSAttributedString(html: htmlData, documentAttributes: nil),
           !attributed.string.isEmpty {
            return attributed.string
        }
        return nil
    }

    private func finishPaste(
        directPaste: Bool,
        targetApp: NSRunningApplication?,
        playSound: Bool,
        completion: ((PasteOutcome) -> Void)?
    ) {
        guard directPaste else {
            if playSound { playFeedbackSound() }
            completion?(.copiedOnlyDisabled)
            return
        }

        guard Self.isAccessibilityTrusted(prompt: false) else {
            if playSound { playFeedbackSound() }
            completion?(.copiedOnlyNoAccessibility)
            return
        }

        // Reactivate the caller's target app only when it is not already frontmost.
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let currentFrontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let expectedPID: pid_t?
        let needsActivationSettle: Bool
        if let targetApp,
           !targetApp.isTerminated,
           targetApp.processIdentifier != selfPID {
            expectedPID = targetApp.processIdentifier
            if currentFrontPID != targetApp.processIdentifier {
                targetApp.activate()
                needsActivationSettle = true
            } else {
                needsActivationSettle = false
            }
        } else {
            expectedPID = nil
            needsActivationSettle = false
        }

        // Wait for focus handoff (only if switching apps) and release of conflicting hotkey keys.
        let now = DispatchTime.now()
        let focusDeadline = now + .milliseconds(Self.focusMaxWaitMs)
        let modifierDeadline = now + .milliseconds(Self.modifierReleaseMaxWaitMs)
        if needsActivationSettle {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.activationSettleDelayMs)) { [weak self] in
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

    private func pollUntilReadyThenPaste(
        expectedPID: pid_t?,
        focusDeadline: DispatchTime,
        modifierDeadline: DispatchTime,
        playSound: Bool,
        completion: ((PasteOutcome) -> Void)?
    ) {
        let now = DispatchTime.now()
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let focusReady = (expectedPID == nil) || (frontPID == expectedPID)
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

        // If the user intentionally kept Option held (e.g. holding ⌘⌥ and rapid-tapping V),
        // post directly to the target PID so HID Option state cannot pollute the synthetic ⌘V.
        let directPID: pid_t? = keysStillDown ? (expectedPID ?? frontPID) : nil
        postCommandV(directTargetPID: directPID) { [weak self] posted in
            if playSound {
                self?.playFeedbackSound()
            }
            completion?(posted ? .pastedDirectly : .copiedOnlyNoAccessibility)
        }
    }

    /// Detects whether Option, Shift, Control, or the `V` key is still physically depressed on the HID keyboard.
    /// Posting synthetic `⌘V` before these keys lift can corrupt the chord into `⌘⌥V` or drop `V` keyDown.
    private func hasConflictingPhysicalKeysDown() -> Bool {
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

    private func playFeedbackSound() {
        NSSound(named: Self.feedbackSoundName)?.play()
    }

    private func hasPrefix(_ data: Data, signature: [UInt8]) -> Bool {
        guard data.count >= signature.count else { return false }
        return data.prefix(signature.count).elementsEqual(signature)
    }
}
