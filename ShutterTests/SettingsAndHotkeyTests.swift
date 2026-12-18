import Carbon.HIToolbox
import Foundation
import Testing
@testable import Shutter

@MainActor
@Suite("Settings")
struct SettingsTests {
    @Test func settingsPersist() {
        let suite = "ShutterTests.\(UUID().uuidString)"
        let a = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        a.recording.bufferSeconds = 300
        a.recording.resolution = .p1440
        a.recording.source = .application(bundleID: "com.example.game", name: "Game")
        a.app.cleanup.enabled = true
        let b = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        #expect(b.recording.bufferSeconds == 300)
        #expect(b.recording.resolution == .p1440)
        #expect(b.recording.source == .application(bundleID: "com.example.game", name: "Game"))
        #expect(b.app.cleanup.enabled)
    }

    @Test func defaultsMatchTheSpec() {
        let s = RecordingSettings()
        #expect(s.clipSeconds == 120)
        #expect(s.bufferSeconds == 120)
        #expect(RecordingSettings.bufferRange.upperBound == 600)
        #expect(RecordingSettings.clipPresets == [30, 60, 90, 120])
    }

    @Test func clipLengthNeverExceedsBuffer() {
        var s = RecordingSettings()
        s.clipSeconds = 120
        s.bufferSeconds = 60
        #expect(s.effectiveClipSeconds == 60)
    }

    @Test func onlyCaptureSettingsRequireRestart() {
        let base = RecordingSettings()
        var gain = base; gain.microphoneGain = 0.3
        var clip = base; clip.clipSeconds = 30
        var buffer = base; buffer.bufferSeconds = 600
        var fps = base; fps.frameRate = .fps30
        var source = base; source.source = .display(id: 2)
        #expect(!gain.requiresRestart(comparedTo: base))
        #expect(!clip.requiresRestart(comparedTo: base))
        #expect(!buffer.requiresRestart(comparedTo: base))
        #expect(fps.requiresRestart(comparedTo: base))
        #expect(source.requiresRestart(comparedTo: base))
    }

    @Test func outputSizeKeepsAspectAndNeverUpscales() {
        #expect(StreamGeometry.outputSize(for: CGSize(width: 2880, height: 1800), shortSide: 1080) == (1728, 1080))
        #expect(StreamGeometry.outputSize(for: CGSize(width: 3840, height: 2160), shortSide: 1440) == (2560, 1440))
        #expect(StreamGeometry.outputSize(for: CGSize(width: 1280, height: 720), shortSide: 1080) == (1280, 720))
        let odd = StreamGeometry.outputSize(for: CGSize(width: 1001, height: 777), shortSide: 1080)
        #expect(odd.width % 2 == 0 && odd.height % 2 == 0)
    }
}

@MainActor
@Suite("Global shortcuts")
struct HotkeyTests {
    @Test func validationRules() {
        #expect(KeyCombo(keyCode: kVK_ANSI_S, modifiers: 0).validationError != nil, "a bare letter is not allowed")
        #expect(KeyCombo(keyCode: kVK_F8, modifiers: 0).validationError == nil, "function keys may be used alone")
        #expect(KeyCombo(keyCode: kVK_ANSI_Q, modifiers: cmdKey).validationError != nil, "⌘Q is reserved")
        #expect(KeyCombo(keyCode: kVK_ANSI_S, modifiers: controlKey | optionKey).validationError == nil)
        #expect(KeyCombo(keyCode: kVK_Shift, modifiers: controlKey).validationError != nil)
    }

    @Test func displayString() {
        #expect(KeyCombo(keyCode: kVK_F8, modifiers: controlKey | shiftKey).displayString == "⌃⇧F8")
        #expect(KeyCombo(keyCode: kVK_Space, modifiers: cmdKey | optionKey).displayString == "⌥⌘Space")
    }

    @Test func conflictsWithinShutterAreFound() {
        var b = HotkeyBindings.defaults
        let combo = b[.saveReplay]!
        #expect(b.action(using: combo, except: .openLibrary) == .saveReplay)
        #expect(b.action(using: combo, except: .saveReplay) == nil)
        b[.openLibrary] = combo
        #expect(b.action(using: combo, except: .saveReplay) == .openLibrary)
    }

