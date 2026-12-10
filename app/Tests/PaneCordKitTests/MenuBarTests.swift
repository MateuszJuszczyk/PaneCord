import Foundation
import Testing
@testable import PaneCordKit

@Test func theMenuBarItemIsOffUntilTurnedOn() {
    let name = "PaneCordTests.menubar.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(!MenuBarItem.isEnabled(defaults))
    defaults.set(true, forKey: MenuBarItem.key)
    #expect(MenuBarItem.isEnabled(defaults))
}

@MainActor @Test func choosingAStatusFromTheMenuKeepsTheCustomStatus() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    await model.bootstrap()
    await model.setPresence(.online, customStatus: "heads down")
    await MenuBarItem.choose(.dnd, in: model)
    #expect(model.currentUser?.status == .dnd)
    #expect(model.currentUser?.customStatusText == "heads down")
}
