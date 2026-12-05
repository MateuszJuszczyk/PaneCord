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

    @Test func keyNamesMapToModifiersAndCharacters() {
        #expect(PushToTalkKey.named("Control") == .modifier(.control))
        #expect(PushToTalkKey.named("Option") == .modifier(.option))
        #expect(PushToTalkKey.named("Command") == .modifier(.command))
        #expect(PushToTalkKey.named("Shift") == .modifier(.shift))
        #expect(PushToTalkKey.named("control") == .modifier(.control))
        #expect(PushToTalkKey.named(" v ") == .character("v"))
        #expect(PushToTalkKey.named("V") == .character("v"))
    }

    @Test func unrecognisedKeyNameStaysClosed() {
        #expect(PushToTalkKey.named("Hyper") == .unrecognized)
        #expect(PushToTalkKey.named("F13") == .unrecognized)
        #expect(PushToTalkKey.named("") == .unrecognized)
        #expect(PushToTalkKey.named("   ") == .unrecognized)
    }

    @Test func unrecognisedKeyInstallsNoMonitorsAndReportsANote() {
        let monitor = PushToTalkKeyMonitor()
        var states: [Bool] = []
        let note = monitor.start(key: "Hyper") { states.append($0) }
        #expect(note != nil)
        #expect(states == [false])
        monitor.stop()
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

    @Test func pushToTalkWithUnrecognisedKeyKeepsCaptureClosed() async throws {
        let suite = "PaneCord.PushToTalkTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var settings = VoiceDeviceSettings()
        settings.inputMode = .pushToTalk
        settings.pushToTalkKey = "Hyper"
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
        #expect(controller.error?.contains("Hyper") == true)

        await service.replaceVoiceLeg()
        for _ in 0..<100 where devices.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(devices.count == 2)
        let replacement = devices[1]
        #expect(replacement.openAtStart == false)
        #expect(replacement.lastGate?.forwards == false)
    }

    @Test func missingInputDeviceFallsBackToTheSystemDefault() {
        var applier = VoiceDeviceApplier()
        var settings = VoiceDeviceSettings()
        settings.inputUID = "headset"
        var attempts: [String?] = []
        let message = applier.apply(settings,
                                    setInput: { uid in
                                        attempts.append(uid)
                                        if uid != nil { throw VoiceAudioError.deviceUnavailable }
                                    },
                                    setOutput: { _ in })
        #expect(attempts == ["headset", nil])
        #expect(applier.applied.inputUID == nil)
        #expect(message == "The selected input device is unavailable. Using the system default.")
        #expect(settings.inputUID == "headset")
    }

    @Test func aReturningDeviceIsRetriedOnTheNextApply() {
        var applier = VoiceDeviceApplier()
        var settings = VoiceDeviceSettings()
        settings.inputUID = "headset"
        var present = false
        let setInput: (String?) throws -> Void = { uid in
            guard let uid else { return }
            if !present { throw VoiceAudioError.deviceUnavailable }
        }
        #expect(applier.apply(settings, setInput: setInput, setOutput: { _ in }) != nil)
        #expect(applier.applied.inputUID == nil)
        present = true
        #expect(applier.apply(settings, setInput: setInput, setOutput: { _ in }) == nil)
        #expect(applier.applied.inputUID == "headset")
    }

    @Test func deviceFailureIsReportedThroughTheController() async throws {
        let suite = "PaneCord.PushToTalkTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let audio = GatedAudio()
        audio.deviceError = "The selected input device is unavailable. Using the system default."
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
