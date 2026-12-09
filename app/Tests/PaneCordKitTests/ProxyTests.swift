import Foundation
import Network
import PaneCordCore
import Testing
@testable import PaneCordKit

private func scratchDefaults() -> UserDefaults {
    let name = "PaneCordTests.proxy.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private final class MemoryProxyKeychain: SessionKeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    var values: [Data] { lock.withLock { Array(items.values) } }
    func copy(_ query: [String: Any]) -> (OSStatus, Any?) {
        lock.withLock {
            guard let data = items[key(query)] else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, data)
        }
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock { items[key(attributes)] = attributes[kSecValueData as String] as? Data; return errSecSuccess }
    }
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        lock.withLock {
            guard items[key(query)] != nil else { return errSecItemNotFound }
            items[key(query)] = values[kSecValueData as String] as? Data
            return errSecSuccess
        }
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock { items.removeValue(forKey: key(query)) == nil ? errSecItemNotFound : errSecSuccess }
    }
    private func key(_ query: [String: Any]) -> String {
        "\(query[kSecAttrService as String] as? String ?? "")/\(query[kSecAttrAccount as String] as? String ?? "")"
    }
}

@Test func theProxyPasswordLivesOnlyInTheKeychain() throws {
    let defaults = scratchDefaults()
    let keychain = MemoryProxyKeychain()
    let store = ProxySettingsStore(defaults: defaults, backend: keychain)
    #expect(store.load().mode == .system)
    var settings = ProxySettings()
    settings.mode = .socks5
    settings.host = "proxy.example.com"
    settings.port = "1080"
    settings.username = "me"
    settings.password = "proxy-secret"
    try store.save(settings)
    #expect(store.load() == settings)
    #expect(keychain.values.contains(Data("proxy-secret".utf8)))
    let stored = defaults.dictionaryRepresentation().values.map { "\($0)" }.joined()
    #expect(!stored.contains("proxy-secret"))
    settings.password = ""
    try store.save(settings)
    #expect(keychain.values.isEmpty)
}

@Test func incompleteProxySettingsAreNotApplied() {
    var settings = ProxySettings()
    #expect(settings.isComplete && settings.proxy == nil, "following the system needs nothing else")
    settings.mode = .http
    #expect(!settings.isComplete && settings.proxy == nil)
    settings.host = "proxy.example.com"
    settings.port = "8080"
    #expect(settings.isComplete)
    #expect(settings.proxy?.port == 8080)
    settings.host = "http://proxy.example.com/path"
    #expect(settings.proxy == nil)
}

/// A loopback listener that records the first line each client sends and hangs up.
private final class ProxyProbe: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "proxy-probe")
    private let lock = NSLock()
    private var lines: [String] = []

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let line = data.map { String(decoding: $0.prefix(200), as: UTF8.self) }?
                    .split(separator: "\r\n").first.map(String.init) ?? ""
                self.lock.withLock { self.lines.append(line) }
                connection.cancel()
            }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [weak listener] state in
                if case .ready = state { listener?.stateUpdateHandler = nil; continuation.resume() }
            }
            listener.start(queue: queue)
        }
    }

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var seen: [String] { lock.withLock { lines } }
    func stop() { listener.cancel() }
}

/// HTTP and the gateway WebSocket both open a tunnel through the configured proxy.
@Test func requestsAndWebSocketsGoThroughTheProxy() async throws {
    let probe = try await ProxyProbe()
    defer { probe.stop() }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 5
    NetworkProxy(kind: .http, host: "127.0.0.1", port: probe.port).apply(to: configuration)
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    _ = try? await session.data(from: URL(string: "https://proxied.invalid/api")!)
    let socket = session.webSocketTask(with: URL(string: "wss://gateway.invalid/")!)
    socket.resume()
    _ = try? await socket.receive()
    #expect(probe.seen.contains { $0.hasPrefix("CONNECT proxied.invalid:443") }, "saw \(probe.seen)")
    #expect(probe.seen.contains { $0.hasPrefix("CONNECT gateway.invalid:443") }, "saw \(probe.seen)")
}
