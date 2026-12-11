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

/// Scripted search backend: pages by offset, one-shot failures, and an optional gate.
private actor SearchStub: DiscordClientService {
    private(set) var calls = 0
    private(set) var offsets: [Int] = []
    private(set) var cancelledBeforeReturn = false
    var pages: [Int: SearchResultsPage]
    private var failOnceAt: Set<Int> = []
    func failOnce(at offset: Int) { failOnceAt.insert(offset) }
    var held = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?
    init(pages: [Int: SearchResultsPage]) { self.pages = pages }
    func waitForCall() async {
        if waiter != nil { return }
        await withCheckedContinuation { entered = $0 }
    }
    func release() { held = false; waiter?.resume(); waiter = nil }
    func searchMessages(_ query: SearchQuery, scope: SearchScope) async throws -> SearchResultsPage {
        calls += 1
        offsets.append(query.offset)
        if held { await withCheckedContinuation { waiter = $0; entered?.resume(); entered = nil } }
        cancelledBeforeReturn = Task.isCancelled
        if failOnceAt.contains(query.offset) {
            failOnceAt.remove(query.offset)
            throw DiscordServiceError.sendFailed("page failed")
        }
        return pages[query.offset] ?? SearchResultsPage(totalResults: 0, messages: [])
    }
    func currentUser() async throws -> User { User(id: 1, username: "a", displayName: "A", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

private func searchHit(_ id: Snowflake) -> Message {
    Message(id: id, channelID: 9, author: User(id: 1, username: "a", displayName: "A", avatarHue: 0),
            content: "hit \(id)", timestamp: Date(timeIntervalSince1970: 1_700_000_000))
}

@MainActor @Suite struct MessageSearchPagingFailureTests {
    @Test func aFailedNextPageKeepsResultsAndRetriesTheSameOffset() async {
        let stub = SearchStub(pages: [
            0: SearchResultsPage(totalResults: 4, messages: [searchHit(4), searchHit(3)]),
            2: SearchResultsPage(totalResults: 4, messages: [searchHit(2), searchHit(1)]),
        ])
        await stub.failOnce(at: 2)
        let model = MessageSearchModel(service: stub)
        model.text = "hit"
        await model.submit(scope: .channel(9))
        #expect(model.results.map(\.id) == [4, 3])
        #expect(model.hasMore)

        await model.loadMore()
        #expect(model.loadMoreError != nil, "the failure is shown under the list")
        #expect(model.results.map(\.id) == [4, 3], "loaded results survive the failed page")
        #expect(model.phase == .loaded)

        await model.loadMore()
        #expect(model.loadMoreError == nil)
        #expect(model.results.map(\.id) == [4, 3, 2, 1])
        #expect(await stub.offsets == [0, 2, 2], "the retry asks for the same offset")
    }

    @Test func closingSearchCancelsTheOutstandingRequestAndRejectsLateResults() async {
        let stub = SearchStub(pages: [0: SearchResultsPage(totalResults: 1, messages: [searchHit(1)])])
        await stub.setHeld(true)
        let model = MessageSearchModel(service: stub)
        model.text = "hit"
        let pending = Task { await model.submit(scope: .channel(9)) }
        await stub.waitForCall()
        model.close()
        await stub.release()
        await pending.value
        #expect(await stub.cancelledBeforeReturn)
        #expect(model.phase == .idle)
        #expect(model.results.isEmpty)
    }

    @Test func concurrentLoadsShareOneRequestForTheGeneration() async {
        let stub = SearchStub(pages: [0: SearchResultsPage(totalResults: 1, messages: [searchHit(1)])])
        await stub.setHeld(true)
        let model = MessageSearchModel(service: stub)
        model.text = "hit"
        #expect(model.begin(scope: .channel(9)))
        let first = Task { await model.load() }
        await stub.waitForCall()
        let second = Task { await model.load() }
        await stub.release()
        await first.value
        await second.value
        #expect(await stub.calls == 1)
        #expect(model.results.map(\.id) == [1])
    }

    @Test func displayedResultsKeepTheirQueryWhileANewerOneLoads() async {
        let stub = SearchStub(pages: [
            0: SearchResultsPage(totalResults: 1, messages: [searchHit(1)]),
        ])
        let model = MessageSearchModel(service: stub)
        model.text = "alpha"
        await model.submit(scope: .channel(9))
        #expect(model.resultsQuery?.terms == ["alpha"])

        await stub.setHeld(true)
        model.text = "beta"
        #expect(model.begin(scope: .channel(9)))
        let pending = Task { await model.load() }
        await stub.waitForCall()
        #expect(model.query.terms == ["beta"])
        #expect(model.resultsQuery?.terms == ["alpha"], "highlights must use the displayed page's query")
        #expect(model.results.map(\.id) == [1])
        await stub.release()
        await pending.value
        #expect(model.resultsQuery?.terms == ["beta"])
    }

    @Test func messageSearchStopsAtTheOffsetLimitAndOnEmptyPages() async {
        for consumed in [0, 25] {
            let stub = SearchStub(pages: [
                0: SearchResultsPage(totalResults: 12_000, messages: [], consumedCount: 9975),
                9975: SearchResultsPage(totalResults: 12_000, messages: [], consumedCount: consumed)
            ])
            let model = MessageSearchModel(service: stub)
            model.text = "hit"
            await model.submit(scope: .channel(9))
            #expect(model.hasMore)
            await model.loadMore()
            await model.loadMore()
            #expect(await stub.offsets == [0, 9975])
            #expect(!model.hasMore && model.needsNarrowerQuery)
        }
    }

    @Test func contextOnlyPagesStillAdvanceTheOffset() async {
        // A page whose groups carry no new rows consumes server groups; paging must
        // move past it by consumedCount, not stall or claim exhaustion.
        let stub = SearchStub(pages: [
            0: SearchResultsPage(totalResults: 5, messages: [searchHit(5)], consumedCount: 3),
            3: SearchResultsPage(totalResults: 5, messages: [], consumedCount: 2),
        ])
        let model = MessageSearchModel(service: stub)
        model.text = "hit"
        await model.submit(scope: .channel(9))
        #expect(model.hasMore)
        await model.loadMore()
        #expect(model.results.map(\.id) == [5])
        #expect(await stub.offsets == [0, 3])
        #expect(model.hasMore == false, "offset reached the total")
    }
}

private extension SearchStub {
    func setHeld(_ value: Bool) { held = value }
}
