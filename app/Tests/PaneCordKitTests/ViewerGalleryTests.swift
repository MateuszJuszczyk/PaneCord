import AppKit
import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct ViewerGalleryTests {
    private func image(_ id: Snowflake, _ name: String, type: String = "image/png", spoiler: Bool = false) -> PaneCordKit.Attachment {
        PaneCordKit.Attachment(id: id, filename: name, width: 800, height: 400, placeholderHue: 0,
                   url: URL(string: "https://cdn.discordapp.com/attachments/1/\(id)/\(name)"), contentType: type, isSpoiler: spoiler)
    }
    private func item(_ width: CGFloat, _ height: CGFloat) -> ViewerItem {
        ViewerItem(request: MediaRequest(url: URL(string: "https://cdn.discordapp.com/a.png")!, maxPixel: 10, animated: false),
                   original: nil, natural: CGSize(width: width, height: height), title: "\(Int(width))")
    }

    @Test func steppingGoesRoundAtBothEnds() {
        let gallery = ViewerGallery([item(1, 1), item(2, 1), item(3, 1)], index: 1)
        #expect(gallery.current?.title == "2")
        gallery.step(1); #expect(gallery.index == 2)
        gallery.step(1); #expect(gallery.index == 0)
        gallery.step(-1); #expect(gallery.index == 2)
        let single = ViewerGallery([item(1, 1)])
        single.step(1)
        #expect(single.index == 0 && !single.hasSeveral)
        #expect(ViewerGallery([], index: 3).current == nil)
    }

    @Test func onlyTheMessagesOwnVisibleImagesAreOffered() {
        let first = image(1, "a.png"), clip = image(2, "b.mp4", type: "video/mp4")
        let hidden = image(3, "SPOILER_c.png", spoiler: true), last = image(4, "d.png")
        let all = [first, clip, hidden, last]
        #expect(AttachmentGallery.images(opening: last, among: all) == [first, last])
        #expect(AttachmentGallery.images(opening: hidden, among: all) == [first, hidden, last])
        #expect(AttachmentGallery.images(opening: first, among: []) == [first])
    }

    @Test func arrowKeysStepAndOtherKeysDoNot() throws {
        let window = ViewerWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let gallery = ViewerGallery([item(1, 1), item(2, 1), item(3, 1)])
        window.gallery = gallery
        func press(_ code: UInt16, _ key: NSEvent.SpecialKey, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let text = String(Character(key.unicodeScalar))
            window.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers.union([.function, .numericPad]),
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
        }
        try press(124, .rightArrow); #expect(gallery.index == 1)
        try press(123, .leftArrow); try press(123, .leftArrow); #expect(gallery.index == 2)
        try press(124, .rightArrow, .command); #expect(gallery.index == 2)
    }

    /// One size for the whole gallery, so the arrows stay under the pointer.
    @Test func onlyTheSidesOfTheViewerStep() {
        #expect(ViewerEdge.width(in: 700) == 154)
        // A narrow window has no middle, and the sides do not overlap.
        #expect(ViewerEdge.width(in: 120) == 60)
        #expect(ViewerEdge.width(in: 4000) == 220)
    }

    @Test func aStepRemembersItsDirection() {
        let gallery = ViewerGallery([item(1, 1), item(2, 1)])
        gallery.step(-1)
        #expect(gallery.index == 1 && gallery.direction == -1)
        gallery.step(1)
        #expect(gallery.index == 0 && gallery.direction == 1)
    }

    private func zoomView() -> ZoomView {
        let view = ZoomView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.layoutSubtreeIfNeeded()
        return view
    }

    @Test func aClickZoomsInWhereItIsAndOutAgain() {
        let view = zoomView()
        var changes: [Bool] = []
        view.onZoom = { changes.append($0) }
        #expect(view.layerView.frame.size == CGSize(width: 400, height: 300) && !view.isZoomed)
        view.toggle(at: NSPoint(x: 300, y: 100), animated: false)
        #expect(view.isZoomed && abs(view.magnification - ZoomView.click) < 0.01)
        // The point that was clicked is still in view, and the view shows only a part.
        #expect(view.contentView.bounds.contains(NSPoint(x: 300, y: 100)))
        #expect(view.contentView.bounds.width < 200)
        view.toggle(at: NSPoint(x: 300, y: 100), animated: false)
        #expect(!view.isZoomed && view.magnification == 1)
        #expect(changes == [true, false])
    }

    @Test func aZoomedImageMovesButNotPastItsEdges() {
        let view = zoomView()
        // Fitted there is nothing to move.
        view.move(by: CGSize(width: 50, height: 0))
        #expect(view.contentView.bounds.origin.x == 0)
        view.zoom(to: 2, at: NSPoint(x: 200, y: 150), animated: false)
        let start = view.contentView.bounds.origin.x
        view.move(by: CGSize(width: -40, height: 0))
        #expect(abs(view.contentView.bounds.origin.x - start - 20) < 1)
        view.move(by: CGSize(width: -4000, height: 0))
        #expect(view.contentView.bounds.maxX <= 401)
        view.zoom(to: 100, at: .zero, animated: false)
        #expect(view.magnification == ZoomView.most)
        // Another window size starts with the whole image again.
        view.setFrameSize(NSSize(width: 500, height: 300))
        view.layoutSubtreeIfNeeded()
        #expect(view.magnification == 1 && !view.isZoomed && view.layerView.frame.width == 500)
    }

    @Test func zoomingAsksForThePixelsTheViewerLeftOut() throws {
        let url = try #require(URL(string: "https://media.discordapp.net/attachments/1/2/a.png?ex=1&width=800&height=600&format=webp"))
        func item(_ width: CGFloat, animated: Bool = false) -> ViewerItem {
            ViewerItem(request: MediaRequest(url: url, maxPixel: 800, animated: animated), original: url, natural: CGSize(width: width, height: width * 0.75), title: "a.png")
        }
        let detail = try #require(item(3000).detail)
        // Requests round their size up, so that similar ones share a picture.
        #expect(detail.maxPixel >= 3000)
        #expect(detail.url.absoluteString.contains("width=3000") && detail.url.absoluteString.contains("height=2250") && detail.url.absoluteString.contains("ex=1"))
        #expect(item(9000).detail?.maxPixel == MediaPipeline.maxImagePixels)
        #expect(item(800).detail == nil && item(3000, animated: true).detail == nil)
    }

    @Test func escapeClosesTheViewerWithoutAnyFocus() throws {
        let window = ViewerWindow(contentRect: NSRect(x: -4000, y: -4000, width: 50, height: 50), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.gallery = ViewerGallery([item(1, 1)])
        let viewer = MediaViewer()
        viewer.attach(window)
        func press(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            window.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                                               context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
        #expect(viewer.window != nil)
        try press("\u{1b}", 53)
        #expect(viewer.window == nil)
    }

    @Test func theWindowFitsEveryImage() {
        let screen = CGSize(width: 1000, height: 1000)
        let size = MediaViewer.windowSize(for: [item(700, 300), item(300, 600)], screen: screen)
        #expect(size == CGSize(width: 700 + 24, height: 600 + 64))
        let large = MediaViewer.windowSize(for: [item(4000, 2000), item(2000, 4000)], screen: screen)
        #expect(large.width <= 800 && large.height <= 800)
        #expect(MediaViewer.windowSize(for: [item(10, 10)], screen: screen) == CGSize(width: 420, height: 264))
    }

    /// The window's own buttons lie over its content, so the image must start below them.
    @Test func theWindowButtonsNeverCoverTheImage() async throws {
        MediaPipeline.mockSchemeEnabled = true
        let url = MockMedia.url("image", "tall", ["w": "400", "h": "900", "hue": "0.3", "style": "landscape"])
        let tall = ViewerItem(request: MediaRequest(url: url, maxPixel: 900, animated: false), original: url,
                              natural: CGSize(width: 400, height: 900), title: "tall.png")
        let viewer = MediaViewer()
        viewer.show(ViewerGallery([tall]))
        defer { viewer.dismiss() }
        let window = try #require(viewer.window)
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        let content = try #require(window.contentView)
        func column() throws -> [Bool] {
            content.layoutSubtreeIfNeeded()
            let image = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: image)
            return (0..<image.pixelsHigh).map { y in
                (image.colorAt(x: image.pixelsWide / 2, y: y)?.usingColorSpace(.sRGB)).map { $0.redComponent + $0.greenComponent + $0.blueComponent > 0.1 } ?? false
            }
        }
        let deadline = Date().addingTimeInterval(5)
        var pixels = try column()
        while !pixels.contains(true), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            pixels = try column()
        }
        let first = try #require(pixels.firstIndex(of: true)), last = try #require(pixels.lastIndex(of: true))
        let scale = CGFloat(pixels.count) / content.bounds.height
        let buttons = try #require(window.standardWindowButton(.closeButton))
        let below = content.bounds.height - buttons.convert(buttons.bounds, to: nil).minY
        #expect(CGFloat(first) / scale >= below, "the image starts below the close button")
        #expect(content.bounds.height - CGFloat(last) / scale >= MediaViewer.margin - 1, "and has a frame at the bottom")
    }
}
