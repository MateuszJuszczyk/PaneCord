import Foundation
import Testing
@testable import PaneCordKit

/// Adding a connected account: the browser authorization address, and the refresh
/// that picks the new connection up when the user returns from the browser.
@MainActor @Suite struct ConnectionAuthorizationTests {
    @Test func theMockHandsOutAnAuthorizeAddressForAddableKinds() async throws {
        let mock = MockDiscordClient()
        let url = try await mock.connectionAuthorizeURL(kind: "spotify")
        #expect(url.scheme == "https")
        #expect(url.absoluteString.contains("spotify"))
        #expect(await mock.connectionAuthorizeRequests == ["spotify"])
        await #expect(throws: DiscordServiceError.self) {
            try await mock.connectionAuthorizeURL(kind: "domain")
        }
        await #expect(throws: DiscordServiceError.self) {
            try await mock.connectionAuthorizeURL(kind: "notaservice")
        }
    }

    @Test func theModelOffersOnlyKindsNotYetConnected() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.loadConnections()
        // The mock seeds github and steam, so those leave the addable list.
        #expect(!model.addableConnectionKinds.contains("github"))
        #expect(!model.addableConnectionKinds.contains("steam"))
        #expect(model.addableConnectionKinds.contains("spotify"))
        #expect(!model.addableConnectionKinds.contains("domain"))
    }

    @Test func beginningAnAuthorizationRemembersThePendingKind() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.loadConnections()
        let url = await model.beginConnectionAuthorization(kind: "spotify")
        #expect(url != nil)
        #expect(model.pendingConnectionKind == "spotify")
        #expect(model.isAwaitingConnection(kind: "spotify"))
        #expect(model.connectionError == nil)
        #expect(await mock.connectionAuthorizeRequests == ["spotify"])
    }

    @Test func returningFromTheBrowserRefreshesAndClearsThePendingKind() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.loadConnections()
        _ = await model.beginConnectionAuthorization(kind: "spotify")

        // Still away: nothing new yet, and the pending kind survives the refresh.
        await model.refreshConnectionsAfterAuthorization()
        #expect(model.pendingConnectionKind == "spotify")

        // The browser flow finished server-side; the next refresh lists it.
        await mock.mockSimulateConnectionAdded(kind: "spotify")
        await model.refreshConnectionsAfterAuthorization()
        #expect(model.connections.contains { $0.kind == "spotify" })
        #expect(model.pendingConnectionKind == nil)
        #expect(!model.addableConnectionKinds.contains("spotify"))
    }

    @Test func anUnknownKindIsRefusedBeforeTheService() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        let url = await model.beginConnectionAuthorization(kind: "domain")
        #expect(url == nil)
        #expect(model.connectionError != nil)
        #expect(model.pendingConnectionKind == nil)
        #expect(await mock.connectionAuthorizeRequests.isEmpty)
    }

    @Test func aFailedAuthorizeReportsTheError() async {
        let mock = MockDiscordClient()
        await mock.mockSetFailConnectionAuthorize(true)
        let model = AppModel(service: mock, persistsAppearance: false)
        let url = await model.beginConnectionAuthorization(kind: "spotify")
        #expect(url == nil)
        #expect(model.connectionError != nil)
        #expect(model.pendingConnectionKind == nil)
    }
}
