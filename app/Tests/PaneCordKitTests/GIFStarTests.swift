import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor private final class FavoritesFixture: AccountGIFFavoritesService {
    var favorites: [FavoriteGIF] = []
    var version: UInt32 = 1
    var changes: [AccountGIFFavoriteChange] = []
    func accountGIFFavorites(account: Snowflake, change: AccountGIFFavoriteChange?) async throws -> AccountGIFFavorites {
        if let change {
            changes.append(change)
            favorites.removeAll { $0.link == change.favorite.link }
            if change.saved { favorites.insert(change.favorite, at: 0) }
            version += 1
        }
        return AccountGIFFavorites(version: version, favorites: favorites)
    }
}

@MainActor @Suite struct GIFStarTests {
    private static let signed = "https://cdn.discordapp.com/attachments/1/2/rabbit.gif?ex=6700&is=6600&hm=ab&"
    private static let proxied = "https://media.discordapp.net/attachments/1/2/rabbit.gif?ex=6700&is=6600&hm=ab&"
    private func attachment(_ url: String = signed, animated: Bool = true) -> PaneCordKit.Attachment {
        PaneCordKit.Attachment(id: 2, filename: "rabbit.gif", width: 768, height: 700, placeholderHue: 0, url: URL(string: url), proxyURL: URL(string: Self.proxied),
                   contentType: "image/gif", isAnimated: animated)
    }

    /// The signature is valid for a day. Without it Discord signs the link again wherever it is shown.
    @Test func anUploadedGIFIsSavedByALinkThatLasts() throws {
        let favorite = try #require(FavoriteGIF(attachment()))
        #expect(favorite.link == "https://cdn.discordapp.com/attachments/1/2/rabbit.gif")
        #expect(favorite.name == "rabbit" && favorite.width == 768 && favorite.height == 700)
        #expect(favorite.source?.path == "/attachments/1/2/rabbit.gif")
        #expect(FavoriteGIF(attachment(animated: false)) == nil)
    }

    @Test func aGIFOfAnEmbedIsSavedByItsPage() throws {
        let video = EmbedMedia(url: URL(string: "https://media.tenor.com/abc/cat.mp4"), width: 200, height: 100)
        let page = Embed(kind: "gifv", url: URL(string: "https://tenor.com/view/cat-gif-1"), title: "Cat", video: video)
        let favorite = try #require(FavoriteGIF(shownBy: page))
        #expect(favorite.link == "https://tenor.com/view/cat-gif-1" && favorite.name == "Cat")
        #expect(favorite.source?.pathExtension == "mp4" && favorite.width == 200)

        let picture = EmbedMedia(url: URL(string: "https://example.com/a.gif"), proxyURL: URL(string: "https://images-ext-1.discordapp.net/external/x/https/example.com/a.gif"), isAnimated: true)
        let linked = try #require(FavoriteGIF(shownBy: Embed(kind: "image", url: URL(string: "https://example.com/a.gif"), thumbnail: picture)))
        #expect(linked.link == "https://example.com/a.gif" && linked.source?.host == "images-ext-1.discordapp.net")
        #expect(FavoriteGIF(shownBy: Embed(kind: "image", url: URL(string: "https://example.com/a.png"), thumbnail: EmbedMedia(url: URL(string: "https://example.com/a.png")))) == nil)
    }

    @Test(arguments: ["http://example.com/a.gif", "https://user:x@example.com/a.gif", "https://localhost/a.gif", "https://example.com:81/a.gif", "https://example.com/page"])
    func linksThatCannotBeSentAgainHaveNoStar(link: String) {
        #expect(FavoriteGIF(EmbedMedia(url: URL(string: link), isAnimated: true)) == nil)
    }

    private func star(_ favorite: FavoriteGIF, _ store: AccountGIFFavoriteStore, _ library: Binding<FavoriteGIFLibrary>, _ place: GIFStar.Place = .discordOrThisMac) -> GIFStar {
        GIFStar(favorite, place: place, account: 1, store: store, library: library)
    }

    /// Discord may have the GIF under the other host and an old signature, and takes it out only by that link.
    @Test func theStarKnowsAGIFByItsFile() async throws {
        let service = FavoritesFixture()
        let old = try #require(FavoriteGIF(accountLink: Self.proxied, source: Self.proxied, width: 1, height: 1))
        service.favorites = [old]
        let store = AccountGIFFavoriteStore(service: service)
        store.reset(account: 1)
        await store.open(account: 1)
        var library = FavoriteGIFLibrary()
        let binding = Binding(get: { library }, set: { library = $0 })
        let favorite = try #require(FavoriteGIF(attachment()))
        #expect(star(favorite, store, binding).saved)

        func press() async throws {
            let before = service.changes.count
            star(favorite, store, binding).action()
            let limit = ContinuousClock.now + .seconds(5)
            while service.changes.count == before || store.busy, ContinuousClock.now < limit { await Task.yield() }
        }
        try await press()
        #expect(service.changes.last?.saved == false && service.changes.last?.favorite.link == Self.proxied)
        #expect(!star(favorite, store, binding).saved)
        try await press()
        #expect(service.changes.last?.saved == true && service.changes.last?.favorite.link == favorite.link)
        #expect(store.collection?.favorites.first == favorite)
        #expect(library.favorites.isEmpty)
    }

    /// The list on this Mac takes only links to GIF files and pages, and dropped others without a word.
    @Test func theStarDoesNotOfferWhatThisMacWouldLose() async throws {
        let store = AccountGIFFavoriteStore(service: nil)
        store.reset(account: 1)
        await store.open(account: 1)
        var library = FavoriteGIFLibrary()
        let binding = Binding(get: { library }, set: { library = $0 })
        let link = "https://cdn.discordapp.com/attachments/1/2/rabbit.webp"
        let favorite = try #require(FavoriteGIF(EmbedMedia(url: URL(string: link), isAnimated: true)))
        let star = star(favorite, store, binding)
        #expect(star.isDisabled && !star.asks)
        star.action()
        #expect(library.favorites.isEmpty)
    }

    /// Without Discord's list, or a preview it accepts, the GIF is kept on this Mac, and the star says so first.
    @Test func theStarFallsBackToThisMac() async throws {
        let store = AccountGIFFavoriteStore(service: nil)
        store.reset(account: 1)
        await store.open(account: 1)
        #expect(store.status == .failed)
        var library = FavoriteGIFLibrary()
        let binding = Binding(get: { library }, set: { library = $0 })
        let favorite = try #require(FavoriteGIF(attachment()))
        #expect(star(favorite, store, binding).asks && !star(favorite, store, binding).isDisabled)
        star(favorite, store, binding).action()
        #expect(library.favorites.map(\.link) == [favorite.link])
        #expect(star(favorite, store, binding).saved)
        star(favorite, store, binding).action()
        #expect(library.favorites.isEmpty)
        #expect(star(favorite, store, binding, .discord).isDisabled)
    }
}
