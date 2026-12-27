import Foundation
import Testing
@testable import PaneCordCore

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url!.path == "/empty" {
            let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if request.url!.path == "/timeout" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "2"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("rate limited".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func nativeHttpPreservesRateLimitResponse() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let transport = URLSessionHttpTransport(session: session)
    let response = try await transport.send(request: HttpRequest(method: "POST", url: "https://test.invalid/limited", headers: [], body: Data([1]), timeoutMs: 1000))
    #expect(response.status == 429)
    #expect(response.body == Data("rate limited".utf8))
    #expect(response.headers.contains { $0.name.lowercased() == "retry-after" && $0.value == "2" })
}

@Test func nativeHttpMapsTimeout() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    do {
        _ = try await URLSessionHttpTransport(session: session).send(request: HttpRequest(method: "GET", url: "https://test.invalid/timeout", headers: [], body: nil, timeoutMs: 1000))
        Issue.record("Expected timeout")
    } catch TransportError.Timeout {} catch { Issue.record("Unexpected error: \(error)") }
}

@Test func networkProxyUrlStringCarriesSchemeHostPortAndCredentials() {
    let proxy = NetworkProxy(kind: .http, host: "proxy.example.com", port: 8080, username: "user", password: "p@ss:word")
    #expect(proxy.urlString == "http://user:p%40ss%3Aword@proxy.example.com:8080")
    let reserved = NetworkProxy(kind: .http, host: "proxy.example.com", port: 8080, username: "a:b", password: "é&/")
    #expect(reserved.urlString == "http://a%3Ab:%C3%A9%26%2F@proxy.example.com:8080")
    let socks = NetworkProxy(kind: .socks5, host: "127.0.0.1", port: 1080)
    #expect(socks.urlString == "socks5h://127.0.0.1:1080")
    let invalid = NetworkProxy(kind: .http, host: "", port: 8080)
    #expect(invalid.urlString == nil)
}

// Explicit opt-in: public gateway HELLO only, no token or account authentication.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PANECORD_NETWORK_TESTS"] == "1"))
func nativeWebSocketHelloThroughRust() async throws {
    let client = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: URLSessionHttpTransport(), ws: URLSessionWsTransport())
    let interval = try await client.debugGatewayHello()
    #expect(interval > 0)
    await client.shutdown(logout: false)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PANECORD_NETWORK_TESTS"] == "1"))
func nativeRemoteAuthProducesQrCode() async throws {
    let client = PaneClient(config: ClientConfig(locale: "pl", cacheDir: ""), http: URLSessionHttpTransport(), ws: URLSessionWsTransport())
    let login = client.beginQrLogin()
    defer { login.cancel() }
    guard let event = await login.nextEvent() else { Issue.record("Remote auth ended before a QR code"); return }
    switch event {
    case .qrCode(let url):
        #expect(url.hasPrefix("https://discord.com/ra/"))
        #expect(url.count > 30)
    case .failed(let message): Issue.record("\(message)")
    default: Issue.record("Unexpected remote auth state")
    }
    await client.shutdown(logout: false)
}

@Test func nativeHttpPreservesEmptySuccess() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let request = HttpRequest(method: "DELETE", url: "https://test.invalid/empty", headers: [], body: nil, timeoutMs: 1000)
    let response = try await URLSessionHttpTransport(session: session).send(request: request)
    #expect(response.status == 204)
    #expect(response.body.isEmpty)
}

@Test func networkProxyAcceptsIPv6WithOrWithoutBracketsAndRejectsAuthorityFragments() {
    for host in ["::1", "[::1]"] {
        let proxy = NetworkProxy(kind: .socks5, host: host, port: 1080)
        #expect(proxy.urlString == "socks5h://[::1]:1080")
        #expect(proxy.networkConfiguration != nil)
    }
    for host in ["proxy:8080", "a%40b", "proxy\\host", "[fake]", "[::1", "x\u{0}x"] {
        #expect(!NetworkProxy(kind: .http, host: host, port: 8080).isValid)
    }
}
