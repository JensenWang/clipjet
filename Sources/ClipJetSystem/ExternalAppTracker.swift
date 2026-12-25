import AppKit
import Foundation

/// Tracks the most recently active non-ClipJet macOS application across the process lifecycle.
/// Shared by `StatusBarController`, `ShelfPanelController`, and `PasteStackController` so display
/// selection and direct-paste target resolution rely on a single `NSWorkspace` activation observer.
@MainActor
public final class ExternalAppTracker {
    /// Process identifier of the most recently active external application, if known.
    public private(set) var lastExternalAppPID: pid_t?

    /// System-boundary provider returning the current frontmost running application (overridable in tests).
    var frontmostApplicationProvider: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }

    private let ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
    private var lastExternalApp: NSRunningApplication?
    nonisolated(unsafe) private var appActivateObserver: NSObjectProtocol?

    /// Initializes the tracker, captures any currently frontmost external app, and starts observing app activations.
    public init() {
        recordFrontmostIfExternal()
        start()
    }

    deinit {
        if let observer = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    /// Registers the workspace activation observer if not already observing.
    public func start() {
        guard appActivateObserver == nil else { return }
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                guard let self, let activated else { return }
                self.recordIfExternal(activated)
            }
        }
    }

    /// Removes the workspace activation observer cleanly (safe to call multiple times or during shutdown).
    public func stop() {
        if let observer = appActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivateObserver = nil
        }
    }

    /// Samples the current frontmost application and records it when it is a live external process.
    public func recordFrontmostIfExternal() {
        if let front = frontmostApplicationProvider() {
            recordIfExternal(front)
        }
    }

    /// Resolves the best live external target application for direct pasting.
    /// Priority: live external `explicit` app -> current external frontmost app -> last observed live external app.
    /// - Parameter explicit: Optional caller-supplied target application.
    /// - Returns: A live non-ClipJet `NSRunningApplication`, or `nil` when none is available.
    public func resolveTargetApp(explicit: NSRunningApplication? = nil) -> NSRunningApplication? {
        if let explicit, isLiveExternal(explicit) {
            return explicit
        }
        if let front = frontmostApplicationProvider(), isLiveExternal(front) {
            lastExternalApp = front
            lastExternalAppPID = front.processIdentifier
            return front
        }
        if let cached = lastExternalApp, isLiveExternal(cached) {
            return cached
        }
        if let pid = lastExternalAppPID,
           pid != ownPID,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated {
            lastExternalApp = app
            return app
        }
        return nil
    }

    /// Records `app` as the last external application when it is live and not the current ClipJet process.
    /// - Parameter app: Candidate running application to inspect.
    func recordIfExternal(_ app: NSRunningApplication) {
        guard isLiveExternal(app) else { return }
        lastExternalApp = app
        lastExternalAppPID = app.processIdentifier
    }

    /// Returns `true` when `app` is still running and belongs to a process other than ClipJet.
    /// - Parameter app: Candidate running application.
    /// - Returns: `true` if `app` is an active external process.
    private func isLiveExternal(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && app.processIdentifier != ownPID
    }
}
