import SwiftUI
import Carbon
import ServiceManagement

/// Every user-facing setting. The window, the Dock menu, the hotkey, the shake,
/// and blinders:// URLs all change state through here, so they never disagree.
final class BlindersModel: ObservableObject {
    let overlay = OverlayController()
    let shake = ShakeWatcher()
    private let defaults = UserDefaults.standard

    @Published var isOn: Bool {
        didSet { overlay.setOn(isOn); defaults.set(isOn, forKey: "isOn") }
    }
    @Published var shakeEnabled: Bool {
        didSet { shake.isEnabled = shakeEnabled; defaults.set(shakeEnabled, forKey: "shakeEnabled") }
    }
    @Published var sensitivity: ShakeSensitivity {
        didSet { shake.sensitivity = sensitivity; defaults.set(sensitivity.rawValue, forKey: "shakeSensitivityPreset") }
    }
    @Published var strength: Strength {
        didSet {
            overlay.strength = strength
            defaults.set(strength.rawValue, forKey: "strength")
            if strength != .blackout { defaults.set(strength.rawValue, forKey: "lastBlurStrength") }
        }
    }
    @Published var grain: Grain {
        didSet { overlay.grain = grain; defaults.set(grain.rawValue, forKey: "grain") }
    }
    @Published var speed: MotionSpeed {
        didSet { overlay.speed = speed; defaults.set(speed.rawValue, forKey: "motionSpeed") }
    }
    @Published var openAtLogin: Bool {
        didSet {
            let service = SMAppService.mainApp
            guard openAtLogin != (service.status == .enabled) else { return }
            do {
                if openAtLogin { try service.register() } else { try service.unregister() }
            } catch {
                NSLog("Blinders: login item change failed: \(error.localizedDescription)")
                openAtLogin = service.status == .enabled
            }
        }
    }

    /// Bundle IDs of apps whose windows are never blurred, in the order added.
    @Published var alwaysVisible: [String] {
        didSet { overlay.alwaysVisible = Set(alwaysVisible); defaults.set(alwaysVisible, forKey: "alwaysVisible") }
    }

    func addAlwaysVisible(_ ids: [String]) {
        alwaysVisible += ids.filter { !alwaysVisible.contains($0) && $0 != Bundle.main.bundleIdentifier }
    }

    @Published var shortcuts: ShortcutSet {
        didSet { shortcuts.save(to: defaults); registerShortcuts() }
    }
    /// The action whose shortcut is being typed in the window, if any.
    @Published var recording: ShortcutAction? {
        didSet { recordingChanged() }
    }
    /// Shortcuts macOS wouldn't take.
    @Published private(set) var failedShortcuts: Set<ShortcutAction> = []

    var onShowWindow: (() -> Void)?
    private var keyMonitor: Any?
    private let live: Bool

    func perform(_ action: ShortcutAction) {
        switch action {
        case .toggle:
            isOn.toggle()
        case .blackout:
            if strength == .blackout {
                strength = Strength(rawValue: defaults.string(forKey: "lastBlurStrength") ?? "") ?? .medium
            } else {
                strength = .blackout
                isOn = true
            }
        case .nextBackground:
            let all = Strength.allCases
            strength = all[((all.firstIndex(of: strength) ?? 0) + 1) % all.count]
            isOn = true
        case .showWindow:
            onShowWindow?()
        }
    }

    func registerShortcuts() {
        guard live else { return }
        HotKeyCenter.shared.unregisterAll()
        // While a shortcut is being typed, keys go to the recorder, not to actions.
        guard recording == nil else { return }
        var failed = Set<ShortcutAction>()
        for (i, action) in ShortcutAction.allCases.enumerated() {
            guard let s = shortcuts[action] else { continue }
            let ok = HotKeyCenter.shared.register(id: UInt32(i + 1), s) { [weak self] in self?.perform(action) }
            if !ok { failed.insert(action) }
        }
        if failed != failedShortcuts { failedShortcuts = failed }
    }

    private func recordingChanged() {
        registerShortcuts()
        if recording != nil, keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                self?.record(e) ?? e
            }
        } else if recording == nil, let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }

    /// Esc cancels, Delete removes, anything with ⌘, ⌥, or ⌃ (or an F-key) is kept.
    private func record(_ e: NSEvent) -> NSEvent? {
        guard let action = recording else { return e }
        let plain = e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain && Int(e.keyCode) == kVK_Escape {
            recording = nil
        } else if plain && (Int(e.keyCode) == kVK_Delete || Int(e.keyCode) == kVK_ForwardDelete) {
            shortcuts.assign(nil, to: action)
            recording = nil
        } else if let s = Shortcut(event: e) {
            shortcuts.assign(s, to: action)
            recording = nil
        } else {
            NSSound.beep()
        }
        return nil
    }

    /// live: false builds the model for --render-window without touching the screen.
    init(live: Bool = true) {
        self.live = live
        defaults.register(defaults: [
            "shakeEnabled": true, "shakeSensitivityPreset": ShakeSensitivity.medium.rawValue, "isOn": false,
            "strength": Strength.medium.rawValue, "grain": Grain.subtle.rawValue,
            "motionSpeed": MotionSpeed.normal.rawValue,
        ])
        isOn = defaults.bool(forKey: "isOn") || CommandLine.arguments.contains("--on")
        shakeEnabled = defaults.bool(forKey: "shakeEnabled")
        sensitivity = ShakeSensitivity(rawValue: defaults.string(forKey: "shakeSensitivityPreset") ?? "") ?? .medium
        strength = Strength(rawValue: defaults.string(forKey: "strength") ?? "") ?? .medium
        grain = Grain(rawValue: defaults.string(forKey: "grain") ?? "") ?? .subtle
        speed = MotionSpeed(rawValue: defaults.string(forKey: "motionSpeed") ?? "") ?? .normal
        openAtLogin = SMAppService.mainApp.status == .enabled
        shortcuts = ShortcutSet.load(from: defaults)
        alwaysVisible = defaults.stringArray(forKey: "alwaysVisible") ?? []

        // didSet doesn't run during init, so push the starting values through by hand.
        guard live else { return }
        overlay.strength = strength
        overlay.grain = grain
        overlay.speed = speed
        overlay.alwaysVisible = Set(alwaysVisible)
        shake.sensitivity = sensitivity
        shake.isEnabled = shakeEnabled
        overlay.setOn(isOn)
        registerShortcuts()
        // Clicking away mid-recording shouldn't leave every shortcut switched off.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            if self?.recording != nil { self?.recording = nil }
        }
    }
}
