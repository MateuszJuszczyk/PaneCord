import Foundation
import Testing
@testable import PaneCordKit

@Suite struct EmojiPickerFilterTests {
    private let emojis = [
        CustomEmoji(id: 1, name: "blob", animated: false, url: nil),
        CustomEmoji(id: 2, name: "Party", animated: true, url: nil),
        CustomEmoji(id: 3, name: "gone", animated: false, url: nil, available: false),
    ]
    private let stickers = [
        Sticker(id: 10, name: "Wave", format: .png, url: nil),
        Sticker(id: 11, name: "Ship It", format: .gif, url: nil),
    ]

    @Test func emptyQueryKeepsEveryEmojiIncludingUnavailable() {
        #expect(EmojiPickerFilter.emojis(emojis, query: "").map(\.id) == [1, 2, 3])
        #expect(EmojiPickerFilter.emojis(emojis, query: "   ").map(\.id) == [1, 2, 3])
    }

    @Test func queryIsCaseInsensitiveAndTrimmed() {
        #expect(EmojiPickerFilter.emojis(emojis, query: " PART ").map(\.id) == [2])
        #expect(EmojiPickerFilter.emojis(emojis, query: "zzz").isEmpty)
    }

    @Test func stickersFilterByName() {
        #expect(EmojiPickerFilter.stickers(stickers, query: "ship").map(\.id) == [11])
        #expect(EmojiPickerFilter.stickers(stickers, query: "").map(\.id) == [10, 11])
    }

    @Test func tokenMatchesTheWireFormat() {
        #expect(emojis[0].token == "<:blob:1>")
        #expect(emojis[1].token == "<a:Party:2>")
    }
}

private actor Gate {
    private var waiters: [Snowflake: CheckedContinuation<Void, Never>] = [:]
    private var opened: Set<Snowflake> = []

    func wait(_ guild: Snowflake) async {
        if opened.contains(guild) { return }
        await withCheckedContinuation { waiters[guild] = $0 }
    }

    func open(_ guild: Snowflake) {
        opened.insert(guild)
        waiters.removeValue(forKey: guild)?.resume()
    }
}

@MainActor @Suite struct EmojiPickerModelTests {
    private func contents(_ guild: Snowflake) -> EmojiPickerContents {
        EmojiPickerContents(
            emojis: [CustomEmoji(id: guild, name: "g\(guild)", animated: false, url: nil)],
            stickers: [Sticker(id: guild + 100, name: "s\(guild)", format: .png, url: nil)]
        )
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        // Generous deadline: the load task runs on the main actor, which parallel suites and
        // other CI workers can starve for seconds. The callers still assert the end state,
        // so a longer wait only removes load-dependent false failures.
        let deadline = Date().addingTimeInterval(15)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func loadsBothListsForOneGuild() async throws {
        let model = EmojiPickerModel(fetch: { guild, _ in self.contents(guild) })
        model.load(guild: 5, service: MockDiscordClient())
        #expect(model.isLoading)
        try await waitUntil { !model.isLoading }
        #expect(model.guild == 5)
        #expect(model.emojis.map(\.id) == [5])
        #expect(model.stickers.map(\.id) == [105])
        #expect(model.error == nil)
    }

    @Test func cachedGuildReturnsWithoutLoading() async throws {
        let model = EmojiPickerModel(fetch: { guild, _ in self.contents(guild) })
        let service = MockDiscordClient()
        model.load(guild: 5, service: service)
        try await waitUntil { !model.isLoading }
        model.load(guild: 6, service: service)
        try await waitUntil { !model.isLoading }
        #expect(model.emojis.map(\.id) == [6])
        model.load(guild: 5, service: service)
        #expect(!model.isLoading, "a cached guild renders immediately")
        #expect(model.emojis.map(\.id) == [5])
    }

    @Test func aBumpedRevisionReloadsInsteadOfServingTheCache() async throws {
        let loads = Counter()
        let model = EmojiPickerModel(fetch: { guild, _ in
            _ = await loads.next()
            return self.contents(guild)
        })
        let service = MockDiscordClient()
        model.load(guild: 5, service: service, revision: 0)
        try await waitUntil { !model.isLoading }
        #expect(await loads.count == 1)
        // The same guild at the same revision is served from the cache.
        model.load(guild: 5, service: service, revision: 0)
        #expect(!model.isLoading)
        #expect(await loads.count == 1)
        // A gateway change bumps the revision, so the cached list is not served.
        model.load(guild: 5, service: service, revision: 1)
        #expect(model.isLoading, "a bumped revision reloads")
        try await waitUntil { !model.isLoading }
        #expect(await loads.count == 2)
        #expect(model.emojis.map(\.id) == [5])
    }

    @Test func aRevisionForAnotherGuildDoesNotReloadThisOne() async throws {
        let loads = Counter()
        let model = EmojiPickerModel(fetch: { guild, _ in
            _ = await loads.next()
            return self.contents(guild)
        })
        let service = MockDiscordClient()
        model.load(guild: 5, service: service, revision: 0)
        try await waitUntil { !model.isLoading }
        model.load(guild: 6, service: service, revision: 3)
        try await waitUntil { !model.isLoading }
        #expect(model.emojis.map(\.id) == [6])
        // Guild 5 is still cached at revision 0, so switching back is immediate.
        model.load(guild: 5, service: service, revision: 0)
        #expect(!model.isLoading)
        #expect(model.emojis.map(\.id) == [5])
        #expect(await loads.count == 2)
    }

    @Test func switchingGuildDropsTheLateResult() async throws {
        let gate = Gate()
        let model = EmojiPickerModel(fetch: { guild, _ in
            await gate.wait(guild)
            return self.contents(guild)
        })
        let service = MockDiscordClient()
        model.load(guild: 1, service: service)
        model.load(guild: 2, service: service)
        await gate.open(2)
        try await waitUntil { !model.isLoading }
        #expect(model.emojis.map(\.id) == [2])
        await gate.open(1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.guild == 2)
        #expect(model.emojis.map(\.id) == [2], "a late result for the previous guild is dropped")
    }

    @Test func failureShowsAnErrorAndRetriesOnTheNextLoad() async throws {
        let attempts = Counter()
        let model = EmojiPickerModel(fetch: { guild, _ in
            if await attempts.next() == 1 { throw DiscordServiceError.sendFailed("offline") }
            return self.contents(guild)
        })
        let service = MockDiscordClient()
        model.load(guild: 5, service: service)
        try await waitUntil { !model.isLoading }
        #expect(model.error != nil)
        #expect(model.isEmpty)
        model.load(guild: 5, service: service)
        try await waitUntil { !model.isLoading }
        #expect(model.error == nil)
        #expect(model.emojis.map(\.id) == [5])
    }

    @Test func nilGuildClearsThePicker() async throws {
        let model = EmojiPickerModel(fetch: { guild, _ in self.contents(guild) })
        let service = MockDiscordClient()
        model.load(guild: 5, service: service)
        try await waitUntil { !model.isLoading }
        model.load(guild: nil, service: service)
        #expect(model.guild == nil)
        #expect(model.isEmpty)
        #expect(!model.isLoading)
    }

    @Test func cacheKeepsOnlyTheMostRecentGuilds() async throws {
        let model = EmojiPickerModel(limit: 2, fetch: { guild, _ in self.contents(guild) })
        let service = MockDiscordClient()
        for guild: Snowflake in [1, 2, 3] {
            model.load(guild: guild, service: service)
            try await waitUntil { !model.isLoading }
        }
        model.load(guild: 1, service: service)
        #expect(model.isLoading, "guild 1 was evicted from the two-entry cache")
    }
}

private actor Counter {
    private var value = 0
    func next() -> Int {
        value += 1
        return value
    }
    var count: Int { value }
}

@MainActor @Suite struct StickerSendTests {
    private func guildChannel(_ client: MockDiscordClient) async throws -> (guild: Snowflake, channel: Channel) {
        let nodes = try await client.guilds()
        let guild = try #require(nodes.flatMap(\.allGuilds).first?.id)
        let channels = try await client.channels(guild: guild)
        let channel = try #require(channels.first { $0.kind == .text })
        return (guild, channel)
    }

