import AppKit
import Foundation

extension AppModel {
    /// The provider kinds still offered in "Add connection": every addable type the
    /// account is not already connected to (a revoked row still counts as connected,
    /// since the user removes it from the list rather than adding it again).
    public var addableConnectionKinds: [String] {
        let connected = Set(connections.map(\.kind))
        return AccountConnection.addableKinds.filter { !connected.contains($0) }
    }

    /// Asks Discord for the browser authorization address of one new connection.
    /// The flow finishes in the browser on a `discord.com` callback page — this client
    /// never sees the provider's code — so the view opens the returned URL in the
    /// default browser and the list refreshes when the user comes back
    /// (`refreshConnectionsAfterAuthorization`). Returns nil after recording the error.
    public func beginConnectionAuthorization(kind: String) async -> URL? {
        guard AccountConnection.addableKinds.contains(kind) else {
            connectionError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return nil
        }
        isLoadingConnections = true
        defer { isLoadingConnections = false }
        do {
            let url = try await service.connectionAuthorizeURL(kind: kind)
            pendingConnectionKind = kind
            connectionError = nil
            return url
        } catch {
            connectionError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Refreshes the connection list after a browser authorization round-trip (the app
    /// became active again). The pending kind clears once a connection of that type is
    /// listed, so a later manual refresh does not keep looking for it.
    public func refreshConnectionsAfterAuthorization() async {
        await loadConnections()
        guard let pendingConnectionKind else { return }
        if connections.contains(where: { $0.kind == pendingConnectionKind }) {
            self.pendingConnectionKind = nil
        }
    }

    /// Whether an authorization round-trip for this kind is still in flight.
    public func isAwaitingConnection(kind: String) -> Bool {
        pendingConnectionKind == kind
    }
}
