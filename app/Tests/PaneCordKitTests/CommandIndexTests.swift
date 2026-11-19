import Foundation
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct CommandIndexTests {
    private func model() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func theIndexFillsTheChannelCache() async throws {
        let model = await self.model()
        let channel = try #require(model.selectedChannelID)
        #expect(model.applicationCommands(channel: channel).isEmpty)
        await model.loadApplicationCommands(channel: channel, guild: model.selectedChannel?.guildID)
        #expect(!model.applicationCommands(channel: channel).isEmpty)
    }

    @Test func theCacheIsPerChannel() async throws {
        let model = await self.model()
        let channel = try #require(model.selectedChannelID)
        await model.loadApplicationCommands(channel: channel, guild: nil)
        #expect(!model.applicationCommands(channel: channel).isEmpty)
        #expect(model.applicationCommands(channel: channel &+ 1).isEmpty,
                "another channel has its own cache entry")
    }

    @Test func channelZeroIsNotLoaded() async throws {
        let model = await self.model()
        await model.loadApplicationCommands(channel: 0, guild: nil)
        #expect(model.applicationCommands(channel: 0).isEmpty)
    }

    @Test func theIndexMatchesTheGuildRoute() async throws {
        let mock = MockDiscordClient()
        let byGuild = try await mock.applicationCommands(guild: 7)
        let byChannel = try await mock.applicationCommandIndex(channel: 11, guild: 7)
        #expect(byChannel == byGuild, "both routes offer the same catalog")
    }

    @Test func theIndexRejectsChannelZero() async throws {
        let mock = MockDiscordClient()
        await #expect(throws: (any Error).self) {
            _ = try await mock.applicationCommandIndex(channel: 0, guild: nil)
        }
    }

    @Test func aFailedIndexLeavesTheCacheAlone() async throws {
        let mock = MockDiscordClient()
        await mock.setFailCommands(true)
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        let channel = try #require(model.selectedChannelID)
        await model.loadApplicationCommands(channel: channel, guild: nil)
        #expect(model.applicationCommands(channel: channel).isEmpty)
        #expect(model.commandError != nil)
    }
}
