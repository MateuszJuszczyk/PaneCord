import Foundation
import PaneCordCore
import Security
import Testing
@testable import PaneCordKit

// MARK: Captcha

private let challengeError = CoreError.CaptchaRequired(sitekey: "site", rqdata: "rq", rqtoken: "token", sessionId: "session")

private actor Calls {
    var seen: [CaptchaSolution?] = []
    func record(_ solution: CaptchaSolution?) { seen.append(solution) }
}

@Test func captchaRetryReplaysOnceWithTheSolution() async throws {
    let calls = Calls()
    let value = try await CaptchaRetry.run(solver: { challenge in
        #expect(challenge == CaptchaChallenge(sitekey: "site", rqdata: "rq", rqtoken: "token", sessionID: "session"))
        return CaptchaSolution(key: "P1_pass", rqtoken: "token", sessionId: "session")
    }) { solution in
        await calls.record(solution)
        if solution == nil { throw challengeError }
        return 42
    }
    #expect(value == 42)
    let seen = await calls.seen
    #expect(seen.count == 2)
    #expect(seen[0] == nil)
    #expect(seen[1]?.key == "P1_pass")
}

@Test func captchaRetryAlsoHandlesALoginChallenge() async throws {
    let value = try await CaptchaRetry.run(solver: { _ in CaptchaSolution(key: "k", rqtoken: nil, sessionId: nil) }) { solution in
        if solution == nil { throw LoginFailure.CaptchaRequired(sitekey: "s", rqdata: nil, rqtoken: nil, sessionId: nil) }
        return "signed in"
    }
    #expect(value == "signed in")
}

@Test func cancellingTheVerificationStopsTheRequest() async {
    let calls = Calls()
    await #expect(throws: CaptchaCancelled.self) {
        try await CaptchaRetry.run(solver: { _ in nil }) { (solution: CaptchaSolution?) -> Int in
            await calls.record(solution)
            throw challengeError
        }
    }
    #expect(await calls.seen.count == 1)
}

@Test func aSecondChallengeOnTheReplayIsNotSolvedAgain() async {
    let solved = Calls()
    await #expect(throws: CoreError.self) {
        try await CaptchaRetry.run(solver: { _ in await solved.record(nil); return CaptchaSolution(key: "k", rqtoken: nil, sessionId: nil) }) { (_: CaptchaSolution?) -> Int in
            throw challengeError
        }
    }
    #expect(await solved.seen.count == 1)
}

@Test func otherErrorsNeverReachTheSolver() async {
    let solved = Calls()
    await #expect(throws: CoreError.self) {
        try await CaptchaRetry.run(solver: { _ in await solved.record(nil); return nil }) { (_: CaptchaSolution?) -> Int in
            throw CoreError.Cancelled
        }
    }
    #expect(await solved.seen.isEmpty)
}

@MainActor @Test func theCenterHandsTheSolutionToTheWaitingRequest() async throws {
    let center = CaptchaCenter()
    let task = Task { await center.solve(CaptchaChallenge(sitekey: "site", rqtoken: "rq", sessionID: "s")) }
    while center.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
    let id = try #require(center.pending?.id)
    center.complete(id, token: "has a space")
    #expect(center.pending != nil, "an implausible passcode is ignored")
    center.complete(id, token: "P1_abc")
    let solution = await task.value
    #expect(solution?.key == "P1_abc")
    #expect(solution?.rqtoken == "rq")
    #expect(solution?.sessionId == "s")
    #expect(center.pending == nil)
}

@MainActor @Test func cancellingTheCenterOrTheTaskResolvesWithNothing() async throws {
    let center = CaptchaCenter()
    let first = Task { await center.solve(CaptchaChallenge(sitekey: "a")) }
    while center.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
    center.cancelAll()
    #expect(await first.value == nil)

    let second = Task { await center.solve(CaptchaChallenge(sitekey: "b")) }
    while center.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
    second.cancel()
    #expect(await second.value == nil)
    #expect(center.pending == nil)

    #expect(await center.solve(CaptchaChallenge(sitekey: "")) == nil, "a malformed challenge is never shown")
}

