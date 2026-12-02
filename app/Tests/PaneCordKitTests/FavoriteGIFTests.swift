import Foundation
import Testing
@testable import PaneCordKit

@Suite struct FavoriteGIFTests {
    @Test func messageMenuRequiresAStandalonePublicGIF() {
        let link = "https://klipy.com/gifs/a-wave"
        #expect(FavoriteGIF(messageContent: "  \(link)\n")?.link == link)
        #expect(FavoriteGIF(messageContent: "https://media.tenor.com/wave.gif") != nil)
        for content in ["||\(link)||", "`\(link)`", "[a wave](\(link))", "hey \(link)",
                        "https://cdn.discordapp.com/attachments/1/2/wave.gif?ex=123",
                        "https://example.com/wave.gif", "https://klipy.com:1234/gifs/wave"] {
            #expect(FavoriteGIF(messageContent: content) == nil)
        }
    }

    @Test(arguments: [
        "https://media.example.com/wave.GIF?version=1&size=small",
        "https://klipy.com/gifs/a-wave",
        "https://tenor.com/view/a-wave-gif-12345",
        "https://giphy.com/gifs/a-wave",
        "https://static.klipy.com/ii/example.webp",
    ])
    func preservesShareLink(_ link: String) throws {
        let favorite = try #require(FavoriteGIF(link: "  \(link)\n"))
        #expect(favorite.link == link)
        #expect(!favorite.name.isEmpty)
    }

    @Test(arguments: [
        "http://example.com/image.gif",
        "https://name:password@example.com/image.gif",
        "https://example.com/image.png?format=.gif",
        "https://example.com/my favorite.gif",
        "https://example.com/wave.gif\nsecond message",
        "https://tenor.com.example.com/view/a-wave",
        "https://klipy.com/gifs/",
        "file:///tmp/image.gif",
    ])
    func rejectsUnsupportedLinks(_ link: String) {
        #expect(FavoriteGIF(link: link) == nil)
    }

    @Test(arguments: [
        "https://static.klipy.com/ii/example.gif",
        "https://static2.klipy.com/ii/example.webp",
        "https://media.tenor.com/example/tenor.png",
        "https://media.giphy.com/media/example/giphy.gif",
    ])
    func admitsProviderPreviewImages(_ link: String) throws {
        #expect(GIFSearchPreviewLoader.allowed(try #require(URL(string: link))))
    }

    @Test(arguments: [
        "http://static.klipy.com/ii/example.gif",
        "https://static.klipy.com.example.org/ii/example.gif",
        "https://static.klipy.com@other.example.org/ii/example.gif",
        "https://static.klipy.com:8443/ii/example.gif",
        "https://static.klipy.com/ii/example.mp4",
        "https://cdn.discordapp.com/attachments/1/2/example.gif",
    ])
    func rejectsUnapprovedPreviewOriginsAndFormats(_ link: String) throws {
        #expect(!GIFSearchPreviewLoader.allowed(try #require(URL(string: link))))
    }

    @Test func previewRedirectCannotFollowTheChatMediaPolicy() throws {
        let url = try #require(URL(string: "https://static.klipy.com/ii/example.gif"))
        let target = try #require(URL(string: "https://cdn.discordapp.com/attachments/1/2/example.gif"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        let download = BoundedMediaDownload(limit: 4, allowsURL: GIFSearchPreviewLoader.allowed)
        download.urlSession(session, task: task, willPerformHTTPRedirection: response,
                            newRequest: URLRequest(url: target)) { request in
            #expect(request == nil)
        }
    }

    @Test func savesFiltersAndRemovesFavoritesInAccountScopedDefaults() throws {
        let suite = "FavoriteGIFTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = FavoriteGIFLibrary.storageKey(for: 10)
        let wave = try #require(FavoriteGIF(link: "https://media.example.com/wave.gif", name: "  Alice waving  "))
        let dance = try #require(FavoriteGIF(link: "https://klipy.com/gifs/dance"))
        var library = FavoriteGIFLibrary()
        let savedWave = library.save(wave)
        let savedDance = library.save(dance)
        #expect(savedWave && savedDance)
        defaults.set(library.rawValue, forKey: key)

        let stored = try #require(UserDefaults(suiteName: suite)?.string(forKey: key))
        var reopened = try #require(FavoriteGIFLibrary(rawValue: stored))
        #expect(reopened.favorites == [dance, wave])
        #expect(reopened.matching("  ALICE ") == [wave])
        #expect(reopened.matching("klipy") == [dance])
        #expect(defaults.string(forKey: FavoriteGIFLibrary.storageKey(for: 20)) == nil)

        reopened.remove(wave)
        #expect(FavoriteGIFLibrary(rawValue: reopened.rawValue)?.favorites == [dance])
    }

    @Test func rejectsOverflowWithoutDiscardingFavoritesAndUpdatesDuplicates() throws {
        var library = FavoriteGIFLibrary()
        for index in 0..<FavoriteGIFLibrary.limit {
            let favorite = try #require(FavoriteGIF(link: "https://example.com/\(index).gif"))
            let saved = library.save(favorite)
            #expect(saved)
        }
        let overflow = try #require(FavoriteGIF(link: "https://example.com/overflow.gif"))
        let before = library.favorites
        let savedOverflow = library.save(overflow)
        #expect(!savedOverflow)
        #expect(library.favorites == before)

        let updated = try #require(FavoriteGIF(link: "https://example.com/0.gif", name: "Wave"))
        let savedUpdate = library.save(updated)
        #expect(savedUpdate)
        #expect(library.favorites.first == updated)
        #expect(library.favorites.count == before.count)
        #expect(FavoriteGIF(link: "https://example.com/\(String(repeating: "a", count: ComposerInput.limit)).gif") == nil)
    }
}
