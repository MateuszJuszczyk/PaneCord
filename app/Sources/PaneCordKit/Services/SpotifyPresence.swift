import Foundation
import Observation
import PaneCordCore

/// One decoded Spotify track. The core owns the wire shape (see `SpotifyActivityView`);
/// this is only what playback reported.
public struct SpotifyTrack: Hashable, Sendable {
    public var trackID: String
    public var title: String
    public var artists: [String]
    public var album: String?
    public var albumImageID: String?
    public var albumID: String?
    public var artistIDs: [String]
    public var contextURI: String?
    public var startMs: Int64
    public var endMs: Int64

    public init(trackID: String, title: String, artists: [String], album: String? = nil,
                albumImageID: String? = nil, albumID: String? = nil, artistIDs: [String] = [],
                contextURI: String? = nil, startMs: Int64, endMs: Int64) {
        self.trackID = trackID; self.title = title; self.artists = artists
        self.album = album; self.albumImageID = albumImageID; self.albumID = albumID
        self.artistIDs = artistIDs; self.contextURI = contextURI
        self.startMs = startMs; self.endMs = endMs
    }

    /// The track page in Spotify's web player.
    public var trackURL: URL? {
        SpotifyTrack.isTrackID(trackID) ? URL(string: "https://open.spotify.com/track/\(trackID)") : nil
    }

    /// Spotify ids are 22 base-62 characters.
    static func isTrackID(_ value: String) -> Bool {
        value.count == 22 && value.allSatisfy { $0.isLetter || $0.isNumber }
            && value.unicodeScalars.allSatisfy { $0.isASCII }
    }

