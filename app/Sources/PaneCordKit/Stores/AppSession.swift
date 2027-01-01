import Security
import AppKit
import CryptoKit
import CoreImage.CIFilterBuiltins
import Foundation
import Observation
import PaneCordCore

/// The guild channel a launch ended on, so the next launch can reopen it. Only ids are kept.
public struct ChannelSelection: Equatable, Sendable {
    public let guild: Snowflake
    public let channel: Snowflake
    public init(guild: Snowflake, channel: Snowflake) { self.guild = guild; self.channel = channel }
}

/// Which sign-in surface is showing.
public enum SignInMethod: Equatable, Sendable {
    /// Scan a code with the official app. Needs no password in this process.
    case qr
    /// Email or phone number plus a password, then a second factor.
    case password
}

/// Account projection reads requested by change batches, merged while one is running.
struct AccountRefresh: Equatable, Sendable {
    var ids: Set<Snowflake>
    var all: Bool
    var privateChanged: Bool
    var broad: Bool
    var callsChanged = false

    func merged(with other: AccountRefresh) -> AccountRefresh {
        AccountRefresh(ids: ids.union(other.ids), all: all || other.all,
                       privateChanged: privateChanged || other.privateChanged, broad: broad || other.broad,
                       callsChanged: callsChanged || other.callsChanged)
    }
}

@MainActor @Observable
public final class AppSession {
    public private(set) var model: AppModel?
    public private(set) var qrCode: NSImage?
    public private(set) var approvalUsername: String?
    public private(set) var status = LocalizedString.string("session.status.connecting")
    public private(set) var error: String?
    public private(set) var isBusy = false
    public private(set) var sessionWarning: String?
    public private(set) var connectionStatus: String?
    /// The gateway's last reported state, in English, for diagnostics.
    @ObservationIgnored public private(set) var gatewayState = "idle"
    /// Which sign-in surface is showing. The QR code is the default because it needs no
    /// password to cross this process.
    public private(set) var signInMethod: SignInMethod = .qr
    /// The second step a password submit asked for, or nil while the form is showing.
    public private(set) var mfaPrompt: MfaPrompt?
    /// Whether a text message was already requested for the current prompt.
    public private(set) var smsRequested = false
    /// What the last failed password sign-in lets the person do next, or nil.
    public private(set) var signInProblem: SignInProblem?
    /// Whether the hosted Discord login page is showing in a sheet.
    public private(set) var webLoginPresented = false
    @ObservationIgnored var webLoginLifetime: Duration = .seconds(600)
    /// The accounts this Mac can switch between, in the order they were added.
    public private(set) var savedAccounts: [SavedAccount] = []
    /// The account the running session belongs to, once it has connected.
    public private(set) var activeAccountID: Snowflake?
    /// The account a switch or reconnect is loading. While set, the window shows a neutral
    /// loading surface instead of the sign-in screen, so the swap never flashes empty UI.
    public private(set) var switchingTo: SavedAccount?
    /// True from launch until the saved session resolves (connected, no credential, or a
    /// load failure). While set, the window shows the restoring surface instead of flashing
    /// the sign-in screen at a returning account.
    public private(set) var isRestoring = false
    /// A login saved by another build of the app is there, and only the person can let this one
    /// read it. It stays offered next to the other ways to sign in until an account connects.
    public private(set) var savedLoginNeedsPermission = false
    /// The permission dialog of macOS is open. It holds the keychain until the person answers,
    /// so nothing else that reads a login may start meanwhile.
    public private(set) var isAwaitingPermission = false
    /// True while the sign-in surface is adding another account to a running roster.
    public private(set) var isAddingAccount = false
    /// The guild channel the last launch ended on, or nil before the first selection.
    public private(set) var lastSelection: ChannelSelection?
    @ObservationIgnored private let credentials: any SessionCredentialStore
    @ObservationIgnored var mediaPipeline = MediaPipeline.shared
    @ObservationIgnored private let lifecycle: SessionLifecycle
    @ObservationIgnored private var client: PaneClient?
    @ObservationIgnored private var sessionToken: String?
    @ObservationIgnored private var closedVoiceControls: (account: Snowflake, muted: Bool, deafened: Bool)?
    @ObservationIgnored private var mediaStarted = false
    @ObservationIgnored private var qrLogin: QrLogin?
    @ObservationIgnored private var loginTask: Task<Void, Never>?
    /// The previous client's shutdown, still running. A new client must not open the
    /// shared cache (or start its writer) until this finishes: the old client's clear
    /// is ordered behind its own queue only, never behind the new client's writes.
    @ObservationIgnored private var retiringClient: Task<Void, Never>?
    /// Set when the gateway loop stopped for good (its invalid-session budget is
    /// spent); a reconnect then needs a fresh start, not a nudge to a dead loop.
    @ObservationIgnored private var gatewayStopped = false
    @ObservationIgnored private var changesTask: Task<Void, Never>?
    @ObservationIgnored private var projectionTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAccountRefresh: AccountRefresh?
    @ObservationIgnored private var pendingNotification: (intent: NotificationIntent, account: Snowflake)?
    @ObservationIgnored private var changeEpoch: UInt32?
    @ObservationIgnored private var attempt = UUID()
    // onOpenURL can arrive before SwiftUI schedules restore(). Only the
    // initial restore may adopt this ticket, never a retry or account change.
    @ObservationIgnored private var launchTicket: UUID? = UUID()
    public var navigationAttempt: UUID { launchTicket ?? attempt }

    func takeDiagnosticEvents() -> [String] {
        guard let client else { return [] }
        return Diagnostics.eventLines(client.takeSessionDiagnostics())
    }
    @ObservationIgnored private var restored = false
    @ObservationIgnored private let clientFactory: (@Sendable () -> PaneClient)?
    @ObservationIgnored let accounts: AccountRoster
    @ObservationIgnored let toasts: ToastCenter
    /// The account to return to when a switch fails or an add-account sign-in is cancelled.
    @ObservationIgnored private var fallbackAccount: (id: Snowflake, token: String)?
    @ObservationIgnored private var pendingNotice: String?
    /// A token Discord issued in place of the running one, not yet used for a connection.
    @ObservationIgnored private var rotatedToken: String?
    // The old connection may remain open while the security sheet shows backup codes.
    private var preferredToken: String? { rotatedToken ?? sessionToken }

    /// Where the presented-profile version a stored token was issued under is recorded.
    /// Injected so tests never touch the real defaults.
    @ObservationIgnored private let identityDefaults: UserDefaults
    private static let noticeKey = "PaneCordAcknowledgedAccountRiskV1"
    public private(set) var requiresSignInNotice: Bool
    private static let identityProfileKey = "panecord.identityProfileVersion"

    public init(credentials: any SessionCredentialStore = SessionKeychain(), clientFactory: (@Sendable () -> PaneClient)? = nil,
                accounts: AccountRoster? = nil, toasts: ToastCenter = .shared, identityDefaults: UserDefaults = .standard,
                requireSignInNotice: Bool = false) {
        self.credentials = credentials
        self.identityDefaults = identityDefaults
        self.requiresSignInNotice = requireSignInNotice && !identityDefaults.bool(forKey: Self.noticeKey)
        self.clientFactory = clientFactory
        self.lifecycle = SessionLifecycle()
        self.lastSelection = Self.loadLegacySelection()
        // A session with injected credentials (including a fake Keychain backend) never touches
        // the real Keychain roster or system proxy.
        let usesSystemKeychain = (credentials as? SessionKeychain)?.usesSystemKeychain == true
        self.accounts = accounts ?? (usesSystemKeychain ? .system : .inMemory())
        self.toasts = toasts
        self.savedAccounts = self.accounts.accounts
        // The proxy must be in place before the first connection; injected sessions stay direct.
        // A proxy with a password is activated off the main actor in `restore()`, before
        // the first client is made, so the Keychain read never blocks launch.
        if usesSystemKeychain { proxyNeedsKeychain = ProxySettingsStore.system.activateWithoutKeychain() }
    }
    @ObservationIgnored private var proxyNeedsKeychain = false

