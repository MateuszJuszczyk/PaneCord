import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose role calls always fail, so the error path is reachable.
private struct RoleFailingService: DiscordClientService {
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
    func createGuildRole(guild: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?) async throws -> Role {
        throw DiscordServiceError.sendFailed("role management unavailable")
    }
    func modifyGuildRole(guild: Snowflake, role: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?) async throws -> Role {
        throw DiscordServiceError.sendFailed("role management unavailable")
    }
    func deleteGuildRole(guild: Snowflake, role: Snowflake) async throws {
        throw DiscordServiceError.sendFailed("role management unavailable")
    }
    func modifyGuildRolePositions(guild: Snowflake, positions: [(role: Snowflake, position: Int)]) async throws -> [Role] {
        throw DiscordServiceError.sendFailed("role management unavailable")
    }
}

/// Implements only the required surface, so the role methods fall back to the protocol defaults.
private struct BareService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}

@MainActor @Suite struct RoleManagementTests {
    private func firstGuild(_ mock: MockDiscordClient) async throws -> Snowflake {
        try #require(try await mock.guilds().flatMap(\.allGuilds).first).id
    }

    @Test func mockRoundTripsCreateEditDeleteAndReorder() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let seeded = try await mock.guildRoles(guild: guild)
        #expect(seeded.contains { $0.id == guild && $0.name == "@everyone" })

        let created = try await mock.createGuildRole(guild: guild, name: "Helpers", color: 0x1A_BC9C,
                                                     hoist: true, mentionable: true)
        #expect(created.name == "Helpers")
        #expect(created.color == 0x1A_BC9C)
        #expect(created.isHoisted)
        #expect(created.isMentionable)
        #expect(created.isManaged == false)
        let afterCreate = try await mock.guildRoles(guild: guild)
        #expect(afterCreate.contains { $0.id == created.id })

        let edited = try await mock.modifyGuildRole(guild: guild, role: created.id, name: "Helpers 2",
                                                    color: 0, hoist: false, mentionable: nil, permissions: nil)
        #expect(edited.name == "Helpers 2")
        #expect(edited.color == nil, "colour 0 clears the colour")
        #expect(edited.isHoisted == false)
        #expect(edited.isMentionable, "an omitted field keeps its value")
        let afterEdit = try await mock.guildRoles(guild: guild)
        #expect(afterEdit.first { $0.id == created.id }?.name == "Helpers 2")

        let contributor = try #require(afterEdit.first { $0.name == "Contributor" })
        let coreTeam = try #require(afterEdit.first { $0.name == "Core Team" })
        let reordered = try await mock.modifyGuildRolePositions(
            guild: guild,
            positions: [(role: contributor.id, position: coreTeam.position),
                        (role: coreTeam.id, position: contributor.position)])
        let contributorPosition = try #require(reordered.first { $0.id == contributor.id }?.position)
        let coreTeamPosition = try #require(reordered.first { $0.id == coreTeam.id }?.position)
        #expect(contributorPosition > coreTeamPosition)
        #expect(reordered.map(\.position) == reordered.map(\.position).sorted(by: >), "highest position first")
        let afterReorder = try await mock.guildRoles(guild: guild)
        #expect(afterReorder.first { $0.id == contributor.id }?.position == contributorPosition)

        try await mock.deleteGuildRole(guild: guild, role: created.id)
        let afterDelete = try await mock.guildRoles(guild: guild)
        #expect(afterDelete.contains { $0.id == created.id } == false)
    }

    @Test func managedRoleRefusesEditDeleteAndReorder() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let managed = try #require(try await mock.guildRoles(guild: guild).first { $0.isManaged })

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildRole(guild: guild, role: managed.id, name: "Renamed",
                                               color: nil, hoist: nil, mentionable: nil, permissions: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildRole(guild: guild, role: managed.id)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildRolePositions(guild: guild, positions: [(role: managed.id, position: 9)])
        }

        let after = try await mock.guildRoles(guild: guild)
        #expect(after.first { $0.id == managed.id }?.name == managed.name)
        #expect(after.first { $0.id == managed.id }?.position == managed.position)
    }

    @Test func everyoneRoleIsPinnedAndCannotBeDeleted() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let everyone = try #require(try await mock.guildRoles(guild: guild).first { $0.id == guild })
        #expect(everyone.name == "@everyone")
        #expect(everyone.position == 0)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildRole(guild: guild, role: everyone.id)
        }
        let after = try await mock.guildRoles(guild: guild)
        #expect(after.contains { $0.id == everyone.id })
    }

    @Test func unknownGuildAndRoleAreRejected() async {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createGuildRole(guild: 0, name: "x", color: nil, hoist: nil, mentionable: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildRole(guild: 1, role: 0, name: "x", color: nil, hoist: nil, mentionable: nil, permissions: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildRole(guild: 1, role: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildRolePositions(guild: 1, positions: [])
        }
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.createGuildRole(guild: 1, name: "x", color: nil, hoist: nil, mentionable: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyGuildRole(guild: 1, role: 2, name: "x", color: nil, hoist: nil, mentionable: nil, permissions: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.deleteGuildRole(guild: 1, role: 2)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyGuildRolePositions(guild: 1, positions: [(role: 2, position: 1)])
        }
    }

    @Test func serviceFailureSurfacesAnError() async throws {
        let service = RoleFailingService()
        let guild = try #require(try await service.guilds().flatMap(\.allGuilds).first).id
        let before = try await service.guildRoles(guild: guild)
        #expect(!before.isEmpty)

        await #expect(throws: DiscordServiceError.sendFailed("role management unavailable")) {
            _ = try await service.createGuildRole(guild: guild, name: "Helpers", color: nil, hoist: nil, mentionable: nil)
        }
        await #expect(throws: DiscordServiceError.sendFailed("role management unavailable")) {
            try await service.deleteGuildRole(guild: guild, role: before[0].id)
        }

        let after = try await service.guildRoles(guild: guild)
        #expect(after == before, "a failed call changes nothing")
    }
}

/// The role sheet toggles permissions by flipping one bit, so the mock has to keep the
/// bitfield it was given and the model has to carry it back.
@Test func rolePermissionsRoundTripThroughTheMock() async throws {
    let mock = MockDiscordClient()
    guard let guild = try await mock.guilds().flatMap(\.allGuilds).first else {
        Issue.record("mock account has no guild")
        return
    }
    let created = try await mock.createGuildRole(guild: guild.id, name: "Helpers", color: nil,
                                                 hoist: nil, mentionable: nil)
    #expect(created.permissions == 0)

    let granted = try await mock.modifyGuildRole(guild: guild.id, role: created.id, name: nil, color: nil,
                                                 hoist: nil, mentionable: nil,
                                                 permissions: PermissionFlag.viewChannel.bit)
    #expect(granted.permissions == PermissionFlag.viewChannel.bit)

    let both = try await mock.modifyGuildRole(guild: guild.id, role: created.id, name: nil, color: nil,
                                              hoist: nil, mentionable: nil,
                                              permissions: PermissionFlag.viewChannel.bit | PermissionFlag.sendMessages.bit)
    #expect(both.permissions & PermissionFlag.sendMessages.bit != 0)

    let cleared = try await mock.modifyGuildRole(guild: guild.id, role: created.id, name: nil, color: nil,
                                                 hoist: nil, mentionable: nil, permissions: 0)
    #expect(cleared.permissions == 0)
}
