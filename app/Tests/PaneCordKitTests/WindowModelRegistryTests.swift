import AppKit
import Testing
@testable import PaneCordKit

/// One model per main window: the first window keeps the session model, later windows
/// get their own selection state over the same account and service.
@MainActor @Suite struct WindowModelRegistryTests {
    @Test func notificationFocusFollowsTheRegisteredWindowEvenAboveTheNewestRow() async {
        let registry = WindowModelRegistry()
        let primary = AppModel(persistsAppearance: false, persistsDrafts: false)
        let first = UUID(), second = UUID()
        defer { registry.releaseAll(); primary.retireWindow() }
        _ = registry.model(for: first, primary: primary)
        let other = registry.model(for: second, primary: primary, persistsAppearance: false)
        let a = NSWindow(), b = NSWindow()
        await primary.select(channel: 10, loadHistory: false)
        await other.select(channel: 20, loadHistory: false)
        primary.updateAutoReadVisibility(channel: 10, message: nil, window: a)
        other.updateAutoReadVisibility(channel: 20, message: nil, window: b)
        #expect(registry.readingChannel(for: primary, keyWindow: a) == 10)
        #expect(registry.readingChannel(for: primary, keyWindow: b) == 20)
        registry.release(first)
        primary.pulse.addNickname("Aurora")
        for id: Snowflake in [10, 20] {
            let event = IncomingNotification(channel: id, message: id, guild: 1, authorID: 2,
                                             authorName: "Ada", content: "Hello Aurora", mentionsMe: false,
                                             isDM: false, desktopEligible: false)
            primary.handleNotification(event, reading: registry.readingChannel(for: primary, keyWindow: b))
        }
        #expect(primary.pulse.mentions.map(\.channel) == [10])
        #expect(registry.readingChannel(for: primary, keyWindow: a) == nil)
        #expect(registry.readingChannel(for: primary, keyWindow: b) == 20)
        #expect(registry.readingChannel(for: primary, keyWindow: nil) == nil)
    }

    @Test(arguments: [1, 2, 4])
    func repeatedWindowResolutionKeepsOneServerAndFlushesClosingEditors(count: Int) async throws {
        let name = "WindowModelRegistryTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let registry = WindowModelRegistry()
        let service = MockDiscordClient()
        let primary = AppModel(service: service, persistsAppearance: false, localStateDefaults: defaults)
        defer { registry.releaseAll(); primary.retireWindow() }
        var editors: [(UUID, AppModel)] = []
        for i in 1...count {
            let id = UUID()
            let model = registry.model(for: id, primary: primary, persistsAppearance: false)
            await model.bootstrap()
            try #require(model.currentUser != nil)
            model.setDraft("draft \(i)", for: Snowflake(i))
            editors.append((id, model))
        }
        let owner = try #require(primary.currentUser?.id)
        primary.pulse.addNickname("Aurora")
        editors.last?.1.pulse.recordOpen(channel: 123)
        let restored = PulseStore(defaults: defaults)
        restored.activate(account: owner)
        #expect(restored.nicknames.contains("Aurora"))
        for (id, editor) in editors {
            #expect(editor.pulse === primary.pulse)
            let resolved = registry.model(for: id, primary: primary, persistsAppearance: false)
            #expect(resolved === editor)
            #expect(resolved.voice === primary.voice)
            #expect(resolved.spotifyPresence === primary.spotifyPresence)
            #expect(resolved.customPresence === primary.customPresence)
            #expect(resolved.richPresenceIPC === primary.richPresenceIPC)
        }
        if let (id, closing) = editors.last, closing !== primary {
            closing.setDraft("last keystroke", for: 99)
            registry.release(id)
            let data = try #require(defaults.data(forKey: AppModel.draftsStorageKey(owner)))
            let persisted = try JSONDecoder().decode([String: String].self, from: data)
            #expect(persisted["99"] == "last keystroke")
            #expect(persisted["1"] == "draft 1")
            #expect(!primary.isRetired)
        }
        await primary.refreshAccount()
        let deadline = ContinuousClock.now + .seconds(2)
        while await service.richPresenceIPCRequests.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        #expect(await service.richPresenceIPCRequests == [true])
    }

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
