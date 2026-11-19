import Foundation
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct UserBadgeTests {
    private func model() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func theSignedInAccountOwnsTwoBadges() async throws {
        let model = await self.model()
        let badges = await model.loadUserBadges(nil)
        #expect(badges.count == 2)
        #expect(badges.map(\.badgeID) == [1, 2])
        #expect(badges.allSatisfy { $0.owned })
        #expect(badges[0].rarity == .legendary)
        #expect(badges[1].rarity == nil)
        #expect(badges[1].currentTier == "gold")
        #expect(badges[1].nextTier == "diamond")
        #expect(badges[1].isEarnable)
    }

    @Test func anotherKnownUserOwnsOneBadge() async throws {
        let model = await self.model()
        let other = try #require(model.privateChannels.first?.recipients.first?.id)
        let badges = await model.loadUserBadges(other)
        #expect(badges.count == 1)
        #expect(badges[0].badgeID == 3)
        #expect(badges[0].rarity == .common)
    }

    @Test func anUnknownUserHasNoBadges() async throws {
        let model = await self.model()
        let badges = await model.loadUserBadges(999_999)
        #expect(badges.isEmpty)
    }

    @Test func theCatalogIsCachedPerUser() async throws {
        let model = await self.model()
        let other = try #require(model.privateChannels.first?.recipients.first?.id)
        let first = await model.loadUserBadges(other)
        let second = await model.loadUserBadges(other)
        #expect(first == second)
        let selfBadges = await model.loadUserBadges(nil)
        #expect(selfBadges.count == 2, "the self catalog is keyed separately from a user id")
    }

    @Test func aZeroUserIsNotTheSignedInAccount() async throws {
        let model = await self.model()
        let badges = await model.loadUserBadges(0)
        #expect(badges.isEmpty, "id 0 is not a user, so it must not read the self catalog")
    }

    @Test func theTitleFallsBackFromNameToTierToID() {
        #expect(UserBadge(badgeID: 7, name: "Staff").title == "Staff")
        #expect(UserBadge(badgeID: 7, currentTier: "gold").title == "gold")
        #expect(UserBadge(badgeID: 7).title == "7")
        #expect(UserBadge(badgeID: 7, name: "", currentTier: "gold").title == "gold",
                "an empty name is not a title")
    }

    @Test func rarityCarriesTheWireValue() {
        #expect(BadgeRarity.common.rawValue == 1)
        #expect(BadgeRarity.uncommon.rawValue == 2)
        #expect(BadgeRarity.rare.rawValue == 3)
        #expect(BadgeRarity.legendary.rawValue == 4)
        #expect(BadgeRarity(rawValue: 0) == nil)
        #expect(BadgeRarity(rawValue: 5) == nil)
        #expect(BadgeRarity.allCases.count == 4)
    }

    @Test func everyRarityHasItsOwnTitle() {
        let titles = BadgeRarity.allCases.map(\.title)
        #expect(Set(titles).count == titles.count)
        #expect(titles.allSatisfy { !$0.isEmpty })
    }
}
