import AppKit
import Carbon

/// A key plus modifiers, in Carbon's terms (what RegisterEventHotKey takes).
struct Shortcut: Equatable {
    let keyCode: UInt32
    let modifiers: UInt32   // cmdKey | shiftKey | optionKey | controlKey

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// From a key press, or nil when it can't be a global shortcut: it needs ⌘, ⌥,
    /// or ⌃ (Shift alone would take over capital letters everywhere), except F-keys.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        let code = UInt32(event.keyCode)
        guard m & UInt32(cmdKey | optionKey | controlKey) != 0 || KeyNames.isFunctionKey(code) else { return nil }
        self.init(keyCode: code, modifiers: m)
    }

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + KeyNames.name(keyCode)
    }
}

enum ShortcutAction: String, CaseIterable {
    case toggle, blackout, nextBackground, showWindow

    var title: String {
        switch self {
        case .toggle: "Turn on or off"
        case .blackout: "Blackout on or off"
        case .nextBackground: "Next background"
        case .showWindow: "Open Blinders"
        }
    }

    var defaultShortcut: Shortcut? {
        switch self {
        case .toggle: Shortcut(keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(controlKey | optionKey))
        case .blackout: Shortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey))
        case .nextBackground, .showWindow: nil
        }
    }
}

/// Which shortcut each action has. A key combo belongs to one action at most.
struct ShortcutSet: Equatable {
    private(set) var map: [ShortcutAction: Shortcut] = [:]

    static var defaults: ShortcutSet {
        var set = ShortcutSet()
        for a in ShortcutAction.allCases { set.map[a] = a.defaultShortcut }
        return set
    }

    subscript(action: ShortcutAction) -> Shortcut? { map[action] }

    /// A combo another action already has moves to this one. Returns that other action.
    @discardableResult
    mutating func assign(_ shortcut: Shortcut?, to action: ShortcutAction) -> ShortcutAction? {
        var takenFrom: ShortcutAction?
        if let shortcut, let other = map.first(where: { $0.key != action && $0.value == shortcut })?.key {
            map[other] = nil
            takenFrom = other
        }
        map[action] = shortcut
        return takenFrom
    }

    private static func key(_ a: ShortcutAction) -> String { "shortcut.\(a.rawValue)" }

    func save(to d: UserDefaults) {
        for a in ShortcutAction.allCases {
            if let s = map[a] { d.set([Int(s.keyCode), Int(s.modifiers)], forKey: Self.key(a)) }
            else { d.set("none", forKey: Self.key(a)) }   // removed on purpose, not "use the default"
        }
    }

    static func load(from d: UserDefaults) -> ShortcutSet {
        var set = ShortcutSet.defaults
        for a in ShortcutAction.allCases {
            if let pair = d.array(forKey: key(a)) as? [Int], pair.count == 2 {
                set.map[a] = Shortcut(keyCode: UInt32(pair[0]), modifiers: UInt32(pair[1]))
            } else if d.string(forKey: key(a)) == "none" {
                set.map[a] = nil
            }
        }
        return set
    }
}

enum KeyNames {
    private static let special: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20",
    ]

    static func isFunctionKey(_ code: UInt32) -> Bool { special[Int(code)]?.hasPrefix("F") == true }

    /// The key's label on the current keyboard layout, so ⌃⌥B reads right on any layout.
    static func name(_ code: UInt32) -> String {
        if let s = special[Int(code)] { return s }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(code)" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "Key \(code)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}

/// System-wide hotkeys through Carbon. Needs no Accessibility permission.
final class HotKeyCenter {
    static let shared = HotKeyCenter()
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { HotKeyCenter.shared.actions[id]?() }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    /// False when macOS won't take the combo (reserved, or held exclusively by another app).
    @discardableResult
    func register(id: UInt32, _ shortcut: Shortcut, action: @escaping () -> Void) -> Bool {
        unregister(id: id)
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x424C_4E44), id: id)   // "BLND"
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        actions[id] = action
        return true
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }

    func unregisterAll() { Array(refs.keys).forEach(unregister) }
}
