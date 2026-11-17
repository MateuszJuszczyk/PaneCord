import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose emoji calls always fail, so the error path is reachable.
private struct EmojiFailingService: DiscordClientService {
    private let base = MockDiscordClient()

    init() {}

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
    func guildEmojis(guild: Snowflake) async throws -> [CustomEmoji] { try await base.guildEmojis(guild: guild) }
    func createGuildEmoji(guild: Snowflake, name: String, image: String, roles: [Snowflake]?) async throws -> CustomEmoji {
        throw DiscordServiceError.sendFailed("emoji management unavailable")
    }
    func modifyGuildEmoji(guild: Snowflake, emoji: Snowflake, name: String?, roles: [Snowflake]?) async throws -> CustomEmoji {
        throw DiscordServiceError.sendFailed("emoji management unavailable")
    }
    func deleteGuildEmoji(guild: Snowflake, emoji: Snowflake) async throws {
        throw DiscordServiceError.sendFailed("emoji management unavailable")
    }
}

/// Counts uploads so a rejected file can be shown never to reach the service.
private actor CountingService: DiscordClientService {
    private let base = MockDiscordClient()
    private(set) var creates = 0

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
    func guildEmojis(guild: Snowflake) async throws -> [CustomEmoji] { try await base.guildEmojis(guild: guild) }
    func createGuildEmoji(guild: Snowflake, name: String, image: String, roles: [Snowflake]?) async throws -> CustomEmoji {
        creates += 1
        return try await base.createGuildEmoji(guild: guild, name: name, image: image, roles: roles)
    }
    func modifyGuildEmoji(guild: Snowflake, emoji: Snowflake, name: String?, roles: [Snowflake]?) async throws -> CustomEmoji {
        try await base.modifyGuildEmoji(guild: guild, emoji: emoji, name: name, roles: roles)
    }
    func deleteGuildEmoji(guild: Snowflake, emoji: Snowflake) async throws {
        try await base.deleteGuildEmoji(guild: guild, emoji: emoji)
    }
}

/// Implements only the required surface, so the emoji methods fall back to the protocol defaults.
private struct BareService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}

@MainActor @Suite struct EmojiManagementTests {
    private func firstGuild(_ mock: MockDiscordClient) async throws -> Snowflake {
        try #require(try await mock.guilds().flatMap(\.allGuilds).first).id
    }

    /// Writes `bytes` to a temporary file with `pathExtension` and returns its URL.
    private func fixture(_ bytes: Data, _ pathExtension: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("fixture").appendingPathExtension(pathExtension)
        try bytes.write(to: url)
        return url
    }

    @Test func mockRoundTripsCreateRenameAndDelete() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let seeded = try await mock.guildEmojis(guild: guild)
        #expect(!seeded.isEmpty)

        let created = try await mock.createGuildEmoji(guild: guild, name: "blobwave",
                                                      image: "data:image/png;base64,AAAA", roles: nil)
        #expect(created.name == "blobwave")
        #expect(created.available)
        #expect(created.animated == false)
        let afterCreate = try await mock.guildEmojis(guild: guild)
        #expect(afterCreate.contains { $0.id == created.id })
        #expect(afterCreate.count == seeded.count + 1)

        let renamed = try await mock.modifyGuildEmoji(guild: guild, emoji: created.id, name: "blobwave2", roles: nil)
        #expect(renamed.name == "blobwave2")
        #expect(renamed.id == created.id)
        let afterRename = try await mock.guildEmojis(guild: guild)
        #expect(afterRename.first { $0.id == created.id }?.name == "blobwave2")

        try await mock.deleteGuildEmoji(guild: guild, emoji: created.id)
        let afterDelete = try await mock.guildEmojis(guild: guild)
        #expect(afterDelete.contains { $0.id == created.id } == false)
        #expect(afterDelete.count == seeded.count)
    }

    @Test func unknownGuildAndEmojiAreRejected() async {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createGuildEmoji(guild: 0, name: "x", image: "data:image/png;base64,AA", roles: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildEmoji(guild: 1, emoji: 0, name: "x", roles: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildEmoji(guild: 1, emoji: 0)
        }
    }

    @Test func oversizedAndUnsupportedFilesAreRejectedBeforeAnyCall() async throws {
        let service = CountingService()
        let guild = try await firstGuild(MockDiscordClient())

        let oversized = try fixture(Data(repeating: 7, count: EmojiUpload.maxBytes + 1), "png")
        defer { try? FileManager.default.removeItem(at: oversized.deletingLastPathComponent()) }
        await #expect(throws: EmojiUpload.Failure.tooLarge) {
            _ = try await EmojiUpload.upload(oversized, guild: guild, name: "big", service: service)
        }

        let unsupported = try fixture(Data(repeating: 7, count: 16), "txt")
        defer { try? FileManager.default.removeItem(at: unsupported.deletingLastPathComponent()) }
        await #expect(throws: EmojiUpload.Failure.unsupportedType) {
            _ = try await EmojiUpload.upload(unsupported, guild: guild, name: "text", service: service)
        }

        #expect(await service.creates == 0, "a rejected file never reaches the service")
    }

    @Test func acceptedFileBecomesABase64DataURI() async throws {
        let service = CountingService()
        let guild = try await firstGuild(MockDiscordClient())
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        let url = try fixture(bytes, "png")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(try EmojiUpload.dataURI(for: url) == "data:image/png;base64,\(bytes.base64EncodedString())")
        let created = try await EmojiUpload.upload(url, guild: guild, name: "fixture", service: service)
        #expect(created.name == "fixture")
        #expect(await service.creates == 1)
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.createGuildEmoji(guild: 1, name: "x", image: "data:image/png;base64,AA", roles: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyGuildEmoji(guild: 1, emoji: 2, name: "x", roles: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.deleteGuildEmoji(guild: 1, emoji: 2)
        }
    }

    @Test func serviceFailureSurfacesAnError() async throws {
        let service = EmojiFailingService()
        let guild = try #require(try await service.guilds().flatMap(\.allGuilds).first).id
        let before = try await service.guildEmojis(guild: guild)
        #expect(!before.isEmpty)

        await #expect(throws: DiscordServiceError.sendFailed("emoji management unavailable")) {
            _ = try await service.createGuildEmoji(guild: guild, name: "blobwave", image: "data:image/png;base64,AA", roles: nil)
        }
        await #expect(throws: DiscordServiceError.sendFailed("emoji management unavailable")) {
            _ = try await service.modifyGuildEmoji(guild: guild, emoji: before[0].id, name: "renamed", roles: nil)
        }
        await #expect(throws: DiscordServiceError.sendFailed("emoji management unavailable")) {
            try await service.deleteGuildEmoji(guild: guild, emoji: before[0].id)
        }

        let after = try await service.guildEmojis(guild: guild)
        #expect(after == before, "a failed call changes nothing")
    }
}
