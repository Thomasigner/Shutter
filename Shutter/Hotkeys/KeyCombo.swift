import AppKit
import Carbon.HIToolbox

/// A key plus modifiers in Carbon terms (virtual key code, `cmdKey`/`optionKey`/... flags),
/// which is what `RegisterEventHotKey` and the system's symbolic hotkeys use.
struct KeyCombo: Codable, Hashable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let relevantModifiers = UInt32(cmdKey | optionKey | controlKey | shiftKey)

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.relevantModifiers
    }

    init(keyCode: Int, modifiers: Int) {
        self.init(keyCode: UInt32(keyCode), modifiers: UInt32(modifiers))
    }

    init(event: NSEvent) {
        var mods = 0
        let flags = event.modifierFlags
        if flags.contains(.command) { mods |= cmdKey }
        if flags.contains(.option) { mods |= optionKey }
        if flags.contains(.control) { mods |= controlKey }
        if flags.contains(.shift) { mods |= shiftKey }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(mods))
    }

    var hasCommand: Bool { modifiers & UInt32(cmdKey) != 0 }
    var hasOption: Bool { modifiers & UInt32(optionKey) != 0 }
    var hasControl: Bool { modifiers & UInt32(controlKey) != 0 }
    var hasShift: Bool { modifiers & UInt32(shiftKey) != 0 }

    var isFunctionKey: Bool { Self.functionKeys.keys.contains(Int(keyCode)) }

    /// Returns why this combo can't be used as a global shortcut, if it can't.
    var validationError: String? {
        if Self.modifierKeyCodes.contains(Int(keyCode)) { return "Press a key along with the modifiers." }
        if !hasCommand && !hasOption && !hasControl && !isFunctionKey {
            return "Shortcuts need ⌘, ⌥ or ⌃ (function keys can be used alone)."
        }
        if modifiers == UInt32(cmdKey), ["Q", "W", "H", "M", "Tab", "`"].contains(keyName) {
            return "\(displayString) is reserved by macOS."
        }
        return nil
    }

    var modifierSymbols: String {
        var s = ""
        if hasControl { s += "⌃" }
        if hasOption { s += "⌥" }
        if hasShift { s += "⇧" }
        if hasCommand { s += "⌘" }
        return s
    }

    var displayString: String { modifierSymbols + keyName }

    var keyName: String {
        let code = Int(keyCode)
        if let name = Self.functionKeys[code] ?? Self.specialKeys[code] { return name }
        return Self.layoutCharacter(for: UInt16(keyCode))?.uppercased() ?? "Key \(code)"
    }

    private static let modifierKeyCodes: Set<Int> = [
        kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
        kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function,
    ]

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static let specialKeys: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "Tab", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "⎋",
        kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_ANSI_KeypadEnter: "⌤", kVK_ANSI_KeypadClear: "⌧",
        kVK_ANSI_Keypad0: "Num 0", kVK_ANSI_Keypad1: "Num 1", kVK_ANSI_Keypad2: "Num 2",
        kVK_ANSI_Keypad3: "Num 3", kVK_ANSI_Keypad4: "Num 4", kVK_ANSI_Keypad5: "Num 5",
        kVK_ANSI_Keypad6: "Num 6", kVK_ANSI_Keypad7: "Num 7", kVK_ANSI_Keypad8: "Num 8",
        kVK_ANSI_Keypad9: "Num 9",
    ]

    /// The character the key produces in the current keyboard layout, so ⌃⌥Z shows correctly on AZERTY.
    private static func layoutCharacter(for keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            let s = String(utf16CodeUnits: chars, count: length)
            return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s
        }
    }
}

enum HotkeyAction: String, Codable, CaseIterable, Identifiable, Sendable, CodingKeyRepresentable {
    case saveReplay
    case toggleRecording
    case openShutter
    case openLibrary
    case addMarker

    var id: String { rawValue }

    var title: String {
        switch self {
        case .saveReplay: "Save Instant Replay"
        case .toggleRecording: "Start or Stop Replay Buffer"
        case .openShutter: "Open Shutter"
        case .openLibrary: "Open Clip Library"
        case .addMarker: "Add Marker"
        }
    }

    var detail: String {
        switch self {
        case .saveReplay: "Saves the last few seconds as set in Recording."
        case .toggleRecording: "Pauses or resumes background buffering."
        case .openShutter: "Brings up Shutter's main window."
        case .openLibrary: "Opens the window straight to your clips."
        case .addMarker: "Bookmarks this moment; it shows up on the clip's timeline."
        }
    }

    var symbol: String {
        switch self {
        case .saveReplay: "arrow.counterclockwise.circle"
        case .toggleRecording: "record.circle"
        case .openShutter: "macwindow"
        case .openLibrary: "square.grid.2x2"
        case .addMarker: "bookmark"
        }
    }
}

struct HotkeyBindings: Codable, Equatable, Sendable {
    var bindings: [HotkeyAction: KeyCombo]
    /// Actions the user deliberately left without a shortcut. Tracked explicitly so that actions
    /// added in later versions get their default instead of looking "cleared".
    var cleared: Set<HotkeyAction> = []

    static let defaults = HotkeyBindings(bindings: [
        .saveReplay: KeyCombo(keyCode: kVK_ANSI_S, modifiers: controlKey | optionKey),
        .toggleRecording: KeyCombo(keyCode: kVK_ANSI_R, modifiers: controlKey | optionKey),
        .openShutter: KeyCombo(keyCode: kVK_ANSI_O, modifiers: controlKey | optionKey),
        .openLibrary: KeyCombo(keyCode: kVK_ANSI_L, modifiers: controlKey | optionKey),
        .addMarker: KeyCombo(keyCode: kVK_ANSI_M, modifiers: controlKey | optionKey),
    ])

    /// Actions that existed in 1.0, when a missing binding meant the user cleared it.
    private static let firstVersionActions: [HotkeyAction] = [.saveReplay, .toggleRecording, .openShutter, .openLibrary]

    init(bindings: [HotkeyAction: KeyCombo], cleared: Set<HotkeyAction> = []) {
        self.bindings = bindings
        self.cleared = cleared
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bindings = try c.decode([HotkeyAction: KeyCombo].self, forKey: .bindings)
        if let stored = try c.decodeIfPresent(Set<HotkeyAction>.self, forKey: .cleared) {
            cleared = stored
        } else {
            cleared = Set(Self.firstVersionActions.filter { bindings[$0] == nil })
        }
        // Give actions this saved data has never seen their default shortcut.
        for action in HotkeyAction.allCases where bindings[action] == nil && !cleared.contains(action) {
            if let combo = Self.defaults.bindings[action], self.action(using: combo) == nil {
                bindings[action] = combo
            }
        }
    }

    subscript(action: HotkeyAction) -> KeyCombo? {
        get { bindings[action] }
        set {
            bindings[action] = newValue
            if newValue == nil { cleared.insert(action) } else { cleared.remove(action) }
        }
    }

    /// Another action already using `combo`, if any.
    func action(using combo: KeyCombo, except action: HotkeyAction? = nil) -> HotkeyAction? {
        bindings.first { $0.key != action && $0.value == combo }?.key
    }
}
