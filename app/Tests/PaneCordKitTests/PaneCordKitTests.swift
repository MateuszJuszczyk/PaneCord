import Foundation
import Testing
@testable import PaneCordKit

private let fixedNow = Date(timeIntervalSince1970: 1_793_000_000) // deterministic "now"
private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
private let alice = User(id: 1, username: "alice", displayName: "Alice", avatarHue: 0.1)
private let bob = User(id: 2, username: "bob", displayName: "Bob", avatarHue: 0.5)

private func msg(_ id: Snowflake, _ author: User, _ t: TimeInterval, reply: ReplyPreview? = nil) -> Message {
    Message(id: id, channelID: 9, author: author, content: "m\(id)", timestamp: fixedNow.addingTimeInterval(t), reply: reply)
}

private func firstTextChannel(_ client: MockDiscordClient) async throws -> Snowflake {
    let guild = try await client.guilds().first!.allGuilds.first!
    return try await client.channels(guild: guild.id).first { $0.kind == .text }!.id
}

// MARK: Grouping

@Suite struct GroupingTests {
    @Test func sameAuthorWithinSevenMinutesContinues() {
        #expect(Timeline.continues(msg(1, alice, 0), msg(2, alice, 420), calendar: utc))
        #expect(!Timeline.continues(msg(1, alice, 0), msg(2, alice, 421), calendar: utc))
        #expect(!Timeline.continues(msg(1, alice, 0), msg(2, bob, 10), calendar: utc))
        #expect(!Timeline.continues(nil, msg(2, bob, 10), calendar: utc))
    }

    @Test func repliesAlwaysStartAGroup() {
        let reply = ReplyPreview(messageID: 1, author: bob, excerpt: "x")
        #expect(!Timeline.continues(msg(1, alice, 0), msg(2, alice, 5, reply: reply), calendar: utc))
    }

    @Test func daySeparatorsAndGroupFlags() {
        let start = utc.startOfDay(for: fixedNow).timeIntervalSince(fixedNow)
        let messages = [msg(1, alice, start + 3600), msg(2, alice, start + 3660), msg(3, bob, start + 3700),
                        msg(4, bob, start + 86_400 + 10)] // next day
        let items = Timeline.build(messages, calendar: utc)
        #expect(items.count == 6)
        guard case .day = items[0], case .message(_, true) = items[1], case .message(_, false) = items[2],
              case .message(_, true) = items[3], case .day = items[4], case .message(_, true) = items[5] else {
            Issue.record("unexpected layout \(items)"); return
        }
    }
}

// MARK: Anchor

@Suite struct AnchorTests {
    @Test func anchorSurvivesPrepend() {
        let old = Timeline.build((10...20).map { msg(Snowflake($0), $0 % 2 == 0 ? alice : bob, Double($0) * 60) }, calendar: utc)
        let new = Timeline.build((1...20).map { msg(Snowflake($0), $0 % 2 == 0 ? alice : bob, Double($0) * 60) }, calendar: utc)
        let anchor = ScrollAnchor(itemID: .message(15), offset: 12)
        // 50pt rows: the anchor row must land exactly `offset` below the new origin.
        let oldOrigin = anchor.restoredOrigin(items: old, rowTop: { Double($0) * 50 })!
        let newOrigin = anchor.restoredOrigin(items: new, rowTop: { Double($0) * 50 })!
        let oldIndex = old.firstIndex { $0.id == .message(15) }!, newIndex = new.firstIndex { $0.id == .message(15) }!
        #expect(newIndex - oldIndex == 9)
        #expect(newOrigin - oldOrigin == 9 * 50)
        #expect(Double(newIndex) * 50 - newOrigin == 12)
    }

    @Test func missingAnchorReturnsNil() {
        #expect(ScrollAnchor(itemID: .message(999), offset: 0).restoredOrigin(items: [], rowTop: { _ in 0 }) == nil)
    }
}