@MainActor @Test func anAlreadyCancelledSolveDoesNotCancelThePendingCaptcha() async throws {
    let center = CaptchaCenter()
    let first = Task { await center.solve(CaptchaChallenge(sitekey: "live")) }
    while center.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
    let pendingID = try #require(center.pending?.id)

    let cancelled = Task { @MainActor in
        while !Task.isCancelled { await Task.yield() }
        return await center.solve(CaptchaChallenge(sitekey: "stale"))
    }
    cancelled.cancel()
    #expect(await cancelled.value == nil)
    #expect(center.pending?.id == pendingID)

    center.complete(pendingID, token: "P1_ok")
    #expect(await first.value?.key == "P1_ok")
}

@Test func theCaptchaPageOnlyTalksToHCaptcha() {
    #expect(CaptchaPage.allowsSubframe(URL(string: "https://newassets.hcaptcha.com/captcha/v1/x/static/hcaptcha.html")))
    #expect(CaptchaPage.allowsSubframe(URL(string: "https://hcaptcha.com/")))
    #expect(CaptchaPage.allowsSubframe(URL(string: "about:blank")))
    #expect(!CaptchaPage.allowsSubframe(URL(string: "https://evilhcaptcha.com/")))
    #expect(!CaptchaPage.allowsSubframe(URL(string: "https://hcaptcha.com.evil.example/")))
    #expect(!CaptchaPage.allowsSubframe(URL(string: "http://hcaptcha.com/")))
    #expect(!CaptchaPage.allowsSubframe(URL(string: "https://hcaptcha.com:8443/")))
    #expect(!CaptchaPage.allowsSubframe(nil))
}

@Test func theCaptchaPageEscapesWhatTheServerSent() {
    let hostile = CaptchaChallenge(sitekey: "k\"</script><script>alert(1)</script>", rqdata: "</script>")
    let html = CaptchaPage.html(for: hostile, dark: true)
    #expect(!html.contains("</script><script>alert"))
    #expect(html.contains("\"dark\""))
    #expect(html.components(separatedBy: "</script>").count == 3, "only the page's own two script elements close")
}

@Test func captchaMessagesAreParsedStrictly() {
    #expect(CaptchaPage.Message.parse(["event": "ready"]) == .ready)
    #expect(CaptchaPage.Message.parse(["event": "token", "value": "P1_abc"]) == .token("P1_abc"))
    #expect(CaptchaPage.Message.parse(["event": "token", "value": "a b"]) == nil)
    #expect(CaptchaPage.Message.parse(["event": "token", "value": String(repeating: "a", count: 9000)]) == nil)
    #expect(CaptchaPage.Message.parse(["event": "other"]) == nil)
    #expect(CaptchaPage.Message.parse("token") == nil)
}

// MARK: Web login and sign-in problems

#if DEBUG
@Test func theWebLoginStaysOnDiscord() {
    #expect(WebLoginPage.isDiscordHost(URL(string: "https://discord.com/login")))
    #expect(WebLoginPage.isDiscordHost(URL(string: "https://support.discord.com/")))
    #expect(!WebLoginPage.isDiscordHost(URL(string: "https://discord.com.evil.example/login")))
    #expect(!WebLoginPage.isDiscordHost(URL(string: "http://discord.com/login")))
    #expect(!WebLoginPage.isDiscordHost(URL(string: "https://notdiscord.com/")))
    #expect(WebLoginPage.allowsSubframe(URL(string: "https://newassets.hcaptcha.com/x")))
    #expect(!WebLoginPage.allowsSubframe(URL(string: "https://example.com/")))
    #expect(WebLoginPage.observer.contains("panecordLogin"))
}

#endif

@Test func onlyTokenShapedValuesAreTakenFromTheWebLogin() {
    #expect(WebLoginToken.isPlausible(String(repeating: "a", count: 60)))
    #expect(!WebLoginToken.isPlausible("short"))
    #expect(!WebLoginToken.isPlausible(String(repeating: "a", count: 30) + " " + String(repeating: "b", count: 30)))
    #expect(!WebLoginToken.isPlausible(String(repeating: "a", count: 3000)))
}

@Test func signInFailuresMapToActionableProblems() {
    #expect(SignInProblem(.NewLocation) == .newLocation)
    #expect(SignInProblem(.PasswordReset) == .actionRequired)
    #expect(SignInProblem(.RequiredAction) == .actionRequired)
    #expect(SignInProblem(.UnsupportedMfa) == .unsupportedSecondFactor)
    #expect(SignInProblem(.InvalidLogin) == nil)
    #expect(SignInProblem.newLocation.offersWebLogin == false)
    #expect(SignInProblem.unsupportedSecondFactor.offersWebLogin)
    #expect(SignInFailureMessage.safeText(LocalizedString.string("captcha.cancelled")) == LocalizedString.string("captcha.cancelled"))
}

