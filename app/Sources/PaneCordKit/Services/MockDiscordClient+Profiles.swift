import Foundation

extension MockDiscordClient {
    public func setGame(_ game: GameInfo) { gamesCatalog[game.id] = game }

    public func profileGames(ids: [Snowflake]) async throws -> [GameInfo] {
        gameRequests.append(ids)
        return ids.compactMap { gamesCatalog[$0] }
    }

    public func ownServerProfile(guild: Snowflake) async throws -> ServerProfile {
        serverProfiles[guild] ?? ServerProfile()
    }

    public func modifyOwnServerProfile(guild: Snowflake, patch: ServerProfilePatch) async throws -> ServerProfile {
        serverProfilePatches.append(patch)
        var profile = serverProfiles[guild] ?? ServerProfile()
        switch patch.nick {
        case .set(let nick): profile.nick = nick
        case .clear: profile.nick = ""
        case nil: break
        }
        if let bio = patch.bio { profile.bio = bio }
        if let pronouns = patch.pronouns { profile.pronouns = pronouns }
        switch patch.avatar {
        case .set(let uri): profile.avatarURL = URL(string: uri)
        case .clear: profile.avatarURL = nil
        case nil: break
        }
        switch patch.banner {
        case .set(let uri): profile.bannerURL = URL(string: uri)
        case .clear: profile.bannerURL = nil
        case nil: break
        }
        serverProfiles[guild] = profile
        return profile
    }

    public func setFriendNickname(user: Snowflake, nickname: String?) async throws {
        friendNicknames[user] = nickname
    }

    public func setCustomActivity(account: Snowflake, activity: CustomActivity?) async throws {
        if failCustomActivity { throw DiscordServiceError.unknownChannel }
        customActivities.append(activity)
    }

    public func spotifyAccessToken(connectionID: String) async throws -> String {
        spotifyTokenRequests.append(connectionID)
        return spotifyToken
    }

    public func setSpotifyActivity(account: Snowflake, track: SpotifyTrack?) async throws {
        if failCustomActivity { throw DiscordServiceError.unknownChannel }
        spotifyActivities.append(track)
    }
}
