import Foundation
import Testing
@testable import PaneCordKit

/// One model per main window: the first window keeps the session model, later windows
/// get their own selection state over the same account and service.
@MainActor @Suite struct WindowModelRegistryTests {
    @Test func theFirstWindowKeepsTheSessionModelAndLaterWindowsGetTheirOwn() {
        let registry = WindowModelRegistry()
        let primary = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        let first = UUID()
        let second = UUID()

        #expect(registry.model(for: first, primary: primary, persistsAppearance: false) === primary)
        let secondary = registry.model(for: second, primary: primary, persistsAppearance: false)
        #expect(secondary !== primary)
        // One shared voice controller for the one call.
        #expect(secondary.voice === primary.voice)

        // Selection state is per window: changing one does not move the other.
        secondary.scope = .guild(4242)
        #expect(primary.scope == .home)
        #expect(secondary.scope == .guild(4242))

        // Asking again for the same window returns the same secondary model.
        #expect(registry.model(for: second, primary: primary, persistsAppearance: false) === secondary)
    }

    @Test func releasingAWindowFreesItsModelAndThePrimarySlot() {
        let registry = WindowModelRegistry()
        let primary = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        let first = UUID()
        let second = UUID()
        _ = registry.model(for: first, primary: primary, persistsAppearance: false)
        let secondary = registry.model(for: second, primary: primary, persistsAppearance: false)

        registry.release(second)
        let replacement = registry.model(for: second, primary: primary, persistsAppearance: false)
        #expect(replacement !== secondary)

        registry.release(first)
        let third = UUID()
        #expect(registry.model(for: third, primary: primary, persistsAppearance: false) === primary)
    }

    @Test func aNewServiceRecreatesSecondaries() async throws {
        let registry = WindowModelRegistry()
        let firstMock = MockDiscordClient()
        let firstPrimary = AppModel(service: firstMock, persistsAppearance: false)
        let first = UUID()
        let second = UUID()
        _ = registry.model(for: first, primary: firstPrimary, persistsAppearance: false)
        let secondary = registry.model(for: second, primary: firstPrimary, persistsAppearance: false)

        // A re-sign-in installs a new service under a new model; the secondary window
        // must not keep talking to the old account's client.
        let secondMock = MockDiscordClient()
        await secondMock.mockSimulateConnectionAdded(kind: "spotify")
        let secondPrimary = AppModel(service: secondMock, persistsAppearance: false)
        let recreated = registry.model(for: second, primary: secondPrimary, persistsAppearance: false)
        #expect(recreated !== secondary)
        let recreatedConnections = try await recreated.service.userConnections()
        #expect(recreatedConnections.contains { $0.kind == "spotify" })
        let staleConnections = try await secondary.service.userConnections()
        #expect(!staleConnections.contains { $0.kind == "spotify" })
    }
}
