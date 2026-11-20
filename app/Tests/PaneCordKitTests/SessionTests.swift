import Foundation
import Security
import PaneCordCore
import Testing
@testable import PaneCordKit

private final class MemoryCredentials: SessionCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String? = "fixture-session"
    var failsSave = false
    func load() throws -> String? { lock.withLock { token } }
    func save(_ token: String) throws { if failsSave { throw KeychainFailure(status: -25308) }; lock.withLock { self.token = token } }
    func remove() throws { lock.withLock { token = nil } }
}
private final class AccountHttp: HttpTransport, @unchecked Sendable {
    func send(request: HttpRequest) async throws -> HttpResponse {
        let body: String
        if request.url.hasSuffix("/users/@me") { body = #"{"id":"1","username":"fixture","global_name":"Fixture User"}"# }
        else if request.url.contains("/guilds/2/channels") { body = #"[{"id":"3","guild_id":"2","name":"general","type":0}]"# }
        else { body = "[]" }
        return HttpResponse(status: 200, headers: [], body: Data(body.utf8))
    }
}
private final class AccountWs: WsTransport, @unchecked Sendable {
    let connection: AccountConnection
    init(connection: AccountConnection = AccountConnection()) { self.connection = connection }
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        WsConnectionHandle(connection: connection)
    }
}
private final class AccountConnection: WsConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var frames = [
        #"{"op":10,"d":{"heartbeat_interval":41250}}"#,
        #"{"op":0,"s":1,"t":"READY","d":{"session_id":"fixture","user":{"id":"1","username":"fixture","global_name":"Fixture User"},"relationships":[{"id":"4","type":1,"user":{"id":"4","username":"friend"}}],"guilds":[{"id":"2","name":"Fixture Guild"}]}}"#
    ]
    private var pending: CheckedContinuation<WsFrame, any Error>?
    private var closed = false
    private var closeError: TransportError = .Cancelled
    func receive() async throws -> WsFrame {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                if closed { continuation.resume(throwing: closeError) }
                else if !frames.isEmpty { continuation.resume(returning: .text(text: frames.removeFirst())) }
                else { pending = continuation }
            }
        }
    }
    func send(frame: WsFrame) async throws {}
    func revoke() {
        lock.withLock {
            closed = true; closeError = .Closed(code: 4004, reason: "fixture revocation")
            pending?.resume(throwing: closeError); pending = nil
        }
    }
    func close(code: UInt16, reason: String) {
        lock.withLock { closed = true; pending?.resume(throwing: TransportError.Cancelled); pending = nil }
    }
}

@MainActor @Test func savedSessionLoadsAccountThenSignsOutLocally() async throws {
    let credentials = MemoryCredentials()
    let session = AppSession(credentials: credentials, clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: AccountHttp(), ws: AccountWs())
    })
    session.mediaPipeline = MediaPipeline(diskCache: false)
    session.restore()
    let deadline = Date().addingTimeInterval(5)
    while session.model == nil && session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    let model = try #require(session.model)
    await model.bootstrap()
    #expect(model.currentUser?.displayName == "Fixture User")
    #expect(model.selectedGuild?.name == "Fixture Guild")
    #expect(model.selectedChannel?.name == "general")
    #expect(model.selectedTimeline?.isLoaded == true)
    await model.refreshFriends()
    #expect(model.friends.map(\.id) == [4])
    session.signOut()
    #expect(model.friends.isEmpty)
    #expect(!model.showingFriends)
    #expect(session.model == nil)
    #expect(try credentials.load() == nil)
}

@MainActor @Test func keychainSaveFailureKeepsValidSessionOpen() async throws {
    let credentials = MemoryCredentials()
    credentials.failsSave = true
    let session = AppSession(credentials: credentials, clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: AccountHttp(), ws: AccountWs())
    })
    session.mediaPipeline = MediaPipeline(diskCache: false)
    session.restore()
    let deadline = Date().addingTimeInterval(5)
    while session.model == nil && session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.model != nil)
    #expect(session.error == nil)
    #expect(session.sessionWarning != nil)
    session.signOut()
}
@MainActor @Test func revokedTokenReturnsToLoginAndRemovesCredential() async throws {
    let credentials = MemoryCredentials()
    let connection = AccountConnection()
    let session = AppSession(credentials: credentials, clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: AccountHttp(), ws: AccountWs(connection: connection))
    })
    session.mediaPipeline = MediaPipeline(diskCache: false)
    session.restore()
    var deadline = Date().addingTimeInterval(5)
    while session.model == nil && session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.model != nil)
    connection.revoke()
    deadline = Date().addingTimeInterval(5)
    while session.model != nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.model == nil)
    #expect(session.error != nil)
    #expect(try credentials.load() == nil)
}
private final class OfflineOnce: HttpTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var offline = true
    func send(request: HttpRequest) async throws -> HttpResponse {
        // READY settings may race the account fetch; only the intended account request fails.
        let fails = request.url.hasSuffix("/users/@me") && lock.withLock { let value = offline; offline = false; return value }
        if fails { throw TransportError.Network(message: "offline fixture") }
        return try await AccountHttp().send(request: request)
    }
}
private final class OfflineOnceWs: WsTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var offline = true
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        let fail = lock.withLock { let value = offline; offline = false; return value }
        if fail { throw TransportError.Network(message: "offline fixture") }
        return try await AccountWs().connect(url: url, headers: headers, maxMessageBytes: maxMessageBytes)
    }
}
private final class AlwaysFailingHttp: HttpTransport, @unchecked Sendable {
    func send(request: HttpRequest) async throws -> HttpResponse {
        throw TransportError.Network(message: "offline fixture")
    }
}
private final class AlwaysFailingWs: WsTransport, @unchecked Sendable {
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        throw TransportError.Network(message: "offline fixture")
    }
}
@MainActor @Test func cachedAccountStartsWithoutNetwork() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("panecord-cache-\(UUID().uuidString)", isDirectory: true)
    let seed = PaneClient(config: ClientConfig(locale: "en", cacheDir: dir.path), http: AccountHttp(), ws: AccountWs())
    try seed.start(token: "fixture-session")
    while let batch = await seed.nextChanges() {
        if batch.changes.contains(where: { if case .guildListInvalidated = $0 { return true }; return false }) { break }
    }
    await seed.shutdown(logout: false)
    let session = AppSession(credentials: MemoryCredentials(), clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: dir.path), http: AlwaysFailingHttp(), ws: AlwaysFailingWs())
    })
    session.mediaPipeline = MediaPipeline(diskCache: false)
    session.restore()
    var deadline = Date().addingTimeInterval(5)
    while session.model == nil && session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.model != nil)
    #expect(session.error == nil)
    if let model = session.model { await model.bootstrap() }
    #expect(session.model?.guildNodes.contains { $0.allGuilds.contains { $0.name == "Fixture Guild" } } == true)
    session.signOut()
    try? FileManager.default.removeItem(at: dir)
}

