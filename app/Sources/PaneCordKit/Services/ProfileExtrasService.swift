import Foundation
import PaneCordCore

/// Profile boards, per-server profiles, friend nicknames and the user's own Rich Presence.
public protocol ProfileExtrasService: Sendable {
    /// Names and artwork for board games, at most 24 per call.
    func profileGames(ids: [Snowflake]) async throws -> [GameInfo]
    func ownServerProfile(guild: Snowflake) async throws -> ServerProfile
    func modifyOwnServerProfile(guild: Snowflake, patch: ServerProfilePatch) async throws -> ServerProfile
    func setFriendNickname(user: Snowflake, nickname: String?) async throws
    /// Shows the user's own Rich Presence, or stops with nil.
    func setCustomActivity(account: Snowflake, activity: CustomActivity?) async throws
    /// The session-only Spotify bearer for one linked Spotify connection. The token is
    /// handed to the caller for playback polling and is never persisted by the core.
    func spotifyAccessToken(connectionID: String) async throws -> String
    /// Publishes one decoded Spotify track beside the game/custom activity, or stops
    /// sharing it with nil.
    func setSpotifyActivity(account: Snowflake, track: SpotifyTrack?) async throws
}

extension ProfileExtrasService {
    public func profileGames(ids: [Snowflake]) async throws -> [GameInfo] { throw MessageSearchError.notImplemented }
    public func ownServerProfile(guild: Snowflake) async throws -> ServerProfile { throw MessageSearchError.notImplemented }
    public func modifyOwnServerProfile(guild: Snowflake, patch: ServerProfilePatch) async throws -> ServerProfile {
        throw MessageSearchError.notImplemented
    }
    public func setFriendNickname(user: Snowflake, nickname: String?) async throws { throw MessageSearchError.notImplemented }
    public func setCustomActivity(account: Snowflake, activity: CustomActivity?) async throws {
        throw MessageSearchError.notImplemented
    }
    public func spotifyAccessToken(connectionID: String) async throws -> String {
        throw MessageSearchError.notImplemented
    }
    public func setSpotifyActivity(account: Snowflake, track: SpotifyTrack?) async throws {
        throw MessageSearchError.notImplemented
    }
}

extension CoreDiscordClient {
    public func profileGames(ids: [Snowflake]) async throws -> [GameInfo] {
        try await client.profileGames(ids: ids).map {
            GameInfo(id: $0.id, name: $0.name, iconURL: $0.iconUrl.flatMap(URL.init(string:)),
                     coverURL: $0.coverUrl.flatMap(URL.init(string:)))
        }
    }

    public func ownServerProfile(guild: Snowflake) async throws -> ServerProfile {
        Self.serverProfile(try await client.ownServerProfile(guild: guild))
    }

    public func modifyOwnServerProfile(guild: Snowflake, patch: ServerProfilePatch) async throws -> ServerProfile {
        let change: (ServerProfileChange?) -> ServerProfileFieldChange? = { value in
            switch value {
            case .set(let text): .set(value: text)
            case .clear: .clear
            case nil: nil
            }
        }
        let wire = ServerProfilePatchView(nick: change(patch.nick), avatar: change(patch.avatar),
                                          banner: change(patch.banner), bio: patch.bio, pronouns: patch.pronouns)
        return Self.serverProfile(try await client.modifyOwnServerProfile(guild: guild, patch: wire))
    }

    public func setFriendNickname(user: Snowflake, nickname: String?) async throws {
        try await client.setFriendNickname(user: user, nickname: nickname)
    }

    public func setCustomActivity(account: Snowflake, activity: CustomActivity?) async throws {
        try await client.setCustomActivity(account: account, activity: activity?.wire)
    }

    public func spotifyAccessToken(connectionID: String) async throws -> String {
        try await client.spotifyAccessToken(connectionId: connectionID)
    }

    public nonisolated func setSpotifyActivity(account: Snowflake, track: SpotifyTrack?) async throws {
        try client.setSpotifyActivity(account: account, activity: track?.wire)
    }

    nonisolated static func serverProfile(_ value: ServerProfileView) -> ServerProfile {
        ServerProfile(nick: value.nick ?? "", bio: value.bio, pronouns: value.pronouns,
                      avatarURL: value.avatarUrl.flatMap(URL.init(string:)),
                      bannerURL: value.bannerUrl.flatMap(URL.init(string:)))
    }

    nonisolated static func profileBoard(_ value: ProfileBoardView) -> ProfileBoard {
        let kind: ProfileBoard.Kind = switch value.kind {
        case .favorite: .favorite
        case .rotation: .rotation
        case .played: .played
        case .wishlist: .wishlist
        }
        return ProfileBoard(kind: kind, games: value.games.map {
            ProfileBoard.Entry(gameID: $0.gameId, comment: $0.comment, tags: $0.tags)
        })
    }
}

extension SpotifyTrack {
    var wire: SpotifyActivityView {
        SpotifyActivityView(trackId: trackID, title: title, artists: artists, album: album,
                            albumImageId: albumImageID, albumId: albumID, artistIds: artistIDs,
                            contextUri: contextURI, startMs: startMs, endMs: endMs)
    }
}

extension CustomActivity {
    var wire: CustomActivityView {
        let times = timestamps
        let text: (String) -> String? = { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let millis: (Date?) -> Int64? = { $0.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } }
        return CustomActivityView(
            kind: UInt8(kind.rawValue), name: name, applicationId: UInt64(applicationID.trimmingCharacters(in: .whitespaces)),
            details: text(details), state: text(state), url: text(streamURL),
            startMs: millis(times.start), endMs: millis(times.end),
            largeImage: text(largeImage), largeText: text(largeText), smallImage: text(smallImage), smallText: text(smallText),
            buttons: buttons.filter { !$0.isEmpty }.map { CustomActivityButtonView(label: $0.label, url: $0.url) },
            partyCurrent: partyCurrent > 0 ? UInt32(clamping: partyCurrent) : nil,
            partyMax: partyMax > 0 ? UInt32(clamping: partyMax) : nil)
    }
}
