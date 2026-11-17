import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose member edits always fail, so the model's error path is reachable.
private struct RoleAssignFailingService: DiscordClientService {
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
    func guildRoles(guild: Snowflake) async throws -> [Role] { try await base.guildRoles(guild: guild) }
    func modifyGuildMember(guild: Snowflake, user: Snowflake, nick: String?, clearNick: Bool, roles: [Snowflake]?) async throws -> Member {
        throw DiscordServiceError.sendFailed("member edits unavailable")
    }
}

@MainActor @Suite struct MemberRoleAssignmentTests {
    private func guildChannel(_ model: AppModel) -> (guild: Snowflake, channel: Snowflake)? {
        for node in model.guildNodes {
            guard case .guild(let guild) = node,
                  let channel = model.channelsByGuild[guild.id]?.first(where: { $0.kind == .text }) else { continue }
            return (guild.id, channel.id)
        }
        return nil
    }

    @Test func mockRoundTripsAddingAndRemovingARole() async throws {
        let mock = MockDiscordClient()
        let me = try await mock.currentUser()
        let guild = try #require(try await mock.guilds().flatMap(\.allGuilds).first)
        let roles = try await mock.guildRoles(guild: guild.id)
        let target = try #require(try await mock.members(guild: guild.id).first { $0.id != me.id })
        let role = try #require(roles.first { candidate in
            candidate.id != guild.id && !candidate.isManaged && !target.roles.contains { $0.id == candidate.id }
        })

        let added = try await mock.modifyGuildMember(guild: guild.id, user: target.id, nick: nil, clearNick: false,
                                                     roles: target.roles.map(\.id) + [role.id])
        #expect(added.roles.contains { $0.id == role.id })

        let removed = try await mock.modifyGuildMember(guild: guild.id, user: target.id, nick: nil, clearNick: false,
                                                       roles: target.roles.map(\.id))
        #expect(!removed.roles.contains { $0.id == role.id })
    }

    @Test func assignableRolesExcludeEveryoneAndManagedRoles() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)

        let assignable = model.assignableRoles(guild: target.guild)
        #expect(!assignable.isEmpty)
        #expect(!assignable.contains { $0.id == target.guild })
        #expect(!assignable.contains { $0.isManaged })
        #expect(!assignable.contains { $0.name == "@everyone" })
    }

    @Test func assignmentUpdatesTheCachedMember() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let member = model.membersByGuild[target.guild]?.first(where: { $0.id != model.currentUser?.id }),
              let role = model.assignableRoles(guild: target.guild).first(where: { candidate in
                  !member.roles.contains { $0.id == candidate.id }
              }) else {
            Issue.record("mock guild has no assignable role for another member")
            return
        }

        #expect(await model.setMemberRoles(member, roles: member.roles.map(\.id) + [role.id]))
        #expect(model.memberLoadError == nil)
        #expect(model.membersByGuild[target.guild]?.first { $0.id == member.id }?.roles.contains { $0.id == role.id } == true)
    }

    @Test func selfAndOutsideGuildAreRefused() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        guard let own = model.currentUser else { Issue.record("mock account has no user"); return }
        let selfMember = Member(user: own, roles: [])

        // Still in the home scope, so there is no guild to edit.
        #expect(await model.setMemberRoles(selfMember, roles: []) == false)

        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        #expect(await model.setMemberRoles(selfMember, roles: []) == false)
        #expect(model.memberLoadError == nil)
    }

    @Test func serviceFailureSurfacesMemberLoadError() async {
        let model = AppModel(service: RoleAssignFailingService(), persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let member = model.membersByGuild[target.guild]?.first(where: { $0.id != model.currentUser?.id }) else {
            Issue.record("mock guild has no other member")
            return
        }

        #expect(await model.setMemberRoles(member, roles: []) == false)
        #expect(model.memberLoadError != nil)
    }
}
