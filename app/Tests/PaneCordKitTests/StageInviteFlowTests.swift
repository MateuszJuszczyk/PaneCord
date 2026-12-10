import Foundation
import Testing
@testable import PaneCordKit

/// The stage role split and the invite handshake: a moderator's unsuppress invites, the
/// invited member accepts (clearing their timestamp) or declines (suppressing
/// themselves), and a raised hand is dismissed by suppressing its owner.
@MainActor @Suite struct StageInviteFlowTests {
    private func stageTarget(_ mock: MockDiscordClient) async throws -> (guild: Snowflake, channel: Snowflake)? {
        for node in try await mock.guilds() {
            guard case .guild(let guild) = node,
                  let channel = try await mock.channels(guild: guild.id).first(where: { $0.kind == .stage }) else { continue }
            return (guild.id, channel.id)
        }
        return nil
    }

    private func bootstrapped(_ mock: MockDiscordClient) async throws -> (model: AppModel, guild: Snowflake, channel: Snowflake)? {
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = try await stageTarget(mock) else { return nil }
        await model.open(channel: target.channel)
        return (model, target.guild, target.channel)
    }

    @Test func rolesReadFromTheTwoVoiceStateFlags() {
        #expect(StageRole(suppressed: false, requestedToSpeak: false) == .speaker)
        #expect(StageRole(suppressed: false, requestedToSpeak: true) == .invited)
        #expect(StageRole(suppressed: true, requestedToSpeak: true) == .raisedHand)
        #expect(StageRole(suppressed: true, requestedToSpeak: false) == .audience)
        #expect(StageRole.speaker.canSpeak)
        #expect(!StageRole.invited.canSpeak)
        #expect(StageRole.raisedHand.isAwaitingDecision)

        let participants = [
            VoiceParticipant(user: 1, suppressed: false),
            VoiceParticipant(user: 2, suppressed: false, requestedToSpeak: true),
            VoiceParticipant(user: 3, suppressed: true, requestedToSpeak: true),
            VoiceParticipant(user: 4, suppressed: true),
        ]
        let groups = StageGroups(participants)
        #expect(groups.speakers.map(\.user) == [1])
        #expect(groups.invited.map(\.user) == [2])
        #expect(groups.raisedHands.map(\.user) == [3])
        #expect(groups.audience.map(\.user) == [4])
        #expect(groups.audienceAll.map(\.user) == [3, 4])
        #expect(groups.role(of: 2) == .invited)
        #expect(groups.role(of: 99) == nil)
    }

    @Test func acceptingAnInviteMakesTheMemberASpeaker() async throws {
        let mock = MockDiscordClient()
        guard let setup = try await bootstrapped(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        guard let me = setup.model.currentUser else { Issue.record("mock account has no user"); return }
        await mock.mockJoinVoice(channel: setup.channel, user: me.id)
        // A moderator invites the signed-in member: unsuppressed with a timestamp.
        try await mock.setVoiceSuppressed(guild: setup.guild, user: me.id, suppressed: false)
        var roster = try await mock.voiceParticipants(guild: setup.guild, channel: setup.channel)
        #expect(roster.first { $0.user == me.id }?.stageRole == .invited)

        await setup.model.acceptSpeakInvite(setup.channel, guild: setup.guild)
        #expect(setup.model.stageError == nil)
        #expect(await mock.mockRequestToSpeak(channel: setup.channel, user: me.id) == nil)
        roster = try await mock.voiceParticipants(guild: setup.guild, channel: setup.channel)
        #expect(roster.first { $0.user == me.id }?.stageRole == .speaker)
    }

    @Test func decliningAnInviteLeavesTheMemberInTheAudience() async throws {
        let mock = MockDiscordClient()
        guard let setup = try await bootstrapped(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        guard let me = setup.model.currentUser else { Issue.record("mock account has no user"); return }
        await mock.mockJoinVoice(channel: setup.channel, user: me.id)
        try await mock.setVoiceSuppressed(guild: setup.guild, user: me.id, suppressed: false)

        await setup.model.declineSpeakInvite(setup.channel, guild: setup.guild)
        #expect(setup.model.stageError == nil)
        #expect(await mock.mockSuppressed(channel: setup.channel, user: me.id) == true)
        #expect(await mock.mockRequestToSpeak(channel: setup.channel, user: me.id) == nil)
        let roster = try await mock.voiceParticipants(guild: setup.guild, channel: setup.channel)
        #expect(roster.first { $0.user == me.id }?.stageRole == .audience)
    }

    @Test func dismissingARequestTakesTheHandDown() async throws {
        let mock = MockDiscordClient()
        guard let setup = try await bootstrapped(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        let seeded = try await mock.voiceParticipants(guild: setup.guild, channel: setup.channel)
        guard let hand = seeded.first else { Issue.record("stage channel has no roster"); return }
        try await mock.setVoiceSuppressed(guild: setup.guild, user: hand.user, suppressed: true)
        try await mock.requestToSpeak(guild: setup.guild, channel: setup.channel,
                                      user: hand.user, timestamp: Date())
        var roster = try await mock.voiceParticipants(guild: setup.guild, channel: setup.channel)
        #expect(roster.first { $0.user == hand.user }?.stageRole == .raisedHand)

        await setup.model.dismissSpeakRequest(guild: setup.guild, user: hand.user)
        #expect(setup.model.stageError == nil)
        #expect(await mock.mockRequestToSpeak(channel: setup.channel, user: hand.user) == nil)
        roster = try await mock.voiceParticipants(guild: setup.guild, channel: setup.channel)
        #expect(roster.first { $0.user == hand.user }?.stageRole == .audience)
    }

    @Test func aModeratorBecomesASpeakerAndLeavesAgain() async throws {
        let mock = MockDiscordClient()
        guard let setup = try await bootstrapped(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        guard let me = setup.model.currentUser else { Issue.record("mock account has no user"); return }
        await mock.mockJoinVoice(channel: setup.channel, user: me.id)
        try await mock.setVoiceSuppressed(guild: setup.guild, user: me.id, suppressed: true)

        await setup.model.becomeSpeaker(guild: setup.guild)
        #expect(setup.model.stageError == nil)
        var roster = try await mock.voiceParticipants(guild: setup.guild, channel: setup.channel)
        #expect(roster.first { $0.user == me.id }?.stageRole == .speaker)

        await setup.model.leaveStageAsSpeaker(guild: setup.guild)
        #expect(setup.model.stageError == nil)
        roster = try await mock.voiceParticipants(guild: setup.guild, channel: setup.channel)
        #expect(roster.first { $0.user == me.id }?.stageRole == .audience)
    }
}
