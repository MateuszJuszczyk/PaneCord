import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import PaneCordKit

private actor GateVoiceService: VoiceClientService {
    var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle", muted: false, deafened: false)
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel; state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func replaceVoiceLeg() { state.generation += 1 }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws { state.muted = muted; state.deafened = deafened }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
}

@MainActor private final class GatedAudio: VoiceAudioDevice {
    var deviceError: String?
    private(set) var gates: [PushToTalkGate] = []
    var lastGate: PushToTalkGate? { gates.last }
    private(set) var openAtStart: Bool?
    func start() throws { openAtStart = (lastGate ?? PushToTalkGate()).forwards }
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { deviceError }
    func setCaptureGate(_ gate: PushToTalkGate) { gates.append(gate) }
}

@MainActor private final class NoopDeviceObserver: VoiceDeviceObserving {
    func start() {}
    func stop() {}
}

@Suite @MainActor struct PushToTalkTests {
    @Test func voiceActivityForwardsRegardlessOfKey() {
        #expect(PushToTalkGate(mode: .voiceActivity, held: false).forwards)
        #expect(PushToTalkGate(mode: .voiceActivity, held: true).forwards)
        #expect(PushToTalkGate().forwards)
    }

    @Test func pushToTalkForwardsOnlyWhileHeld() {
        #expect(!PushToTalkGate(mode: .pushToTalk, held: false).forwards)
        #expect(PushToTalkGate(mode: .pushToTalk, held: true).forwards)
        #expect(!PushToTalkGate.closed.forwards)
    }

    @Test func captureGateFollowsTheGateValue() {
        let gate = VoiceCaptureGate()
        #expect(gate.isOpen)
        gate.set(PushToTalkGate(mode: .pushToTalk, held: false))
        #expect(!gate.isOpen)
        gate.set(PushToTalkGate(mode: .pushToTalk, held: true))
        #expect(gate.isOpen)
        gate.set(.closed)
        #expect(!gate.isOpen)
        gate.set(PushToTalkGate(mode: .voiceActivity))
        #expect(gate.isOpen)
    }

    @Test func legacyKeyNamesMigrateToShortcuts() {
        let control = NSEvent.ModifierFlags.control.rawValue
        #expect(PushToTalkShortcut.legacy("Control")?.modifiers == control)
        #expect(PushToTalkShortcut.legacy("control") == .control)
        #expect(PushToTalkShortcut.legacy("Option")?.modifiers == NSEvent.ModifierFlags.option.rawValue)
        #expect(PushToTalkShortcut.legacy(" v ")?.keyCode == UInt16(kVK_ANSI_V))
        #expect(PushToTalkShortcut.legacy("V")?.label == "V")
        #expect(PushToTalkShortcut.legacy("Hyper") == nil)
        #expect(PushToTalkShortcut.legacy("") == nil)
    }

