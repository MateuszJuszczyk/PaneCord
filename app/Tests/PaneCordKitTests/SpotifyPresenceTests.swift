import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

@MainActor
struct SpotifyPresenceTests {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private let trackID = "0123456789abcdefghijkl"

    private final class Box: @unchecked Sendable {
        var now: Date
        var published: [SpotifyTrack?] = []
        var tokenRequests: [String] = []
        var playerTokens: [String] = []
        var outcomes: [SpotifyPlayerOutcome] = []
        var connectionRows: [AccountConnection] = []
        var connectionCalls = 0
        var observeStarts = 0
        var observeStops = 0
        init(now: Date) { self.now = now }
    }

    private func track(startOffset: Int64 = 0) -> SpotifyTrack {
        SpotifyTrack(trackID: trackID, title: "Song", artists: ["Artist"],
                     album: "Album", albumImageID: "ab67616d0000b2730123456789abcdef01234567",
                     albumID: trackID, artistIDs: [trackID],
                     contextURI: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M",
                     startMs: 1_800_000_000_000 + startOffset, endMs: 1_800_000_150_000 + startOffset)
    }

    private func linkedConnection(showActivity: Bool = true, revoked: Bool = false) -> AccountConnection {
        AccountConnection(id: "spotify123", name: "me", kind: "spotify",
                          revoked: revoked, showActivity: showActivity)
    }

    private func makePresence(_ box: Box, minimumPublishInterval: TimeInterval = 0) -> SpotifyPresence {
        SpotifyPresence(defaults: nil, minimumPublishInterval: minimumPublishInterval,
            connections: {
                box.connectionCalls += 1
                return box.connectionRows
            },
            accessToken: { connectionID in
                box.tokenRequests.append(connectionID)
                return "token-\(box.tokenRequests.count)"
            },
            player: { token in
                box.playerTokens.append(token)
                let index = min(box.playerTokens.count - 1, box.outcomes.count - 1)
                return box.outcomes.indices.contains(index) ? box.outcomes[index] : .failed
            },
            observeLocal: { _ in {} },
            publish: { _, track in box.published.append(track) },
            now: { box.now },
            autostarts: false)
    }

    // MARK: - Spotify Web API parsing

    private func playbackJSON() throws -> [String: Any] {
        let json = """
        {"is_playing":true,"device":{"is_private_session":false},"progress_ms":30000,
         "currently_playing_type":"track","context":{"uri":"spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"},
         "item":{"id":"\(trackID)","type":"track","is_local":false,"name":"Song","duration_ms":180000,
          "artists":[{"id":"\(trackID)","name":"Artist"},{"name":"Second; One"}],
          "album":{"id":"\(trackID)","name":"Album","images":[{"url":"https://i.scdn.co/image/ab67616d0000b2730123456789abcdef01234567"}]}}}
        """
        return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func encode(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value)
    }

    @Test func playingTrackParsesWithArtworkMetadataAndTimestamps() throws {
        let track = try #require(SpotifyPlaybackParser.parse(encode(playbackJSON()), now: epoch))
        #expect(track.trackID == trackID)
        #expect(track.title == "Song")
        #expect(track.artists == ["Artist", "Second One"])
        #expect(track.album == "Album")
        #expect(track.albumImageID == "ab67616d0000b2730123456789abcdef01234567")
        #expect(track.albumID == trackID)
        #expect(track.artistIDs == [trackID])
        #expect(track.contextURI == "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        #expect(track.startMs == 1_800_000_000_000 - 30_000)
        #expect(track.endMs == 1_800_000_000_000 + 150_000)
    }

    @Test func unshareablePlaybackParsesToNothing() throws {
        let cases: [((inout [String: Any]) -> Void)] = [
            { $0["is_playing"] = false },
            { $0["device"] = ["is_private_session": true] },
            { $0["device"] = NSNull() },
            { $0["currently_playing_type"] = "episode" },
            { $0["progress_ms"] = 180_000 },
            { $0["progress_ms"] = NSNull() },
        ]
        for mutate in cases {
            var json = try playbackJSON()
            mutate(&json)
            #expect(SpotifyPlaybackParser.parse(try encode(json), now: epoch) == nil)
        }
        let itemCases: [((inout [String: Any]) -> Void)] = [
            { $0["is_local"] = true },
            { $0["type"] = "episode" },
            { $0["id"] = "../invalid" },
            { $0["artists"] = [Any]() },
            { $0["name"] = "  " },
        ]
        for mutate in itemCases {
            var json = try playbackJSON()
            var item = try #require(json["item"] as? [String: Any])
            mutate(&item)
            json["item"] = item
            #expect(SpotifyPlaybackParser.parse(try encode(json), now: epoch) == nil)
        }
    }