    /// Whether a stored token was issued under an older presented profile than this
    /// launch's. A token is bound to the identity in force at sign-in, so presenting a
    /// stale one as the new client reproduces exactly the mismatch the profile exists
    /// to avoid. No marker recorded predates the marker itself: that launch connects
    /// once and records the current version on success (the migration path).
    private func identityProfileStale() -> Bool {
        guard let stored = identityDefaults.object(forKey: Self.identityProfileKey) as? Int else { return false }
        return stored != Int(clientIdentity().profileVersion)
    }

    private func recordIdentityProfile() {
        identityDefaults.set(Int(clientIdentity().profileVersion), forKey: Self.identityProfileKey)
    }

    /// Only the current attempt may publish an asynchronously loaded proxy.
    /// A refused Keychain read must never become a connection with an empty password.
    private func prepareProxy(for generation: UUID) async -> Bool {
        guard proxyNeedsKeychain else { return true }
        let settings = await Task.detached(priority: .userInitiated) { ProxySettingsStore.system.load() }.value
        guard attempt == generation, !Task.isCancelled else { return false }
        guard settings.isComplete else {
            switchingTo = nil
            fail(LocalizedString.string("proxy.unavailable"))
            return false
        }
        NetworkProxy.current = settings.proxy
        proxyNeedsKeychain = false
        return true
    }

    public func acknowledgeSignInNotice() {
        guard requiresSignInNotice else { return }
        identityDefaults.set(true, forKey: Self.noticeKey)
        requiresSignInNotice = false
        restore()
    }

