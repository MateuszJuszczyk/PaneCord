import Foundation
import Testing
@testable import PaneCordKit

/// Implements only the required surface, so `deleteGuildIntegration` falls back to the
/// protocol default and the sheet reports the failure instead of silently doing nothing.
private struct BareIntegrationService: DiscordClientService {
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

@MainActor @Suite struct IntegrationRemovalTests {
    private func firstGuild(_ mock: MockDiscordClient) async throws -> Snowflake {
        try #require(try await mock.guilds().flatMap(\.allGuilds).first).id
    }

    @Test func theMockSeedsTwoIntegrationsOnTheFirstGuildOnly() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let seeded = try await mock.guildIntegrations(guild: guild)
        #expect(seeded.count == 2)
        #expect(seeded.map(\.kind) == ["twitch", "youtube"])

        let other = try #require(try await mock.guilds().flatMap(\.allGuilds).dropFirst().first).id
        #expect(try await mock.guildIntegrations(guild: other).isEmpty)
    }

    @Test func deletingRemovesOnlyThatRow() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let seeded = try await mock.guildIntegrations(guild: guild)
        let target = try #require(seeded.first)

        try await mock.deleteGuildIntegration(guild: guild, integration: target.id)
        let after = try await mock.guildIntegrations(guild: guild)
        #expect(after.count == 1)
        #expect(after.contains { $0.id == target.id } == false)
        #expect(after.first?.id == seeded[1].id)
    }

    @Test func deletingTwiceOrAnUnknownRowFails() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let target = try #require(try await mock.guildIntegrations(guild: guild).first)

        try await mock.deleteGuildIntegration(guild: guild, integration: target.id)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildIntegration(guild: guild, integration: target.id)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildIntegration(guild: guild, integration: 999)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildIntegration(guild: 0, integration: target.id)
        }
    }

    @Test func theModelReloadsTheListAfterADelete() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(model.allGuilds.first).id
        await model.loadIntegrations(guild: guild)
        let target = try #require(model.integrationsByGuild[guild]?.first)

        let removed = await model.deleteIntegration(target.id, guild: guild)
        #expect(removed)
        #expect(model.integrationsByGuild[guild]?.count == 1)
        #expect(model.integrationsError == nil)
    }

    @Test func aFailedDeleteIsReportedAndKeepsTheRow() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(model.allGuilds.first).id
        await model.loadIntegrations(guild: guild)
        let before = model.integrationsByGuild[guild] ?? []

        let removed = await model.deleteIntegration(999, guild: guild)
        #expect(!removed)
        #expect(model.integrationsError != nil)
        #expect(model.integrationsByGuild[guild]?.count == before.count)
    }

    @Test func theProtocolDefaultRefusesToDelete() async throws {
        let service = BareIntegrationService()
        await #expect(throws: MessageSearchError.self) {
            try await service.deleteGuildIntegration(guild: 5, integration: 7)
        }
    }
}