    /// Album-cover ids in `spotify:` asset keys are 40 hexadecimal characters.
    static func isImageID(_ value: String) -> Bool {
        value.count == 40 && value.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    /// Discord's text cleaning for activity fields: no controls, trimmed, at most 128.
    static func cleanText(_ value: String) -> String? {
        let scalars = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let cleaned = String(scalars.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func secondsFloor(_ ms: Int64) -> Int64 { ms >= 0 ? (ms / 1000) * 1000 : ms }
}

/// What one Spotify player request answered. The access token is never part of this.
enum SpotifyPlayerOutcome {
    /// A parsed (or deliberately rejected) playback; nil means nothing to share.
    case playing(SpotifyTrack?)
    case noContent
    case unauthorized
    case forbidden
    case rateLimited(TimeInterval)
    case failed
}

/// Reads Spotify's `GET /v1/me/player` into a track, mirroring the reference rules:
/// only ordinary public tracks being played are shared.
enum SpotifyPlaybackParser {
    private struct Playback: Decodable {
        var isPlaying: Bool
        var device: Device?
        var progressMs: Int64?
        var currentlyPlayingType: String
        var item: Item?
        var context: Context?

        enum CodingKeys: String, CodingKey {
            case isPlaying = "is_playing", device, progressMs = "progress_ms"
            case currentlyPlayingType = "currently_playing_type", item, context
        }
    }

    private struct Device: Decodable {
        var isPrivateSession: Bool
        enum CodingKeys: String, CodingKey { case isPrivateSession = "is_private_session" }
    }

    private struct Context: Decodable { var uri: String? }

    private struct Item: Decodable {
        var id: String?
        var name: String
        var durationMs: Int64
        var isLocal: Bool
        var type: String
        var artists: [Artist]
        var album: Album

        enum CodingKeys: String, CodingKey {
            case id, name, durationMs = "duration_ms", isLocal = "is_local", type, artists, album
        }
    }

    private struct Artist: Decodable { var id: String?; var name: String }

    private struct Album: Decodable {
        var id: String?
        var name: String
        var images: [Image]
    }

    private struct Image: Decodable { var url: String }

    static func parse(_ data: Data, now: Date) -> SpotifyTrack? {
        guard data.count <= 64 * 1024,
              let playback = try? JSONDecoder().decode(Playback.self, from: data),
              playback.isPlaying,
              playback.currentlyPlayingType == "track",
              playback.device?.isPrivateSession == false,
              let item = playback.item,
              let progress = playback.progressMs,
              !item.isLocal,
              item.type == "track",
              item.artists.count <= 64,
              item.album.images.count <= 8,
              item.durationMs > 0,
              item.durationMs <= 24 * 60 * 60 * 1000,
              progress >= 0,
              progress < item.durationMs,
              let trackID = item.id,
              SpotifyTrack.isTrackID(trackID),
              let title = SpotifyTrack.cleanText(item.name)
        else { return nil }
        let artists = item.artists.prefix(5).map { $0.name.replacingOccurrences(of: ";", with: "") }
            .compactMap { SpotifyTrack.cleanText($0) }
        guard SpotifyTrack.cleanText(artists.joined(separator: "; ")) != nil else { return nil }
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        let startExact = nowMs - progress
        let albumImageID = item.album.images.lazy.compactMap { image -> String? in
            guard let id = image.url.dropPrefix("https://i.scdn.co/image/"),
                  SpotifyTrack.isImageID(String(id)) else { return nil }
            return String(id)
        }.first
        let track = SpotifyTrack(
            trackID: trackID, title: title, artists: artists,
            album: SpotifyTrack.cleanText(item.album.name), albumImageID: albumImageID,
            albumID: item.album.id.flatMap { SpotifyTrack.isTrackID($0) ? $0 : nil },
            artistIDs: item.artists.prefix(5).compactMap { $0.id }.filter(SpotifyTrack.isTrackID),
            contextURI: validContextURI(playback.context?.uri),
            startMs: SpotifyTrack.secondsFloor(startExact),
            endMs: SpotifyTrack.secondsFloor(startExact + item.durationMs))
        return track.endMs > track.startMs ? track : nil
    }

    private static func validContextURI(_ uri: String?) -> String? {
        guard let uri, uri.hasPrefix("spotify:"), uri.count <= 128,
              !uri.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !uri.contains(where: \.isWhitespace) else { return nil }
        return uri
    }
}

private extension String {
    func dropPrefix(_ prefix: String) -> Substring? {
        hasPrefix(prefix) ? dropFirst(prefix.count) : nil
    }
}

/// The session of the player requests. It stays the same until the proxy changes: a session and its
/// connections stay in memory even after it was closed, so with one for each request the app
/// grew for as long as it was open.
final class SpotifySession: @unchecked Sendable {
    static let shared = SpotifySession()
    private let lock = NSLock()
    private var session: URLSession?
    private var sessionProxy: NetworkProxy?

    func current(proxy: NetworkProxy? = NetworkProxy.current) -> URLSession {
        lock.withLock {
            if let session, sessionProxy == proxy { return session }
            // Not at once: a request that already has it must still be able to start.
            if let old = session { DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) { old.finishTasksAndInvalidate() } }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.timeoutIntervalForRequest = 10
            proxy?.apply(to: configuration)
            let fresh = URLSession(configuration: configuration)
            session = fresh
            sessionProxy = proxy
            return fresh
        }
    }
}

/// The Spotify Web API reader, through a session that carries the app's proxy settings.
/// Tokens travel in the Authorization header only and are never logged.
struct SpotifyPlayerClient: Sendable {
    var makeSession: @Sendable () -> URLSession = { SpotifySession.shared.current() }

    /// Longest `Retry-After` the player will honour. Matches the `.forbidden` backoff.
    static let maxRetryAfter: TimeInterval = 300
    static let defaultRetryAfter: TimeInterval = 15
    static let maxBodyBytes = 64 * 1024

    /// Rejects a non-finite or negative server wait and caps the rest so a huge
    /// `Retry-After` cannot stall polling or trap the later `Int64` conversion.
    static func clampedRetryAfter(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite, seconds >= 0 else { return defaultRetryAfter }
        return min(maxRetryAfter, max(defaultRetryAfter, seconds))
    }

    func fetch(accessToken: String, now: Date) async -> SpotifyPlayerOutcome {
        guard let url = URL(string: "https://api.spotify.com/v1/me/player") else { return .failed }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await makeSession().bytes(for: request)
        } catch {
            return .failed
        }
        // The session stays, so an answer that is not read to its end has to be stopped here.
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else {
            return .failed
        }
        switch http.statusCode {
        case 200:
            guard http.expectedContentLength <= Int64(Self.maxBodyBytes) else { return .failed }
            var data = Data()
            do {
                for try await byte in bytes {
                    guard data.count < Self.maxBodyBytes else { return .failed }
                    data.append(byte)
                }
            } catch {
                return .failed
            }
            return .playing(SpotifyPlaybackParser.parse(data, now: now))
        case 204: return .noContent
        case 401: return .unauthorized
        case 403: return .forbidden
        case 429:
            let parsed = http.value(forHTTPHeaderField: "Retry-After")
                .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
            return .rateLimited(Self.clampedRetryAfter(parsed ?? Self.defaultRetryAfter))
        default: return .failed
        }
    }
}

/// Parses the macOS Spotify app's distributed `PlaybackStateChanged` notification, the
/// permission-free local fallback. It carries no artwork, so the album text is the only
/// asset a local track contributes.
enum LocalSpotifyNotificationParser {
    static func parse(_ userInfo: [AnyHashable: Any], now: Date) -> SpotifyTrack? {
        guard string(userInfo["Player State"]) == "Playing",
              let name = string(userInfo["Name"]).flatMap(SpotifyTrack.cleanText),
              let artist = string(userInfo["Artist"]).flatMap(SpotifyTrack.cleanText),
              let trackID = trackID(in: userInfo),
              let duration = number(userInfo["Duration"]), duration > 0 else { return nil }
        // Spotify reports these in milliseconds; tolerate seconds from other builds.
        let inMilliseconds = duration >= 10_000
        let durationMs = inMilliseconds ? duration : duration * 1000
        let positionRaw = number(userInfo["Position"]) ?? 0
        let positionMs = inMilliseconds ? positionRaw : positionRaw * 1000
        guard positionMs >= 0, positionMs < durationMs else { return nil }
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        let startExact = nowMs - Int64(positionMs.rounded())
        let track = SpotifyTrack(
            trackID: trackID, title: name, artists: [artist],
            album: string(userInfo["Album"]).flatMap(SpotifyTrack.cleanText),
            startMs: SpotifyTrack.secondsFloor(startExact),
            endMs: SpotifyTrack.secondsFloor(startExact + Int64(durationMs.rounded())))
        return track.endMs > track.startMs ? track : nil
    }

