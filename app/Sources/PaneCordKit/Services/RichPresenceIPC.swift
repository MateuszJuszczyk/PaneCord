import Foundation
import Observation

/// Owns the local Rich Presence IPC server's on/off state for the signed-in account.
///
/// Like the official client, games may publish activity over the `discord-ipc-N` sockets
/// by default: the toggle starts ON for an account that never chose, and turning it off
/// stops the listener and clears whatever a game published. The server itself lives in
/// the core (one per signed-in session, publishing through the same presence slot as
/// the manual custom activity and the detected game); this store only drives it and
/// remembers the choice per account on this Mac.
@MainActor @Observable
public final class RichPresenceIPC {
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let setEnabled: (Bool) async throws -> String?

    @ObservationIgnored private var account: Snowflake?
    @ObservationIgnored private var generation = 0

    /// Whether apps may show activity through Rich Presence. On until turned off.
    public private(set) var enabled = false
    /// The socket path while the server is running, for the Activity settings pane.
    public private(set) var socketPath: String?
    public private(set) var errorMessage: String?

    init(defaults: UserDefaults?,
         setEnabled: @escaping (Bool) async throws -> String?) {
        self.defaults = defaults
        self.setEnabled = setEnabled
    }

    /// Called when the signed-in account changes. A new account starts its server again
    /// under its own remembered choice; signing out stops it.
    func configure(account: Snowflake?) async {
        // Every account refresh can set currentUser again. Do not start a
        // second listener while the first start is in flight or already live.
        guard self.account != account else { return }
        let wasSignedIn = self.account != nil
        self.account = account
        enabled = account.map { storedEnabled(for: $0) } ?? false
        if wasSignedIn {
            let stopping = generation + 1
            await stopServer()
            // A newer switch, toggle or logout now owns the listener.
            guard generation == stopping else { return }
        }
        if enabled { await startServer() }
    }

    func setEnabled(_ value: Bool) async {
        guard let account else { return }
        defaults?.set(value, forKey: Self.key(account))
        enabled = value
        if value {
            await startServer()
        } else {
            await stopServer()
        }
    }

    private func storedEnabled(for account: Snowflake) -> Bool {
        guard let defaults, defaults.object(forKey: Self.key(account)) != nil else { return true }
        return defaults.bool(forKey: Self.key(account))
    }

    private static func key(_ account: Snowflake) -> String { "richPresenceIPC.\(account)" }

    private func startServer() async {
        generation += 1
        let generation = self.generation
        do {
            let path = try await setEnabled(true)
            guard generation == self.generation else { return }
            socketPath = path
            errorMessage = nil
        } catch {
            guard generation == self.generation else { return }
            socketPath = nil
            errorMessage = ServiceErrorMessage.text(error)
        }
    }

    private func stopServer() async {
        generation += 1
        let generation = self.generation
        socketPath = nil
        do {
            _ = try await setEnabled(false)
            guard generation == self.generation else { return }
            errorMessage = nil
        } catch {
            guard generation == self.generation else { return }
            errorMessage = ServiceErrorMessage.text(error)
        }
    }
}
