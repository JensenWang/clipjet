import AppKit
@testable import ClipJetCore
@testable import ClipJetSystem
@testable import ClipJetUI
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// End-to-end behavioral test suite verifying Phase-1 Paste Stack P0-1 through P0-6 across
/// `ClipJetCore`, `ClipJetSystem`, and `ClipJetUI` without requiring manual GUI interaction.
@Suite("Paste Stack P0 Regression Suite", .serialized)
struct PasteStackP0Tests {
    /// Creates an isolated temporary directory cleaned up by the caller.
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipJetP0Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Creates a synchronous `ClipJetStore` backed by an isolated temporary folder.
    private func makeStore(in dir: URL, subdirectory: String = "store") throws -> ClipJetStore {
        try ClipJetStore(
            storageDirectory: dir.appendingPathComponent(subdirectory, isDirectory: true),
            hotIndexCapacity: 100,
            asynchronousPersistence: false
        )
    }

    /// Generates valid in-memory PNG bytes for image capture and blob tests.
    private func makePNGData(width: Int = 16, height: Int = 16) throws -> Data {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    /// Finds any live external macOS process suitable as a non-self target app in tests.
    private func anyLiveExternalApp() -> NSRunningApplication? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.first { app in
            !app.isTerminated && app.processIdentifier != selfPID && app.processIdentifier > 0
        }
    }

    /// Suspends cooperatively on `MainActor` until `condition()` becomes true or `timeout` elapses,
    /// allowing `DispatchQueue.main` timers and `Task { @MainActor }` callbacks to execute freely.
    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Extracts the `PayloadValidationFailure` from a `Result<Void, PayloadValidationFailure>` for concise `#expect` assertions.
    private func failureOf(_ result: Result<Void, PayloadValidationFailure>) -> PayloadValidationFailure? {
        if case .failure(let failure) = result {
            return failure
        }
        return nil
    }

    /// Recursively collects all subviews of a given type inside a view hierarchy.
    @MainActor
    private func descendants<T: NSView>(of type: T.Type, in root: NSView?) -> [T] {
        guard let root else { return [] }
        var result: [T] = []
        if let typed = root as? T {
            result.append(typed)
        }
        for subview in root.subviews {
            result.append(contentsOf: descendants(of: type, in: subview))
        }
        return result
    }