    public func restore() {
        guard !requiresSignInNotice, !restored else { return }
        restored = true
        isRestoring = true
        let generation = resetAttempt(restoringLaunch: true)
        status = LocalizedString.string("session.status.restoring")
        // Keychain IPC and SQLite cache hydration are independent; run them in parallel on
        // production launches so both finish while the main window is coming up.
        let credentials = self.credentials
        let previous = retiringClient
        let prewarmClient: Task<PaneClient, Never>? = clientFactory == nil && !proxyNeedsKeychain
            ? Task.detached(priority: .userInitiated) {
                await previous?.value
                return Self.makeClient()
            }
            : nil
        loginTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { Result { try credentials.load() } }.value
            guard let self, self.attempt == generation, !Task.isCancelled else {
                if let prewarmClient { let core = await prewarmClient.value; await core.shutdown(logout: false) }
                return
            }
            switch loaded {
            case .success(let token?):
                if self.identityProfileStale() {
                    // Issued under an older presented profile: discard it and sign in
                    // fresh under this one rather than connecting with it. A failed
                    // removal is reported after the reset inside `signIn` (which
                    // would otherwise clear the warning): the stale token may remain.
                    var removalFailed = false
                    do { try credentials.remove() } catch { removalFailed = true }
                    if let prewarmClient {
                        let core = await prewarmClient.value
                        guard self.attempt == generation, !Task.isCancelled else { await core.shutdown(logout: false); return }
                        self.signIn(existingClient: core)
                    } else {
                        self.signIn()
                    }
                    if removalFailed { self.sessionWarning = Self.persistenceWarning }
                } else {
                    await self.connect(token: token, generation: generation, prewarmed: prewarmClient)
                }
            case .success(nil):
                if let prewarmClient {
                    let core = await prewarmClient.value
                    guard self.attempt == generation, !Task.isCancelled else { await core.shutdown(logout: false); return }
                    self.signIn(existingClient: core)
                } else {
                    self.signIn()
                }
            case .failure(let error):
                if let prewarmClient {
                    Task { let core = await prewarmClient.value; await core.shutdown(logout: false) }
                }
                self.reportUnreadableLogin(error)
            }
        }
    }

    private func reportUnreadableLogin(_ failure: Error) {
        isRestoring = false
        isBusy = false
        status = LocalizedString.string("session.status.unavailable")
        error = offersPermission(for: failure) ? nil : failure.localizedDescription
    }

    /// Nobody is asked for a login that `restore` would discard as issued under an older profile.
    private func offersPermission(for failure: Error) -> Bool {
        savedLoginNeedsPermission = (failure as? KeychainFailure)?.needsPermission == true && !identityProfileStale()
        return savedLoginNeedsPermission
    }

    /// Runs a read that macOS may ask the person about. The dialog waits for their answer, so
    /// the read stays off the main actor, and an answer that comes too late is dropped.
    private func ask(_ generation: UUID, _ read: @escaping @Sendable () throws -> String?,
                     then use: @escaping @MainActor (AppSession, Result<String?, Error>) async -> Void) {
        isAwaitingPermission = true
        loginTask = Task { [weak self] in
            let answer = await Task.detached(priority: .userInitiated) { Result { try read() } }.value
            guard let self else { return }
            self.isAwaitingPermission = false
            guard self.attempt == generation else { return }
            await use(self, answer)
        }
    }

    /// Reads the saved login again, this time letting macOS ask whether this build may.
    public func useSavedLogin() {
        guard savedLoginNeedsPermission, !isAwaitingPermission, loginAllowed() else { return }
        let generation = resetAttempt()
        status = LocalizedString.string("session.status.restoring")
        let credentials = self.credentials
        ask(generation, { try credentials.loadAskingPermission() }) { session, loaded in
            switch loaded {
            case .success(let token?):
                session.savedLoginNeedsPermission = false
                await session.connect(token: token, generation: generation)
            case .success(nil):
                session.savedLoginNeedsPermission = false
                session.signIn()
            case .failure(let error): session.reportUnreadableLogin(error)
            }
        }
    }

    public func retry() {
        guard !isAwaitingPermission, loginAllowed() else { return }
        do {
            if let token = try credentials.load() {
                let generation = resetAttempt()
                status = LocalizedString.string("session.status.reconnecting")
                loginTask = Task { [weak self] in await self?.connect(token: token, generation: generation) }
            } else { signIn() }
        } catch {
            // A credential load failure lands on the sign-in screen either way, but
            // it must not look like "no saved session": say why, after the reset.
            let message = offersPermission(for: error) ? nil : error.localizedDescription
            signIn()
            if let message { self.error = message }
        }
    }
    // One monotonic deadline for the sign-in surface. Changing method or proxy
    // must not start another request during the server's wait interval.
    @ObservationIgnored private var loginDeadline: ContinuousClock.Instant?

    private func loginAllowed() -> Bool {
        guard !requiresSignInNotice else { return false }
        guard let deadline = loginDeadline else { return true }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { loginDeadline = nil; return true }
        let (seconds, fraction) = remaining.components
        fail(LocalizedString.string("signIn.failure.rateLimited", seconds + (fraction > 0 ? 1 : 0)))
        return false
    }

    private func reportLoginFailure(_ failure: LoginFailure) {
        if case .RateLimited(let seconds) = failure {
            loginDeadline = .now + .seconds(Int64(max(1, seconds)))
        }
        fail(SignInFailureMessage.text(failure))
    }

    public func signIn() {
        signIn(existingClient: nil)
    }

    private func signIn(existingClient: PaneClient?) {
        guard loginAllowed() else {
            if let existingClient { Task { await existingClient.shutdown(logout: false) } }
            return
        }
        // Adding an account starts on no channel: the previous account's selection
        // is keyed to that account and must not leak into the new one.
        lastSelection = nil
        isRestoring = false
        signInMethod = .qr
        mfaPrompt = nil
        smsRequested = false
        let generation = resetAttempt()
        status = LocalizedString.string("session.status.preparingQR")
        loginTask = Task { [weak self] in
            await self?.drainRetiringClient()
            let login: QrLogin
            do {
                guard let self, self.attempt == generation, !Task.isCancelled else {
                    await existingClient?.shutdown(logout: false)
                    return
                }
                guard await self.prepareProxy(for: generation) else {
                    await existingClient?.shutdown(logout: false)
                    return
                }
                let core = existingClient ?? self.clientFactory?() ?? Self.makeClient()
                self.client = core
                login = core.beginQrLogin()
                self.qrLogin = login
            }
            // Do not retain the session across an unbounded wait for a QR event.
            while let event = await login.nextEvent() {
                guard let self, self.attempt == generation, !Task.isCancelled else { return }
                switch event {
                case .qrCode(let url):
                    self.approvalUsername = nil
                    self.qrCode = Self.qrImage(url)
                    self.status = LocalizedString.string("session.status.scanQR")
                    if self.qrCode == nil { self.fail(LocalizedString.string("session.status.qrFailed")) }
                case .pendingApproval(let username):
                    self.qrCode = nil
                    self.approvalUsername = username
                    self.status = LocalizedString.string("session.status.approveAs", username)
                case .completed(let token):
                    self.qrCode = nil
                    self.approvalUsername = nil
                    self.qrLogin = nil
                    await self.connect(token: token, generation: generation)
                    return
                case .rateLimited(let seconds):
                    self.qrLogin = nil
                    self.reportLoginFailure(.RateLimited(seconds: seconds))
                    return
                case .failed(let message):
                    self.fail(message)
                    return
                }
            }
        }
    }

    /// Switch to the email-and-password form. The QR session is dropped: two sign-in attempts
    /// racing for the same keychain entry would leave whichever finished last.
    public func usePasswordSignIn() {
        _ = resetAttempt()
        signInMethod = .password
        mfaPrompt = nil
        smsRequested = false
        isBusy = false
        status = LocalizedString.string("signIn.status.form")
    }

    /// One password submit. A correct password either connects or asks for a second factor.
    public func submitSignIn(_ form: SignInForm) async {
        guard form.canSubmit, !isBusy, !webLoginPresented, loginAllowed() else { return }
        let generation = resetAttempt()
        signInMethod = .password
        mfaPrompt = nil
        smsRequested = false
        await drainRetiringClient()
        guard attempt == generation, !Task.isCancelled else { return }
        guard await prepareProxy(for: generation) else { return }
        let core = clientFactory?() ?? Self.makeClient()
        client = core
        status = LocalizedString.string("signIn.status.signingIn")
        do {
            // A captcha is solved by the person in a sheet and the same submit replays once.
            let outcome = try await CaptchaRetry.run { captcha in
                try await core.login(login: form.trimmedLogin, password: form.password, captcha: captcha)
            }
            guard attempt == generation, !Task.isCancelled else { return }
            switch outcome {
            case .token(let token):
                await connect(token: token, generation: generation)
            case .mfa(let prompt):
                mfaPrompt = prompt
                isBusy = false
                status = LocalizedString.string("signIn.status.code")
            }
        } catch let failure as LoginFailure {
            guard attempt == generation else { return }
            signInProblem = SignInProblem(failure)
            reportLoginFailure(failure)
        } catch {
            guard attempt == generation else { return }
            fail(error.localizedDescription)
        }
    }

    /// One second-factor code for the prompt the password step returned.
    public func submitMfaCode(_ form: SignInForm) async {
        guard let prompt = mfaPrompt, form.canSubmitCode, !isBusy, let core = client, loginAllowed() else { return }
        let generation = attempt
        isBusy = true
        error = nil
        status = LocalizedString.string("signIn.status.verifying")
        do {
            let token = try await core.submitMfa(prompt: prompt, method: form.method, code: form.code)
            guard attempt == generation, !Task.isCancelled else { return }
            mfaPrompt = nil
            await connect(token: token, generation: generation)
        } catch let failure as LoginFailure {
            guard attempt == generation else { return }
            signInProblem = SignInProblem(failure)
            reportLoginFailure(failure)
        } catch {
            guard attempt == generation else { return }
            fail(error.localizedDescription)
        }
    }

    /// Ask Discord to text the account's phone a code for the current prompt.
    public func requestSmsCode() async {
        guard let prompt = mfaPrompt, prompt.sms, !isBusy, let core = client, loginAllowed() else { return }
        let generation = attempt
        isBusy = true
        error = nil
        do {
            try await core.sendMfaSms(prompt: prompt)
            guard attempt == generation, !Task.isCancelled else { return }
            smsRequested = true
            status = LocalizedString.string("signIn.status.smsSent")
        } catch let failure as LoginFailure {
            guard attempt == generation, !Task.isCancelled else { return }
            reportLoginFailure(failure)
            return
        } catch {
            guard attempt == generation, !Task.isCancelled else { return }
            fail(error.localizedDescription)
            return
        }
        isBusy = false
    }

    public func stop() {
        _ = resetAttempt()
    }

    /// Stops the session and waits up to `timeout` for the retiring core client to flush
    /// any active voice leave and close the cache cleanly before the process exits.
    public func stopAndAwaitShutdown(timeout: Duration = .seconds(1.5)) async {
        stop()
        guard let retiring = retiringClient else { return }
        await Self.waitForShutdown(retiring, timeout: timeout)
    }

    static func waitForShutdown(_ retiring: Task<Void, Never>, timeout: Duration) async {
        // A task group would still join the non-cancellable wait on retiring.value.
        // Either task can finish the stream, leaving the actual cache close tracked.
        let (completion, signal) = AsyncStream<Void>.makeStream()
        Task {
            await retiring.value
            signal.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            signal.finish()
        }
        var iterator = completion.makeAsyncIterator()
        _ = await iterator.next()
        timer.cancel()
    }

    public func signOut() {
        model?.clearLocalDrafts()
        model?.clearLocalInbox()
        let departing = activeAccountID
        _ = resetAttempt(logout: true)
        model = nil
        connectionStatus = nil
        forgetSelection()
        if let departing {
            Self.deleteSelection(for: departing)
            removeDeliveredNotifications(departing)
        }
        if let departing {
            // Roster removal and the active credential are separate stores: report a
            // roster failure without hiding it behind the credential removal below.
            // The entry stays on failure, so forgetting can simply be tried again.
            do { try accounts.remove(departing) }
            catch { sessionWarning = Self.persistenceWarning }
            DownloadCenter.shared.forget(account: departing)
            forgetCachedHistory(departing)
        }
        activeAccountID = nil
        refreshRoster()
        do { try credentials.remove() }
        catch { fail(error.localizedDescription); return }
        isBusy = false
        status = LocalizedString.string("session.status.signInAgain")
        // Another saved account takes over instead of dropping back to the sign-in screen.
        if sessionWarning == nil, let next = savedAccounts.first(where: { $0.id != departing }) { switchAccount(to: next.id, chosen: false) }
    }

    // MARK: Hosted web login

    /// Opens Discord's own login page in a sheet, for what the native form cannot finish: a
    /// security key or passkey, or a step such as a new password.
    public func presentWebLogin() {
        guard loginAllowed() else { return }
        guard !proxyNeedsKeychain else { fail(LocalizedString.string("proxy.unavailable")); return }
        guard model == nil, !webLoginPresented, switchingTo == nil else { return }
        // Retire QR/MFA before opening a second path. Dismissal leaves an idle
        // form instead of starting another network request behind the sheet.
        usePasswordSignIn()
        webLoginPresented = true
        let generation = attempt
        loginTask = Task { [weak self, webLoginLifetime] in
            do { try await Task.sleep(for: webLoginLifetime) } catch { return }
            guard let self, self.attempt == generation, self.webLoginPresented else { return }
            self.dismissWebLogin()
            self.fail(LocalizedString.string("error.authInvalid"))
        }
    }

    public func dismissWebLogin() {
        guard webLoginPresented else { return }
        loginTask?.cancel()
        loginTask = nil
        webLoginPresented = false
    }

    /// The hosted page produced a session token. It connects like any other sign-in.
    /// Trust boundary, kept separate from the native password and QR methods: this
    /// path depends on the hosted page exposing its session credential to the web
    /// view. Removing it is a product decision, not taken here.
    public func completeWebLogin(token: String, generation: UUID) {
        guard generation == attempt, webLoginPresented, WebLoginToken.isPlausible(token) else { return }
        let adding = isAddingAccount
        let generation = resetAttempt()
        isAddingAccount = adding
        signInMethod = .password
        status = LocalizedString.string("session.status.loadingAccount")
        loginTask = Task { [weak self] in await self?.connect(token: token, generation: generation) }
    }

    // MARK: Connection

    /// Probe a live connection without changing its state or shortening retry delays.
    /// After the gateway loop stopped for good there is nothing left to nudge, so the
    /// session starts over explicitly (one fresh loop, never two).
    public func reconnectNow() {
        if gatewayStopped {
            // A failed Keychain write may leave the previous account on disk.
            // Reconnect only the confirmed owner of the in-memory session.
            if let id = activeAccountID, let token = preferredToken {
                guard loginAllowed() else { return }
                fallbackAccount = nil
                let current = accounts.account(id) ?? SavedAccount(id: id, username: "", displayName: "")
                beginLoading(account: current, token: token)
            } else {
                retry()
            }
            return
        }
        client?.systemEvent(event: .networkChanged)
    }

    /// Puts a changed proxy in effect and reconnects the running account through it.
    /// On the sign-in surface there is no account to reconnect: the in-flight attempt
    /// is dropped instead, so its client (built with the old route) cannot be the one
    /// that finishes signing in under the new settings.
    public func applyProxyChange(_ settings: ProxySettings = ProxySettingsStore.system.load()) {
        guard settings.isComplete else { error = LocalizedString.string("proxy.unavailable"); return }
        NetworkProxy.current = settings.proxy
        proxyNeedsKeychain = false
        if isRestoring {
            restored = false
            restore()
            return
        }
        if let pending = switchingTo {
            switchAccount(to: pending.id)
            return
        }
        guard model != nil, let id = activeAccountID, let account = accounts.account(id), let token = preferredToken else {
            if signInMethod == .password {
                usePasswordSignIn()
            } else {
                signIn()
            }
            return
        }
        fallbackAccount = nil
        beginLoading(account: account, token: token)
    }

    // MARK: Accounts

    func refreshRoster() { savedAccounts = accounts.accounts }

    public var canAddAccount: Bool { savedAccounts.count < AccountRoster.maximum }

    /// Records the connected account and its token so it can be switched to later. A token is
    /// only written when it changed: with a changed code signature every Keychain write asks
    /// for the login password.
    private func registerActiveAccount(core: PaneClient) {
        guard let token = preferredToken, let id = core.currentUserId(), id != 0 else { return }
        activeAccountID = id
        let known = accounts.account(id)
        guard accounts.upsert(known ?? SavedAccount(id: id, username: "", displayName: "")) else {
            sessionWarning = LocalizedString.string("accounts.full", Int64(AccountRoster.maximum))
            return
        }
        do { try accounts.rememberToken(token, for: id) }
        catch { sessionWarning = Self.persistenceWarning }
        refreshRoster()
    }

    /// Keeps the saved name and avatar in step with the live profile.
    private func syncActiveAccountProfile(_ model: AppModel) {
        guard let user = model.currentUser, user.id == activeAccountID else { return }
        let entry = SavedAccount(id: user.id, username: user.username, displayName: user.displayName, avatarURL: user.avatarURL)
        guard accounts.account(user.id) != entry, accounts.upsert(entry) else { return }
        refreshRoster()
    }

    /// Switch to another saved account. The window shows a loading surface for it meanwhile;
    /// if it fails the previous account comes back and a toast says why.
    public func switchAccount(to id: Snowflake) { switchAccount(to: id, chosen: true) }

    private func switchAccount(to id: Snowflake, chosen: Bool) {
        guard !isAwaitingPermission else { return }
        guard id != activeAccountID || model == nil, let target = accounts.account(id) else { return }
        guard model != nil || loginAllowed() else { return }
        let token: String
        do {
            guard let stored = try accounts.tokens.token(for: id) else {
                // No token behind this entry: forget it. A removal failure keeps the
                // entry (and the failure stays visible via the toast below).
                try accounts.remove(id); refreshRoster()
                forgetCachedHistory(id)
                toasts.show(LocalizedString.string("accounts.switchFailed", target.displayName), kind: .error)
                return
            }
            token = stored
        } catch is PreviousLogin {
            // Reauthenticate an existing entry even when all five slots are taken.
            if model != nil {
                guard loginAllowed() else { return }
                if let current = activeAccountID, let token = preferredToken { fallbackAccount = (current, token) }
                usePasswordSignIn()
                isAddingAccount = true
            }
            error = PreviousLogin().localizedDescription
            return
        } catch let failure as KeychainFailure where failure.status == errSecInteractionNotAllowed {
            if model == nil { error = failure.localizedDescription }
            else { toasts.show(failure.localizedDescription, kind: .error) }
            return
        } catch let failure as KeychainFailure where failure.needsPermission {
            // Without a choice of theirs the sign-in screen simply lists the account.
            if chosen { switchAskingPermission(to: target) }
            return
        } catch {
            toasts.show(LocalizedString.string("accounts.switchFailed", target.displayName), kind: .error)
            return
        }
        switchAccount(to: target, token: token)
    }

    private func switchAccount(to target: SavedAccount, token: String) {
        if fallbackAccount == nil, let current = activeAccountID, let currentToken = preferredToken {
            fallbackAccount = (current, currentToken)
        }
        beginLoading(account: target, token: token)
    }

    /// The person chose this account, so macOS may ask them about its login right away. A
    /// running account stays up until the answer; a sign-in that has not finished gives way,
    /// because its success must not be undone by an answer that comes later.
    private func switchAskingPermission(to target: SavedAccount) {
        let signingIn = model == nil
        let generation = signingIn ? resetAttempt() : attempt
        if signingIn { status = LocalizedString.string("session.status.loadingAccount") }
        let tokens = accounts.tokens
        ask(generation, { try tokens.tokenAskingPermission(for: target.id) }) { session, answer in
            if let token = try? answer.get() { return session.switchAccount(to: target, token: token) }
            if signingIn {
                session.isBusy = false
                session.status = LocalizedString.string("session.status.signInAgain")
            }
            session.toasts.show(LocalizedString.string("accounts.switchFailed", target.displayName), kind: .error)
        }
    }

    func bindSecurity(_ security: AccountSecurityModel, account: Snowflake?) {
        let generation = attempt
        let valid = { [weak self] in
            guard let self, let account else { return false }
            return self.attempt == generation && self.activeAccountID == account && self.switchingTo == nil
        }
        security.tokenRotated = { [weak self] token in
            if valid() { self?.storeRotatedToken(token) }
        }
        security.accountRemoved = { [weak self] in
            if valid() { self?.signOut() }
        }
        security.finished = { [weak self] in
            if valid() { self?.adoptRotatedToken() }
        }
    }

    /// Saves a token Discord issued after a password or two-factor change. The running
    /// connection keeps going until `adoptRotatedToken`, so the screen that made the change
    /// can finish what it is showing.
    public func storeRotatedToken(_ token: String) {
        guard WebLoginToken.isPlausible(token) else { return }
        rotatedToken = token
        do {
            try credentials.save(token)
        } catch { sessionWarning = Self.persistenceWarning }
        do {
            if let id = activeAccountID { try accounts.rememberToken(token, for: id) }
        } catch { sessionWarning = Self.persistenceWarning }
    }

    /// Reconnects the running account with the rotated token, if there is one.
    public func adoptRotatedToken() {
        guard let token = rotatedToken, let id = activeAccountID, let current = accounts.account(id) else { return }
        fallbackAccount = nil
        beginLoading(account: current, token: token)
    }

    private func beginLoading(account: SavedAccount, token: String) {
        switchingTo = account
        isAddingAccount = false
        forgetSelection()
        if let departing = activeAccountID {
            removeDeliveredNotifications(departing)
        }
        // The active credential is persisted only after the account itself connects
        // (see `connect`): saving the target here would make a failed switch look
        // like the active choice, and `try?` hid exactly the failures that matter.
        let generation = resetAttempt()
        activeAccountID = nil
        status = LocalizedString.string("session.status.loadingAccount")
        loginTask = Task { [weak self] in await self?.connect(token: token, generation: generation) }
    }

    /// After a failed switch, reconnect the account that was running and tell the person.
    /// Returns false when there is nothing to return to.
    private func recoverFromFailedSwitch(_ error: Error) -> Bool {
        guard let target = switchingTo, let back = fallbackAccount, back.id != target.id,
              let previous = accounts.account(back.id) else { return false }
        fallbackAccount = nil
        pendingNotice = LocalizedString.string("accounts.switchFailed", target.displayName)
        beginLoading(account: previous, token: back.token)
        return true
    }

    /// Show the sign-in screen to add another account. The running account stays saved and is
    /// the one that comes back if the person cancels.
    public func beginAddingAccount() {
        guard canAddAccount, model != nil else { return }
        if let current = activeAccountID, let token = preferredToken { fallbackAccount = (current, token) }
        signIn()
        isAddingAccount = true
    }

    public func cancelAddingAccount() {
        guard isAddingAccount, let back = fallbackAccount, let account = accounts.account(back.id),
              loginAllowed() else { return }
        fallbackAccount = nil
        beginLoading(account: account, token: back.token)
    }

    private func currentSlotToken(for id: Snowflake) throws -> String? {
        do { return try accounts.tokens.token(for: id) }
        catch is PreviousLogin { return nil } // Only the untouched old service has an item.
        catch let failure as KeychainFailure where failure.needsPermission {
            return nil // Written by another build, so it is not what this one runs on.
        }
    }

    /// Forget a saved account on this Mac. The running account signs out; any other is only
    /// removed locally, so its sessions stay listed under Settings → Sessions until revoked.
    public func removeAccount(_ id: Snowflake) {
        if id == activeAccountID { signOut(); return }
        do {
            // The active slot should contain only the current session. A stale
            // value may also predate rotation of the forgotten roster token.
            if let stored = try credentials.persistedCredential(),
               try stored == currentSlotToken(for: id) ||
                   (sessionToken != nil && stored != sessionToken && stored != rotatedToken) {
                try credentials.remove()
                if let replacement = preferredToken, replacement != stored {
                    do { try credentials.save(replacement) }
                    catch { sessionWarning = Self.persistenceWarning }
                }
            }
            try accounts.remove(id)
        }
        catch {
            // The credential could not be removed, so the account stays listed and
            // nothing of theirs is purged yet: forgetting can be retried as a whole.
            sessionWarning = Self.persistenceWarning
            refreshRoster()
            return
        }
        DownloadCenter.shared.forget(account: id)
        forgetCachedHistory(id)
        Self.deleteSelection(for: id)
        mediaPipeline.purgeNamespace(Self.mediaNamespace(account: id))
        removeDeliveredNotifications(id)
        refreshRoster()
    }

    /// Deletes a forgotten account's cached history. A client still shutting down may
    /// hold that database, so the removal queues behind it.
    private func forgetCachedHistory(_ id: Snowflake) {
        let directory = coreCacheDirectory
        let remove: @MainActor @Sendable () -> Void = { [toasts] in
            do { try removeAccountCache(cacheDir: directory, userId: id) }
            catch { toasts.show(Self.persistenceWarning, kind: .error) }
        }
        guard let previous = retiringClient else { return remove() }
        retiringClient = Task {
            await previous.value
            remove()
        }
    }

    /// Waits for the retired client's shutdown to finish — its session stopped and,
    /// on logout, its cache cleared — before this attempt creates or starts a client
    /// against the same cache directory.
    private func drainRetiringClient() async {
        guard let retiringClient else { return }
        // Keep the barrier visible to every attempt that arrives while we suspend.
        await retiringClient.value
        if self.retiringClient == retiringClient { self.retiringClient = nil }
    }

    @discardableResult private func resetAttempt(logout: Bool = false, clearMedia: Bool? = nil, restoringLaunch: Bool = false) -> UUID {
        lifecycle.stop()
        if logout || clearMedia == true {
            closedVoiceControls = nil
        } else if let model, let owner = activeAccountID {
            let voice = model.voice
            closedVoiceControls = voice.muted || voice.deafened ? (owner, voice.muted, voice.deafened) : nil
        }
        // Retire every projection before a new account can install. SwiftUI can
        // coalesce the nil transition, particularly when restoring from cache.
        if let model {
            // When shutting down a live client, let `client.shutdown` own the single
            // gateway voice leave instead of racing an unstructured `leaveVoice()` task.
            model.retireWindow(sendVoiceLeave: client == nil)
            windowRegistry.releaseAll(ownedBy: model)
        }
        rotatedToken = nil
        CaptchaCenter.shared.cancelAll()
        DownloadCenter.shared.activate(account: nil)
        gatewayState = "idle"
        if let departing = activeAccountID, NotificationService.shared.currentAccount == departing {
            NotificationService.shared.currentAccount = nil
        }
        webLoginPresented = false
        signInProblem = nil
        // A quit or switch keeps the account's namespaced disk cache for its next launch;
        // only a logout deletes it. Decoded, account-bound render caches go either way.
        let leavingAccount = model != nil || mediaStarted
        mediaPipeline.endAccount(clearDisk: clearMedia ?? logout)
        if leavingAccount {
            ChatRenderCaches.clearAll()
            Twemoji.clearCache()
            GIFSearchPreviewLoader.clear()
        }
        mediaStarted = false
        sessionToken = nil
        EmojiStore.shared.clear()
        accountPlugins.clearAccountData()
        MediaViewer.shared.dismiss()
        pendingNotification = nil
        model = nil
        changeEpoch = nil
        attempt = restoringLaunch ? (launchTicket ?? UUID()) : UUID()
        launchTicket = nil
        loginTask?.cancel()
        changesTask?.cancel()
        projectionTask?.cancel()
        projectionTask = nil
        pendingAccountRefresh = nil
        qrLogin?.cancel()
        qrLogin = nil
        gatewayStopped = false
        if let client {
            client.cancelRequests()
            // Tracked, not fire-and-forget: the next attempt waits for this shutdown
            // (cache close and clear included) before it may open the same database.
            let previous = retiringClient
            retiringClient = Task { [toasts] in
                await previous?.value
                await client.shutdown(logout: logout)
                if logout {
                    for key in Diagnostics.logoutWarnings(client.takeSessionDiagnostics()) {
                        toasts.show(LocalizedString.string(key), kind: .error)
                    }
                }
            }
        }
        client = nil
        qrCode = nil
        approvalUsername = nil
        error = nil
        sessionWarning = nil
        isBusy = true
        return attempt
    }

    private func connect(token: String, generation: UUID, prewarmed: Task<PaneClient, Never>? = nil) async {
        guard attempt == generation, !Task.isCancelled else {
            if let prewarmed { let core = await prewarmed.value; await core.shutdown(logout: false) }
            return
        }
        // The previous client still owns the cache until its shutdown lands; opening
        // the same database now is how one account's clear meets another's writes.
        await drainRetiringClient()
        guard attempt == generation, !Task.isCancelled else {
            if let prewarmed { let core = await prewarmed.value; await core.shutdown(logout: false) }
            return
        }
        guard await prepareProxy(for: generation) else {
            if let prewarmed { let core = await prewarmed.value; await core.shutdown(logout: false) }
            return
        }
        status = LocalizedString.string("session.status.loadingAccount")
        // Opening the SQLite cache and restoring the cached projection is synchronous Rust
        // work proportional to the account size, so it runs off the main thread.
        let factory = clientFactory
        let core: PaneClient
        if let prewarmed {
            core = await prewarmed.value
        } else {
            core = await Task.detached(priority: .userInitiated) { factory?() ?? Self.makeClient() }.value
        }
        guard attempt == generation, !Task.isCancelled else { await core.shutdown(logout: false); return }
        client = core
        // Shutdown also wakes a blocked nextChanges call; no detached long-poll is left behind.
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(40)) }
            catch { return }
            guard attempt == generation else { return }
            await core.shutdown(logout: false)
        }
        defer { timeout.cancel() }
        do {
            let cachedStartup = try await Task.detached(priority: .userInitiated) {
                try core.start(token: token)
                return core.hasCachedStartup()
            }.value
            guard attempt == generation, !Task.isCancelled else { return }
            sessionToken = token
            lifecycle.start { [weak core] event in core?.systemEvent(event: event) }
            // A validated cache can render the account before the gateway reaches READY.
            // The cache already proved this token is the cached account's, so the
            // active credential is persisted here too — with failures surfaced, not
            // swallowed (the live path below does the same after READY).
            if cachedStartup {
                guard let owner = core.currentUserId(), owner != 0,
                      switchingTo == nil || switchingTo?.id == owner else { throw SessionFailure.unavailable }
                do { try credentials.save(token) }
                catch { sessionWarning = Self.persistenceWarning }
                if credentials.requiresLoginAfterRestart { sessionWarning = Self.persistenceWarning }
                recordIdentityProfile()
                startMedia(core: core)
                install(core: core, generation: generation, offline: true)
                return
            }
            // The REST token check runs beside the gateway instead of in front of it, so
            // READY is not held back by a serial GET /users/@me. A failed check shuts the
            // core down, which ends the loop below, and its error is rethrown there.
            let validation = Task {
                do {
                    let user = try await core.accountUser()
                    guard !user.bot else { throw SessionFailure.unavailable }
                    return user.id
                }
                catch {
                    if attempt == generation, !Task.isCancelled { await core.shutdown(logout: false) }
                    throw error
                }
            }
            defer { validation.cancel() }
            var ready = false
            while let batch = await core.nextChanges() {
                guard attempt == generation, !Task.isCancelled else { return }
                for change in batch.changes {
                    if case .connection(.connected) = change { ready = true }
                    if case .authInvalid = change { throw CoreError.AuthInvalid }
                    if case .sessionInvalid(let reason) = change { throw SessionFailure.gateway(reason) }
                }
                if ready { break }
            }
            let owner = try await validation.value
            guard ready, owner != 0, owner == core.currentUserId(),
                  switchingTo == nil || switchingTo?.id == owner else { throw SessionFailure.unavailable }
            guard attempt == generation, !Task.isCancelled else { return }
            do { try credentials.save(token) }
            catch { sessionWarning = Self.persistenceWarning }
            recordIdentityProfile()
            if credentials.requiresLoginAfterRestart { sessionWarning = Self.persistenceWarning }
            startMedia(core: core)
            install(core: core, generation: generation, offline: false)
        } catch {
            guard attempt == generation else { return }
            lifecycle.stop()
            await core.shutdown(logout: false)
            guard attempt == generation, !Task.isCancelled else { return }
            if case CoreError.AuthInvalid = error {
                // Until the target connects the active slot still holds the previous
                // account. Never delete that credential on a rejected switch.
                if fallbackAccount == nil {
                    savedLoginNeedsPermission = false
                    do { try credentials.remove() }
                    catch { sessionWarning = Self.persistenceWarning }
                }
                if let target = switchingTo {
                    do {
                        try accounts.remove(target.id)
                        forgetCachedHistory(target.id)
                    }
                    catch { toasts.show(Self.persistenceWarning, kind: .error) }
                    refreshRoster()
                }
            }
            // A terminal Gateway rejection or a server wait also stops automatic
            // fallback to another account. Only a deliberate retry may start it.
            if case CoreError.RateLimited(let ms, _) = error {
                let seconds = max(1, ms / 1000 + (ms % 1000 == 0 ? 0 : 1))
                loginDeadline = .now + .seconds(Int64(UInt32(clamping: seconds)))
                fallbackAccount = nil
            } else if case SessionFailure.gateway = error {
                fallbackAccount = nil
            } else if recoverFromFailedSwitch(error) { return }
            switchingTo = nil
            fail(Self.message(for: error))
        }
    }

    /// A reset for the account already on screen (cached startup reaching live READY, or a
    /// reconnect) reconciles in place; anything else is a new account and resets fully.
    nonisolated static func reconcilesSameAccount(shown: Snowflake?, live: UInt64?) -> Bool {
        guard let shown, let live, live != 0 else { return false }
        return shown == live
    }

    /// A stable, non-secret media-cache folder name for one account, so avatars and guild
    /// icons survive restarts. Derived from the account id (not the token) so a rotated
    /// token keeps the same cache.
    nonisolated static func mediaNamespace(account: UInt64) -> String {
        let digest = SHA256.hash(data: Data("panecord-media:\(account)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(32).description
    }

    @ObservationIgnored var removeDeliveredNotifications: (Snowflake) -> Void = {
        NotificationService.shared.removeDelivered(forAccount: $0)
    }
    @ObservationIgnored var windowRegistry = WindowModelRegistry.shared
    @ObservationIgnored lazy var accountPlugins = PluginHost.shared
    @ObservationIgnored var makeModel: (CoreDiscordClient) -> AppModel = { AppModel(service: $0) }

    func consume(_ batch: ChangeBatch, model: AppModel) {
        let trace = PerformanceTrace.begin(.consume)
        defer { PerformanceTrace.end(.consume, trace) }
        if let epoch = changeEpoch, batch.epoch < epoch { return }
        let windows = windowRegistry.projections(for: model)
        let reset = (changeEpoch != nil && changeEpoch != batch.epoch) || batch.changes.contains(where: { if case .reset = $0 { return true }; return false })
        if reset {
            projectionTask?.cancel()
            projectionTask = nil
            pendingAccountRefresh = nil
            let live = client?.currentUserId()
            for window in windows {
                window.handleSessionReset(reconcilingSameAccount: Self.reconcilesSameAccount(shown: window.currentUser?.id, live: live))
            }
            if let token = preferredToken {
                do { try credentials.save(token) }
                catch { sessionWarning = Self.persistenceWarning }
            }
            if let client { startMedia(core: client) }
            if !gatewayStopped { connectionStatus = nil }
        }
        changeEpoch = batch.epoch
        var userIDs: Set<Snowflake> = []
        var allUsers = false
        var privateChanged = false
        var callsChanged = false
        var broad = reset
        var readIDs: Set<Snowflake> = []
        var allReadStates = reset
        for change in batch.changes {
            switch change {
            case .connection(let state):
                guard !gatewayStopped else { continue }
                gatewayState = "\(state)"
                // Connection changes can coalesce to just "connected" after a resume.
                model.gifFavorites.reset(account: model.currentUser?.id)
                switch state {
                case .connected: connectionStatus = nil; gatewayStopped = false
                case .connecting, .resuming, .reconnecting: connectionStatus = LocalizedString.string("session.connection.reconnecting")
                case .disconnected: connectionStatus = LocalizedString.string("session.connection.closed")
                }
            case .accountInvalidated, .guildListInvalidated:
                broad = true
            case .usersChanged(let ids, let all):
                userIDs.formUnion(ids); allUsers = allUsers || all
            case .readStatesChanged(let ids, let all):
                readIDs.formUnion(ids); allReadStates = allReadStates || all
            case .privateChannelsChanged:
                privateChanged = true
            case .callsChanged:
                callsChanged = true
            case .voiceChannelEffect(let effect):
                model.receiveVoiceChannelEffect(CoreDiscordClient.voiceChannelEffect(effect))
            case .channelsChanged(let guild):
                for window in windows { Task { await window.refreshProjectedChannels(guild: guild) } }
            case .forumPostActivity(let activity):
                let update = ForumActivity(
                    guildID: activity.guild, forumID: activity.forum, threadID: activity.thread,
                    latestMessageID: activity.latestMessage, replyCount: activity.replyCount,
                    pinned: activity.pinned, archived: activity.archived, removed: activity.removed, visible: activity.visible,
                    mayInsert: activity.mayInsert, needsRefresh: activity.needsRefresh
                )
                for window in windows { window.receiveForumActivity(update) }
            case .memberListChanged(let guild):
                for window in windows { Task { await window.handleMemberListChanged(guild: guild) } }
            case .membersChanged(let guild, let complete):
                for window in windows { Task { await window.handleMembersChanged(guild: guild, complete: complete) } }
            case .guildEmojisChanged(let guild):
                for window in windows { window.invalidateEmoji(guild: guild) }
            case .scheduledEventsChanged(let guild):
                for window in windows { Task { await window.handleScheduledEventsChanged(guild: guild) } }
            case .typingState(let channel, let generation, let updates):
                guard client?.channelTypingGeneration(channel: channel) == generation else { continue }
                for window in windows { window.receiveTypingChanges(channel: channel, started: updates.filter(\.active).map(\.user), stopped: updates.filter { !$0.active }.map(\.user)) }
            case .notification(let event):
                model.handleNotification(IncomingNotification(
                    channel: event.channel, message: event.message, guild: event.guild,
                    authorID: event.author, authorName: event.authorName, content: event.content,
                    mentionsMe: event.mentionsMe, isDM: event.isDm, desktopEligible: event.desktopEligible,
                    mentionsDirectly: event.mentionsDirectly, isQuiet: event.isQuiet),
                    reading: windowRegistry.readingChannel(for: model))
            case .messages(let channel, let ops):
                let viewers = windows.filter { $0.selectedChannelID == channel }
                guard !viewers.isEmpty || model.inbox.entries.contains(where: { $0.channel == channel }) else { continue }
                // The core collapsed a burst it could not hand over op by op: re-read
                // the newest window instead of applying a partial list.
                if ops.contains(where: { if case .windowReplaced = $0 { true } else { false } }) {
                    for viewer in viewers { viewer.selectedTimeline?.resync() }
                    continue
                }
                var spoken: [Message] = []
                let mutations: [ChannelTimeline.Mutation] = ops.compactMap { op in
                    switch op {
                    case .upsert(let message):
                        let projected = CoreDiscordClient.message(message)
                        spoken.append(projected)
                        return .upsert(projected)
                    case .remove(let id): return .remove(id)
                    default: return nil
                    }
                }
                model.inbox.apply(mutations, channel: channel)
                for viewer in viewers { viewer.selectedTimeline?.apply(mutations) }
                // A message visible in two windows must only be spoken once.
                for message in spoken { viewers.first?.announceSpoken(message) }
            case .authInvalid:
                // The old token was retired by the account's own security change.
                if rotatedToken != nil { adoptRotatedToken(); return }
                let revoked = activeAccountID
                _ = resetAttempt(clearMedia: true)
                model.clearTyping()
                self.model = nil
                do { try credentials.remove() }
                catch { sessionWarning = Self.persistenceWarning }
                if let revoked {
                    removeDeliveredNotifications(revoked)
                    do { try accounts.remove(revoked) }
                    catch { sessionWarning = Self.persistenceWarning }
                    DownloadCenter.shared.forget(account: revoked)
                    forgetCachedHistory(revoked)
                    activeAccountID = nil
                    refreshRoster()
                }
                fail(LocalizedString.string("session.connection.revoked"))
                return
            case .sessionInvalid(let reason):
                // The gateway may have stopped for good (spent invalid-session
                // budget): remember it so `reconnectNow` starts fresh instead of
                // nudging a dead loop. Ordinary invalidations clear on live READY.
                lifecycle.stop()
                gatewayStopped = true
                model.gifFavorites.reset(account: model.currentUser?.id)
                connectionStatus = LocalizedString.string(reason == "rate_limited_4008"
                    ? "session.connection.rateLimited" : "session.connection.startFailed")
            default: break
            }
        }
        syncActiveAccountProfile(model)
        if allReadStates || !readIDs.isEmpty {
            for window in windows { Task { await window.refreshReadStates(ids: readIDs, all: allReadStates) } }
        }
        if broad || allUsers || !userIDs.isEmpty { for window in windows { window.scheduleFriendsRefresh() } }
        if broad || allUsers || privateChanged || callsChanged || !userIDs.isEmpty {
            scheduleAccountRefresh(AccountRefresh(ids: userIDs, all: allUsers, privateChanged: privateChanged, broad: broad, callsChanged: callsChanged), model: model)
        }
    }

    /// Keep a route for menu-bar-only sessions after the last window closes.
    public func installNotificationFallback(showWindow: @escaping @MainActor () -> Void) {
        NotificationService.shared.onAction = { [weak self] intent, account in
            guard let self, let account, intent != .ignore, self.model != nil,
                  self.activeAccountID == account || self.accounts.account(account) != nil else { return }
            if case .open = intent { showWindow() }
            let generation = self.attempt
            Task { [weak self] in
                guard let self, self.attempt == generation else { return }
                await self.routeNotification(intent: intent, account: account)
            }
        }
    }

    /// Routes a notification action stamped for another account. The action is never
    /// applied as the active account: switch to the stamped account when it is still
    /// in the roster, otherwise ignore the intent entirely.
    func routeNotification(intent: NotificationIntent, account: Snowflake) async {
        guard let model else { return }
        if model.currentUser?.id == account {
            await model.performNotificationAction(intent)
            return
        }
        if activeAccountID == account {
            await performPendingNotification((intent, account), model: model)
            return
        }
        guard accounts.account(account) != nil else { return }
        switchAccount(to: account)
        // Recorded only after the switch's reset, which clears older intents: the
        // intent then belongs to this attempt (and its install), fires exactly once
        // on that account, and a cancelled switch drops it with the reset.
        if switchingTo?.id == account { pendingNotification = (intent, account) }
    }

    /// Waits for the switched-to account's model to name that account, then applies
    /// the pending intent. A switch that never lands drops the intent.
    private func performPendingNotification(_ pending: (intent: NotificationIntent, account: Snowflake), model: AppModel) async {
        guard self.model === model else { return }
        if model.currentUser == nil, !model.isBootstrapping { await model.refreshAccount() }
        let deadline = ContinuousClock.now + .seconds(30)
        while self.model === model, !Task.isCancelled, ContinuousClock.now < deadline {
            if model.currentUser?.id == pending.account, !model.isBootstrapping {
                await model.performNotificationAction(pending.intent)
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard self.model === model else { return }
        }
    }

    /// One account refresh runs at a time. Requests that arrive meanwhile merge into a
    /// single pending refresh instead of queueing one full refresh per change batch.
    private func scheduleAccountRefresh(_ request: AccountRefresh, model: AppModel) {
        pendingAccountRefresh = pendingAccountRefresh.map { $0.merged(with: request) } ?? request
        guard projectionTask == nil else { return }
        projectionTask = Task { [weak self] in
            while let self, !Task.isCancelled, let next = self.pendingAccountRefresh {
                self.pendingAccountRefresh = nil
                for window in self.windowRegistry.projections(for: model) {
                    guard !Task.isCancelled else { return }
                    await window.refreshAccountChanges(ids: next.ids, all: next.all, privateChanged: next.privateChanged, broad: next.broad, callsChanged: next.callsChanged)
                }
            }
            if !Task.isCancelled { self?.projectionTask = nil }
        }
    }

    private static var persistenceWarning: String { LocalizedString.string("session.persistenceWarning") }

    private static let legacySelectionKey = "PaneCordLastChannelV1"

    /// The persisted key for one account's last channel, keyed like drafts are.
    static func selectionKey(for account: Snowflake) -> String { "\(legacySelectionKey).\(account)" }

    private static func decodeSelection(_ stored: [String: String]) -> ChannelSelection? {
        guard let guild = stored["guild"].flatMap({ Snowflake($0) }),
              let channel = stored["channel"].flatMap({ Snowflake($0) }),
              guild != 0, channel != 0 else { return nil }
        return ChannelSelection(guild: guild, channel: channel)
    }

    /// The pre-account global selection, read once at launch as a migration source.
    static func loadLegacySelection(defaults: UserDefaults = .standard) -> ChannelSelection? {
        guard let stored = defaults.dictionary(forKey: legacySelectionKey) as? [String: String] else { return nil }
        return decodeSelection(stored)
    }

    /// One account's last channel. A missing per-account entry migrates the legacy
    /// global entry to that account (once, deleting the legacy key), so the first
    /// account after the upgrade keeps its place without sharing it with the next.
    static func loadSelection(for account: Snowflake, defaults: UserDefaults = .standard) -> ChannelSelection? {
        let key = selectionKey(for: account)
        if let stored = defaults.dictionary(forKey: key) as? [String: String],
           let selection = decodeSelection(stored) {
            return selection
        }
        guard let legacy = loadLegacySelection(defaults: defaults) else { return nil }
        defaults.set(["guild": String(legacy.guild), "channel": String(legacy.channel)], forKey: key)
        defaults.removeObject(forKey: legacySelectionKey)
        return legacy
    }

    static func storeSelection(_ selection: ChannelSelection, for account: Snowflake, defaults: UserDefaults = .standard) {
        defaults.set(["guild": String(selection.guild), "channel": String(selection.channel)],
                     forKey: selectionKey(for: account))
    }

    static func deleteSelection(for account: Snowflake, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: selectionKey(for: account))
    }

    /// Records the channel the window is on, under the active account only. Only the
    /// two ids are stored, and nothing is stored before an account is active.
    private func remember(_ selection: ChannelSelection) {
        guard selection != lastSelection else { return }
        lastSelection = selection
        guard let account = activeAccountID else { return }
        Self.storeSelection(selection, for: account)
    }

    /// Clears only the in-memory selection. The stored per-account entry survives a
    /// switch, so returning to an account reopens where it left off.
    private func forgetSelection() {
        lastSelection = nil
    }

    private func fail(_ message: String) {
        isRestoring = false
        error = message
        isBusy = false
        qrCode = nil
        approvalUsername = nil
        status = LocalizedString.string("session.status.failed")
    }
    private func startMedia(core: PaneClient) {
        guard !mediaStarted else { return }
        mediaStarted = true
        DownloadCenter.shared.activate(account: core.currentUserId())
        accountPlugins.resumeAccountScripts()
        let namespace = core.currentUserId().flatMap { $0 == 0 ? nil : Self.mediaNamespace(account: $0) }
        mediaPipeline.beginAccount(namespace: namespace)
        mediaPipeline.urlRefresher = { [weak core] urls in
            guard let core, let pairs = try? await core.refreshAttachmentUrls(urls: urls.map(\.absoluteString)) else { return [:] }
            return Dictionary(pairs.compactMap { p in URL(string: p.original).flatMap { o in URL(string: p.refreshed).map { (o, $0) } } }, uniquingKeysWith: { a, _ in a })
        }
    }
    private func install(core: PaneClient, generation: UUID, offline: Bool) {
        let model = makeModel(CoreDiscordClient(client: core))
        if let controls = closedVoiceControls, controls.account == core.currentUserId() {
            model.voice.restoreClosedControls(muted: controls.muted, deafened: controls.deafened)
        }
        closedVoiceControls = nil
        model.localGames = LocalGameActivity(observe: { changed in
            let games = RunningGames(loadCatalog: { try await core.macGameCatalog() }, changed: changed)
            return { games.stop() }
        }) { account, name in
            try core.setDetectedGame(account: account, name: name)
        }
        model.isMemberListVisible = false
        if let accountID = core.currentUserId(), accountID != 0 {
            lastSelection = Self.loadSelection(for: accountID)
        }
        model.restoredSelection = lastSelection
        model.notificationAccountRouter = { [weak self] account, intent in
            guard let self, self.attempt == generation else { return }
            await self.routeNotification(intent: intent, account: account)
        }
        if let pending = pendingNotification {
            pendingNotification = nil
            Task { await self.performPendingNotification(pending, model: model) }
        }
        model.selectionDidChange = { [weak self] selection in
            guard let self, self.attempt == generation else { return }
            self.remember(selection)
        }
        self.model = model
        registerActiveAccount(core: core)
        isRestoring = false
        savedLoginNeedsPermission = false
        switchingTo = nil
        isAddingAccount = false
        fallbackAccount = nil
        if let notice = pendingNotice { pendingNotice = nil; toasts.show(notice, kind: .error) }
        isBusy = false
        qrCode = nil
        connectionStatus = offline ? LocalizedString.string("session.connection.offline") : nil
        changesTask = Task { [weak self] in
            while let batch = await core.nextChanges() {
                guard let self, self.attempt == generation, !Task.isCancelled else { return }
                self.consume(batch, model: model)
            }
        }
    }
    nonisolated private static var defaultCoreCacheDirectory: String {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("app.panecord.PaneCord/Core-v1", isDirectory: true).path ?? ""
    }
    /// Where the core keeps each account's history; tests point it at their own folder.
    @ObservationIgnored var coreCacheDirectory = AppSession.defaultCoreCacheDirectory

    nonisolated private static func makeClient() -> PaneClient {
        let cacheDir = defaultCoreCacheDirectory
        let config = ClientConfig(locale: Locale.current.identifier, cacheDir: cacheDir)
        // A concurrent settings change must not split one client across routes.
        let route = NetworkProxy.current
        let http = URLSessionHttpTransport(proxy: route)
        let ws = URLSessionWsTransport(proxy: route)
        let proxyURL = route?.urlString
        if route == nil || proxyURL != nil {
            return createPaneClient(config: config, http: http, ws: ws, proxyUrl: proxyURL)
        }
        return PaneClient(config: config, http: http, ws: ws)
    }
    private static func qrImage(_ url: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
    private static func message(for error: Error) -> String {
        if error is KeychainFailure { return error.localizedDescription }
        if case CoreError.RateLimited(let milliseconds, _) = error { return LocalizedString.string("session.load.rateLimited", Int64(max(1, milliseconds / 1000 + (milliseconds % 1000 == 0 ? 0 : 1)))) }
        if case SessionFailure.gateway(let reason) = error {
            return LocalizedString.string(reason == "rate_limited_4008" ? "session.connection.rateLimited" : "session.load.gateway")
        }
        if case CoreError.AuthInvalid = error { return LocalizedString.string("session.load.authInvalid") }
        return LocalizedString.string("session.load.generic")
    }
}
private enum SessionFailure: Error { case unavailable, gateway(String) }
