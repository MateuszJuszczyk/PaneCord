import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

final class TokenSlot: SessionCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    private var removals = 0
    var removalCount: Int { lock.withLock { removals } }
    init(_ token: String?) { self.token = token }
    func load() throws -> String? { lock.withLock { token } }
    private var rejectWrites = false
    func refuseWrites() { lock.withLock { rejectWrites = true } }
    func save(_ token: String) throws {
        try lock.withLock {
            if rejectWrites { throw CocoaError(.fileWriteNoPermission) }
            self.token = token
        }
    }
    func remove() throws { lock.withLock { removals += 1; token = nil } }
}

private final class UserHttp: HttpTransport, @unchecked Sendable {
    let id: String
    let revoked: Bool
    let bot: Bool
    init(_ id: String, revoked: Bool = false, bot: Bool = false) {
        self.id = id
        self.revoked = revoked
        self.bot = bot
    }
    func send(request: HttpRequest) async throws -> HttpResponse {
        if revoked {
            return HttpResponse(status: 401, headers: [], body: Data(#"{"message":"401: Unauthorized","code":0}"#.utf8))
        }
        let body = request.url.hasSuffix("/users/@me") ? #"{"bot":\#(bot),"id":"\#(id)","username":"user\#(id)","global_name":"User \#(id)"}"# : "[]"
        return HttpResponse(status: 200, headers: [], body: Data(body.utf8))
    }
}

private final class UserWs: WsTransport, @unchecked Sendable {
    let id: String
    let revoked: Bool
    init(_ id: String, revoked: Bool = false) { self.id = id; self.revoked = revoked }
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        WsConnectionHandle(connection: UserConnection(id, revoked: revoked))
    }
}

private final class UserConnection: WsConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [String]
    private var pending: CheckedContinuation<WsFrame, any Error>?
    private var closed = false
    init(_ id: String, revoked: Bool) {
        // A revoked token is refused by REST; the socket just never gets READY.
        frames = revoked ? [#"{"op":10,"d":{"heartbeat_interval":41250}}"#] : [
            #"{"op":10,"d":{"heartbeat_interval":41250}}"#,
            #"{"op":0,"s":1,"t":"READY","d":{"session_id":"fixture","user":{"id":"\#(id)","username":"user\#(id)","global_name":"User \#(id)"},"relationships":[],"guilds":[{"id":"2","name":"Guild"}]}}"#,
        ]
    }
    func receive() async throws -> WsFrame {
        return try await withCheckedThrowingContinuation { continuation in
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

/// Hands out one client per connect: the account ids it is given, in order.
final class ClientSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var plan: [(id: String, revoked: Bool)]
    private(set) var made = 0
    init(_ plan: [(String, Bool)]) { self.plan = plan.map { (id: $0.0, revoked: $0.1) } }
    func next() -> PaneClient {
        let step = lock.withLock { () -> (id: String, revoked: Bool) in
            made += 1
            return plan.isEmpty ? (id: "1", revoked: false) : plan.removeFirst()
        }
        return PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: UserHttp(step.id, revoked: step.revoked), ws: UserWs(step.id, revoked: step.revoked))
    }
}

@MainActor private func waitUntil(_ timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
}

@MainActor private func makeSession(plan: [(String, Bool)], token: String?, accounts: AccountRoster, toasts: ToastCenter) -> (AppSession, TokenSlot) {
    let slot = TokenSlot(token)
    let sequence = ClientSequence(plan)
    let session = AppSession(credentials: slot, clientFactory: { sequence.next() }, accounts: accounts, toasts: toasts)
    session.mediaPipeline = MediaPipeline(diskCache: false)
    return (session, slot)
}

@MainActor @Test func aConnectedAccountIsSavedForSwitching() async throws {
    let accounts = AccountRoster.inMemory()
    let (session, _) = makeSession(plan: [("1", false)], token: "token-one", accounts: accounts, toasts: ToastCenter())
    session.restore()
    try await waitUntil { session.model != nil }
    #expect(session.activeAccountID == 1)
    #expect(session.savedAccounts.map(\.id) == [1])
    #expect(try accounts.tokens.token(for: 1) == "token-one")
    session.stop()
}

@MainActor @Test func switchingAccountsShowsALoadingSurfaceThenTheNewAccount() async throws {
    let accounts = AccountRoster.inMemory()
    _ = accounts.upsert(SavedAccount(id: 2, username: "user2", displayName: "User 2"))
    try accounts.rememberToken("token-two", for: 2)
    let (session, slot) = makeSession(plan: [("1", false), ("2", false)], token: "token-one", accounts: accounts, toasts: ToastCenter())
    session.restore()
    try await waitUntil { session.model != nil }
    session.switchAccount(to: 2)
    #expect(session.switchingTo?.id == 2, "the window has a surface for the account while it loads")
    #expect(session.model == nil)
    try await waitUntil { session.model != nil }
    #expect(session.activeAccountID == 2)
    #expect(session.switchingTo == nil)
    #expect(try slot.load() == "token-two")
    #expect(Set(session.savedAccounts.map(\.id)) == [1, 2])
    session.stop()
}

@MainActor @Test func aFailedSwitchReturnsToThePreviousAccountAndSaysSo() async throws {
    let accounts = AccountRoster.inMemory()
    _ = accounts.upsert(SavedAccount(id: 3, username: "user3", displayName: "User 3"))
    try accounts.rememberToken("token-three", for: 3)
    let toasts = ToastCenter(lifetime: { _ in .seconds(60) })
    let (session, slot) = makeSession(plan: [("1", false), ("3", true), ("1", false)], token: "token-one", accounts: accounts, toasts: toasts)
    session.restore()
    try await waitUntil { session.model != nil }
    session.switchAccount(to: 3)
    try await waitUntil { session.model != nil && session.activeAccountID == 1 && !toasts.visible.isEmpty }
    #expect(session.activeAccountID == 1)
    #expect(session.error == nil)
    #expect(try slot.load() == "token-one")
    #expect(toasts.visible.first?.message == LocalizedString.string("accounts.switchFailed", "User 3"))
    #expect(slot.removalCount == 0, "a rejected switch never removes the original credential")
    #expect(session.savedAccounts.map(\.id) == [1], "the revoked account is forgotten")
    session.stop()
}

@MainActor @Test func aNotificationForAnotherAccountActsOnThatAccountAfterTheSwitch() async throws {
    let accounts = AccountRoster.inMemory()
    _ = accounts.upsert(SavedAccount(id: 2, username: "user2", displayName: "User 2"))
    try accounts.rememberToken("token-two", for: 2)
    let (session, _) = makeSession(plan: [("1", false), ("2", false)], token: "token-one", accounts: accounts, toasts: ToastCenter())
    session.restore()
    try await waitUntil { session.model != nil }
    // markRead on an account whose channels are not loaded surfaces its unavailable
    // error on that account's model — visible proof the intent reached account 2
    // (and was not dropped by the switch's reset, nor applied to account 1).
    await session.routeNotification(intent: .markRead(channel: 9, message: 9), account: 2)
    try await waitUntil { session.model != nil && session.model?.currentUser?.id == 2 }
    try await waitUntil { session.model?.deepLinkError != nil }
    #expect(session.activeAccountID == 2)
    #expect(session.model?.deepLinkError != nil)
    session.stop()
}

@MainActor @Test func signingOutOneAccountMovesToTheNext() async throws {
    let accounts = AccountRoster.inMemory()
    _ = accounts.upsert(SavedAccount(id: 2, username: "user2", displayName: "User 2"))
    try accounts.rememberToken("token-two", for: 2)
    let (session, slot) = makeSession(plan: [("1", false), ("2", false)], token: "token-one", accounts: accounts, toasts: ToastCenter())
    session.restore()
    try await waitUntil { session.model != nil }
    session.signOut()
    #expect(session.switchingTo?.id == 2)
    try await waitUntil { session.model != nil }
    #expect(session.activeAccountID == 2)
    #expect(session.savedAccounts.map(\.id) == [2], "the account that signed out is gone")
    #expect(try slot.load() == "token-two")
    session.stop()
}

@MainActor @Test func addingAnAccountCanBeCancelledBackToTheRunningOne() async throws {
    let accounts = AccountRoster.inMemory()
    let (session, slot) = makeSession(plan: [("1", false), ("1", false)], token: "token-one", accounts: accounts, toasts: ToastCenter())
    session.restore()
    try await waitUntil { session.model != nil }
    session.beginAddingAccount()
    #expect(session.isAddingAccount)
    #expect(session.model == nil)
    session.cancelAddingAccount()
    #expect(!session.isAddingAccount)
    try await waitUntil { session.model != nil }
    #expect(session.activeAccountID == 1)
    #expect(try slot.load() == "token-one")
    session.stop()
}

@MainActor @Test func theFifthAccountIsTheLastOneThatCanBeAdded() async throws {
    let accounts = AccountRoster.inMemory()
    for id in 2...5 { _ = accounts.upsert(SavedAccount(id: Snowflake(id), username: "u", displayName: "U")) }
    let (session, _) = makeSession(plan: [("1", false)], token: "token-one", accounts: accounts, toasts: ToastCenter())
    session.restore()
    try await waitUntil { session.model != nil }
    #expect(session.savedAccounts.count == 5)
    #expect(!session.canAddAccount)
    session.beginAddingAccount()
    #expect(!session.isAddingAccount)
    #expect(session.model != nil)
    session.stop()
}

@MainActor @Test func aRotatedTokenIsStoredAtOnceAndUsedWhenAdopted() async throws {
    let accounts = AccountRoster.inMemory()
    let (session, slot) = makeSession(plan: [("1", false), ("1", false)], token: "token-one-original", accounts: accounts, toasts: ToastCenter())
    session.restore()
    try await waitUntil { session.model != nil }
    // Held strongly so the replacement cannot reuse its address.
    let before = session.model
    session.storeRotatedToken("token-one-rotated-value")
    #expect(try slot.load() == "token-one-rotated-value")
    #expect(try accounts.tokens.token(for: 1) == "token-one-rotated-value")
    #expect(session.model === before, "the open screen stays until it is done")
    session.adoptRotatedToken()
    try await waitUntil { session.model != nil && session.model !== before }
    #expect(session.model !== before)
    #expect(session.activeAccountID == 1)
    session.stop()
}

@MainActor @Test func accountTeardownClearsThePluginMediaIndex() {
    let host = PluginHost.shared
    host.media.record(guild: 2, emojis: [CustomEmoji(id: 424242, name: "leak", animated: false, url: nil)])
    #expect(host.media.emoji[424242] != nil)
    let (session, _) = makeSession(plan: [], token: nil, accounts: AccountRoster.inMemory(), toasts: ToastCenter())
    session.stop() // account teardown runs resetAttempt
    #expect(host.media.emoji[424242] == nil)
}

@MainActor @Test func restoringCoversLaunchUntilASavedSessionConnects() async throws {
    let accounts = AccountRoster.inMemory()
    let (session, _) = makeSession(plan: [("1", false)], token: "token-one", accounts: accounts, toasts: ToastCenter())
    session.restore()
    // Set synchronously by restore(), before the credential load can resolve.
    #expect(session.isRestoring)
    try await waitUntil { session.model != nil }
    #expect(!session.isRestoring)
    session.stop()
}

@MainActor @Test func restoringClearsWhenLaunchFallsThroughToSignIn() async throws {
    let accounts = AccountRoster.inMemory()
    let (session, _) = makeSession(plan: [("1", false)], token: nil, accounts: accounts, toasts: ToastCenter())
    session.restore()
    #expect(session.isRestoring)
    try await waitUntil { !session.isRestoring }
    #expect(session.model == nil)
    session.stop()
}

@MainActor @Test func failedRosterRemovalDoesNotLogBackIntoTheDepartingAccount() async throws {
    let suite = "panecord.test.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let accounts = AccountRoster(defaults: defaults, tokens: FailingRemoveTokens())
    let (session, slot) = makeSession(plan: [("1", false)], token: "token-one", accounts: accounts, toasts: ToastCenter())
    defer { session.stop() }
    session.restore()
    try await waitUntil { session.model != nil }
    session.signOut()
    #expect(session.switchingTo == nil)
    #expect(session.activeAccountID == nil)
    #expect(session.sessionWarning != nil)
    #expect(session.savedAccounts.map(\.id) == [1])
    #expect(try slot.load() == nil)
}

@MainActor @Test func menuBarOnlyNotificationRequiresASavedOwnerAndOpensOnce() async throws {
    let (session, _) = makeSession(plan: [("1", false)], token: "token-one",
                                   accounts: AccountRoster.inMemory(), toasts: ToastCenter())
    let service = NotificationService.shared
    let previous = service.onAction
    defer { service.onAction = previous; session.stop() }
    session.restore()
    try await waitUntil { session.model != nil }
    var opened = 0
    session.installNotificationFallback { opened += 1 }
    let intent = NotificationIntent.open(channel: 9, message: 9)
    service.onAction?(intent, nil)
    service.onAction?(intent, 99)
    #expect(opened == 0)
    service.onAction?(intent, 1)
    #expect(opened == 1)
    try await waitUntil { session.model?.deepLinkError != nil }
    #expect(session.model?.deepLinkError != nil)
}

@MainActor @Test func forgettingAfterFailedActiveWriteCannotRestoreTheOldAccount() async throws {
    let accounts = AccountRoster.inMemory()
    _ = accounts.upsert(SavedAccount(id: 2, username: "two", displayName: "Two"))
    try accounts.rememberToken("token-two", for: 2)
    let (session, slot) = makeSession(plan: [("1", false), ("2", false)], token: "token-one", accounts: accounts, toasts: ToastCenter())
    defer { session.stop() }
    session.restore()
    try await waitUntil { session.activeAccountID == 1 }
    let security = AccountSecurityModel(service: nil)
    session.bindSecurity(security, account: 1)
    slot.refuseWrites()
    session.switchAccount(to: 2)
    security.accountRemoved()
    try await waitUntil { session.activeAccountID == 2 }
    security.tokenRotated("token-from-old-attempt")
    security.finished()
    #expect(try accounts.tokens.token(for: 2) == "token-two")
    #expect(try slot.load() == "token-one")
    session.removeAccount(1)
    #expect(try slot.persistedCredential() == nil)
    #expect(accounts.account(1) == nil)
    #expect(session.activeAccountID == 2)
}

@MainActor @Test(arguments: [false, true]) func inconsistentRestAndGatewayIdentitiesNeverInstall(bot: Bool) async throws {
    let slot = TokenSlot("token-one")
    let session = AppSession(credentials: slot, clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: UserHttp(bot ? "1" : "2", bot: bot), ws: UserWs("1"))
    }, accounts: .inMemory())
    defer { session.stop() }
    session.restore()
    try await waitUntil { session.error != nil || session.model != nil }
    #expect(session.model == nil)
    #expect(session.savedAccounts.isEmpty)
}

