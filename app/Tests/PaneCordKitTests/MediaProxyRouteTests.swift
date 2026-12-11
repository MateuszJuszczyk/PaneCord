import Foundation
import Network
import PaneCordCore
import Synchronization
import Testing
@testable import PaneCordKit

private final class MediaProbe: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "media-route-probe")
    private let packets = Mutex<[Data]>([])
    var received: [Data] { packets.withLock { $0 } }
    var port: UInt16 { listener.port!.rawValue }

    init(host: NWEndpoint.Host = "127.0.0.1", stall: Bool = false) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: host, port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                if let data { self.packets.withLock { $0.append(data) } }
                if stall {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in connection.cancel() }
                } else { connection.cancel() }
            }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: listener?.stateUpdateHandler = nil; ready.resume()
                case .failed(let error): listener?.stateUpdateHandler = nil; ready.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }
}

struct MediaProxyRouteTests {
    @Test func httpAndSocketUseTheSameSuppliedRoute() async throws {
        let proxy = try await MediaProbe()
        let route = NetworkProxy(kind: .http, host: "127.0.0.1", port: proxy.port)
        let http = URLSessionHttpTransport(proxy: route)
        let ws = URLSessionWsTransport(proxy: route)
        _ = try? await http.send(request: HttpRequest(method: "GET", url: "https://http-route.invalid/",
                                                     headers: [], body: nil, timeoutMs: 2000))
        let socket = try await ws.connect(url: "wss://socket-route.invalid/", headers: [], maxMessageBytes: 1024)
        defer { withExtendedLifetime(socket) {} }
        for _ in 0..<200 {
            if proxy.received.contains(where: { $0.starts(with: "CONNECT socket-route.invalid:443".utf8) }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(proxy.received.contains { $0.starts(with: "CONNECT http-route.invalid:443".utf8) })
        #expect(proxy.received.contains { $0.starts(with: "CONNECT socket-route.invalid:443".utf8) })
    }

    @Test func rotatesCredentialsAndReturnsToSystem() {
        let route = Mutex<NetworkProxy?>(nil)
        let pool = BoundedMediaDownload(proxySnapshot: { route.withLock { $0 } })
        defer { pool.invalidate() }
        let config = URLSessionConfiguration.ephemeral
        var previous = pool.currentSession(for: config)
        let http = NetworkProxy(kind: .http, host: "127.0.0.1", port: 8080, username: "test", password: "a")
        var changed = http
        changed.password = "b"
        var socks = changed
        socks.kind = .socks5
        for proxy in [http, changed, socks, nil] {
            route.withLock { $0 = proxy }
            let next = pool.currentSession(for: config)
            #expect(next !== previous)
            #expect(pool.currentSession(for: config) === next)
            #expect(next.configuration.proxyConfigurations.count == (proxy == nil ? 0 : 1))
            if let tunnel = next.configuration.proxyConfigurations.first { #expect(!tunnel.allowFailover) }
            #expect(config.proxyConfigurations.isEmpty)
            previous = next
        }
    }

    @Test func switchesTunnelsAndCancelsOldTransferWithoutDirectFallback() async throws {
        // CFNetwork bypasses explicit proxies for loopback destinations. The reserved
        // .invalid name has no origin, so only the two local proxies can answer.
        let http = try await MediaProbe(stall: true)
        let socks = try await MediaProbe(host: "::1")
        let route = Mutex<NetworkProxy?>(NetworkProxy(kind: .http, host: "127.0.0.1", port: http.port))
        let pool = BoundedMediaDownload(proxySnapshot: { route.withLock { $0 } })
        defer { pool.invalidate() }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 8
        config.urlCredentialStorage = nil
        let url = URL(string: "https://media-route.invalid:443/media")!
        let pending = Task { await pool.fetch(url, limit: 32, configuration: config, allowsURL: { $0 == url }) }
        defer { pending.cancel() }
        for _ in 0..<200 where http.received.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(http.received.contains { $0.starts(with: "CONNECT media-route.invalid:443".utf8) })
        route.withLock { $0 = NetworkProxy(kind: .socks5, host: "[::1]", port: socks.port) }
        let start = ContinuousClock.now
        _ = pool.currentSession(for: config)
        guard case .failed = await pending.value else { Issue.record("old route accepted"); return }
        #expect(start.duration(to: .now) < .seconds(4))
        guard case .failed = await pool.fetch(url, limit: 32, configuration: config, allowsURL: { $0 == url })
        else { Issue.record("failed proxy accepted"); return }
        #expect(socks.received.contains { $0.first == 5 })
        #expect(pool.activeTransferCount == 0)
    }
}
