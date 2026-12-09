import Foundation

extension AppModel {
    /// Names and artwork for board games, cached for the session. Unknown ids stay absent, so
    /// the card falls back to the id instead of inventing a title.
    @discardableResult
    public func loadGames(_ ids: [Snowflake]) async -> [Snowflake: GameInfo] {
        let missing = Array(Set(ids).filter { $0 != 0 && gameInfoByID[$0] == nil })
        if !missing.isEmpty {
            for start in stride(from: 0, to: missing.count, by: 24) {
                let chunk = Array(missing[start..<min(start + 24, missing.count)])
                guard let games = try? await service.profileGames(ids: chunk) else { continue }
                for game in games { gameInfoByID[game.id] = game }
            }
        }
        return gameInfoByID.filter { ids.contains($0.key) }
    }

    /// The account's own profile in one server.
    public func loadServerProfile(_ guild: Snowflake) async throws -> ServerProfile {
        try await service.ownServerProfile(guild: guild)
    }

    /// Writes the changed fields and returns what the service stored.
    public func saveServerProfile(_ guild: Snowflake, patch: ServerProfilePatch) async throws -> ServerProfile {
        try await service.modifyOwnServerProfile(guild: guild, patch: patch)
    }
}
