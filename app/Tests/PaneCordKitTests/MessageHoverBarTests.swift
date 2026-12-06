import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// The action bar must not be clipped by its row: it floats above the list, straddling the
/// hovered row's top edge, and goes away when the pointer leaves.
extension MessageListTests {
    @Test func hoverBarFloatsAboveTheRowInsteadOfInsideIt() async throws {
        let controller = MessageListController()
        let messages = (1...6).map { id in
            Message(id: Snowflake(id), channelID: 9, author: User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0),
                    content: "row", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id)))
        }
        let context = RowContext(density: .compact, accent: .monochrome, meID: 1, roleColors: [:], displayNames: [:])
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        controller.scrollView.frame = window.contentView!.bounds
        window.contentView!.addSubview(controller.scrollView)
        defer { controller.scrollView.removeFromSuperview() }
        controller.update(channelID: 9, items: Timeline.build(messages), revision: 1, change: .reload,
                          rowContext: context, topInset: 0, bottomInset: 0)
        controller.scrollView.layoutSubtreeIfNeeded()

        func settle(_ seconds: Double = 0.15) async throws { try await Task.sleep(for: .seconds(seconds)) }
        func bar() -> NSView? {
            controller.scrollView.subviews.first { $0 !== controller.scrollView.contentView && $0 is NSHostingView<AnyView> && !$0.isHidden }
        }
        let target = messages[4]
        controller.rowHover(target, inside: true)
        try await settle()
        let host = try #require(bar())
        #expect(!host.isDescendant(of: controller.tableView))
        let row = try #require(Timeline.build(messages).firstIndex { $0.id == .message(target.id) })
        let rowRect = controller.scrollView.convert(controller.tableView.rect(ofRow: row), from: controller.tableView)
        let rowTop = controller.scrollView.isFlipped ? rowRect.minY : rowRect.maxY
        // Straddles the row's top edge, so a short row can't cut it off.
        #expect(host.frame.minY < rowTop && host.frame.maxY > rowTop)
        #expect(host.frame.height > 20 && host.frame.maxX <= rowRect.maxX)

        controller.rowHover(target, inside: false)
        try await settle()
        #expect(bar() == nil)
    }
}
