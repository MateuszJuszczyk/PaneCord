import AppKit
import Testing
@testable import PaneCordKit

@MainActor @Suite struct ChannelStartTests {
    private func bootstrapped() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        return model
    }

    @Test func itStandsAboveAChannelOnlyOnceTheHistoryEnds() async throws {
        let model = await bootstrapped()
        let guild = try #require(model.allGuilds.first).id
        await model.select(scope: .guild(guild))
        let channel = try #require(model.channelsByGuild[guild]?.first { $0.kind == .text })
        await model.select(channel: channel.id)
        let timeline = model.timeline(for: channel.id)
        for _ in 0..<200 where timeline.hasMoreOlder {
            #expect(model.channelStart(timeline) == nil)
            await timeline.loadOlder()
        }
        try #require(!timeline.hasMoreOlder)
        let start = try #require(model.channelStart(timeline))
        #expect(start.name == "#\(channel.name)" && start.kind == .channel(symbol: "number") && start.topic == channel.topic)
    }

    @Test func aConversationNamesThePersonOrTheGroup() async throws {
        let model = await bootstrapped()
        await model.select(scope: .home)
        for isGroup in [false, true] {
            guard let dm = model.privateChannels.first(where: { $0.isGroup == isGroup }) else { continue }
            await model.select(channel: dm.id)
            let timeline = model.timeline(for: dm.id)
            for _ in 0..<200 where timeline.hasMoreOlder { await timeline.loadOlder() }
            let start = try #require(model.channelStart(timeline))
            if isGroup { #expect(start.kind == .group) } else { #expect(start.kind == .direct(try #require(dm.recipients.first))) }
        }
    }

    /// The last page can be empty: the history then ends without any change to the messages.
    @Test func itAppearsWithoutAChangeToTheMessages() throws {
        let controller = MessageListController()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { controller.dismantle(); window.close() }
        window.contentView = controller.scrollView
        let author = User(id: 9, username: "a", displayName: "A", avatarHue: 0)
        let messages = (1...3).map { Message(id: Snowflake($0), channelID: 5, author: author, content: "m\($0)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double($0))) }
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        let items = Timeline.build(messages)
        func update(_ items: [TimelineItem]) {
            controller.update(channelID: 5, items: items, revision: 1, change: .reload, rowContext: context, topInset: 0, bottomInset: 0)
        }
        update(items)
        #expect(controller.tableView.numberOfRows == items.count)
        let start = TimelineItem.start(ChannelStart(channel: 5, kind: .channel(symbol: "number"), name: "#news"))
        update([start] + items)
        #expect(controller.tableView.numberOfRows == items.count + 1)
        #expect(controller.tableView.rect(ofRow: 0).height > 100)
        update([start] + items)
        #expect(controller.tableView.numberOfRows == items.count + 1)
    }
}
