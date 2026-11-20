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
        let context = RowContext(density: .cozy, accent: .system, meID: nil, roleColors: [:], displayNames: [:])
        #expect(!context.developerMode)
    }

    @Test func theRowCarriesTheAccountChoice() {
        let context = RowContext(density: .cozy, accent: .system, meID: nil, roleColors: [:], displayNames: [:],
                                 developerMode: true)
        #expect(context.developerMode)
    }
}
