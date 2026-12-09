import Foundation
import Testing
@testable import PaneCordKit

private let fixedNow = Date(timeIntervalSince1970: 1_793_000_000)

@Suite struct SearchQueryParsingTests {
    @Test func parsesFiltersAndFreeText() {
        let q = SearchQuery.parse("glass from:@alice in:#general has:image has:LINK before:2026-11-01 after:2026-10-01 bug")
        #expect(q.text == "glass bug")
        #expect(q.terms == ["glass", "bug"])
        #expect(q.from == ["alice"])
        #expect(q.channels == ["general"])
        #expect(q.has == [.image, .link])
        #expect(q.before == SearchDay(year: 2026, month: 11, day: 1))
        #expect(q.after == SearchDay(year: 2026, month: 10, day: 1))
        #expect(q.filters.count == 6)
    }

    @Test func quotedValuesAndPhrases() {
        let q = SearchQuery.parse(#"from:"Jordan Lee" "liquid glass" sidebar"#)
        #expect(q.from == ["Jordan Lee"])
        #expect(q.terms == ["liquid glass", "sidebar"])
        #expect(q.rawValue == #"from:"Jordan Lee" "liquid glass" sidebar"#)
    }

    @Test func invalidFiltersStayFreeText() {
        let q = SearchQuery.parse("has:video before:2026-02-30 after:yesterday url:x from: in:#")
        #expect(q.filters.isEmpty)
        #expect(q.text == "has:video before:2026-02-30 after:yesterday url:x from: in:#")
    }

    @Test func emptyAndDuplicateHandling() {
        #expect(SearchQuery.parse("   ").isEmpty)
        #expect(!SearchQuery.parse("has:file").isEmpty)
        #expect(SearchQuery.parse("has:file has:file").filters == [.has(.file)])
    }

    @Test func removingAFilterRoundTrips() {
        let q = SearchQuery.parse("from:alice hello in:general")
        let removed = q.removing(.from("alice"))
        #expect(removed.rawValue == "in:general hello")
        #expect(SearchQuery.parse(removed.rawValue) == removed)
    }

    @Test func tightestDateBoundsWin() {
        let q = SearchQuery.parse("before:2026-11-05 before:2026-11-01 after:2026-01-01 after:2026-03-01")
        #expect(q.before?.description == "2026-11-01")
        #expect(q.after?.description == "2026-03-01")
    }

    @Test func suggestionsForKeysAndValues() {
        let alice = User(id: 1, username: "alice", displayName: "Alice Smith", avatarHue: 0)
        let bob = User(id: 2, username: "bob", displayName: "Bob", avatarHue: 0)
        #expect(SearchQuery.suggestions(for: "hello f", users: [], channels: []).map(\.completion) == ["hello from:", "hello filename:"])
        #expect(SearchQuery.suggestions(for: "", users: [], channels: []).map(\.title) == ["from:", "mention:", "has:", "link:", "embed:", "filename:", "ext:", "pinned:", "nsfw:", "slop:", "before:", "after:", "during:", "sort:"])
        #expect(SearchQuery.suggestions(for: "", users: [], channels: ["general"]).contains { $0.title == "in:" })
        #expect(SearchQuery.suggestions(for: "from:al", users: [alice, bob], channels: []).map(\.completion) == ["from:alice "])
        #expect(SearchQuery.suggestions(for: "x in:gen", users: [], channels: ["general", "random"]).map(\.completion) == ["x in:general "])
        #expect(SearchQuery.suggestions(for: "has:im", users: [], channels: []).map(\.completion) == ["has:image "])
        #expect(SearchQuery.suggestions(for: "hello ", users: [], channels: []).count == 14)
        #expect(SearchQuery.suggestions(for: "hello", users: [], channels: []).isEmpty)
    }
}

@Suite struct MockMessageSearchTests {
    private func guildAndChannels(_ client: MockDiscordClient) async throws -> (Guild, [Channel]) {
        let guild = try await client.guilds().first!.allGuilds.first!
        return (guild, try await client.channels(guild: guild.id).filter(\.kind.isMessageable))
    }

    @Test func freeTextMatchesAreNewestFirstAndPaged() async throws {
        let client = MockDiscordClient(now: fixedNow, messagesPerChannel: 200)
        let (guild, _) = try await guildAndChannels(client)
        let page = try await client.searchMessages(SearchQuery.parse("the"), scope: .guild(guild.id))
        #expect(page.totalResults > SearchQuery.pageSize)
        #expect(page.messages.count == SearchQuery.pageSize)
        #expect(page.messages.map(\.id) == page.messages.map(\.id).sorted(by: >))
        #expect(page.messages.allSatisfy { $0.content.lowercased().contains("the") })
        var next = SearchQuery.parse("the"); next.offset = SearchQuery.pageSize
        let second = try await client.searchMessages(next, scope: .guild(guild.id))
        #expect(second.totalResults == page.totalResults)
        #expect(Set(second.messages.map(\.id)).isDisjoint(with: page.messages.map(\.id)))
        #expect(second.messages.first!.id < page.messages.last!.id)
    }

