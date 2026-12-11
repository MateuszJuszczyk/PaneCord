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

    @Test func aSecondaryWindowSharesTheSessionPresenceServices() {
        let registry = WindowModelRegistry()
        let primary = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        _ = registry.model(for: UUID(), primary: primary, persistsAppearance: false)
        let secondary = registry.model(for: UUID(), primary: primary, persistsAppearance: false)
        // One poll loop / IPC server per account, not one per window.
        #expect(secondary.inbox === primary.inbox)
        #expect(secondary.spotifyPresence === primary.spotifyPresence)
        #expect(secondary.richPresenceIPC === primary.richPresenceIPC)
        #expect(secondary.customPresence === primary.customPresence)
        #expect(secondary.voice === primary.voice)
        // Selection and search stay per window.
        #expect(secondary.search !== primary.search)
    }

    @Test func aSecondaryWindowInheritsTheNotificationAccountRouter() async {
        let registry = WindowModelRegistry()
        let primary = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        _ = registry.model(for: UUID(), primary: primary, persistsAppearance: false)
        let secondID = UUID()
        let secondary = registry.model(for: secondID, primary: primary, persistsAppearance: false)
        // The router is installed on the primary after the secondary exists (session
        // install), so resolving the same window again must sync it over.
        var routed: [Snowflake] = []
        primary.notificationAccountRouter = { account, _ in routed.append(account) }
        #expect(registry.model(for: secondID, primary: primary, persistsAppearance: false) === secondary)
        await secondary.performNotificationAction(.ignore, account: 4242)
        #expect(routed == [4242])
    }

    @Test func releasingAllFreesSecondaryModelsAtSignOut() {
        let registry = WindowModelRegistry()
        let primary = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        let first = UUID()
        let second = UUID()
        _ = registry.model(for: first, primary: primary, persistsAppearance: false)
        weak var freed: AppModel?
        do {
            let secondary = registry.model(for: second, primary: primary, persistsAppearance: false)
            freed = secondary
            #expect(freed != nil)
        }
        registry.releaseAll()
        #expect(freed == nil, "no secondary model outlives the session")

        // The next sign-in's first window becomes primary again.
        let newPrimary = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        #expect(registry.model(for: UUID(), primary: newPrimary, persistsAppearance: false) === newPrimary)
    }
}
