import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// Animated custom emoji inside a text, which `Text` can only draw as stills.
@Suite(.serialized) @MainActor struct InlineEmojiTests {
    /// The same emoji twice in a text: the second view used to stay empty when the picture had
    /// arrived between its first drawing and its own load.
    @Test func aPictureThatArrivesBeforeItsLoadStartsIsShown() async throws {
        MediaPipeline.mockSchemeEnabled = true
        let request = MediaRequest(url: MockMedia.url("emoji", "arrives-early", ["animated": "1"]), maxPixel: 96, animated: true)
        let host = NSHostingView(rootView: RemoteImage(request: request, placeholder: .clear).frame(width: 40, height: 40))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 40, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        #expect(MediaPipeline.shared.cached(request) == nil)
        loadWithoutYielding(request)
        #expect(MediaPipeline.shared.cached(request) != nil)
        func layer(_ view: NSView) -> MediaLayerNSView? { view as? MediaLayerNSView ?? view.subviews.lazy.compactMap(layer).first }
        let limit = ContinuousClock.now + .seconds(5)
        while layer(host)?.image == nil, ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        #expect(layer(host)?.image != nil)
    }

    /// Keeps the main thread, so the view's own task cannot start before the picture is there.
    private func loadWithoutYielding(_ request: MediaRequest) {
        let done = DispatchSemaphore(value: 0)
        Task.detached { _ = await MediaPipeline.shared.image(request); done.signal() }
        done.wait()
    }

    /// The moving pictures lie exactly over the room the text keeps for them.
    @Test func movingEmojiAreLaidOverTheirPlacesInTheText() async throws {
        MediaPipeline.mockSchemeEnabled = true
        func emoji(_ id: Snowflake, _ name: String, animated: Bool) -> CustomEmoji {
            CustomEmoji(id: id, name: name, animated: animated, url: MockMedia.url("emoji", name, ["animated": animated ? "1" : "0"]))
        }
        let table = [emoji(1, "party", animated: true), emoji(2, "still", animated: false)]
        let blocks = MessageContentRenderer.blocks("Tonight <a:party:1> and <:still:2> then <a:party:1>", mentions: [], emoji: table, accent: .monochrome)
        guard case .paragraph(let text)? = blocks.first else { Issue.record("not a paragraph"); return }
        func moving(_ animates: Bool, reduceMotion: Bool = false, until isReady: ([NSView]) -> Bool = { _ in false }) async throws -> [NSView] {
            // GitHub's machines run with Reduce Motion on, which keeps every emoji still.
            let host = NSHostingView(rootView: RichTextView(text: text).environment(\.animatesInlineEmoji, animates)
                .environment(\._accessibilityReduceMotion, reduceMotion).frame(width: 400, height: 60, alignment: .topLeading))
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 400, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            func layers(_ view: NSView) -> [NSView] { (view is MediaLayerNSView ? [view] : []) + view.subviews.flatMap(layers) }
            // The emoji are placed after the text has been laid out, which takes a slow machine longer.
            let limit = ContinuousClock.now + (animates && !reduceMotion ? .seconds(10) : .milliseconds(300))
            while !isReady(layers(host)), ContinuousClock.now < limit {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            return layers(host)
        }
        let views = try await moving(true) { views in views.count == 2 && views.allSatisfy { $0.bounds.width > 0 } }
        // Only the two animated ones, side by side in one line, as large as an emoji in a text.
        try #require(views.count == 2)
        let frames = views.map { $0.convert($0.bounds, to: nil) }.sorted { $0.minX < $1.minX }
        #expect(frames.allSatisfy { $0.width > 14 && $0.width < 30 && $0.minX > 30 })
        #expect(abs(frames[0].midY - frames[1].midY) < 1 && frames[1].minX > frames[0].maxX + 40)
        #expect(try await moving(false).isEmpty)
        #expect(try await moving(true, reduceMotion: true).isEmpty)
    }
}