    @Test func filtersNarrowResults() async throws {
        let client = MockDiscordClient(now: fixedNow, messagesPerChannel: 200)
        let (guild, channels) = try await guildAndChannels(client)
        let general = channels.first { $0.name == "general" }!

        let inGeneral = try await client.searchMessages(SearchQuery.parse("in:#general has:image"), scope: .guild(guild.id))
        #expect(inGeneral.totalResults > 0)
        #expect(inGeneral.messages.allSatisfy { $0.channelID == general.id && $0.attachments.contains(where: \.isImage) })

        let links = try await client.searchMessages(SearchQuery.parse("has:link"), scope: .guild(guild.id))
        #expect(links.messages.allSatisfy { $0.content.contains("http") })

        let sample = try await client.messages(channel: general.id, before: nil, limit: 1).first!
        let fromAuthor = try await client.searchMessages(SearchQuery.parse("from:\(sample.author.username)"), scope: .channel(general.id))
        #expect(fromAuthor.totalResults > 0)
        #expect(fromAuthor.messages.allSatisfy { $0.author.id == sample.author.id })
    }

    @Test func dateFiltersUseWholeDays() async throws {
        let client = MockDiscordClient(now: fixedNow, messagesPerChannel: 300)
        let (_, channels) = try await guildAndChannels(client)
        let channel = channels.first { $0.name == "general" }!
        let all = try await client.messages(channel: channel.id, before: nil, limit: 300)
        let calendar = Calendar.current
        let lastDay = calendar.dateComponents([.year, .month, .day], from: all.last!.timestamp)
        let day = SearchDay(year: lastDay.year!, month: lastDay.month!, day: lastDay.day!)!
        let start = day.start(in: calendar)!

        let before = try await client.searchMessages(SearchQuery(filters: [.before(day)]), scope: .channel(channel.id))
        #expect(before.totalResults == all.filter { $0.timestamp < start }.count)

        let firstDay = calendar.dateComponents([.year, .month, .day], from: all.first!.timestamp)
        let early = SearchDay(year: firstDay.year!, month: firstDay.month!, day: firstDay.day!)!
        let nextDay = calendar.date(byAdding: .day, value: 1, to: early.start(in: calendar)!)!
        let after = try await client.searchMessages(SearchQuery(filters: [.after(early)]), scope: .channel(channel.id))
        #expect(after.totalResults == all.filter { $0.timestamp >= nextDay }.count)
    }

    @Test func emptyQueryAndUnknownChannel() async throws {
        let client = MockDiscordClient(now: fixedNow, messagesPerChannel: 20)
        let (guild, _) = try await guildAndChannels(client)
        #expect(try await client.searchMessages(SearchQuery(), scope: .guild(guild.id)).totalResults == 0)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await client.searchMessages(SearchQuery.parse("x"), scope: .channel(42))
        }
    }

    @MainActor @Test func modelLoadsPagesAndCloses() async throws {
        let client = MockDiscordClient(now: fixedNow, messagesPerChannel: 200)
        let model = MessageSearchModel(service: client)
        let guild = try await client.guilds().first!.allGuilds.first!
        model.text = "the"
        await model.submit(scope: .guild(guild.id))
        #expect(model.isPanelVisible)
        #expect(model.phase == .loaded)
        #expect(model.results.count == SearchQuery.pageSize)
        #expect(model.hasMore)
        await model.loadMore()
        #expect(model.results.count == min(2 * SearchQuery.pageSize, model.totalResults))

        model.text = "the from:nobody-at-all"
        await model.submit(scope: .guild(guild.id))
        #expect(model.query.from == ["nobody-at-all"])
        #expect(model.results.isEmpty && model.phase == .loaded)

        #expect(model.remove(.from("nobody-at-all")))
        #expect(model.text == "the")
        await model.load()
        #expect(model.results.count == SearchQuery.pageSize)

        model.close()
        #expect(!model.isPanelVisible && model.phase == .idle)
        model.text = "   "
        await model.submit(scope: .guild(guild.id))
        #expect(!model.isPanelVisible)
    }

    @MainActor @Test func unsupportedClientShowsUnavailable() async {
        struct Bare: DiscordClientService {
            func currentUser() async throws -> User { User(id: 1, username: "a", displayName: "A", avatarHue: 0) }
            func guilds() async throws -> [GuildNode] { [] }
            func channels(guild: Snowflake) async throws -> [Channel] { [] }
            func privateChannels() async throws -> [PrivateChannel] { [] }
            func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
            func members(guild: Snowflake) async throws -> [Member] { [] }
            func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
        }
        let model = MessageSearchModel(service: Bare())
        model.text = "hello"
        await model.submit(scope: .channel(1))
        guard case .failed(_, let unavailable) = model.phase else { Issue.record("expected failure"); return }
        #expect(unavailable)
    }
}
