import Foundation
import Testing
@testable import PaneCordKit

/// Implements only the required surface, so `stickerPacks` falls back to the protocol
/// default and the picker still renders without packs.
private struct BareStickerPackService: DiscordClientService {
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

/// A service whose pack route always fails, so the retry path is reachable.
private struct FailingStickerPackService: DiscordClientService {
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
    func stickerPacks() async throws -> [StickerPack] {
        throw DiscordServiceError.sendFailed("packs unavailable")
    }
}

@MainActor @Suite struct StickerPackTests {
    @Test func mockServesPacksWithStickers() async throws {
        let mock = MockDiscordClient()
        let packs = try await mock.stickerPacks()
        #expect(packs.count == 2)
        #expect(packs.allSatisfy { !$0.name.isEmpty })
        #expect(packs.allSatisfy { !$0.stickers.isEmpty }, "a pack with no stickers is useless")
        #expect(packs.allSatisfy { pack in pack.stickers.allSatisfy { $0.url != nil } })
        #expect(Set(packs.map(\.id)).count == packs.count, "pack ids are distinct")
        let stickerIDs = packs.flatMap { $0.stickers.map(\.id) }
        #expect(Set(stickerIDs).count == stickerIDs.count, "sticker ids are distinct across packs")
    }

    @Test func packsAreNotTiedToAGuild() async throws {
        let mock = MockDiscordClient()
        // The same list is served with no guild in scope, which is what a direct message sees.
        let first = try await mock.stickerPacks()
        let second = try await mock.stickerPacks()
        #expect(first == second)
    }

    @Test func theProtocolDefaultReportsNoPacks() async throws {
        let service = BareStickerPackService()
        #expect(try await service.stickerPacks().isEmpty)
    }

    @Test func aSearchMatchesThePackNameOrAStickerInsideIt() {
        let packs = [
            StickerPack(id: 1, name: "Friends", stickers: [
                Sticker(id: 11, name: "Wave", format: .png, url: nil),
                Sticker(id: 12, name: "Hug", format: .png, url: nil),
            ]),
            StickerPack(id: 2, name: "Animals", stickers: [
                Sticker(id: 21, name: "Cat", format: .gif, url: nil),
            ]),
        ]
        #expect(EmojiPickerFilter.packs(packs, query: "").count == 2)
        #expect(EmojiPickerFilter.packs(packs, query: "  ").count == 2, "whitespace is not a search")

        let byPackName = EmojiPickerFilter.packs(packs, query: "anim")
        #expect(byPackName.map(\.id) == [2])
        #expect(byPackName[0].stickers.count == 1, "a pack-name match keeps every sticker")

        let byStickerName = EmojiPickerFilter.packs(packs, query: "wave")
        #expect(byStickerName.map(\.id) == [1])
        #expect(byStickerName[0].stickers.map(\.name) == ["Wave"], "only the matching sticker survives")

        #expect(EmojiPickerFilter.packs(packs, query: "zzz").isEmpty)
    }

    @Test func aFailedLoadLeavesTheModelEmptySoTheNextOpenRetries() async throws {
        let model = StickerPackModel()
        model.load(service: FailingStickerPackService())
        for _ in 0..<50 where model.isLoading {
            await Task.yield()
        }
        #expect(model.packs.isEmpty)
        #expect(model.error != nil)
        #expect(model.isLoading == false)
    }

    @Test func aStickerIsFoundByIdAcrossGuildsAndPacks() async throws {
        let service = MockDiscordClient()
        let guild = try await service.guilds().first!.id
        let guildSticker = try await service.guildStickers(guild: guild).first!
        let found = try await service.sticker(guildSticker.id)
        #expect(found.id == guildSticker.id)
        #expect(found.name == guildSticker.name)
        let packSticker = try await service.stickerPacks().first!.stickers.first!
        let fromPack = try await service.sticker(packSticker.id)
        #expect(fromPack.id == packSticker.id)
        #expect(fromPack.name == packSticker.name)
    }

    @Test func anUnknownStickerIdIsRejected() async throws {
        let service = MockDiscordClient()
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.sticker(0)
        }
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.sticker(0xDEAD_BEEF)
        }
    }

    @Test func aStreamPreviewNeedsAWellFormedKey() async throws {
        let service = MockDiscordClient()
        let guild = try await service.streamPreview(key: "guild:1:2:3")
        #expect(guild != nil)
        let call = try await service.streamPreview(key: "call:2:3")
        #expect(call != nil)
        for bad in ["", "guild:1:2", "guild:1:2:3:4", "call:2", "room:1:2:3", "guild:1:2:0", "guild:a:2:3"] {
            let rejected = try await service.streamPreview(key: bad)
            #expect(rejected == nil, "expected \(bad) to be rejected")
        }
    }

    @Test func aSuccessfulLoadFillsTheModel() async throws {
        let model = StickerPackModel()
        model.load(service: MockDiscordClient())
        for _ in 0..<200 where model.isLoading {
            await Task.yield()
        }
        #expect(model.packs.count == 2)
        #expect(model.error == nil)
    }
}