    /// Initializes shared `NSApplication` in accessory mode once for headless AppKit tests.
    @MainActor
    private func ensureAppKitInitialized() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
    }

    // MARK: - P0-1: Conditional Focus, Keyboard Actions & Focus Handoff

    @Test("P0-1: Panel uses conditional key focus, non-activating style, and no Return shortcut on Paste Next button")
    @MainActor
    func p01ConditionalPanelFocusAndKeyboardResolution() async throws {
        ensureAppKitInitialized()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let pasteboard = NSPasteboard.withUniqueName()
        let pasteService = PasteService(pasteboard: pasteboard)
        let controller = PasteStackController(store: store, pasteService: pasteService)

        let panel = try #require(controller.window as? NSPanel)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.becomesKeyOnlyIfNeeded)

        // Verify panel disables show/hide animation so orderOut+orderFrontRegardless focus release never flickers,
        // and attaches controller as NSWindowDelegate for close-button/⌘W cleanup.
        #expect(panel.animationBehavior == .none)
        #expect(panel.delegate === controller)

        // Ensure no button inside the Paste Stack panel binds "\r" as keyEquivalent (which would hijack Return on selected rows).
        let buttons = descendants(of: NSButton.self, in: panel.contentView)
        #expect(!buttons.isEmpty)
        #expect(buttons.allSatisfy { $0.keyEquivalent != "\r" })

        // Verify keyboard action resolution for arrows, Delete, Forward Delete, Return, Shift+Return, Space, and Esc.
        #expect(PasteStackController.resolveKeyAction(keyCode: 126, modifierFlags: []) == .moveSelection(delta: -1))
        #expect(PasteStackController.resolveKeyAction(keyCode: 125, modifierFlags: []) == .moveSelection(delta: 1))
        #expect(PasteStackController.resolveKeyAction(keyCode: 51, modifierFlags: []) == .deleteSelected)
        #expect(PasteStackController.resolveKeyAction(keyCode: 117, modifierFlags: []) == .deleteSelected)
        #expect(PasteStackController.resolveKeyAction(keyCode: 36, modifierFlags: []) == .pasteSelectedOrNext(plainText: false))
        #expect(PasteStackController.resolveKeyAction(keyCode: 76, modifierFlags: [.shift]) == .pasteSelectedOrNext(plainText: true))
        #expect(PasteStackController.resolveKeyAction(keyCode: 49, modifierFlags: []) == .quickLookSelected)
        #expect(PasteStackController.resolveKeyAction(keyCode: 53, modifierFlags: []) == .escape)
        #expect(PasteStackController.resolveKeyAction(keyCode: 51, modifierFlags: [.command]) == nil)

        // Verify keyboard actions manipulate selection, Quick Look, Delete, Return, and Esc accurately.
        let item1 = try store.capture(CapturedPayload(plainText: "row-alpha"), appendToStackIfEnabled: false)
        let item2 = try store.capture(CapturedPayload(plainText: "row-beta"), appendToStackIfEnabled: false)
        let item3 = try store.capture(CapturedPayload(plainText: "row-gamma"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: item1.id)
        _ = try store.pushToStack(itemID: item2.id)
        _ = try store.pushToStack(itemID: item3.id)

        store.updateSettings { $0.directPasteEnabled = false }
        controller.show()
        defer { controller.hide() }

        var quickLookedIDs: [Int64] = []
        controller.onRequestQuickLook = { item in
            quickLookedIDs.append(item.id)
        }

        // Down selects row 0, Down again moves to row 1.
        controller.handleKeyAction(.moveSelection(delta: 1))
        #expect(controller.selectedRowIndex == 0)
        controller.handleKeyAction(.moveSelection(delta: 1))
        #expect(controller.selectedRowIndex == 1)

        // Space triggers Quick Look for row 1 (item2).
        controller.handleKeyAction(.quickLookSelected)
        #expect(quickLookedIDs == [item2.id])

        // Delete removes row 1 (item2) and keeps selection valid.
        controller.handleKeyAction(.deleteSelected)
        #expect(store.stackEntries().map(\.itemID) == [item1.id, item3.id])
        #expect(controller.selectedRowIndex == 1)

        // Return pastes selected row 1 (item3) and pops it.
        controller.handleKeyAction(.pasteSelectedOrNext(plainText: false))
        await waitUntil { store.stackEntries().count == 1 }
        #expect(pasteboard.string(forType: .string) == "row-gamma")
        #expect(store.stackEntries().map(\.itemID) == [item1.id])

        // Esc with selection clears selection first without hiding panel; second Esc hides panel.
        controller.handleKeyAction(.moveSelection(delta: 1))
        #expect(controller.selectedRowIndex == 0)
        controller.handleKeyAction(.escape)
        #expect(controller.selectedRowIndex == -1)
        #expect(controller.isVisible)
        controller.handleKeyAction(.escape)
        #expect(!controller.isVisible)

        // Verify resignKeyFocusToExternalApp and relinquishKeyFocusBeforePaste surrender key focus while staying visible.
        controller.show()
        controller.handleKeyAction(.moveSelection(delta: 1))
        #expect(controller.selectedRowIndex == 0)
        panel.makeKey()
        controller.resignKeyFocusToExternalApp()
        #expect(controller.isVisible)
        #expect(!panel.isKeyWindow)
        #expect(controller.selectedRowIndex == -1)

        controller.handleKeyAction(.moveSelection(delta: 1))
        #expect(controller.selectedRowIndex == 0)
        panel.makeKey()
        var willPasteCalled = false
        controller.onWillPaste = { willPasteCalled = true }
        _ = controller.relinquishKeyFocusBeforePaste()
        #expect(willPasteCalled)
        #expect(controller.isVisible)
        #expect(!panel.isKeyWindow)
        #expect(controller.selectedRowIndex == -1)

        // Verify windowWillClose (red close button / ⌘W) dismisses Quick Look and clears selection.
        controller.handleKeyAction(.moveSelection(delta: 1))
        #expect(controller.selectedRowIndex == 0)
        var closeQuickLookCount = 0
        controller.onRequestCloseQuickLook = { closeQuickLookCount += 1 }
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: panel))
        #expect(closeQuickLookCount == 1)
        #expect(controller.selectedRowIndex == -1)
        controller.hide()
    }

    @Test("P0-1: Guards against in-process key windows even when forceReactivateTarget is false and falls back to postToPid")
    @MainActor
    func p01InProcessKeyWindowGuardWithoutForceReactivateFlag() async throws {
        let externalApp = try #require(anyLiveExternalApp())
        let pasteboard = NSPasteboard.withUniqueName()
        let service = PasteService(pasteboard: pasteboard)
        service.environment.isAccessibilityTrusted = { true }
        service.environment.hasConflictingKeys = { false }
        service.environment.frontmostApplication = { externalApp }
        service.environment.isOwnKeyWindowActive = { true }
        service.environment.activationSettleMs = 0
        service.environment.focusMaxWaitMs = 15
        service.environment.modifierReleaseMaxWaitMs = 10

        var activatedPIDs: [pid_t] = []
        service.environment.activateTarget = { app in
            activatedPIDs.append(app.processIdentifier)
        }

        var postedDirectPIDs: [pid_t?] = []
        service.environment.postCommandV = { directPID, done in
            postedDirectPIDs.append(directPID)
            done(true)
        }

        let item = ClipboardItem(id: 2, contentHash: "h2", type: .text, preview: "guarded")
        let payload = MaterializedPayload(item: item, plainText: "guarded")
        var receivedOutcome: PasteOutcome?

        // Even with forceReactivateTarget == false, an active in-process key window must prevent blind session-tap posting.
        service.paste(
            payload,
            plainTextOnly: false,
            directPaste: true,
            targetApp: externalApp,
            playSound: false,
            forceReactivateTarget: false,
            completion: { outcome in
                receivedOutcome = outcome
            }
        )

        await waitUntil { receivedOutcome != nil }
        #expect(receivedOutcome == .pastedDirectly)
        #expect(activatedPIDs == [externalApp.processIdentifier])
        #expect(postedDirectPIDs == [externalApp.processIdentifier])
    }

    @Test("P0-1: Force-reactivates target app and falls back to postToPid if non-activating panel retains key focus")
    @MainActor
    func p01FocusRelinquishmentForcesReactivationAndDirectPIDFallback() async throws {
        let externalApp = try #require(anyLiveExternalApp())
        let pasteboard = NSPasteboard.withUniqueName()
        let service = PasteService(pasteboard: pasteboard)
        service.environment.isAccessibilityTrusted = { true }
        service.environment.hasConflictingKeys = { false }
        service.environment.frontmostApplication = { externalApp }
        service.environment.isOwnKeyWindowActive = { true }
        service.environment.activationSettleMs = 0
        service.environment.focusMaxWaitMs = 15
        service.environment.modifierReleaseMaxWaitMs = 10

        var activatedPIDs: [pid_t] = []
        service.environment.activateTarget = { app in
            activatedPIDs.append(app.processIdentifier)
        }

        var postedDirectPIDs: [pid_t?] = []
        service.environment.postCommandV = { directPID, done in
            postedDirectPIDs.append(directPID)
            done(true)
        }

        let item = ClipboardItem(id: 1, contentHash: "h1", type: .text, preview: "hello")
        let payload = MaterializedPayload(item: item, plainText: "hello")
        var receivedOutcome: PasteOutcome?

        service.paste(
            payload,
            plainTextOnly: false,
            directPaste: true,
            targetApp: externalApp,
            playSound: false,
            forceReactivateTarget: true,
            completion: { outcome in
                receivedOutcome = outcome
            }
        )

        await waitUntil { receivedOutcome != nil }
        #expect(receivedOutcome == .pastedDirectly)
        #expect(activatedPIDs == [externalApp.processIdentifier])
        #expect(postedDirectPIDs == [externalApp.processIdentifier])
    }

    // MARK: - P0-2: Peek -> Validate/Write -> Commit Pop, Paste All Mixed Media & No Target App

    @Test("P0-2: Non-destructive peek, exact entryID commit, and validation failures never dequeue items")
    @MainActor
    func p02PeekValidateWriteCommitAndFailurePreservation() async throws {
        ensureAppKitInitialized()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let pasteboard = NSPasteboard.withUniqueName()
        let pasteService = PasteService(pasteboard: pasteboard)
        let controller = PasteStackController(store: store, pasteService: pasteService)
        controller.postPasteSettleDelayMs = 0

        // 1. Image item in plain-text mode must fail validation and stay queued.
        let pngData = try makePNGData()
        let imageItem = try store.capture(CapturedPayload(imageData: pngData, imageExtension: "png"), appendToStackIfEnabled: false)
        let imageEntry = try store.pushToStack(itemID: imageItem.id)

        // Peek is non-destructive.
        #expect(store.peekNextStackEntry()?.entry.id == imageEntry.id)
        #expect(store.peekNextStackEntry()?.entry.id == imageEntry.id)
        #expect(store.stackEntries().count == 1)

        var hudEvents: [(String, FloatingToastStyle)] = []
        controller.onHUDNotification = { msg, style in
            hudEvents.append((msg, style))
        }

        pasteboard.clearContents()
        pasteboard.setString("untouched-clipboard", forType: .string)

        controller.pasteNext(plainText: true, targetApp: nil)
        await waitUntil { !hudEvents.isEmpty }
        #expect(store.stackEntries().map(\.id) == [imageEntry.id])
        #expect(pasteboard.string(forType: .string) == "untouched-clipboard")
        #expect(hudEvents.last?.1 == .warning)

        // 2. Missing image blob on disk must fail validation and stay queued even in normal mode.
        let imageHash = try #require(imageItem.imageBlobHash)
        let blobURL = store.blobStore.blobURL(hash: imageHash, fileExtension: "png")
        try FileManager.default.removeItem(at: blobURL)
        let missingImagePayload = try #require(store.materialize(itemID: imageItem.id))
        #expect(failureOf(pasteService.validatePayload(missingImagePayload, plainTextOnly: false)) == .missingBlob)

        hudEvents.removeAll()
        controller.pasteNext(plainText: false, targetApp: nil)
        await waitUntil { !hudEvents.isEmpty }
        #expect(store.stackEntries().map(\.id) == [imageEntry.id])
        #expect(hudEvents.last?.1 == .warning)

        // Exact removal removes image entry cleanly; second removal returns false.
        #expect(try store.removeStackEntry(entryID: imageEntry.id) == true)
        #expect(try store.removeStackEntry(entryID: imageEntry.id) == false)

        // 3. Oversized text (>64KB) with missing blob must not silently fall back to truncated inline prefix.
        let hugeText = String(repeating: "A", count: SQLiteDatabase.maxInlineTextBytes + 1_024)
        let hugeItem = try store.capture(CapturedPayload(plainText: hugeText), appendToStackIfEnabled: false)
        let textHash = try #require(hugeItem.textBlobHash)
        try FileManager.default.removeItem(at: store.blobStore.blobURL(hash: textHash, fileExtension: "txt"))
        let missingTextPayload = try #require(store.materialize(itemID: hugeItem.id))
        #expect(missingTextPayload.plainText == nil)
        #expect(failureOf(pasteService.validatePayload(missingTextPayload, plainTextOnly: false)) == .missingBlob)

        // 4. File item whose files no longer exist on disk fails validation and stays queued.
        let missingPath = dir.appendingPathComponent("does-not-exist.txt").path
        let missingFileItem = try store.capture(CapturedPayload(filePaths: [missingPath]), appendToStackIfEnabled: false)
        let missingFileEntry = try store.pushToStack(itemID: missingFileItem.id)
        let missingFilePayload = try #require(store.materialize(itemID: missingFileItem.id))
        #expect(failureOf(pasteService.validatePayload(missingFilePayload, plainTextOnly: false)) == .missingFiles)
        #expect(failureOf(pasteService.validatePayload(missingFilePayload, plainTextOnly: true)) == .missingFiles)

        hudEvents.removeAll()
        controller.pasteNext(plainText: false, targetApp: nil)
        await waitUntil { !hudEvents.isEmpty }
        #expect(store.stackEntries().map(\.id) == [missingFileEntry.id])
        #expect(hudEvents.last?.1 == .warning)

        // 5. Partial-existing file list succeeds and writes only the existing file path.
        let realFile = dir.appendingPathComponent("exists-on-disk.txt")
        try Data("ok".utf8).write(to: realFile)
        let mixedFileItem = try store.capture(CapturedPayload(filePaths: [missingPath, realFile.path]), appendToStackIfEnabled: false)
        let mixedFilePayload = try #require(store.materialize(itemID: mixedFileItem.id))
        #expect(failureOf(pasteService.validatePayload(mixedFilePayload, plainTextOnly: false)) == nil)
        #expect(pasteService.writeToPasteboard(mixedFilePayload, plainTextOnly: true))
        #expect(pasteboard.string(forType: .string) == realFile.path)
    }

    @Test("P0-2: Paste All preserves image-only queue and removes only merged text/file entries in mixed media")
    @MainActor
    func p02PasteAllMixedMediaProtection() async throws {
        ensureAppKitInitialized()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings { $0.directPasteEnabled = false }
        let pasteboard = NSPasteboard.withUniqueName()
        let pasteService = PasteService(pasteboard: pasteboard)
        let controller = PasteStackController(store: store, pasteService: pasteService)
        controller.postPasteSettleDelayMs = 0

        // Image-only queue: Paste All warns and keeps the image queued.
        let pngData = try makePNGData()
        let imgItem = try store.capture(CapturedPayload(imageData: pngData, imageExtension: "png"), appendToStackIfEnabled: false)
        let imgEntry = try store.pushToStack(itemID: imgItem.id)

        var hudEvents: [(String, FloatingToastStyle)] = []
        controller.onHUDNotification = { msg, style in hudEvents.append((msg, style)) }

        controller.pasteAll(targetApp: nil)
        await waitUntil { !hudEvents.isEmpty }
        #expect(store.stackEntries().map(\.id) == [imgEntry.id])
        #expect(hudEvents.last?.1 == .warning)

        // Add text + existing file + second text -> mixed queue: [img, text1, file, text2]
        let existingFile = dir.appendingPathComponent("real-doc.txt")
        try Data("hello".utf8).write(to: existingFile)

        let text1 = try store.capture(CapturedPayload(plainText: "first line"), appendToStackIfEnabled: false)
        let fileItem = try store.capture(CapturedPayload(filePaths: [existingFile.path]), appendToStackIfEnabled: false)
        let text2 = try store.capture(CapturedPayload(plainText: "second line"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: text1.id)
        _ = try store.pushToStack(itemID: fileItem.id)
        _ = try store.pushToStack(itemID: text2.id)

        hudEvents.removeAll()
        controller.pasteAll(targetApp: nil)
        await waitUntil { store.stackEntries().count == 1 }

        // Only text1, existingFile, and text2 were merged and removed; image remains queued.
        #expect(pasteboard.string(forType: .string) == "first line\n\(existingFile.path)\nsecond line")
        #expect(store.stackEntries().map(\.id) == [imgEntry.id])
        #expect(!hudEvents.isEmpty)

        // Verify shouldClearStackAfterPasteAll preserves queue on no-target and no-accessibility outcomes.
        #expect(PasteStackController.shouldClearStackAfterPasteAll(outcome: .pastedDirectly))
        #expect(PasteStackController.shouldClearStackAfterPasteAll(outcome: .copiedOnlyDisabled))
        #expect(!PasteStackController.shouldClearStackAfterPasteAll(outcome: .copiedOnlyNoAccessibility))
        #expect(!PasteStackController.shouldClearStackAfterPasteAll(outcome: .copiedOnlyNoTargetApp))
        #expect(!PasteStackController.shouldClearStackAfterPasteAll(outcome: .emptyPayload))
    }

    @Test("P0-2: Missing target app writes to pasteboard without posting ⌘V and reports copiedOnlyNoTargetApp")
    @MainActor
    func p02NoTargetAppFallback() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        let service = PasteService(pasteboard: pasteboard)
        service.environment.isAccessibilityTrusted = { true }
        service.environment.frontmostApplication = { nil }
        service.environment.hasConflictingKeys = { false }
        service.environment.isOwnKeyWindowActive = { false }
        service.environment.activationSettleMs = 0

        var commandVPosted = false
        service.environment.postCommandV = { _, done in
            commandVPosted = true
            done(true)
        }
        var soundPlayed = false
        service.environment.playFeedbackSound = { soundPlayed = true }

        let item = ClipboardItem(id: 7, contentHash: "h7", type: .text, preview: "fallback-text")
        let payload = MaterializedPayload(item: item, plainText: "fallback-text")
        var outcome: PasteOutcome?

        service.paste(
            payload,
            plainTextOnly: false,
            directPaste: true,
            targetApp: nil,
            playSound: true,
            completion: { outcome = $0 }
        )

        #expect(outcome == .copiedOnlyNoTargetApp)
        #expect(pasteboard.string(forType: .string) == "fallback-text")
        #expect(!commandVPosted)
        #expect(!soundPlayed)

        // When targetApp is nil but a live external app is currently frontmost, direct paste must fall back
        // to that external app instead of falsely aborting with copiedOnlyNoTargetApp.
        let externalApp = try #require(anyLiveExternalApp())
        service.environment.frontmostApplication = { externalApp }
        outcome = nil
        commandVPosted = false
        soundPlayed = false

        service.paste(
            payload,
            plainTextOnly: false,
            directPaste: true,
            targetApp: nil,
            playSound: true,
            completion: { outcome = $0 }
        )
        await waitUntil { outcome != nil }

        #expect(outcome == .pastedDirectly)
        #expect(commandVPosted)
        #expect(soundPlayed)
    }

    // MARK: - P0-3: Prune & Clear Unpinned History Protect Paste Stack + Shelf Deletion Toast

    @Test("P0-3: pruneExpiredItems and clearHistory(includePinned: false) protect items queued in paste_stack")
    func p03HistoryCleanupProtectsPasteStack() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let now = Date()
        let oldDate = now.addingTimeInterval(-60 * 86_400)

        let oldUnpinned = try store.capture(CapturedPayload(plainText: "old-disposable", copiedAt: oldDate), appendToStackIfEnabled: false)
        let oldQueued = try store.capture(CapturedPayload(plainText: "old-queued-in-stack", copiedAt: oldDate), appendToStackIfEnabled: false)
        let recentUnpinned = try store.capture(CapturedPayload(plainText: "recent-disposable", copiedAt: now), appendToStackIfEnabled: false)
        let pngData = try makePNGData()
        let oldQueuedImage = try store.capture(
            CapturedPayload(imageData: pngData, imageExtension: "png", copiedAt: oldDate),
            appendToStackIfEnabled: false
        )

        _ = try store.pushToStack(itemID: oldQueued.id)
        _ = try store.pushToStack(itemID: oldQueuedImage.id)

        // Retention cutoff + maxHistoryCount = 1 must delete oldUnpinned only; queued items survive with intact blobs.
        store.updateSettings {
            $0.retentionPolicy = .oneMonth
            $0.maxHistoryCount = 1
        }
        let pruned = try store.pruneExpiredItems(now: now)
        #expect(pruned == 1)
        #expect(store.item(id: oldUnpinned.id) == nil)
        #expect(store.item(id: oldQueued.id) != nil)
        #expect(store.item(id: oldQueuedImage.id) != nil)
        #expect(store.materialize(itemID: oldQueuedImage.id)?.imageData == pngData)
        #expect(store.item(id: recentUnpinned.id) != nil)

        // clearHistory(includePinned: false) removes recentUnpinned but preserves queued items.
        try store.clearHistory(includePinned: false)
        #expect(store.item(id: recentUnpinned.id) == nil)
        #expect(store.item(id: oldQueued.id) != nil)
        #expect(store.item(id: oldQueuedImage.id) != nil)
        #expect(store.stackEntries().count == 2)

        // clearHistory(includePinned: true) still wipes everything including paste_stack.
        try store.clearHistory(includePinned: true)
        #expect(store.stats().totalItems == 0)
        #expect(store.stackEntries().isEmpty)
    }

    @Test("P0-3: Shelf deletion toast mentions Paste Stack removal when deleting queued items")
    @MainActor
    func p03ShelfDeletionToastIndicatesStackRemoval() {
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }

        L10n.setLanguage(.en)
        #expect(ShelfPanelController.formatDeletionToastMessage(deletedCount: 1, affectedStackItemCount: 0) == "Deleted")
        #expect(ShelfPanelController.formatDeletionToastMessage(deletedCount: 1, affectedStackItemCount: 1).contains("Paste Stack"))
        #expect(ShelfPanelController.formatDeletionToastMessage(deletedCount: 3, affectedStackItemCount: 2).contains("2 removed from Paste Stack"))

        L10n.setLanguage(.zhHans)
        #expect(ShelfPanelController.formatDeletionToastMessage(deletedCount: 1, affectedStackItemCount: 0) == "已删除")
        #expect(ShelfPanelController.formatDeletionToastMessage(deletedCount: 1, affectedStackItemCount: 1).contains("粘贴队列"))
        #expect(ShelfPanelController.formatDeletionToastMessage(deletedCount: 3, affectedStackItemCount: 2).contains("含 2 项同步移出粘贴队列"))
    }

    // MARK: - P0-4: Unified Top-of-List = Next Item for FIFO and LIFO

    @Test("P0-4: stackEntries, LIFO drag-to-top reorder, and Paste All all follow top-down execution order")
    @MainActor
    func p04UnifiedTopIsNextAcrossFIFOAndLIFO() async throws {
        ensureAppKitInitialized()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let itemA = try store.capture(CapturedPayload(plainText: "A"), appendToStackIfEnabled: false)
        let itemB = try store.capture(CapturedPayload(plainText: "B"), appendToStackIfEnabled: false)
        let itemC = try store.capture(CapturedPayload(plainText: "C"), appendToStackIfEnabled: false)
        let entryA = try store.pushToStack(itemID: itemA.id)
        let entryB = try store.pushToStack(itemID: itemB.id)
        let entryC = try store.pushToStack(itemID: itemC.id)

        // FIFO: index 0 is oldest (A).
        store.updateSettings { $0.stackLIFO = false }
        #expect(store.stackEntries().map(\.id) == [entryA.id, entryB.id, entryC.id])
        #expect(store.peekNextStackEntry()?.entry.id == entryA.id)

        // LIFO: index 0 is newest (C).
        store.updateSettings { $0.stackLIFO = true }
        #expect(store.stackEntries().map(\.id) == [entryC.id, entryB.id, entryA.id])
        #expect(store.peekNextStackEntry()?.entry.id == entryC.id)

        // LIFO drag-to-top: user drags A to Row 0 -> [A, C, B]; A immediately becomes the next popped item.
        try store.reorderStack(orderedEntryIDs: [entryA.id, entryC.id, entryB.id])
        #expect(store.stackEntries().map(\.id) == [entryA.id, entryC.id, entryB.id])
        #expect(store.peekNextStackEntry()?.entry.id == entryA.id)

        // Paste All in LIFO merges top-down matching displayed order: A, C, B.
        let pasteboard = NSPasteboard.withUniqueName()
        let pasteService = PasteService(pasteboard: pasteboard)
        let controller = PasteStackController(store: store, pasteService: pasteService)
        controller.postPasteSettleDelayMs = 0
        store.updateSettings { $0.directPasteEnabled = false }

        // Verify compact order toggle pill button labels and tooltips communicate execution semantics in both ZH and EN.
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }
        let orderButton = controller.orderToggleButtonForTesting

        L10n.setLanguage(.zhHans)
        controller.applySettings(store.settings())
        #expect(orderButton.attributedTitle.string == "先贴新")
        #expect(orderButton.toolTip?.contains("LIFO") == true)
        #expect(orderButton.toolTip?.contains("顶部") == true)

        L10n.setLanguage(.en)
        controller.applySettings(store.settings())
        #expect(orderButton.attributedTitle.string == "LIFO")
        #expect(orderButton.toolTip?.contains("Newest first") == true)

        // Toggle back to FIFO via button action and confirm label flips cleanly.
        orderButton.performClick(nil)
        #expect(store.settings().stackLIFO == false)
        #expect(orderButton.attributedTitle.string == "FIFO")
        #expect(orderButton.toolTip?.contains("Oldest first") == true)
        store.updateSettings { $0.stackLIFO = true }
        controller.applySettings(store.settings())

        controller.pasteAll(targetApp: nil)
        await waitUntil { store.stackEntries().isEmpty }
        #expect(pasteboard.string(forType: .string) == "A\nC\nB")
    }

    // MARK: - P0-5: Shelf <-> Paste Stack Coordination & Click Exemption

    @Test("P0-5: Window z-order, Shelf stack tooltip localization, and outside-click exemption for Paste Stack")
    @MainActor
    func p05ShelfStackCoordinationAndClickExemption() async throws {
        ensureAppKitInitialized()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let watcher = PasteboardWatcher { store.settings() }
        let pasteService = PasteService(watcher: watcher, pasteboard: NSPasteboard.withUniqueName())
        let thumbCache = ImageThumbCache(blobStore: store.blobStore, countLimit: 16)
        let shelf = ShelfPanelController(store: store, pasteService: pasteService, watcher: watcher, thumbCache: thumbCache)
        let stack = PasteStackController(store: store, pasteService: pasteService)

        // Paste Stack floats strictly above Shelf (.statusBar).
        #expect(stack.windowLevel.rawValue > shelf.windowLevel.rawValue)

        // Localization preserves drag-and-drop hint on Shelf's stack toolbar button in both ZH and EN.
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }

        var zhSettings = store.settings()
        zhSettings.language = .zhHans
        L10n.setLanguage(.zhHans)
        shelf.applySettings(zhSettings)
        #expect(shelf.stackButtonTooltip?.contains("可拖入卡片") == true)

        var enSettings = store.settings()
        enSettings.language = .en
        L10n.setLanguage(.en)
        shelf.applySettings(enSettings)
        #expect(shelf.stackButtonTooltip?.contains("drop cards here") == true)

        // Outside-click exemption keeps Shelf open when clicking the visible Paste Stack floating panel.
        shelf.shouldIgnoreOutsideClick = { screenPoint, localWindow in
            stack.ownsWindowOrContainsPoint(screenPoint: screenPoint, window: localWindow)
        }
        stack.show()
        defer { stack.hide() }

        let pointInsideStack = NSPoint(x: stack.panelFrame.midX, y: stack.panelFrame.midY)
        #expect(!shelf.shouldDismissForOutsideClick(at: pointInsideStack, localWindow: stack.window))
        #expect(!shelf.shouldDismissForOutsideClick(at: pointInsideStack, localWindow: nil))

        let unrelatedPoint = NSPoint(x: -50_000, y: -50_000)
        #expect(shelf.shouldDismissForOutsideClick(at: unrelatedPoint, localWindow: nil))

        // Verify Paste Stack table registers CardView.itemIDsPasteboardType for direct Shelf card drops.
        let tableView = try #require(descendants(of: NSTableView.self, in: stack.window.contentView).first)
        #expect(tableView.registeredDraggedTypes.contains(CardView.itemIDsPasteboardType))

        // Verify Shelf's onRequestOpenStack toggles Paste Stack open and closed.
        stack.hide()
        shelf.onRequestOpenStack = { stack.toggle() }
        #expect(!stack.isVisible)
        shelf.onRequestOpenStack?()
        #expect(stack.isVisible)
        shelf.onRequestOpenStack?()
        #expect(!stack.isVisible)

        // Verify external Shelf card drops into empty queue, mid-queue (FIFO), and top row (LIFO).
        let dropA = try store.capture(CapturedPayload(plainText: "drop-A"), appendToStackIfEnabled: false)
        let dropB = try store.capture(CapturedPayload(plainText: "drop-B"), appendToStackIfEnabled: false)
        let dropC = try store.capture(CapturedPayload(plainText: "drop-C"), appendToStackIfEnabled: false)
        let dropD = try store.capture(CapturedPayload(plainText: "drop-D"), appendToStackIfEnabled: false)

        store.updateSettings { $0.stackLIFO = false }
        // Drop into empty stack -> [A, C]
        #expect(stack.acceptExternalItemDrop(itemIDs: [dropA.id, dropC.id], atRow: 0))
        #expect(store.stackEntries().map(\.itemID) == [dropA.id, dropC.id])
        // Drop B at row 1 -> [A, B, C]
        #expect(stack.acceptExternalItemDrop(itemIDs: [dropB.id], atRow: 1))
        #expect(store.stackEntries().map(\.itemID) == [dropA.id, dropB.id, dropC.id])

        // Switch to LIFO -> displayed order is [C, B, A]; drop D at Row 0 (top/next) -> [D, C, B, A]
        store.updateSettings { $0.stackLIFO = true }
        #expect(store.stackEntries().map(\.itemID) == [dropC.id, dropB.id, dropA.id])
        #expect(stack.acceptExternalItemDrop(itemIDs: [dropD.id], atRow: 0))
        #expect(store.stackEntries().map(\.itemID) == [dropD.id, dropC.id, dropB.id, dropA.id])
        #expect(store.peekNextStackEntry()?.entry.itemID == dropD.id)

        // Coexistence test: when Shelf and Paste Stack are both open, triggering paste hides Shelf immediately via onWillPaste.
        store.updateSettings { $0.directPasteEnabled = false }
        stack.postPasteSettleDelayMs = 0
        var willPasteFired = false
        stack.onWillPaste = {
            willPasteFired = true
            if shelf.isVisible {
                shelf.hide(immediate: true)
            }
        }
        shelf.show()
        stack.show()
        defer {
            shelf.hide(immediate: true)
            stack.hide()
        }
        #expect(shelf.isVisible)
        #expect(stack.isVisible)

        stack.pasteNext(plainText: false, targetApp: nil)
        await waitUntil { willPasteFired && !shelf.isVisible }
        #expect(willPasteFired)
        #expect(!shelf.isVisible)
        #expect(stack.isVisible)
    }

    // MARK: - P0-6: Sound Rule, Serialized Rapid Paste & Hidden HUD Feedback

    @Test("P0-6: Feedback sound plays strictly on .pastedDirectly and never on copy-only or empty outcomes")
    @MainActor
    func p06SoundPlaysOnlyOnDirectPaste() async throws {
        let externalApp = try #require(anyLiveExternalApp())
        let pasteboard = NSPasteboard.withUniqueName()
        let service = PasteService(pasteboard: pasteboard)
        service.environment.hasConflictingKeys = { false }
        service.environment.frontmostApplication = { externalApp }
        service.environment.activationSettleMs = 0
        service.environment.postCommandV = { _, done in done(true) }

        var soundPlayCount = 0
        service.environment.playFeedbackSound = { soundPlayCount += 1 }

        let validItem = ClipboardItem(id: 10, contentHash: "h10", type: .text, preview: "sound-test")
        let validPayload = MaterializedPayload(item: validItem, plainText: "sound-test")
        let emptyPayload = MaterializedPayload(item: validItem, plainText: nil)

        // 1. emptyPayload -> no sound
        var outcome: PasteOutcome?
        service.paste(emptyPayload, plainTextOnly: false, directPaste: true, targetApp: externalApp, playSound: true, completion: { outcome = $0 })
        #expect(outcome == .emptyPayload)
        #expect(soundPlayCount == 0)

        // 2. copiedOnlyDisabled -> no sound
        outcome = nil
        service.paste(validPayload, plainTextOnly: false, directPaste: false, targetApp: externalApp, playSound: true, completion: { outcome = $0 })
        #expect(outcome == .copiedOnlyDisabled)
        #expect(soundPlayCount == 0)

        // 3. copiedOnlyNoAccessibility -> no sound
        outcome = nil
        service.environment.isAccessibilityTrusted = { false }
        service.paste(validPayload, plainTextOnly: false, directPaste: true, targetApp: externalApp, playSound: true, completion: { outcome = $0 })
        #expect(outcome == .copiedOnlyNoAccessibility)
        #expect(soundPlayCount == 0)

        // 4. copiedOnlyNoTargetApp -> no sound (when no live external frontmost app exists either)
        outcome = nil
        service.environment.isAccessibilityTrusted = { true }
        service.environment.frontmostApplication = { nil }
        service.paste(validPayload, plainTextOnly: false, directPaste: true, targetApp: nil, playSound: true, completion: { outcome = $0 })
        #expect(outcome == .copiedOnlyNoTargetApp)
        #expect(soundPlayCount == 0)

        // 5. pastedDirectly -> plays sound exactly once
        outcome = nil
        service.environment.frontmostApplication = { externalApp }
        service.paste(validPayload, plainTextOnly: false, directPaste: true, targetApp: externalApp, playSound: true, completion: { outcome = $0 })
        await waitUntil { outcome != nil }
        #expect(outcome == .pastedDirectly)
        #expect(soundPlayCount == 1)
    }

    @Test("P0-6: Rapid ⌘⌥V presses serialize pop+write+paste without clipboard overwrite race and emit hidden HUD feedback")
    @MainActor
    func p06SerializedRapidPasteAndHiddenHUD() async throws {
        ensureAppKitInitialized()
        let externalApp = try #require(anyLiveExternalApp())
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings {
            $0.directPasteEnabled = true
            $0.stackLIFO = false
        }
        let item1 = try store.capture(CapturedPayload(plainText: "burst-1"), appendToStackIfEnabled: false)
        let item2 = try store.capture(CapturedPayload(plainText: "burst-2"), appendToStackIfEnabled: false)
        let item3 = try store.capture(CapturedPayload(plainText: "burst-3"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: item1.id)
        _ = try store.pushToStack(itemID: item2.id)
        _ = try store.pushToStack(itemID: item3.id)

        let pasteboard = NSPasteboard.withUniqueName()
        let service = PasteService(pasteboard: pasteboard)
        service.environment.isAccessibilityTrusted = { true }
        service.environment.hasConflictingKeys = { false }
        service.environment.frontmostApplication = { externalApp }
        service.environment.activationSettleMs = 0

        var observedClipboardAtPasteTime: [String] = []
        var activePosts = 0
        var maxConcurrentPosts = 0
        service.environment.postCommandV = { _, done in
            activePosts += 1
            maxConcurrentPosts = max(maxConcurrentPosts, activePosts)
            // Capture clipboard after an async delay to prove no subsequent burst overwrote it mid-flight.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) {
                observedClipboardAtPasteTime.append(pasteboard.string(forType: .string) ?? "<nil>")
                activePosts -= 1
                done(true)
            }
        }

        let controller = PasteStackController(store: store, pasteService: service)
        controller.postPasteSettleDelayMs = 15

        var hudMessages: [(String, FloatingToastStyle)] = []
        controller.onHUDNotification = { msg, style in
            hudMessages.append((msg, style))
        }

        // Fire three rapid back-to-back ⌘⌥V pastes while the panel is hidden.
        controller.pasteNext(plainText: false, targetApp: externalApp)
        controller.pasteNext(plainText: false, targetApp: externalApp)
        controller.pasteNext(plainText: false, targetApp: externalApp)

        await waitUntil(timeout: 3.0) { observedClipboardAtPasteTime.count == 3 && hudMessages.count == 3 }
        #expect(maxConcurrentPosts == 1)
        #expect(observedClipboardAtPasteTime == ["burst-1", "burst-2", "burst-3"])
        #expect(store.stackEntries().isEmpty)
        try #require(hudMessages.count == 3)
        #expect(hudMessages.allSatisfy { $0.1 == .info })
        #expect(hudMessages[0].0.contains("2"))
        #expect(hudMessages[1].0.contains("1"))

        // Fourth press on empty stack emits empty-queue HUD feedback (both when hidden and when visible).
        controller.pasteNext(plainText: false, targetApp: externalApp)
        await waitUntil { hudMessages.count == 4 }
        #expect(hudMessages.last?.1 == .info)

        controller.show()
        controller.pasteNext(plainText: false, targetApp: externalApp)
        await waitUntil { hudMessages.count == 5 }
        #expect(hudMessages.last?.1 == .info)
        controller.hide()

        // Hidden Accessibility-missing paste triggers onAccessibilityRequired callback.
        let item4 = try store.capture(CapturedPayload(plainText: "needs-ax"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: item4.id)
        service.environment.isAccessibilityTrusted = { false }
        var axCallbackTriggered = false
        controller.onAccessibilityRequired = { axCallbackTriggered = true }

        controller.pasteNext(plainText: false, targetApp: externalApp)
        await waitUntil { axCallbackTriggered }
        #expect(axCallbackTriggered)

        // Hidden no-target-app paste writes clipboard, skips ⌘V, and emits warning HUD.
        let item5 = try store.capture(CapturedPayload(plainText: "no-target-hud"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: item5.id)
        service.environment.isAccessibilityTrusted = { true }
        service.environment.frontmostApplication = { nil }
        controller.targetAppResolverOverride = { _ in nil }
        hudMessages.removeAll()

        controller.pasteNext(plainText: false, targetApp: nil)
        await waitUntil { !hudMessages.isEmpty }
        #expect(hudMessages.last?.1 == .warning)
        #expect(hudMessages.last?.0.contains("⌘V") == true)
        #expect(pasteboard.string(forType: .string) == "no-target-hud")
    }

    @Test("Shared ExternalAppTracker preserves target resolution across Shelf and Paste Stack when ClipJet becomes frontmost")
    @MainActor
    func sharedExternalAppTrackerResolvesAcrossControllers() async throws {
        ensureAppKitInitialized()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let externalApp = try #require(anyLiveExternalApp())
        let tracker = ExternalAppTracker()
        defer { tracker.stop() }
        tracker.frontmostApplicationProvider = { externalApp }
        tracker.recordFrontmostIfExternal()
        #expect(tracker.lastExternalAppPID == externalApp.processIdentifier)

        // Simulate ClipJet becoming frontmost (e.g. after closing Settings): tracker still resolves the cached external app.
        tracker.frontmostApplicationProvider = { NSRunningApplication.current }
        let resolved = tracker.resolveTargetApp()
        #expect(resolved?.processIdentifier == externalApp.processIdentifier)

        // Verify PasteStackController injected with the shared tracker auto-pastes into the tracked external app.
        let store = try makeStore(in: dir)
        store.updateSettings { $0.directPasteEnabled = true }
        let item = try store.capture(CapturedPayload(plainText: "tracked-paste"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: item.id)

        let pasteboard = NSPasteboard.withUniqueName()
        let service = PasteService(pasteboard: pasteboard)
        service.environment.isAccessibilityTrusted = { true }
        service.environment.hasConflictingKeys = { false }
        service.environment.frontmostApplication = { externalApp }
        service.environment.isOwnKeyWindowActive = { false }
        service.environment.activationSettleMs = 0
        var postedCount = 0
        service.environment.postCommandV = { _, done in
            postedCount += 1
            done(true)
        }

        let stack = PasteStackController(store: store, pasteService: service, externalAppTracker: tracker, frameAutosaveName: nil)
        stack.postPasteSettleDelayMs = 0
        stack.pasteNext(plainText: false, targetApp: nil)
        await waitUntil { postedCount == 1 }
        #expect(pasteboard.string(forType: .string) == "tracked-paste")
        #expect(store.stackEntries().isEmpty)
    }
}