// MARK: Account roster

private final class CountingTokens: AccountTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var saves = 0
    private var tokens: [Snowflake: String] = [:]
    func token(for account: Snowflake) throws -> String? { lock.withLock { tokens[account] } }
    func save(_ token: String, for account: Snowflake) throws { lock.withLock { saves += 1; tokens[account] = token } }
    func remove(_ account: Snowflake) throws { _ = lock.withLock { tokens.removeValue(forKey: account) } }
}

private func roster(_ tokens: any AccountTokenStore = MemoryAccountTokenStore()) -> AccountRoster {
    AccountRoster(defaults: UserDefaults(suiteName: "panecord.test.\(UUID().uuidString)")!, tokens: tokens)
}

@Test func theRosterHoldsFiveAccountsAndKeepsTheirOrder() {
    let accounts = roster()
    for id in 1...5 { #expect(accounts.upsert(SavedAccount(id: Snowflake(id), username: "u\(id)", displayName: "U\(id)"))) }
    #expect(accounts.isFull)
    #expect(!accounts.upsert(SavedAccount(id: 6, username: "u6", displayName: "U6")), "a sixth account is refused")
    #expect(accounts.upsert(SavedAccount(id: 3, username: "renamed", displayName: "Renamed")), "an existing one still updates")
    #expect(accounts.accounts.map(\.id) == [1, 2, 3, 4, 5])
    #expect(accounts.account(3)?.username == "renamed")
    try? accounts.remove(2)
    #expect(accounts.accounts.map(\.id) == [1, 3, 4, 5])
    #expect(!accounts.isFull)
}

final class FailingRemoveTokens: AccountTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var failRemove = true
    func token(for account: Snowflake) throws -> String? { lock.withLock { stored } }
    func save(_ token: String, for account: Snowflake) throws { lock.withLock { stored = token } }
    func remove(_ account: Snowflake) throws {
        if failRemove { throw KeychainFailure(status: errSecAuthFailed) }
        lock.withLock { stored = nil }
    }
}

@Test func aFailedTokenRemovalKeepsTheRosterEntryForRetry() throws {
    let tokens = FailingRemoveTokens()
    let accounts = roster(tokens)
    _ = accounts.upsert(SavedAccount(id: 1, username: "u", displayName: "U"))
    try accounts.rememberToken("token-one", for: 1)
    #expect(throws: KeychainFailure.self) { try accounts.remove(1) }
    #expect(accounts.account(1) != nil, "the entry survives a failed credential removal")
    tokens.failRemove = false
    try accounts.remove(1)
    #expect(accounts.account(1) == nil)
    #expect(try tokens.token(for: 1) == nil)
}

@Test func aStaleTokenMarkIsRepairedOnceAfterRestart() throws {
    let store = CountingTokens()
    let defaults = UserDefaults(suiteName: "panecord.test.\(UUID().uuidString)")!
    let first = AccountRoster(defaults: defaults, tokens: store)
    try first.rememberToken("token-one", for: 1)
    #expect(store.saves == 1)
    // The Keychain item vanishes behind the mark's back (e.g. removed by hand).
    try store.remove(1)
    // A fresh roster over the same defaults is a fresh process for this purpose:
    // the first rememberToken re-checks existence, finds nothing, and saves again.
    let restarted = AccountRoster(defaults: defaults, tokens: store)
    try restarted.rememberToken("token-one", for: 1)
    #expect(store.saves == 2)
    #expect(try store.token(for: 1) == "token-one")
    try restarted.rememberToken("token-one", for: 1)
    #expect(store.saves == 2, "an unchanged token is not rewritten again this process")
}

@Test func anUnchangedTokenIsNeverWrittenTwice() throws {
    let store = CountingTokens()
    let accounts = roster(store)
    try accounts.rememberToken("token-one", for: 1)
    try accounts.rememberToken("token-one", for: 1)
    #expect(store.saves == 1)
    try accounts.rememberToken("token-two", for: 1)
    #expect(store.saves == 2)
    #expect(try store.token(for: 1) == "token-two")
    try accounts.remove(1)
    #expect(try store.token(for: 1) == nil)
    try accounts.rememberToken("token-two", for: 1)
    #expect(store.saves == 3, "removing an account forgets that it was saved")
}

