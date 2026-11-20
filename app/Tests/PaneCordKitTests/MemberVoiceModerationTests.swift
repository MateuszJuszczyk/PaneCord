import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose voice moderation always fails, so the model's error path is reachable.
private struct VoiceFailingService: DiscordClientService {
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
    func setMemberVoiceState(guild: Snowflake, user: Snowflake, mute: Bool?, deaf: Bool?) async throws -> Member {
        throw DiscordServiceError.sendFailed("voice moderation unavailable")
    }
}

@MainActor @Suite struct MemberVoiceModerationTests {
    private func guildChannel(_ model: AppModel) -> (guild: Snowflake, channel: Snowflake)? {
        for node in model.guildNodes {
            guard case .guild(let guild) = node,
                  let channel = model.channelsByGuild[guild.id]?.first(where: { $0.kind == .text }) else { continue }
            return (guild.id, channel.id)
        }
        return nil
    }

    @Test func mockRoundTripsAVoiceStateCall() async throws {
        let mock = MockDiscordClient()
        let me = try await mock.currentUser()
        guard let guild = try await mock.guilds().flatMap(\.allGuilds).first else {
            Issue.record("mock account has no guild")
            return
        }
        guard let target = try await mock.members(guild: guild.id).first(where: { $0.id != me.id }) else {
            Issue.record("mock guild has no other member")
            return
        }

        let returned = try await mock.setMemberVoiceState(guild: guild.id, user: target.id, mute: true, deaf: nil)
        #expect(returned.id == target.id)
        #expect(returned.isServerMuted == true)
        let muted = await mock.mockVoiceState(target.id)
        #expect(muted?.mute == true)
        #expect(muted?.deaf == nil)

        _ = try await mock.setMemberVoiceState(guild: guild.id, user: target.id, mute: nil, deaf: true)
        let deafened = await mock.mockVoiceState(target.id)
        #expect(deafened?.mute == true)
        #expect(deafened?.deaf == true)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.setMemberVoiceState(guild: guild.id, user: 0, mute: true, deaf: nil)
        }
    }

    @Test func voiceStateAppliesThroughTheModel() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let member = model.membersByGuild[target.guild]?.first(where: { $0.id != model.currentUser?.id }) else {
            Issue.record("mock guild has no other member")
            return
        }

        #expect(await model.setMemberVoiceState(member, mute: true, deaf: nil))
        #expect(model.memberLoadError == nil)
        let muted = await mock.mockVoiceState(member.id)
        #expect(muted?.mute == true)
        #expect(muted?.deaf == nil)

        #expect(await model.setMemberVoiceState(member, mute: nil, deaf: true))
        #expect(model.memberLoadError == nil)
        let deafened = await mock.mockVoiceState(member.id)
        // A deaf-only call must not clear the mute that is already applied.
        #expect(deafened?.mute == true)
        #expect(deafened?.deaf == true)
    }

    @Test func removalClearsTheFlagWithoutTouchingTheOther() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let member = model.membersByGuild[target.guild]?.first(where: { $0.id != model.currentUser?.id }) else {
            Issue.record("mock guild has no other member")
            return
        }

        #expect(await model.setMemberVoiceState(member, mute: true, deaf: nil))
        #expect(await model.setMemberVoiceState(member, mute: false, deaf: nil))
        let unmuted = await mock.mockVoiceState(member.id)
        #expect(unmuted?.mute == false)
        #expect(unmuted?.deaf == nil)

        #expect(await model.setMemberVoiceState(member, mute: nil, deaf: true))
        #expect(await model.setMemberVoiceState(member, mute: nil, deaf: false))
        let undeafened = await mock.mockVoiceState(member.id)
        // The mute was cleared earlier and stays cleared; only the deafen flag moved.
        #expect(undeafened?.mute == false)
        #expect(undeafened?.deaf == false)
    }

    @Test func selfAndOutsideAGuildAreRefused() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let own = model.currentUser else { Issue.record("mock account has no user"); return }

        let selfMember = Member(user: own, roles: [])
        #expect(await model.setMemberVoiceState(selfMember, mute: true, deaf: nil) == false)
        let stranger = Member(user: User(id: 0, username: "x", displayName: "X", avatarHue: 0), roles: [])
        #expect(await model.setMemberVoiceState(stranger, mute: true, deaf: nil) == false)

        guard let other = model.membersByGuild[target.guild]?.first(where: { $0.id != own.id }) else {
            Issue.record("mock guild has no other member")
            return
        }
        guard let direct = model.privateChannels.first else { Issue.record("mock account has no DM"); return }
        await model.open(channel: direct.id, loadHistory: false)
        #expect(await model.setMemberVoiceState(other, mute: true, deaf: nil) == false)
        #expect(await mock.mockVoiceState(other.id) == nil)
    }

    @Test func serviceFailureSurfacesMemberLoadError() async {
        let model = AppModel(service: VoiceFailingService(), persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let member = model.membersByGuild[target.guild]?.first(where: { $0.id != model.currentUser?.id }) else {
            Issue.record("mock guild has no other member")
            return
        }

        #expect(await model.setMemberVoiceState(member, mute: true, deaf: nil) == false)
        #expect(model.memberLoadError != nil)
    }
}

