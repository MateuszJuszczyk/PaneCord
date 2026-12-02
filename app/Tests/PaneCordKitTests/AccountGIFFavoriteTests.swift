import Foundation
import Testing
@testable import PaneCordKit

@MainActor
private final class GIFSettingsFixture: AccountGIFFavoritesService {
    var collection = AccountGIFFavorites(version: 7, favorites: [])
    var reads: [Snowflake] = []
    var changes: [AccountGIFFavoriteChange] = []
    var fail = false
    var beforeReply: (() async -> Void)?

    func accountGIFFavorites(account: Snowflake, change: AccountGIFFavoriteChange?) async throws -> AccountGIFFavorites {
        if let change { changes.append(change) } else { reads.append(account) }
        let reply = collection
        await beforeReply?()
        if fail { throw URLError(.cannotConnectToHost) }
        return reply
    }
}

@MainActor @Suite struct AccountGIFFavoriteTests {
    private func gif(_ name: String) throws -> FavoriteGIF {
        try #require(FavoriteGIF(messageContent: "https://media.tenor.com/\(name).gif"))
    }

    @Test func openingAndRefreshingReplaceOnlyTheAccountList() async throws {
        let localGIF = try gif("local"), remoteGIF = try gif("remote")
        let suite = "GIFSettingsTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var legacy = FavoriteGIFLibrary()
        let savedLocally = legacy.save(localGIF)
        #expect(savedLocally)
        let key = FavoriteGIFLibrary.storageKey(for: 1)
        defaults.set(legacy.rawValue, forKey: key)
        let service = GIFSettingsFixture()
        service.collection = AccountGIFFavorites(version: 7, favorites: [remoteGIF])
        let store = AccountGIFFavoriteStore(service: service)
        store.reset(account: 1)
        await store.open(account: 1)
        #expect(store.collection?.favorites == [remoteGIF])
        service.collection = AccountGIFFavorites(version: 8, favorites: [])
        await store.refresh(account: 1)
        #expect(store.collection?.favorites == [])
        service.fail = true
        await store.refresh(account: 1)
        #expect(store.status == .failed)
        #expect(service.reads == [1, 1, 1])
        #expect(service.changes.isEmpty)
        let raw = try #require(defaults.string(forKey: key))
        #expect(FavoriteGIFLibrary(rawValue: raw)?.favorites == [localGIF])
        #expect(defaults.string(forKey: FavoriteGIFLibrary.storageKey(for: 2)) == nil)
    }

    @Test func writeFailureRequiresRefreshAndNeverReplaysTheStar() async throws {
        let item = try gif("wave")
        let service = GIFSettingsFixture()
        let store = AccountGIFFavoriteStore(service: service)
        store.reset(account: 1)
        await store.open(account: 1)
        service.fail = true
        await store.set(item, saved: true, account: 1, generation: store.generation)
        #expect(store.status == .failed)
        #expect(store.showSaveError)
        #expect(store.collection?.favorites == [])
        #expect(service.changes.count == 1)
        #expect(service.changes.first?.version == 7)
        #expect(service.changes.first?.favorite == item)
        await store.set(item, saved: true, account: 1, generation: store.generation)
        await store.open(account: 1)
        #expect(service.changes.count == 1)
        #expect(service.reads == [1])
        service.fail = false
        service.collection = AccountGIFFavorites(version: 9, favorites: [item])
        await store.refresh(account: 1)
        #expect(store.status == .ready)
        #expect(store.collection?.favorites == [item])
        #expect(service.changes.count == 1)
    }

    @Test(arguments: [UInt64(1), 2])
    func reconnectOrAccountSwitchDiscardsTheOldResponseAndPendingIntent(nextAccount: Snowflake) async throws {
        let item = try gif("wave")
        let service = GIFSettingsFixture()
        let store = AccountGIFFavoriteStore(service: service)
        store.reset(account: 1)
        let generation = store.generation
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        service.beforeReply = {
            started.continuation.yield()
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let pending = Task { await store.set(item, saved: true, account: 1, generation: generation) }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        store.reset(account: nextAccount)
        release.continuation.finish()
        await pending.value
        await store.set(item, saved: true, account: 1, generation: generation)
        #expect(store.status == .idle)
        #expect(store.collection == nil)
        #expect(service.changes.isEmpty)
        #expect(service.reads == [1])
    }

    @Test func lateWriteConfirmationCannotFillAnotherAccountsPicker() async throws {
        let item = try gif("wave")
        let service = GIFSettingsFixture()
        let store = AccountGIFFavoriteStore(service: service)
        store.reset(account: 1)
        await store.open(account: 1)
        service.collection = AccountGIFFavorites(version: 8, favorites: [item])
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        service.beforeReply = {
            started.continuation.yield()
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let generation = store.generation
        let pending = Task { await store.set(item, saved: true, account: 1, generation: generation) }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        store.reset(account: 2)
        release.continuation.finish()
        await pending.value
        #expect(store.account == 2 && store.collection == nil && store.status == .idle)
        #expect(service.changes.count == 1)
        #expect(!store.showSaveError)
    }

    @Test func messageStarUsesOnlyTheMatchingEmbedsActualMedia() throws {
        let page = "https://tenor.com/view/wave"
        let video = try #require(URL(string: "https://media.tenor.com/wave.mp4"))
        let matching = Embed(kind: "gifv", url: URL(string: page), video: EmbedMedia(url: video, width: 280, height: 190))
        let favorite = try #require(FavoriteGIF(messageContent: page, embeds: [matching]))
        #expect(favorite.source == video)
        #expect(favorite.width == 280 && favorite.height == 190)
        #expect(!GIFSearchPreviewLoader.allowed(video))
        #expect(FavoriteGIF(messageContent: "https://tenor.com/view/other", embeds: [matching])?.source == nil)
    }

    @Test func accountFavoriteSendsItsOriginalLinkThroughTheSelectedTimeline() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let user = try #require(model.currentUser)
        let channel = try #require(model.selectedChannelID)
        let gif = try #require(FavoriteGIF(accountLink: "https://tenor.com/view/wave", source: "https://media.tenor.com/wave.mp4", width: 240, height: 180))
        let wrongAccount = await model.sendFavoriteGIF(gif, channel: channel, account: user.id + 1, replyTo: nil)
        #expect(!wrongAccount)
        let sent = await model.sendFavoriteGIF(gif, channel: channel, account: user.id, replyTo: nil)
        #expect(sent)
        #expect(model.selectedTimeline?.messages.last?.content == gif.link)
    }
}