// MARK: Paging

@MainActor @Suite struct PagingTests {
    @Test func pagesBackToTheBeginning() async throws {
        let client = MockDiscordClient(now: fixedNow)
        let channel = try await firstTextChannel(client)
        let timeline = ChannelTimeline(channelID: channel, service: client, pageSize: 50, calendar: utc)
        await timeline.loadInitial()
        #expect(timeline.messages.count == 50)
        #expect(timeline.lastChange == .reload)
        var requests = 0
        while timeline.hasMoreOlder {
            let before = timeline.messages.first!.id
            let count = timeline.messages.count
            await timeline.loadOlder()
            requests += 1
            if timeline.messages.count > count {
                #expect(timeline.lastChange == .prepend(count: 50))
                #expect(timeline.messages[50].id == before)
            }
        }
        // 5 full older pages, then one empty page tells us we reached the start
        // (a full page can't know it was the last one; same as Discord's API).
        #expect(requests == 6)
        #expect(timeline.messages.count == 300)
        #expect(Set(timeline.messages.map(\.id)).count == 300)
        #expect(zip(timeline.messages, timeline.messages.dropFirst()).allSatisfy { $0.id < $1.id })
        let revision = timeline.revision
        await timeline.loadOlder() // no-op at the beginning
        #expect(timeline.revision == revision)
    }

    @Test func concurrentLoadOlderIsCoalesced() async throws {
        let client = MockDiscordClient(now: fixedNow, latency: .milliseconds(20))
        let channel = try await firstTextChannel(client)
        let timeline = ChannelTimeline(channelID: channel, service: client, calendar: utc)
        await timeline.loadInitial()
        async let a: Void = timeline.loadOlder()
        async let b: Void = timeline.loadOlder()
        _ = await (a, b)
        #expect(timeline.messages.count == 100)
    }
}

// MARK: Optimistic send

@MainActor @Suite struct SendTests {
    @Test func optimisticSendIsReplacedByServerCopy() async throws {
        let client = MockDiscordClient(now: fixedNow, latency: .milliseconds(50))
        let channel = try await firstTextChannel(client)
        let me = try await client.currentUser()
        let timeline = ChannelTimeline(channelID: channel, service: client, calendar: utc)
        await timeline.loadInitial()
        let task = Task { await timeline.send("  hello world \n", author: me) }
        await Task.yield()
        try await Task.sleep(for: .milliseconds(10))
        #expect(timeline.messages.last?.delivery == .sending)
        #expect(timeline.messages.last?.content == "hello world")
        #expect(timeline.lastChange == .append(fromMe: true))
        #expect(await task.value)
        #expect(timeline.messages.count == 51)
        #expect(timeline.messages.last?.delivery == .sent)
        #expect(timeline.messages.filter { $0.content == "hello world" }.count == 1)
        // The server now has it too.
        let latest = try await client.messages(channel: channel, before: nil, limit: 1)
        #expect(latest.first?.content == "hello world")
    }

    @Test func failedSendCanBeRetried() async throws {
        let client = MockDiscordClient(now: fixedNow)
        let channel = try await firstTextChannel(client)
        let me = try await client.currentUser()
        let timeline = ChannelTimeline(channelID: channel, service: client, calendar: utc)
        await timeline.loadInitial()
        await client.setFailSends(true)
        #expect(await timeline.send("oops", author: me) == false)
        let failed = try #require(timeline.messages.last)
        #expect(failed.delivery == .failed)
        await client.setFailSends(false)
        #expect(await timeline.retry(nonce: failed.nonce!))
        #expect(timeline.messages.last?.delivery == .sent)
        #expect(timeline.messages.filter { $0.content == "oops" }.count == 1)
    }

    @Test func blankMessagesAreIgnored() async throws {
        let client = MockDiscordClient(now: fixedNow)
        let timeline = ChannelTimeline(channelID: try await firstTextChannel(client), service: client)
        await timeline.loadInitial()
        #expect(await timeline.send(" \n ", author: alice) == false)
        #expect(timeline.messages.count == 50)
    }
}

