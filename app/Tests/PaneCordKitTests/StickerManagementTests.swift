import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A mock account whose sticker calls always fail, so the error path is reachable.
private struct StickerFailingService: DiscordClientService {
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
    func guildStickers(guild: Snowflake) async throws -> [Sticker] { try await base.guildStickers(guild: guild) }
    func createGuildSticker(guild: Snowflake, name: String, description: String, tags: String, image: String) async throws -> Sticker {
        throw DiscordServiceError.sendFailed("sticker management unavailable")
    }
    func modifyGuildSticker(guild: Snowflake, sticker: Snowflake, name: String?, description: String?, tags: String?) async throws -> Sticker {
        throw DiscordServiceError.sendFailed("sticker management unavailable")
    }
    func deleteGuildSticker(guild: Snowflake, sticker: Snowflake) async throws {
        throw DiscordServiceError.sendFailed("sticker management unavailable")
    }
}

/// Counts uploads so a rejected file or field can be shown never to reach the service.
private actor CountingStickerService: DiscordClientService {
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
    func guildStickers(guild: Snowflake) async throws -> [Sticker] { try await base.guildStickers(guild: guild) }
    func createGuildSticker(guild: Snowflake, name: String, description: String, tags: String, image: String) async throws -> Sticker {
        creates += 1
        return try await base.createGuildSticker(guild: guild, name: name, description: description, tags: tags, image: image)
    }
    func modifyGuildSticker(guild: Snowflake, sticker: Snowflake, name: String?, description: String?, tags: String?) async throws -> Sticker {
        try await base.modifyGuildSticker(guild: guild, sticker: sticker, name: name, description: description, tags: tags)
    }
    func deleteGuildSticker(guild: Snowflake, sticker: Snowflake) async throws {
        try await base.deleteGuildSticker(guild: guild, sticker: sticker)
    }
}

/// Implements only the required surface, so the sticker methods fall back to the protocol defaults.
private struct BareStickerService: DiscordClientService {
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

@MainActor @Suite struct StickerManagementTests {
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

    @Test func mockRoundTripsCreateEditAndDelete() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let seeded = try await mock.guildStickers(guild: guild)
        #expect(!seeded.isEmpty)

        let created = try await mock.createGuildSticker(guild: guild, name: "blobwave",
                                                        description: "A waving blob", tags: "wave,blob",
                                                        image: "data:image/png;base64,AAAA")
        #expect(created.name == "blobwave")
        #expect(created.description == "A waving blob")
        #expect(created.tags == "wave,blob")
        #expect(created.format == .png)
        let afterCreate = try await mock.guildStickers(guild: guild)
        #expect(afterCreate.contains { $0.id == created.id })
        #expect(afterCreate.count == seeded.count + 1)

        let edited = try await mock.modifyGuildSticker(guild: guild, sticker: created.id,
                                                       name: "blobwave2", description: "Still waving", tags: "wave")
        #expect(edited.id == created.id)
        #expect(edited.name == "blobwave2")
        #expect(edited.description == "Still waving")
        #expect(edited.tags == "wave")
        let afterEdit = try await mock.guildStickers(guild: guild)
        #expect(afterEdit.first { $0.id == created.id }?.name == "blobwave2")
        #expect(afterEdit.first { $0.id == created.id }?.tags == "wave")

        try await mock.deleteGuildSticker(guild: guild, sticker: created.id)
        let afterDelete = try await mock.guildStickers(guild: guild)
        #expect(afterDelete.contains { $0.id == created.id } == false)
        #expect(afterDelete.count == seeded.count)
    }

