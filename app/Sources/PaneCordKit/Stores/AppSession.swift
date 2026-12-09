import AppKit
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

    func merged(with other: AccountRefresh) -> AccountRefresh {
        AccountRefresh(ids: ids.union(other.ids), all: all || other.all,
                       privateChanged: privateChanged || other.privateChanged, broad: broad || other.broad)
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
    /// Which sign-in surface is showing. The QR code is the default because it needs no
    /// password to cross this process.
    public private(set) var signInMethod: SignInMethod = .qr
    /// The second step a password submit asked for, or nil while the form is showing.
    public private(set) var mfaPrompt: MfaPrompt?
    /// Whether a text message was already requested for the current prompt.
    public private(set) var smsRequested = false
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
    @ObservationIgnored private var changeEpoch: UInt32?
    @ObservationIgnored private var attempt = UUID()
    @ObservationIgnored private var restored = false
    @ObservationIgnored private let clientFactory: (@Sendable () -> PaneClient)?

    public init(credentials: any SessionCredentialStore = SessionKeychain(), clientFactory: (@Sendable () -> PaneClient)? = nil) {
        self.credentials = credentials
        self.clientFactory = clientFactory
        self.lifecycle = SessionLifecycle()
        self.lastSelection = Self.loadSelection()
    }

    public func restore() {
        guard !restored else { return }
        restored = true
        let generation = resetAttempt()
        status = LocalizedString.string("session.status.restoring")
        // Keychain IPC and SQLite cache hydration are independent; run them in parallel on
        // production launches so both finish while the main window is coming up.
        let credentials = self.credentials
        let prewarmClient: Task<PaneClient, Never>? = clientFactory == nil
            ? Task.detached(priority: .userInitiated) { Self.makeClient() }
            : nil
        loginTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { Result { try credentials.load() } }.value
            guard let self, self.attempt == generation, !Task.isCancelled else {
                if let prewarmClient { let core = await prewarmClient.value; await core.shutdown(logout: false) }
                return
            }
            switch loaded {
            case .success(let token?):
                await self.connect(token: token, generation: generation, prewarmed: prewarmClient)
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
            let outcome = try await core.login(login: form.trimmedLogin, password: form.password)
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
        _ = resetAttempt(logout: true)
        model = nil
        connectionStatus = nil
        forgetSelection()
        do { try credentials.remove() }
        catch { fail(error.localizedDescription); return }
        isBusy = false
        status = LocalizedString.string("session.status.signInAgain")
    }

    @discardableResult private func resetAttempt(logout: Bool = false) -> UUID {
        lifecycle.stop()
        mediaPipeline.endAccount()
        mediaStarted = false
        sessionToken = nil
        EmojiStore.shared.clear()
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
                startMedia(core: core)
                install(core: core, generation: generation, offline: true)
                return
            }
            _ = try await core.accountUser()
            var ready = false
            while let batch = await core.nextChanges() {
                guard attempt == generation, !Task.isCancelled else { await core.shutdown(logout: false); return }
                for change in batch.changes {
                    if case .authInvalid = change { throw CoreError.AuthInvalid }
                    if case .sessionInvalid(let reason) = change { throw SessionFailure.gateway(reason) }
                }
                if core.navigationSnapshot().userId != nil { ready = true; break }
            }
            guard ready else { throw SessionFailure.unavailable }
            guard attempt == generation, !Task.isCancelled else { await core.shutdown(logout: false); return }
            do { try credentials.save(token) }
            catch { sessionWarning = Self.persistenceWarning }
            if credentials.requiresLoginAfterRestart { sessionWarning = Self.persistenceWarning }
            startMedia(core: core)
            install(core: core, generation: generation, offline: false)
        } catch {
            if attempt == generation { lifecycle.stop() }
            await core.shutdown(logout: false)
            guard attempt == generation, !Task.isCancelled else { return }
            if case CoreError.AuthInvalid = error { try? credentials.remove() }
            fail(Self.message(for: error))
        }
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
            model.handleSessionReset()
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
        var broad = reset
        var readIDs: Set<Snowflake> = []
        var allReadStates = reset
        for change in batch.changes {
            switch change {
            case .connection(let state):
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
                Task { await model.refreshDMCalls() }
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
                _ = resetAttempt()
                model.clearTyping()
                self.model = nil
                try? credentials.remove()
                fail(LocalizedString.string("session.connection.revoked"))
                return
            case .sessionInvalid:
                model.gifFavorites.reset(account: model.currentUser?.id)
                connectionStatus = LocalizedString.string("session.connection.startFailed")
            default: break
            }
        }
        if allReadStates || !readIDs.isEmpty {
            Task { await model.refreshReadStates(ids: readIDs, all: allReadStates) }
        }
        if broad || allUsers || !userIDs.isEmpty { model.scheduleFriendsRefresh() }
        if broad || allUsers || privateChanged || !userIDs.isEmpty {
            scheduleAccountRefresh(AccountRefresh(ids: userIDs, all: allUsers, privateChanged: privateChanged, broad: broad), model: model)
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
                await model.refreshAccountChanges(ids: next.ids, all: next.all, privateChanged: next.privateChanged, broad: next.broad)
            }
            if !Task.isCancelled { self?.projectionTask = nil }
        }
    }

    private static var persistenceWarning: String { LocalizedString.string("session.persistenceWarning") }

    private static let selectionKey = "PaneCordLastChannelV1"

    private static func loadSelection() -> ChannelSelection? {
        guard let stored = UserDefaults.standard.dictionary(forKey: selectionKey) as? [String: String],
              let guild = stored["guild"].flatMap({ Snowflake($0) }),
              let channel = stored["channel"].flatMap({ Snowflake($0) }),
              guild != 0, channel != 0 else { return nil }
        return ChannelSelection(guild: guild, channel: channel)
    }

    /// Records the channel the window is on. Only the two ids are stored.
    private func remember(_ selection: ChannelSelection) {
        guard selection != lastSelection else { return }
        lastSelection = selection
        UserDefaults.standard.set(["guild": String(selection.guild), "channel": String(selection.channel)],
                                  forKey: Self.selectionKey)
    }

    private func forgetSelection() {
        lastSelection = nil
        UserDefaults.standard.removeObject(forKey: Self.selectionKey)
    }

    private func fail(_ message: String) {
        error = message
        isBusy = false
        qrCode = nil
        approvalUsername = nil
        status = LocalizedString.string("session.status.failed")
    }
    private func startMedia(core: PaneClient) {
        guard !mediaStarted else { return }
        mediaStarted = true
        mediaPipeline.beginAccount()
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
        model.restoredSelection = lastSelection
        model.selectionDidChange = { [weak self] selection in self?.remember(selection) }
        self.model = model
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
        return PaneClient(config: ClientConfig(locale: Locale.current.identifier, cacheDir: cacheDir),
                          http: URLSessionHttpTransport(), ws: URLSessionWsTransport())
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