    @Test func trackWithoutUsableArtworkStillParses() throws {
        var json = try playbackJSON()
        var item = try #require(json["item"] as? [String: Any])
        var album = try #require(item["album"] as? [String: Any])
        album["images"] = [["url": "https://example.com/cover.jpg"]]
        item["album"] = album
        json["item"] = item
        let track = try #require(SpotifyPlaybackParser.parse(try encode(json), now: epoch))
        #expect(track.albumImageID == nil)
        #expect(track.album == "Album")
    }

    // MARK: - Local notification parsing

    private func notificationInfo(duration: Any = 180_000, position: Any = 30_000) -> [AnyHashable: Any] {
        [
            "Player State": "Playing", "Name": "Song", "Artist": "Artist", "Album": "Album",
            "Track ID": "spotify:track:\(trackID)", "Duration": duration, "Position": position,
        ]
    }

    @Test func localNotificationParsesMillisecondsAndSeconds() throws {
        let millisecond = try #require(LocalSpotifyNotificationParser.parse(notificationInfo(), now: epoch))
        let second = LocalSpotifyNotificationParser.parse(
            notificationInfo(duration: 180, position: 30), now: epoch)
        #expect(millisecond.trackID == trackID)
        #expect(millisecond.startMs == 1_800_000_000_000 - 30_000)
        #expect(millisecond.endMs == 1_800_000_000_000 + 150_000)
        #expect(second == millisecond)
        #expect(millisecond.albumImageID == nil)
    }

