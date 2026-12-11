import Foundation
import Testing
@testable import PaneCordKit

private enum FakeControlsFailure: Error { case rejected }

private actor FakeVoiceService: VoiceClientService {
    var joins = 0
    var leaves = 0
    var submitted = 0
    var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle", muted: false, deafened: false)
    var region: String?
    func setRegion(_ value: String?) { region = value }
    /// When set, the next controls call suspends until `releaseHeldControls`.
    private var holdNextControls = false
    private var heldControls: CheckedContinuation<Void, Error>?
    var hasHeldControls: Bool { heldControls != nil }
    var controlsCalls = 0
    func holdNextControlsCall() { holdNextControls = true }
    func releaseHeldControls(failing: Bool) {
        if failing {
            heldControls?.resume(throwing: FakeControlsFailure.rejected)
        } else {
            heldControls?.resume()
        }
        heldControls = nil
    }
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        joins += 1; state.guild = guild; state.channel = channel; state.phase = "connected"
        state.region = region
    }
    private var failLeave = false
    func rejectLeave() { failLeave = true }
    func leaveVoice() async throws {
        leaves += 1
        state.channel = nil
        state.phase = "idle"
        if failLeave { throw FakeControlsFailure.rejected }
    }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {
        controlsCalls += 1
        if holdNextControls {
            holdNextControls = false
            try await withCheckedThrowingContinuation { (held: CheckedContinuation<Void, Error>) in
                heldControls = held
            }
        }
        state.muted = muted; state.deafened = deafened
    }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws { submitted += 1 }
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
}
private actor VoicePermissionGate {
    var continuation: CheckedContinuation<Bool, Never>?
    func request() async -> Bool { await withCheckedContinuation { continuation = $0 } }
    func waiting() -> Bool { continuation != nil }
    func allow() { continuation?.resume(returning: true); continuation = nil }
}
@MainActor private final class FakeVoiceAudio: VoiceAudioDevice {
    var starts = 0
    var stops = 0
    var deviceError: String?
    private(set) var gates: [PushToTalkGate] = []
    var lastGate: PushToTalkGate? { gates.last }
    func start() throws { starts += 1 }
    func stop() { stops += 1 }
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { deviceError }
    func setCaptureGate(_ gate: PushToTalkGate) { gates.append(gate) }
}

@Suite @MainActor struct VoiceControllerTests {
    @Test func microphoneValueDistinguishesAClosedPTTGateFromLocalMute() {
        let open = MicrophoneAccessibility.microphone(muted: false, deafened: false, serverMuted: false,
                                                       syncError: nil, captureOpen: true)
        let closed = MicrophoneAccessibility.microphone(muted: false, deafened: false, serverMuted: false,
                                                         syncError: nil, captureOpen: false)
        #expect(open.isLive && !closed.isLive)
        #expect(!open.value.isEmpty && !closed.value.isEmpty && open.value != closed.value)
        #expect(open.label == closed.label)
        #expect(!closed.isSelected)
    }

