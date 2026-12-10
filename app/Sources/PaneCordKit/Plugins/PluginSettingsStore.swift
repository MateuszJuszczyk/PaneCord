import Foundation

/// Per-plugin enabled state and settings, kept in user defaults under `plugins.<id>.*`.
/// Only values that differ from nothing are stored; a missing value reads as the schema
/// default, so a plugin update that changes a default reaches users who never touched it.
@MainActor
final class PluginSettingsStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func enabledKey(_ id: String) -> String { "plugins.\(id).enabled" }
    private func settingsKey(_ id: String) -> String { "plugins.\(id).settings" }
    private func acknowledgedKey(_ id: String) -> String { "plugins.\(id).warningAcknowledged" }

    /// Plugins start disabled until the user turns them on.
    func isEnabled(_ id: String) -> Bool { defaults.bool(forKey: enabledKey(id)) }
    func setEnabled(_ id: String, _ enabled: Bool) { defaults.set(enabled, forKey: enabledKey(id)) }

    /// Whether the user already accepted this plugin's enable warning.
    func hasAcknowledgedWarning(_ id: String) -> Bool { defaults.bool(forKey: acknowledgedKey(id)) }
    func acknowledgeWarning(_ id: String) { defaults.set(true, forKey: acknowledgedKey(id)) }

    func values(_ id: String) -> [String: PluginValue] {
        guard let data = defaults.data(forKey: settingsKey(id)),
              let values = try? JSONDecoder().decode([String: PluginValue].self, from: data) else { return [:] }
        return values
    }

    func setValues(_ id: String, _ values: [String: PluginValue]) {
        if values.isEmpty { defaults.removeObject(forKey: settingsKey(id)); return }
        guard let data = try? JSONEncoder().encode(values) else { return }
        defaults.set(data, forKey: settingsKey(id))
    }
}