private final class AccountKeychain: SessionKeychainBackend, @unchecked Sendable {
    var items: [String: Data] = [:]
    var operations: [String] = []
    private func name(_ query: [String: Any]) -> String { "\(query[kSecAttrService as String] ?? "")/\(query[kSecAttrAccount as String] ?? "")" }
    func copy(_ query: [String: Any]) -> (OSStatus, Any?) {
        guard let data = items[name(query)] else { return (errSecItemNotFound, nil) }
        return (errSecSuccess, data)
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        operations.append("add")
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        items[name(attributes)] = attributes[kSecValueData as String] as? Data
        return errSecSuccess
    }
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        operations.append("update")
        guard items[name(query)] != nil else { return errSecItemNotFound }
        items[name(query)] = values[kSecValueData as String] as? Data
        return errSecSuccess
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        items[name(query)] = nil
        return errSecSuccess
    }
}

@Test func eachAccountHasItsOwnKeychainItem() throws {
    let backend = AccountKeychain()
    let store = KeychainAccountTokenStore(backend: backend)
    try store.save("first", for: 10)
    try store.save("second", for: 20)
    try store.save("first-rotated", for: 10)
    #expect(backend.operations == ["update", "add", "update", "add", "update"])
    #expect(try store.token(for: 10) == "first-rotated")
    #expect(try store.token(for: 20) == "second")
    #expect(Set(backend.items.keys) == ["app.panecord.account/10", "app.panecord.account/20"])
    try store.remove(10)
    #expect(try store.token(for: 10) == nil)
    #expect(try store.token(for: 99) == nil)
}

// MARK: Toasts

@MainActor @Test func toastsQueueBeyondTheVisibleLimitAndNeverRepeat() {
    let center = ToastCenter(lifetime: { _ in .seconds(60) })
    for index in 1...5 { center.show("message \(index)") }
    center.show("message 1")
    #expect(center.visible.map(\.message) == ["message 1", "message 2", "message 3"])
    let first = center.visible[0]
    center.dismiss(first.id)
    #expect(center.visible.map(\.message) == ["message 2", "message 3", "message 4"])
    center.show("message 5")
    #expect(center.visible.count == 3)
    center.show("")
    #expect(center.visible.count == 3)
}

@MainActor @Test func aToastExpiresOnItsOwn() async throws {
    let center = ToastCenter(lifetime: { _ in .milliseconds(30) })
    center.show("brief", kind: .success)
    #expect(center.visible.count == 1)
    // The expiry timer is a main-actor task; under machine load it can be starved well past
    // its 30 ms lifetime, so poll for the actual dismissal with a generous deadline.
    let deadline = Date().addingTimeInterval(15)
    while !center.visible.isEmpty && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(center.visible.isEmpty)
}

@MainActor @Test func aToastActionRunsOnceAndDismisses() {
    let center = ToastCenter(lifetime: { _ in .seconds(60) })
    var runs = 0
    center.show("saved", kind: .success, actionTitle: "Show") { runs += 1 }
    let toast = center.visible[0]
    center.perform(toast)
    #expect(runs == 1)
    #expect(center.visible.isEmpty)
    center.perform(toast)
    #expect(runs == 2, "the closure is the caller's; dismissing twice is harmless")
}

@MainActor @Test func theVerificationOpensOnTheNewestScreenThatCanShowIt() async throws {
    let center = CaptchaCenter()
    let window = UUID(), sheet = UUID()
    center.attach(window)
    center.attach(sheet)
    let task = Task { await center.solve(CaptchaChallenge(sitekey: "site")) }
    while center.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(center.request(for: sheet) != nil)
    #expect(center.request(for: window) == nil, "never behind the sheet that asked")
    center.dismissed(by: window)
    #expect(center.pending != nil, "only the screen showing it can cancel it")
    center.detach(sheet)
    #expect(center.request(for: window) != nil, "it moves to what is left")
    center.detach(window)
    #expect(await task.value == nil, "with nowhere to show it, it is cancelled")
}

@Test func aReplacedTokenDoesNotMatchTheOldMark() throws {
    let store = CountingTokens()
    let suite = "panecord.test.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try AccountRoster(defaults: defaults, tokens: store).rememberToken("current", for: 1)
    try store.save("outdated", for: 1)
    try AccountRoster(defaults: defaults, tokens: store).rememberToken("current", for: 1)
    #expect(try store.token(for: 1) == "current")
}
