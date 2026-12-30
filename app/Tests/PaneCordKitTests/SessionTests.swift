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
    init(extraFrames: [String] = []) { frames.append(contentsOf: extraFrames) }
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
    func deliver(_ frame: String) {
        lock.withLock {
            guard !closed else { return }
            if let pending {
                self.pending = nil
                pending.resume(returning: .text(text: frame))
            } else {
                frames.append(frame)
            }
        }
    }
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
    // Other AppKit suites can occupy the main actor during a concurrent CI run.
    let deadline = ContinuousClock.now + .seconds(60)
    while session.model == nil && session.error == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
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
    // Other AppKit suites can occupy the main actor during a concurrent CI run.
    let deadline = ContinuousClock.now + .seconds(60)
    while session.model == nil && session.error == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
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
    // Generous deadlines: restore and the revoke round-trip run through the core and the
    // main actor, both of which parallel CI load can delay by seconds. The expects below
    // still assert the end states.
    var deadline = Date().addingTimeInterval(60)
    while session.model == nil && session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.model != nil)
    connection.revoke()
    deadline = Date().addingTimeInterval(60)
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
    let deadline = Date().addingTimeInterval(60)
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
    // The offline error arrives after the Gateway's reconnect backoff, which stretches
    // well past the usual window when the suite runs under load (ci-local).
    var deadline = Date().addingTimeInterval(60)
    while session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.error != nil)
    #expect(try credentials.load() != nil)
    session.retry()
    deadline = Date().addingTimeInterval(60)
    while session.model == nil && session.error == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(session.model != nil)
    #expect(session.qrCode == nil)
    session.signOut()
}

@MainActor @Test func aTokenIssuedUnderAnOlderProfileIsDiscardedNotPresented() async throws {
    let suite = "PaneCordTests.staleIdentityProfile"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    defaults.set(1, forKey: "panecord.identityProfileVersion")
    defer { defaults.removePersistentDomain(forName: suite) }
    let credentials = MemoryCredentials()
    let session = AppSession(credentials: credentials, clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: AccountHttp(), ws: AccountWs())
    }, identityDefaults: defaults)
    session.mediaPipeline = MediaPipeline(diskCache: false)
    defer { session.signOut() }
    session.restore()
    // Other AppKit suites can occupy the main actor during a concurrent CI run.
    let deadline = ContinuousClock.now + .seconds(60)
    while (try? credentials.load()) != nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(try credentials.load() == nil)
    #expect(session.model == nil)
}

@MainActor @Test func desktopSuppressedMentionStillReachesInboxThroughSession() {
    let session = AppSession(credentials: MemoryCredentials())
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    let event = NotificationView(channel: 9, message: 42, guild: 2, author: 7, authorName: "Ada",
                                 content: "Hi", mentionsMe: true, mentionsDirectly: false, isQuiet: false, isDm: false, desktopEligible: false)
    session.consume(ChangeBatch(epoch: 1, seq: 1, changes: [.notification(event: event)]), model: model)
    #expect(model.inbox.entries.map(\.message) == [42])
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
    backend.updateStatus = errSecInteractionNotAllowed
    let credentials = SessionKeychain(backend: backend)
    let session = AppSession(credentials: credentials, clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: AccountHttp(), ws: AccountWs())
    })
    session.mediaPipeline = MediaPipeline(diskCache: false)
    session.restore()
    // Other AppKit suites can occupy the main actor during a concurrent CI run.
    let deadline = ContinuousClock.now + .seconds(60)
    while session.model == nil && session.error == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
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
    let registry = WindowModelRegistry()
    session.windowRegistry = registry
    _ = registry.model(for: UUID(), primary: model, persistsAppearance: false)
    let secondID = UUID()
    let second = registry.model(for: secondID, primary: model, persistsAppearance: false)
    await second.select(channel: 9)
    let other = try #require(second.selectedTimeline)
    await model.select(channel: 9)
    let timeline = try #require(model.selectedTimeline)
    let revision = timeline.revision
    let message = MessageView(pollJson: nil, id: 999, channelId: 9, guildId: nil, interactionApplicationId: nil,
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
    #expect(other.messages.contains { $0.id == 999 })
    await model.select(channel: 10)
    session.consume(ChangeBatch(epoch: 1, seq: 3, changes: [.messages(channel: 9, ops: [.remove(id: 999)])]), model: model)
    #expect(!other.messages.contains { $0.id == 999 })
    registry.release(secondID)
    session.consume(ChangeBatch(epoch: 1, seq: 4, changes: [.messages(channel: 9, ops: ops)]), model: model)
    #expect(!other.messages.contains { $0.id == 999 })
}

