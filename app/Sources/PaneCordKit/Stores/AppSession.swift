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

@MainActor @Observable
public final class AppSession {
    public private(set) var model: AppModel?
    public private(set) var qrCode: NSImage?
    public private(set) var status = "Łączenie z Discordem…"
    public private(set) var error: String?
    public private(set) var isBusy = false
    public private(set) var sessionWarning: String?
    public private(set) var connectionStatus: String?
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
        do {
            if let token = try credentials.load() {
                let generation = resetAttempt()
                status = "Przywracanie sesji…"
                loginTask = Task { [weak self] in await self?.connect(token: token, generation: generation) }
            } else { signIn() }
        } catch {
            self.error = error.localizedDescription
            status = "Sesja jest niedostępna"
        }
    }

    public func retry() {
        do {
            if let token = try credentials.load() {
                let generation = resetAttempt()
                status = "Ponowne łączenie…"
                loginTask = Task { [weak self] in await self?.connect(token: token, generation: generation) }
            } else { signIn() }
        } catch { signIn() }
    }
    public func signIn() {
        let generation = resetAttempt()
        let core = clientFactory?() ?? Self.makeClient()
        client = core
        let login = core.beginQrLogin()
        qrLogin = login
        status = "Przygotowywanie kodu QR…"
        loginTask = Task { [weak self] in
            while let event = await login.nextEvent() {
                guard let self, self.attempt == generation, !Task.isCancelled else { return }
                switch event {
                case .qrCode(let url):
                    self.qrCode = Self.qrImage(url)
                    self.status = "Zeskanuj kod w aplikacji Discord"
                    if self.qrCode == nil { self.fail("Nie udało się narysować kodu QR.") }
                case .pendingApproval(let username):
                    self.qrCode = nil
                    self.status = "Zatwierdź logowanie jako \(username)"
                case .completed(let token):
                    self.qrCode = nil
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
        status = "Zaloguj się ponownie"
    }

    @discardableResult private func resetAttempt(logout: Bool = false) -> UUID {
        lifecycle.stop()
        mediaPipeline.endAccount()
        mediaStarted = false
        sessionToken = nil
        EmojiStore.shared.clear()
        MediaViewer.shared.dismiss()
        model?.voice.stop()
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
        qrLogin?.cancel()
        qrLogin = nil
        if let client {
            client.cancelRequests()
            Task { await client.shutdown(logout: logout) }
        }
        client = nil
        qrCode = nil
        error = nil
        sessionWarning = nil
        isBusy = true
        return attempt
    }

    private func connect(token: String, generation: UUID) async {
        guard attempt == generation, !Task.isCancelled else { return }
        status = "Wczytywanie konta…"
        let core = clientFactory?() ?? Self.makeClient()
        client = core
        // Shutdown also wakes a blocked nextChanges call; no detached long-poll is left behind.
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(40)) }
            catch { return }
            await core.shutdown(logout: false)
        }
        defer { timeout.cancel() }
        do {
            try core.start(token: token)
            sessionToken = token
            lifecycle.start { [weak core] event in core?.systemEvent(event: event) }
            // A validated cache can render the account before the gateway reaches READY.
            if core.hasCachedStartup(), core.accountProjection().user != nil {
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
                switch state {
                case .connected: connectionStatus = nil
                case .connecting, .resuming, .reconnecting: connectionStatus = "Ponowne łączenie z Discordem…"
                case .disconnected: connectionStatus = "Połączenie z Discordem zostało zamknięte."
                }
            case .accountInvalidated, .guildListInvalidated:
                broad = true
            case .usersChanged(let ids, let all):
                userIDs.formUnion(ids); allUsers = allUsers || all
            case .readStatesChanged(let ids, let all):
                readIDs.formUnion(ids); allReadStates = allReadStates || all
            case .privateChannelsChanged:
                privateChanged = true
            case .channelsChanged(let guild):
                Task { await model.refreshProjectedChannels(guild: guild) }
            case .membersChanged(let guild, let complete):
                Task { await model.handleMembersChanged(guild: guild, complete: complete) }
            case .typingState(let channel, let generation, let updates):
                guard client?.channelTypingGeneration(channel: channel) == generation else { continue }
                model.receiveTypingChanges(channel: channel, started: updates.filter(\.active).map(\.user), stopped: updates.filter { !$0.active }.map(\.user))
            case .notification(let event):
                model.handleNotification(IncomingNotification(
                    channel: event.channel, message: event.message, guild: event.guild,
                    authorID: event.author, authorName: event.authorName, content: event.content,
                    mentionsMe: event.mentionsMe, isDM: event.isDm))
            case .messages(let channel, let ops):
                guard channel == model.selectedChannelID else { continue }
                model.selectedTimeline?.apply(ops.compactMap { op in
                    switch op {
                    case .upsert(let message):
                        let projected = CoreDiscordClient.message(message)
                        return .upsert(projected)
                    case .remove(let id): return .remove(id)
                    default: return nil
                    }
                })
            case .authInvalid:
                _ = resetAttempt()
                model.clearTyping()
                self.model = nil
                try? credentials.remove()
                fail("Discord cofnął autoryzację sesji. Zaloguj się ponownie.")
                return
            case .sessionInvalid:
                connectionStatus = "Połączenie nie mogło zostać uruchomione. Spróbuj ponownie połączyć konto."
            default: break
            }
        }
        if allReadStates || !readIDs.isEmpty {
            Task { await model.refreshReadStates(ids: readIDs, all: allReadStates) }
        }
        if broad || allUsers || !userIDs.isEmpty { model.scheduleFriendsRefresh() }
        if broad || allUsers || privateChanged || !userIDs.isEmpty {
            let previous = projectionTask
            projectionTask = Task {
                await previous?.value
                guard !Task.isCancelled else { return }
                await model.refreshAccountChanges(ids: userIDs, all: allUsers, privateChanged: privateChanged, broad: broad)
            }
        }
    }

    private static let persistenceWarning = "Sesja działa, ale nie udało się potwierdzić bezpiecznego zapisu w pęku kluczy. Po ponownym uruchomieniu może być wymagane logowanie."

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
        status = "Nie udało się zalogować"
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
        model.isMemberListVisible = false
        model.restoredSelection = lastSelection
        model.selectionDidChange = { [weak self] selection in self?.remember(selection) }
        self.model = model
        isBusy = false
        qrCode = nil
        connectionStatus = offline ? "Offline — pokazuję zapisane dane" : nil
        changesTask = Task { [weak self] in
            while let batch = await core.nextChanges() {
                guard let self, self.attempt == generation, !Task.isCancelled else { return }
                self.consume(batch, model: model)
            }
        }
    }
    private static func makeClient() -> PaneClient {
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
        if case CoreError.RateLimited(let milliseconds, _) = error { return "Discord ograniczył żądania. Spróbuj ponownie za \(max(1, milliseconds / 1000)) s." }
        if case SessionFailure.gateway = error { return "Nie udało się odczytać danych sesji Discorda. Spróbuj ponownie." }
        if case CoreError.AuthInvalid = error { return "Discord odrzucił zapisaną sesję. Zeskanuj nowy kod QR." }
        return "Nie udało się wczytać konta. Sprawdź połączenie i spróbuj ponownie."
    }
}
private enum SessionFailure: Error { case unavailable, gateway(String) }
