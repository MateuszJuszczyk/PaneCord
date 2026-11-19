import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// The account's connected accounts: the projection, the display names and the removal path.
@MainActor @Suite struct AccountConnectionTests {
    private func view(kind: String, id: String = "abc", visibility: UInt64? = 0) -> ConnectionView {
        ConnectionView(id: id, name: "someone", kind: kind, revoked: false, verified: true,
                       friendSync: false, showActivity: true, twoWayLink: false, visibility: visibility)
    }

    @Test func theProjectionKeepsEveryField() {
        let connection = CoreDiscordClient.connection(view(kind: "github", visibility: 1))
        #expect(connection.id == "abc")
        #expect(connection.name == "someone")
        #expect(connection.kind == "github")
        #expect(connection.revoked == false)
        #expect(connection.verified == true)
        #expect(connection.friendSync == false)
        #expect(connection.showActivity == true)
        #expect(connection.twoWayLink == false)
        #expect(connection.visibility == 1)
        #expect(connection.isHidden)
    }

    @Test func aMissingVisibilityIsNotHidden() {
        #expect(!CoreDiscordClient.connection(view(kind: "github", visibility: nil)).isHidden)
        #expect(!CoreDiscordClient.connection(view(kind: "github", visibility: 0)).isHidden)
    }

    @Test func aRevokedConnectionIsFlagged() {
        var value = view(kind: "steam")
        value.revoked = true
        #expect(CoreDiscordClient.connection(value).isRevoked)
        #expect(!CoreDiscordClient.connection(view(kind: "steam")).isRevoked)
    }

    @Test func theServiceNamesAreSpelledTheWayDiscordSpellsThem() {
        let names = [
            "battlenet": "Battle.net", "bluesky": "Bluesky", "crunchyroll": "Crunchyroll",
            "domain": "Domain", "ebay": "eBay", "epicgames": "Epic Games",
            "facebook": "Facebook", "github": "GitHub", "instagram": "Instagram",
            "leagueoflegends": "League of Legends", "mastodon": "Mastodon",
            "playstation": "PlayStation", "reddit": "Reddit", "riotgames": "Riot Games",
            "steam": "Steam", "tiktok": "TikTok", "twitch": "Twitch", "twitter": "X",
            "xbox": "Xbox", "youtube": "YouTube",
        ]
        for (kind, name) in names {
            #expect(AccountConnection(id: "x", name: "n", kind: kind).serviceName == name)
        }
        // An unknown type is title-cased rather than shown raw.
        #expect(AccountConnection(id: "x", name: "n", kind: "some_service").serviceName == "Some Service")
    }

    @Test func everyServiceHasASymbol() {
        for kind in ["github", "steam", "twitch", "reddit", "twitter", "instagram", "facebook", "domain", "unknown"] {
            #expect(!AccountConnection(id: "x", name: "n", kind: kind).symbolName.isEmpty)
        }
        #expect(AccountConnection(id: "x", name: "n", kind: "unknown").symbolName == "link")
    }

    @Test func theMockSeedsTwoConnectionsAndRemovesOne() async throws {
        let service = MockDiscordClient()
        let seeded = try await service.userConnections()
        #expect(seeded.count == 2)
        #expect(seeded.map(\.kind) == ["github", "steam"])

        try await service.deleteUserConnection(kind: "github", id: "octocat")
        let remaining = try await service.userConnections()
        #expect(remaining.map(\.kind) == ["steam"])
    }

    @Test func theMockRejectsAnUnknownConnection() async throws {
        let service = MockDiscordClient()
        await #expect(throws: DiscordServiceError.self) {
            try await service.deleteUserConnection(kind: "github", id: "nobody")
        }
        await #expect(throws: DiscordServiceError.self) {
            try await service.deleteUserConnection(kind: "", id: "octocat")
        }
        #expect(try await service.userConnections().count == 2)
    }

    @Test func theModelLoadsAndRemovesAConnection() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        #expect(model.connections.isEmpty)

        await model.loadConnections()
        #expect(model.connections.count == 2)
        #expect(model.connectionError == nil)

        let github = try #require(model.connections.first { $0.kind == "github" })
        await model.removeConnection(github)
        #expect(model.connections.map(\.kind) == ["steam"])
        #expect(model.connectionError == nil)
    }

    @Test func aFailedRemovalKeepsTheRowAndReportsTheError() async throws {
        let model = AppModel(service: FailingConnectionService(), persistsAppearance: false)
        await model.loadConnections()
        #expect(model.connectionError != nil)
        #expect(model.connections.isEmpty)

        await model.removeConnection(AccountConnection(id: "abc", name: "n", kind: "github"))
        #expect(model.connectionError != nil)
        #expect(model.connections.isEmpty)
    }
}

/// A service whose connection calls always fail.
private struct FailingConnectionService: DiscordClientService {
    private let base = MockDiscordClient()

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func userConnections() async throws -> [AccountConnection] {
        throw DiscordServiceError.sendFailed("connections unavailable")
    }
    func deleteUserConnection(kind: String, id: String) async throws {
        throw DiscordServiceError.sendFailed("connections unavailable")
    }
}