@MainActor @Test func collapsedMessageBatchRereadsTheWindowInsteadOfApplyingPartialOps() async throws {
    let session = AppSession(credentials: MemoryCredentials())
    let service = MockDiscordClient()
    let guild = try #require(try await service.guilds().first?.allGuilds.first?.id)
    let channel = try #require(try await service.channels(guild: guild).first { $0.kind == .text })
    let model = AppModel(service: service, persistsAppearance: false)
    await model.select(channel: channel.id)
    let timeline = try #require(model.selectedTimeline)
    let served = timeline.messages.map(\.id)
    #expect(!served.isEmpty)
    let message = MessageView(pollJson: nil, id: 424_242, channelId: channel.id, guildId: nil, interactionApplicationId: nil,
        author: MessageAuthor(id: 1, username: "fixture", displayName: "Fixture", avatarUrl: nil, bot: false, nameStyle: nil, nameplate: nil),
        content: "partial", timestampMs: 1000, editedMs: nil, nonce: nil,
        kind: 0, flags: 0, systemText: nil, hideContent: false, mentionsEveryone: false, mentionsMe: false,
        attachments: [], embeds: [], reactions: [], stickers: [], reply: nil, forward: nil,
        pinned: false, tts: false,
        mentions: [], customEmoji: [], components: [])
    session.consume(ChangeBatch(epoch: 1, seq: 1, changes: [.messages(channel: channel.id, ops: [.upsert(message: message), .windowReplaced])]), model: model)
    // The partial op is not applied; the window is re-read from the service instead.
    #expect(!timeline.messages.contains { $0.id == 424_242 })
    let deadline = ContinuousClock.now + .seconds(60)
    while timeline.messages.map(\.id) != served && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(timeline.messages.map(\.id) == served)
}

/// Only the favorites subtree is replaced, just like settings-proto/2. All calls stay in process.
private actor GIFFavoritesTransport: HttpTransport {
    private(set) var methods: [String] = []
    private var version: UInt8 = 7
    private var subtree = Data()

    func send(request: HttpRequest) async throws -> HttpResponse {
        guard request.url.hasSuffix("/users/@me/settings-proto/2") else { return try await AccountHttp().send(request: request) }
        methods.append(request.method)
        if request.method == "PATCH" {
            let body = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
            guard body?["required_data_version"] as? Int == Int(version), let settings = body?["settings"] as? String,
                  let bytes = Data(base64Encoded: settings), bytes.first == 18 else { throw URLError(.badServerResponse) }
            version += 1
            subtree = bytes
        }
        let wire = Data([10, 2, 24, version]) + subtree
        let body = try JSONEncoder().encode(["settings": wire.base64EncodedString()])
        return HttpResponse(status: 200, headers: [], body: body)
    }
}

@MainActor @Test func accountGIFFavoritesRoundTripThroughTheSwiftBridge() async throws {
    let http = GIFFavoritesTransport()
    let core = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: http, ws: AccountWs())
    let service = CoreDiscordClient(client: core)
    try core.start(token: "fixture-session")
    do {
        let deadline = ContinuousClock.now + .seconds(60)
        while core.navigationSnapshot().userId == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(core.navigationSnapshot().userId == 1)
        let store = AccountGIFFavoriteStore(service: service)
        store.reset(account: 1)
        await store.open(account: 1)
        #expect(store.collection?.version == 7)
        let gif = try #require(FavoriteGIF(messageContent: "https://media.tenor.com/wave.gif"))
        await store.set(gif, saved: true, account: 1, generation: store.generation)
        #expect(store.collection?.version == 8)
        #expect(store.collection?.favorites.first?.link == gif.link)
        #expect(store.collection?.favorites.first?.source == gif.source)
        await store.set(gif, saved: false, account: 1, generation: store.generation)
        #expect(store.collection?.version == 9)
        #expect(store.collection?.favorites == [])
        await #expect(throws: CoreError.self) { try await service.accountGIFFavorites(account: 2, change: nil) }
        #expect(await http.methods == ["GET", "GET", "PATCH", "GET", "PATCH"])
    } catch {
        await core.shutdown(logout: false)
        throw error
    }
    await core.shutdown(logout: false)
}

