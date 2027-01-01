import AppKit
import Testing
@testable import PaneCordKit

@Suite(.serialized) @MainActor struct NewestMessageTests {
    private static func message(_ id: Int, by author: Snowflake = 1) -> Message {
        Message(id: Snowflake(id), channelID: 9, author: User(id: author, username: "synthetic", displayName: "Synthetic", avatarHue: 0),
                content: "row \(id)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(id) * 600))
    }

    @Test func theListTellsHowFarTheNewestMessageIsAndGoesBackToIt() async throws {
        let controller = MessageListController()
        defer { controller.dismantle() }
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let list = controller.scrollView
        list.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView?.addSubview(list)
        var heard: [MessageListController.Distance] = []
        controller.onDistance = { heard.append($0) }
        var messages = (1...80).map { Self.message($0) }, revision = 0
        func update(_ change: TimelineChange = .reload) {
            revision += 1
            controller.update(channelID: 9, items: Timeline.build(messages), revision: revision, change: change,
                              rowContext: RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:]), topInset: 0, bottomInset: 84)
            controller.scrollToNewest(request: 7)
            controller.queueVisibilityReport()
        }
        // Reports wait for the end of the pass they are asked for in.
        func settle() async throws { for _ in 0..<3 { try await Task.sleep(for: .milliseconds(5)) } }
        // However busy the computer is.
        func hear(_ count: Int) async throws {
            for _ in 0..<400 where heard.count < count { try await Task.sleep(for: .milliseconds(5)) }
            try await settle()
        }
        func scroll(up distance: CGFloat) {
            list.contentView.scroll(to: NSPoint(x: 0, y: list.contentView.bounds.minY - distance))
            list.reflectScrolledClipView(list.contentView)
        }
        // A list that is made anew does not take an old request for a new one.
        update()
        try await settle()
        #expect(heard.isEmpty && controller.pinnedToBottom)

        scroll(up: 100)
        try await hear(1)
        #expect(heard.last == .init(isAtNewest: false, isFar: false))
        scroll(up: 900)
        try await hear(2)
        #expect(heard.last == .init(isAtNewest: false, isFar: true))
        // Somebody writes: the reader stays where they are.
        messages.append(Self.message(81))
        update(.append(fromMe: false))
        try await settle()
        #expect(heard.last == .init(isAtNewest: false, isFar: true))

        controller.scrollToNewest(request: 8)
        #expect(controller.pinnedToBottom)
        try await hear(3)
        #expect(heard.last == .init())
        #expect(heard.count == 3)
    }

    @Test func onlyWhatOthersSentSinceCounts() {
        let timeline = ChannelTimeline(channelID: 9, service: MockDiscordClient())
        timeline.seedCachedMessages([Self.message(1), Self.message(2, by: 5), Self.message(3), Self.message(4, by: 5), Self.message(5)])
        #expect(timeline.arrivals(after: 1, besides: 5) == 2)
        #expect(timeline.arrivals(after: 5, besides: 5) == 0)
        #expect(timeline.arrivals(after: nil, besides: 5) == 0)
    }
}