@MainActor @Suite struct MessageMutationTests {
    @Test func editsAndDeletesOnlyOwnMessages() async throws {
        let client = MockDiscordClient(now: fixedNow)
        let channel = try await firstTextChannel(client)
        let me = try await client.currentUser()
        let timeline = ChannelTimeline(channelID: channel, service: client)
        await timeline.loadInitial()
        #expect(await timeline.send("original", author: me))
        let message = try #require(timeline.messages.last)
        #expect(!(await timeline.edit(id: message.id, content: "bad", authorID: me.id + 1)))
        #expect(await timeline.edit(id: message.id, content: "changed", authorID: me.id))
        #expect(timeline.messages.last?.content == "changed")
        #expect(timeline.messages.last?.nonce == message.nonce)
        #expect(!(await timeline.delete(id: message.id, authorID: me.id + 1)))
        #expect(await timeline.delete(id: message.id, authorID: me.id))
        #expect(!timeline.messages.contains { $0.id == message.id })
    }
    @Test func failedOptimisticMessageCanBeDiscarded() async throws {
        let client = MockDiscordClient(now: fixedNow)
        let channel = try await firstTextChannel(client)
        let me = try await client.currentUser()
        let timeline = ChannelTimeline(channelID: channel, service: client)
        await timeline.loadInitial()
        await client.setFailSends(true)
        #expect(!(await timeline.send("failed", author: me)))
        let message = try #require(timeline.messages.last)
        #expect(await timeline.delete(id: message.id, authorID: me.id))
        #expect(!timeline.messages.contains { $0.id == message.id })
    }
    @Test func lateEditPreservesUnrelatedGatewayChanges() async throws {
        let client = MockDiscordClient(now: fixedNow)
        let channel = try await firstTextChannel(client)
        let me = try await client.currentUser()
        let timeline = ChannelTimeline(channelID: channel, service: client)
        await timeline.loadInitial()
        #expect(await timeline.send("original", author: me))
        var message = try #require(timeline.messages.last)
        await client.setLatency(.milliseconds(50))
        let task = Task { await timeline.edit(id: message.id, content: "changed", authorID: me.id) }
        await Task.yield()
        message.author.displayName = "New display name"
        timeline.receive(message)
        #expect(await task.value)
        #expect(timeline.messages.last?.content == "changed")
        #expect(timeline.messages.last?.author.displayName == "New display name")
    }
    @Test func deletionDuringHistoryLoadDoesNotResurrectMessage() async throws {
        let client = MockDiscordClient(now: fixedNow)
        let channel = try await firstTextChannel(client)
        let message = try #require(try await client.messages(channel: channel, before: nil, limit: 1).first)
        let timeline = ChannelTimeline(channelID: channel, service: client)
        timeline.receive(message)
        await client.setLatency(.milliseconds(50))
        let task = Task { await timeline.loadInitial() }
        await Task.yield()
        timeline.remove(id: message.id)
        await task.value
        #expect(!timeline.messages.contains { $0.id == message.id })
    }
    @Test func lateEditDoesNotRestoreDeletedMessage() async throws {
        let client = MockDiscordClient(now: fixedNow)
        let channel = try await firstTextChannel(client)
        let me = try await client.currentUser()
        let timeline = ChannelTimeline(channelID: channel, service: client)
        await timeline.loadInitial()
        #expect(await timeline.send("original", author: me))
        let message = try #require(timeline.messages.last)
        await client.setLatency(.milliseconds(50))
        let task = Task { await timeline.edit(id: message.id, content: "changed", authorID: me.id) }
        await Task.yield()
        timeline.remove(id: message.id)
        #expect(await task.value)
        #expect(!timeline.messages.contains { $0.id == message.id })
    }
}

// MARK: Mock data