    @Test func deniedPermissionDoesNotJoinOrStartAudio() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { false }, makeAudio: { _ in audio })
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where controller.error == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(controller.error != nil)
        #expect(!controller.isActive)
        #expect(await service.joins == 0)
        #expect(audio.starts == 0)
    }

    @Test func permissionResultAfterDisconnectCannotJoin() async throws {
        let gate = VoicePermissionGate(), service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { await gate.request() }, makeAudio: { _ in audio })
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 { if await gate.waiting() { break }; try await Task.sleep(for: .milliseconds(2)) }
        #expect(await gate.waiting())
        controller.stop()
        await gate.allow()
        try await Task.sleep(for: .milliseconds(20))
        #expect(await service.joins == 0)
        #expect(audio.starts == 0)
        #expect(!controller.isActive)
    }

    @Test func theCallSurfacesTheRegionAndForgetsItOnDisconnect() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        await service.setRegion("croatia")
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        #expect(controller.region == nil)
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where controller.region == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(controller.region == "croatia")
        controller.stop()
        #expect(controller.region == nil)
    }

    @Test func aCallWithoutARegionReportsNone() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(controller.isActive)
        #expect(controller.region == nil)
        controller.stop()
    }

    @Test func readyCallStartsAudioAndDisconnectStopsIt() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(audio.starts == 1)
        #expect(await service.joins == 1)
        controller.stop()
        #expect(audio.stops == 1)
        #expect(!controller.isActive)
    }

    @Test func unconfirmedLeaveStopsLocalAudioAndRequiresExplicitRejoin() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio },
                                         defaults: UserDefaults(suiteName: UUID().uuidString)!)
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "First")
        for _ in 0..<100 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }
        await service.rejectLeave()
        controller.join(guild: 1, channel: 3, name: "Next")
        #expect(audio.stops == 1)
        for _ in 0..<100 where controller.error == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(controller.error != nil)
        #expect(controller.channel == nil)
        #expect(await service.joins == 1)
        controller.join(guild: 1, channel: 3, name: "Next")
        for _ in 0..<100 where audio.starts < 2 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(await service.joins == 2)
        #expect(await service.leaves == 1)
    }

    @Test func switchingCallsAsksFirstThenLeavesBeforeJoining() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        defer { controller.stop() }
        controller.requestJoin(guild: 1, channel: 2, name: "General")
        #expect(controller.pendingSwitch == nil, "nothing to leave, so no question")
        for _ in 0..<100 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }
        controller.requestJoin(guild: 1, channel: 2, name: "General")
        #expect(controller.pendingSwitch == nil, "the current channel is not a switch")
        controller.requestJoin(guild: 1, channel: 3, name: "Gaming")
        #expect(controller.pendingSwitch?.channel == 3)
        #expect(controller.channel == 2)
        controller.cancelSwitch()
        #expect(controller.pendingSwitch == nil && controller.channel == 2)
        controller.requestJoin(guild: 1, channel: 3, name: "Gaming")
        controller.confirmSwitch()
        #expect(controller.channel == 3)
        for _ in 0..<200 where await service.joins < 2 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(await service.leaves == 1)
        #expect(await service.joins == 2)
        #expect(await service.state.channel == 3, "the leave finished before the new join")
    }

    @Test func muteAndDeafenDiscardQueuedAudioAcrossImmediateReopening() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        var deliver: (@Sendable ([Int16]) -> Void)?
        let controller = VoiceController(service: service, permission: { true },
                                         makeAudio: { deliver = $0; return audio },
                                         defaults: UserDefaults(suiteName: UUID().uuidString)!)
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }
        let capture = try #require(deliver)
        let samples = [Int16](repeating: 1, count: 1_920)
        for deafen in [false, true] {
            capture(samples)
            controller.setControls(muted: !deafen, deafened: deafen)
            for _ in 0..<10 { capture(samples) }
            controller.setControls(muted: false, deafened: false)
        }
        capture(samples)
        for _ in 0..<100 where await service.submitted == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(await service.submitted == 1)
    }

    @Test func muteAppliesLocallyBeforeTheServiceAnswers() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(audio.starts == 1)

        await service.holdNextControlsCall()
        controller.setControls(muted: true, deafened: false)
        // The service call is suspended, but the local gate is already shut.
        #expect(controller.muted)
        #expect(audio.lastGate?.forwards == false)
        #expect(await service.state.muted == false, "the core has not answered yet")
        for _ in 0..<100 where await !service.hasHeldControls { try await Task.sleep(for: .milliseconds(2)) }
        #expect(await service.hasHeldControls)
        #expect(controller.muted)

        await service.releaseHeldControls(failing: false)
        for _ in 0..<100 where await service.state.muted == false {
            try await Task.sleep(for: .milliseconds(2))
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.controlsSyncError == nil)
        #expect(controller.muted)
        #expect(await service.state.muted == true)
    }

    @Test func aFailedControlsUpdateKeepsTheLocalMuteAndReportsOnlyTheSync() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }

        await service.holdNextControlsCall()
        controller.setControls(muted: true, deafened: false)
        for _ in 0..<100 where await !service.hasHeldControls { try await Task.sleep(for: .milliseconds(2)) }
        await service.releaseHeldControls(failing: true)
        for _ in 0..<100 where controller.controlsSyncError == nil {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(controller.controlsSyncError != nil)
        #expect(controller.muted, "the local flag stands even though signalling failed")
        #expect(audio.lastGate?.forwards == false)
        // The state poll keeps reporting the service's unmuted snapshot; it
        // must not reopen the microphone while the sync is pending.
        try await Task.sleep(for: .milliseconds(60))
        #expect(controller.muted)
        #expect(audio.lastGate?.forwards == false)
    }

    @Test func aStaleControlsCompletionCannotUndoANewerAction() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }

        // The first update hangs in the service; a newer unmute supersedes it.
        await service.holdNextControlsCall()
        controller.setControls(muted: true, deafened: false)
        for _ in 0..<100 where await !service.hasHeldControls { try await Task.sleep(for: .milliseconds(2)) }
        #expect(controller.muted)
        controller.setControls(muted: false, deafened: false)
        #expect(!controller.muted)
        for _ in 0..<200 where await service.controlsCalls < 2 {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.controlsCalls == 2, "the newer update reached the service")
        try await Task.sleep(for: .milliseconds(20))

        // The stale first call now fails into its completion handler: neither
        // the flag nor the sync error of the newer action may move.
        await service.releaseHeldControls(failing: true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(!controller.muted)
        #expect(controller.controlsSyncError == nil)
        #expect(audio.lastGate?.forwards == true)
    }
}

@Suite @MainActor struct VoiceMicrophoneTestTests {
    @Test func stoppingWhilePermissionIsPendingKeepsTheTestIdle() async throws {
        let permission = VoicePermissionGate()
        let test = VoiceMicrophoneTest(requestPermission: { await permission.request() })
        test.start(inputUID: "missing-test-device", canCapture: { true })
        for _ in 0..<100 {
            if await permission.waiting() { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await permission.waiting())
        test.stop()
        await permission.allow()
        try await Task.sleep(for: .milliseconds(20))
        #expect(test.state == .idle)
        #expect(test.level == 0)
    }

    @Test func inputLevelUsesGainAndClearsBetweenSamples() {
        let conditioner = VoiceInputConditioner()
        let samples = [Int16](repeating: 8_192, count: 1_920)
        _ = conditioner.process(samples)
        let original = conditioner.readMeter().level
        #expect(original > -15 && original < -10)
        #expect(conditioner.readMeter().level == VoiceActivityDetector.floorDecibels)
        conditioner.configure(gain: 0.25, activity: .passThrough)
        _ = conditioner.process(samples)
        #expect(conditioner.readMeter().level < original - 10)
        #expect(VoiceInputConditioner.gauge(original) > 0.7)
    }
}
