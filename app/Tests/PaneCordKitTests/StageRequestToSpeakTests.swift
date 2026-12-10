import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose request-to-speak always fails, so the model's error path is reachable.
private struct StageFailingService: DiscordClientService {
    private let base = MockDiscordClient()

    init() {}

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func requestToSpeak(guild: Snowflake, channel: Snowflake, user: Snowflake?,
                        timestamp: Date?) async throws {
        throw DiscordServiceError.sendFailed("request to speak unavailable")
    }
}

@MainActor @Suite struct StageRequestToSpeakTests {
    private func stageChannel(_ mock: MockDiscordClient) async throws -> (guild: Snowflake, channel: Snowflake)? {
        for node in try await mock.guilds() {
            guard case .guild(let guild) = node,
                  let channel = try await mock.channels(guild: guild.id).first(where: { $0.kind == .stage }) else { continue }
            return (guild.id, channel.id)
        }
        return nil
    }

    /// A bootstrapped model on the failing service, opened on the mock's stage channel.
    private func failingModel() async throws -> (model: AppModel, guild: Snowflake, channel: Snowflake)? {
        let model = AppModel(service: StageFailingService(), persistsAppearance: false)
        await model.bootstrap()
        guard let target = try await stageChannel(MockDiscordClient()) else { return nil }
        await model.open(channel: target.channel)
        return (model, target.guild, target.channel)
    }

