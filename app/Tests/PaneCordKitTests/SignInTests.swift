import Foundation
import Observation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// Answers the sign-in routes from a script and everything else the way a signed-in account
/// would, so a successful code step can reach `connect`.
private final class SignInHttp: HttpTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var holdSms = false
    func pauseSms(_ pause: Bool) { lock.withLock { holdSms = pause } }
    private var answers: [(status: UInt16, body: String)]
    private(set) var requests: [HttpRequest] = []

    init(_ answers: [(UInt16, String)]) {
        self.answers = answers.map { (status: $0.0, body: $0.1) }
    }

    var sent: [HttpRequest] { lock.withLock { requests } }

    func send(request: HttpRequest) async throws -> HttpResponse {
        let answer: (status: UInt16, body: String)? = lock.withLock {
            requests.append(request)
            // The login page's opening asks before a submit: the `/app` page, the
            // experiments answer and the location metadata. Answered by route, not from
            // the script, which holds only the sign-in steps themselves.
            if request.url.contains("/api/updates/") {
                return (200, #"{"name":"0.0.423"}"#)
            }
            if request.url.hasSuffix("discord.com/app") {
                return (200, "<html>fixture</html>")
            }
            if request.url.contains("/apex/") {
                return (200, #"{"installation":"fixture-installation"}"#)
            }
            if request.url.contains("/experiments?") {
                return (200, #"{"fingerprint":"fixture-fingerprint"}"#)
            }
            if request.url.hasSuffix("/auth/location-metadata") {
                return (204, "")
            }
            guard request.url.contains("/auth/") else { return nil }
            return answers.isEmpty ? nil : answers.removeFirst()
        }
        if request.url.hasSuffix("/auth/mfa/sms/send") {
            while lock.withLock({ holdSms }) { try await Task.sleep(for: .milliseconds(5)) }
        }
        let body: String
        let status: UInt16
        if let answer {
            (status, body) = answer
        } else if request.url.hasSuffix("/users/@me") {
            (status, body) = (200, #"{"id":"1","username":"fixture","global_name":"Fixture User"}"#)
        } else if request.url.contains("/guilds/2/channels") {
            (status, body) = (200, #"[{"id":"3","guild_id":"2","name":"general","type":0}]"#)
        } else {
            (status, body) = (200, "[]")
        }
        return HttpResponse(status: status, headers: [], body: Data(body.utf8))
    }
}

private final class SignInWs: WsTransport, @unchecked Sendable {
    func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        WsConnectionHandle(connection: SignInConnection())
    }
}

private final class SignInConnection: WsConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var frames = [
        #"{"op":10,"d":{"heartbeat_interval":41250}}"#,
        #"{"op":0,"s":1,"t":"READY","d":{"session_id":"fixture","user":{"id":"1","username":"fixture","global_name":"Fixture User"},"guilds":[{"id":"2","name":"Fixture Guild"}]}}"#,
    ]
    private var pending: CheckedContinuation<WsFrame, any Error>?

    func receive() async throws -> WsFrame {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                if frames.isEmpty { pending = continuation }
                else { continuation.returning(.text(text: frames.removeFirst())) }
            }
        }
    }
    func send(frame: WsFrame) async throws {}
    func close(code: UInt16, reason: String) {
        lock.withLock { pending?.resume(throwing: TransportError.Cancelled); pending = nil }
    }
}

private extension CheckedContinuation where T == WsFrame, E == any Error {
    func returning(_ frame: WsFrame) { resume(returning: frame) }
}

private final class SignInCredentials: SessionCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?
    func load() throws -> String? { lock.withLock { token } }
    func save(_ token: String) throws { lock.withLock { self.token = token } }
    func remove() throws { lock.withLock { token = nil } }
}

@MainActor private func session(_ http: SignInHttp) -> AppSession {
    let session = AppSession(credentials: SignInCredentials(), clientFactory: {
        PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: http, ws: SignInWs())
    })
    session.mediaPipeline = MediaPipeline(diskCache: false)
    return session
}

@MainActor private func wait(_ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(5)
    while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
}

@Suite struct SignInFormTests {
    @Test func an_empty_form_cannot_be_submitted() {
        var form = SignInForm()
        #expect(!form.canSubmit)
        form.login = "a@example.com"
        #expect(!form.canSubmit)
        form.password = "hunter2"
        #expect(form.canSubmit)
    }

    @Test func surrounding_whitespace_is_not_part_of_the_identifier() {
        var form = SignInForm()
        form.login = "  a@example.com \n"
        form.password = "hunter2"
        #expect(form.trimmedLogin == "a@example.com")
        #expect(form.canSubmit)
        form.login = "   "
        #expect(!form.canSubmit)
    }

