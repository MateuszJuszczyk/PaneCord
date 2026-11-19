import Testing
@testable import PaneCordKit

@MainActor
struct GuildPruneTests {
    private func firstGuild(_ service: MockDiscordClient) async throws -> Snowflake {
        try #require(try await service.guilds().first?.allGuilds.first).id
    }

    @Test func theWindowIsOneToThirtyDays() {
        #expect(GuildPrune(guildID: 1, days: 0).isValid == false)
        #expect(GuildPrune(guildID: 1, days: 1).isValid)
        #expect(GuildPrune(guildID: 1, days: 30).isValid)
        #expect(GuildPrune(guildID: 1, days: 31).isValid == false)
    }

    @Test func theConfirmationStatesTheCountAndTheWindow() {
        let prune = GuildPrune(guildID: 1, days: 7)
        let known = prune.confirmation(count: 12)
        #expect(known.contains("12"))
        #expect(known.contains("7"))
        let unknown = prune.confirmation(count: nil)
        #expect(unknown.contains("7"))
        #expect(!unknown.contains("12"))
    }

    @Test func theMockCountsAndPrunes() async throws {
        let service = MockDiscordClient()
        let guild = try await firstGuild(service)
        #expect(try await service.pruneCount(guild: guild, days: 7, roles: []) == 6)
        #expect(try await service.pruneCount(guild: guild, days: 7, roles: [9, 10]) == 8)
        #expect(try await service.beginPrune(guild: guild, days: 7, computeCount: true, roles: []) == 6)
        #expect(try await service.beginPrune(guild: guild, days: 7, computeCount: false, roles: []) == nil)
    }

    @Test func theMockRefusesAnOutOfRangeWindow() async throws {
        let service = MockDiscordClient()
        let guild = try await firstGuild(service)
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.pruneCount(guild: guild, days: 0, roles: [])
        }
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.beginPrune(guild: guild, days: 31, computeCount: true, roles: [])
        }
    }

    @Test func theModelCachesTheCountAndClearsTheError() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(model.guildNodes.first?.allGuilds.first).id
        await model.loadPruneCount(guild: guild, days: 7, roles: [])
        #expect(model.pruneCountByGuild[guild] == 6)
        #expect(model.pruneError == nil)
        #expect(await model.beginPrune(guild: guild, days: 7, roles: []) == 6)
        #expect(model.pruneCountByGuild[guild] == 0)
    }

    @Test func theModelRefusesAnOutOfRangeWindowWithoutCallingTheService() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(model.guildNodes.first?.allGuilds.first).id
        await model.loadPruneCount(guild: guild, days: 7, roles: [])
        let before = model.pruneCountByGuild[guild]
        await model.loadPruneCount(guild: guild, days: 0, roles: [])
        #expect(model.pruneCountByGuild[guild] == before)
        #expect(model.pruneError != nil)
        #expect(await model.beginPrune(guild: guild, days: 99, roles: []) == nil)
    }

    @Test func aZeroGuildIsRefused() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.loadPruneCount(guild: 0, days: 7, roles: [])
        #expect(model.pruneCountByGuild[0] == nil)
        #expect(model.pruneError != nil)
        #expect(await model.beginPrune(guild: 0, days: 7, roles: []) == nil)
    }
}
