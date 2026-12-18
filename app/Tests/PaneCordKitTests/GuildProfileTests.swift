import Foundation
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct GuildProfileTests {
    private func model() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func theFirstGuildCarriesADescriptionAndBadges() async throws {
        let model = await self.model()
        let guild = try #require(model.guildNodes.first?.id)
        let profile = try #require(await model.loadGuildProfile(guild))
        #expect(profile.id == guild)
        #expect(profile.description?.isEmpty == false)
        #expect(profile.brandColor == 0x58_65F2)
        #expect(profile.traits.count == 2)
        #expect(profile.traits.map(\.position) == [0, 1], "traits arrive in position order")
    }

    @Test func anotherGuildIsBare() async throws {
        let model = await self.model()
        let guilds = model.guildNodes.flatMap(\.allGuilds)
        let other = try #require(guilds.dropFirst().first)
        let profile = try #require(await model.loadGuildProfile(other.id))
        #expect(profile.description == nil)
        #expect(profile.brandColor == nil)
        #expect(profile.traits.isEmpty)
        #expect(profile.memberCount != nil)
    }

    @Test func theCardIsCachedPerGuild() async throws {
        let model = await self.model()
        let guild = try #require(model.guildNodes.first?.id)
        #expect(model.guildProfile(guild) == nil)
        #expect(await model.loadGuildProfile(guild) != nil)
        #expect(model.guildProfile(guild) != nil)
        let other = try #require(model.guildNodes.flatMap(\.allGuilds).dropFirst().first)
        #expect(model.guildProfile(other.id) == nil, "another guild has its own entry")
    }

    @Test func guildZeroIsRejected() async throws {
        let model = await self.model()
        #expect(await model.loadGuildProfile(0) == nil)
        await #expect(throws: (any Error).self) {
            _ = try await model.service.guildProfile(guild: 0)
        }
    }

    @Test func anUnknownGuildFails() async throws {
        let model = await self.model()
        #expect(await model.loadGuildProfile(999_999) == nil)
        #expect(model.guildProfileError != nil)
    }

    @Test func aTraitIsIdentifiedByItsPosition() {
        let first = GuildProfileTrait(label: "Community", position: 0)
        let second = GuildProfileTrait(label: "Verified", position: 1)
        #expect(first.id == 0)
        #expect(second.id == 1)
        #expect(first.id != second.id)
    }

    @Test func aProfileDefaultsToNoBadgesAndNoCounts() {
        let profile = GuildProfile(id: 1, name: "Bare")
        #expect(profile.traits.isEmpty)
        #expect(profile.onlineCount == nil)
        #expect(profile.memberCount == nil)
        #expect(profile.brandColor == nil)
    }
}