/// The member menu decides which voice actions to offer from these flags, so the mock has to
/// report the state it just applied.
@Test func appliedVoiceStateIsVisibleOnTheReturnedMember() async throws {
    let mock = MockDiscordClient()
    let me = try await mock.currentUser()
    guard let guild = try await mock.guilds().flatMap(\.allGuilds).first else {
        Issue.record("mock account has no guild")
        return
    }
    guard let target = try await mock.members(guild: guild.id).first(where: { $0.id != me.id }) else {
        Issue.record("mock guild has no other member")
        return
    }
    #expect(target.isServerMuted == false)
    #expect(target.isServerDeafened == false)

    let muted = try await mock.setMemberVoiceState(guild: guild.id, user: target.id, mute: true, deaf: nil)
    #expect(muted.isServerMuted == true)
    #expect(muted.isServerDeafened == false)

    let deafened = try await mock.setMemberVoiceState(guild: guild.id, user: target.id, mute: nil, deaf: true)
    #expect(deafened.isServerMuted == true)
    #expect(deafened.isServerDeafened == true)

    let cleared = try await mock.setMemberVoiceState(guild: guild.id, user: target.id, mute: false, deaf: false)
    #expect(cleared.isServerMuted == false)
    #expect(cleared.isServerDeafened == false)
}

/// Moving a member between voice channels is a member patch, so it is checked against the
/// mock's recorded channel rather than against a live account.
@MainActor @Suite struct MemberVoiceMoveTests {
    private func guildChannel(_ model: AppModel) -> (guild: Snowflake, channel: Snowflake)? {
        for node in model.guildNodes {
            guard case .guild(let guild) = node,
                  let channel = model.channelsByGuild[guild.id]?.first(where: { $0.kind == .text }) else { continue }
            return (guild.id, channel.id)
        }
        return nil
    }

    @Test func mockRecordsTheChannelAndTheDisconnect() async throws {
        let mock = MockDiscordClient()
        let me = try await mock.currentUser()
        guard let guild = try await mock.guilds().flatMap(\.allGuilds).first else {
            Issue.record("mock account has no guild")
            return
        }
        guard let target = try await mock.members(guild: guild.id).first(where: { $0.id != me.id }) else {
            Issue.record("mock guild has no other member")
            return
        }
        guard let voice = try await mock.channels(guild: guild.id).first(where: { $0.kind == .voice }) else {
            Issue.record("mock guild has no voice channel")
            return
        }

        let moved = try await mock.moveMemberVoice(guild: guild.id, user: target.id, channel: voice.id)
        #expect(moved.id == target.id)
        #expect(await mock.mockVoiceChannel(target.id) == voice.id)

        _ = try await mock.moveMemberVoice(guild: guild.id, user: target.id, channel: nil)
        #expect(await mock.mockVoiceChannel(target.id) == nil)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.moveMemberVoice(guild: guild.id, user: target.id, channel: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.moveMemberVoice(guild: guild.id, user: 0, channel: voice.id)
        }
    }

    @Test func theModelMovesAMemberAndOffersTheVoiceChannels() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let member = model.membersByGuild[target.guild]?.first(where: { $0.id != model.currentUser?.id }) else {
            Issue.record("mock guild has no other member")
            return
        }
        let targets = model.voiceChannels(guild: target.guild)
        guard let voice = targets.first else { Issue.record("mock guild has no voice channel"); return }
        // Only voice and stage channels are move targets, in rail order.
        #expect(targets.allSatisfy { $0.kind == .voice || $0.kind == .stage })
        #expect(targets.map(\.position) == targets.map(\.position).sorted())

        #expect(await model.moveMemberVoice(member, to: voice.id))
        #expect(model.memberLoadError == nil)
        #expect(await mock.mockVoiceChannel(member.id) == voice.id)

        #expect(await model.moveMemberVoice(member, to: nil))
        #expect(await mock.mockVoiceChannel(member.id) == nil)
    }

    @Test func selfAndOutsideAGuildAreRefused() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let own = model.currentUser else { Issue.record("mock account has no user"); return }
        guard let voice = model.voiceChannels(guild: target.guild).first else {
            Issue.record("mock guild has no voice channel")
            return
        }

        #expect(await model.moveMemberVoice(Member(user: own, roles: []), to: voice.id) == false)
        guard let other = model.membersByGuild[target.guild]?.first(where: { $0.id != own.id }) else {
            Issue.record("mock guild has no other member")
            return
        }
        guard let direct = model.privateChannels.first else { Issue.record("mock account has no DM"); return }
        await model.open(channel: direct.id, loadHistory: false)
        #expect(await model.moveMemberVoice(other, to: voice.id) == false)
        #expect(await mock.mockVoiceChannel(other.id) == nil)
    }
}
