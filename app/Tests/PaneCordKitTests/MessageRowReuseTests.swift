import AppKit
import Testing
@testable import PaneCordKit

@Suite(.serialized) @MainActor struct MessageRowReuseTests {
    /// The table never let go of a row view that had no identifier to be used again by: every row that
    /// was scrolled past stayed in memory.
    @Test func rowsThatWereScrolledPastAreUsedAgain() async throws {
        let author = User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0)
        let messages = (1...300).map {
            Message(id: Snowflake($0), channelID: 9, author: author, content: "row \($0)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 600))
        }
        let controller = MessageListController()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView?.addSubview(controller.scrollView)
        controller.update(channelID: 9, items: Timeline.build(messages), revision: 1, change: .reload,
                          rowContext: RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:]), topInset: 0, bottomInset: 0)
        var rows = Set<ObjectIdentifier>(), kept: [NSView] = [], shown = 0, most = 0
        for step in 0..<30 {
            controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step) * 450))
            controller.scrollView.reflectScrolledClipView(controller.scrollView.contentView)
            window.contentView?.layoutSubtreeIfNeeded()
            await Task.yield()
            var now = 0
            controller.tableView.enumerateAvailableRowViews { view, row in
                now += 1
                // Kept here, so that no new view can have the address of one that is gone.
                if rows.insert(ObjectIdentifier(view)).inserted { kept.append(view) }
                shown = max(shown, row)
            }
            most = max(most, now)
        }
        #expect(shown > 100)
        #expect(rows.count <= 3 * most, "\(rows.count) views for at most \(most) rows at a time")
    }
}
