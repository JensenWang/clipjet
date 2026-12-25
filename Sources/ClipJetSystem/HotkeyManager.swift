import AppKit
import Carbon
import ClipJetCore
import Foundation

/// Identifies a global hotkey action managed by `HotkeyManager`.
public enum HotkeyAction: UInt32, CaseIterable, Sendable {
    case toggleShelf = 1
    case toggleStack = 2
    case pasteNextStack = 3
}

/// Registers system-wide keyboard shortcuts using Carbon's event handler APIs.
/// Requires neither polling nor Accessibility permission.
public final class HotkeyManager {
    /// Four-character signature `"CJET"` used to namespace ClipJet's Carbon hotkey IDs.
    private static let signature: OSType = 0x434A_4554
    private static let registryLock = NSLock()
    private static var nextToken: UInt = 1
    private static var registry: [UInt: WeakManagerBox] = [:]

    private static let modifierOnlyKeyCodes: Set<UInt16> = [
        54, 55, // Right/Left Command
        56, 60, // Left/Right Shift
        57,     // Caps Lock
        58, 61, // Left/Right Option
        59, 62, // Left/Right Control
        63      // Function (fn)
    ]

    private static let keyCodeLabels: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[",
        34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";",
        42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
        50: "`", 51: "Delete", 53: "Esc",
        64: "F17", 76: "Enter", 79: "F18", 80: "F19", 90: "F20",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
        103: "F11", 105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12",
        113: "F15", 115: "Home", 116: "PgUp", 117: "FwdDel", 118: "F4", 119: "End",
        120: "F2", 121: "PgDn", 122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    /// Weak indirection keeps Carbon's C callback safe without retaining `HotkeyManager`.
    private final class WeakManagerBox {
        weak var manager: HotkeyManager?

        init(_ manager: HotkeyManager) {
            self.manager = manager
        }
    }

    /// Invoked on the main thread when a registered global hotkey is pressed.
    public var onTrigger: ((HotkeyAction) -> Void)?

    /// Optional system-boundary override replacing Carbon `RegisterEventHotKey` in unit tests.
    var registerOverride: ((HotkeyChord, HotkeyAction) -> Bool)?

    private let registryToken: UInt
    private var eventHandler: EventHandlerRef?
    private var hotKeyRefs: [HotkeyAction: EventHotKeyRef] = [:]

    /// Installs the application Carbon hotkey event handler without retaining `self`.
    public init() {
        let token = Self.nextRegistryToken()
        self.registryToken = token

        Self.registryLock.lock()
        Self.registry[token] = WeakManagerBox(self)
        Self.registryLock.unlock()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.hotKeyEventCallback,
            1,
            &eventSpec,
            UnsafeMutableRawPointer(bitPattern: token),
            &handlerRef
        )
        if status == noErr {
            self.eventHandler = handlerRef
        }
    }

    deinit {
        unregisterAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
        Self.registryLock.lock()
        Self.registry.removeValue(forKey: registryToken)
        Self.registryLock.unlock()
    }

    /// Registers all three hotkeys from `settings` and reports per-action registration success.
    /// - Parameter settings: Settings snapshot providing the target chords.
    /// - Returns: Dictionary mapping each `HotkeyAction` to whether registration succeeded.
    public func registerAll(settings: AppSettings) -> [HotkeyAction: Bool] {
        [
            .toggleShelf: register(settings.shelfHotkey, for: .toggleShelf),
            .toggleStack: register(settings.stackHotkey, for: .toggleStack),
            .pasteNextStack: register(settings.stackPasteNextHotkey, for: .pasteNextStack)
        ]
    }

    /// Registers or replaces the global hotkey bound to `action`.
    /// - Parameters:
    ///   - chord: Key code and Carbon modifier bitmask to register.
    ///   - action: Target hotkey action identifier.
    /// - Returns: `true` if Carbon accepted the registration.
    public func register(_ chord: HotkeyChord, for action: HotkeyAction) -> Bool {
        if let existing = hotKeyRefs.removeValue(forKey: action) {
            UnregisterEventHotKey(existing)
        }
        if let registerOverride {
            return registerOverride(chord, action)
        }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            chord.keyCode,
            chord.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            return false
        }
        hotKeyRefs[action] = ref
        return true
    }

    /// Unregisters every active Carbon hotkey managed by this instance.
    public func unregisterAll() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    /// Converts AppKit modifier flags into the corresponding Carbon modifier bitmask.
    /// - Parameter flags: Event modifier flags captured from `NSEvent`.
    /// - Returns: Combined Carbon modifier mask (`cmdKey`, `shiftKey`, `optionKey`, `controlKey`).
    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    /// Builds a `HotkeyChord` with a readable macOS symbol string from a key event's code and modifiers.
    /// - Parameters:
    ///   - keyCode: macOS virtual key code.
    ///   - modifiers: Modifier flags pressed with the key.
    /// - Returns: A `HotkeyChord`, or `nil` when no modifier is held or only a modifier key was pressed.
    public static func formatChord(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> HotkeyChord? {
        let carbonMods = carbonModifiers(from: modifiers)
        guard carbonMods != 0, !modifierOnlyKeyCodes.contains(keyCode) else {
            return nil
        }

        var display = ""
        if modifiers.contains(.command) { display.append("⌘") }
        if modifiers.contains(.option) { display.append("⌥") }
        if modifiers.contains(.shift) { display.append("⇧") }
        if modifiers.contains(.control) { display.append("⌃") }

        let keyLabel = keyCodeLabels[keyCode] ?? "Key(\(keyCode))"
        display.append(keyLabel)
        return HotkeyChord(keyCode: UInt32(keyCode), carbonModifiers: carbonMods, displayString: display)
    }

    private static func nextRegistryToken() -> UInt {
        registryLock.lock()
        defer { registryLock.unlock() }
        let token = nextToken
        nextToken &+= 1
        if nextToken == 0 { nextToken = 1 }
        return token
    }

    /// C-compatible Carbon handler bridging hotkey presses back to the main queue.
    private static let hotKeyEventCallback: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else {
            return OSStatus(eventNotHandledErr)
        }

        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr,
              hotKeyID.signature == HotkeyManager.signature,
              let action = HotkeyAction(rawValue: hotKeyID.id) else {
            return OSStatus(eventNotHandledErr)
        }

        let token = UInt(bitPattern: userData)
        HotkeyManager.registryLock.lock()
        let manager = HotkeyManager.registry[token]?.manager
        HotkeyManager.registryLock.unlock()

        guard let manager else {
            return OSStatus(eventNotHandledErr)
        }

        DispatchQueue.main.async { [weak manager] in
            manager?.onTrigger?(action)
        }
        return noErr
    }
}
