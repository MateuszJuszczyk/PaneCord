import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A voice service whose roster can be made to fail, so the controller's silent refresh is reachable.
private actor RosterVoiceService: VoiceClientService {
    private var roster: [VoiceParticipant]
    private var fails = false
    private var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle", muted: false, deafened: false)

    init(roster: [VoiceParticipant]) { self.roster = roster }

    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel; state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {}
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant] {
        if fails { throw DiscordServiceError.unknownChannel }
        return roster
    }
    func setFails(_ value: Bool) { fails = value }
}

@MainActor private final class RosterAudio: VoiceAudioDevice {
    var deviceError: String?
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { deviceError }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

@MainActor @Suite struct VoiceParticipantTests {
    private func voiceChannel(_ mock: MockDiscordClient) async throws -> (guild: Snowflake, channel: Snowflake)? {
        for node in try await mock.guilds() {
            guard case .guild(let guild) = node,
                  let channel = try await mock.channels(guild: guild.id).first(where: { $0.kind == .voice }) else { continue }
            return (guild.id, channel.id)
        }
        return nil
    }

    @Test func mockReturnsSeededParticipants() async throws {
        let mock = MockDiscordClient()
        guard let target = try await voiceChannel(mock) else { Issue.record("mock account has no voice channel"); return }

        let participants = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(participants.count == 2)
        #expect(participants[0].muted)
        #expect(!participants[0].selfMuted)
        #expect(participants[1].selfMuted)
        #expect(participants[1].selfDeafened)
        #expect(Set(participants.map(\.user)).count == 2)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.voiceParticipants(guild: target.guild, channel: 0)
        }
    }

    @Test func mockJoinAndLeaveChangeTheList() async throws {
        let mock = MockDiscordClient()
        guard let target = try await voiceChannel(mock) else { Issue.record("mock account has no voice channel"); return }
        let seeded = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        guard let newcomer = try await mock.members(guild: target.guild).first(where: { member in
            !seeded.contains { $0.user == member.id }
        }) else { Issue.record("mock guild has no other member"); return }

        await mock.mockJoinVoice(channel: target.channel, user: newcomer.id)
        let joined = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(joined.count == 3)
        #expect(joined.contains { $0.user == newcomer.id })

        await mock.mockLeaveVoice(channel: target.channel, user: seeded[0].user)
        let left = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(left.count == 2)
        #expect(!left.contains { $0.user == seeded[0].user })
    }

