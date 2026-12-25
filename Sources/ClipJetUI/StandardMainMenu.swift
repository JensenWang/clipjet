import AppKit

/// Builds and installs a minimal hidden Cocoa `NSApp.mainMenu` for ClipJet's `.accessory`
/// menu-bar app so standard responder-chain editing (`⌘A`/`⌘C`/`⌘V`/`⌘X`/`⌘Z`/`⌘⇧Z`) and
/// window-closing (`⌘W`) shortcuts work across the search bar, inline popovers, Quick Look,
/// and Settings without showing a Dock icon or persistent menu bar.
public enum StandardMainMenu {
    /// Installs ClipJet's standard Edit and File menus onto `application.mainMenu`.
    /// - Parameter application: Target `NSApplication` instance (defaults to `NSApplication.shared` when `nil`).
    @MainActor
    public static func install(on application: NSApplication? = nil) {
        (application ?? NSApplication.shared).mainMenu = makeMenu()
    }

    /// Creates a fresh `NSMenu` containing standard App, File (`⌘W`), and Edit (`⌘Z`/`⌘⇧Z`/`⌘X`/`⌘C`/`⌘V`/`⌘A`) items.
    /// - Returns: Configured `NSMenu` ready to assign to `NSApplication.mainMenu`.
    @MainActor
    public static func makeMenu() -> NSMenu {
        let mainMenu = NSMenu(title: "MainMenu")

        // AppKit requires slot 0 to be the application menu container.
        let appItem = NSMenuItem()
        let appSubmenu = NSMenu(title: "ClipJet")
        appItem.submenu = appSubmenu
        mainMenu.addItem(appItem)

        // File menu enables standard ⌘W closing on closable windows (Settings, Quick Look, Paste Stack).
        let fileItem = NSMenuItem()
        let fileSubmenu = NSMenu(title: "File")
        let closeItem = NSMenuItem(
            title: "Close Window",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        closeItem.keyEquivalentModifierMask = [.command]
        fileSubmenu.addItem(closeItem)
        fileItem.submenu = fileSubmenu
        mainMenu.addItem(fileItem)

        // Edit menu wires standard responder-chain actions used by NSSearchField, NSTextField, and NSTextView.
        let editItem = NSMenuItem()
        let editSubmenu = NSMenu(title: "Edit")

        let undoItem = NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        undoItem.keyEquivalentModifierMask = [.command]
        editSubmenu.addItem(undoItem)

        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editSubmenu.addItem(redoItem)

        editSubmenu.addItem(.separator())

        let cutItem = NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        cutItem.keyEquivalentModifierMask = [.command]
        editSubmenu.addItem(cutItem)

        let copyItem = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        copyItem.keyEquivalentModifierMask = [.command]
        editSubmenu.addItem(copyItem)

        let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        pasteItem.keyEquivalentModifierMask = [.command]
        editSubmenu.addItem(pasteItem)

        let deleteItem = NSMenuItem(title: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editSubmenu.addItem(deleteItem)

        editSubmenu.addItem(.separator())

        let selectAllItem = NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        selectAllItem.keyEquivalentModifierMask = [.command]
        editSubmenu.addItem(selectAllItem)

        editItem.submenu = editSubmenu
        mainMenu.addItem(editItem)

        return mainMenu
    }

    /// Forwards standard Command editing (`⌘A/⌘C/⌘V/⌘X/⌘Z/⌘⇧Z`) and close (`⌘W`) shortcuts to `NSApp.mainMenu`
    /// when a non-activating panel or popover holds key focus while `NSApp.isActive == false`.
    /// - Parameters:
    ///   - event: Key-down `NSEvent` carrying `.command`.
    ///   - application: Target `NSApplication` instance (defaults to `NSApplication.shared` when `nil`).
    /// - Returns: `true` if `mainMenu` handled the key equivalent; otherwise `false`.
    @MainActor
    public static func forwardKeyEquivalentIfInactive(
        _ event: NSEvent,
        in application: NSApplication? = nil
    ) -> Bool {
        let app = application ?? NSApplication.shared
        guard !app.isActive,
              event.type == .keyDown,
              let mainMenu = app.mainMenu else {
            return false
        }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        let isEditShortcut = (mods == .command && ["a", "c", "v", "x", "z"].contains(key))
            || (mods == [.command, .shift] && key == "z")
        let isCloseShortcut = (mods == .command && key == "w")

        guard isEditShortcut || isCloseShortcut else { return false }
        if isEditShortcut, !(app.keyWindow?.firstResponder is NSText) {
            return false
        }
        return mainMenu.performKeyEquivalent(with: event)
    }
}
