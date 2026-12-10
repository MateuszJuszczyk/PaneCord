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
    /// True while the sign-in surface is adding another account to a running roster.
    public private(set) var isAddingAccount = false
    /// The guild channel the last launch ended on, or nil before the first selection.
    public private(set) var lastSelection: ChannelSelection?
    @ObservationIgnored private let credentials: any SessionCredentialStore
    @ObservationIgnored var mediaPipeline = MediaPipeline.shared
    @ObservationIgnored private let lifecycle: SessionLifecycle
    @ObservationIgnored private var client: PaneClient?
    @ObservationIgnored private var sessionToken: String?
    @ObservationIgnored private var mediaStarted = false
    @ObservationIgnored private var qrLogin: QrLogin?
    @ObservationIgnored private var loginTask: Task<Void, Never>?
    @ObservationIgnored private var changesTask: Task<Void, Never>?
    @ObservationIgnored private var projectionTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAccountRefresh: AccountRefresh?
    @ObservationIgnored private var pendingNotification: (intent: NotificationIntent, account: Snowflake)?
    @ObservationIgnored private var changeEpoch: UInt32?
    @ObservationIgnored private var attempt = UUID()
    @ObservationIgnored private var restored = false
    @ObservationIgnored private let clientFactory: (@Sendable () -> PaneClient)?
    @ObservationIgnored let accounts: AccountRoster
    @ObservationIgnored let toasts: ToastCenter
    /// The account to return to when a switch fails or an add-account sign-in is cancelled.
    @ObservationIgnored private var fallbackAccount: (id: Snowflake, token: String)?
    @ObservationIgnored private var pendingNotice: String?
    /// A token Discord issued in place of the running one, not yet used for a connection.
    @ObservationIgnored private var rotatedToken: String?

    /// Where the presented-profile version a stored token was issued under is recorded.
    /// Injected so tests never touch the real defaults.
    @ObservationIgnored private let identityDefaults: UserDefaults
    private static let identityProfileKey = "panecord.identityProfileVersion"

    public init(credentials: any SessionCredentialStore = SessionKeychain(), clientFactory: (@Sendable () -> PaneClient)? = nil,
                accounts: AccountRoster? = nil, toasts: ToastCenter = .shared, identityDefaults: UserDefaults = .standard) {
        self.credentials = credentials
        self.identityDefaults = identityDefaults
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

    public func restore() {
        guard !restored else { return }
        restored = true
        isRestoring = true
        let generation = resetAttempt()
        status = LocalizedString.string("session.status.restoring")
        // Keychain IPC and SQLite cache hydration are independent; run them in parallel on
        // production launches so both finish while the main window is coming up.
        let credentials = self.credentials
        let activateProxy = proxyNeedsKeychain
        proxyNeedsKeychain = false
        let prewarmClient: Task<PaneClient, Never>? = clientFactory == nil
            ? Task.detached(priority: .userInitiated) {
                if activateProxy { ProxySettingsStore.system.activate() }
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
                    // fresh under this one rather than connecting with it.
                    try? credentials.remove()
                    if let prewarmClient {
                        let core = await prewarmClient.value
                        guard self.attempt == generation, !Task.isCancelled else { await core.shutdown(logout: false); return }
                        self.signIn(existingClient: core)
                    } else {
                        self.signIn()
                    }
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
                self.isRestoring = false
                self.error = error.localizedDescription
                self.isBusy = false
                self.status = LocalizedString.string("session.status.unavailable")
            }
        }
    }

    public func retry() {
        do {
            if let token = try credentials.load() {
                let generation = resetAttempt()
                status = LocalizedString.string("session.status.reconnecting")
                loginTask = Task { [weak self] in await self?.connect(token: token, generation: generation) }
            } else { signIn() }
        } catch { signIn() }
    }
    public func signIn() {
        signIn(existingClient: nil)
    }

    private func signIn(existingClient: PaneClient?) {
        // Adding an account starts on no channel: the previous account's selection
        // is keyed to that account and must not leak into the new one.
        lastSelection = nil
        isRestoring = false
        signInMethod = .qr
        mfaPrompt = nil
        smsRequested = false
        let generation = resetAttempt()
        let core = existingClient ?? clientFactory?() ?? Self.makeClient()
        client = core
        let login = core.beginQrLogin()
        qrLogin = login
        status = LocalizedString.string("session.status.preparingQR")
        loginTask = Task { [weak self] in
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
        guard form.canSubmit, !isBusy else { return }
        let generation = resetAttempt()
        signInMethod = .password
        mfaPrompt = nil
        smsRequested = false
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
            fail(SignInFailureMessage.text(failure))
        } catch {
            guard attempt == generation else { return }
            fail(error.localizedDescription)
        }
    }

    /// One second-factor code for the prompt the password step returned.
    public func submitMfaCode(_ form: SignInForm) async {
        guard let prompt = mfaPrompt, form.canSubmitCode, !isBusy, let core = client else { return }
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
            fail(SignInFailureMessage.text(failure))
        } catch {
            guard attempt == generation else { return }
            fail(error.localizedDescription)
        }
    }

    /// Ask Discord to text the account's phone a code for the current prompt.
    public func requestSmsCode() async {
        guard let prompt = mfaPrompt, prompt.sms, !isBusy, let core = client else { return }
        isBusy = true
        error = nil
        do {
            try await core.sendMfaSms(prompt: prompt)
            smsRequested = true
            status = LocalizedString.string("signIn.status.smsSent")
        } catch let failure as LoginFailure {
            fail(SignInFailureMessage.text(failure))
            return
        } catch {
            fail(error.localizedDescription)
            return
        }
        isBusy = false
    }

    public func stop() {
        _ = resetAttempt()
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
            NotificationService.shared.removeDelivered(forAccount: departing)
        }
        if let departing { accounts.remove(departing) }
        activeAccountID = nil
        refreshRoster()
        do { try credentials.remove() }
        catch { fail(error.localizedDescription); return }
        isBusy = false
        status = LocalizedString.string("session.status.signInAgain")
        // Another saved account takes over instead of dropping back to the sign-in screen.
        if let next = savedAccounts.first { switchAccount(to: next.id) }
    }

    // MARK: Hosted web login

    /// Opens Discord's own login page in a sheet, for what the native form cannot finish: a
    /// security key or passkey, or a step such as a new password.
    public func presentWebLogin() {
        webLoginPresented = true
    }

    public func dismissWebLogin() {
        webLoginPresented = false
    }

    /// The hosted page produced a session token. It connects like any other sign-in.
    public func completeWebLogin(token: String) {
        guard webLoginPresented, WebLoginToken.isPlausible(token) else { return }
        let adding = isAddingAccount
        let generation = resetAttempt()
        isAddingAccount = adding
        signInMethod = .password
        status = LocalizedString.string("session.status.loadingAccount")
        loginTask = Task { [weak self] in await self?.connect(token: token, generation: generation) }
    }

    // MARK: Connection

    /// Skips the reconnect back-off: the same nudge a network change gives the gateway.
    public func reconnectNow() {
        client?.systemEvent(event: .networkChanged)
        connectionStatus = LocalizedString.string("session.connection.reconnecting")
    }

    /// Puts a changed proxy in effect and reconnects the running account through it.
    public func applyProxyChange() {
        ProxySettingsStore.system.activate()
        guard model != nil, let id = activeAccountID, let account = accounts.account(id), let token = sessionToken else { return }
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
        guard let token = sessionToken, let id = core.currentUserId(), id != 0 else { return }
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
    public func switchAccount(to id: Snowflake) {
        guard id != activeAccountID || model == nil, let target = accounts.account(id) else { return }
        let token: String
        do {
            guard let stored = try accounts.tokens.token(for: id) else {
                accounts.remove(id); refreshRoster()
                toasts.show(LocalizedString.string("accounts.switchFailed", target.displayName), kind: .error)
                return
            }
            token = stored
        } catch {
            toasts.show(LocalizedString.string("accounts.switchFailed", target.displayName), kind: .error)
            return
        }
        if fallbackAccount == nil, let current = activeAccountID, let currentToken = sessionToken {
            fallbackAccount = (current, currentToken)
        }
        beginLoading(account: target, token: token)
    }

    /// Saves a token Discord issued after a password or two-factor change. The running
    /// connection keeps going until `adoptRotatedToken`, so the screen that made the change
    /// can finish what it is showing.
    public func storeRotatedToken(_ token: String) {
        guard WebLoginToken.isPlausible(token) else { return }
        rotatedToken = token
        do {
            try credentials.save(token)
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
            NotificationService.shared.removeDelivered(forAccount: departing)
        }
        try? credentials.save(token)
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
        if let current = activeAccountID, let token = sessionToken { fallbackAccount = (current, token) }
        signIn()
        isAddingAccount = true
    }

    public func cancelAddingAccount() {
        guard isAddingAccount, let back = fallbackAccount else { return }
        isAddingAccount = false
        switchAccount(to: back.id)
    }

    /// Forget a saved account on this Mac. The running account signs out; any other is only
    /// removed locally, so its sessions stay listed under Settings → Sessions until revoked.
    public func removeAccount(_ id: Snowflake) {
        if id == activeAccountID { signOut(); return }
        accounts.remove(id)
        Self.deleteSelection(for: id)
        mediaPipeline.purgeNamespace(Self.mediaNamespace(account: id))
        NotificationService.shared.removeDelivered(forAccount: id)
        refreshRoster()
    }

    @discardableResult private func resetAttempt(logout: Bool = false, clearMedia: Bool? = nil) -> UUID {
        lifecycle.stop()
        rotatedToken = nil
        CaptchaCenter.shared.cancelAll()
        DownloadCenter.shared.cancelAll()
        gatewayState = "idle"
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
        PluginHost.shared.clearAccountData()
        MediaViewer.shared.dismiss()
        model?.voice.stop()
        model?.speech.stop()
        model?.localGames?.configure(account: nil, allowed: false)
        model?.localGames = nil
        model?.gifFavorites.reset(account: nil)
        model?.resetFriends()
        model?.stopAutoRead()
        model?.clearTyping()
        model?.discardUploadPayloads()
        model?.flushDrafts()
        pendingNotification = nil
        model = nil
        changeEpoch = nil
        attempt = UUID()
        loginTask?.cancel()
        changesTask?.cancel()
        projectionTask?.cancel()
        projectionTask = nil
        pendingAccountRefresh = nil
        qrLogin?.cancel()
        qrLogin = nil
        if let client {
            client.cancelRequests()
            Task { await client.shutdown(logout: logout) }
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
            await core.shutdown(logout: false)
        }
        defer { timeout.cancel() }
        do {
            let cachedStartup = try await Task.detached(priority: .userInitiated) {
                try core.start(token: token)
                return core.hasCachedStartup()
            }.value
            guard attempt == generation, !Task.isCancelled else { await core.shutdown(logout: false); return }
            sessionToken = token
            lifecycle.start { [weak core] event in core?.systemEvent(event: event) }
            // A validated cache can render the account before the gateway reaches READY.
            if cachedStartup {
                recordIdentityProfile()
                startMedia(core: core)
                install(core: core, generation: generation, offline: true)
                return
            }
            // The REST token check runs beside the gateway instead of in front of it, so
            // READY is not held back by a serial GET /users/@me. A failed check shuts the
            // core down, which ends the loop below, and its error is rethrown there.
            let validation = Task.detached(priority: .userInitiated) {
                do { _ = try await core.accountUser() }
                catch { await core.shutdown(logout: false); throw error }
            }
            defer { validation.cancel() }
            var ready = false
            while let batch = await core.nextChanges() {
                guard attempt == generation, !Task.isCancelled else { await core.shutdown(logout: false); return }
                for change in batch.changes {
                    if case .authInvalid = change { throw CoreError.AuthInvalid }
                    if case .sessionInvalid(let reason) = change { throw SessionFailure.gateway(reason) }
                }
                if core.currentUserId() != nil { ready = true; break }
            }
            try await validation.value
            guard ready else { throw SessionFailure.unavailable }
            guard attempt == generation, !Task.isCancelled else { await core.shutdown(logout: false); return }
            do { try credentials.save(token) }
            catch { sessionWarning = Self.persistenceWarning }
            recordIdentityProfile()
            if credentials.requiresLoginAfterRestart { sessionWarning = Self.persistenceWarning }
            startMedia(core: core)
            install(core: core, generation: generation, offline: false)
        } catch {
            if attempt == generation { lifecycle.stop() }
            await core.shutdown(logout: false)
            guard attempt == generation, !Task.isCancelled else { return }
            if case CoreError.AuthInvalid = error {
                try? credentials.remove()
                if let target = switchingTo { accounts.remove(target.id); refreshRoster() }
            }
            if recoverFromFailedSwitch(error) { return }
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

    func consume(_ batch: ChangeBatch, model: AppModel) {
        let trace = PerformanceTrace.begin(.consume)
        defer { PerformanceTrace.end(.consume, trace) }
        if let epoch = changeEpoch, batch.epoch < epoch { return }
        let reset = (changeEpoch != nil && changeEpoch != batch.epoch) || batch.changes.contains(where: { if case .reset = $0 { return true }; return false })
        if reset {
            projectionTask?.cancel()
            projectionTask = nil
            pendingAccountRefresh = nil
            model.handleSessionReset(reconcilingSameAccount: Self.reconcilesSameAccount(shown: model.currentUser?.id, live: client?.currentUserId()))
            if let token = sessionToken {
                do { try credentials.save(token) }
                catch { sessionWarning = Self.persistenceWarning }
            }
            if let client { startMedia(core: client) }
            connectionStatus = nil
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
                gatewayState = "\(state)"
                // Connection changes can coalesce to just "connected" after a resume.
                model.gifFavorites.reset(account: model.currentUser?.id)
                switch state {
                case .connected: connectionStatus = nil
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
                Task { await model.refreshProjectedChannels(guild: guild) }
            case .forumPostActivity(let activity):
                model.receiveForumActivity(ForumActivity(
                    guildID: activity.guild, forumID: activity.forum, threadID: activity.thread,
                    latestMessageID: activity.latestMessage, replyCount: activity.replyCount,
                    pinned: activity.pinned, archived: activity.archived, removed: activity.removed, visible: activity.visible,
                    mayInsert: activity.mayInsert, needsRefresh: activity.needsRefresh
                ))
            case .memberListChanged(let guild):
                Task { await model.handleMemberListChanged(guild: guild) }
            case .membersChanged(let guild, let complete):
                Task { await model.handleMembersChanged(guild: guild, complete: complete) }
            case .guildEmojisChanged(let guild):
                model.invalidateEmoji(guild: guild)
            case .scheduledEventsChanged(let guild):
                Task { await model.handleScheduledEventsChanged(guild: guild) }
            case .typingState(let channel, let generation, let updates):
                guard client?.channelTypingGeneration(channel: channel) == generation else { continue }
                model.receiveTypingChanges(channel: channel, started: updates.filter(\.active).map(\.user), stopped: updates.filter { !$0.active }.map(\.user))
            case .notification(let event):
                model.handleNotification(IncomingNotification(
                    channel: event.channel, message: event.message, guild: event.guild,
                    authorID: event.author, authorName: event.authorName, content: event.content,
                    mentionsMe: event.mentionsMe, isDM: event.isDm, desktopEligible: event.desktopEligible))
            case .messages(let channel, let ops):
                guard channel == model.selectedChannelID else { continue }
                // The core collapsed a burst it could not hand over op by op: re-read
                // the newest window instead of applying a partial list.
                if ops.contains(where: { if case .windowReplaced = $0 { true } else { false } }) {
                    model.selectedTimeline?.resync()
                    continue
                }
                var spoken: [Message] = []
                model.selectedTimeline?.apply(ops.compactMap { op in
                    switch op {
                    case .upsert(let message):
                        let projected = CoreDiscordClient.message(message)
                        spoken.append(projected)
                        return .upsert(projected)
                    case .remove(let id): return .remove(id)
                    default: return nil
                    }
                })
                // Read aloud after the row is in place, so a spoken message is also visible.
                for message in spoken { model.announceSpoken(message) }
            case .authInvalid:
                // The old token was retired by the account's own security change.
                if rotatedToken != nil { adoptRotatedToken(); return }
                let revoked = activeAccountID
                _ = resetAttempt(clearMedia: true)
                model.clearTyping()
                self.model = nil
                try? credentials.remove()
                if let revoked { accounts.remove(revoked); activeAccountID = nil; refreshRoster() }
                fail(LocalizedString.string("session.connection.revoked"))
                return
            case .sessionInvalid:
                model.gifFavorites.reset(account: model.currentUser?.id)
                connectionStatus = LocalizedString.string("session.connection.startFailed")
            default: break
            }
        }
        syncActiveAccountProfile(model)
        if allReadStates || !readIDs.isEmpty {
            Task { await model.refreshReadStates(ids: readIDs, all: allReadStates) }
        }
        if broad || allUsers || !userIDs.isEmpty { model.scheduleFriendsRefresh() }
        if broad || allUsers || privateChanged || callsChanged || !userIDs.isEmpty {
            scheduleAccountRefresh(AccountRefresh(ids: userIDs, all: allUsers, privateChanged: privateChanged, broad: broad, callsChanged: callsChanged), model: model)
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
        guard accounts.account(account) != nil else { return }
        pendingNotification = (intent, account)
        switchAccount(to: account)
    }

    /// Waits for the switched-to account's model to name that account, then applies
    /// the pending intent. A switch that never lands drops the intent.
    private func performPendingNotification(_ pending: (intent: NotificationIntent, account: Snowflake), model: AppModel) async {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if model.currentUser?.id == pending.account {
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
                await model.refreshAccountChanges(ids: next.ids, all: next.all, privateChanged: next.privateChanged, broad: next.broad, callsChanged: next.callsChanged)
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
        let namespace = core.currentUserId().flatMap { $0 == 0 ? nil : Self.mediaNamespace(account: $0) }
        mediaPipeline.beginAccount(namespace: namespace)
        mediaPipeline.urlRefresher = { [weak core] urls in
            guard let core, let pairs = try? await core.refreshAttachmentUrls(urls: urls.map(\.absoluteString)) else { return [:] }
            return Dictionary(pairs.compactMap { p in URL(string: p.original).flatMap { o in URL(string: p.refreshed).map { (o, $0) } } }, uniquingKeysWith: { a, _ in a })
        }
    }
    private func install(core: PaneClient, generation: UUID, offline: Bool) {
        let model = AppModel(service: CoreDiscordClient(client: core))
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
            await self?.routeNotification(intent: intent, account: account)
        }
        if let pending = pendingNotification {
            pendingNotification = nil
            Task { await self.performPendingNotification(pending, model: model) }
        }
        model.selectionDidChange = { [weak self] selection in self?.remember(selection) }
        self.model = model
        registerActiveAccount(core: core)
        isRestoring = false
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
    nonisolated private static func makeClient() -> PaneClient {
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("app.panecord.PaneCord/Core-v1", isDirectory: true).path ?? ""
        let config = ClientConfig(locale: Locale.current.identifier, cacheDir: cacheDir)
        let http = URLSessionHttpTransport()
        let ws = URLSessionWsTransport()
        // Discord traffic rides the Chromium handshake via the factory; the URLSession
        // transports stay as upload/fallback carriage. A configured manual proxy
        // travels as a URL; when it cannot be expressed as one, keep the old
        // transports whole rather than silently dropping the proxy.
        if NetworkProxy.current == nil || NetworkProxy.current?.urlString != nil {
            return createPaneClient(config: config, http: http, ws: ws, proxyUrl: NetworkProxy.current?.urlString)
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
        if case CoreError.RateLimited(let milliseconds, _) = error { return LocalizedString.string("session.load.rateLimited", Int64(max(1, milliseconds / 1000))) }
        if case SessionFailure.gateway = error { return LocalizedString.string("session.load.gateway") }
        if case CoreError.AuthInvalid = error { return LocalizedString.string("session.load.authInvalid") }
        return LocalizedString.string("session.load.generic")
    }
}
private enum SessionFailure: Error { case unavailable, gateway(String) }