    @Test func mockEmojiAndStickersAreDeterministicPerGuild() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 2)
        let (guild, _) = try await guildChannel(client)
        let emojis = try await client.guildEmojis(guild: guild)
        #expect(emojis.count == 6)
        #expect(emojis.filter { !$0.available }.count == 1)
        #expect(emojis.allSatisfy { $0.url != nil || !$0.available })
        #expect(try await client.guildEmojis(guild: guild).map(\.id) == emojis.map(\.id))
        let stickers = try await client.guildStickers(guild: guild)
        #expect(stickers.count == 3)
        #expect(stickers.allSatisfy { $0.url != nil })
        await #expect(throws: DiscordServiceError.self) { try await client.guildEmojis(guild: 0) }
    }

    @Test func stickerSendIsOptimisticThenConfirmed() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 3)
        let (guild, channel) = try await guildChannel(client)
        let sticker = try #require(try await client.guildStickers(guild: guild).first)
        let me = try await client.currentUser()
        let timeline = ChannelTimeline(channelID: channel.id, service: client)
        await timeline.loadInitial()
        let before = timeline.messages.count
        #expect(await timeline.sendSticker(sticker, author: me))
        #expect(timeline.messages.count == before + 1)
        let sent = try #require(timeline.messages.last)
        #expect(sent.stickers.map(\.id) == [sticker.id])
        #expect(sent.content.isEmpty)
        #expect(sent.delivery == .sent)
        #expect(timeline.lastError == nil)
    }

    @Test func failedStickerIsRetriedAsAStickerNotAnEmptyMessage() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 3)
        let (guild, channel) = try await guildChannel(client)
        let sticker = try #require(try await client.guildStickers(guild: guild).first)
        let me = try await client.currentUser()
        let timeline = ChannelTimeline(channelID: channel.id, service: client)
        await timeline.loadInitial()
        await client.setFailSends(true)
        #expect(await timeline.sendSticker(sticker, author: me) == false)
        let failed = try #require(timeline.messages.last)
        #expect(failed.delivery == .failed)
        #expect(failed.stickers.map(\.id) == [sticker.id])
        #expect(timeline.lastError != nil)
        await client.setFailSends(false)
        let nonce = try #require(failed.nonce)
        #expect(await timeline.retry(nonce: nonce))
        let retried = try #require(timeline.messages.last)
        #expect(retried.delivery == .sent)
        #expect(retried.stickers.map(\.id) == [sticker.id])
        #expect(retried.content.isEmpty)
    }
}
