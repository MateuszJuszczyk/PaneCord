import Foundation
import enum PaneCordCore.VoiceAccess
import Synchronization
import Testing
@testable import PaneCordKit

private enum FakeControlsFailure: Error { case rejected }
private struct FakeGatewayNotReadyError: Error, CustomStringConvertible {
    var description: String { "Gateway is not ready" }
}

private actor FakeVoiceService: VoiceClientService {
    var joins = 0
    var joinedLimits: [VoiceAccess] = []
    var access = VoiceAccess.allowed
    func grant(_ access: VoiceAccess) {
        self.access = access
        state.access = access
        state.serverInputBlocked = access == .listenOnly
    }
    func voiceAccess(guild: UInt64, channel: UInt64) async -> VoiceAccess { access }
    func joinVoice(guild: UInt64, channel: UInt64, limit: VoiceAccess) async throws {
        if gatewayNotReadyFailuresRemaining > 0 {
            gatewayNotReadyFailuresRemaining -= 1
            throw FakeGatewayNotReadyError()
        }
        joinedLimits.append(limit)
        state.access = limit
        state.serverInputBlocked = limit == .listenOnly
        try await joinVoice(guild: guild, channel: channel)
    }
    private var gatewayNotReadyFailuresRemaining = 0
    func failJoinsUntilGatewayReady(_ count: Int) { gatewayNotReadyFailuresRemaining = count }
    func moveChannel(to channel: UInt64) { state.channel = channel }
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
    private(set) var polls = 0
    func voiceState() async -> VoiceSessionState {
        polls += 1
        return state
    }
    func restrictAudio(input: Bool, output: Bool) {
        state.serverInputBlocked = input || output
        state.serverOutputBlocked = output
    }
    func reportLocalMute(pending: Bool) {
        state.muted = true
        state.controlsPending = pending
    }
    private var holdSubmissions = false
    private var heldSubmission: CheckedContinuation<Void, Never>?
    /// Keeps the next microphone frame in flight, so frames captured after it stay queued.
    func holdNextSubmission() { holdSubmissions = true }
    var isHoldingSubmission: Bool { heldSubmission != nil }
    func releaseSubmission() { heldSubmission?.resume(); heldSubmission = nil }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {
        submitted += 1
        guard holdSubmissions else { return }
        holdSubmissions = false
        await withCheckedContinuation { heldSubmission = $0 }
    }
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
    private(set) var captureAllowed = true
    private(set) var allowedAtStart: Bool?
    func setCaptureAllowed(_ allowed: Bool) { captureAllowed = allowed }
    var stops = 0
    var deviceError: String?
    var captureReady = true
    var nextDeviceError: String?
    var applyErrors: [String?] = []
    var applyCalls = 0
    var onConfigurationChange: (@Sendable () -> Void)?
    private(set) var gates: [PushToTalkGate] = []
    var lastGate: PushToTalkGate? { gates.last }
    func start() throws { starts += 1; allowedAtStart = captureAllowed }
    func stop() { stops += 1 }
    private(set) var playbackClears = 0
    func clearPlayback() { playbackClears += 1 }
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? {
        applyCalls += 1
        if !applyErrors.isEmpty {
            deviceError = applyErrors.removeFirst()
        } else {
            deviceError = nextDeviceError
        }
        return deviceError
    }
    func setCaptureGate(_ gate: PushToTalkGate) { gates.append(gate) }
}

