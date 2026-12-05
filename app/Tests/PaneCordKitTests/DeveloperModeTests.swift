import Testing
@testable import PaneCordKit

@Suite @MainActor struct DeveloperModeTests {
    @Test func anUnreadAccountIsNotInDeveloperMode() {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        #expect(!model.developerMode)
    }

    @Test func theAccountFlagIsRead() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        #expect(!model.developerMode)

        await model.setUserSettings(AccountSettingsPatch(developerMode: true))
        #expect(model.developerMode)

        await model.setUserSettings(AccountSettingsPatch(developerMode: false))
        #expect(!model.developerMode)
    }

    @Test func theRowHidesTheCopyEntryByDefault() {
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        #expect(!context.developerMode)
    }

    @Test func togglingDeveloperModeChangesTheRowContextWithoutChangingItsLayoutKey() {
        let standard = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        var developer = standard
        developer.developerMode = true

        #expect(developer != standard)
        #expect(developer.layoutKey == standard.layoutKey)
    }
}
