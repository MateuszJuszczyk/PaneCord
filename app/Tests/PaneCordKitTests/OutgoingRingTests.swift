import AppKit
import Testing
@testable import PaneCordKit

private actor CallingVoiceService: VoiceClientService {
    private var roster: [VoiceParticipant] = []
    private var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle",
                                          muted: false, deafened: false)
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel; state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func voiceState() async -> VoiceSessionState { state }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {}
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant] { roster }
    func setRoster(_ users: [Snowflake]) { roster = users.map { VoiceParticipant(user: $0) } }
}

@MainActor private final class CallingAudio: VoiceAudioDevice {
    var deviceError: String?
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { nil }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

@MainActor @Suite struct OutgoingRingTests {
    private struct Fixture {
        let model: AppModel, service: MockDiscordClient, voice: CallingVoiceService
        let me: Snowflake, dm: PrivateChannel, group: PrivateChannel
        @MainActor var rings: Bool { DiscordSound.outgoingCall.isRinging(for: model.outgoingRingOwner) }
    }

    private func fixture() async throws -> Fixture {
        let service = MockDiscordClient(messagesPerChannel: 1), voice = CallingVoiceService()
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let controller = VoiceController(service: voice, permission: { true }, makeAudio: { _ in CallingAudio() },
                                         makeDeviceObserver: { _ in VideoTestDeviceObserver() }, defaults: defaults)
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false, sharedVoice: controller)
        await model.bootstrap()
        return Fixture(model: model, service: service, voice: voice, me: try #require(model.currentUser?.id),
                       dm: try #require(model.acceptedPrivateChannels.first { !$0.isGroup }),
                       group: try #require(model.acceptedPrivateChannels.first { $0.isGroup && $0.recipients.count > 1 }))
    }

    private func eventually(_ condition: @MainActor () -> Bool) async throws -> Bool {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        return condition()
    }

    /// Calls the channel and lets Discord report who is being rung.
    private func call(_ channel: PrivateChannel, _ f: Fixture) async throws {
        await f.voice.setRoster([f.me])
        f.model.startPrivateCall(channel)
        try #require(try await eventually { f.model.isRinging(channel.id) })
        #expect(!f.rings, "Discord has not rung anybody yet")
        await f.service.mockSetDMCall(DiscordCall(channelID: channel.id, ringing: channel.recipients.map(\.id)))
        await f.model.refreshDMCalls()
        try #require(try await eventually { f.rings })
    }

    @Test func theCallerHearsItRingUntilItIsAnsweredOrDeclined() async throws {
        let f = try await fixture()
        defer { f.model.voice.stop() }
        try await call(f.dm, f)
        await f.service.mockSetDMCall(DiscordCall(channelID: f.dm.id))
        await f.model.refreshDMCalls()
        #expect(try await eventually { !f.rings })
        #expect(f.model.voice.channel == f.dm.id)
    }

    @Test func hangingUpEndsTheRing() async throws {
        let f = try await fixture()
        try await call(f.dm, f)
        f.model.leavePrivateCall(f.dm.id)
        #expect(try await eventually { !f.rings })
    }

    @Test func theFirstPersonInAGroupEndsTheRing() async throws {
        let f = try await fixture()
        defer { f.model.voice.stop() }
        try await call(f.group, f)
        await f.voice.setRoster([f.me, f.group.recipients[0].id])
        await f.service.mockSetDMCall(DiscordCall(channelID: f.group.id, ringing: [f.group.recipients[1].id]))
        await f.model.refreshDMCalls()
        f.model.voice.refreshParticipants()
        #expect(try await eventually { !f.rings })
        #expect(f.model.isRinging(f.group.id), "the others still ring")
    }

    @Test func aClosedWindowAndADeafenedCallerHearNothing() async throws {
        let f = try await fixture()
        try await call(f.dm, f)
        f.model.voice.setControls(muted: true, deafened: true)
        #expect(try await eventually { !f.rings })
        f.model.voice.setControls(muted: false, deafened: false)
        try #require(try await eventually { f.rings })
        f.model.retireWindow()
        #expect(!f.rings)
    }

    @Test func anIncomingCallDoesNotSoundLikeAnOutgoingOne() async throws {
        let f = try await fixture()
        await f.service.mockSetDMCall(DiscordCall(channelID: f.dm.id, ringing: [f.me]))
        await f.model.refreshDMCalls()
        try await Task.sleep(for: .milliseconds(30))
        #expect(!f.rings)
    }

    @Test func theToneIsOneSecondOnAndFourOff() throws {
        let wav = RingbackTone.wav(), rate = RingbackTone.sampleRate
        #expect(try #require(NSSound(data: wav)).duration == Double(RingbackTone.seconds))
        let samples = wav.dropFirst(44).withUnsafeBytes { raw in
            (0..<raw.count / 2).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
        #expect(samples.count == rate * RingbackTone.seconds)
        #expect(samples[0] == 0 && samples[rate - 1] == 0, "no click at either end")
        #expect(samples[..<rate].contains { $0 > 4_900 })
        #expect(samples[rate...].allSatisfy { $0 == 0 })
    }
}
