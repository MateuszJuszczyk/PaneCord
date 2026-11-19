import Foundation
import Testing
@testable import PaneCordKit

/// Implements only the required surface, so `guildRoleMemberCounts` falls back to the
/// protocol default and the sheet still renders without counts.
private struct BareRoleCountService: DiscordClientService {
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

@MainActor @Suite struct RoleMemberCountTests {
    private func firstGuild(_ mock: MockDiscordClient) async throws -> Snowflake {
        try #require(try await mock.guilds().flatMap(\.allGuilds).first).id
    }

    @Test func countsEveryRoleSomebodyHolds() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let roles = try await mock.guildRoles(guild: guild)
        let counts = try await mock.guildRoleMemberCounts(guild: guild)

        let admin = try #require(roles.first { $0.name == "Admin" })
        let bots = try #require(roles.first { $0.name == "Bots" })
        #expect(counts[admin.id] ?? 0 > 0, "the seeded Admin holders are counted")
        #expect(counts[bots.id] ?? 0 > 0, "the seeded bot is counted")
        #expect(counts.values.allSatisfy { $0 > 0 }, "a zero is never reported")
        #expect(counts.keys.allSatisfy { id in roles.contains { $0.id == id } },
                "every key is a role of this guild")
    }

    @Test func omitsARoleNobodyHolds() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let roles = try await mock.guildRoles(guild: guild)
        let counts = try await mock.guildRoleMemberCounts(guild: guild)

        // No seeded member carries @everyone in its role list, so the route has nothing to
        // report for it. Absent means unknown, which is not the same as zero.
        let everyone = try #require(roles.first { $0.name == "@everyone" })
        #expect(counts[everyone.id] == nil)
    }

    @Test func aFreshRoleHasNoCount() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let created = try await mock.createGuildRole(guild: guild, name: "Helpers", color: nil,
                                                     hoist: false, mentionable: false)
        let counts = try await mock.guildRoleMemberCounts(guild: guild)
        #expect(counts[created.id] == nil, "nobody holds a role that was just created")
    }

    @Test func rejectsAnUnknownGuild() async throws {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildRoleMemberCounts(guild: 0)
        }
    }

    @Test func theProtocolDefaultReportsNoCounts() async throws {
        let service = BareRoleCountService()
        #expect(try await service.guildRoleMemberCounts(guild: 5).isEmpty)
    }
}