private actor ActiveForumTransport: HttpTransport {
    private(set) var offsets: [UInt32] = []
    private(set) var postReads: [UInt64] = []

    func send(request: HttpRequest) async throws -> HttpResponse {
        guard let url = URLComponents(string: request.url) else { throw URLError(.badURL) }
        let body: String
        let status: UInt16
        if url.path.hasSuffix("/channels/30/threads/search") {
            let query = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            })
            guard request.method == "GET", query["archived"] == "false", query["limit"] == "25",
                  query["sort_by"] == "last_message_time", query["sort_order"] == "desc",
                  let offset = query["offset"].flatMap(UInt32.init)
            else { throw URLError(.badServerResponse) }
            offsets.append(offset)
            switch offset {
            case 0:
                status = 200
                body = """
                {"threads":[{"id":"80","type":11,"parent_id":"30","name":"First","message_count":6,"applied_tags":["7"]},
                            {"id":"70","type":11,"parent_id":"30","name":"Second","flags":2,"applied_tags":["7"]}],
                 "first_messages":[
                    {"id":"70","channel_id":"70","guild_id":"2","author":{"id":"3","username":"poster"},
                     "content":"Original post","timestamp":"2026-01-01T00:00:00Z"},
                    {"id":"81","channel_id":"80","guild_id":"2","author":{"id":"3","username":"poster"},
                     "content":"A reply","timestamp":"2026-01-01T00:00:00Z"}],
                 "members":[{"id":"80","user_id":"1"}],"has_more":true}
                """
            case 2 where offsets.filter({ $0 == 2 }).count == 1:
                status = 403
                body = #"{"code":50013,"message":"Missing Permissions"}"#
            case 2:
                status = 200
                body = """
                {"threads":[{"id":"70","type":11,"parent_id":"30","name":"Second","flags":2,"applied_tags":["7"]},
                            {"id":"60","type":11,"parent_id":"30","name":"Third","flags":2,"message_count":0,"applied_tags":["8"]}],
                 "has_more":false}
                """
            default:
                throw URLError(.badServerResponse)
            }
        } else if url.path.hasSuffix("/channels/80") {
            guard request.method == "GET" else { throw URLError(.badServerResponse) }
            postReads.append(80)
            status = 200
            body = """
            {"id":"80","type":11,"guild_id":"2","parent_id":"30","name":"First","flags":0,
             "last_message_id":"82","message_count":0,"applied_tags":["7"],"thread_metadata":{"archived":false}}
            """
        } else if url.path.hasSuffix("/channels/999") {
            postReads.append(999)
            throw URLError(.badServerResponse)
        } else if url.path.hasSuffix("/channels/30") {
            status = 200
            body = """
            {"id":"30","type":15,"guild_id":"2","name":"forum",
             "available_tags":[{"id":"7","name":"Questions"},{"id":"8","name":"Answers"}]}
            """
        } else if url.path.hasSuffix("/guilds/2/threads/active") {
            // A permission error from a later page must not fall through to the guild route.
            Issue.record("Unexpected guild-wide fallback")
            throw URLError(.badServerResponse)
        } else {
            return try await AccountHttp().send(request: request)
        }
        return HttpResponse(status: status, headers: [], body: Data(body.utf8))
    }
}