    private static func trackID(in userInfo: [AnyHashable: Any]) -> String? {
        for key in ["Track ID", "Track Id", "track_id"] {
            guard let raw = string(userInfo[key]) else { continue }
            let id = raw.hasPrefix("spotify:track:") ? String(raw.dropFirst("spotify:track:".count)) : raw
            if SpotifyTrack.isTrackID(id) { return id }
        }
        return nil
    }

    private static func string(_ value: Any?) -> String? { value as? String }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? String { return Double(value.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

/// Reports what the local Spotify app is playing until `stop` is called.
final class LocalSpotifyObserver: @unchecked Sendable {
    private var token: NSObjectProtocol?

    init(changed: @escaping @Sendable (SpotifyTrack?) -> Void) {
        token = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil, queue: .main) { notification in
                changed(LocalSpotifyNotificationParser.parse(notification.userInfo ?? [:], now: Date()))
            }
    }

    func stop() {
        if let token { DistributedNotificationCenter.default().removeObserver(token) }
        token = nil
    }
}

/// Publishes the user's Spotify playback as a Listening to Spotify presence.
///
/// The linked account is authoritative when its connection allows sharing: its token is
/// fetched through Discord, cached in memory only, and refreshed on a 401. Without a
/// linked connection the local Spotify app's playback notifications are the fallback,
/// while a connection whose sharing is off blocks both sources. Polling stops (and the
/// token is dropped) while the account is invisible or the toggle is off.
@MainActor @Observable
public final class SpotifyPresence {
    typealias LocalObserve = (@MainActor @escaping (SpotifyTrack?) -> Void) -> () -> Void

    private enum ConnectionState: Equatable {
        case unknown, linked(String), absent, blocked
    }

    private enum LinkedPlayback {
        case track(SpotifyTrack), nothing, blocked, keepLast, cleared
    }

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let minimumPublishInterval: TimeInterval
    @ObservationIgnored private let loadConnections: () async throws -> [AccountConnection]
    @ObservationIgnored private let loadAccessToken: (String) async throws -> String
    @ObservationIgnored private let fetchPlayer: (String) async -> SpotifyPlayerOutcome
    @ObservationIgnored private let observeLocal: LocalObserve
    @ObservationIgnored private let publish: (Snowflake, SpotifyTrack?) async throws -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let autostarts: Bool

    @ObservationIgnored private var account: Snowflake?
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var stopObserving: (() -> Void)?
    @ObservationIgnored private var accessToken: String?
    @ObservationIgnored private var tokenUntil: Date = .distantPast
    @ObservationIgnored private var connectionState: ConnectionState = .unknown
    @ObservationIgnored private var connectionsCheckedAt: Date?
    @ObservationIgnored private var retryUntil: Date?
    @ObservationIgnored private var linkedTrack: SpotifyTrack?
    @ObservationIgnored private var latestLocal: SpotifyTrack?
    @ObservationIgnored private var lastPublished: SpotifyTrack?
    @ObservationIgnored private var hasPublished = false
    @ObservationIgnored private var nextPublishAt: Date = .distantPast

    /// Whether Spotify sharing is on for the signed-in account. With no stored choice
    /// the default follows the connection: on for a linked Spotify account (as the
    /// official client), off while only the local Spotify app could feed it.
    public private(set) var enabled = false
    /// Whether the account currently has a linked, sharing-eligible Spotify connection.
    public private(set) var hasLinkedConnection = false
    /// Whether the user has ever chosen a value for this account (a stored choice is
    /// always kept, whatever the connection later does).
    public var hasStoredChoice: Bool {
        guard let account else { return false }
        return storedChoice(for: account) != nil
    }
    /// The track currently published, for the Activity settings pane.
    public private(set) var currentTrack: SpotifyTrack?
    public private(set) var error: String?

    init(defaults: UserDefaults?,
         minimumPublishInterval: TimeInterval = 5,
         connections: @escaping () async throws -> [AccountConnection],
         accessToken: @escaping (String) async throws -> String,
         player: @escaping (String) async -> SpotifyPlayerOutcome = { await SpotifyPlayerClient().fetch(accessToken: $0, now: Date()) },
         observeLocal: @escaping LocalObserve = { changed in
             let observer = LocalSpotifyObserver { track in
                 MainActor.assumeIsolated { changed(track) }
             }
             return { observer.stop() }
         },
         publish: @escaping (Snowflake, SpotifyTrack?) async throws -> Void,
         now: @escaping () -> Date = { Date() },
         autostarts: Bool = true) {
        self.defaults = defaults
        self.minimumPublishInterval = minimumPublishInterval
        self.loadConnections = connections
        self.loadAccessToken = accessToken
        self.fetchPlayer = player
        self.observeLocal = observeLocal
        self.publish = publish
        self.now = now
        self.autostarts = autostarts
    }

    /// Serial of the latest `configure` call. Account changes arrive as fire-and-forget
    /// tasks, so a slow earlier call must never resume over a newer teardown and
    /// resurrect the departed account's polling, observer, or token.
    @ObservationIgnored private var configureSerial = 0

    /// Called when the account or its chosen status changes. Invisible stops polling,
    /// drops the token and clears the published track.
    func configure(account: Snowflake?, visible: Bool) async {
        configureSerial += 1
        let serial = configureSerial
        if self.account != account {
            await tearDown(publishingClearFor: self.account)
            guard serial == configureSerial else { return }
            self.account = account
            enabled = account.flatMap { storedChoice(for: $0) } ?? false
        }
        guard serial == configureSerial else { return }
        self.visible = visible && account != nil
        if self.visible {
            reconcile()
            // No stored choice: the default depends on the connection, so resolve it
            // against the linked connections before deciding to poll.
            if account != nil, storedChoice(for: account!) == nil {
                await resolveLinkedDefault(serial: serial)
            }
        } else {
            await tearDown(publishingClearFor: account)
        }
    }

    /// Explicit sign-out teardown: stops the observer and loop, drops the token, and
    /// invalidates any in-flight configure/poll started for the departed account.
    func tearDownForSignOut() async {
        configureSerial += 1
        await tearDown(publishingClearFor: account)
        account = nil
        visible = false
        enabled = false
    }

    /// Applies the no-choice default: on when a linked connection exists, off while
    /// only the local Spotify app could feed the presence. Nothing is stored, so a
    /// user who later links or unlinks Spotify gets the matching default, while an
    /// explicit choice (stored by `setEnabled`) is never overridden.
    private func resolveLinkedDefault(serial: Int) async {
        guard let account, storedChoice(for: account) == nil else { return }
        let generation = self.generation
        let state = await connection(generation: generation, at: now())
        guard serial == configureSerial, generation == self.generation, self.account == account,
              storedChoice(for: account) == nil else { return }
        if case .linked = state {
            enabled = true
            reconcile()
        } else {
            enabled = false
        }
    }

    func setEnabled(_ value: Bool) async {
        guard let account else { return }
        defaults?.set(value, forKey: Self.key(account))
        enabled = value
        if value {
            reconcile()
        } else {
            await tearDown(publishingClearFor: account)
        }
    }

    /// The stored choice for one account, or nil when the user never chose. A stored
    /// value is kept verbatim: the linked/local default only fills the gap.
    private func storedChoice(for account: Snowflake) -> Bool? {
        guard let defaults, defaults.object(forKey: Self.key(account)) != nil else { return nil }
        return defaults.bool(forKey: Self.key(account))
    }

    private static func key(_ account: Snowflake) -> String { "spotifyAsStatus.\(account)" }

    private func reconcile() {
        guard enabled, visible, account != nil else { return }
        guard loopTask == nil, autostarts else { return }
        let observedGeneration = generation
        stopObserving = observeLocal { [weak self] track in
            Task { @MainActor in
                guard let self, self.generation == observedGeneration else { return }
                await self.localChanged(track)
            }
        }
        loopTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let delay = await self.pollOnce()
                guard !Task.isCancelled else { break }
                try? await Task.sleep(for: delay)
            }
        }
    }