    @Test func legacySettingsDecodeIntoAShortcut() throws {
        let decoded = try JSONDecoder().decode(VoiceDeviceSettings.self,
                                               from: Data(#"{"pushToTalkKey":"Option"}"#.utf8))
        #expect(decoded.pushToTalkShortcut?.modifiers == NSEvent.ModifierFlags.option.rawValue)
        let unknown = try JSONDecoder().decode(VoiceDeviceSettings.self,
                                               from: Data(#"{"pushToTalkKey":"Hyper"}"#.utf8))
        #expect(unknown.pushToTalkShortcut == nil)
        var settings = VoiceDeviceSettings()
        settings.pushToTalkShortcut = nil
        settings.pushToTalkReleaseDelay = 5
        let roundTrip = try JSONDecoder().decode(VoiceDeviceSettings.self, from: JSONEncoder().encode(settings))
        #expect(roundTrip.pushToTalkShortcut == nil, "an explicit empty shortcut is kept")
        #expect(roundTrip.pushToTalkReleaseDelay == VoiceDeviceSettings.maximumReleaseDelay)
    }

    @Test func keyComboHoldsWhileKeyAndModifiersAreDown() {
        let option = NSEvent.ModifierFlags.option.rawValue
        let shortcut = PushToTalkShortcut(keyCode: 3, mouseButton: nil, modifiers: option, label: "⌥F")
        #expect(!shortcut.held(after: .keyDown(code: 3, modifiers: 0), wasHeld: false), "modifier missing")
        #expect(shortcut.held(after: .keyDown(code: 3, modifiers: option), wasHeld: false))
        #expect(shortcut.held(after: .keyDown(code: 4, modifiers: option), wasHeld: true), "other keys are ignored")
        #expect(!shortcut.held(after: .modifiersChanged(0), wasHeld: true), "releasing the modifier ends it")
        #expect(!shortcut.held(after: .keyUp(code: 3), wasHeld: true))
    }

    @Test func modifierOnlyAndMouseShortcuts() {
        let control = NSEvent.ModifierFlags.control.rawValue
        let shift = NSEvent.ModifierFlags.shift.rawValue
        #expect(PushToTalkShortcut.control.held(after: .modifiersChanged(control | shift), wasHeld: false))
        #expect(!PushToTalkShortcut.control.held(after: .modifiersChanged(shift), wasHeld: true))
        let mouse = PushToTalkShortcut(keyCode: nil, mouseButton: 3, modifiers: 0, label: "Mouse 4")
        #expect(!mouse.needsAccessibility)
        #expect(!mouse.held(after: .mouseDown(button: 2, modifiers: 0), wasHeld: false))
        #expect(mouse.held(after: .mouseDown(button: 3, modifiers: 0), wasHeld: false))
        #expect(mouse.held(after: .modifiersChanged(shift), wasHeld: true))
        #expect(!mouse.held(after: .mouseUp(button: 3), wasHeld: true))
    }

    @Test func recordingCapturesKeysModifiersAndMouseButtons() {
        let command = NSEvent.ModifierFlags.command.rawValue
        let option = NSEvent.ModifierFlags.option.rawValue
        var recording = PushToTalkRecording()
        let step1 = recording.feed(.keyDown(code: UInt16(kVK_Escape), modifiers: 0))
        #expect(step1 == .cancelled)
        guard case .recorded(let key) = recording.feed(.keyDown(code: UInt16(kVK_ANSI_T), modifiers: command),
                                                       characters: "t") else {
            Issue.record("a key press records"); return
        }
        #expect(key.keyCode == UInt16(kVK_ANSI_T) && key.modifiers == command && key.label == "⌘T")
        var modifiers = PushToTalkRecording()
        let step2 = modifiers.feed(.modifiersChanged(option))
        #expect(step2 == .pending)
        let step3 = modifiers.feed(.modifiersChanged(option | command))
        #expect(step3 == .pending)
        let step4 = modifiers.feed(.modifiersChanged(command))
        #expect(step4 == .pending)
        guard case .recorded(let held) = modifiers.feed(.modifiersChanged(0)) else {
            Issue.record("releasing modifiers records them"); return
        }
        #expect(held.modifiers == option | command && held.keyCode == nil)
        var mouse = PushToTalkRecording()
        let step5 = mouse.feed(.mouseDown(button: 1, modifiers: 0))
        #expect(step5 == .pending, "the secondary button is not a shortcut")
        guard case .recorded(let button) = mouse.feed(.mouseDown(button: 4, modifiers: 0)) else {
            Issue.record("mouse 5 records"); return
        }
        #expect(button.mouseButton == 4)
    }

    @Test func missingShortcutInstallsNoMonitorsAndReportsANote() {
        let monitor = PushToTalkKeyMonitor(isTrusted: { true })
        var states: [Bool] = []
        let note = monitor.start(shortcut: nil) { states.append($0) }
        #expect(note != nil)
        #expect(states == [false])
        #expect(monitor.start(shortcut: .control) { _ in } == nil)
        let untrusted = PushToTalkKeyMonitor(isTrusted: { false })
        #expect(untrusted.start(shortcut: .control) { _ in } != nil)
        let mouse = PushToTalkShortcut(keyCode: nil, mouseButton: 2, modifiers: 0, label: "Mouse 3")
        #expect(untrusted.start(shortcut: mouse) { _ in } == nil, "mouse buttons need no access")
        monitor.stop(); untrusted.stop()
    }

    @Test func lossOfFocusAlsoCancelsAnOutstandingReleaseDelay() {
        let monitor = PushToTalkKeyMonitor(isTrusted: { false })
        defer { monitor.stop() }
        _ = monitor.start(shortcut: .control) { _ in }
        var closures = 0
        monitor.onForceRelease = { closures += 1 }
        monitor.applicationDidResignActive()
        #expect(closures == 1)
        monitor.stop()
        monitor.forceRelease()
        #expect(closures == 1)
    }

    @Test func callEndClosesTheGate() async throws {
        let suite = "PaneCord.PushToTalkTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let audio = GatedAudio()
        let controller = VoiceController(service: GateVoiceService(),
                                         permission: { true },
                                         makeAudio: { _ in audio },
                                         makeDeviceObserver: { _ in NoopDeviceObserver() },
                                         defaults: store)
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.gates.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(audio.openAtStart == true)
        #expect(audio.lastGate?.forwards == true)
        controller.stop()
        #expect(audio.lastGate?.forwards == false)
    }

    @Test func pushToTalkWithoutAShortcutKeepsCaptureClosed() async throws {
        let suite = "PaneCord.PushToTalkTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var settings = VoiceDeviceSettings()
        settings.inputMode = .pushToTalk
        settings.pushToTalkShortcut = nil
        store.set(try JSONEncoder().encode(settings), forKey: VoiceDeviceSettings.defaultsKey)
        let service = GateVoiceService()
        var devices: [GatedAudio] = []
        let controller = VoiceController(service: service,
                                         permission: { true },
                                         makeAudio: { _ in
                                             let device = GatedAudio()
                                             devices.append(device)
                                             return device
                                         },
                                         makeDeviceObserver: { _ in NoopDeviceObserver() },
                                         defaults: store)
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where devices.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        let initial = try #require(devices.first)
        #expect(initial.openAtStart == false)
        #expect(initial.lastGate == PushToTalkGate(mode: .pushToTalk, held: false))
        #expect(controller.error == LocalizedString.string("settings.voice.ptt.missing"))

        await service.replaceVoiceLeg()
        for _ in 0..<100 where devices.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(devices.count == 2)
        let replacement = devices[1]
        #expect(replacement.openAtStart == false)
        #expect(replacement.lastGate?.forwards == false)
    }

    @Test func losingActivationInAppOnlyModeEndsThePressAndRequiresANewOne() {
        let control = NSEvent.ModifierFlags.control.rawValue
        let monitor = PushToTalkKeyMonitor(isTrusted: { false })
        var states: [Bool] = []
        var forced = 0
        monitor.start(shortcut: .control) { states.append($0) }
        monitor.onForceRelease = { forced += 1 }
        defer { monitor.stop() }

        // In-app-only monitoring (untrusted, accessibility-needing shortcut):
        // a press is held, then activation is lost with no keyUp to come.
        monitor.noteInput(.modifiersChanged(control))
        #expect(states == [true])
        monitor.applicationDidResignActive()
        #expect(states == [true, false], "the press ends at resign, not on a keyUp that never arrives")
        #expect(forced == 1, "the owner closes at once, skipping any release delay")
        // Back in the app, no stale held state: only a fresh press reopens.
        monitor.noteInput(.modifiersChanged(0))
        #expect(states == [true, false])
        monitor.noteInput(.modifiersChanged(control))
        #expect(states == [true, false, true])
    }

    @Test func trustedGlobalMonitoringKeepsThePressAcrossActivationLoss() {
        let control = NSEvent.ModifierFlags.control.rawValue
        let monitor = PushToTalkKeyMonitor(isTrusted: { true })
        var states: [Bool] = []
        monitor.start(shortcut: .control) { states.append($0) }
        defer { monitor.stop() }

        monitor.noteInput(.modifiersChanged(control))
        monitor.applicationDidResignActive()
        #expect(states == [true], "a global monitor still receives the keyUp elsewhere")
        // System sleep stops events in every mode, so it always releases.
        monitor.forceRelease()
        #expect(states == [true, false])
    }

    @Test func forceReleaseDuringAPendingDelayedReleaseStillClosesImmediately() {
        let control = NSEvent.ModifierFlags.control.rawValue
        let monitor = PushToTalkKeyMonitor(isTrusted: { true })
        var states: [Bool] = []
        var forced = 0
        monitor.start(shortcut: .control) { states.append($0) }
        monitor.onForceRelease = { forced += 1 }
        defer { monitor.stop() }

        monitor.noteInput(.modifiersChanged(control))
        monitor.noteInput(.modifiersChanged(0))
        #expect(states == [true, false])
        // The owner may still be inside its release delay (gate open until
        // its timer fires); a forced release must reach it regardless.
        monitor.forceRelease()
        #expect(forced == 1)
    }

    @Test func lostAccessDeviceSwitchAndSleepCloseTheControllerAndMonitorTogether() async throws {
        let suite = "PaneCord.PushToTalkTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var settings = VoiceDeviceSettings()
        settings.inputMode = .pushToTalk
        settings.pushToTalkShortcut = .legacy("A")
        settings.pushToTalkReleaseDelay = 0.1
        let code = try #require(settings.pushToTalkShortcut?.keyCode)
        store.set(try JSONEncoder().encode(settings), forKey: VoiceDeviceSettings.defaultsKey)
        var trusted = true
        let monitor = PushToTalkKeyMonitor(isTrusted: { trusted })
        let audio = GatedAudio()
        let controller = VoiceController(service: GateVoiceService(), permission: { true },
                                         makeAudio: { _ in audio }, makeDeviceObserver: { _ in NoopDeviceObserver() },
                                         keyMonitor: monitor, defaults: store)
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.openAtStart == nil { try await Task.sleep(for: .milliseconds(5)) }
        let down = PushToTalkInput.keyDown(code: code, modifiers: 0)
        monitor.noteInput(down)
        try #require(controller.captureOpen)
        trusted = false
        monitor.refreshAccess()
        #expect(!controller.captureOpen && audio.lastGate == .closed)
        monitor.noteInput(down)
        #expect(controller.captureOpen)
        monitor.applicationDidResignActive()
        #expect(!controller.captureOpen)
        monitor.noteInput(down)
        settings.inputUID = "replacement"
        store.set(try JSONEncoder().encode(settings), forKey: VoiceDeviceSettings.defaultsKey)
        controller.reapplyDeviceSettings()
        #expect(!controller.captureOpen && audio.lastGate == .closed)
        monitor.noteInput(down)
        monitor.noteInput(.keyUp(code: code))
        #expect(controller.captureOpen)
        monitor.forceRelease()
        #expect(!controller.captureOpen)
        monitor.noteInput(down)
        try await Task.sleep(for: .milliseconds(150))
        #expect(controller.captureOpen && audio.lastGate?.forwards == true)
    }

    @Test func deviceFailureIsReportedThroughTheController() async throws {
        let suite = "PaneCord.PushToTalkTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let audio = GatedAudio()
        audio.deviceError = LocalizedString.string("settings.voice.micTest.unavailable")
        let controller = VoiceController(service: GateVoiceService(),
                                         permission: { true },
                                         makeAudio: { _ in audio },
                                         makeDeviceObserver: { _ in NoopDeviceObserver() },
                                         defaults: store)
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where controller.error == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(controller.error == audio.deviceError)
    }
}