@MainActor @Test func activeForumReconcilesGatewayActivityThroughAppSession() async throws {
    let http = ActiveForumTransport()
    let ws = AccountConnection(extraFrames: [
        #"{"op":0,"s":2,"t":"GUILD_CREATE","d":{"id":"2","name":"Fixture Guild","channels":[{"id":"30","type":15,"name":"forum"}],"roles":[{"id":"2","name":"@everyone","permissions":"1024"}]}}"#
    ])
    let core = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: http, ws: AccountWs(connection: ws))
    let service = CoreDiscordClient(client: core)
    let model = AppModel(service: service, persistsAppearance: false)
    let session = AppSession(credentials: MemoryCredentials())
    try core.start(token: "fixture-session")
    var sawForumGuild = false
    let consumer = Task {
        while let batch = await core.nextChanges() {
            guard !Task.isCancelled else { return }
            session.consume(batch, model: model)
            if batch.changes.contains(where: { if case .channelsChanged(guild: 2) = $0 { return true }; return false }) {
                sawForumGuild = true
            }
        }
    }
    func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await condition())
    }
    do {
        try await waitFor { sawForumGuild }
        model.scope = .guild(2)
        await model.select(channel: 30, loadHistory: false)
        let forum = ForumModel(parent: Channel(id: 30, guildID: 2, name: "forum", kind: .forum, position: 0),
                               service: service)
        model.attachForum(forum)
        await forum.load(.active)
        #expect(forum.visibleThreads.map(\.id) == [70, 80])
        #expect(forum.visibleThreads.last?.threadReplyCount == 6)

        ws.deliver(#"{"op":0,"s":3,"t":"MESSAGE_CREATE","d":{"id":"81","channel_id":"80","guild_id":"2","author":{"id":"7","username":"reply"},"timestamp":"2026-01-01T00:00:00Z","content":"Reply one"}}"#)
        ws.deliver(#"{"op":0,"s":4,"t":"MESSAGE_CREATE","d":{"id":"82","channel_id":"80","guild_id":"2","author":{"id":"7","username":"reply"},"timestamp":"2026-01-01T00:00:01Z","content":"Reply two"}}"#)
        ws.deliver(#"{"op":0,"s":5,"t":"MESSAGE_CREATE","d":{"id":"83","channel_id":"999","guild_id":"2","author":{"id":"7","username":"reply"},"timestamp":"2026-01-01T00:00:02Z","content":"Another channel"}}"#)
        try await waitFor {
            forum.visibleThreads.last?.latestMessageID == 82 && forum.visibleThreads.last?.threadReplyCount == 0
        }
        #expect(await http.postReads == [80])

        ws.deliver(#"{"op":0,"s":6,"t":"THREAD_UPDATE","d":{"id":"80","guild_id":"2","parent_id":"30","type":11,"flags":2,"message_count":1,"thread_metadata":{"archived":false}}}"#)
        try await waitFor { forum.visibleThreads.first?.threadReplyCount == 1 }
        #expect(forum.visibleThreads.map(\.id) == [80, 70])
        #expect(await http.postReads == [80])
        ws.deliver(#"{"op":0,"s":7,"t":"THREAD_DELETE","d":{"id":"80","guild_id":"2","parent_id":"30","type":11}}"#)
        try await waitFor { forum.visibleThreads.map(\.id) == [70] }
        #expect(forum.list.starterMessages[70]?.content == "Original post")
        #expect(forum.list.canLoadMore)
        model.detachForum(forum)
    } catch {
        consumer.cancel()
        await core.shutdown(logout: false)
        throw error
    }
    consumer.cancel()
    await core.shutdown(logout: false)
    await consumer.value
}

@MainActor @Test func activeForumPagesThroughTheSwiftBridgeAndRetriesTheSameOffset() async throws {
    let http = ActiveForumTransport()
    let core = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: http, ws: AccountWs())
    let service = CoreDiscordClient(client: core)
    try core.start(token: "fixture-session")
    do {
        let deadline = ContinuousClock.now + .seconds(60)
        while core.navigationSnapshot().userId == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(core.navigationSnapshot().userId == 1)
        let parent = Channel(id: 30, guildID: 2, name: "forum", kind: .forum, position: 0)
        let forum = ForumModel(parent: parent, service: service)
        await forum.load(.active)
        #expect(forum.visibleThreads.map(\.id) == [70, 80])
        #expect(forum.visibleThreads.last?.threadReplyCount == 6)
        #expect(forum.visibleThreads.last?.isThreadMember == true)
        #expect(forum.list.starterMessages[70]?.content == "Original post")
        #expect(forum.list.starterMessages[80] == nil)
        forum.toggleTag(8)
        #expect(forum.visibleThreads.isEmpty)
        #expect(forum.list.canLoadMore)

        await forum.loadMore(in: .active)
        #expect(forum.list.error != nil)
        #expect(forum.list.threads.map(\.id) == [80, 70])
        #expect(forum.list.canLoadMore)

        await forum.loadMore(in: .active)
        #expect(forum.list.error == nil)
        #expect(forum.visibleThreads.map(\.id) == [60])
        #expect(forum.visibleThreads.first?.threadReplyCount == 0)
        forum.clearTags()
        #expect(forum.visibleThreads.map(\.id) == [70, 60, 80])
        #expect(forum.list.starterMessages[70]?.content == "Original post")
        #expect(!forum.list.canLoadMore)
        #expect(await http.offsets == [0, 2, 2])
    } catch {
        await core.shutdown(logout: false)
        throw error
    }
    await core.shutdown(logout: false)
}

private actor MessageRequestTransport: HttpTransport {
    private(set) var acceptCount = 0
    private(set) var sentCount = 0

    func send(request: HttpRequest) async throws -> HttpResponse {
        if request.url.hasSuffix("/channels/92/recipients/@me") {
            let body = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Int]
            guard request.method == "PUT", body == ["consent_status": 2] else { throw URLError(.badServerResponse) }
            acceptCount += 1
            return HttpResponse(status: 204, headers: [], body: Data())
        }
        if request.method == "POST", request.url.hasSuffix("/channels/91/messages") {
            let body = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
            guard body?["content"] as? String == "Hello" else { throw URLError(.badServerResponse) }
            sentCount += 1
            let message = """
            {"id":"110","channel_id":"91","author":{"id":"1","username":"fixture",
             "avatar_decoration_data":{"asset":"a_0123456789abcdef","sku_id":"7"}},
             "content":"Hello","timestamp":"2026-01-01T00:00:00Z","type":0}
            """
            return HttpResponse(status: 200, headers: [], body: Data(message.utf8))
        }
        if request.url.contains("/users/@me/relationships/") && request.method != "GET" {
            Issue.record("Accepting a DM should never write to the friends list")
            throw URLError(.badServerResponse)
        }
        return try await AccountHttp().send(request: request)
    }
}

@MainActor @Test func privateChannelIdentityAndMessageConsentRoundTripThroughTheSwiftBridge() async throws {
    let http = MessageRequestTransport()
    let frames = [
        #"{"op":0,"s":2,"t":"CHANNEL_CREATE","d":{"id":"91","type":1,"recipients":[{"id":"11","username":"ordinary"}]}}"#,
        #"{"op":0,"s":3,"t":"CHANNEL_CREATE","d":{"id":"92","type":1,"is_message_request":true,"recipients":[{"id":"12","username":"pending"}]}}"#,
        #"{"op":0,"s":4,"t":"CHANNEL_CREATE","d":{"id":"93","type":3,"name":"Group","icon":"1234567890abcdef","recipients":[{"id":"13","username":"member"}]}}"#,
    ]
    let core = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: http,
                          ws: AccountWs(connection: AccountConnection(extraFrames: frames)))
    let service = CoreDiscordClient(client: core)
    try core.start(token: "fixture-session")
    do {
        let deadline = ContinuousClock.now + .seconds(60)
        while core.projectedPrivateChannels().count < 3 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        try #require(model.privateChannels.count == 3)
        #expect(!model.isMessageRequest(91))
        #expect(model.isMessageRequest(92))
        let group = try #require(model.privateChannels.first { $0.id == 93 })
        #expect(group.isGroup)
        #expect(group.iconURL?.host == "cdn.discordapp.com")
        #expect(group.iconURL?.path == "/channel-icons/93/1234567890abcdef.png")

        await model.select(scope: .home)
        await model.select(channel: 91)
        let ownUser = try #require(model.currentUser)
        let timeline = try #require(model.selectedTimeline)
        #expect(await timeline.send("Hello", author: ownUser))
        #expect(await http.sentCount == 1)
        #expect(timeline.messages.first?.author.avatarDecoration?.asset == "a_0123456789abcdef")

        #expect(await model.acceptMessageRequest(92))
        #expect(!model.isMessageRequest(92))
        #expect(try await service.privateChannels().first { $0.id == 92 }?.isMessageRequest == false)
        #expect(await http.acceptCount == 1)
    } catch {
        await core.shutdown(logout: false)
        throw error
    }
    await core.shutdown(logout: false)
}

@MainActor @Test func stopAndAwaitShutdownCompletesClientShutdownWithinTimeout() async throws {
    let credentials = MemoryCredentials()
    let session = AppSession(credentials: credentials, clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: AccountHttp(), ws: AccountWs())
    })
    session.mediaPipeline = MediaPipeline(diskCache: false)
    session.restore()
    let deadline = Date().addingTimeInterval(60)
    while session.model == nil && session.error == nil && Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(session.model != nil)
    await session.stopAndAwaitShutdown(timeout: .seconds(1.5))
    #expect(session.model == nil)
}