    private func tearDown(publishingClearFor clearAccount: Snowflake?) async {
        generation += 1
        loopTask?.cancel()
        loopTask = nil
        stopObserving?()
        stopObserving = nil
        accessToken = nil
        tokenUntil = .distantPast
        connectionState = .unknown
        hasLinkedConnection = false
        connectionsCheckedAt = nil
        retryUntil = nil
        linkedTrack = nil
        latestLocal = nil
        let clearGeneration = generation
        let shouldClear = hasPublished && lastPublished != nil
        lastPublished = nil
        hasPublished = false
        currentTrack = nil
        nextPublishAt = .distantPast
        error = nil
        if shouldClear, let clearAccount {
            do { try await publish(clearAccount, nil) }
            catch {
                guard clearGeneration == self.generation else { return }
                self.error = ServiceErrorMessage.text(error)
            }
        }
    }

    /// A local playback change: keep the linked track when there is one, otherwise offer
    /// the local snapshot (unless a present-but-disabled connection blocks sharing).
    func localChanged(_ track: SpotifyTrack?) async {
        latestLocal = track
        guard enabled, visible, let account else { return }
        guard connectionsCheckedAt != nil, connectionState != .unknown, connectionState != .blocked else { return }
        let desired = linkedTrack ?? track
        await offer(desired, account: account)
    }