    @Test func mockRoundTripsARequestAndAWithdrawal() async throws {
        let mock = MockDiscordClient()
        guard let target = try await stageChannel(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        let me = try await mock.currentUser()
        await mock.mockJoinVoice(channel: target.channel, user: me.id)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)

        try await mock.requestToSpeak(guild: target.guild, channel: target.channel,
                                      user: nil, timestamp: stamp)
        #expect(await mock.mockRequestToSpeak(channel: target.channel, user: me.id) == stamp)
        let asked = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(asked.first { $0.user == me.id }?.requestedToSpeak == true)

        try await mock.requestToSpeak(guild: target.guild, channel: target.channel,
                                      user: nil, timestamp: nil)
        #expect(await mock.mockRequestToSpeak(channel: target.channel, user: me.id) == nil)
        let withdrawn = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(withdrawn.first { $0.user == me.id }?.requestedToSpeak == false)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.requestToSpeak(guild: target.guild, channel: 0, user: nil, timestamp: stamp)
        }
    }

    @Test func requestAndWithdrawalApplyThroughTheModel() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = try await stageChannel(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        await model.open(channel: target.channel)
        guard let me = model.currentUser else { Issue.record("mock account has no user"); return }
        await mock.mockJoinVoice(channel: target.channel, user: me.id)

        await model.requestToSpeak(target.channel, guild: target.guild)
        #expect(model.stageError == nil)
        #expect(await mock.mockRequestToSpeak(channel: target.channel, user: me.id) != nil)

        await model.withdrawRequestToSpeak(target.channel, guild: target.guild)
        #expect(model.stageError == nil)
        #expect(await mock.mockRequestToSpeak(channel: target.channel, user: me.id) == nil)
    }

    @Test func theRequesterListHoldsOnlyTheMembersWhoAsked() async throws {
        let mock = MockDiscordClient()
        guard let target = try await stageChannel(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        let seeded = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        guard seeded.count >= 2 else { Issue.record("stage channel has no seeded roster"); return }
        #expect(seeded.allSatisfy { !$0.requestedToSpeak })
        let (first, second) = (seeded[0].user, seeded[1].user)

        for user in [first, second] {
            try await mock.requestToSpeak(guild: target.guild, channel: target.channel,
                                          user: user, timestamp: Date())
        }
        let asked = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(asked.filter(\.requestedToSpeak).map(\.user) == [first, second])

        // Granting one member the microphone leaves the other request in place.
        try await mock.requestToSpeak(guild: target.guild, channel: target.channel,
                                      user: first, timestamp: nil)
        let granted = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(granted.filter(\.requestedToSpeak).map(\.user) == [second])
    }

    @Test func theInviteActionNeedsMuteMembers() async throws {
        let mock = MockDiscordClient()
        guard let target = try await stageChannel(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        let plain = AppModel(service: mock, persistsAppearance: false)
        await plain.bootstrap()
        await plain.open(channel: target.channel)
        #expect(await plain.canInviteToSpeak(channel: target.channel) == false)
        #expect(await plain.canInviteToSpeak(channel: 0) == false)

        await mock.mockGrantMuteMembers(guild: target.guild)
        let moderator = AppModel(service: mock, persistsAppearance: false)
        await moderator.bootstrap()
        await moderator.open(channel: target.channel)
        #expect(await moderator.canInviteToSpeak(channel: target.channel))
    }

    @Test func aFailedRequestSurfacesStageError() async throws {
        guard let setup = try await failingModel() else {
            Issue.record("mock account has no stage channel")
            return
        }
        await setup.model.requestToSpeak(setup.channel, guild: setup.guild)
        #expect(setup.model.stageError != nil)
    }

    @Test func aFailedWithdrawalSurfacesStageError() async throws {
        guard let setup = try await failingModel() else {
            Issue.record("mock account has no stage channel")
            return
        }
        await setup.model.withdrawRequestToSpeak(setup.channel, guild: setup.guild)
        #expect(setup.model.stageError != nil)
    }

    @Test func aFailedInviteSurfacesStageError() async throws {
        guard let setup = try await failingModel() else {
            Issue.record("mock account has no stage channel")
            return
        }
        await setup.model.inviteToSpeak(setup.channel, guild: setup.guild, user: 2)
        #expect(setup.model.stageError != nil)
    }

    @Test func aZeroChannelIsRefusedBeforeTheService() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = try await stageChannel(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        await model.open(channel: target.channel)
        guard let me = model.currentUser else { Issue.record("mock account has no user"); return }
        await mock.mockJoinVoice(channel: target.channel, user: me.id)

        await model.requestToSpeak(0, guild: target.guild)
        #expect(model.stageError != nil)
        #expect(await mock.mockRequestToSpeak(channel: target.channel, user: me.id) == nil)
    }

    @Test func invitingAMemberInvitesThemToSpeak() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = try await stageChannel(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        await model.open(channel: target.channel)
        let seeded = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        guard let requester = seeded.first else { Issue.record("stage channel has no roster"); return }
        // Start from the audience with a raised hand, the state a moderator invites from.
        try await mock.setVoiceSuppressed(guild: target.guild, user: requester.user, suppressed: true)
        try await mock.requestToSpeak(guild: target.guild, channel: target.channel,
                                      user: requester.user, timestamp: Date())
        let raised = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(raised.first { $0.user == requester.user }?.stageRole == .raisedHand)

        await model.inviteToSpeak(target.channel, guild: target.guild, user: requester.user)
        #expect(model.stageError == nil)
        // Discord's invite is the unsuppress alone: it sets the member's request
        // timestamp, and they become a speaker only when they accept it. The mock
        // stamps the invitation the same way, so the member reads as invited, not
        // already speaking.
        #expect(await mock.mockSuppressed(channel: target.channel, user: requester.user) == false)
        #expect(await mock.mockRequestToSpeak(channel: target.channel, user: requester.user) != nil)
        let roster = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(roster.first { $0.user == requester.user }?.stageRole == .invited)
        #expect(roster.first { $0.user == requester.user }?.stageRole.canSpeak == false)
    }

    @Test func aSpeakerIsMovedBackIntoTheAudience() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = try await stageChannel(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        await model.open(channel: target.channel)
        let seeded = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        guard let speaker = seeded.first else { Issue.record("stage channel has no roster"); return }

        await model.moveToAudience(guild: target.guild, user: speaker.user)
        #expect(model.stageError == nil)
        #expect(await mock.mockSuppressed(channel: target.channel, user: speaker.user) == true)
        let roster = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        #expect(roster.first { $0.user == speaker.user }?.suppressed == true)
    }

    @Test func movingAZeroUserIsRefusedBeforeTheService() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = try await stageChannel(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        await model.open(channel: target.channel)
        await model.moveToAudience(guild: target.guild, user: 0)
        #expect(model.stageError != nil)
    }

    @Test func aZeroUserIsRefusedBeforeTheService() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = try await stageChannel(mock) else {
            Issue.record("mock account has no stage channel")
            return
        }
        await model.open(channel: target.channel)
        let seeded = try await mock.voiceParticipants(guild: target.guild, channel: target.channel)
        guard let requester = seeded.first else { Issue.record("stage channel has no roster"); return }
        try await mock.requestToSpeak(guild: target.guild, channel: target.channel,
                                      user: requester.user, timestamp: Date())

        await model.inviteToSpeak(target.channel, guild: target.guild, user: 0)
        #expect(model.stageError != nil)
        #expect(await mock.mockRequestToSpeak(channel: target.channel, user: requester.user) != nil)
    }
}
