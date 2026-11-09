import Foundation
import Testing
@testable import PaneCordCore

final class FakeSink: EventSink, @unchecked Sendable {
    private let lock = NSLock()
    private var changes: [StoreChange] = []
    func onChange(change: StoreChange) { lock.lock(); defer { lock.unlock() }; changes.append(change) }
    var hasLog: Bool { lock.lock(); defer { lock.unlock() }; return changes.contains { if case .log = $0 { return true }; return false } }
}
final class FakeHttp: HttpTransport, @unchecked Sendable {
    func send(request: HttpRequest) async throws -> HttpResponse { HttpResponse(status: 204, headers: [], body: Data()) }
}
final class FakeWs: WsTransport, @unchecked Sendable {
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle { throw TransportError.Closed(code: 1006, reason: "fake") }
}
@Test func clientBridgeRoundTrip() async throws {
    let sink = FakeSink()
    let client = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), sink: sink, http: FakeHttp(), ws: FakeWs())
    #expect(!client.version().isEmpty)
    let status = try await client.debugHttpStatus(url: "https://example.com")
    #expect(status == 204)
    #expect(sink.hasLog)
}
