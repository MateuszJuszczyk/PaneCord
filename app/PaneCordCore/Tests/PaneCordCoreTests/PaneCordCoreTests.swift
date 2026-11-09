import Foundation
import Testing
@testable import PaneCordCore

final class FakeHttp: HttpTransport, @unchecked Sendable {
    func send(request: HttpRequest) async throws -> HttpResponse { HttpResponse(status: 204, headers: [], body: Data()) }
}
final class FakeWs: WsTransport, @unchecked Sendable {
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle { throw TransportError.Closed(code: 1006, reason: "fake") }
}
@Test func clientBridgeRoundTrip() async throws {
    let client = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: FakeHttp(), ws: FakeWs())
    #expect(!client.version().isEmpty)
    let status = try await client.debugHttpStatus(url: "https://example.com")
    #expect(status == 204)
    try client.start(token: "token")
    let batch = await client.nextChanges()
    #expect((batch?.seq ?? 0) > 0)
    #expect(batch?.changes.contains { if case .connection = $0 { return true }; return false } == true)
    await client.shutdown(logout: false)
    while await client.nextChanges() != nil {}
}
