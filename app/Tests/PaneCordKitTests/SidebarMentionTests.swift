import AppKit
import Foundation
import Testing
@testable import PaneCordKit

private actor MentionFixture: DiscordClientService {
    nonisolated let supportsReadStates = true
    nonisolated let loadsChannelsOnDemand = true
    var mentions: [Snowflake: UInt64] = [:]
    var totals: [Snowflake: Int] = [:]
    var order: [Snowflake] = [21, 20]
    func set(mentions: [Snowflake: UInt64], totals: [Snowflake: Int]) { self.mentions = mentions; self.totals = totals }
    var hold: Snowflake?
    var release: CheckedContinuation<Void, Never>?
    func hold(_ id: Snowflake) { hold = id }
    func letGo() { release?.resume(); release = nil }
    func readStates(ids: [Snowflake]) async throws -> [ChannelReadState] {
        if let hold, ids.contains(hold) { self.hold = nil; await withCheckedContinuation { release = $0 } }
        return ids.map { ChannelReadState(channelID: $0, known: true, acknowledgedID: 10, projectedMentionCount: mentions[$0] ?? 0) }
    }
    func guildMentionCounts() async -> [Snowflake: Int] { totals }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] {
        [.guild(Guild(id: 100, name: "Open", iconHue: 0)), .guild(Guild(id: 200, name: "Not opened", iconHue: 0))]
    }
    func channels(guild: Snowflake) async throws -> [Channel] {
        order.map { Channel(id: $0, guildID: guild, name: "c\($0)", kind: .text, position: 0) }
    }
    func privateChannels() async throws -> [PrivateChannel] {
        var dm = PrivateChannel(id: 2, recipients: []); dm.latestMessageID = 20; return [dm]
    }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@MainActor @Suite struct SidebarMentionTests {
    @Test func pingsReachConversationsChannelsAndServersNotOpenedYet() async throws {
        let service = MentionFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await service.set(mentions: [2: 3, 20: 1], totals: [100: 1, 200: 4])
        await model.bootstrap()
        #expect(model.privateChannels.first?.mentionCount == 3)
        #expect(model.channelsByGuild[100]?.first { $0.id == 20 }?.mentionCount == 1)
        #expect(model.allGuilds.map(\.mentionCount) == [1, 4])
        #expect(model.channelsByGuild[200] == nil, "the second server was never opened")
        #expect(model.allGuilds.last?.hasUnread == true)
        await service.set(mentions: [:], totals: [:])
        await model.refreshReadStates(ids: [2, 20])
        #expect(model.privateChannels.first?.mentionCount == 0)
        #expect(model.allGuilds.map(\.mentionCount) == [0, 0])
        #expect(model.allGuilds.last?.hasUnread == false)
    }

    /// Reading one channel again while another read finishes must not blink its badge.
    @Test func aBadgeStaysWhileItsChannelIsReadAgain() async throws {
        let service = MentionFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await service.set(mentions: [2: 3, 20: 1], totals: [100: 1])
        await model.bootstrap()
        await service.hold(2)
        let slow = Task { await model.refreshReadStates(ids: [2]) }
        while await service.release == nil { await Task.yield() }
        await model.refreshReadStates(ids: [20])
        #expect(model.privateChannels.first?.mentionCount == 3)
        await service.set(mentions: [20: 1], totals: [100: 1])
        await service.letGo()
        await slow.value
        #expect(model.privateChannels.first?.mentionCount == 0)
    }

    /// A ping on screen is about to be marked read, so it is not counted, unless the reader leaves
    /// before that happens.
    @Test func aPingBeingReadIsNotCountedUntilTheReaderLeaves() async throws {
        let service = MentionFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        await model.select(channel: 2)
        model.isInFront = { _ in true }
        func count() -> Int? { model.privateChannels.first?.mentionCount }
        model.updateAutoReadVisibility(channel: 2, message: 20)
        await service.set(mentions: [2: 1], totals: [:])
        await model.refreshReadStates(ids: [2])
        #expect(count() == 0)
        model.updateAutoReadVisibility(channel: 2, message: nil) // Scrolled up.
        #expect(count() == 1)
        model.updateAutoReadVisibility(channel: 2, message: 20)
        await model.refreshReadStates(ids: [2])
        #expect(count() == 0)
        await model.selectFriends()
        #expect(count() == 1)
        // Coming back hides it at once, without waiting for another read of the state.
        await model.select(channel: 2)
        await model.refreshReadStates(ids: [2])
        #expect(count() == 1)
        model.updateAutoReadVisibility(channel: 2, message: 20)
        #expect(count() == 0)
    }

    /// A new list from the core carries no counts; the ones shown stay until they are read again.
    @Test func replacingTheListKeepsItsBadges() async throws {
        let service = MentionFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await service.set(mentions: [20: 2], totals: [100: 2])
        await model.bootstrap()
        await service.hold(20)
        let slow = Task { await model.retryNavigation() }
        while await service.release == nil { await Task.yield() }
        await model.refreshReadStates(ids: [2])
        #expect(model.channelsByGuild[100]?.first { $0.id == 20 }?.mentionCount == 2)
        #expect(model.allGuilds.first?.mentionCount == 2)
        await service.letGo()
        await slow.value
        #expect(model.allGuilds.first?.mentionCount == 2)
    }

    /// Two messages close together slide in one after the other. The end of the first slide says
    /// nothing while the second still moves, or the count of an open channel would flash.
    @Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    func overlappingSlidesReportOnlyAfterTheLastOne() async throws {
        let controller = MessageListController()
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 700, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 600))
        window.contentView = root
        controller.scrollView.frame = root.bounds
        root.addSubview(controller.scrollView)
        defer { controller.dismantle(); window.close() }
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        func show(_ count: Int, _ change: TimelineChange) {
            let messages = (1...count).map {
                Message(id: Snowflake($0), channelID: 9,
                        author: User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0),
                        content: "row \($0)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 600))
            }
            controller.update(channelID: 9, items: Timeline.build(messages), revision: count, change: change,
                              rowContext: context, topInset: 0, bottomInset: 84)
        }
        // The run loop moves the slide; the suspension lets the queued reports through.
        func step() { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004)) }
        func spin(until done: () -> Bool, for seconds: Double) async throws {
            let limit = Date().addingTimeInterval(seconds)
            while !done(), Date() < limit {
                step()
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        show(50, .reload)
        try await spin(until: { false }, for: 0.05)
        show(51, .append(fromMe: false))
        try await spin(until: { false }, for: 0.1)
        // Where the list was each time it reported.
        let clip = controller.scrollView.contentView
        var reports: [CGFloat] = []
        controller.onVisibleNewest = { _, _ in reports.append(clip.bounds.minY) }
        show(52, .append(fromMe: false))
        try await spin(until: { !reports.isEmpty }, for: 3)
        try await spin(until: { false }, for: 0.4)
        #expect(!reports.isEmpty)
        #expect(reports.allSatisfy { abs($0 - clip.bounds.minY) < 1 }, "reported on the way: \(reports) of \(clip.bounds.minY)")
    }
}
