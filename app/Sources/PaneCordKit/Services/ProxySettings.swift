import Foundation
import PaneCordCore
import Security

/// The proxy choice as the person set it. Host, port and user name are ordinary preferences;
/// the password is only ever in the Keychain.
public struct ProxySettings: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Sendable { case system, http, socks5 }

    public var mode: Mode = .system
    public var host = ""
    public var port = ""
    public var username = ""
    public var password = ""
    /// True when `load()` could not read the stored password (denied or unavailable),
    /// as opposed to there being none. Saving such settings back would overwrite a
    /// password nobody saw, so `ProxySettingsStore.save` refuses instead.
    public var passwordUnavailable = false

    public init(mode: Mode = .system, host: String = "", port: String = "", username: String = "", password: String = "") {
        self.mode = mode; self.host = host; self.port = port; self.username = username; self.password = password
    }

    /// The proxy these settings describe: nil for the system route, or when they are not
    /// complete enough to connect through.
    public var proxy: NetworkProxy? {
        guard mode != .system, let number = UInt16(port.trimmingCharacters(in: .whitespaces)) else { return nil }
        let name = username.trimmingCharacters(in: .whitespaces)
        let value = NetworkProxy(kind: mode == .http ? .http : .socks5, host: host.trimmingCharacters(in: .whitespaces),
                                 port: number, username: name.isEmpty ? nil : name, password: name.isEmpty ? nil : password)
        return value.isValid ? value : nil
    }

    /// Whether the settings can be saved and applied.
    public var isComplete: Bool { !passwordUnavailable && (mode == .system || proxy != nil) }
}

/// Reads and writes `ProxySettings`, and installs the proxy every new connection uses.
/// Scope note: the URLSession transports follow the OS proxy settings (including PAC);
/// the Chromium transport follows a manual proxy URL and otherwise wreq's system
/// proxy, which does not evaluate PAC auto-config URLs.
public struct ProxySettingsStore: @unchecked Sendable {
    private static let key = "PaneCordProxyV1"
    private let defaults: UserDefaults
    private let backend: any SessionKeychainBackend

    public static let system = ProxySettingsStore()

    public init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, backend: SystemKeychainBackend())
    }

    init(defaults: UserDefaults, backend: any SessionKeychainBackend) {
        self.defaults = defaults
        self.backend = backend
    }

    /// The Keychain item for one saved configuration. Configs written before the
    /// per-config id existed used the bare "password" account; a stored dictionary
    /// without "config" still means that item, and the next save migrates it.
    private func query(config: String?) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.panecord.proxy",
         kSecAttrAccount as String: config.map { "password:\($0)" } ?? "password"]
    }

    private var storedDictionary: [String: String] {
        defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    /// Diagnostics can display the route without fetching any credentials.
    var storedMode: ProxySettings.Mode {
        storedDictionary["mode"].flatMap(ProxySettings.Mode.init(rawValue:)) ?? .system
    }

    /// The stored settings. The password is read only when a user name is configured, so a
    /// person without a proxy never sees a Keychain prompt. A read the Keychain refuses
    /// is reported as `passwordUnavailable`, never silently as an empty password.
    public func load() -> ProxySettings {
        let stored = storedDictionary
        var settings = ProxySettings(mode: stored["mode"].flatMap(ProxySettings.Mode.init(rawValue:)) ?? .system,
                                     host: stored["host"] ?? "", port: stored["port"] ?? "",
                                     username: stored["username"] ?? "")
        if settings.mode != .system, !settings.username.isEmpty, stored["config"] != "" {
            let result = password(config: stored["config"])
            settings.password = result.value
            settings.passwordUnavailable = result.unavailable
        }
        return settings
    }

    /// A cleanup error occurs after the new configuration was committed.
    /// Keep a retry list in the same preference record as the new active ID.
    private func commit(_ settings: ProxySettings, config: String) throws {
        let old = storedDictionary
        var retired = Set((old["retired"] ?? "").split(separator: ",").map(String.init))
        if let previous = old["config"] {
            if !previous.isEmpty { retired.insert(previous) }
        } else if old["username"]?.isEmpty == false {
            retired.insert("legacy")
        }
        var record = ["mode": settings.mode.rawValue, "host": settings.host, "port": settings.port,
                      "username": settings.username, "config": config]
        if !retired.isEmpty { record["retired"] = retired.sorted().joined(separator: ",") }
        defaults.set(record, forKey: Self.key)
        guard !retired.isEmpty else { return }
        for item in retired where item != config {
            try deleteItem(query(config: item == "legacy" ? nil : item))
        }
        record.removeValue(forKey: "retired")
        defaults.set(record, forKey: Self.key)
    }

    /// Saves as one consistent configuration. A new password is prepared
    /// under a fresh per-config Keychain id BEFORE the preferences point at it, so a
    /// failed write leaves the previous host/user/password trio intact on disk; only
    /// after the switch commits is the previous secret removed.
    public func save(_ settings: ProxySettings) throws {
        guard !settings.passwordUnavailable else {
            throw KeychainFailure(status: errSecInteractionNotAllowed)
        }
        guard !settings.username.isEmpty, !settings.password.isEmpty else {
            // Missing config means a legacy password. Explicitly record "no password"
            // even if cleanup of that legacy item fails or the app exits before it.
            try commit(settings, config: "")
            return
        }
        let config = UUID().uuidString
        try storePassword(Data(settings.password.utf8), query: query(config: config))
        try commit(settings, config: config)
    }

    private func storePassword(_ data: Data, query: [String: Any]) throws {
        let status = backend.update(query, values: [kSecValueData as String: data])
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainFailure(status: status) }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = backend.add(attributes)
        guard added == errSecSuccess else { throw KeychainFailure(status: added) }
    }

    private func deleteItem(_ query: [String: Any]) throws {
        let status = backend.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainFailure(status: status)
        }
    }

    /// Puts the stored proxy in effect for sessions made from now on.
    @discardableResult
    public func activate() -> ProxySettings {
        let settings = load()
        if settings.isComplete { NetworkProxy.current = settings.proxy }
        return settings
    }

    /// Launch fast path: puts a proxy that needs no Keychain read in effect at once and
    /// returns false; returns true (activating nothing) when a stored user name means the
    /// password must be read, so the caller can run `activate()` off the main actor.
    public func activateWithoutKeychain() -> Bool {
        let stored = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        let mode = stored["mode"].flatMap(ProxySettings.Mode.init(rawValue:)) ?? .system
        if mode != .system, !(stored["username"] ?? "").isEmpty { return true }
        return !activate().isComplete
    }

    /// `(value, unavailable)`: a missing referenced item or anything the
    /// Keychain refuses (or cannot decode) is unavailable, so callers never mistake
    /// "could not read it" for "there is none".
    private func password(config: String?) -> (value: String, unavailable: Bool) {
        var request = query(config: config)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = backend.copy(request)
        if status == errSecItemNotFound { return ("", config != nil) }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { return ("", true) }
        return (value, false)
    }
}
