import Foundation
import PaneCordCore
import Security
import Testing
@testable import PaneCordKit

/// The login keychain as macOS keeps it for an app without an Apple team: any build with the
/// right certificate finds an item and may replace it, only the build that wrote it last may
/// read it, and anybody else needs the person's permission.
private final class SharedKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: (secret: Data, attributes: [String: Any], writer: String)] = [:]
    private var questions = 0
    private var allows = true
    private var dialog: DispatchSemaphore?
    var timesAsked: Int { lock.withLock { questions } }
    func answer(_ allow: Bool) { lock.withLock { allows = allow } }
    /// From now on the dialog stays open until `close`, as the one of macOS does.
    func holdDialog() { lock.withLock { dialog = DispatchSemaphore(value: 0) } }
    func closeDialog() { lock.withLock { let open = dialog; dialog = nil; return open }?.signal() }

    struct Build: SessionKeychainBackend {
        let name: String
        let keychain: SharedKeychain
        private func key(_ query: [String: Any]) -> String {
            "\(query[kSecAttrService as String] ?? "") \(query[kSecAttrAccount as String] ?? "")"
        }
        private func read(_ query: [String: Any], asking: Bool) -> (OSStatus, Any?) {
            keychain.lock.withLock {
                guard let item = keychain.items[key(query)] else { return (errSecItemNotFound, nil) }
                let withData = query[kSecReturnData as String] as? Bool == true
                if withData, item.writer != name {
                    guard asking else { return (errSecAuthFailed, nil) }
                    keychain.questions += 1
                    guard keychain.allows else { return (errSecUserCanceled, nil) }
                }
                guard query[kSecReturnAttributes as String] as? Bool == true else { return (errSecSuccess, item.secret) }
                var found = item.attributes
                if withData { found[kSecValueData as String] = item.secret }
                return (errSecSuccess, found)
            }
        }
        func copy(_ query: [String: Any]) -> (OSStatus, Any?) { read(query, asking: false) }
        func copyAskingPermission(_ query: [String: Any]) -> (OSStatus, Any?) {
            keychain.lock.withLock { keychain.dialog }?.wait()
            return read(query, asking: true)
        }
        func add(_ attributes: [String: Any]) -> OSStatus {
            keychain.lock.withLock {
                guard keychain.items[key(attributes)] == nil else { return errSecDuplicateItem }
                keychain.items[key(attributes)] = (attributes[kSecValueData as String] as? Data ?? Data(), attributes, name)
                return errSecSuccess
            }
        }
        func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
            keychain.lock.withLock {
                guard var item = keychain.items[key(query)] else { return errSecItemNotFound }
                item.attributes.merge(values) { _, new in new }
                if let secret = values[kSecValueData as String] as? Data { item = (secret, item.attributes, name) }
                keychain.items[key(query)] = item
                return errSecSuccess
            }
        }
        func delete(_ query: [String: Any]) -> OSStatus {
            keychain.lock.withLock { keychain.items.removeValue(forKey: key(query)) == nil ? errSecItemNotFound : errSecSuccess }
        }
    }

    func build(_ name: String) -> Build { Build(name: name, keychain: self) }
    func session(_ name: String) -> SessionKeychain { SessionKeychain(backend: build(name), suffix: ".signed") }
    func accounts(_ name: String) -> KeychainAccountTokenStore { KeychainAccountTokenStore(backend: build(name), suffix: ".signed") }
}

private func needsPermission(_ read: () throws -> String?) -> Bool {
    do { _ = try read(); return false } catch { return (error as? KeychainFailure)?.needsPermission == true }
}

@Test func anUpdateReadsTheSavedLoginOnceItMay() throws {
    let keychain = SharedKeychain()
    try keychain.session("old").save("token")
    #expect(needsPermission { try keychain.session("new").load() })
    #expect(keychain.timesAsked == 0, "a launch never opens a system dialog by itself")
    #expect(try keychain.session("new").loadAskingPermission() == "token")
    #expect(try keychain.session("new").load() == "token", "the item belongs to the new build now")
    #expect(keychain.timesAsked == 1)
}

