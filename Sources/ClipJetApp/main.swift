import AppKit
import ClipJetCore
import ClipJetUI
import Darwin
import Foundation

/// Acquires an exclusive non-blocking POSIX `flock` so only one ClipJet instance runs per user.
/// - Returns: Open lock file descriptor that must stay alive for the process lifetime, or `nil` if already locked.
private func acquireSingleInstanceLock() -> Int32? {
    let lockPath = "/tmp/clipjet-\(getuid()).lock"
    let fd = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    guard fd >= 0 else {
        fputs("ClipJet: unable to open lock file at \(lockPath).\n", stderr)
        return nil
    }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
        close(fd)
        return nil
    }
    return fd
}

/// Application delegate owning the ClipJet menu-bar controller and clean shutdown lifecycle.
@MainActor
private final class ClipJetAppDelegate: NSObject, NSApplicationDelegate {
    private let store: ClipJetStore
    private let statusBarController: StatusBarController
    private let lockFileDescriptor: Int32

    /// Creates the app delegate with an initialized store and active single-instance lock.
    init(store: ClipJetStore, lockFileDescriptor: Int32) {
        self.store = store
        self.statusBarController = StatusBarController(store: store)
        self.lockFileDescriptor = lockFileDescriptor
        super.init()
    }

    /// Launches the status bar controller once AppKit finishes bootstrapping.
    func applicationDidFinishLaunching(_ notification: Notification) {
        statusBarController.start()
    }

    /// Shuts down watchers/hotkeys, flushes queued database writes, and releases the instance lock.
    func applicationWillTerminate(_ notification: Notification) {
        statusBarController.shutdown()
        store.flushPendingWrites()
        flock(lockFileDescriptor, LOCK_UN)
        close(lockFileDescriptor)
    }
}

guard let lockFD = acquireSingleInstanceLock() else {
    // Notify the already-running instance to summon its clipboard shelf before exiting.
    DistributedNotificationCenter.default().postNotificationName(
        StatusBarController.relaunchNotificationName,
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
    // Allow a brief RunLoop slice so distnoted receives the IPC payload cleanly prior to process termination.
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
    fputs("ClipJet is already running; summoned active instance.\n", stderr)
    exit(0)
}

let app = NSApplication.shared
// Run as a menu-bar accessory app without a Dock icon or persistent app menu bar.
app.setActivationPolicy(.accessory)
// Install standard Edit/File responder-chain shortcuts (⌘A/⌘C/⌘V/⌘X/⌘Z/⌘W) for all text inputs and windows.
MainActor.assumeIsolated {
    StandardMainMenu.install(on: app)
}

let store: ClipJetStore
do {
    store = try ClipJetStore(storageDirectory: ClipJetStore.defaultStorageDirectory)
} catch {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = "Failed to Open ClipJet Storage"
    alert.informativeText = error.localizedDescription
    alert.addButton(withTitle: "Quit")
    alert.runModal()
    flock(lockFD, LOCK_UN)
    close(lockFD)
    exit(1)
}

private let delegate = MainActor.assumeIsolated {
    ClipJetAppDelegate(store: store, lockFileDescriptor: lockFD)
}
app.delegate = delegate
app.run()