    @Test func localNotificationRejectsPausedOrIncompletePlayback() {
        var paused = notificationInfo()
        paused["Player State"] = "Paused"
        #expect(LocalSpotifyNotificationParser.parse(paused, now: epoch) == nil)
        var noID = notificationInfo()
        noID["Track ID"] = "not-a-track"
        #expect(LocalSpotifyNotificationParser.parse(noID, now: epoch) == nil)
        #expect(LocalSpotifyNotificationParser.parse(
            notificationInfo(position: 180_000), now: epoch) == nil)
    }

    // MARK: - Polling

    @Test func linkedTrackPublishesOnceAndPauseClearsIt() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        box.outcomes = [.playing(track()), .playing(track()), .playing(nil)]
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)

        _ = await presence.pollOnce()
        #expect(box.published == [track()])
        #expect(box.tokenRequests == ["spotify123"])

        _ = await presence.pollOnce()
        #expect(box.published == [track()])
        #expect(box.tokenRequests == ["spotify123"])

        _ = await presence.pollOnce()
        #expect(box.published == [track(), nil])
        #expect(presence.currentTrack == nil)
    }

    @Test func unauthorizedRefreshesTheTokenOnce() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        box.outcomes = [.unauthorized, .playing(track())]
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)

        _ = await presence.pollOnce()
        #expect(box.tokenRequests == ["spotify123", "spotify123"])
        #expect(box.playerTokens == ["token-1", "token-2"])
        #expect(box.published == [track()])
    }

    @Test func rateLimitBacksOffWithoutClearingOrPolling() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        box.outcomes = [.playing(track()), .rateLimited(60), .playing(nil)]
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)

        _ = await presence.pollOnce()
        _ = await presence.pollOnce()
        #expect(box.published == [track()])
        #expect(box.playerTokens.count == 2)

        _ = await presence.pollOnce()
        #expect(box.playerTokens.count == 2)

        box.now = epoch.addingTimeInterval(61)
        _ = await presence.pollOnce()
        #expect(box.playerTokens.count == 3)
        #expect(box.published == [track(), nil])
    }

    @Test func toggleOffAndInvisibleClearAndStopPolling() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        box.outcomes = [.playing(track())]
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)
        _ = await presence.pollOnce()
        #expect(box.published == [track()])

        await presence.setEnabled(false)
        #expect(box.published == [track(), nil])
        let calls = box.playerTokens.count
        _ = await presence.pollOnce()
        #expect(box.playerTokens.count == calls)

        await presence.setEnabled(true)
        _ = await presence.pollOnce()
        #expect(box.published == [track(), nil, track()])

        await presence.configure(account: 7, visible: false)
        #expect(box.published.last == .some(nil))
        let tokens = box.tokenRequests.count
        await presence.configure(account: 7, visible: true)
        _ = await presence.pollOnce()
        #expect(box.tokenRequests.count == tokens + 1)
    }

    @Test func disabledConnectionBlocksLinkedAndLocalSharing() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection(showActivity: false)]
        box.outcomes = [.playing(track())]
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)

        _ = await presence.pollOnce()
        await presence.localChanged(track())
        #expect(box.tokenRequests.isEmpty)
        #expect(box.playerTokens.isEmpty)
        #expect(box.published.isEmpty)
    }

    @Test func revokedConnectionBlocksSharingToo() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection(revoked: true)]
        box.outcomes = [.playing(track())]
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)

        _ = await presence.pollOnce()
        #expect(box.published.isEmpty)
        #expect(box.playerTokens.isEmpty)
    }

    @Test func localPlaybackIsTheFallbackWithoutAConnection() async {
        let box = Box(now: epoch)
        box.connectionRows = []
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)
        // Local-only sharing defaults off; the fallback applies once the user enables it.
        await presence.setEnabled(true)

        await presence.localChanged(track())
        #expect(box.published == [track()])

        _ = await presence.pollOnce()
        #expect(box.published == [track()])
        #expect(box.playerTokens.isEmpty)
    }

    @Test func rapidChangesCoalesceBehindThePublishInterval() async {
        let box = Box(now: epoch)
        box.connectionRows = []
        let presence = makePresence(box, minimumPublishInterval: 5)
        await presence.configure(account: 7, visible: true)
        await presence.setEnabled(true)

        await presence.localChanged(track())
        await presence.localChanged(track(startOffset: 60_000))
        #expect(box.published == [track()])

        box.now = epoch.addingTimeInterval(6)
        await presence.localChanged(track(startOffset: 60_000))
        #expect(box.published == [track(), track(startOffset: 60_000)])
    }

    // MARK: - Defaults by connection

    @Test func localOnlySharingDefaultsOffUntilEnabled() async {
        let box = Box(now: epoch)
        box.connectionRows = []
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)
        #expect(!presence.enabled)
        #expect(!presence.hasStoredChoice)

        await presence.localChanged(track())
        #expect(box.published.isEmpty)

        await presence.setEnabled(true)
        await presence.localChanged(track())
        #expect(box.published == [track()])
    }

    @Test func linkedSharingDefaultsOnWithoutAStoredChoice() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        box.outcomes = [.playing(track())]
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)
        #expect(presence.enabled)
        #expect(presence.hasLinkedConnection)

        _ = await presence.pollOnce()
        #expect(box.published == [track()])
    }

    @Test func anAccountSwitchDuringARequestStopsTheOldAccountsLoop() async {
        let suite = "spotify-switch-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: "spotifyAsStatus.7")
        defer { defaults.removePersistentDomain(forName: suite) }

        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        box.outcomes = [.playing(track())]
        let gate = SpotifyGate()
        let presence = SpotifyPresence(defaults: defaults, minimumPublishInterval: 0,
            connections: {
                await gate.wait()
                return box.connectionRows
            },
            accessToken: { _ in "token" },
            player: { token in
                box.playerTokens.append(token)
                return .playing(track())
            },
            observeLocal: { _ in
                box.observeStarts += 1
                return { box.observeStops += 1 }
            },
            publish: { _, track in box.published.append(track) },
            now: { box.now })

        let switching = Task { await presence.configure(account: 7, visible: true) }
        await gate.waitForEntry()
        await presence.localChanged(track())
        #expect(box.published.compactMap { $0 }.isEmpty)
        #expect(box.observeStarts == 1, "the local observer started with the loop")

        // Switch away (sign-out) while the connection fetch is still in flight.
        await presence.configure(account: nil, visible: false)
        await gate.release()
        await switching.value

        #expect(box.observeStops == 1, "sign-out stops the local observer")
        #expect(box.published.isEmpty)
        #expect(presence.currentTrack == nil)
        #expect(!presence.enabled)
        _ = await presence.pollOnce()
        #expect(box.playerTokens.isEmpty, "the departed account is never polled again")
        await presence.tearDownForSignOut()
    }

    @Test func storedChoiceIsKeptWhenLinked() async {
        let suite = "spotify-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "spotifyAsStatus.7")
        defer { defaults.removePersistentDomain(forName: suite) }
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        box.outcomes = [.playing(track())]
        let presence = SpotifyPresence(defaults: defaults, minimumPublishInterval: 0,
            connections: { box.connectionRows },
            accessToken: { _ in "token" },
            player: { _ in .playing(track()) },
            observeLocal: { _ in {} },
            publish: { _, track in box.published.append(track) },
            now: { box.now },
            autostarts: false)
        await presence.configure(account: 7, visible: true)
        #expect(!presence.enabled)
        _ = await presence.pollOnce()
        #expect(box.published.isEmpty)
    }

    @Test func latePublishFailureDoesNotOverwriteTheNextAccount() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        box.outcomes = [.playing(track())]
        let gate = SpotifyGate()
        var attempts = 0
        let presence = SpotifyPresence(defaults: nil, minimumPublishInterval: 0,
            connections: { box.connectionRows },
            accessToken: { _ in "token" },
            player: { _ in .playing(track()) },
            observeLocal: { _ in {} },
            publish: { _, track in
                attempts += 1
                if attempts == 1 {
                    await gate.wait()
                    throw URLError(.notConnectedToInternet)
                }
                box.published.append(track)
            },
            now: { box.now },
            autostarts: false)
        await presence.configure(account: 7, visible: true)
        let publishing = Task { await presence.pollOnce() }
        await gate.waitForEntry()
        await presence.configure(account: 8, visible: true)
        await gate.release()
        _ = await publishing.value
        #expect(presence.error == nil, "a departed account's publish failure must not become the next account's error")

        _ = await presence.pollOnce()
        #expect(box.published == [track()])
        #expect(presence.error == nil)
    }

    @Test func tearDownClearsAPriorAccountsError() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        let presence = SpotifyPresence(defaults: nil, minimumPublishInterval: 0,
            connections: { box.connectionRows },
            accessToken: { _ in "token" },
            player: { _ in .playing(track()) },
            observeLocal: { _ in {} },
            publish: { _, _ in throw URLError(.notConnectedToInternet) },
            now: { box.now },
            autostarts: false)
        await presence.configure(account: 7, visible: true)
        _ = await presence.pollOnce()
        #expect(presence.error != nil)
        await presence.tearDownForSignOut()
        #expect(presence.error == nil)
    }

    @Test func nonFiniteAndHugeRateLimitsDoNotTrapOrStall() async {
        let box = Box(now: epoch)
        box.connectionRows = [linkedConnection()]
        box.outcomes = [.playing(track()), .rateLimited(.infinity), .playing(nil)]
        let presence = makePresence(box)
        await presence.configure(account: 7, visible: true)

        _ = await presence.pollOnce()
        _ = await presence.pollOnce()
        #expect(box.playerTokens.count == 2)
        box.now = epoch.addingTimeInterval(16)
        _ = await presence.pollOnce()
        #expect(box.playerTokens.count == 3)
        #expect(box.published == [track(), nil])

        box.now = epoch
        box.outcomes = [.playing(track()), .rateLimited(86_400), .playing(nil)]
        box.playerTokens = []
        box.published = []
        let huge = makePresence(box)
        await huge.configure(account: 7, visible: true)
        _ = await huge.pollOnce()
        _ = await huge.pollOnce()
        box.now = epoch.addingTimeInterval(301)
        _ = await huge.pollOnce()
        #expect(box.playerTokens.count == 3)
    }
}

