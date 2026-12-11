import Foundation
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