    @Test func a_form_longer_than_the_core_accepts_is_refused_here() {
        var form = SignInForm()
        form.login = String(repeating: "a", count: SignInForm.maximumLoginLength + 1)
        form.password = "hunter2"
        #expect(!form.canSubmit)
        form.login = String(repeating: "a", count: SignInForm.maximumLoginLength)
        #expect(form.canSubmit)
        form.password = String(repeating: "p", count: SignInForm.maximumPasswordLength + 1)
        #expect(!form.canSubmit)
    }

    @Test func the_code_field_expects_six_digits_or_eight_characters() {
        var form = SignInForm()
        form.method = .totp
        #expect(form.codeLength == 6)
        form.code = "12345"
        #expect(!form.canSubmitCode)
        form.code = "123456"
        #expect(form.canSubmitCode)
        form.method = .backup
        #expect(form.codeLength == 8)
        #expect(!form.canSubmitCode)
        form.code = "abcd1234"
        #expect(form.canSubmitCode)
    }

    @Test func a_pasted_code_is_normalized_for_its_method() {
        var form = SignInForm()
        form.method = .totp
        form.code = "123 456"
        #expect(form.normalizedCode == "123456")
        #expect(form.canSubmitCode)
        form.code = "12-34-56"
        #expect(form.normalizedCode == "123456")
        form.method = .backup
        form.code = "ABCD-1234"
        #expect(form.normalizedCode == "abcd1234")
        #expect(form.canSubmitCode)
        // A digit-only code is not a backup code, and letters are not a TOTP code.
        form.method = .totp
        form.code = "abcdef"
        #expect(form.normalizedCode.isEmpty)
        #expect(!form.canSubmitCode)
    }

    @Test func only_the_methods_a_prompt_offers_are_listed() {
        let all = MfaPrompt(ticket: "t", instance: nil, totp: true, sms: true, backup: true)
        #expect(SignInForm.methods(for: all) == [.totp, .sms, .backup])
        let totpOnly = MfaPrompt(ticket: "t", instance: nil, totp: true, sms: false, backup: false)
        #expect(SignInForm.methods(for: totpOnly) == [.totp])
        let none = MfaPrompt(ticket: "t", instance: nil, totp: false, sms: false, backup: false)
        #expect(SignInForm.methods(for: none).isEmpty)
    }
}

@Suite struct SignInFailureMessageTests {
    @Test func every_failure_has_a_sentence_of_its_own() {
        let failures: [LoginFailure] = [
            .InvalidLogin, .NewLocation, .PasswordReset, .InvalidCode, .TicketExpired,
            .UnsupportedMfa, .RequiredAction, .CaptchaRequired(sitekey: "s", rqdata: nil, rqtoken: nil, sessionId: nil), .Restricted, .Blocked,
            .RateLimited(seconds: 30), .Network, .Rejected(status: 500), .UnexpectedResponse,
            .Cancelled,
        ]
        var seen: Set<String> = []
        for failure in failures {
            let text = SignInFailureMessage.text(failure)
            // A missing key would come back as the key itself.
            #expect(!text.hasPrefix("signIn."), "\(failure) resolved to a key")
            #expect(!text.isEmpty)
            seen.insert(text)
        }
        // Only the two rate-limit-free cases may share a sentence with another case.
        #expect(seen.count >= failures.count - 1)
    }

    @Test func the_wait_and_the_status_are_carried_into_the_sentence() {
        let wait = SignInFailureMessage.text(.RateLimited(seconds: 42))
        #expect(wait.contains("42"))
        let status = SignInFailureMessage.text(.Rejected(status: 503))
        #expect(status.contains("503"))
    }
}

@MainActor @Suite struct PasswordSignInTests {
    @Test func switching_to_the_password_form_drops_the_qr_session() {
        let session = session(SignInHttp([]))
        session.usePasswordSignIn()
        #expect(session.signInMethod == .password)
        #expect(session.mfaPrompt == nil)
        #expect(!session.isBusy)
        #expect(session.qrCode == nil)
    }