/// Serves `https://api.spotify.com/v1/me/player` without touching the network.
private final class SpotifyPlayerProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (SpotifyPlayerProtocol) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "api.spotify.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.handler?(self) }
    override func stopLoading() {}
    func respond(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct SpotifyPlayerClientTests {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private let trackID = "0123456789abcdefghijkl"

    private func playbackJSON() -> Data {
        let json = """
        {"is_playing":true,"device":{"is_private_session":false},"progress_ms":30000,
         "currently_playing_type":"track","context":{"uri":"spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"},
         "item":{"id":"\(trackID)","type":"track","is_local":false,"name":"Song","duration_ms":180000,
          "artists":[{"id":"\(trackID)","name":"Artist"}],
          "album":{"id":"\(trackID)","name":"Album","images":[{"url":"https://i.scdn.co/image/ab67616d0000b2730123456789abcdef01234567"}]}}}
        """
        return Data(json.utf8)
    }

    private func client() -> SpotifyPlayerClient {
        SpotifyPlayerClient(makeSession: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [SpotifyPlayerProtocol.self]
            return URLSession(configuration: configuration)
        })
    }

    /// A session is never freed, even once it was closed. One was made for every request.
    @Test func requestsShareASessionUntilTheProxyChanges() {
        let sessions = SpotifySession()
        let direct = sessions.current(proxy: nil)
        #expect(sessions.current(proxy: nil) === direct)
        let proxy = NetworkProxy(kind: .http, host: "127.0.0.1", port: 8080)
        let routed = sessions.current(proxy: proxy)
        #expect(routed !== direct)
        #expect(sessions.current(proxy: proxy) === routed)
    }

    @Test func fetchHandlesSuccessFailureAndRateLimit() async {
        let body = playbackJSON()
        SpotifyPlayerProtocol.handler = { $0.respond(status: 200, body: body) }
        if case .playing(let track) = await client().fetch(accessToken: "token", now: epoch) {
            #expect(track?.trackID == trackID)
        } else {
            Issue.record("expected a parsed track")
        }

        SpotifyPlayerProtocol.handler = { $0.respond(status: 500) }
        if case .failed = await client().fetch(accessToken: "token", now: epoch) {} else {
            Issue.record("expected a failed outcome")
        }

        SpotifyPlayerProtocol.handler = { $0.respond(status: 429, headers: ["Retry-After": "60"]) }
        if case .rateLimited(let seconds) = await client().fetch(accessToken: "token", now: epoch) {
            #expect(seconds == 60)
        } else {
            Issue.record("expected a rate-limited outcome")
        }
    }

    @Test func oversizedPlayerBodiesAreRejected() async {
        SpotifyPlayerProtocol.handler = { proto in
            proto.respond(status: 200, headers: ["Content-Length": "70000"],
                          body: Data(repeating: 7, count: 70_000))
        }
        if case .failed = await client().fetch(accessToken: "token", now: epoch) {} else {
            Issue.record("oversized Content-Length accepted")
        }

        SpotifyPlayerProtocol.handler = { proto in
            proto.respond(status: 200, body: Data(repeating: 7, count: 70_000))
        }
        if case .failed = await client().fetch(accessToken: "token", now: epoch) {} else {
            Issue.record("oversized streamed body accepted")
        }
    }

    @Test func retryAfterIsClampedAndNonFiniteValuesFallBack() async {
        for (header, expected) in [("inf", 15.0), ("1e20", 300.0), ("86400", 300.0), ("60", 60.0)] {
            SpotifyPlayerProtocol.handler = { $0.respond(status: 429, headers: ["Retry-After": header]) }
            if case .rateLimited(let seconds) = await client().fetch(accessToken: "token", now: epoch) {
                #expect(seconds == expected)
            } else {
                Issue.record("Retry-After \(header) was not treated as a rate limit")
            }
        }
        #expect(SpotifyPlayerClient.clampedRetryAfter(.infinity) == 15)
        #expect(SpotifyPlayerClient.clampedRetryAfter(.nan) == 15)
        #expect(SpotifyPlayerClient.clampedRetryAfter(-4) == 15)
    }
}

/// Holds a fetch until the test releases it, so an account switch can land mid-request.
private actor SpotifyGate {
    private var held = true
    private var waiter: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?

    func wait() async {
        if held { await withCheckedContinuation { waiter = $0; entered?.resume(); entered = nil } }
    }
    func waitForEntry() async {
        if waiter != nil { return }
        await withCheckedContinuation { entered = $0 }
    }
    func release() { held = false; waiter?.resume(); waiter = nil }
}