@MainActor @Test func rateLimitSurvivesCoalescedAndLaterDisconnects() {
    let (session, _) = makeSession(plan: [], token: nil, accounts: .inMemory(), toasts: ToastCenter())
    let model = AppModel(persistsAppearance: false)
    session.consume(ChangeBatch(epoch: 1, seq: 1, changes: [
        .sessionInvalid(reason: "rate_limited_4008"), .connection(state: .disconnected)
    ]), model: model)
    let expected = LocalizedString.string("session.connection.rateLimited")
    #expect(session.connectionStatus == expected)
    session.consume(ChangeBatch(epoch: 1, seq: 2, changes: [.connection(state: .disconnected)]), model: model)
    #expect(session.connectionStatus == expected)
    session.stop()
}

@MainActor @Test func firstLaunchWaitsForAcknowledgementBeforeRestoringOrSwitching() async throws {
    let suite = "notice-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let slot = TokenSlot("token-one")
    let clients = ClientSequence([("1", false)])
    let roster = AccountRoster.inMemory()
    _ = roster.upsert(SavedAccount(id: 1, username: "one", displayName: "One"))
    try roster.rememberToken("token-one", for: 1)
    let session = AppSession(credentials: slot, clientFactory: { clients.next() }, accounts: roster,
                             identityDefaults: defaults, requireSignInNotice: true)
    session.mediaPipeline = MediaPipeline(diskCache: false)
    defer { session.stop() }
    let initial = session.navigationAttempt
    session.restore()
    session.switchAccount(to: 1)
    session.signIn()
    session.retry()
    session.presentWebLogin()
    #expect(session.requiresSignInNotice && !session.isRestoring && !session.webLoginPresented)
    #expect(session.navigationAttempt == initial)
    #expect(clients.made == 0)
    session.acknowledgeSignInNotice()
    session.acknowledgeSignInNotice()
    session.restore()
    try await waitUntil { session.activeAccountID == 1 }
    #expect(clients.made == 1)
    #expect(!session.requiresSignInNotice)
    let next = AppSession(credentials: slot, accounts: roster, identityDefaults: defaults, requireSignInNotice: true)
    #expect(!next.requiresSignInNotice)
}
