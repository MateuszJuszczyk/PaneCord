import Foundation
import PaneCordCore
import Synchronization
import Testing
@testable import PaneCordKit

final class WindowGateway: HttpTransport, WsTransport, WsConnection, @unchecked Sendable {
    private let frames = AsyncStream<String>.makeStream()
    // Keep only counters and the non-secret voice flags under test.
    private let sent = Mutex((beats: 0, resumes: 0, leaves: 0, joins: [(String, Bool, Bool)]()))
    var leaves: Int { sent.withLock { $0.leaves } }
    var heartbeats: Int { sent.withLock { $0.beats } }
    var resumes: Int { sent.withLock { $0.resumes } }
    var joins: [(String, Bool, Bool)] { sent.withLock { $0.joins } }
    func send(request: HttpRequest) async throws -> HttpResponse {
        HttpResponse(status: 200, headers: [], body: Data("[]".utf8))
    }
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        WsConnectionHandle(connection: self)
    }
    func deliver(_ frame: String) { frames.continuation.yield(frame) }
    func receive() async throws -> WsFrame {
        for await frame in frames.stream { return .text(text: frame) }
        throw TransportError.Cancelled
    }
    func send(frame: WsFrame) async throws {
        guard case .text(let text) = frame,
              let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let op = object["op"] as? Int else { return }
        if op == 40 { sent.withLock { $0.beats += 1 } }
        if op == 6 { sent.withLock { $0.resumes += 1 } }
        guard op == 4, let data = object["d"] as? [String: Any] else { return }
        if data["channel_id"] is NSNull { sent.withLock { $0.leaves += 1 }; return }
        guard let channel = data["channel_id"] as? String,
              let mute = data["self_mute"] as? Bool, let deaf = data["self_deaf"] as? Bool else { return }
        sent.withLock { $0.joins.append((channel, mute, deaf)) }
    }
    func close(code: UInt16, reason: String) { frames.continuation.finish() }
}

@MainActor @Test func windowSubscriptionsThroughRust() async throws {
    let gateway = WindowGateway()
    let core = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: gateway, ws: gateway)
    let primary = AppModel(service: CoreDiscordClient(client: core), persistsAppearance: false)
    let registry = WindowModelRegistry()
    let first = UUID(), second = UUID()
    _ = registry.model(for: first, primary: primary)
    let other = registry.model(for: second, primary: primary, persistsAppearance: false)
    let session = AppSession(credentials: WindowCredentials())
    session.windowRegistry = registry
    gateway.deliver(#"{"op":10,"d":{"heartbeat_interval":41250}}"#)
    gateway.deliver(#"{"op":0,"s":1,"t":"READY","d":{"session_id":"fixture","user":{"id":"1","username":"fixture"},"guilds":[]}}"#)
    try core.start(token: "fixture")
    let consumer = Task {
        while let batch = await core.nextChanges() {
            session.consume(batch, model: primary)
        }
    }
    func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }
    do {
        try await waitFor { core.currentUserId() == 1 }
        await primary.select(channel: 3, loadHistory: false)
        let generation = try #require(core.channelTypingGeneration(channel: 3))
        await other.select(channel: 4, loadHistory: false)
        #expect(core.channelTypingGeneration(channel: 3) == generation)
        #expect(core.channelTypingGeneration(channel: 4) != nil)
        let a = try #require(primary.selectedTimeline)
        let b = try #require(other.selectedTimeline)
        gateway.deliver(#"{"op":0,"s":2,"t":"MESSAGE_CREATE","d":{"id":"11","channel_id":"3","author":{"id":"2","username":"friend"},"content":"first","timestamp":"2026-01-01T00:00:00Z","type":0}}"#)
        gateway.deliver(#"{"op":0,"s":3,"t":"MESSAGE_CREATE","d":{"id":"12","channel_id":"4","author":{"id":"2","username":"friend"},"content":"second","timestamp":"2026-01-01T00:00:00Z","type":0}}"#)
        try await waitFor { a.messages.first?.id == 11 && b.messages.first?.id == 12 }
        gateway.deliver(#"{"op":0,"s":4,"t":"MESSAGE_UPDATE","d":{"id":"11","channel_id":"3","content":"edited"}}"#)
        gateway.deliver(#"{"op":0,"s":5,"t":"MESSAGE_DELETE","d":{"id":"12","channel_id":"4"}}"#)
        try await waitFor { a.messages.first?.content == "edited" && b.messages.isEmpty }
        await other.select(channel: 3, loadHistory: false)
        #expect(core.channelTypingGeneration(channel: 4) == nil)
        #expect(core.channelTypingGeneration(channel: 3) == generation)
        registry.release(second)
        await other.service.activate(channel: 4)
        #expect(core.channelTypingGeneration(channel: 4) == nil)
        #expect(core.channelTypingGeneration(channel: 3) == generation)
        registry.release(first)
        #expect(core.channelTypingGeneration(channel: 3) == nil)
        _ = registry.model(for: first, primary: primary)
        #expect(core.channelTypingGeneration(channel: 3) != nil)
        let retained = registry.model(for: second, primary: primary, persistsAppearance: false)
        await retained.service.activate(channel: 4)
        let replacement = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        _ = registry.model(for: first, primary: replacement)
        #expect(core.channelTypingGeneration(channel: 3) == nil)
        #expect(core.channelTypingGeneration(channel: 4) == nil)
        _ = registry.model(for: first, primary: primary)
        let last = registry.model(for: second, primary: primary, persistsAppearance: false)
        await last.service.activate(channel: 4)
        registry.releaseAll()
        #expect(core.channelTypingGeneration(channel: 3) == nil)
        #expect(core.channelTypingGeneration(channel: 4) == nil)
    } catch {
        consumer.cancel()
        await core.shutdown(logout: false)
        throw error
    }
    consumer.cancel()
    await core.shutdown(logout: false)
}

private final class WindowCredentials: SessionCredentialStore, Sendable {
    func load() throws -> String? { nil }
    func save(_ token: String) throws {}
    func remove() throws {}
}
