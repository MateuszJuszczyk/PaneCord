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
    public var isComplete: Bool { mode == .system || proxy != nil }
}

/// Reads and writes `ProxySettings`, and installs the proxy every new connection uses.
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

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.panecord.proxy", kSecAttrAccount as String: "password"]
    }

    /// The stored settings. The password is read only when a user name is configured, so a
    /// person without a proxy never sees a Keychain prompt.
    public func load() -> ProxySettings {
        let stored = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        var settings = ProxySettings(mode: stored["mode"].flatMap(ProxySettings.Mode.init(rawValue:)) ?? .system,
                                     host: stored["host"] ?? "", port: stored["port"] ?? "",
                                     username: stored["username"] ?? "")
        if settings.mode != .system, !settings.username.isEmpty { settings.password = password() }
        return settings
    }

    public func save(_ settings: ProxySettings) throws {
        defaults.set(["mode": settings.mode.rawValue, "host": settings.host, "port": settings.port,
                      "username": settings.username], forKey: Self.key)
        if settings.username.isEmpty || settings.password.isEmpty {
            let status = backend.delete(query)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainFailure(status: status) }
            return
        }
        let data = Data(settings.password.utf8)
        let status = backend.update(query, values: [kSecValueData as String: data])
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainFailure(status: status) }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = backend.add(attributes)
        guard added == errSecSuccess else { throw KeychainFailure(status: added) }
    }

    /// Puts the stored proxy in effect for sessions made from now on.
    @discardableResult
    public func activate() -> ProxySettings {
        let settings = load()
        NetworkProxy.current = settings.proxy
        return settings
    }

    /// Launch fast path: puts a proxy that needs no Keychain read in effect at once and
    /// returns false; returns true (activating nothing) when a stored user name means the
    /// password must be read, so the caller can run `activate()` off the main actor.
    public func activateWithoutKeychain() -> Bool {
        let stored = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        let mode = stored["mode"].flatMap(ProxySettings.Mode.init(rawValue:)) ?? .system
        if mode != .system, !(stored["username"] ?? "").isEmpty { return true }
        activate()
        return false
    }

    private func password() -> String {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = backend.copy(request)
        guard status == errSecSuccess, let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
