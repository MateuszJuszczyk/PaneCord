import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct GuildBanTests {
    private func firstGuildID(_ model: AppModel) -> Snowflake? {
        for node in model.guildNodes {
            if case .guild(let value) = node { return value.id }
        }
        return nil
    }

    @Test func mockBanListIsBoundedAndCarriesReasons() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let page = try await model.service.guildBans(guild: guild, limit: 100, before: nil)
        #expect(!page.isEmpty)
        #expect(page.count <= 100)
        #expect(page.contains { $0.reason != nil })
        #expect(page.allSatisfy { $0.id == $0.user.id })
    }

    @Test func limitIsHonoured() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        let page = try await model.service.guildBans(guild: guild, limit: 1, before: nil)
        #expect(page.count == 1)
    }

    @Test func unknownGuildIsRejected() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        await #expect(throws: DiscordServiceError.self) {
            _ = try await model.service.guildBans(guild: 0, limit: 100, before: nil)
        }
    }

    @Test func unbanReportsSuccessAndRejectsZeroIDs() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(firstGuildID(model))
        #expect(await model.unbanMember(guild: guild, user: 42))
        #expect(model.memberLoadError == nil)
        #expect(await model.unbanMember(guild: guild, user: 0) == false)
        #expect(await model.unbanMember(guild: 0, user: 42) == false)
    }
}
