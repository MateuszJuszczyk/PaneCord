import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor @Suite struct MessageListSizeTests {
    /// The empty space above a short conversation once counted as the least height of the list.
    /// A banner above the messages then pushed the window taller, over and over until it crashed.
    @Test func aShortConversationMakesRoomForABanner() throws {
        let author = User(id: 9, username: "a", displayName: "A", avatarHue: 0)
        let messages = (1...2).map {
            Message(id: Snowflake($0), channelID: 5, author: author, content: "m\($0)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double($0)))
        }
        let list = MessageListView(channelID: 5, items: Timeline.build(messages), revision: 1, change: .reload,
                                   context: RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:]),
                                   topInset: 0, bottomInset: 80, actions: RowActions(), onNearTop: {})
        func root(banner: CGFloat) -> some View {
            list.frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) { Color.red.frame(height: banner) }
        }
        let host = NSHostingView(rootView: root(banner: 0))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 500, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func scrollView(in view: NSView) -> AnchoredScrollView? {
            (view as? AnchoredScrollView) ?? view.subviews.lazy.compactMap(scrollView).first
        }
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(scrollView(in: host))
        #expect(scroll.frame.height == 600)
        try #require(scroll.contentInsets.top > 300, "a short conversation sits at the bottom")

        host.rootView = root(banner: 100)
        for _ in 0..<3 { host.layoutSubtreeIfNeeded() }
        #expect(scroll.frame.height == 500)
        #expect(host.fittingSize.height <= 100, "the list itself asks for no height")
        #expect(window.frame.height == 600)
    }
}