    /// One poll cycle; returns how long the loop should wait before the next.
    func pollOnce() async -> Duration {
        guard enabled, visible, let account else { return .seconds(15) }
        let generation = self.generation
        let current = now()
        if let retryUntil, retryUntil > current {
            return Self.clamp(retryUntil.timeIntervalSince(current))
        }
        retryUntil = nil
        let linked = await fetchLinked(generation: generation, at: current)
        guard generation == self.generation, self.account == account else { return .seconds(15) }
        let desired: SpotifyTrack?
        let delay: Duration
        switch linked {
        case .track(let track):
            linkedTrack = track
            desired = track
            delay = Self.playbackDelay(track, at: current)
        case .nothing:
            linkedTrack = nil
            desired = validLocal(at: current)
            delay = desired.map { Self.playbackDelay($0, at: current) } ?? .seconds(15)
        case .blocked:
            linkedTrack = nil
            desired = nil
            delay = .seconds(15)
        case .keepLast:
            return retryUntil.map { Self.clamp($0.timeIntervalSince(now())) } ?? .seconds(15)
        case .cleared:
            linkedTrack = nil
            desired = validLocal(at: current)
            delay = desired.map { Self.playbackDelay($0, at: current) } ?? .seconds(5)
        }
        await offer(desired, account: account)
        return delay
    }