    @Test func a_refused_password_reports_a_sentence_and_stays_on_the_form() async throws {
        let http = SignInHttp([(400, #"{"errors":{"login":{"_errors":[{"code":"INVALID_LOGIN"}]}}}"#)])
        let session = session(http)
        session.usePasswordSignIn()
        var form = SignInForm()
        form.login = "a@example.com"
        form.password = "wrong"
        await session.submitSignIn(form)
        #expect(session.error == LocalizedString.string("signIn.failure.invalidLogin"))
        #expect(session.mfaPrompt == nil)
        #expect(!session.isBusy)
        #expect(session.signInMethod == .password)
        #expect(http.sent.contains { $0.url.hasSuffix("/auth/login") })
    }

    @Test func an_unsubmittable_form_never_reaches_the_network() async throws {
        let http = SignInHttp([])
        let session = session(http)
        session.usePasswordSignIn()
        await session.submitSignIn(SignInForm())
        #expect(http.sent.isEmpty)
        #expect(session.error == nil)
    }

    @Test func serverWaitAppliesAcrossPasswordWebAndQR() async {
        let http = SignInHttp([(429, #"{"retry_after":31}"#)])
        let session = session(http)
        defer { session.stop() }
        session.usePasswordSignIn()
        var form = SignInForm()
        form.login = "a@example.com"
        form.password = "fixture"
        await session.submitSignIn(form)
        #expect(session.error == SignInFailureMessage.text(.RateLimited(seconds: 31)))
        let count = http.sent.count
        session.signIn()
        #expect(session.signInMethod == .password)
        session.presentWebLogin()
        #expect(!session.webLoginPresented)
        session.usePasswordSignIn()
        await session.submitSignIn(form)
        #expect(http.sent.count == count)
        #expect(session.error != nil)
    }

    @Test func a_second_factor_answer_opens_the_code_step() async throws {
        let http = SignInHttp([(
            200,
            #"{"mfa":true,"ticket":"fixture-ticket","login_instance_id":"fixture-instance","totp":true,"sms":true,"backup":false}"#
        )])
        let session = session(http)
        session.usePasswordSignIn()
        var form = SignInForm()
        form.login = "a@example.com"
        form.password = "hunter2"
        await session.submitSignIn(form)
        let prompt = try #require(session.mfaPrompt)
        #expect(prompt.ticket == "fixture-ticket")
        #expect(prompt.instance == "fixture-instance")
        #expect(SignInForm.methods(for: prompt) == [.totp, .sms])
        #expect(!session.isBusy)
        #expect(session.error == nil)
        #expect(session.status == LocalizedString.string("signIn.status.code"))
        // The password is not kept anywhere once the step is over.
        #expect(!session.status.contains("hunter2"))
    }

    @Test func a_code_of_the_wrong_shape_never_reaches_the_network() async throws {
        let http = SignInHttp([(
            200,
            #"{"mfa":true,"ticket":"fixture-ticket","totp":true,"sms":false,"backup":false}"#
        )])
        let session = session(http)
        session.usePasswordSignIn()
        var form = SignInForm()
        form.login = "a@example.com"
        form.password = "hunter2"
        await session.submitSignIn(form)
        let before = http.sent.count
        form.code = "12345"
        await session.submitMfaCode(form)
        #expect(http.sent.count == before)
        #expect(session.mfaPrompt != nil)
    }

    @Test func a_text_message_is_only_requested_when_the_prompt_offers_it() async throws {
        let http = SignInHttp([(
            200,
            #"{"mfa":true,"ticket":"fixture-ticket","totp":true,"sms":false,"backup":false}"#
        )])
        let session = session(http)
        session.usePasswordSignIn()
        var form = SignInForm()
        form.login = "a@example.com"
        form.password = "hunter2"
        await session.submitSignIn(form)
        let before = http.sent.count
        await session.requestSmsCode()
        #expect(http.sent.count == before)
        #expect(!session.smsRequested)
    }

    @Test(arguments: [204, 400] as [UInt16])
    func previousSmsCannotOverwriteANewForm(status: UInt16) async throws {
        let http = SignInHttp([
            (200, #"{"mfa":true,"ticket":"fixture-ticket","totp":true,"sms":true,"backup":false}"#),
            (status, "{}"),
        ])
        let session = session(http)
        defer { http.pauseSms(false); session.stop() }
        session.usePasswordSignIn()
        var form = SignInForm()
        form.login = "a@example.com"
        form.password = "fixture"
        await session.submitSignIn(form)
        http.pauseSms(true)
        let sending = Task { await session.requestSmsCode() }
        try await wait { http.sent.contains { $0.url.hasSuffix("/auth/mfa/sms/send") } }
        session.usePasswordSignIn()
        http.pauseSms(false)
        await sending.value
        #expect(!session.smsRequested)
        #expect(session.status == LocalizedString.string("signIn.status.form"))
        #expect(session.error == nil)
    }

    @Test func a_text_message_request_reports_that_it_was_sent() async throws {
        let http = SignInHttp([
            (200, #"{"mfa":true,"ticket":"fixture-ticket","totp":true,"sms":true,"backup":false}"#),
            (204, "{}"),
        ])
        let session = session(http)
        session.usePasswordSignIn()
        var form = SignInForm()
        form.login = "a@example.com"
        form.password = "hunter2"
        await session.submitSignIn(form)
        await session.requestSmsCode()
        #expect(session.smsRequested)
        #expect(session.status == LocalizedString.string("signIn.status.smsSent"))
        #expect(http.sent.contains { $0.url.hasSuffix("/auth/mfa/sms/send") })
    }

    @Test func a_correct_code_signs_the_account_in() async throws {
        let http = SignInHttp([
            (200, #"{"mfa":true,"ticket":"fixture-ticket","totp":true,"sms":false,"backup":false}"#),
            (200, #"{"token":"fixture-token"}"#),
        ])
        let session = session(http)
        session.usePasswordSignIn()
        var form = SignInForm()
        form.login = "a@example.com"
        form.password = "hunter2"
        await session.submitSignIn(form)
        form.code = "123 456"
        await session.submitMfaCode(form)
        try await wait { session.model != nil || session.error != nil }
        #expect(session.model != nil)
        #expect(session.error == nil)
        #expect(session.mfaPrompt == nil)
        let code = try #require(http.sent.first { $0.url.hasSuffix("/auth/mfa/totp") })
        let body = try #require(code.body)
        let decoded = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(decoded["code"] as? String == "123456")
        #expect(decoded["ticket"] as? String == "fixture-ticket")
        session.signOut()
    }

    @Test func a_refused_code_keeps_the_prompt_open() async throws {
        let http = SignInHttp([
            (200, #"{"mfa":true,"ticket":"fixture-ticket","totp":true,"sms":false,"backup":false}"#),
            (400, #"{"code":60008}"#),
        ])
        let session = session(http)
        session.usePasswordSignIn()
        var form = SignInForm()
        form.login = "a@example.com"
        form.password = "hunter2"
        await session.submitSignIn(form)
        form.code = "000000"
        await session.submitMfaCode(form)
        #expect(session.error == LocalizedString.string("signIn.failure.invalidCode"))
        #expect(session.mfaPrompt != nil)
        #expect(!session.isBusy)
    }
}

@MainActor @Test func proxyChangeRetiresHostedLoginAndKeepsPasswordFormUsable() {
    let subject = session(SignInHttp([]))
    subject.usePasswordSignIn()
    subject.presentWebLogin()
    let old = subject.navigationAttempt
    subject.dismissWebLogin()
    subject.presentWebLogin()
    subject.completeWebLogin(token: "synthetic-expired-web-result", generation: old)
    #expect(subject.webLoginPresented)
    let previous = NetworkProxy.current
    defer { NetworkProxy.current = previous }
    subject.applyProxyChange(ProxySettings(mode: .system))
    #expect(!subject.webLoginPresented)
    #expect(subject.signInMethod == .password)
    #expect(!subject.isBusy)
    #expect(subject.mfaPrompt == nil)
}

@MainActor @Test func expiredHostedLoginClosesAndRejectsLateCompletion() async throws {
    let subject = session(SignInHttp([]))
    defer { subject.stop() }
    subject.webLoginLifetime = .zero
    subject.presentWebLogin()
    let ticket = subject.navigationAttempt
    try #require(subject.webLoginPresented)
    // Await the actual state transition. A busy main actor can be unavailable
    // for several seconds while other tests lay out long message histories.
    let (closed, event) = AsyncStream<Void>.makeStream()
    withObservationTracking {
        _ = subject.webLoginPresented
    } onChange: {
        event.finish()
    }
    let watchdog = Task {
        try await Task.sleep(for: .seconds(15))
        event.finish()
    }
    defer { watchdog.cancel() }
    for await _ in closed {}
    #expect(!subject.webLoginPresented)
    #expect(subject.error != nil)
    subject.completeWebLogin(token: "synthetic-expired-web-result", generation: ticket)
    #expect(subject.model == nil)
    #expect(subject.navigationAttempt == ticket)
    #expect(!subject.isBusy)
}

#if DEBUG
@MainActor @Test func lateHostedLoginDismissalLeavesReplacementOpen() {
    let subject = session(SignInHttp([]))
    defer { subject.stop() }
    subject.presentWebLogin()
    let old = subject.webLoginBinding(for: subject.navigationAttempt)
    #expect(old.wrappedValue)
    subject.dismissWebLogin()
    subject.presentWebLogin()
    let current = subject.webLoginBinding(for: subject.navigationAttempt)

    old.wrappedValue = false
    #expect(!old.wrappedValue)
    #expect(current.wrappedValue)
    current.wrappedValue = false
    #expect(!subject.webLoginPresented)
}
#endif
