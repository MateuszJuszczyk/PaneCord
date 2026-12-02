import Foundation
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct BadgeSettingsTests {
    private func model(_ service: MockDiscordClient = MockDiscordClient()) async -> AppModel {
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func hidingABadgeRemovesItFromTheOrder() {
        var settings = BadgeSettings(order: [18, 12, 8], hidden: [])
        settings.setHidden(12, true)
        #expect(settings.order == [18, 8])
        #expect(settings.hidden == [12])
        #expect(settings.isHidden(12))
    }

    @Test func showingABadgeAppendsItToTheVisibleOrder() {
        var settings = BadgeSettings(order: [18], hidden: [12])
        settings.setHidden(12, false)
        #expect(settings.hidden.isEmpty)
        #expect(settings.order == [18, 12])
    }

    @Test func hidingTwiceDoesNotDuplicateTheEntry() {
        var settings = BadgeSettings()
        settings.setHidden(12, true)
        settings.setHidden(12, true)
        #expect(settings.hidden == [12])
    }

    @Test func staffAndNitroTenureCannotBeHidden() {
        var settings = BadgeSettings(order: [18])
        settings.setHidden(22, true)
        settings.setHidden(1, true)
        #expect(settings.hidden.isEmpty)
        #expect(BadgeSettings.isFixed(22))
        #expect(BadgeSettings.isFixed(1))
        #expect(!BadgeSettings.isFixed(18))
    }

    @Test func movingABadgeClampsTheTargetIndex() {
        var settings = BadgeSettings(order: [18, 12, 8])
        settings.move(8, to: 0)
        #expect(settings.order == [8, 18, 12])
        settings.move(8, to: 99)
        #expect(settings.order == [18, 12, 8], "an index past the end lands at the end")
        settings.move(8, to: -5)
        #expect(settings.order == [8, 18, 12])
    }

    @Test func movingABadgeThatIsNotInTheOrderDoesNothing() {
        var settings = BadgeSettings(order: [18])
        settings.move(12, to: 0)
        #expect(settings.order == [18])
    }

    @Test func theDisplayOrderAppendsOwnedBadgesTheSettingsDoNotMention() {
        let settings = BadgeSettings(order: [18], hidden: [12])
        #expect(settings.displayOrder(owned: [1, 12, 18, 8]) == [18, 1, 8],
                "the stored order first, then the rest, and never a hidden badge")
    }

    @Test func theDisplayOrderDropsABadgeTheAccountNoLongerOwns() {
        let settings = BadgeSettings(order: [18, 12])
        #expect(settings.displayOrder(owned: [12]) == [12])
    }

    @Test func theOrderIsSeededFromTheCatalogWhenNoneIsStored() async throws {
        let model = await self.model()
        await model.loadBadgeSettings()
        #expect(model.badgeSettings == BadgeSettings(order: [1, 2]),
                "an account that never reordered starts in catalog order")
        #expect(model.badgeSettingsError == nil)
    }

    @Test func hidingABadgeWritesItAndTheCatalogFollows() async throws {
        let model = await self.model()
        await model.loadBadgeSettings()
        let saved = await model.setBadgeHidden(2, true)
        #expect(saved)
        #expect(model.badgeSettings.hidden == [2])
        let catalog = await model.loadUserBadges(nil)
        #expect(catalog.first { $0.id == 2 }?.hidden == true)
        #expect(UserBadge.profileBadges(catalog).map(\.id) == [1])
    }

    @Test func openingSettingsPreservesPreviouslyHiddenBadges() async throws {
        let service = MockDiscordClient()
        _ = try await service.saveBadgeSettings(BadgeSettings(order: [1], hidden: [2]))
        await service.setFailBadgeSettings(true)
        let model = await self.model(service)
        await model.loadBadgeSettings()
        #expect(model.badgeSettingsError == nil)
        #expect(model.badgeSettings == BadgeSettings(order: [1], hidden: [2]))
        #expect(model.editableBadges?.last?.hidden == true)
        #expect(await model.loadUserBadges(0).isEmpty)
    }

    @Test func cardShowsFirstSixVisibleEarnedBadges() {
        var catalog = (1...9).map { UserBadge(badgeID: UInt32($0), owned: true) }
        catalog[0].hidden = true
        catalog[1].owned = false
        #expect(UserBadge.profileBadges(catalog).map(\.id) == [3, 4, 5, 6, 7, 8])
    }

    @Test func movingABadgeWritesTheNewOrder() async throws {
        let model = await self.model()
        await model.loadBadgeSettings()
        await model.setBadgeHidden(2, false)
        #expect(await model.moveBadge(2, to: 0))
        #expect(model.badgeSettings.order == [2, 1])
        let catalog = await model.loadUserBadges(nil)
        #expect(catalog.map(\.badgeID) == [2, 1], "the catalog renders the stored order")
    }

    @Test func aFailedWriteKeepsThePreviousSettings() async throws {
        let service = MockDiscordClient()
        let model = await self.model(service)
        await model.loadBadgeSettings()
        await service.setFailBadgeSettings(true)
        let saved = await model.setBadgeHidden(2, true)
        #expect(!saved)
        #expect(model.badgeSettings == BadgeSettings(order: [1, 2]),
                "a rejected edit is not kept")
        #expect(model.badgeSettingsError != nil)
        await service.setFailBadgeSettings(false)
        #expect(await model.setBadgeHidden(2, true))
        #expect(model.badgeSettingsError == nil, "the next success clears the error")
    }

    @Test func aWriteInFlightIsNotRepeated() async throws {
        let model = await self.model()
        await model.loadBadgeSettings()
        async let first = model.saveBadgeSettings(BadgeSettings(order: [2, 1]))
        async let second = model.saveBadgeSettings(BadgeSettings(order: [1, 2]))
        let results = await [first, second]
        #expect(results.contains(true), "one of the two writes lands")
        #expect(!model.isSavingBadgeSettings)
    }
}
