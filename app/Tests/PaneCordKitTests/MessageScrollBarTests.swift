import AppKit
import Testing
@testable import PaneCordKit

@Suite(.serialized) @MainActor struct MessageScrollBarTests {
    /// AppKit adds the insets of the scroll bar to those of the content, so the height of the composer
    /// was taken off twice.
    @Test(arguments: [3, 80]) func theScrollBarReachesDownBesideTheComposer(count: Int) throws {
        let author = User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0)
        let messages = (1...count).map {
            Message(id: Snowflake($0), channelID: 9, author: author, content: "row \($0)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 600))
        }
        let controller = MessageListController()
        defer { controller.dismantle() }
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let list = controller.scrollView
        // Here the bar also shows, and has a place, when there is nothing to scroll.
        list.autohidesScrollers = false
        list.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView?.addSubview(list)
        controller.update(channelID: 9, items: Timeline.build(messages), revision: 1, change: .reload,
                          rowContext: RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:]), topInset: 0, bottomInset: 84)
        list.tile()
        let bar = try #require(list.verticalScroller).frame
        #expect(bar.minY == 0)
        #expect(bar.maxY == list.bounds.height - MessageListController.scrollBarMargin)
        // The messages still end above the composer.
        #expect(list.contentInsets.bottom == 84)
    }
}