    @Test func bindingsPersist() {
        let suite = "ShutterTests.\(UUID().uuidString)"
        let a = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        a.hotkeys[.saveReplay] = KeyCombo(keyCode: kVK_F9, modifiers: 0)
        a.hotkeys[.openShutter] = nil
        let b = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        #expect(b.hotkeys[.saveReplay] == KeyCombo(keyCode: kVK_F9, modifiers: 0))
        #expect(b.hotkeys[.openShutter] == nil)
        #expect(b.hotkeys[.openLibrary] == HotkeyBindings.defaults[.openLibrary])
    }

    @Test func registersAndReportsDuplicateBindings() {
        let manager = HotkeyManager()
        let combo = KeyCombo(keyCode: kVK_F19, modifiers: controlKey | optionKey | shiftKey | cmdKey)
        manager.apply(HotkeyBindings(bindings: [.saveReplay: combo, .openLibrary: combo]))
        #expect(manager.failures[.saveReplay] == nil)
        #expect(manager.failures[.openLibrary] != nil, "the second action using the same combo is flagged")
        manager.apply(HotkeyBindings(bindings: [:]))
        #expect(manager.failures.isEmpty)
    }

    @Test func suspendingReleasesAndRestoresHotkeys() {
        let combo = KeyCombo(keyCode: kVK_F18, modifiers: controlKey | optionKey | shiftKey | cmdKey)
        let manager = HotkeyManager()
        manager.apply(HotkeyBindings(bindings: [.saveReplay: combo]))
        manager.setSuspended(true)
        // While suspended the combo is free, so registering it elsewhere succeeds.
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: 0x54455354, id: 1),
                                         GetApplicationEventTarget(), 0, &ref)
        #expect(status == noErr)
        if let ref { UnregisterEventHotKey(ref) }
        manager.setSuspended(false)
        #expect(manager.failures.isEmpty)
    }

    @Test func systemShortcutsCanBeRead() {
        let all = SystemShortcuts.all()
        #expect(!all.isEmpty, "macOS always defines some symbolic hotkeys")
    }

    @Test func hotkeyEventReachesHandler() async throws {
        // Posts a real key event through the window server. This needs the test runner to be
        // allowed to post events; when it isn't, the event never arrives and the test is skipped.
        let manager = HotkeyManager()
        let combo = KeyCombo(keyCode: kVK_F17, modifiers: controlKey | optionKey | shiftKey)
        var fired: [HotkeyAction] = []
        manager.onAction = { fired.append($0) }
        manager.apply(HotkeyBindings(bindings: [.saveReplay: combo]))
        guard manager.failures.isEmpty else { return }

        let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]
        let src = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_F17), keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_F17), keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        for _ in 0..<20 where fired.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        withKnownIssue("Posting HID events needs Accessibility permission for the test runner", isIntermittent: true) {
            #expect(fired == [.saveReplay])
        }
    }
}

@MainActor
@Suite("Settings migration")
struct SettingsMigrationTests {
    @Test func olderSettingsMissingFieldsKeepUserValues() throws {
        let suite = "ShutterTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        // As written by a version that predates `showsCursor` and `startOnLaunch`.
        let old: [String: Any] = ["bufferSeconds": 300, "clipSeconds": 60, "frameRate": 30, "resolution": 1440,
                                  "codec": "hevc", "quality": "high", "source": ["display": ["id": 1]],
                                  "captureSystemAudio": false, "captureMicrophone": false, "microphoneGain": 1.0]
        defaults.set(try JSONSerialization.data(withJSONObject: old), forKey: "settings.recording")
        let s = SettingsStore(defaults: defaults)
        #expect(s.recording.bufferSeconds == 300)
        #expect(s.recording.codec == .hevc)
        #expect(s.recording.source == .display(id: 1))
        #expect(s.recording.showsCursor == true)
    }

    @Test func clearedShortcutStaysCleared() {
        let suite = "ShutterTests.\(UUID().uuidString)"
        let a = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        a.hotkeys[.openLibrary] = nil
        #expect(SettingsStore(defaults: UserDefaults(suiteName: suite)!).hotkeys[.openLibrary] == nil)
    }
}