@Suite struct MockTests {
    @Test func deterministicAcrossInstances() async throws {
        let a = MockDiscordClient(now: fixedNow), b = MockDiscordClient(now: fixedNow)
        #expect(try await a.guilds() == b.guilds())
        #expect(try await a.privateChannels() == b.privateChannels())
        let channel = try await firstTextChannel(a)
        #expect(try await a.messages(channel: channel, before: nil, limit: 300) == b.messages(channel: channel, before: nil, limit: 300))
        let other = MockDiscordClient(seed: 42, now: fixedNow)
        #expect(try await other.messages(channel: try await firstTextChannel(other), before: nil, limit: 50).map(\.content)
                != a.messages(channel: channel, before: nil, limit: 50).map(\.content))
    }

    @Test func richShape() async throws {
        let client = MockDiscordClient(now: fixedNow)
        let nodes = try await client.guilds()
        #expect(nodes.flatMap(\.allGuilds).count == 8)
        #expect(nodes.contains { if case .folder(let f) = $0 { f.guilds.count == 2 } else { false } })
        #expect(nodes.flatMap(\.allGuilds).contains { $0.mentionCount > 0 })
        #expect(try await client.privateChannels().count == 6)
        let guild = nodes.first!.allGuilds.first!
        let channels = try await client.channels(guild: guild.id)
        #expect(Set(channels.map(\.kind)) == [.category, .text, .announcement, .forum, .voice, .stage])
        #expect(try await client.members(guild: guild.id).count == 40)
        let messages = try await client.messages(channel: try await firstTextChannel(client), before: nil, limit: 300)
        #expect(messages.count == 300)
        let span = messages.last!.timestamp.timeIntervalSince(messages.first!.timestamp)
        #expect(span > 2 * 86_400)
        #expect(messages.contains { $0.content.contains("```") })
        #expect(messages.contains { $0.reply != nil })
        #expect(messages.contains { !$0.reactions.isEmpty })
        #expect(messages.contains { !$0.attachments.isEmpty })
        #expect(messages.contains { !$0.mentions.isEmpty })
        #expect(messages.contains { $0.content.contains("https://") })
        #expect(Set(messages.map(\.author.id)).count > 4)
    }

    @Test func snowflakeRoundTrip() {
        let date = Date(timeIntervalSince1970: 1_700_000_000.123)
        #expect(abs(SnowflakeCodec.date(of: SnowflakeCodec.make(date: date)).timeIntervalSince(date)) < 0.002)
    }
}

// MARK: App model

@MainActor @Suite struct AppModelTests {
    @Test func bootstrapSelectsFirstGuildGeneral() async {
        let model = AppModel(service: MockDiscordClient(now: fixedNow), persistsAppearance: false)
        await model.bootstrap()
        #expect(model.selectedGuild?.name == "PaneCord")
        #expect(model.selectedChannel?.name == "general")
        #expect(model.selectedChannel?.hasUnread == false)
        #expect(model.selectedTimeline?.messages.count == 50)
        #expect(model.currentMembers.count == 40)
    }

    @Test func quickSwitcherFuzzyMatches() async {
        let model = AppModel(service: MockDiscordClient(now: fixedNow), persistsAppearance: false)
        await model.bootstrap()
        #expect(model.switcherEntries(matching: "dvcht").first?.title == "dev-chat")
        #expect(model.switcherEntries(matching: "maya").first?.isDM == true)
        #expect(model.switcherEntries(matching: "zzzz").isEmpty)
    }

    @Test func appearanceDecodingToleratesRemovedValues() throws {
        let legacy = #"{"background":"aurora","accent":"pink","density":"roomy","surfaceOpacity":0.8}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(AppearanceSettings.self, from: legacy)
        #expect(settings.background == .system)
        #expect(settings.accent == .monochrome)
        #expect(settings.density == .roomy)
        #expect(settings.mode == .system)
    }
}