@Test func aRefusedPermissionKeepsTheSavedLogin() throws {
    let keychain = SharedKeychain()
    try keychain.session("old").save("token")
    keychain.answer(false)
    #expect(needsPermission { try keychain.session("new").loadAskingPermission() })
    #expect(try keychain.session("old").load() == "token")
    keychain.answer(true)
    #expect(try keychain.session("new").loadAskingPermission() == "token")
}

@Test func aSavedAccountBecomesReadableForTheUpdateToo() throws {
    let keychain = SharedKeychain()
    try keychain.accounts("old").save("token", for: 42)
    #expect(needsPermission { try keychain.accounts("new").token(for: 42) })
    #expect(try keychain.accounts("new").tokenAskingPermission(for: 42) == "token")
    #expect(try keychain.accounts("new").token(for: 42) == "token")
    #expect(keychain.timesAsked == 1)
}

@Test func theRunningAccountIsTakenOverWithoutAskingAgain() throws {
    let suite = "permission.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let keychain = SharedKeychain()
    try AccountRoster(defaults: defaults, tokens: keychain.accounts("old")).rememberToken("token", for: 42)
    try AccountRoster(defaults: defaults, tokens: keychain.accounts("new")).rememberToken("token", for: 42)
    #expect(try keychain.accounts("new").token(for: 42) == "token")
    #expect(keychain.timesAsked == 0)
}