    private func validLocal(at current: Date) -> SpotifyTrack? {
        guard let latestLocal, latestLocal.endMs > Self.milliseconds(current) else {
            latestLocal = nil
            return nil
        }
        return latestLocal
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private static func clamp(_ seconds: TimeInterval) -> Duration {
        guard seconds.isFinite else { return .seconds(15) }
        let bounded = min(30.0, max(1.0, seconds))
        return .milliseconds(Int64((bounded * 1000).rounded()))
    }

    private static func playbackDelay(_ track: SpotifyTrack, at current: Date) -> Duration {
        let remaining = track.endMs - milliseconds(current)
        return .milliseconds(max(1_000, min(15_000, remaining)))
    }

    private func fetchLinked(generation: Int, at current: Date) async -> LinkedPlayback {
        switch await connection(generation: generation, at: current) {
        case .linked(let connectionID):
            guard let token = await validToken(connectionID: connectionID, generation: generation, at: current) else {
                return .cleared
            }
            var outcome = await fetchPlayer(token)
            guard generation == self.generation else { return .cleared }
            if case .unauthorized = outcome {
                // One refresh and one retry; a second 401 clears until the next token age-out.
                accessToken = nil
                tokenUntil = .distantPast
                guard let refreshed = await validToken(connectionID: connectionID, generation: generation, at: current) else {
                    return .cleared
                }
                outcome = await fetchPlayer(refreshed)
                guard generation == self.generation else { return .cleared }
                if case .unauthorized = outcome { return .cleared }
            }
            return map(outcome, at: current)
        case .absent:
            return .nothing
        case .blocked, .unknown:
            return .blocked
        }
    }

    private func map(_ outcome: SpotifyPlayerOutcome, at current: Date) -> LinkedPlayback {
        switch outcome {
        case .playing(let track):
            return track.map(LinkedPlayback.track) ?? .nothing
        case .noContent:
            return .nothing
        case .unauthorized:
            accessToken = nil
            tokenUntil = .distantPast
            return .cleared
        case .forbidden:
            accessToken = nil
            tokenUntil = .distantPast
            retryUntil = current.addingTimeInterval(300)
            return .cleared
        case .rateLimited(let seconds):
            retryUntil = current.addingTimeInterval(SpotifyPlayerClient.clampedRetryAfter(seconds))
            return .keepLast
        case .failed:
            return .cleared
        }
    }

    private func connection(generation: Int, at current: Date) async -> ConnectionState {
        let fresh = connectionsCheckedAt.map { current.timeIntervalSince($0) < 60 } ?? false
        if connectionState != .unknown, fresh { return connectionState }
        connectionsCheckedAt = nil
        let connections: [AccountConnection]
        do {
            connections = try await loadConnections()
        } catch {
            guard generation == self.generation else { return .unknown }
            connectionState = .unknown
            accessToken = nil
            hasLinkedConnection = false
            return .unknown
        }
        guard generation == self.generation else { return connectionState }
        connectionsCheckedAt = current
        let spotify = connections.filter { $0.kind == "spotify" }
        let eligible = spotify.first { $0.showActivity == true && $0.revoked != true
            && Self.isConnectionID($0.id) }
        let next: ConnectionState
        if let eligible {
            next = .linked(eligible.id)
        } else if spotify.isEmpty {
            next = .absent
        } else {
            next = .blocked
        }
        if next != connectionState {
            if case .linked = next {
                // A new (or newly eligible) connection must not reuse another's token.
                accessToken = nil
                tokenUntil = .distantPast
                // A newly linked connection turns the no-choice default on; a stored
                // choice is never overridden.
                if let account, storedChoice(for: account) == nil, visible {
                    enabled = true
                }
            }
            connectionState = next
        }
        if case .linked = connectionState {
            hasLinkedConnection = true
        } else if connectionState != .unknown {
            hasLinkedConnection = false
        }
        return connectionState
    }

    private static func isConnectionID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 128
            && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    private func validToken(connectionID: String, generation: Int, at current: Date) async -> String? {
        if let accessToken, current < tokenUntil { return accessToken }
        accessToken = nil
        do {
            let token = try await loadAccessToken(connectionID)
            guard generation == self.generation else { return nil }
            guard !token.isEmpty else { return nil }
            accessToken = token
            tokenUntil = current.addingTimeInterval(50 * 60)
            return token
        } catch {
            return nil
        }
    }

    /// Publishes only on change, at most once per minimum interval; between polls the
    /// newest desired value wins.
    private func offer(_ desired: SpotifyTrack?, account: Snowflake) async {
        guard self.account == account, enabled, visible else { return }
        if desired == nil && lastPublished == nil { return }
        if hasPublished && desired == lastPublished { return }
        if now() < nextPublishAt { return }
        await publishNow(desired, account: account, generation: generation)
    }

    private func publishNow(_ desired: SpotifyTrack?, account: Snowflake, generation: Int) async {
        do {
            try await publish(account, desired)
            guard generation == self.generation else { return }
            lastPublished = desired
            hasPublished = true
            currentTrack = desired
            error = nil
            nextPublishAt = now().addingTimeInterval(minimumPublishInterval)
        } catch {
            guard generation == self.generation else { return }
            self.error = ServiceErrorMessage.text(error)
        }
    }
}
