import AppKit
@testable import ClipJetCore
@testable import ClipJetSystem
@testable import ClipJetUI
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// Behavioral test suite covering Phase-2 Paste Stack P1-1 through P1-6 across
/// `ClipJetCore`, `ClipJetSystem`, and `ClipJetUI`.
@Suite("Paste Stack P1 Regression Suite", .serialized)
struct PasteStackP1Tests {
    /// Creates an isolated temporary directory cleaned up by the caller.
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipJetP1Tests-\(UUID().uuidString)", isDirectory: true)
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

    /// Generates valid in-memory PNG bytes for image paste tests.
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
        ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.25, blue: 0.2, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    /// Generates minimal valid RTF bytes representing `text`.
    private func makeRTFData(_ text: String) throws -> Data {
        let attr = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.boldSystemFont(ofSize: 14)]
        )
        return try attr.data(
            from: NSRange(location: 0, length: attr.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
    }

    /// Suspends cooperatively on `MainActor` until `condition()` holds or `timeout` elapses.
    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Recursively collects all descendant subviews of type `T`.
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

    /// Initializes shared `NSApplication` in accessory mode for headless AppKit tests.
    @MainActor
    private func ensureAppKitInitialized() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
    }

    /// Builds a synthetic AppKit keyDown event for hotkey validation tests.
    private func makeKeyEvent(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }

    // MARK: - P1-1: Recording Lifecycle, Global Visibility & Capture-Paused Fallback

    @Test("P1-1: Startup resets stale recording state while preserving runtime toggle capability")
    @MainActor
    func p11SessionRecordingLifecycleResetOnStartup() throws {
        ensureAppKitInitialized()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings { $0.stackCaptureEnabled = true }
        #expect(store.settings().stackCaptureEnabled)

        // Direct static helper resets persisted true -> false once and becomes a no-op thereafter.
        #expect(StatusBarController.resetSessionRecordingStateIfNeeded(in: store) == true)
        #expect(store.settings().stackCaptureEnabled == false)
        #expect(StatusBarController.resetSessionRecordingStateIfNeeded(in: store) == false)

        // Full StatusBarController.start() also clears persisted recording state from a prior session.
        store.updateSettings { $0.stackCaptureEnabled = true }
        let statusBar = StatusBarController(store: store, presentOnboardingOnFirstLaunch: false)
        statusBar.hotkeyManagerForTesting.registerOverride = { _, _ in true }
        statusBar.start()
        defer { statusBar.shutdown() }

        #expect(store.settings().stackCaptureEnabled == false)

        // Runtime toggling after startup continues to work normally.
        statusBar.stackControllerForTesting.setRecordingEnabled(true)
        #expect(store.settings().stackCaptureEnabled == true)
        statusBar.stackControllerForTesting.setRecordingEnabled(false)
        #expect(store.settings().stackCaptureEnabled == false)
    }

    @Test("P1-1: Menu bar icon, dropdown menu items, Shelf badge/toast, and Paste Stack recording highlight stay synchronized")
    @MainActor
    func p11GlobalVisibilityStatusIconMenuShelfBadgeAndRecordingHighlight() throws {
        ensureAppKitInitialized()
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }

        // 1. Status bar icon uses red-dot composite strictly when recording && !paused.
        let idleImg = try #require(StatusBarController.makeStatusIconImage(paused: false, isRecordingStack: false))
        #expect(idleImg.isTemplate)
        let pausedImg = try #require(StatusBarController.makeStatusIconImage(paused: true, isRecordingStack: false))
        #expect(pausedImg.isTemplate)
        let pausedRecordingImg = try #require(StatusBarController.makeStatusIconImage(paused: true, isRecordingStack: true))
        #expect(pausedRecordingImg.isTemplate)
        let activeRecordingImg = try #require(StatusBarController.makeStatusIconImage(paused: false, isRecordingStack: true))
        #expect(!activeRecordingImg.isTemplate)

        // 2. Dynamic tooltips reflect recording, pause conflict, and queue depth cleanly in ZH and EN.
        L10n.setLanguage(.zhHans)
        #expect(StatusBarController.statusTooltip(paused: false, stackCount: 3, isRecordingStack: true).contains("队列录制中 · 3 项"))
        #expect(StatusBarController.statusTooltip(paused: true, stackCount: 2, isRecordingStack: true).contains("已暂停监听"))
        L10n.setLanguage(.en)
        #expect(StatusBarController.statusTooltip(paused: false, stackCount: 3, isRecordingStack: true).contains("Recording Stack · 3 queued"))
        #expect(StatusBarController.statusTooltip(paused: true, stackCount: 0, isRecordingStack: true).contains("Capture Paused"))

        // 3. StatusBarController menu exposes recording toggle & Clear Paste Stack (disabled when empty).
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings { $0.language = .zhHans }
        L10n.setLanguage(.zhHans)

        let statusBar = StatusBarController(store: store, presentOnboardingOnFirstLaunch: false)
        statusBar.hotkeyManagerForTesting.registerOverride = { _, _ in true }
        statusBar.start()
        defer { statusBar.shutdown() }

        let menu = statusBar.statusMenuForTesting
        statusBar.menuNeedsUpdate(menu)
        let startRecordingItem = menu.items.first { $0.title.contains("开启粘贴队列录制模式") }
        #expect(startRecordingItem != nil)
        let clearWhenEmptyItem = menu.items.first { $0.title.contains("清空粘贴队列") }
        #expect(clearWhenEmptyItem?.isEnabled == false)

        // Add 2 queued items and enable recording via menu action.
        let item1 = try store.capture(CapturedPayload(plainText: "m1"), appendToStackIfEnabled: false)
        let item2 = try store.capture(CapturedPayload(plainText: "m2"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: item1.id)
        _ = try store.pushToStack(itemID: item2.id)
        statusBar.handleToggleStackRecording()

        #expect(store.settings().stackCaptureEnabled == true)
        #expect(statusBar.shelfControllerForTesting.stackBadgeCountValue == 2)
        #expect(statusBar.shelfControllerForTesting.isStackRecordingIndicatorActive == true)
        #expect(statusBar.statusBarTitle.contains("2") == true)

        statusBar.menuNeedsUpdate(menu)
        let stopRecordingItem = menu.items.first { $0.title.contains("● 录制模式：开启（点击停止）") }
        #expect(stopRecordingItem != nil)
        let clearWhenFilledItem = menu.items.first { $0.title.contains("清空粘贴队列 (2)") }
        #expect(clearWhenFilledItem?.isEnabled == true)

        // Clearing stack via menu clears queue without deleting original clipboard history.
        statusBar.handleClearPasteStack()
        #expect(store.stackEntries().isEmpty)
        #expect(store.item(id: item1.id) != nil)
        #expect(store.item(id: item2.id) != nil)
        #expect(statusBar.shelfControllerForTesting.stackBadgeCountValue == 0)

        // 4. Shelf enqueue toast always surfaces the updated total count in both languages.
        L10n.setLanguage(.zhHans)
        #expect(ShelfPanelController.formatAddedToStackToast(addedCount: 1, totalCount: 4) == "已加入粘贴队列（当前共 4 项）")
        #expect(ShelfPanelController.formatAddedToStackToast(addedCount: 3, totalCount: 5) == "已将 3 项加入粘贴队列（当前共 5 项）")
        L10n.setLanguage(.en)
        #expect(ShelfPanelController.formatAddedToStackToast(addedCount: 1, totalCount: 4) == "Added to Paste Stack (4 total)")
        #expect(ShelfPanelController.formatAddedToStackToast(addedCount: 3, totalCount: 5) == "Added 3 items to Paste Stack (5 total)")

        // 5. PasteStackController header transitions recording pill visual state cleanly.
        let stack = statusBar.stackControllerForTesting
        stack.show()
        defer { stack.hide() }

        stack.setRecordingEnabled(true)
        #expect(stack.recordingVisualState == .recording)

        stack.setRecordingEnabled(false)
        #expect(stack.recordingVisualState == .idle)
    }

    @Test("P1-1: Capture paused shows yellow warning banner in Paste Stack and Resume Now syncs StatusBar & Shelf immediately")
    @MainActor
    func p11CapturePausedBannerAndOneClickResume() throws {
        ensureAppKitInitialized()
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }
        L10n.setLanguage(.zhHans)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings {
            $0.language = .zhHans
            $0.capturePaused = true
            $0.directPasteEnabled = false
        }
        let item = try store.capture(CapturedPayload(plainText: "paused-item"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: item.id)

        let statusBar = StatusBarController(store: store, presentOnboardingOnFirstLaunch: false)
        statusBar.hotkeyManagerForTesting.registerOverride = { _, _ in true }
        statusBar.start()
        defer { statusBar.shutdown() }

        let stack = statusBar.stackControllerForTesting
        stack.show()
        defer { stack.hide() }

        // Single warning banner slot displays capturePaused yellow warning with [立即恢复].
        #expect(stack.activeWarningBannerMode == .capturePaused)
        #expect(stack.warningBannerView.isHidden == false)
        let bannerLabels = descendants(of: NSTextField.self, in: stack.warningBannerView).map(\.stringValue)
        let bannerButtons = descendants(of: NSButton.self, in: stack.warningBannerView)
        #expect(bannerLabels.contains(where: { $0.contains("剪贴板监听已暂停") }))
        #expect(bannerButtons.contains(where: { $0.title == "立即恢复" && !$0.isHidden }))

        // Enabling recording while paused keeps capturePaused banner visible and switches pill to .pausedWarning.
        stack.setRecordingEnabled(true)
        #expect(stack.activeWarningBannerMode == .capturePaused)
        #expect(stack.recordingVisualState == .pausedWarning)
        #expect(statusBar.shelfControllerForTesting.isStackRecordingIndicatorActive == false)

        // Clicking Resume Now clears capturePaused, hides banner, activates .recording, and synchronously updates StatusBar & Shelf.
        stack.resumeCaptureFromBanner()

        #expect(store.settings().capturePaused == false)
        #expect(stack.activeWarningBannerMode == .hidden)
        #expect(stack.warningBannerView.isHidden == true)
        #expect(stack.recordingVisualState == .recording)
        #expect(statusBar.shelfControllerForTesting.isStackRecordingIndicatorActive == true)
        #expect(statusBar.statusBarTitle.contains("1"))
    }

    // MARK: - P1-2: Local Plain Checkbox Override vs Global Always Paste Plain Text

    @Test("P1-2: Local Plain checkbox follows global changes only when global changes and allows overriding global plain text")
    @MainActor
    func p12PlainCheckboxLocalOverrideAndGlobalSync() async throws {
        ensureAppKitInitialized()
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings {
            $0.directPasteEnabled = false
            $0.alwaysPastePlainText = true
            $0.language = .zhHans
        }
        L10n.setLanguage(.zhHans)

        let pasteboard = NSPasteboard.withUniqueName()
        let pasteService = PasteService(pasteboard: pasteboard)
        let stack = PasteStackController(store: store, pasteService: pasteService, frameAutosaveName: nil)
        stack.postPasteSettleDelayMs = 0

        // Initialized from global alwaysPastePlainText == true, with bilingual tooltip present.
        #expect(stack.isPlainTextEnabled == true)
        #expect(stack.plainTextToolTip?.contains("纯文本") == true)

        // Manual override: user unchecks Plain inside Paste Stack despite global alwaysPastePlainText == true.
        stack.isPlainTextEnabled = false
        #expect(stack.isPlainTextEnabled == false)

        // Unrelated settings change (language/appearance) must NOT reset the user's manual override.
        var unrelatedUpdate = store.settings()
        unrelatedUpdate.language = .en
        unrelatedUpdate.appearanceMode = .dark
        L10n.setLanguage(.en)
        stack.applySettings(unrelatedUpdate)
        #expect(stack.isPlainTextEnabled == false)
        #expect(stack.plainTextToolTip?.contains("plain text") == true)

        // Enqueue an RTF item and an Image item; both must paste in full rich/image format when checkbox is OFF.
        let rtfBytes = try makeRTFData("Formatted Hello")
        let rtfItem = try store.capture(
            CapturedPayload(plainText: "Formatted Hello", rtfData: rtfBytes),
            appendToStackIfEnabled: false
        )
        let pngBytes = try makePNGData()
        let imageItem = try store.capture(
            CapturedPayload(imageData: pngBytes, imageExtension: "png"),
            appendToStackIfEnabled: false
        )
        _ = try store.pushToStack(itemID: rtfItem.id)
        _ = try store.pushToStack(itemID: imageItem.id)

        // 1. pasteNext honors local Plain == false and writes RTF data despite global alwaysPastePlainText == true.
        stack.pasteNext(plainText: false, targetApp: nil)
        await waitUntil { store.stackEntries().count == 1 }
        #expect(pasteboard.data(forType: .rtf) == rtfBytes)
        #expect(pasteboard.string(forType: .string) == "Formatted Hello")

        // 2. Row double-click path (pasteEntryAtRow) honors local Plain == false and pastes image without rejection.
        stack.show()
        defer { stack.hide() }
        stack.pasteEntryAtRow(0, targetApp: nil)
        await waitUntil { store.stackEntries().isEmpty }
        #expect(pasteboard.data(forType: .png) != nil)

        // 3. Re-checking local Plain checkbox strips RTF on pasteNext.
        let rtfItem2 = try store.capture(
            CapturedPayload(plainText: "Plain Only", rtfData: try makeRTFData("Plain Only")),
            appendToStackIfEnabled: false
        )
        _ = try store.pushToStack(itemID: rtfItem2.id)
        stack.isPlainTextEnabled = true
        stack.pasteNext(plainText: false, targetApp: nil)
        await waitUntil { store.stackEntries().isEmpty }
        #expect(pasteboard.string(forType: .string) == "Plain Only")
        #expect(pasteboard.data(forType: .rtf) == nil)

        // 4. Changing global alwaysPastePlainText from true -> false syncs the checkbox back to false.
        let updatedGlobal = store.updateSettings { $0.alwaysPastePlainText = false }
        stack.applySettings(updatedGlobal)
        #expect(stack.isPlainTextEnabled == false)
    }

    // MARK: - P1-3: Flush Pasteboard Poll Before Stopping Recording or Pasting While Recording

    @Test("P1-3: Stopping recording and pasting while recording flush pasteboard poll synchronously to avoid lost copies")
    @MainActor
    func p13FlushPasteboardPollBeforeStopRecordingAndBeforePasteWhileRecording() async throws {
        ensureAppKitInitialized()
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings {
            $0.directPasteEnabled = false
            $0.stackLIFO = false
        }

        let pasteboard = NSPasteboard.withUniqueName()
        let watcher = PasteboardWatcher(pasteboard: pasteboard) { store.settings() }
        watcher.onCapture = { payload in
            _ = try? store.capture(payload)
        }
        let pasteService = PasteService(watcher: watcher, pasteboard: pasteboard)

        var flushCount = 0
        let stack = PasteStackController(
            store: store,
            pasteService: pasteService,
            flushPasteboardPoll: {
                flushCount += 1
                watcher.pollNow()
            },
            frameAutosaveName: nil
        )
        stack.postPasteSettleDelayMs = 0

        // Scenario A: Recording ON -> user copies right before toggling OFF -> flush captures it before disabling!
        stack.setRecordingEnabled(true)
        pasteboard.clearContents()
        pasteboard.setString("copied-right-before-stop", forType: .string)
        #expect(store.stackEntries().isEmpty)

        stack.setRecordingEnabled(false)
        #expect(flushCount == 1)
        #expect(store.settings().stackCaptureEnabled == false)
        #expect(store.stackEntries().compactMap(\.item?.preview) == ["copied-right-before-stop"])

        // Clear queue for paste-while-recording scenarios.
        try store.clearStack()

        // Scenario B: pasteNext while recording ON flushes unpolled copy BEFORE overwriting clipboard with queued item.
        let firstItem = try store.capture(CapturedPayload(plainText: "queued-first"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: firstItem.id)
        stack.setRecordingEnabled(true)

        pasteboard.clearContents()
        pasteboard.setString("unpolled-second", forType: .string)
        stack.pasteNext(plainText: false, targetApp: nil)
        await waitUntil { pasteboard.string(forType: .string) == "queued-first" }

        // "queued-first" was pasted, and "unpolled-second" was captured and preserved in stack!
        #expect(store.stackEntries().compactMap(\.item?.preview) == ["unpolled-second"])

        // Scenario C: Double-click row paste while recording ON flushes unpolled copy before overwriting clipboard.
        stack.show()
        defer { stack.hide() }
        pasteboard.clearContents()
        pasteboard.setString("unpolled-third", forType: .string)
        stack.pasteEntryAtRow(0, targetApp: nil)
        await waitUntil { pasteboard.string(forType: .string) == "unpolled-second" }
        #expect(store.stackEntries().compactMap(\.item?.preview) == ["unpolled-third"])

        // Scenario D: Paste All while recording ON flushes unpolled copy before reading/combining the stack.
        pasteboard.clearContents()
        pasteboard.setString("unpolled-fourth", forType: .string)
        stack.pasteAll(targetApp: nil)
        await waitUntil { store.stackEntries().isEmpty }
        #expect(pasteboard.string(forType: .string) == "unpolled-third\nunpolled-fourth")

        // Scenario E: When recording is OFF, pasteNext does not invoke flushPasteboardPoll.
        stack.setRecordingEnabled(false)
        let extraItem = try store.capture(CapturedPayload(plainText: "idle-paste"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: extraItem.id)
        let flushCountBeforeIdlePaste = flushCount
        stack.pasteNext(plainText: false, targetApp: nil)
        await waitUntil { store.stackEntries().isEmpty }
        #expect(flushCount == flushCountBeforeIdlePaste)
    }

    // MARK: - P1-4: Multi-Select Chronological Enqueue & Live Content-Edit Refresh

    @Test("P1-4: Batch enqueue from Shelf uses oldest-to-newest copy order and Paste Stack refreshes after text/title edits")
    @MainActor
    func p14MultiSelectChronologicalEnqueueAndLiveEditRefresh() throws {
        ensureAppKitInitialized()
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }
        L10n.setLanguage(.zhHans)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings {
            $0.stackLIFO = false
            $0.language = .zhHans
        }

        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
        let itemA = try store.capture(CapturedPayload(plainText: "Alpha", copiedAt: baseTime), appendToStackIfEnabled: false)
        let itemB = try store.capture(CapturedPayload(plainText: "Beta", copiedAt: baseTime.addingTimeInterval(10)), appendToStackIfEnabled: false)
        let itemC = try store.capture(CapturedPayload(plainText: "Gamma", copiedAt: baseTime.addingTimeInterval(20)), appendToStackIfEnabled: false)

        // Shelf displays newest-first [C, B, A]; chronological helper must return [A, B, C].
        #expect(ShelfPanelController.orderedForStackEnqueue([itemC, itemB, itemA]).map(\.id) == [itemA.id, itemB.id, itemC.id])

        // Dropping newest-first IDs [C, B, A] onto Shelf stack button pushes [A, B, C] and includes total count in toast.
        let watcher = PasteboardWatcher { store.settings() }
        let pasteService = PasteService(watcher: watcher, pasteboard: NSPasteboard.withUniqueName())
        let thumbCache = ImageThumbCache(blobStore: store.blobStore, countLimit: 16)
        let shelf = ShelfPanelController(store: store, pasteService: pasteService, watcher: watcher, thumbCache: thumbCache)
        var capturedToasts: [String] = []
        shelf.onToast = { capturedToasts.append($0) }

        #expect(shelf.handleDropItemsToStack([itemC.id, itemB.id, itemA.id]))
        #expect(store.stackEntries().map(\.itemID) == [itemA.id, itemB.id, itemC.id])
        #expect(shelf.stackBadgeCountValue == 3)
        #expect(capturedToasts.last == "已将 3 项加入粘贴队列（当前共 3 项）")

        // Dragging newest-first IDs [C, B, A] directly into Paste Stack panel also inserts oldest-to-newest [A, B, C].
        try store.clearStack()
        let stack = PasteStackController(store: store, pasteService: pasteService, frameAutosaveName: nil)
        var stackToasts: [String] = []
        stack.onHUDNotification = { msg, _ in stackToasts.append(msg) }
        #expect(stack.acceptExternalItemDrop(itemIDs: [itemC.id, itemB.id, itemA.id], atRow: 0))
        #expect(store.stackEntries().map(\.itemID) == [itemA.id, itemB.id, itemC.id])
        #expect(stackToasts.last == "已将 3 项加入粘贴队列（当前共 3 项）")

        // LIFO consistency: all three batch-enqueue entry points must yield [C, B, A] in LIFO
        // and preserve chronological [A, B, C] when toggling back to FIFO.
        store.updateSettings { $0.stackLIFO = true }

        // Entry 1: ShelfPanelController.addSelectedToStack() with all 3 items selected
        try store.clearStack()
        shelf.show()
        shelf.moveSelection(to: 0, extending: false)
        shelf.moveSelection(to: 2, extending: true)
        shelf.addSelectedToStack()
        shelf.hide(immediate: true)
        #expect(store.stackEntries().map(\.itemID) == [itemC.id, itemB.id, itemA.id])
        store.updateSettings { $0.stackLIFO = false }
        #expect(store.stackEntries().map(\.itemID) == [itemA.id, itemB.id, itemC.id])

        // Entry 2: ShelfPanelController.handleDropItemsToStack([C, B, A])
        store.updateSettings { $0.stackLIFO = true }
        try store.clearStack()
        #expect(shelf.handleDropItemsToStack([itemC.id, itemB.id, itemA.id]))
        #expect(store.stackEntries().map(\.itemID) == [itemC.id, itemB.id, itemA.id])
        store.updateSettings { $0.stackLIFO = false }
        #expect(store.stackEntries().map(\.itemID) == [itemA.id, itemB.id, itemC.id])

        // Entry 3: PasteStackController.acceptExternalItemDrop(itemIDs: [C, B, A], atRow: 0)
        store.updateSettings { $0.stackLIFO = true }
        try store.clearStack()
        #expect(stack.acceptExternalItemDrop(itemIDs: [itemC.id, itemB.id, itemA.id], atRow: 0))
        #expect(store.stackEntries().map(\.itemID) == [itemC.id, itemB.id, itemA.id])
        store.updateSettings { $0.stackLIFO = false }
        #expect(store.stackEntries().map(\.itemID) == [itemA.id, itemB.id, itemC.id])

        // Live refresh when editing text or renaming title of an already-queued item.
        stack.show()
        defer { stack.hide() }
        let reloadCountAfterShow = stack.tableReloadCount

        // Redundant reload without content mutation does not churn tableView.
        stack.reloadData()
        #expect(stack.tableReloadCount == reloadCountAfterShow)

        // Text edit updates fingerprint, reloads table, and renders updated preview in row 0.
        _ = try store.updateText(itemID: itemA.id, newText: "Alpha Edited Content")
        stack.reloadData()
        #expect(stack.tableReloadCount == reloadCountAfterShow + 1)
        #expect(stack.renderedRowSnippet(at: 0)?.contains("Alpha Edited Content") == true)

        // Title rename updates fingerprint, reloads table, and displays the new custom title in row 0.
        _ = try store.renameItem(itemID: itemA.id, title: "Pinned Prompt Title")
        stack.reloadData()
        #expect(stack.tableReloadCount == reloadCountAfterShow + 2)
        #expect(stack.renderedRowSnippet(at: 0)?.contains("Pinned Prompt Title") == true)
    }

    // MARK: - P1-5: Hotkey Conflict Validation, Registration Failure Alerts & Shortcut Cheat Sheet

    @Test("P1-5: Duplicate hotkey validation blocks saving, registration failures surface in Settings & menu, and cheat sheet lists Paste Stack keys")
    @MainActor
    func p15HotkeyConflictValidationRegistrationWarningsAndShortcutsCheatSheet() throws {
        ensureAppKitInitialized()
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }
        L10n.setLanguage(.zhHans)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings { $0.language = .zhHans }

        let statusBar = StatusBarController(store: store, presentOnboardingOnFirstLaunch: false)
        // Simulate `.toggleStack` being occupied by another app while other shortcuts succeed.
        statusBar.hotkeyManagerForTesting.registerOverride = { _, action in
            action != .toggleStack
        }
        let status = statusBar.refreshHotkeyRegistrations(for: store.settings(), notifyOnConflict: false)
        #expect(status[.toggleShelf] == true)
        #expect(status[.toggleStack] == false)
        #expect(status[.pasteNextStack] == true)
        #expect(statusBar.hotkeyRegistrationStatus == status)

        // 1. Settings General tab shows orange occupation warning on the conflicted row only.
        let settingsController = statusBar.settingsControllerForTesting
        #expect(settingsController.conflictWarningText(for: .toggleShelf) == nil)
        #expect(settingsController.conflictWarningText(for: .toggleStack) == "⚠︎ 已被其他应用占用")
        #expect(settingsController.conflictWarningText(for: .pasteNextStack) == nil)

        // 2. Menu bar dropdown surfaces the conflict entry at the top wired to Settings General tab.
        let menu = statusBar.statusMenuForTesting
        statusBar.menuNeedsUpdate(menu)
        let firstItem = try #require(menu.items.first)
        #expect(firstItem.title.contains("快捷键冲突"))
        #expect(firstItem.title.contains(store.settings().stackHotkey.displayString))
        #expect(firstItem.action != nil)

        // 3. Recording a duplicate ClipJet shortcut (⌘⇧V onto Toggle Paste Stack) is blocked with inline message naming the conflict.
        let originalStackChord = store.settings().stackHotkey
        let duplicateEvent = try makeKeyEvent(keyCode: 9, modifiers: [.command, .shift]) // ⌘⇧V (already Shelf)
        settingsController.simulateRecordedKeyEvent(duplicateEvent, for: .toggleStack)
        #expect(store.settings().stackHotkey == originalStackChord)
        #expect(settingsController.hotkeyValidationErrorText.contains("⌘⇧V"))
        #expect(settingsController.hotkeyValidationErrorText.contains("打开 / 收起面板"))

        // Recording a unique valid chord (⌘⌥⇧K, keyCode 40) succeeds and updates settings.
        let validEvent = try makeKeyEvent(keyCode: 40, modifiers: [.command, .option, .shift])
        settingsController.simulateRecordedKeyEvent(validEvent, for: .toggleStack)
        #expect(store.settings().stackHotkey.keyCode == 40)
        #expect(settingsController.hotkeyValidationErrorText.isEmpty)

        // 4. Shortcuts & About tab includes ⌘⇧S and Paste Stack internal keyboard navigation keys.
        let cheatSheetTexts = settingsController.shortcutCheatSheetTexts()
        #expect(cheatSheetTexts.contains("⌘⇧S"))
        #expect(cheatSheetTexts.contains("↑ / ↓"))
        #expect(cheatSheetTexts.contains("Return / ⇧Return"))
        #expect(cheatSheetTexts.contains("Delete"))
        #expect(cheatSheetTexts.contains("Space"))
        #expect(cheatSheetTexts.contains("Esc (Stack)"))
    }

    // MARK: - P1-6: Multi-Screen Visibility, Frame Persistence, 320pt Min Width & Multi-Line Banners

    @Test("P1-6: Enforces multi-screen visibility bounds, persists panel frame, sets 320pt min width, and wraps banners cleanly")
    @MainActor
    func p16MultiScreenVisibilityFramePersistenceMinWidthAndWrappingBanners() throws {
        ensureAppKitInitialized()
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }

        let primaryScreen = NSRect(x: 0, y: 40, width: 1440, height: 860)
        let secondaryScreen = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
        let singleScreenList = [primaryScreen]
        let dualScreenList = [primaryScreen, secondaryScreen]

        // 1. Visibility threshold checks (>= 80x80 intersection AND reachable top title bar).
        let onPrimary = NSRect(x: 900, y: 300, width: 356, height: 420)
        #expect(PasteStackController.isFrameVisible(onPrimary, onVisibleFrames: singleScreenList))

        let onDisconnectedMonitor = NSRect(x: 2000, y: 300, width: 356, height: 420)
        #expect(!PasteStackController.isFrameVisible(onDisconnectedMonitor, onVisibleFrames: singleScreenList))
        #expect(PasteStackController.isFrameVisible(onDisconnectedMonitor, onVisibleFrames: dualScreenList))

        // Barely peeking by 40pt (< 80pt threshold) must be treated as off-screen.
        let barelyPeeking = NSRect(x: 1400, y: 300, width: 356, height: 420)
        #expect(!PasteStackController.isFrameVisible(barelyPeeking, onVisibleFrames: singleScreenList))

        // Title bar pushed above menu bar (only 4pt of top 28pt title bar inside visibleFrame) must be recovered.
        let unreachableTitleBar = NSRect(x: 500, y: primaryScreen.maxY - 400, width: 356, height: 424)
        #expect(!PasteStackController.isFrameVisible(unreachableTitleBar, onVisibleFrames: singleScreenList))

        // 2. Off-screen recovery respects shelfEdge (.bottom -> top-right, .top -> bottom-right) and minSize.
        let minSize = NSSize(width: 320, height: 320)
        let recoveredForBottomShelf = PasteStackController.resolvedFrameForDisplay(
            currentFrame: NSRect(x: 4000, y: 4000, width: 260, height: 400),
            hasBeenPositioned: true,
            visibleFrames: singleScreenList,
            preferredVisibleFrame: primaryScreen,
            shelfEdge: .bottom,
            minSize: minSize
        )
        #expect(recoveredForBottomShelf.width == 320)
        #expect(recoveredForBottomShelf.maxY <= primaryScreen.maxY)
        #expect(recoveredForBottomShelf.midY > primaryScreen.midY)
        #expect(PasteStackController.isFrameVisible(recoveredForBottomShelf, onVisibleFrames: singleScreenList))

        let recoveredForTopShelf = PasteStackController.resolvedFrameForDisplay(
            currentFrame: NSRect(x: 4000, y: 4000, width: 356, height: 400),
            hasBeenPositioned: true,
            visibleFrames: singleScreenList,
            preferredVisibleFrame: primaryScreen,
            shelfEdge: .top,
            minSize: minSize
        )
        #expect(recoveredForTopShelf.midY < primaryScreen.midY)
        #expect(PasteStackController.isFrameVisible(recoveredForTopShelf, onVisibleFrames: singleScreenList))

        // Valid visible positioned frame is preserved without shifting.
        let preserved = PasteStackController.resolvedFrameForDisplay(
            currentFrame: onPrimary,
            hasBeenPositioned: true,
            visibleFrames: singleScreenList,
            preferredVisibleFrame: primaryScreen,
            shelfEdge: .bottom,
            minSize: minSize
        )
        #expect(preserved == onPrimary)

        // 3. Frame autosave persists and restores custom panel frame across controller instances.
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        let pasteService = PasteService(pasteboard: NSPasteboard.withUniqueName())
        let testAutosaveName = "ClipJetTestPasteStack-\(UUID().uuidString)"
        defer { NSWindow.removeFrame(usingName: testAutosaveName) }

        let savedFrame: NSRect
        if let screenVisible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            savedFrame = NSRect(
                x: screenVisible.minX + 120,
                y: screenVisible.minY + 120,
                width: 388,
                height: 444
            )
        } else {
            savedFrame = NSRect(x: 120, y: 120, width: 388, height: 444)
        }

        let firstController = PasteStackController(
            store: store,
            pasteService: pasteService,
            frameAutosaveName: testAutosaveName
        )
        #expect(firstController.window.minSize == NSSize(width: 320, height: 320))
        firstController.window.setFrame(savedFrame, display: false)
        firstController.hide()

        let secondController = PasteStackController(
            store: store,
            pasteService: pasteService,
            frameAutosaveName: testAutosaveName
        )
        #expect(abs(secondController.panelFrame.origin.x - savedFrame.origin.x) <= 2)
        #expect(abs(secondController.panelFrame.origin.y - savedFrame.origin.y) <= 2)
        #expect(abs(secondController.panelFrame.width - savedFrame.width) <= 2)
        #expect(abs(secondController.panelFrame.height - savedFrame.height) <= 2)

        // 4. Single priority warning banner (capturePaused > accessibility > hidden) wraps cleanly at 320pt,
        // expands without self-locking at 500pt, and re-wraps cleanly at 320pt in both ZH and EN.
        let bannerController = PasteStackController(
            store: store,
            pasteService: pasteService,
            frameAutosaveName: nil
        )
        #expect(bannerController.window.minSize == NSSize(width: 320, height: 320))

        let banner = bannerController.warningBannerView
        let bannerLabel = try #require(descendants(of: NSTextField.self, in: banner).first)

        for lang in [AppLanguage.zhHans, AppLanguage.en] {
            L10n.setLanguage(lang)
            let pausedSettings = store.updateSettings {
                $0.language = lang
                $0.capturePaused = true
                $0.directPasteEnabled = true
            }
            bannerController.applySettings(pausedSettings)
            // Even when both conditions hold, the single warning slot prioritizes capturePaused (never stacks two banners).
            bannerController.refreshWarningBanner(accessibilityPasteFailure: true)
            #expect(bannerController.activeWarningBannerMode == .capturePaused)
            #expect(banner.isHidden == false)

            // Verify 320pt -> 500pt -> 320pt wrapping in capturePaused mode (with trailing Resume button).
            bannerController.window.setFrame(NSRect(x: 100, y: 100, width: 320, height: 320), display: false)
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            #expect(bannerLabel.maximumNumberOfLines == 0)
            #expect(bannerLabel.lineBreakMode == .byWordWrapping)
            #expect(bannerLabel.cell?.wraps == true)
            #expect(banner.frame.width <= 320)
            #expect(banner.fittingSize.width <= 320)
            #expect(bannerLabel.frame.height + 0.5 >= bannerLabel.intrinsicContentSize.height)
            let pausedWidthAt320 = bannerLabel.frame.width
            let pausedHeightAt320 = bannerLabel.frame.height
            #expect(pausedHeightAt320 >= 24)

            bannerController.window.setFrame(NSRect(x: 100, y: 100, width: 500, height: 320), display: false)
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            #expect(bannerLabel.frame.width >= pausedWidthAt320 + 140)
            #expect(bannerLabel.frame.height < pausedHeightAt320)

            bannerController.window.setFrame(NSRect(x: 100, y: 100, width: 320, height: 320), display: false)
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            #expect(banner.frame.width <= 320)
            #expect(bannerLabel.frame.height + 0.5 >= bannerLabel.intrinsicContentSize.height)
            #expect(bannerLabel.frame.height >= 24)

            // Resuming capture drops priority 1 and immediately transitions the SAME banner slot to Accessibility mode.
            bannerController.resumeCaptureFromBanner()
            #expect(bannerController.activeWarningBannerMode == .accessibilityRequired(afterPasteFailure: true))
            #expect(banner.isHidden == false)
            #expect(bannerLabel.isSelectable == false)
            #expect(banner.mouseDownCanMoveWindow == false)

            bannerController.window.setFrame(NSRect(x: 100, y: 100, width: 320, height: 320), display: false)
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            #expect(banner.frame.width <= 320)
            #expect(bannerLabel.frame.height + 0.5 >= bannerLabel.intrinsicContentSize.height)
            let accessWidthAt320 = bannerLabel.frame.width
            if lang == .en {
                #expect(bannerLabel.frame.height >= 24)
            }

            // Clicking over the text label area of the buttonless orange banner must hit StackBannerView and fire onAction.
            if let superview = banner.superview {
                let labelCenterInBanner = banner.convert(
                    NSPoint(x: bannerLabel.bounds.midX, y: bannerLabel.bounds.midY),
                    from: bannerLabel
                )
                let pointInSuperview = superview.convert(labelCenterInBanner, from: banner)
                #expect(banner.hitTest(pointInSuperview) === banner)

                let originalAction = banner.onAction
                var bannerClicks = 0
                banner.onAction = { bannerClicks += 1 }
                defer { banner.onAction = originalAction }

                let windowPoint = banner.convert(labelCenterInBanner, to: nil)
                if let upEvent = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: windowPoint,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: bannerController.window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1.0
                ) {
                    banner.mouseUp(with: upEvent)
                }
                #expect(bannerClicks == 1)
            }

            bannerController.window.setFrame(NSRect(x: 100, y: 100, width: 500, height: 320), display: false)
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            #expect(bannerLabel.frame.width >= accessWidthAt320 + 140)

            bannerController.window.setFrame(NSRect(x: 100, y: 100, width: 320, height: 320), display: false)
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            bannerController.window.contentView?.layoutSubtreeIfNeeded()
            #expect(banner.frame.width <= 320)
            #expect(bannerLabel.frame.height + 0.5 >= bannerLabel.intrinsicContentSize.height)

            // Clearing both warning conditions hides the banner slot completely.
            let clearedSettings = store.updateSettings { $0.directPasteEnabled = false }
            bannerController.applySettings(clearedSettings)
            bannerController.refreshWarningBanner(accessibilityPasteFailure: false)
            #expect(bannerController.activeWarningBannerMode == .hidden)
            #expect(banner.isHidden == true)
        }
    }

    // MARK: - Redesign A+B Package Verification

    @Test("A-Package: Content-aware mini-cards, empty-state drag passthrough, copy-only CTA sync, and Move to Top")
    @MainActor
    func aPackageMiniCardsEmptyStateAndCopyOnlyMode() async throws {
        ensureAppKitInitialized()
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }
        L10n.setLanguage(.zhHans)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings {
            $0.language = .zhHans
            $0.directPasteEnabled = true
            $0.stackLIFO = false
        }
        let thumbCache = ImageThumbCache(blobStore: store.blobStore, countLimit: 16)
        let pasteService = PasteService(pasteboard: NSPasteboard.withUniqueName())
        let stack = PasteStackController(
            store: store,
            pasteService: pasteService,
            frameAutosaveName: nil,
            thumbCache: thumbCache
        )
        stack.show()
        defer { stack.hide() }

        // 1. Actionable empty state passes empty-region hits through while keeping CTA button clickable.
        let empty = stack.emptyStateViewForTesting
        #expect(empty.isHidden == false)
        stack.window.contentView?.layoutSubtreeIfNeeded()
        if let superview = empty.superview {
            let cornerPoint = superview.convert(NSPoint(x: empty.bounds.minX + 4, y: empty.bounds.minY + 4), from: empty)
            #expect(empty.hitTest(cornerPoint) == nil)
            let cta = empty.startRecordingButtonForTesting
            let ctaCenterInEmpty = empty.convert(NSPoint(x: cta.bounds.midX, y: cta.bounds.midY), from: cta)
            let ctaCenterInSuper = superview.convert(ctaCenterInEmpty, from: empty)
            #expect(empty.hitTest(ctaCenterInSuper) === cta)
        }

        // 2. Direct-paste vs Copy-Only CTA captions and inline badge.
        #expect(stack.pasteNextButtonForTesting.captionText == "粘贴下一项")
        #expect(stack.pasteAllSplitViewForTesting.primaryButtonForTesting.title == "全部粘贴")
        #expect(stack.isCopyOnlyBadgeVisible == false)

        let copyOnly = store.updateSettings { $0.directPasteEnabled = false }
        stack.applySettings(copyOnly)
        #expect(stack.pasteNextButtonForTesting.captionText == "复制下一项")
        #expect(stack.pasteAllSplitViewForTesting.primaryButtonForTesting.title == "全部复制")
        #expect(stack.isCopyOnlyBadgeVisible == true)

        // 3. Populate all 6 content types and verify StackEntryCellView rendering + ImageThumbCache load.
        let file1 = dir.appendingPathComponent("release-notes.md")
        let file2 = dir.appendingPathComponent("changelog.md")
        let file3 = dir.appendingPathComponent("icon.png")
        try Data("a".utf8).write(to: file1)
        try Data("b".utf8).write(to: file2)
        try Data("c".utf8).write(to: file3)

        let codeItem = try store.capture(CapturedPayload(plainText: "func hello() -> Int { return 42 }", forcedType: .code), appendToStackIfEnabled: false)
        let imgItem = try store.capture(CapturedPayload(imageData: try makePNGData(), imageExtension: "png"), appendToStackIfEnabled: false)
        let colorItem = try store.capture(CapturedPayload(plainText: "#10B981"), appendToStackIfEnabled: false)
        let linkItem = try store.capture(CapturedPayload(plainText: "https://developer.apple.com/design/human-interface-guidelines"), appendToStackIfEnabled: false)
        let fileItem = try store.capture(CapturedPayload(filePaths: [file1.path, file2.path, file3.path]), appendToStackIfEnabled: false)
        let textItem = try store.capture(CapturedPayload(plainText: "Detailed body preview text for tooltip verification"), appendToStackIfEnabled: false)
        _ = try store.renameItem(itemID: textItem.id, title: "Custom Header Title")

        for item in [codeItem, imgItem, colorItem, linkItem, fileItem, textItem] {
            _ = try store.pushToStack(itemID: item.id)
        }
        stack.reloadData()
        stack.window.contentView?.layoutSubtreeIfNeeded()

        let codeCell = try #require(stack.renderedCellView(at: 0))
        #expect(codeCell.usesMonospacedSnippetFont == true)
        #expect(codeCell.showsMoveToTopButton == false) // Row 0 hides Move to Top
        #expect(codeCell.toolTip?.contains("双击直接粘贴 · Space 预览") == true)

        let imgCell = try #require(stack.renderedCellView(at: 1))
        #expect(imgCell.showsMoveToTopButton == true)
        await waitUntil { imgCell.hasLoadedThumbnailContents }
        #expect(imgCell.hasLoadedThumbnailContents == true)

        let colorCell = try #require(stack.renderedCellView(at: 2))
        #expect(colorCell.isColorSwatchVisible == true)
        #expect(colorCell.usesMonospacedSnippetFont == true)
        #expect(colorCell.snippetText == "#10B981")

        let linkCell = try #require(stack.renderedCellView(at: 3))
        #expect(linkCell.snippetText.contains("developer.apple.com"))

        let fileCell = try #require(stack.renderedCellView(at: 4))
        #expect(fileCell.snippetText == "release-notes.md")
        #expect(fileCell.fileCountBadgeText == "+2")

        let textCell = try #require(stack.renderedCellView(at: 5))
        #expect(textCell.snippetText == "Custom Header Title")
        #expect(textCell.toolTip?.contains("Detailed body preview text") == true)

        // 4. Move to Top promotes row 5 to row 0 in both FIFO and LIFO modes.
        let textEntryID = try #require(store.stackEntries().last?.id)
        #expect(stack.moveEntryToTop(entryID: textEntryID))
        #expect(store.stackEntries().first?.itemID == textItem.id)

        store.updateSettings { $0.stackLIFO = true }
        stack.reloadData()
        let codeEntryID = try #require(store.stackEntries().first(where: { $0.itemID == codeItem.id })?.id)
        #expect(stack.moveEntryToTop(entryID: codeEntryID))
        #expect(store.stackEntries().first?.itemID == codeItem.id)

        // 5. Raycast layout invariants: .plain table style, centered close dot in 40pt header,
        // RecordingIndicatorPillView AXPress support, and zero horizontal overflow at 320pt in ZH/EN.
        #expect(stack.tableViewForTesting.style == .plain)
        #expect(stack.tableViewForTesting.rowHeight == 46)

        #expect(store.settings().stackCaptureEnabled == false)
        #expect(stack.recordingPillViewForTesting.accessibilityPerformPress() == true)
        #expect(store.settings().stackCaptureEnabled == true)
        #expect(stack.recordingPillViewForTesting.accessibilityPerformPress() == true)
        #expect(store.settings().stackCaptureEnabled == false)

        for lang in [AppLanguage.zhHans, AppLanguage.en] {
            L10n.setLanguage(lang)
            let s = store.updateSettings {
                $0.language = lang
                $0.directPasteEnabled = true
            }
            stack.applySettings(s)
            stack.window.setFrame(NSRect(x: 100, y: 100, width: 320, height: 320), display: false)
            stack.window.contentView?.layoutSubtreeIfNeeded()

            let header = stack.headerContainerForTesting
            let closeBtn = stack.closeButtonForTesting
            let closeRectInHeader = header.convert(closeBtn.bounds, from: closeBtn)
            #expect(abs(header.bounds.height - 40) <= 0.5)
            #expect(abs(closeRectInHeader.midY - header.bounds.midY) <= 0.5)

            let footer = stack.footerContainerForTesting
            #expect(abs(footer.bounds.height - 40) <= 0.5)
            #expect(stack.window.frame.width <= 320.5)
            let pasteNextRect = footer.convert(stack.pasteNextButtonForTesting.bounds, from: stack.pasteNextButtonForTesting)
            let pasteAllRect = footer.convert(stack.pasteAllSplitViewForTesting.bounds, from: stack.pasteAllSplitViewForTesting)
            #expect(pasteNextRect.minX >= 0)
            #expect(pasteAllRect.maxX <= footer.bounds.width + 0.5)
            #expect(pasteNextRect.maxX <= pasteAllRect.minX)
        }
    }

    @Test("B-Package: Non-modal clear supports 5s Undo in FIFO/LIFO, invalidates on mutation/expiry, and Paste All honors separator")
    @MainActor
    func bPackageUndoClearAndPasteAllSeparators() async throws {
        ensureAppKitInitialized()
        let originalLang = L10n.currentLanguage
        defer { L10n.setLanguage(originalLang) }
        L10n.setLanguage(.zhHans)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try makeStore(in: dir)
        store.updateSettings {
            $0.language = .zhHans
            $0.directPasteEnabled = false
            $0.stackLIFO = false
        }
        let pasteboard = NSPasteboard.withUniqueName()
        let pasteService = PasteService(pasteboard: pasteboard)
        let stack = PasteStackController(store: store, pasteService: pasteService, frameAutosaveName: nil)
        stack.postPasteSettleDelayMs = 0

        var capturedActionHUD: (message: String, style: FloatingToastStyle, actionTitle: String?, duration: TimeInterval?, onAction: (() -> Void)?)?
        stack.onActionHUDNotification = { msg, style, actionTitle, duration, onAction in
            capturedActionHUD = (msg, style, actionTitle, duration, onAction)
        }

        let itemA = try store.capture(CapturedPayload(plainText: "alpha"), appendToStackIfEnabled: false)
        let itemB = try store.capture(CapturedPayload(plainText: "beta"), appendToStackIfEnabled: false)
        let itemC = try store.capture(CapturedPayload(plainText: "gamma"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: itemA.id)
        _ = try store.pushToStack(itemID: itemB.id)
        _ = try store.pushToStack(itemID: itemC.id)

        // 1. FIFO Clear + Undo restores exact order [A, B, C] and emits 5s Undo HUD.
        stack.clearStackWithUndo()
        #expect(store.stackEntries().isEmpty)
        #expect(stack.hasActiveClearUndo == true)
        #expect(capturedActionHUD?.actionTitle == "撤销")
        #expect(capturedActionHUD?.duration == 5.0)
        capturedActionHUD?.onAction?()
        #expect(store.stackEntries().map(\.itemID) == [itemA.id, itemB.id, itemC.id])
        #expect(stack.hasActiveClearUndo == false)

        // 2. LIFO Clear + Undo restores exact execution order [C, B, A].
        store.updateSettings { $0.stackLIFO = true }
        let lifoBefore = store.stackEntries().map(\.itemID)
        #expect(lifoBefore == [itemC.id, itemB.id, itemA.id])
        capturedActionHUD = nil
        stack.clearStackWithUndo()
        #expect(store.stackEntries().isEmpty)
        capturedActionHUD?.onAction?()
        #expect(store.stackEntries().map(\.itemID) == [itemC.id, itemB.id, itemA.id])

        // 3. Subsequent queue mutation invalidates Undo snapshot without overwriting new entries.
        capturedActionHUD = nil
        stack.clearStackWithUndo()
        #expect(stack.hasActiveClearUndo == true)
        let itemNew = try store.capture(CapturedPayload(plainText: "new-entry"), appendToStackIfEnabled: false)
        _ = try store.pushToStack(itemID: itemNew.id)
        stack.notifyExternalStoreChange()
        #expect(stack.hasActiveClearUndo == false)
        capturedActionHUD?.onAction?()
        #expect(store.stackEntries().map(\.itemID) == [itemNew.id])

        // 4. Undo safely skips items deleted permanently during the undo window.
        try store.clearStack()
        _ = try store.pushToStack(itemID: itemA.id)
        _ = try store.pushToStack(itemID: itemB.id)
        store.updateSettings { $0.stackLIFO = false }
        capturedActionHUD = nil
        stack.clearStackWithUndo()
        try store.deleteItems(ids: [itemA.id])
        capturedActionHUD?.onAction?()
        #expect(store.stackEntries().map(\.itemID) == [itemB.id])

        // 5. Undo snapshot expires after undoWindowDuration.
        stack.undoWindowDuration = 0.08
        _ = try store.pushToStack(itemID: itemC.id)
        stack.clearStackWithUndo()
        #expect(stack.hasActiveClearUndo == true)
        await waitUntil(timeout: 0.5) { !stack.hasActiveClearUndo }
        #expect(stack.hasActiveClearUndo == false)

        // 6. Paste All passes selected separator (.tab, .space, .comma) directly to pasteCombined.
        let sepCases: [(PasteAllSeparator, String)] = [
            (.newline, "beta\ngamma"),
            (.tab, "beta\tgamma"),
            (.space, "beta gamma"),
            (.comma, "beta, gamma")
        ]
        for (sep, expected) in sepCases {
            try store.clearStack()
            _ = try store.pushToStack(itemID: itemB.id)
            _ = try store.pushToStack(itemID: itemC.id)
            stack.setPasteAllSeparator(sep)
            stack.pasteAll(targetApp: nil)
            await waitUntil { store.stackEntries().isEmpty }
            #expect(pasteboard.string(forType: .string) == expected)
        }
    }

    // MARK: - Shelf Header Redesign: Centered Segmented Nav + Collapsible Ghost Filter Bar

    @Test("Shelf Header: Single-click switches type directly, Command+click multi-selects, filter bar toggles height cleanly, and segmented tabs stay centered")
    @MainActor
    func shelfHeaderCenteredNavAndCollapsibleFilterBar() async throws {
        ensureAppKitInitialized()

        // 1. Verify single-click switches directly while Command+click toggles multi-select.
        let step1 = ShelfPanelController.nextActiveTypes(clicking: .code, current: [], isMultiSelectModifierPressed: false)
        #expect(step1 == [.code])

        let step2 = ShelfPanelController.nextActiveTypes(clicking: .image, current: step1, isMultiSelectModifierPressed: false)
        #expect(step2 == [.image])

        // Re-clicking the sole active type returns to All (empty set).
        let step3 = ShelfPanelController.nextActiveTypes(clicking: .image, current: step2, isMultiSelectModifierPressed: false)
        #expect(step3.isEmpty)

        // Command+click adds/removes types independently.
        let multiAdd = ShelfPanelController.nextActiveTypes(clicking: .link, current: [.code], isMultiSelectModifierPressed: true)
        #expect(multiAdd == [.code, .link])

        let multiRemove = ShelfPanelController.nextActiveTypes(clicking: .code, current: multiAdd, isMultiSelectModifierPressed: true)
        #expect(multiRemove == [.link])

        // Clicking "All" (`nil`) always clears active types regardless of modifier key.
        let cleared = ShelfPanelController.nextActiveTypes(clicking: nil, current: [.code, .link], isMultiSelectModifierPressed: true)
        #expect(cleared.isEmpty)

        // 2. Verify collapsed default height, 33pt expansion delta, and horizontal centering of the segmented track.
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try makeStore(in: dir)
        store.updateSettings {
            $0.instantShowNoAnimation = true
            $0.directPasteEnabled = false
            $0.cardSize = .normal
        }
        _ = try store.createPinboard(name: "mofei", color: .red)
        _ = try store.createPinboard(name: "斗鱼", color: .orange)
        _ = try store.capture(CapturedPayload(plainText: "sample", sourceAppName: "ego lite"), appendToStackIfEnabled: false)

        let watcher = PasteboardWatcher { store.settings() }
        let pasteService = PasteService(watcher: watcher, pasteboard: NSPasteboard.withUniqueName())
        let thumbCache = ImageThumbCache(blobStore: store.blobStore, countLimit: 16)
        let shelf = ShelfPanelController(store: store, pasteService: pasteService, watcher: watcher, thumbCache: thumbCache)

        #expect(shelf.isFilterRowExpandedValue == false)
        shelf.show()
        defer { shelf.hide(immediate: true) }

        let collapsedHeight = shelf.panelFrame.height
        #expect(collapsedHeight == Theme.cardDimensions(for: .normal).panelHeight)

        // Expand filter bar and confirm exact +33pt growth (32pt row + 1pt divider).
        shelf.toggleFilterRow(animated: false)
        #expect(shelf.isFilterRowExpandedValue == true)
        #expect(shelf.panelFrame.height == collapsedHeight + 33)

        // Collapse filter bar and confirm exact return to collapsed height.
        shelf.toggleFilterRow(animated: false)
        #expect(shelf.isFilterRowExpandedValue == false)
        #expect(shelf.panelFrame.height == collapsedHeight)

        // On standard desktop screens (>= 1000pt), the segmented track cluster sits centered within ±40pt of topBar midpoint.
        let topBarW = shelf.topBarWidthForTesting
        let trackFrame = shelf.tabTrackFrameInTopBar
        if topBarW >= 1000 {
            let clusterMidX = trackFrame.minX + (trackFrame.width + 32) * 0.5
            #expect(abs(clusterMidX - topBarW * 0.5) <= 40)
        }
    }
}
