import Foundation
import Testing
@testable import PaneCordKit

@Suite struct PrivacyProjectionTests {
    @Test func theSettingsModelCarriesTheRequestFields() {
        let settings = UserSettings(filterRequests: true, unfilteredGuilds: [7, 9])
        #expect(settings.filterRequests == true)
        #expect(settings.unfilteredGuilds == [7, 9])
        // A core that has not reported them leaves the fields empty rather than guessing.
        let empty = UserSettings()
        #expect(empty.filterRequests == nil)
        #expect(empty.unfilteredGuilds.isEmpty)
    }

    @Test func aPatchDoesNotCarryTheReadOnlyRequestFields() {
        // The pane shows these two as received; a save must not pretend to write them.
        let patch = AccountSettingsPatch(defaultGuildsRestricted: true, restrictedGuilds: [3])
        #expect(!patch.isEmpty)
        #expect(patch.restrictedGuilds == [3])
    }
}

@MainActor @Suite struct PrivacyPaneLoadTests {
    @Test func theProjectionCarriesTheRequestFieldsThePaneReads() async throws {
        let service = MockDiscordClient()
        await service.mockSetPrivacyRequests(filtered: false, unfiltered: [11, 12])
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let settings = try #require(model.userSettings)
        #expect(settings.filterRequests == false)
        #expect(settings.unfilteredGuilds == [11, 12])
    }

    @Test func anUnreportedValueStaysNilRatherThanDefaulting() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let settings = try #require(model.userSettings)
        // Nothing seeded, so the pane shows no row rather than a made-up "off".
        #expect(settings.filterRequests == nil)
        #expect(settings.unfilteredGuilds.isEmpty)
    }
}