    @Test func joinLoadsTheRosterAndLeaveClearsIt() async throws {
        let roster = [VoiceParticipant(user: 11, muted: true), VoiceParticipant(user: 12, selfDeafened: true)]
        let service = RosterVoiceService(roster: roster)
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in RosterAudio() })

        controller.join(guild: 1, channel: 2, name: "Lounge")
        for _ in 0..<100 where controller.participants.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(controller.participants == roster)
        #expect(controller.error == nil)

        controller.stop()
        #expect(controller.participants.isEmpty)
        #expect(!controller.isActive)
    }

    @Test func failedRefreshKeepsThePreviousList() async throws {
        let roster = [VoiceParticipant(user: 11, muted: true), VoiceParticipant(user: 12, suppressed: true)]
        let service = RosterVoiceService(roster: roster)
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in RosterAudio() })

        controller.join(guild: 1, channel: 2, name: "Lounge")
        for _ in 0..<100 where controller.participants.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(controller.participants == roster)

        await service.setFails(true)
        controller.refreshParticipants()
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.participants == roster)
        #expect(controller.error == nil)
        #expect(controller.isActive)
    }

    @Test func mockSeedsOneCameraAndOneScreenShare() async throws {
        let mock = MockDiscordClient()
        guard let target = try await voiceChannel(mock) else { Issue.record("mock account has no voice channel"); return }
        let participants = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(participants.filter(\.cameraOn).count == 1)
        #expect(participants.filter(\.streaming).count == 1)
        #expect(participants.contains { $0.cameraOn && !$0.streaming })
        #expect(participants.contains { $0.streaming && !$0.cameraOn })
    }

    @Test func coreProjectionCarriesTheCameraAndStreamFlags() {
        let view = VoiceStateView(userId: 42, channelId: 7, guildId: 1, sessionId: "session",
                                  mute: nil, deaf: nil, selfMute: nil, selfDeaf: nil, suppress: nil,
                                  requestToSpeak: nil, speaking: false, speakingSoundboard: false,
                                  selfVideo: true, selfStream: true)
        let participant = CoreDiscordClient.voiceParticipant(view)
        #expect(participant.cameraOn)
        #expect(participant.streaming)
    }

    @Test func participantWithoutVideoFlagsIsNeitherCameraNorStream() {
        let participant = VoiceParticipant(user: 5)
        #expect(!participant.cameraOn)
        #expect(!participant.streaming)
    }

    @Test func aLiveStreamMarksTheParticipantEvenWithoutTheVoiceStateFlag() {
        func view(_ user: UInt64, stream: Bool) -> VoiceStateView {
            VoiceStateView(userId: user, channelId: 7, guildId: nil, sessionId: "session",
                           mute: nil, deaf: nil, selfMute: nil, selfDeaf: nil, suppress: nil,
                           requestToSpeak: nil, speaking: false, speakingSoundboard: false,
                           selfVideo: false, selfStream: stream)
        }
        func stream(_ user: UInt64, viewers: UInt64?, paused: Bool?) -> StreamView {
            StreamView(streamKey: "guild:1:7:\(user)", guildId: 1, channelId: 7, userId: user,
                       viewerCount: viewers, paused: paused)
        }
        let participants = CoreDiscordClient.voiceParticipants(
            [view(1, stream: false), view(2, stream: false), view(3, stream: true)],
            streams: [stream(1, viewers: 4, paused: nil)])
        #expect(participants.map(\.streaming) == [true, false, true])
        #expect(participants.allSatisfy { !$0.cameraOn })
        // The count reaches the participant the stream names, and only that one.
        #expect(participants.map(\.streamViewers) == [4, nil, nil])
        #expect(participants.allSatisfy { !$0.streamPaused })
    }

    @Test func aStreamWithoutACountLeavesTheCountUnknownRatherThanZero() {
        func view(_ user: UInt64) -> VoiceStateView {
            VoiceStateView(userId: user, channelId: 7, guildId: nil, sessionId: "session",
                           mute: nil, deaf: nil, selfMute: nil, selfDeaf: nil, suppress: nil,
                           requestToSpeak: nil, speaking: false, speakingSoundboard: false,
                           selfVideo: false, selfStream: false)
        }
        let participants = CoreDiscordClient.voiceParticipants(
            [view(1)],
            streams: [StreamView(streamKey: "guild:1:7:1", guildId: 1, channelId: 7, userId: 1,
                                 viewerCount: nil, paused: nil)])
        #expect(participants[0].streaming)
        #expect(participants[0].streamViewers == nil)
        #expect(!participants[0].streamPaused)
    }

    @Test func aPausedStreamIsReportedOnTheParticipant() {
        func view(_ user: UInt64) -> VoiceStateView {
            VoiceStateView(userId: user, channelId: 7, guildId: nil, sessionId: "session",
                           mute: nil, deaf: nil, selfMute: nil, selfDeaf: nil, suppress: nil,
                           requestToSpeak: nil, speaking: false, speakingSoundboard: false,
                           selfVideo: false, selfStream: false)
        }
        let participants = CoreDiscordClient.voiceParticipants(
            [view(1)],
            streams: [StreamView(streamKey: "guild:1:7:1", guildId: 1, channelId: 7, userId: 1,
                                 viewerCount: 2, paused: true)])
        #expect(participants[0].streamPaused)
        #expect(participants[0].streamViewers == 2)
    }

    @Test func aStreamWithNoUserMarksNobody() {
        func view(_ user: UInt64) -> VoiceStateView {
            VoiceStateView(userId: user, channelId: 7, guildId: nil, sessionId: "session",
                           mute: nil, deaf: nil, selfMute: nil, selfDeaf: nil, suppress: nil,
                           requestToSpeak: nil, speaking: false, speakingSoundboard: false,
                           selfVideo: false, selfStream: false)
        }
        let participants = CoreDiscordClient.voiceParticipants(
            [view(1)],
            streams: [StreamView(streamKey: "guild:1:7", guildId: 1, channelId: 7, userId: nil,
                                 viewerCount: 9, paused: false)])
        #expect(participants.allSatisfy { !$0.streaming })
        #expect(participants.allSatisfy { $0.streamViewers == nil })
    }

    @Test func theMockReportsASeededViewerCount() async throws {
        let mock = MockDiscordClient()
        guard let target = try await voiceChannel(mock) else { Issue.record("mock account has no voice channel"); return }
        let seeded = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        let sharer = try #require(seeded.first { $0.streaming })
        #expect(sharer.streamViewers == nil)

        await mock.mockSetStreamViewers(channel: target.channel, user: sharer.user,
                                        viewers: 12, paused: true)
        let updated = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        let row = try #require(updated.first { $0.user == sharer.user })
        #expect(row.streaming)
        #expect(row.streamViewers == 12)
        #expect(row.streamPaused)
    }

    @Test func theAnnouncementNamesTheViewerCountAndThePause() {
        let watching = VoiceParticipant(user: 1, streaming: true, streamViewers: 3)
        #expect(VoiceParticipantAnnouncement.text(name: "Ada", participant: watching)
                == "Ada, screen sharing, 3 watching")
        let paused = VoiceParticipant(user: 2, streaming: true, streamViewers: 0, streamPaused: true)
        #expect(VoiceParticipantAnnouncement.text(name: "Bo", participant: paused)
                == "Bo, screen sharing, 0 watching, stream paused")
    }

    @Test func announcementNamesTheCameraAndTheScreenShare() {
        let camera = VoiceParticipant(user: 1, cameraOn: true)
        #expect(VoiceParticipantAnnouncement.text(name: "Ada", participant: camera) == "Ada, camera on")
        let sharing = VoiceParticipant(user: 2, streaming: true)
        #expect(VoiceParticipantAnnouncement.text(name: "Bo", participant: sharing) == "Bo, screen sharing")
    }
}
