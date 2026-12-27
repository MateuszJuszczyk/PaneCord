import Foundation
import Network

/// An HTTP (CONNECT) or SOCKS5 proxy that carries the app's connections. Applied to a
/// `URLSessionConfiguration` when a session is made, so a change takes effect with the next
/// connection. There is no direct fallback: when the proxy fails, requests fail.
public struct NetworkProxy: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case http, socks5 }

    public var kind: Kind
    public var host: String
    public var port: UInt16
    public var username: String?
    public var password: String?

    public init(kind: Kind, host: String, port: UInt16, username: String? = nil, password: String? = nil) {
        self.kind = kind; self.host = host; self.port = port
        self.username = username; self.password = password
    }

    private var endpointHost: String {
        if host.hasPrefix("["), host.hasSuffix("]") { return String(host.dropFirst().dropLast()) }
        return host
    }

    /// Normalize IPv6 brackets for the two different host APIs. A port, escaped
    /// delimiter or malformed literal must not be interpreted as a different host.
    public var isValid: Bool {
        guard !host.isEmpty, host.utf8.count <= 253, port > 0,
              !host.contains(where: { $0.isWhitespace || "/?#@%\\".contains($0) }),
              !host.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        if host.contains(":") { return IPv6Address(endpointHost) != nil }
        return !host.contains("[") && !host.contains("]")
    }

    var networkConfiguration: Network.ProxyConfiguration? {
        guard isValid, let port = NWEndpoint.Port(rawValue: port) else { return nil }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(endpointHost), port: port)
        var configuration: Network.ProxyConfiguration = switch kind {
        case .http: Network.ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .socks5: Network.ProxyConfiguration(socksv5Proxy: endpoint)
        }
        configuration.allowFailover = false
        if let username, !username.isEmpty { configuration.applyCredential(username: username, password: password ?? "") }
        return configuration
    }

    public func apply(to configuration: URLSessionConfiguration) {
        if let value = networkConfiguration { configuration.proxyConfigurations = [value] }
    }

    /// The proxy as a URL for transports that take one (the Chromium factory): scheme,
    /// host, port and any credentials, encoded. Nil when the proxy is not usable.
    public var urlString: String? {
        guard isValid else { return nil }
        var components = URLComponents()
        // socks5h: hostnames resolve at the proxy, not locally (no DNS leak).
        components.scheme = kind == .http ? "http" : "socks5h"
        components.host = host.contains(":") ? "[\(endpointHost)]" : host
        components.port = Int(port)
        if let username, !username.isEmpty {
            // Encoded here because macOS versions disagree on which characters, such as ":",
            // the plain setters escape.
            let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            components.percentEncodedUser = username.addingPercentEncoding(withAllowedCharacters: unreserved)
            components.percentEncodedPassword = (password ?? "").addingPercentEncoding(withAllowedCharacters: unreserved)
        }
        return components.url?.absoluteString
    }

    /// The proxy configurations for a `WKWebsiteDataStore`, empty without a proxy.
    public static var currentConfigurations: [Network.ProxyConfiguration] {
        current?.networkConfiguration.map { [$0] } ?? []
    }

    private static let box = Box()

    /// The proxy every new session uses, or nil for the system's route.
    public static var current: NetworkProxy? {
        get { box.lock.withLock { box.value } }
        set { box.lock.withLock { box.value = newValue } }
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var value: NetworkProxy?
    }
}