@MainActor private final class Launch {
    let keychain = SharedKeychain()
    let defaults: UserDefaults
    let toasts = ToastCenter()
    private let suite = "permission.\(UUID().uuidString)"
    init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }
    deinit { UserDefaults().removePersistentDomain(forName: suite) }

    func roster(_ build: String) -> AccountRoster { AccountRoster(defaults: defaults, tokens: keychain.accounts(build)) }
    func session(_ build: String, users: String...) -> AppSession {
        let clients = ClientSequence(users.map { ($0, false) })
        let session = AppSession(credentials: keychain.session(build), clientFactory: { clients.next() },
                                 accounts: roster(build), toasts: toasts, identityDefaults: defaults)
        session.mediaPipeline = MediaPipeline(diskCache: false)
        return session
    }
    func wait(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(60)
        while !condition() {
            try #require(Date() < deadline, "timed out")
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor @Test func aLaunchAfterAnUpdateOffersTheSavedLogin() async throws {
    let launch = try Launch()
    try launch.keychain.session("old").save("token")
    let session = launch.session("new", users: "1")
    defer { session.stop() }
    session.restore()
    try await launch.wait { session.savedLoginNeedsPermission }
    #expect(!session.isRestoring && !session.isBusy && session.qrCode == nil)
    #expect(session.error == nil, "nothing failed, and nobody has to sign in again")
    #expect(launch.keychain.timesAsked == 0)

    launch.keychain.answer(false)
    session.useSavedLogin()
    try await launch.wait { !session.isBusy }
    #expect(session.savedLoginNeedsPermission && session.error == nil && session.model == nil)

    launch.keychain.answer(true)
    session.useSavedLogin()
    try await launch.wait { session.model != nil }
    #expect(session.activeAccountID == 1 && !session.savedLoginNeedsPermission)
    #expect(session.sessionWarning == nil)
    #expect(launch.keychain.timesAsked == 2)
    #expect(try launch.roster("new").tokens.token(for: 1) == "token")
}

@MainActor @Test func aLoginOfAnOlderProfileIsNotWorthAsking() async throws {
    let launch = try Launch()
    try launch.keychain.session("old").save("token")
    launch.defaults.set(-1, forKey: "panecord.identityProfileVersion")
    let session = launch.session("new", users: "1")
    defer { session.stop() }
    session.restore()
    try await launch.wait { session.error != nil }
    #expect(!session.savedLoginNeedsPermission)
    #expect(session.error == PreviousLogin().localizedDescription)
}

@MainActor @Test func choosingAnAccountOfTheOldBuildAsksForItsLogin() async throws {
    let launch = try Launch()
    try launch.roster("old").rememberToken("token-two", for: 2)
    let accounts = launch.roster("new")
    accounts.upsert(SavedAccount(id: 2, username: "two", displayName: "Two"))
    try launch.keychain.session("new").save("token-one")
    let session = launch.session("new", users: "1", "2")
    defer { session.stop() }
    session.restore()
    try await launch.wait { session.model != nil }

    launch.keychain.answer(false)
    session.switchAccount(to: 2)
    try await launch.wait { !launch.toasts.visible.isEmpty }
    #expect(session.activeAccountID == 1 && session.model != nil, "a refusal changes nothing")
    #expect(accounts.account(2) != nil)

    launch.keychain.answer(true)
    session.switchAccount(to: 2)
    try await launch.wait { session.activeAccountID == 2 && session.model != nil }
    #expect(launch.keychain.timesAsked == 2)
}

@MainActor @Test func signingOutDoesNotAskForTheNextAccount() async throws {
    let launch = try Launch()
    try launch.roster("old").rememberToken("token-two", for: 2)
    launch.roster("new").upsert(SavedAccount(id: 2, username: "two", displayName: "Two"))
    try launch.keychain.session("new").save("token-one")
    let session = launch.session("new", users: "1")
    defer { session.stop() }
    session.restore()
    try await launch.wait { session.model != nil }
    session.signOut()
    #expect(session.savedAccounts.map(\.id) == [2] && !session.isBusy)
    #expect(!session.isAwaitingPermission, "nobody chose that account, so macOS is not asked")
}

@MainActor @Test func nothingElseStartsWhileMacOSWaitsForAnAnswer() async throws {
    let launch = try Launch()
    let old = launch.roster("old"), accounts = launch.roster("new")
    for id in [2, 3] as [Snowflake] {
        try old.rememberToken("token-\(id)", for: id)
        accounts.upsert(SavedAccount(id: id, username: "user\(id)", displayName: "User \(id)"))
    }
    try launch.keychain.session("old").save("token-one")
    let session = launch.session("new", users: "2")
    defer { session.stop() }
    session.restore()
    try await launch.wait { session.savedLoginNeedsPermission }

    launch.keychain.holdDialog()
    session.switchAccount(to: 2)
    #expect(session.isAwaitingPermission && session.isBusy)
    let attempt = session.navigationAttempt
    session.switchAccount(to: 3)
    session.useSavedLogin()
    session.retry()
    #expect(session.navigationAttempt == attempt, "a second choice waits for the answer to the first")
    launch.keychain.closeDialog()
    try await launch.wait { session.model != nil }
    #expect(session.activeAccountID == 2 && !session.isAwaitingPermission)
    #expect(launch.keychain.timesAsked == 1)
}

@MainActor @Test func aLateAnswerDoesNotUndoANewerSignIn() async throws {
    let launch = try Launch()
    try launch.roster("old").rememberToken("token-two", for: 2)
    launch.roster("new").upsert(SavedAccount(id: 2, username: "two", displayName: "Two"))
    let session = launch.session("new", users: "2")
    defer { session.stop() }
    launch.keychain.holdDialog()
    session.switchAccount(to: 2)
    session.usePasswordSignIn()
    launch.keychain.closeDialog()
    try await launch.wait { !session.isAwaitingPermission }
    #expect(session.switchingTo == nil && session.signInMethod == .password)
}

@MainActor @Test func anAccountOfTheOldBuildCanBeRemoved() async throws {
    let launch = try Launch()
    try launch.roster("old").rememberToken("token-two", for: 2)
    let accounts = launch.roster("new")
    accounts.upsert(SavedAccount(id: 2, username: "two", displayName: "Two"))
    try launch.keychain.session("new").save("token-one")
    let session = launch.session("new", users: "1")
    defer { session.stop() }
    session.restore()
    try await launch.wait { session.model != nil }
    session.removeAccount(2)
    #expect(session.savedAccounts.map(\.id) == [1] && session.sessionWarning == nil)
    #expect(try launch.keychain.accounts("old").token(for: 2) == nil)
    #expect(try launch.keychain.session("new").load() == "token-one")
}