@Suite @MainActor struct VoiceControllerTests {
    @Test(arguments: [VoiceAccess.denied, .unknown, .listenOnly, .pushToTalk])
    func unavailableInputIsNotRequestedFromMacOS(access: VoiceAccess) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        await service.grant(access)
        let controller = VoiceController(service: service, permission: {
            Issue.record("Unexpected microphone request")
            return false
        }, makeAudio: { _ in audio }, defaults: defaults)
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "test")
        for _ in 0..<300 where audio.starts == 0 && controller.failedChannel == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        if access == .denied || access == .unknown {
            #expect(await service.joins == 0)
            #expect(!controller.isActive && controller.failedChannel == 2)
            #expect(audio.starts == 0)
        } else {
            #expect(await service.joins == 1)
            #expect(controller.channelAccess == .listenOnly && controller.accessNotice != nil)
            #expect(audio.allowedAtStart == false && !controller.captureOpen)
            #expect(!controller.canToggleMute)
            controller.setControls(muted: false, deafened: false)
            controller.reapplyDeviceSettings(hotPlug: true)
            #expect(!audio.captureAllowed && !controller.captureOpen)
        }
    }

    @Test func pttRestrictionNeedsANewFocusedPressAndNoReleaseDelay() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = VoiceDeviceSettings()
        settings.inputMode = .pushToTalk
        settings.pushToTalkShortcut = .legacy("A")
        settings.pushToTalkReleaseDelay = 2
        let key = try #require(settings.pushToTalkShortcut?.keyCode)
        defaults.set(try JSONEncoder().encode(settings), forKey: VoiceDeviceSettings.defaultsKey)
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let monitor = PushToTalkKeyMonitor(isTrusted: { true })
        @MainActor final class Focus { var active = true }
        let focus = Focus()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio },
                                         keyMonitor: monitor, isFocused: { focus.active }, defaults: defaults)
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "test")
        for _ in 0..<300 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let down = PushToTalkInput.keyDown(code: key, modifiers: 0)
        monitor.noteInput(down)
        try #require(controller.captureOpen)
        await service.grant(.pushToTalk)
        for _ in 0..<300 where controller.channelAccess != .pushToTalk {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(!controller.captureOpen)
        monitor.noteInput(down)
        #expect(controller.captureOpen)
        monitor.noteInput(.keyUp(code: key))
        #expect(!controller.captureOpen)
        monitor.noteInput(down)
        focus.active = false
        monitor.applicationDidResignActive()
        #expect(!controller.captureOpen)
        monitor.noteInput(down)
        #expect(!controller.captureOpen)
        monitor.noteInput(.keyUp(code: key))
        focus.active = true
        #expect(!controller.captureOpen)
        monitor.noteInput(down)
        #expect(controller.captureOpen)
        settings.inputMode = .voiceActivity
        defaults.set(try JSONEncoder().encode(settings), forKey: VoiceDeviceSettings.defaultsKey)
        controller.reapplyDeviceSettings()
        #expect(!controller.captureOpen && !audio.captureAllowed)
        settings.inputMode = .pushToTalk
        defaults.set(try JSONEncoder().encode(settings), forKey: VoiceDeviceSettings.defaultsKey)
        controller.reapplyDeviceSettings()
        monitor.noteInput(down)
        #expect(controller.captureOpen && audio.captureAllowed)
        await service.grant(.listenOnly)
        for _ in 0..<300 where controller.channelAccess != .listenOnly {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!controller.captureOpen && !audio.captureAllowed)
        await service.grant(.denied)
        for _ in 0..<300 where controller.isActive { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!controller.isActive && controller.failedChannel == 2)
        #expect(audio.stops == 1)
    }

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

    @Test func microphoneNamesTheLocalActionEvenWhenTheServerOrDeafenClosesIt() {
        for (muted, deafened, server, key) in [
            (true, false, false, "a11y.voice.muted"),
            (false, true, false, "a11y.voice.muted"),
            (false, false, true, "a11y.voice.serverMuted")
        ] {
            let status = LocalizedString.string("members.integrations.syncing")
            let mic = MicrophoneAccessibility.microphone(muted: muted, deafened: deafened,
                                                         serverMuted: server, syncError: status)
            #expect(!mic.isLive && mic.isSelected)
            #expect(mic.label == LocalizedString.string(muted ? "sidebar.panel.unmute" : "sidebar.panel.mute"))
            #expect(mic.value.contains(LocalizedString.string(key)))
            #expect(mic.value.contains(status))
        }
    }

    @Test func deniedPermissionJoinsListenOnlyWithoutCapture() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { false }, makeAudio: { _ in audio })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(controller.isActive)
        #expect(controller.channelAccess == .listenOnly)
        #expect(controller.microphonePermissionDenied)
        #expect(controller.accessNotice?.contains(LocalizedString.string("voice.error.microphoneRequired")) == true)
        #expect(!controller.canToggleMute)
        #expect(await service.joins == 1)
        #expect(await service.joinedLimits == [.listenOnly])
        #expect(audio.starts == 1)
        #expect(audio.allowedAtStart == false)
    }

    @Test func moderatorMoveUpdatesChannelAndNameWithoutDisconnecting() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        controller.resolveChannelName = { _, channel in channel == 9 ? "Lounge" : nil }
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(controller.channel == 2 && controller.channelName == "General")
        await service.moveChannel(to: 9)
        for _ in 0..<200 where controller.channel != 9 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.isActive)
        #expect(controller.channel == 9)
        #expect(controller.channelName == "Lounge")
    }

    @Test func audioConfigurationChangeRetriesOnceAfterTransientRestartFailure() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let restartErr = LocalizedString.string("voice.error.deviceRestart")
        audio.applyErrors = [restartErr, nil]
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(audio.onConfigurationChange != nil)
        controller.scheduleHotPlugReapply(debounce: .milliseconds(10), retryDelay: .milliseconds(20))
        for _ in 0..<200 where audio.applyCalls < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(audio.applyCalls == 2)
        #expect(controller.error == nil)
    }

    @Test func configurationChangeIsClearedOnStopAndIgnoresStaleCallbacks() async throws {
        let service = FakeVoiceService(), first = FakeVoiceAudio(), replacement = FakeVoiceAudio()
        var callCount = 0
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in
            callCount += 1
            return callCount == 1 ? first : replacement
        })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where first.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let staleCallback = try #require(first.onConfigurationChange)
        controller.stop()
        #expect(first.onConfigurationChange == nil)

        controller.join(guild: 1, channel: 3, name: "Lounge")
        for _ in 0..<200 where replacement.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let baselineApplies = replacement.applyCalls
        staleCallback()
        try await Task.sleep(for: .milliseconds(250))
        #expect(replacement.applyCalls == baselineApplies)

        // Positive control: the active engine's callback triggers reapply.
        let activeCallback = try #require(replacement.onConfigurationChange)
        activeCallback()
        for _ in 0..<200 where replacement.applyCalls <= baselineApplies {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(replacement.applyCalls > baselineApplies)
    }

    @Test func leavingDuringGatewayRetryCancelsThePendingJoin() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        await service.failJoinsUntilGatewayReady(1)
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where controller.phase != "connecting" { try await Task.sleep(for: .milliseconds(5)) }
        try #require(controller.phase == "connecting")
        controller.stop()
        try await Task.sleep(for: .milliseconds(350))
        #expect(await service.joins == 0)
        #expect(!controller.isActive && audio.starts == 0)
    }

    @Test func joinWaitsBrieflyWhenGatewayIsNotYetReady() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        await service.failJoinsUntilGatewayReady(2)
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.isActive)
        #expect(controller.error == nil)
        #expect(await service.joins == 1)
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
        controller.requestJoin(guild: 1, channel: 4, name: "Another call")
        try #require(controller.pendingSwitch?.channel == 4)
        controller.stop()
        controller.confirmSwitch()
        #expect(controller.pendingSwitch == nil && controller.channel == nil)
        #expect(await service.joins == 2)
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
        func queueBehindAFrameInFlight() async throws {
            await service.holdNextSubmission()
            capture(samples)
            for _ in 0..<500 where await !service.isHoldingSubmission { try await Task.sleep(for: .milliseconds(2)) }
            try #require(await service.isHoldingSubmission)
        }
        try await queueBehindAFrameInFlight()
        for deafen in [false, true] {
            capture(samples)
            controller.setControls(muted: !deafen, deafened: deafen)
            for _ in 0..<10 { capture(samples) }
            controller.setControls(muted: false, deafened: false)
        }
        capture(samples)
        await service.releaseSubmission()
        for _ in 0..<100 where await service.submitted < 2 { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await service.submitted == 2, "only the frame in flight and the last one")

        try await queueBehindAFrameInFlight()
        capture(samples)
        controller.reapplyDeviceSettings(hotPlug: true)
        capture(samples)
        await service.releaseSubmission()
        for _ in 0..<100 where await service.submitted < 4 { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await service.submitted == 4)
    }

    @Test(arguments: [false, true])
    func serverRestrictionsAreIndependentOfMuteAndHeldPTT(ptt: Bool) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = VoiceDeviceSettings()
        settings.inputMode = ptt ? .pushToTalk : .voiceActivity
        settings.pushToTalkShortcut = .legacy("A")
        let code = try #require(settings.pushToTalkShortcut?.keyCode)
        defaults.set(try JSONEncoder().encode(settings), forKey: VoiceDeviceSettings.defaultsKey)
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let monitor = PushToTalkKeyMonitor(isTrusted: { false })
        let down = PushToTalkInput.keyDown(code: code, modifiers: 0)
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio },
                                         keyMonitor: monitor, defaults: defaults)
        defer { controller.stop() }
        func waitForRestrictions(_ input: Bool, _ output: Bool) async throws {
            await service.restrictAudio(input: input, output: output)
            for _ in 0..<300 {
                if controller.serverInputBlocked == input && controller.serverOutputBlocked == output { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("Voice state poll missed server restrictions")
        }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        if ptt { monitor.noteInput(down) }
        try #require(controller.captureOpen)
        let clears = audio.playbackClears
        try await waitForRestrictions(true, false)
        #expect(!controller.captureOpen && audio.lastGate == .closed)
        #expect(audio.playbackClears == clears)
        controller.setControls(muted: false, deafened: false)
        if ptt { monitor.noteInput(down) }
        #expect(!controller.captureOpen)
        try await waitForRestrictions(true, true)
        #expect(!controller.deafened && !controller.muted)
        #expect(audio.playbackClears > clears)
        try await waitForRestrictions(false, false)
        #expect(controller.captureOpen == !ptt)
        if ptt { monitor.noteInput(down) }
        #expect(controller.captureOpen)
        controller.setControls(muted: true, deafened: false)
        try await waitForRestrictions(true, false)
        try await waitForRestrictions(false, false)
        #expect(controller.muted && !controller.captureOpen)
    }

    @Test func aMissingMicrophoneClosesCaptureUntilTheSameInputReturns() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var deliver: (@Sendable ([Int16]) -> Void)?
        let controller = VoiceController(service: service, permission: { true },
                                         makeAudio: { deliver = $0; return audio }, defaults: defaults)
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let capture = try #require(deliver)
        let samples = [Int16](repeating: 1, count: 1_920)
        try #require(controller.captureOpen)
        await service.holdNextSubmission()
        capture(samples)
        for _ in 0..<500 where await !service.isHoldingSubmission { try await Task.sleep(for: .milliseconds(2)) }
        capture(samples) // queued behind the frame in flight
        audio.captureReady = false
        audio.nextDeviceError = "missing microphone"
        controller.reapplyDeviceSettings(hotPlug: true)
        await service.releaseSubmission()
        let before = await service.polls
        let deadline = ContinuousClock.now + .seconds(10)
        while await service.polls < before + 2, ContinuousClock.now < deadline {
            capture(samples)
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await service.polls >= before + 2)
        #expect(!controller.captureOpen && audio.lastGate == .closed)
        #expect(controller.error == "missing microphone")
        #expect(controller.isActive && !controller.deafened)
        #expect(await service.submitted == 1)
        controller.setControls(muted: true, deafened: false)
        audio.captureReady = true
        audio.nextDeviceError = nil
        controller.reapplyDeviceSettings(hotPlug: true)
        #expect(!controller.captureOpen && controller.error == nil)
        controller.setControls(muted: false, deafened: false)
        capture(samples)
        for _ in 0..<100 where await service.submitted < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(controller.captureOpen && audio.lastGate?.forwards == true)
        #expect(await service.submitted == 2)
        #expect(await service.joins == 1)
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
        #expect(controller.controlsInFlight)
        #expect(controller.muted)

        await service.releaseHeldControls(failing: false)
        for _ in 0..<100 where await service.state.muted == false {
            try await Task.sleep(for: .milliseconds(2))
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.controlsSyncError == nil)
        #expect(!controller.controlsInFlight)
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
        func awaitPoll() async throws {
            let before = await service.polls
            let deadline = ContinuousClock.now + .seconds(10)
            while await service.polls < before + 2, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(await service.polls >= before + 2)
        }
        try await awaitPoll()
        #expect(controller.controlsSyncError != nil)
        #expect(controller.muted)
        #expect(audio.lastGate?.forwards == false)
        await service.reportLocalMute(pending: true)
        try await awaitPoll()
        #expect(controller.controlsSyncError != nil)
        await service.reportLocalMute(pending: false)
        try await awaitPoll()
        #expect(controller.controlsSyncError == nil)
        #expect(await service.controlsCalls == 1)
        #expect(controller.muted)
        #expect(audio.lastGate?.forwards == false)
    }

    @Test func aDelayedUnmuteReportedByAPollCannotReopenTheMicrophone() async throws {
        let service = FakeVoiceService(), audio = FakeVoiceAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        defer { controller.stop() }
        let deadline = ContinuousClock.now + .seconds(60)
        controller.join(guild: 1, channel: 2, name: "test")
        while audio.starts == 0 && .now < deadline { await Task.yield() }
        try #require(audio.starts == 1)
        controller.setControls(muted: true, deafened: false)
        while controller.controlsInFlight && .now < deadline { await Task.yield() }
        await service.holdNextControlsCall()
        controller.setControls(muted: false, deafened: false)
        while await !service.hasHeldControls, .now < deadline { await Task.yield() }
        try #require(await service.hasHeldControls)
        controller.setControls(muted: true, deafened: false)
        while controller.controlsInFlight && .now < deadline { await Task.yield() }
        await service.releaseHeldControls(failing: false)
        while await service.state.muted, .now < deadline { await Task.yield() }
        try #require(await service.state.muted == false)
        let target = await service.polls + 2
        while await service.polls < target, .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await service.polls >= target)
        #expect(controller.muted && !controller.captureOpen)
        #expect(audio.lastGate?.forwards == false)
        #expect(controller.controlsSyncError != nil)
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