@MainActor @Test func offlineRestoreRetriesStoredTokenWithoutQr() async throws {
    let credentials = MemoryCredentials()
    let http = OfflineOnce()
    let session = AppSession(credentials: credentials, clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: http, ws: OfflineOnceWs())
    })
    session.mediaPipeline = MediaPipeline(diskCache: false)
    session.restore()
    var deadline = Date().addingTimeInterval(5)
    while session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.error != nil)
    #expect(try credentials.load() != nil)
    session.retry()
    deadline = Date().addingTimeInterval(5)
    while session.model == nil && session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.model != nil)
    #expect(session.qrCode == nil)
    session.signOut()
}

@MainActor @Suite struct SessionResetTests {
    @Test func resetAndEpochChangeDiscardInactiveTimelinesAndRejectOldEpoch() {
        let session = AppSession(credentials: MemoryCredentials())
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        let first = model.timeline(for: 9)
        session.consume(ChangeBatch(epoch: 1, seq: 1, changes: [.reset]), model: model)
        let second = model.timeline(for: 9)
        #expect(first !== second)
        session.consume(ChangeBatch(epoch: 2, seq: 1, changes: []), model: model)
        let third = model.timeline(for: 9)
        #expect(second !== third)
        session.consume(ChangeBatch(epoch: 1, seq: 2, changes: [.reset]), model: model)
        #expect(third === model.timeline(for: 9))
    }
}

@MainActor @Test func migrationAndSubsequentSaveFailureKeepRestoredSessionOpen() async throws {
    let backend = FakeKeychain()
    backend.addStatus = errSecInteractionNotAllowed
    let credentials = SessionKeychain(backend: backend)
    let session = AppSession(credentials: credentials, clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: AccountHttp(), ws: AccountWs())
    })
    session.mediaPipeline = MediaPipeline(diskCache: false)
    session.restore()
    let deadline = Date().addingTimeInterval(5)
    while session.model == nil && session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.model != nil)
    #expect(session.error == nil)
    #expect(credentials.requiresLoginAfterRestart)
    #expect(session.sessionWarning == LocalizedString.string("session.persistenceWarning"))
    #expect(session.sessionWarning?.contains("synthetic-session") == false)
    session.signOut()
    #expect(try credentials.load() == nil)
}

@MainActor @Test func messageBatchConsumeCommitsOnceAndRejectsStaleEpoch() async throws {
    let session = AppSession(credentials: MemoryCredentials())
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    await model.select(channel: 9)
    let timeline = try #require(model.selectedTimeline)
    let revision = timeline.revision
    let message = MessageView(pollJson: nil, id: 999, channelId: 9, guildId: nil,
        author: MessageAuthor(id: 1, username: "fixture", displayName: "Fixture", avatarUrl: nil, bot: false, nameStyle: nil, nameplate: nil),
        content: "synthetic", timestampMs: 1000, editedMs: nil, nonce: nil,
        kind: 0, flags: 0, systemText: nil, hideContent: false, mentionsEveryone: false, mentionsMe: false,
        attachments: [], embeds: [], reactions: [], stickers: [], reply: nil, forward: nil,
        pinned: false, tts: false,
        mentions: [], customEmoji: [], components: [])
    let ops: [MessageOp] = [.upsert(message: message), .remove(id: 999), .upsert(message: message)]
    session.consume(ChangeBatch(epoch: 1, seq: 1, changes: [.messages(channel: 9, ops: ops)]), model: model)
    #expect(timeline.revision == revision + 1)
    #expect(timeline.messages.contains { $0.id == 999 })
    session.consume(ChangeBatch(epoch: 0, seq: 2, changes: [.messages(channel: 9, ops: [.remove(id: 999)])]), model: model)
    #expect(timeline.revision == revision + 1)
}
