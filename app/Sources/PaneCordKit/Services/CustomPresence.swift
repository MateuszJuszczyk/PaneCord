import Foundation
import Observation

/// The user's own Rich Presence: one draft per account, applied while signed in until stopped.
@MainActor @Observable
public final class CustomPresence {
    private struct Stored: Codable {
        var activity = CustomActivity()
        var enabled = false
    }

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let apply: (Snowflake, CustomActivity?) async throws -> Void
    @ObservationIgnored private var account: Snowflake?
    @ObservationIgnored private var task: Task<Void, Never>?
    public private(set) var draft = CustomActivity()
    /// Whether the activity is being shared (or will be as soon as the account connects).
    public private(set) var isEnabled = false
    public private(set) var isApplying = false
    public private(set) var error: String?

    init(defaults: UserDefaults?, apply: @escaping (Snowflake, CustomActivity?) async throws -> Void) {
        self.defaults = defaults
        self.apply = apply
    }

    /// Called when the account or its settings change; re-applies a saved activity once.
    func configure(account: Snowflake?) {
        guard self.account != account else { return }
        task?.cancel()
        self.account = account
        let stored = account.flatMap(load) ?? Stored()
        draft = stored.activity
        isEnabled = stored.enabled
        isApplying = false
        error = nil
        if isEnabled { send(stored.activity) }
    }

    /// Shares `activity`, replacing any earlier one. A rejected draft keeps the previous state.
    public func start(_ activity: CustomActivity) async {
        guard let account else { return }
        var activity = activity
        activity.appliedAt = Date()
        draft = activity
        isApplying = true
        error = nil
        do {
            try await apply(account, activity)
            guard self.account == account else { return }
            isEnabled = true
            save(account)
        } catch {
            guard self.account == account else { return }
            self.error = ServiceErrorMessage.text(error)
        }
        isApplying = false
    }

    /// Stops sharing; the draft stays for next time.
    public func stop() async {
        guard let account else { return }
        task?.cancel()
        isApplying = true
        do {
            try await apply(account, nil)
            guard self.account == account else { return }
            isEnabled = false
            error = nil
            save(account)
        } catch {
            guard self.account == account else { return }
            self.error = ServiceErrorMessage.text(error)
        }
        isApplying = false
    }

    private func send(_ activity: CustomActivity) {
        guard let account else { return }
        task = Task { [weak self, apply] in
            do {
                try await apply(account, activity)
            } catch {
                guard let self, !Task.isCancelled, self.account == account else { return }
                self.error = ServiceErrorMessage.text(error)
            }
        }
    }

    private func load(_ account: Snowflake) -> Stored? {
        defaults?.data(forKey: Self.key(account)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
    }

    private func save(_ account: Snowflake) {
        if let data = try? JSONEncoder().encode(Stored(activity: draft, enabled: isEnabled)) {
            defaults?.set(data, forKey: Self.key(account))
        }
    }

    private static func key(_ account: Snowflake) -> String { "PaneCord.customPresence.\(account)" }
}