/// A service whose audio paths can be observed without the main actor.
private actor StreamingVoiceService: VoiceClientService {
    private var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle",
                                          muted: false, deafened: false)
    private(set) var submitted: [Int16] = []
    private var ticks: [VoiceUserAudioFrame] = []
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel; state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {
        state.muted = muted; state.deafened = deafened
    }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws { submitted.append(samples[0]) }
    func deliver(_ values: ClosedRange<Int16>) {
        ticks += values.map { VoiceUserAudioFrame(generation: 1, userId: 9, samples: [$0, $0]) }
    }
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] {
        while ticks.isEmpty {
            do { try await Task.sleep(for: .milliseconds(1)) } catch { return [] }
        }
        return [ticks.removeFirst()]
    }
}

/// Holds the main thread, as a long layout pass would.
@MainActor private func stallMainThread(milliseconds: UInt32) { usleep(milliseconds * 1_000) }

@Suite(.serialized) @MainActor struct VoiceStreamingTests {
    /// AVAudioEngine fills an input tap every 100 ms, so five frames arrive back to back.
    @Test(arguments: [0, 100] as [UInt32])
    func everyFrameOfACaptureBurstIsSubmitted(stall: UInt32) async throws {
        let service = StreamingVoiceService(), audio = FakeVoiceAudio()
        var capture: (@Sendable ([Int16]) -> Void)?
        let controller = VoiceController(service: service, permission: { true },
                                         makeAudio: { capture = $0; return audio })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where audio.lastGate?.forwards != true { try await Task.sleep(for: .milliseconds(2)) }
        let deliver = try #require(capture)
        for burst in 0..<10 {
            for frame in 0..<5 { deliver([Int16(burst * 5 + frame + 1)]) }
            stallMainThread(milliseconds: stall)
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(50))
        let submitted = await service.submitted
        #expect(submitted == Array(1...50), "\(50 - submitted.count) of 50 microphone frames were lost")
    }

    @Test func callAudioKeepsPlayingWhileTheMainThreadIsBusy() async throws {
        let service = StreamingVoiceService(), audio = SinkAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }
        await service.deliver(1...10)
        stallMainThread(milliseconds: 300)
        // Read before the main actor is released, so only off-main delivery counts.
        #expect(audio.queued.withLock { $0 } == Array(1...10))

        controller.setControls(muted: false, deafened: true)
        let atDeafen = audio.queued.withLock { $0.count }
        await service.deliver(11...20)
        try await Task.sleep(for: .milliseconds(60))
        #expect(audio.queued.withLock { $0.count } == atDeafen, "nothing plays once deafened")
    }
}

@MainActor private final class SinkAudio: VoiceAudioDevice {
    let queued = Mutex<[Int16]>([])
    private(set) var starts = 0
    var deviceError: String?
    var playbackSink: (@Sendable ([Int16]) -> Void)? {
        { [self] samples in queued.withLock { $0.append(samples[0]) } }
    }
    func start() throws { starts += 1 }
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { nil }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}