    @Test func mockKeepsAnimatedFormats() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let gif = try await mock.createGuildSticker(guild: guild, name: "wiggle", description: "",
                                                    tags: "wiggle", image: "data:image/gif;base64,AAAA")
        #expect(gif.format == .gif)
        let apng = try await mock.createGuildSticker(guild: guild, name: "blink", description: "",
                                                     tags: "blink", image: "data:image/apng;base64,AAAA")
        #expect(apng.format == .apng)
    }

    @Test func unknownGuildAndStickerAreRejected() async {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createGuildSticker(guild: 0, name: "x", description: "", tags: "x",
                                                  image: "data:image/png;base64,AA")
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildSticker(guild: 1, sticker: 0, name: "x", description: nil, tags: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildSticker(guild: 1, sticker: 0)
        }
    }

    @Test func oversizedAndUnsupportedFilesAreRejectedBeforeAnyCall() async throws {
        let service = CountingStickerService()
        let guild = try await firstGuild(MockDiscordClient())

        let oversized = try fixture(Data(repeating: 7, count: StickerUpload.maxBytes + 1), "png")
        defer { try? FileManager.default.removeItem(at: oversized.deletingLastPathComponent()) }
        await #expect(throws: StickerUpload.Failure.tooLarge) {
            _ = try await StickerUpload.upload(oversized, guild: guild, name: "big", description: "",
                                               tags: "big", service: service)
        }

        let unsupported = try fixture(Data(repeating: 7, count: 16), "txt")
        defer { try? FileManager.default.removeItem(at: unsupported.deletingLastPathComponent()) }
        await #expect(throws: StickerUpload.Failure.unsupportedType) {
            _ = try await StickerUpload.upload(unsupported, guild: guild, name: "text", description: "",
                                               tags: "text", service: service)
        }

        #expect(await service.creates == 0, "a rejected file never reaches the service")
    }

    @Test func invalidNameAndEmptyTagsAreRejectedBeforeAnyCall() async throws {
        let service = CountingStickerService()
        let guild = try await firstGuild(MockDiscordClient())
        let url = try fixture(Data([0x89, 0x50, 0x4E, 0x47]), "png")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        await #expect(throws: StickerDraft.Failure.nameTooShort) {
            _ = try await StickerUpload.upload(url, guild: guild, name: "a", description: "",
                                               tags: "wave", service: service)
        }
        await #expect(throws: StickerDraft.Failure.nameTooLong) {
            _ = try await StickerUpload.upload(url, guild: guild, name: String(repeating: "a", count: 31),
                                               description: "", tags: "wave", service: service)
        }
        await #expect(throws: StickerDraft.Failure.tagsEmpty) {
            _ = try await StickerUpload.upload(url, guild: guild, name: "wave", description: "",
                                               tags: "   ", service: service)
        }
        await #expect(throws: StickerDraft.Failure.tagsTooLong) {
            _ = try await StickerUpload.upload(url, guild: guild, name: "wave", description: "",
                                               tags: String(repeating: "a", count: 201), service: service)
        }

        #expect(await service.creates == 0, "a rejected field never reaches the service")
    }

    @Test func acceptedFileBecomesABase64DataURI() async throws {
        let service = CountingStickerService()
        let guild = try await firstGuild(MockDiscordClient())
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        let url = try fixture(bytes, "png")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(try StickerUpload.dataURI(for: url) == "data:image/png;base64,\(bytes.base64EncodedString())")
        let created = try await StickerUpload.upload(url, guild: guild, name: "fixture", description: "A fixture",
                                                     tags: "fixture", service: service)
        #expect(created.name == "fixture")
        #expect(created.description == "A fixture")
        #expect(created.tags == "fixture")
        #expect(await service.creates == 1)
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareStickerService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.createGuildSticker(guild: 1, name: "x", description: "", tags: "x",
                                                     image: "data:image/png;base64,AA")
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyGuildSticker(guild: 1, sticker: 2, name: "x", description: nil, tags: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.deleteGuildSticker(guild: 1, sticker: 2)
        }
    }

    @Test func coreProjectionCarriesDescriptionAndTags() {
        let view = StickerView(id: 77, name: "Wave", description: "a wave", tags: "👋",
                               format: 4, url: "https://media.discordapp.net/stickers/77.gif?size=320")
        let sticker = CoreDiscordClient.sticker(view)
        #expect(sticker.id == 77)
        #expect(sticker.name == "Wave")
        #expect(sticker.description == "a wave")
        #expect(sticker.tags == "👋")
        #expect(sticker.format == .gif)
        #expect(sticker.url?.absoluteString == "https://media.discordapp.net/stickers/77.gif?size=320")

        let bare = CoreDiscordClient.sticker(
            StickerView(id: 78, name: "Plain", description: nil, tags: "", format: 1, url: nil))
        #expect(bare.description.isEmpty, "a missing description becomes an empty string, not a placeholder")
        #expect(bare.tags.isEmpty)
        #expect(bare.format == .png)
        #expect(bare.url == nil)
    }

    @Test func serviceFailureSurfacesAnError() async throws {
        let service = StickerFailingService()
        let guild = try #require(try await service.guilds().flatMap(\.allGuilds).first).id
        let before = try await service.guildStickers(guild: guild)
        #expect(!before.isEmpty)

        await #expect(throws: DiscordServiceError.sendFailed("sticker management unavailable")) {
            _ = try await service.createGuildSticker(guild: guild, name: "blobwave", description: "",
                                                     tags: "wave", image: "data:image/png;base64,AA")
        }
        await #expect(throws: DiscordServiceError.sendFailed("sticker management unavailable")) {
            _ = try await service.modifyGuildSticker(guild: guild, sticker: before[0].id, name: "renamed",
                                                     description: nil, tags: nil)
        }
        await #expect(throws: DiscordServiceError.sendFailed("sticker management unavailable")) {
            try await service.deleteGuildSticker(guild: guild, sticker: before[0].id)
        }

        let after = try await service.guildStickers(guild: guild)
        #expect(after == before, "a failed call changes nothing")
    }
}
