import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A voice service whose roster grows on every read, so a test can watch the refresh timer.
private actor GrowingRosterVoiceService: VoiceClientService {
    private var reads = 0
    private var waitsForConnection = false
    func delayConnection() { waitsForConnection = true }
    func completeConnection() { state.phase = "connected" }
    private var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle", muted: false, deafened: false)

    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel
        state.phase = waitsForConnection ? "connecting" : "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {}
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant] {
        reads += 1
        return (0..<reads).map { VoiceParticipant(user: UInt64($0 + 1)) }
    }
    func readCount() -> Int { reads }
}

@MainActor private final class SilentAudio: VoiceAudioDevice {
    var deviceError: String?
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { deviceError }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

@MainActor @Suite struct VoiceSpeakingTests {
    private func voiceChannel(_ mock: MockDiscordClient) async throws -> (guild: Snowflake, channel: Snowflake)? {
        for node in try await mock.guilds() {
            guard case .guild(let guild) = node,
                  let channel = try await mock.channels(guild: guild.id).first(where: { $0.kind == .voice }) else { continue }
            return (guild.id, channel.id)
        }
        return nil
    }

    @Test func mockSeedsOneSpeakerAndOneSoundboard() async throws {
        let mock = MockDiscordClient()
        guard let target = try await voiceChannel(mock) else { Issue.record("mock account has no voice channel"); return }

        let participants = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(participants.count == 2)
        #expect(participants.filter(\.speaking).count == 1)
        #expect(participants.filter(\.speakingSoundboard).count == 1)
        #expect(participants.contains { $0.speaking && !$0.speakingSoundboard })
        #expect(participants.contains { $0.speakingSoundboard && !$0.speaking })
    }

    @Test func coreProjectionMapsBothSpeakingFlags() {
        let view = VoiceStateView(userId: 42, channelId: 7, guildId: 1, sessionId: "session",
                                  mute: true, deaf: false, selfMute: true, selfDeaf: false,
                                  suppress: true, requestToSpeak: nil, speaking: true, speakingSoundboard: true,
                                  selfVideo: false, selfStream: false)
        let participant = CoreDiscordClient.voiceParticipant(view)
        #expect(participant.user == 42)
        #expect(participant.muted)
        #expect(!participant.deafened)
        #expect(participant.selfMuted)
        #expect(!participant.selfDeafened)
        #expect(participant.suppressed)
        #expect(participant.speaking)
        #expect(participant.speakingSoundboard)
    }

    @Test func participantWithoutSpeakingFlagsIsSilent() {
        let participant = VoiceParticipant(user: 5)
        #expect(!participant.speaking)
        #expect(!participant.speakingSoundboard)

        let view = VoiceStateView(userId: 5, channelId: nil, guildId: nil, sessionId: nil,
                                  mute: nil, deaf: nil, selfMute: nil, selfDeaf: nil, suppress: nil,
                                  requestToSpeak: nil, speaking: false, speakingSoundboard: false,
                                  selfVideo: false, selfStream: false)
        let projected = CoreDiscordClient.voiceParticipant(view)
        #expect(!projected.speaking)
        #expect(!projected.speakingSoundboard)
    }

    @Test func mockToggleChangesSpeaking() async throws {
        let mock = MockDiscordClient()
        guard let target = try await voiceChannel(mock) else { Issue.record("mock account has no voice channel"); return }
        let seeded = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        guard let speaker = seeded.first(where: { $0.speaking }) else { Issue.record("no seeded speaker"); return }

        await mock.mockSetSpeaking(channel: target.channel, user: speaker.user, speaking: false)
        let quiet = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(quiet.first { $0.user == speaker.user }?.speaking == false)

        await mock.mockSetSpeaking(channel: target.channel, user: speaker.user, speaking: true)
        let loud = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(loud.first { $0.user == speaker.user }?.speaking == true)

        await mock.mockSetSpeaking(channel: target.channel, user: speaker.user, speaking: false, soundboard: true)
        let soundboard = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(soundboard.first { $0.user == speaker.user }?.speakingSoundboard == true)
        #expect(soundboard.first { $0.user == speaker.user }?.speaking == false)
    }

    @Test func outgoingCallSignalsOnlyAfterTheMediaConnectionIsReady() async throws {
        let service = GrowingRosterVoiceService()
        await service.delayConnection()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in SilentAudio() })
        defer { controller.stop() }
        var events = 0
        controller.join(guild: 0, channel: 22, name: "DM") { events += 1 }
        for _ in 0..<120 where controller.phase != "connecting" { try await Task.sleep(for: .milliseconds(5)) }
        #expect(controller.phase == "connecting")
        #expect(events == 0)
        await service.completeConnection()
        for _ in 0..<120 where events == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(events == 1)
        try await Task.sleep(for: .milliseconds(230))
        #expect(events == 1)
    }

    @Test func stopCancelsTheRefreshTimer() async throws {
        let service = GrowingRosterVoiceService()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in SilentAudio() })

        controller.join(guild: 1, channel: 2, name: "Lounge")
        for _ in 0..<100 where controller.participants.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(controller.isPollingParticipants)

        let before = await service.readCount()
        try await Task.sleep(for: .milliseconds(1300))
        #expect(await service.readCount() > before)

        controller.stop()
        #expect(!controller.isPollingParticipants)
        #expect(controller.participants.isEmpty)

        // A refresh already in flight when the call ended may still land, so settle before counting.
        let settleDeadline = ContinuousClock.now + .seconds(60)
        var afterStop = await service.readCount()
        while true {
            try await Task.sleep(for: .milliseconds(500))
            let count = await service.readCount()
            if count == afterStop { break }
            afterStop = count
            try #require(ContinuousClock.now < settleDeadline, "The refresh timer kept reading after stop")
        }
        try await Task.sleep(for: .milliseconds(1300))
        #expect(await service.readCount() == afterStop)
        #expect(controller.participants.isEmpty)
    }
}
