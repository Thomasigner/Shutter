import AppKit
import Carbon.HIToolbox
import Observation

/// System-wide shortcuts via Carbon `RegisterEventHotKey`.
///
/// This is still the supported API for global hotkeys: it fires while any other app (including a
/// fullscreen game) is frontmost, consumes the keystroke so the game doesn't also see it, and needs
/// no Accessibility/Input Monitoring permission. The one thing that blocks it is Secure Keyboard
/// Entry (password fields, some terminals), during which macOS delivers hotkeys to nobody.
@MainActor
@Observable
final class HotkeyManager {
    /// Registration problems per action, shown next to the shortcut in Settings.
    private(set) var failures: [HotkeyAction: String] = [:]

    @ObservationIgnored var onAction: ((HotkeyAction) -> Void)?
    @ObservationIgnored private var refs: [HotkeyAction: EventHotKeyRef] = [:]
    @ObservationIgnored private var handlerRef: EventHandlerRef?
    @ObservationIgnored private var current = HotkeyBindings(bindings: [:])
    @ObservationIgnored private var suspended = false

    nonisolated private static let signature: OSType = 0x5348_5452 // 'SHTR'

    init() {
        installHandler()
    }

    isolated deinit {
        unregisterAll()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    func apply(_ bindings: HotkeyBindings) {
        current = bindings
        guard !suspended else { return }
        registerAll()
    }

    /// Temporarily releases every hotkey, e.g. while the user records a new shortcut, so pressing
    /// an existing combo reaches the recorder instead of triggering the action.
    func setSuspended(_ value: Bool) {
        guard value != suspended else { return }
        suspended = value
        if value { unregisterAll() } else { registerAll() }
    }

    private func registerAll() {
        unregisterAll()
        var problems: [HotkeyAction: String] = [:]
        for action in HotkeyAction.allCases {
            guard let combo = current[action] else { continue }
            let order = HotkeyAction.allCases
            if let other = current.action(using: combo, except: action),
               order.firstIndex(of: other)! < order.firstIndex(of: action)! {
                problems[action] = "Also assigned to \(other.title)."
                continue
            }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(HotkeyAction.allCases.firstIndex(of: action)!))
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[action] = ref
            } else if status == OSStatus(eventHotKeyExistsErr) {
                problems[action] = "\(combo.displayString) is already used by another app."
            } else {
                problems[action] = "Couldn't register \(combo.displayString) (error \(status))."
            }
        }
        failures = problems
        Log.hotkeys.info("Registered \(self.refs.count) hotkeys, \(problems.count) failed")
        for (action, reason) in problems {
            Log.hotkeys.error("\(action.rawValue, privacy: .public): \(reason, privacy: .public)")
        }
    }

    private func unregisterAll() {
        for (_, ref) in refs {
            UnregisterEventHotKey(ref)
        }
        refs.removeAll()
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard err == noErr, id.signature == HotkeyManager.signature,
                  Int(id.id) < HotkeyAction.allCases.count
            else { return OSStatus(eventNotHandledErr) }
            let action = HotkeyAction.allCases[Int(id.id)]
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated {
                Log.hotkeys.info("Hotkey: \(action.rawValue, privacy: .public)")
                manager.onAction?(action)
            }
            return noErr
        }, 1, &spec, context, &handlerRef)
        if status != noErr {
            Log.hotkeys.fault("InstallEventHandler failed: \(status)")
        }
    }
}

/// Shortcuts macOS itself reserves (Spotlight, Mission Control, screenshots, input sources...).
enum SystemShortcuts {
    struct Entry: Hashable {
        let combo: KeyCombo
        let enabled: Bool
    }

    static func all() -> [Entry] {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr, let array = unmanaged?.takeRetainedValue() as? [[String: Any]] else {
            Log.hotkeys.error("CopySymbolicHotKeys failed")
            return []
        }
        return array.compactMap { dict in
            guard let code = (dict[kHISymbolicHotKeyCode as String] as? NSNumber)?.uint32Value,
                  let mods = (dict[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value
            else { return nil }
            let enabled = (dict[kHISymbolicHotKeyEnabled as String] as? NSNumber)?.boolValue ?? true
            return Entry(combo: KeyCombo(keyCode: code, modifiers: mods), enabled: enabled)
        }
    }

    static func conflicts(with combo: KeyCombo) -> Bool {
        all().contains { $0.enabled && $0.combo == combo }
    }
}
