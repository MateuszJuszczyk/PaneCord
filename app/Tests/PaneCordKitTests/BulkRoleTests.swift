import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose role writes fail for a chosen set of members, so the bulk path's
/// partial-failure reporting is reachable without a second service implementation.
private actor RoleFailingService: DiscordClientService {
    private let base = MockDiscordClient()
    private var refused: Set<Snowflake> = []

    func refuse(_ users: Set<Snowflake>) { refused = users }

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func guildRoles(guild: Snowflake) async throws -> [Role] { try await base.guildRoles(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func addGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws {
        if refused.contains(user) { throw DiscordServiceError.sendFailed("role refused") }
        try await base.addGuildMemberRole(guild: guild, user: user, role: role)
    }
    func removeGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws {
        if refused.contains(user) { throw DiscordServiceError.sendFailed("role refused") }
        try await base.removeGuildMemberRole(guild: guild, user: user, role: role)
    }
}

private func firstGuild(_ service: DiscordClientService) async throws -> Snowflake {
    try #require(try await service.guilds().first?.allGuilds.first?.id)
}

/// A model already scoped to the first guild, with its member list and roles loaded.
@MainActor
private func scopedModel(_ service: DiscordClientService) async throws -> (AppModel, Snowflake) {
    let guild = try await firstGuild(service)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(scope: .guild(guild))
    await model.refreshMembers()
    await model.loadRoles(guild: guild)
    return (model, guild)
}

@MainActor @Suite struct BulkRoleTests {
    @Test func theMockAcceptsAnAddAndARemove() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let member = try #require(try await mock.members(guild: guild).first)
        let roles = try await mock.guildRoles(guild: guild)
        let role = try #require(roles.first { candidate in
            candidate.id != guild && !member.roles.contains { $0.id == candidate.id }
        })

        try await mock.addGuildMemberRole(guild: guild, user: member.id, role: role.id)
        try await mock.removeGuildMemberRole(guild: guild, user: member.id, role: role.id)
    }

    @Test func theMockRejectsAnUnknownMemberOrRole() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let role = try #require(try await mock.guildRoles(guild: guild).first)

        await #expect(throws: DiscordServiceError.self) {
            try await mock.addGuildMemberRole(guild: guild, user: 0, role: role.id)
        }
        await #expect(throws: DiscordServiceError.self) {
            try await mock.addGuildMemberRole(guild: guild, user: 1, role: 0)
        }
    }

    @Test func theModelFoldsAnAddedRoleIntoTheMemberCache() async throws {
        let mock = MockDiscordClient()
        let (model, guild) = try await scopedModel(mock)
        let member = try #require(model.currentMembers.first)
        let role = try #require(model.assignableRoles(guild: guild).first)
        let before = member.roles.count

        let added = await model.addRole(role, to: member)
        #expect(added)
        let updated = try #require(model.currentMembers.first { $0.id == member.id })
        #expect(updated.roles.contains { $0.id == role.id })
        #expect(updated.roles.count == before + 1)
        #expect(model.memberLoadError == nil)
    }

    @Test func theModelFoldsARemovedRoleIntoTheMemberCache() async throws {
        let mock = MockDiscordClient()
        let (model, guild) = try await scopedModel(mock)
        let role = try #require(model.assignableRoles(guild: guild).first)
        let member = try #require(model.currentMembers.first)
        _ = await model.addRole(role, to: member)
        let withRole = try #require(model.currentMembers.first { $0.id == member.id })
        #expect(withRole.roles.contains { $0.id == role.id })

        let removed = await model.removeRole(role, from: withRole)
        #expect(removed)
        let without = try #require(model.currentMembers.first { $0.id == member.id })
        #expect(!without.roles.contains { $0.id == role.id })
    }

    @Test func addingTheSameRoleTwiceKeepsOneEntry() async throws {
        let mock = MockDiscordClient()
        let (model, guild) = try await scopedModel(mock)
        let member = try #require(model.currentMembers.first)
        let role = try #require(model.assignableRoles(guild: guild).first)

        _ = await model.addRole(role, to: member)
        let once = try #require(model.currentMembers.first { $0.id == member.id })
        _ = await model.addRole(role, to: once)
        let twice = try #require(model.currentMembers.first { $0.id == member.id })
        #expect(twice.roles.filter { $0.id == role.id }.count == 1)
    }

    @Test func theBulkApplyReportsEveryMemberAsSucceeded() async throws {
        let mock = MockDiscordClient()
        let (model, guild) = try await scopedModel(mock)
        let role = try #require(model.assignableRoles(guild: guild).first)
        let targets = Array(model.currentMembers.prefix(3))
        try #require(targets.count == 3)

        let result = await model.applyRole(role, to: targets, adding: true)
        #expect(result.isComplete)
        #expect(result.attempted == 3)
        #expect(Set(result.succeeded) == Set(targets.map(\.id)))
        #expect(result.failed.isEmpty)
        for member in targets {
            let updated = try #require(model.currentMembers.first { $0.id == member.id })
            #expect(updated.roles.contains { $0.id == role.id })
        }
    }

    @Test func theBulkApplyKeepsGoingAfterARefusal() async throws {
        let service = RoleFailingService()
        let (model, guild) = try await scopedModel(service)
        let role = try #require(model.assignableRoles(guild: guild).first)
        let targets = Array(model.currentMembers.prefix(3))
        try #require(targets.count == 3)
        let refused = try #require(targets.last?.id)
        await service.refuse([refused])

        let result = await model.applyRole(role, to: targets, adding: true)
        #expect(result.isComplete == false)
        #expect(result.attempted == 3)
        #expect(result.failed == [refused])
        #expect(Set(result.succeeded) == Set(targets.dropLast().map(\.id)))
        #expect(model.memberLoadError != nil, "the refusal is surfaced")
        for member in targets.dropLast() {
            let updated = try #require(model.currentMembers.first { $0.id == member.id })
            #expect(updated.roles.contains { $0.id == role.id })
        }
        let untouched = try #require(model.currentMembers.first { $0.id == refused })
        #expect(!untouched.roles.contains { $0.id == role.id })
    }

    @Test func theBulkApplyRemovesTheRoleFromEveryMember() async throws {
        let mock = MockDiscordClient()
        let (model, guild) = try await scopedModel(mock)
        let role = try #require(model.assignableRoles(guild: guild).first)
        let targets = Array(model.currentMembers.prefix(2))
        try #require(targets.count == 2)
        _ = await model.applyRole(role, to: targets, adding: true)

        let withRole = targets.compactMap { target in model.currentMembers.first { $0.id == target.id } }
        let result = await model.applyRole(role, to: withRole, adding: false)
        #expect(result.isComplete)
        for member in withRole {
            let updated = try #require(model.currentMembers.first { $0.id == member.id })
            #expect(!updated.roles.contains { $0.id == role.id })
        }
    }

    @Test func anEmptySelectionAttemptsNothing() async throws {
        let mock = MockDiscordClient()
        let (model, guild) = try await scopedModel(mock)
        let role = try #require(model.assignableRoles(guild: guild).first)

        let result = await model.applyRole(role, to: [], adding: true)
        #expect(result.attempted == 0)
        #expect(result.isComplete)
    }

    @Test func theBulkResultReportsItsShape() {
        let empty = BulkRoleResult()
        #expect(empty.isComplete)
        #expect(empty.attempted == 0)

        let partial = BulkRoleResult(succeeded: [1, 2], failed: [3])
        #expect(partial.isComplete == false)
        #expect(partial.attempted == 3)

        let complete = BulkRoleResult(succeeded: [1, 2, 3])
        #expect(complete.isComplete)
        #expect(complete.attempted == 3)
    }
}
