import CryptoKit
import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

// Tokens name their user in the first part, as Discord's do: base64("100") and base64("200").
private let tokenA = "MTAw.fixture.a"
private let tokenB = "MjAw.fixture.b"

private final class AccountHttp: HttpTransport, @unchecked Sendable {
    let id: String
    let offline: Bool
    init(_ id: String, offline: Bool) { self.id = id; self.offline = offline }
    func send(request: HttpRequest) async throws -> HttpResponse {
        if request.url.hasSuffix("/auth/logout") { return HttpResponse(status: 204, headers: [], body: Data()) }
        if offline { throw TransportError.Cancelled }
        let body: String
        if request.url.contains("/channels/3/messages") {
            body = #"[{"id":"\#(id)","channel_id":"3","author":{"id":"\#(id)","username":"u"},"content":"from \#(id)","timestamp":"2026-11-09T10:00:00Z"}]"#
        } else if request.url.hasSuffix("/users/@me") {
            body = #"{"id":"\#(id)","username":"user\#(id)","global_name":"User \#(id)"}"#
        } else {
            body = "[]"
        }
        return HttpResponse(status: 200, headers: [], body: Data(body.utf8))
    }
}

private final class AccountWs: WsTransport, @unchecked Sendable {
    let id: String
    let offline: Bool
    init(_ id: String, offline: Bool) { self.id = id; self.offline = offline }
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        if offline { throw TransportError.Cancelled }
        return WsConnectionHandle(connection: AccountSocket(id))
    }
}

private final class AccountSocket: WsConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [String]
    private var pending: CheckedContinuation<WsFrame, any Error>?
    private var closed = false
    init(_ id: String) {
        frames = [
            #"{"op":10,"d":{"heartbeat_interval":41250}}"#,
            #"{"op":0,"s":1,"t":"READY","d":{"session_id":"fixture","user":{"id":"\#(id)","username":"user\#(id)","global_name":"User \#(id)"},"relationships":[],"guilds":[{"id":"2","name":"Guild of \#(id)","channels":[{"id":"3","name":"general","type":0}]}]}}"#,
        ]
    }
    func receive() async throws -> WsFrame {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                if closed { continuation.resume(throwing: TransportError.Cancelled) }
                else if !frames.isEmpty { continuation.resume(returning: .text(text: frames.removeFirst())) }
                else { pending = continuation }
            }
        }
    }
    func send(frame: WsFrame) async throws {}
    func close(code: UInt16, reason: String) {
        lock.withLock { closed = true; pending?.resume(throwing: TransportError.Cancelled); pending = nil }
    }
}

/// One client per connect, in order, all sharing one cache folder.
private final class Clients: @unchecked Sendable {
    private let lock = NSLock()
    private var plan: [(id: String, offline: Bool)]
    private var made: [PaneClient] = []
    let directory: String
    var latest: PaneClient? { lock.withLock { made.last } }
    init(_ plan: [(String, Bool)], directory: String) {
        self.plan = plan.map { (id: $0.0, offline: $0.1) }
        self.directory = directory
    }
    func next() -> PaneClient {
        lock.withLock {
            let step = plan.isEmpty ? (id: "0", offline: true) : plan.removeFirst()
            let client = PaneClient(config: ClientConfig(locale: "en", cacheDir: directory),
                                    http: AccountHttp(step.id, offline: step.offline),
                                    ws: AccountWs(step.id, offline: step.offline))
            made.append(client)
            return client
        }
    }
}

private func cacheFile(_ account: UInt64, in directory: URL) -> URL {
    let digest = SHA256.hash(data: Data(String(account).utf8)).map { String(format: "%02x", $0) }.joined()
    return directory.appending(path: "panecord-account-\(digest).sqlite3")
}

@MainActor private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    // The core spaces two gateway connects ten seconds apart, so allow well past that.
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(condition(), "The expected session transition did not arrive before the deadline")
}

@MainActor @Test func eachAccountKeepsItsOwnHistoryAndForgettingRemovesOnlyThatOne() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "per-account-\(UUID().uuidString)")
    let suite = "per-account-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }
    let accounts = AccountRoster.inMemory()
    _ = accounts.upsert(SavedAccount(id: 200, username: "user200", displayName: "User 200"))
    try accounts.rememberToken(tokenB, for: 200)
    // The way back to A has no network: everything it shows comes from A's own file.
    let clients = Clients([("100", false), ("200", false), ("100", true)], directory: directory.path)
    let session = AppSession(credentials: TokenSlot(tokenA), clientFactory: { clients.next() }, accounts: accounts, toasts: ToastCenter())
    session.mediaPipeline = MediaPipeline(diskCache: false)
    session.coreCacheDirectory = directory.path
    session.makeModel = { AppModel(service: $0, persistsAppearance: false, localStateDefaults: defaults) }

    session.restore()
    try await waitUntil { session.model != nil }
    await session.model?.bootstrap()
    _ = try await #require(clients.latest).channelMessages(channel: 3, before: nil, limit: 50)
    try #require(session.model).setDraft("draft of A", for: 3)

    session.switchAccount(to: 200)
    try await waitUntil { session.model != nil && session.activeAccountID == 200 }
    await session.model?.bootstrap()
    let b = try #require(clients.latest)
    #expect(await b.cachedChannelMessages(channel: 3, limit: 50).allSatisfy { $0.content == "from 200" })
    #expect(try #require(session.model).draft(for: 3).isEmpty)
    _ = try await b.channelMessages(channel: 3, before: nil, limit: 50)
    try #require(session.model).setDraft("draft of B", for: 3)

    session.switchAccount(to: 100)
    try await waitUntil { session.model != nil && session.activeAccountID == 100 }
    let a = try #require(clients.latest)
    #expect(a.hasCachedStartup())
    #expect(await a.cachedChannelMessages(channel: 3, limit: 50).map(\.content) == ["from 100"])
    // The window bootstraps each model it shows; drafts arrive with the account.
    await session.model?.bootstrap()
    #expect(try #require(session.model).draft(for: 3) == "draft of A")

    let kept = cacheFile(100, in: directory)
    let forgotten = cacheFile(200, in: directory)
    #expect(FileManager.default.fileExists(atPath: forgotten.path))
    session.removeAccount(200)
    try await waitUntil { !FileManager.default.fileExists(atPath: forgotten.path) }
    #expect(FileManager.default.fileExists(atPath: kept.path))

    session.signOut()
    await session.stopAndAwaitShutdown(timeout: .seconds(10))
    #expect(!FileManager.default.fileExists(atPath: kept.path))
}

@Test func messageCacheSizeCountsEveryAccountsFile() throws {
    let caches = FileManager.default.temporaryDirectory.appending(path: "per-account-size-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: caches) }
    let core = caches.appending(path: "app.panecord.PaneCord/Core-v1")
    try FileManager.default.createDirectory(at: core, withIntermediateDirectories: true)
    try Data(count: 10).write(to: cacheFile(100, in: core))
    try Data(count: 20).write(to: cacheFile(200, in: core))
    #expect(StorageUsage.measure(in: caches).messages == 30)
}
