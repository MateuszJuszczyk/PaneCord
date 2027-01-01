import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor @Suite struct GIFEmbedTests {
    private static let media = EmbedMedia(url: URL(string: "https://static.klipy.com/a/cat.webp"),
                                          proxyURL: URL(string: "https://images-ext-1.discordapp.net/external/t/https/static.klipy.com/a/cat.webp"),
                                          width: 320, height: 240)
    private static let video = EmbedMedia(url: URL(string: "https://static.klipy.com/a/cat.mp4"),
                                          proxyURL: URL(string: "https://images-ext-1.discordapp.net/external/v/https/static.klipy.com/a/cat.mp4"),
                                          width: 320, height: 240)

    private func size(_ embed: Embed) -> CGSize {
        NSHostingView(rootView: EmbedsView(embeds: [embed], mentions: [], emoji: [], accent: .monochrome).fixedSize()).fittingSize
    }

    /// Discord sends a title and a provider with the GIFs of its picker. They used to turn the GIF
    /// into a link card with a small still picture.
    @Test(arguments: ["https://klipy.com/gifs/good-morning-cat-yawn", "https://tenor.com/view/cat-dance-gif-123456",
                      "https://giphy.com/gifs/cat-abc123"])
    func aGIFWithATitleIsShownPlayingAtItsOwnSize(link: String) {
        let gif = Embed(kind: "gifv", url: URL(string: link), title: "Good Morning Cat Yawn", providerName: "Klipy",
                        thumbnail: Self.media, video: Self.video)
        #expect(gif.isGIF)
        #expect(size(gif) == CGSize(width: 320, height: 240))
        // Without a video its picture is what plays.
        var still = gif
        still.video = nil
        #expect(size(still) == CGSize(width: 320, height: 240))
    }

    @Test func aProviderPageOfAnotherKindIsAGIFToo() {
        #expect(Embed(kind: "link", url: URL(string: "https://tenor.com/view/cat-gif-1"), title: "Cat", thumbnail: Self.media).isGIF)
        #expect(Embed(kind: "rich", url: URL(string: "https://tenor.com/sl/view/cat-gif-1"), thumbnail: Self.media).isGIF)
        #expect(!Embed(kind: "link", url: URL(string: "https://tenor.com/search/cat-gifs"), title: "Cat GIFs", thumbnail: Self.media).isGIF)
        #expect(!Embed(kind: "link", url: URL(string: "https://example.com/view/cat"), title: "Cat", thumbnail: Self.media).isGIF)
        #expect(!Embed(kind: "gifv", url: URL(string: "https://tenor.com/view/cat-gif-1"), title: "Nothing to show").isGIF)
        // A page with text of its own stays a card.
        #expect(!Embed(kind: "article", url: URL(string: "https://giphy.com/gifs/cat-1"), description: "About cats", thumbnail: Self.media).isGIF)
    }

    @Test func aMessageThatIsOnlyItsGIFHidesTheLink() {
        let gif = Embed(kind: "link", url: URL(string: "https://klipy.com/gifs/cat"), title: "Cat", thumbnail: Self.media)
        #expect(Embed.isOnlyGIF(content: " https://klipy.com/gifs/cat\n", embeds: [gif]))
        #expect(!Embed.isOnlyGIF(content: "look https://klipy.com/gifs/cat", embeds: [gif]))
        #expect(!Embed.isOnlyGIF(content: "https://klipy.com/gifs/cat", embeds: [gif, gif]))
    }

    /// Frame `index` of the test GIF is this grey.
    private func grey(_ index: Int) -> CGFloat { CGFloat(index) / 20 }

    private func largeGIF(frames: Int = 20) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, frames, nil))
        for index in 0..<frames {
            let context = try #require(CGContext(data: nil, width: 480, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(srgbRed: grey(index), green: grey(index), blue: grey(index), alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 360))
            let timing = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 0.03]] as CFDictionary
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), timing)
        }
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// As it is stored, without a conversion between colour spaces.
    private func brightness(_ image: CGImage) -> CGFloat {
        NSBitmapImageRep(cgImage: image).colorAt(x: 10, y: 10)?.redComponent ?? -1
    }

    /// Several large GIFs used to share 64 MB of decoded frames, so all but the first were stills.
    @Test func everyLargeGIFPlaysAndKeepsOnlyOneFrame() async throws {
        let data = try largeGIF()
        let budget = AnimationFrameBudget(limit: 64 << 20)
        let decoded = try (0..<12).map { _ in try #require(MediaPipeline.decode(data, maxPixel: 480, animated: true, frameBudget: budget)) }
        #expect(decoded.allSatisfy { $0.isAnimated && $0.frames.count == 1 })
        #expect(budget.usedBytes == 0)
        let stream = try #require(decoded[0].stream)
        #expect(stream.delays.count == 20 && stream.delays.allSatisfy { abs($0 - 0.03) < 0.001 })
        for index in [0, 1, 2, 11, 19, 0] {
            let frame = try #require(await stream.frame(index))
            #expect(abs(brightness(frame) - grey(index)) < 0.03, "frame \(index)")
        }
    }

    @Test func aLargeGIFMovesOnScreenAndStopsWhenItLeaves() async throws {
        let image = try #require(MediaPipeline.decode(try largeGIF(), maxPixel: 480, animated: true))
        let view = MediaLayerNSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        view.playsOnlyWhileVisible = false
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 240, height: 180), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        view.set(image, fade: false)
        let limit = ContinuousClock.now + .seconds(10)
        while view.frameIndex < 3, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(view.frameIndex >= 3)
        view.removeFromSuperview()
        try await Task.sleep(for: .milliseconds(100))
        let stopped = view.frameIndex
        try await Task.sleep(for: .milliseconds(200))
        #expect(view.frameIndex == stopped)
        window.close()
    }

    /// A GIF of a message plays one round, goes back to its first frame and waits for the pointer.
    @Test(arguments: [480, 48]) func aGIFPlaysOnceAndThenUnderThePointer(pixels: Int) async throws {
        let image = try #require(MediaPipeline.decode(try largeGIF(frames: 12), maxPixel: pixels, animated: true))
        // The large one is decoded as it plays, the small one keeps its frames.
        #expect((image.stream != nil) == (pixels == 480))
        let view = MediaLayerNSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        view.playsOnlyWhileVisible = false
        view.playsOnce = true
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 240, height: 180), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(view)
        view.set(image, fade: false)
        #expect(view.isPlaying)
        func wait(_ until: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(10)
            while !until(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
            #expect(until())
        }
        try await wait { !view.isPlaying }
        #expect(view.frameIndex == 0)
        view.hover(true)
        #expect(view.isPlaying)
        // Longer than a round of 0.36 seconds.
        try await Task.sleep(for: .milliseconds(600))
        #expect(view.isPlaying)
        try await wait { view.frameIndex == 2 }
        view.hover(false)
        // The round goes on to its end.
        #expect(view.isPlaying)
        try await wait { !view.isPlaying }
        #expect(view.frameIndex == 0)
    }

    /// The GIFs of Tenor and Klipy are short videos. Their player goes away after a round.
    @Test func aVideoGIFPlaysOnceAndThenUnderThePointer() async throws {
        MediaPipeline.mockSchemeEnabled = true
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 160, height: 120), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = PlayerLayerNSView(frame: NSRect(x: 0, y: 0, width: 160, height: 120))
        window.contentView?.addSubview(view)
        view.configure(source: MockMedia.url("video", "once", ["w": "160", "h": "120"]), cornerRadius: 0)
        func wait(_ until: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(20)
            while !until(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
            #expect(until())
        }
        try await wait { view.isPlaying }
        try await wait { !view.isPlaying }
        view.hover(true)
        #expect(view.isPlaying)
        view.hover(false)
        try await wait { !view.isPlaying }
        view.configure(source: nil, cornerRadius: 0)
    }

    /// A list whose second half is below the window, with `view` in it.
    private func list(_ view: NSView) -> (window: NSWindow, scroll: NSScrollView) {
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 240, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 300))
        final class Document: NSView { override var isFlipped: Bool { true } }
        let document = Document(frame: NSRect(x: 0, y: 0, width: 240, height: 1200))
        view.frame = NSRect(x: 0, y: 600, width: 240, height: 180)
        document.addSubview(view)
        scroll.documentView = document
        window.contentView?.addSubview(scroll)
        return (window, scroll)
    }

    /// The list prepares rows below the ones on screen. A GIF played its only round there, and stood
    /// still by the time it was scrolled to.
    @Test func aGIFWaitsUntilItIsScrolledTo() async throws {
        let image = try #require(MediaPipeline.decode(try largeGIF(frames: 12), maxPixel: 480, animated: true))
        let view = MediaLayerNSView(frame: .zero)
        view.playsOnlyWhileVisible = false
        view.playsOnce = true
        let (window, scroll) = list(view)
        defer { window.close() }
        view.set(image, fade: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!view.isPlaying && view.frameIndex == 0)
        // Less than half of it.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 360))
        #expect(!view.isPlaying)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 480))
        #expect(view.isPlaying)
        let limit = ContinuousClock.now + .seconds(10)
        while view.isPlaying, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        // Once is enough, however often it is scrolled past.
        scroll.contentView.scroll(to: .zero)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 480))
        #expect(!view.isPlaying)
    }

    /// Eight videos can be kept at the same time. The ninth GIF of a channel found no place and stayed a still.
    @Test func aVideoGIFTakesAPlaceOnlyWhileItIsSeen() async throws {
        MediaPipeline.mockSchemeEnabled = true
        let view = PlayerLayerNSView(frame: .zero)
        view.waitsForSight = true
        let (window, scroll) = list(view)
        defer { window.close() }
        view.configure(source: MockMedia.url("video", "sight", ["w": "160", "h": "120"]), cornerRadius: 0)
        func wait(_ until: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(20)
            while !until(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
            #expect(until())
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!view.isPlaying && !view.hasFile)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 480))
        try await wait { view.isPlaying }
        try await wait { !view.isPlaying }
        #expect(view.hasFile)
        scroll.contentView.scroll(to: .zero)
        #expect(!view.hasFile)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 480))
        try await Task.sleep(for: .milliseconds(200))
        #expect(!view.isPlaying)
        // It is there again for the pointer. Leaving and coming back does not start the loading anew.
        view.hover(true)
        view.hover(false)
        view.hover(true)
        try await wait { view.isPlaying }
        view.configure(source: nil, cornerRadius: 0)
    }

    /// Scrolled past while it was still loading, it has not played yet.
    @Test func aVideoGIFThatWasNotSeenPlaysLater() async throws {
        MediaPipeline.mockSchemeEnabled = true
        let view = PlayerLayerNSView(frame: .zero)
        view.waitsForSight = true
        let (window, scroll) = list(view)
        defer { window.close() }
        view.configure(source: MockMedia.url("video", "passed", ["w": "160", "h": "120"]), cornerRadius: 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 480))
        scroll.contentView.scroll(to: .zero)
        try await Task.sleep(for: .milliseconds(800))
        #expect(!view.isPlaying && !view.hasFile)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 480))
        let limit = ContinuousClock.now + .seconds(20)
        while !view.isPlaying, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
        #expect(view.isPlaying)
        view.configure(source: nil, cornerRadius: 0)
    }

    /// Bots that make GIFs send them in a gallery, which only ever showed the first frame.
    @Test(arguments: [true, false]) func aGIFInAGalleryPlays(plays: Bool) async throws {
        MediaPipeline.mockSchemeEnabled = true
        let media = EmbedMedia(url: MockMedia.url("emoji", "gallery-\(plays)", ["animated": "1"]), width: 96, height: 96, isAnimated: true)
        let message = Message(id: 1, channelID: 9, author: User(id: 1, username: "bot", displayName: "Bot", avatarHue: 0), content: "", timestamp: .now,
                              components: [MessageComponent(parent: nil, kind: 12, media: [ComponentMedia(media: media)])])
        let host = NSHostingView(rootView: ComponentsView(message: message, accent: .monochrome, options: .none, playsGIFs: plays).frame(width: 200, height: 200))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func layer(_ view: NSView) -> MediaLayerNSView? { view as? MediaLayerNSView ?? view.subviews.lazy.compactMap(layer).first }
        let limit = ContinuousClock.now + .seconds(5)
        while layer(host)?.image == nil, ContinuousClock.now < limit {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        // A machine that reduces motion shows the still.
        #expect(try #require(layer(host)?.image).isAnimated == (plays && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    }
}
