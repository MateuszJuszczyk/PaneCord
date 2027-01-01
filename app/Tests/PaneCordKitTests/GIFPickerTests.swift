import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor @Suite(.serialized) struct GIFPickerTests {
    private struct Favorites: AccountGIFFavoritesService {
        let favorites: [FavoriteGIF]
        func accountGIFFavorites(account: Snowflake, change: AccountGIFFavoriteChange?) async throws -> AccountGIFFavorites {
            AccountGIFFavorites(version: 1, favorites: favorites)
        }
    }

    private let account = Snowflake(7)

    private func favorite(_ index: Int, width: UInt32 = 320, height: UInt32 = 240) throws -> FavoriteGIF {
        let name = "picker-test-\(index)"
        return try #require(FavoriteGIF(accountLink: "https://klipy.com/gifs/\(name)", source: "https://static.klipy.com/ii/\(name).gif",
                                        width: width, height: height))
    }

    private func picture() throws -> DecodedImage {
        let context = try #require(CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return DecodedImage(frames: [try #require(context.makeImage())], delays: [0])
    }

    private func pictures(in view: NSView) -> [NSRect] {
        (view is MediaLayerNSView ? [view.convert(view.bounds, to: nil)] : []) + view.subviews.flatMap(pictures)
    }

    /// The filter field and the list each used to take the height meant for both, so the list
    /// began halfway down the picker.
    @Test func favoritesStartBelowTheFilterAndOnlyTheOnesInSightAreLoaded() async throws {
        let favorites = try (0..<100).map { try favorite($0, height: 200 + UInt32($0 % 5) * 40) }
        for favorite in favorites { GIFSearchPreviewLoader.store(try picture(), for: try #require(favorite.source)) }
        defer { GIFSearchPreviewLoader.clear() }
        let store = AccountGIFFavoriteStore(service: Favorites(favorites: favorites))
        store.reset(account: account)
        await store.refresh(account: account)
        let host = NSHostingView(rootView: FavoriteGIFPicker(account: account, store: store, canSend: true, tab: .favorites,
                                                             search: { _ in [] }, onSend: { _ in })
            // GitHub's machines run with Reduce Motion on, which draws the previews as plain pictures.
            .environment(\._accessibilityReduceMotion, false))
        #expect(host.fittingSize == CGSize(width: 440, height: 500))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 440, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        var frames: [NSRect] = []
        // A busy machine takes seconds to load the first pictures.
        let limit = ContinuousClock.now + .seconds(30)
        while frames.count < 4, ContinuousClock.now < limit {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
            frames = pictures(in: host)
        }
        // From the top of the window, whose own coordinates start at the bottom.
        let top = try #require(frames.map { 500 - $0.maxY }.min())
        #expect(top > 60 && top < 110)
        #expect(Set(frames.map(\.minX)).count == 2)
        #expect(frames.allSatisfy { abs($0.width - GIFGridLayout.width) < 10 })
        #expect(frames.count < 30)
    }

    @Test func theNextGIFGoesIntoTheShorterColumn() {
        #expect(GIFGridLayout.columns([100, 300, 100, 100, 50]) == [[0, 2, 3], [1, 4]])
        #expect(GIFGridLayout.columns([]) == [[], []])
    }

    @Test func aGIFKeepsItsShapeWithinLimits() {
        let width = GIFGridLayout.width
        #expect(GIFGridLayout.size(CGSize(width: 400, height: 400)) == CGSize(width: width, height: width))
        #expect(GIFGridLayout.size(CGSize(width: 100, height: 4000)).height == 300)
        #expect(GIFGridLayout.size(CGSize(width: 4000, height: 100)).height == 80)
        #expect(GIFGridLayout.size(.zero).height == 150)
        #expect(GIFGridLayout.size(nil).height == 72)
    }

    @Test func videosPlayAFewAtATime() {
        let turns = GIFTurns()
        for id in ["a", "b", "c", "d", "e", "a"] { turns.enter(id) }
        #expect(turns.playing == ["a", "b", "c"])
        turns.leave("b")
        #expect(turns.playing == ["a", "c", "d"])
        // Scrolled away before its turn.
        turns.leave("e")
        turns.leave("a")
        #expect(turns.playing == ["c", "d"])
        turns.enter("b")
        #expect(turns.playing == ["c", "d", "b"])
    }

    /// Every video GIF gets its round, with never more players than turns.
    @Test func videosOfThePickerPlayInTurnAndLetGoOfTheirPlayer() async throws {
        MediaPipeline.mockSchemeEnabled = true
        let favorites = try (0..<5).map { index in
            let source = MockMedia.url("video", "picker-\(index).mp4", ["w": "160", "h": "90", "hue": "0.\(index)"])
            return try #require(FavoriteGIF(accountLink: "https://tenor.com/view/wave-\(index)", source: source.absoluteString, width: 160, height: 90))
        }
        let turns = GIFTurns()
        let host = NSHostingView(rootView: GIFGrid(items: favorites) { _ in CGSize(width: 160, height: 90) } cell: { favorite, size in
            GIFPreview(favorite: favorite, url: favorite.source, size: size, turns: turns)
        }.frame(width: 416, height: 420))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 416, height: 420), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        func players(in view: NSView) -> [PlayerLayerNSView] { (view as? PlayerLayerNSView).map { [$0] } ?? view.subviews.flatMap(players) }
        var played = Set<URL>(), now: [PlayerLayerNSView] = [], most = 0
        let limit = ContinuousClock.now + .seconds(20)
        // A turn ends a moment before SwiftUI takes its player away.
        while played.count < favorites.count || !turns.playing.isEmpty || !now.isEmpty, ContinuousClock.now < limit {
            host.layoutSubtreeIfNeeded()
            now = players(in: host)
            // A view alone says nothing: a video that failed to load has one for a moment too.
            played.formUnion(now.filter(\.isPlaying).compactMap(\.source))
            most = max(most, now.count)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(played.count == favorites.count)
        #expect(most <= GIFTurns.limit)
        #expect(turns.playing.isEmpty && players(in: host).isEmpty)
    }

    @Test func aPreviewKeepsOneDecodedFrame() throws {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, 4, nil))
        for _ in 0..<4 { CGImageDestinationAddImage(destination, try picture().first, nil) }
        try #require(CGImageDestinationFinalize(destination))
        let preview = try #require(MediaPipeline.decode(data as Data, maxPixel: 448, animated: true, keptBytes: 0))
        #expect(preview.isAnimated && preview.frames.count == 1 && preview.stream?.delays.count == 4)
        #expect(MediaPipeline.decode(data as Data, maxPixel: 448, animated: true)?.frames.count == 4)
    }
}
