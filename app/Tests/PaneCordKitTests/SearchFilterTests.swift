import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

private let filterNow = Date(timeIntervalSince1970: 1_793_000_000)

@Suite struct SearchFilterParsingTests {
    @Test func parsesEveryNewTextFilter() {
        let q = SearchQuery.parse("pinned:true mention:@alice link:https://example.com embed:rich filename:report.pdf ext:pdf nsfw:yes slop:3 sort:timestamp")
        #expect(q.pinned == true)
        #expect(q.mention == "alice")
        #expect(q.link == "https://example.com")
        #expect(q.embedType == "rich")
        #expect(q.filename == "report.pdf")
        #expect(q.ext == "pdf")
        #expect(q.includeNSFW == true)
        #expect(q.slop == 3)
        #expect(q.sortBy == .timestamp)
        #expect(q.sortOrder == nil)
        #expect(q.text.isEmpty)
        #expect(q.filters.count == 9)
    }

    @Test func parsesSortDirection() {
        #expect(SearchQuery.parse("sort:asc").sortOrder == .ascending)
        #expect(SearchQuery.parse("sort:desc").sortOrder == .descending)
        #expect(SearchQuery.parse("sort:ascending").sortOrder == .ascending)
        #expect(SearchQuery.parse("sort:descending").sortOrder == .descending)
        #expect(SearchQuery.parse("sort:relevance").sortBy == .relevance)
        #expect(SearchQuery.parse("sort:timestamp sort:asc").filters.count == 2)
    }

    @Test func parsesBooleanSpellings() {
        #expect(SearchQuery.parse("pinned:yes").pinned == true)
        #expect(SearchQuery.parse("pinned:1").pinned == true)
        #expect(SearchQuery.parse("pinned:no").pinned == false)
        #expect(SearchQuery.parse("nsfw:0").includeNSFW == false)
        #expect(SearchQuery.parse("pinned:true pinned:false").pinned == false)
    }

    @Test func malformedValuesStayFreeText() {
        let raw = "pinned:maybe nsfw:perhaps slop:many slop:900 sort:newest mention:@"
        let q = SearchQuery.parse(raw)
        #expect(q.filters.isEmpty)
        #expect(q.text == raw)
        #expect(q.pinned == nil && q.includeNSFW == nil && q.slop == nil && q.sortBy == nil && q.sortOrder == nil && q.mention == nil)
    }

    @Test func existingFiltersStillParse() {
        let q = SearchQuery.parse("glass from:@alice in:#general has:image has:LINK before:2026-11-01 after:2026-10-01 bug")
        #expect(q.text == "glass bug")
        #expect(q.terms == ["glass", "bug"])
        #expect(q.from == ["alice"])
        #expect(q.channels == ["general"])
        #expect(q.has == [.image, .link])
        #expect(q.before == SearchDay(year: 2026, month: 11, day: 1))
        #expect(q.after == SearchDay(year: 2026, month: 10, day: 1))
        #expect(q.filters.count == 6)
        #expect(q.pinned == nil && q.sortBy == nil && q.slop == nil)
    }

    @Test func newFiltersRoundTrip() {
        let q = SearchQuery.parse("pinned:true mention:@alice sort:timestamp sort:asc slop:2 nsfw:false")
        #expect(SearchQuery.parse(q.rawValue) == q)
        #expect(q.rawValue == "pinned:true mention:alice sort:timestamp sort:asc slop:2 nsfw:false")
    }

    @Test func sortFieldAndDirectionUseSeparateSlots() {
        #expect(SearchFilter.sort(.timestamp).key == SearchFilter.sortOrder(.ascending).key)
        #expect(SearchFilter.sort(.timestamp).slot != SearchFilter.sortOrder(.ascending).slot)
        #expect(SearchFilter.pinned(true).slot == "pinned")
    }
}

@Suite struct SearchRequestMappingTests {
    @Test func mapsEveryFilterIntoTheCoreRequest() {
        let query = SearchQuery.parse("hello pinned:true mention:42 link:https://example.com embed:rich filename:report.pdf ext:pdf nsfw:true slop:2 sort:timestamp sort:asc")
        let request = CoreDiscordClient.searchRequest(query, authorIds: [7], channelIds: [9], minId: 100, maxId: 200, mention: 42)
        #expect(request.content == "hello")
        #expect(request.authorIds == [7])
        #expect(request.channelIds == [9])
        #expect(request.has.isEmpty)
        #expect(request.minId == 100)
        #expect(request.maxId == 200)
        #expect(request.offset == 0)
        #expect(request.sortBy == SearchSort.timestamp)
        #expect(request.sortOrder == SortOrder.ascending)
        #expect(request.pinned == true)
        #expect(request.mention == 42)
        #expect(request.link == "https://example.com")
        #expect(request.embedType == "rich")
        #expect(request.attachmentFilename == "report.pdf")
        #expect(request.attachmentExtension == "pdf")
        #expect(request.includeNsfw == true)
        #expect(request.slop == 2)
    }

    @Test func mapsRelevanceAndDescending() {
        let query = SearchQuery.parse("sort:relevance sort:desc")
        let request = CoreDiscordClient.searchRequest(query, authorIds: [], channelIds: [], minId: nil, maxId: nil, mention: nil)
        #expect(request.sortBy == SearchSort.relevance)
        #expect(request.sortOrder == SortOrder.descending)
    }

    @Test func leavesUnsetFiltersNil() {
        let request = CoreDiscordClient.searchRequest(SearchQuery(text: "hi"), authorIds: [], channelIds: [], minId: nil, maxId: nil, mention: nil)
        #expect(request.content == "hi")
        #expect(request.sortBy == nil)
        #expect(request.sortOrder == nil)
        #expect(request.pinned == nil)
        #expect(request.mention == nil)
        #expect(request.link == nil)
        #expect(request.embedType == nil)
        #expect(request.attachmentFilename == nil)
        #expect(request.attachmentExtension == nil)
        #expect(request.includeNsfw == nil)
        #expect(request.slop == nil)
    }

    @Test func keepsExistingFields() {
        let query = SearchQuery.parse("from:alice in:general has:image")
        let request = CoreDiscordClient.searchRequest(query, authorIds: [1], channelIds: [2], minId: nil, maxId: nil, mention: nil)
        #expect(request.authorIds == [1])
        #expect(request.channelIds == [2])
        #expect(request.has == ["image"])
    }
}

@Suite struct MockSearchFilterTests {
    private func guildAndChannels(_ client: MockDiscordClient) async throws -> (Guild, [Channel]) {
        let guild = try await client.guilds().first!.allGuilds.first!
        return (guild, try await client.channels(guild: guild.id).filter(\.kind.isMessageable))
    }

    @Test func pinnedFilterMatchesOnlyPinnedMessages() async throws {
        let client = MockDiscordClient(now: filterNow, messagesPerChannel: 40)
        let (_, channels) = try await guildAndChannels(client)
        let channel = channels.first { $0.name == "general" }!
        let all = try await client.messages(channel: channel.id, before: nil, limit: 40)
        let target = all[all.count / 2]
        try await client.setPin(channel: channel.id, message: target.id, pinned: true)

        let pinned = try await client.searchMessages(SearchQuery(filters: [.pinned(true)]), scope: .channel(channel.id))
        #expect(pinned.totalResults == 1)
        #expect(pinned.messages.map(\.id) == [target.id])

        let unpinned = try await client.searchMessages(SearchQuery(filters: [.pinned(false)]), scope: .channel(channel.id))
        #expect(unpinned.totalResults == all.count - 1)
        #expect(!unpinned.messages.contains { $0.id == target.id })
    }

    @Test func mentionFilterMatchesMentionedUsers() async throws {
        let client = MockDiscordClient(now: filterNow, messagesPerChannel: 300)
        let (_, channels) = try await guildAndChannels(client)
        let channel = channels.first { $0.name == "general" }!
        let all = try await client.messages(channel: channel.id, before: nil, limit: 300)
        guard let sample = all.last(where: { !$0.mentions.isEmpty }) else {
            Issue.record("mock history has no mentions")
            return
        }
        let user = sample.mentions[0]

        let byID = try await client.searchMessages(SearchQuery(filters: [.mention(String(user.id))]), scope: .channel(channel.id))
        #expect(byID.totalResults > 0)
        #expect(byID.messages.first?.id == sample.id)
        #expect(byID.messages.allSatisfy { $0.mentions.contains { $0.id == user.id } })

        let byName = try await client.searchMessages(SearchQuery(filters: [.mention(user.username)]), scope: .channel(channel.id))
        #expect(byName.messages.contains { $0.id == sample.id })
    }

    @Test func sortFieldAndOrderAreHonoured() async throws {
        let client = MockDiscordClient(now: filterNow, messagesPerChannel: 120)
        let (_, channels) = try await guildAndChannels(client)
        let channel = channels.first { $0.name == "general" }!

        let newest = try await client.searchMessages(SearchQuery(filters: [.sort(.timestamp)]), scope: .channel(channel.id))
        #expect(newest.messages.map(\.id) == newest.messages.map(\.id).sorted(by: >))

        let oldest = try await client.searchMessages(SearchQuery(filters: [.sort(.timestamp), .sortOrder(.ascending)]), scope: .channel(channel.id))
        #expect(oldest.messages.map(\.id) == oldest.messages.map(\.id).sorted(by: <))
        #expect(oldest.totalResults == newest.totalResults)
        #expect(oldest.messages.first!.id < newest.messages.first!.id)
    }

    @Test func relevanceRanksByTermCount() async throws {
        let client = MockDiscordClient(now: filterNow, messagesPerChannel: 300)
        let (_, channels) = try await guildAndChannels(client)
        let channel = channels.first { $0.name == "general" }!
        let page = try await client.searchMessages(SearchQuery(text: "the", filters: [.sort(.relevance)]), scope: .channel(channel.id))
        #expect(page.totalResults > 1)
        let counts = page.messages.map { $0.content.lowercased().components(separatedBy: "the").count - 1 }
        #expect(counts == counts.sorted(by: >))
    }

    @Test func ignoredFiltersDoNotFail() async throws {
        let client = MockDiscordClient(now: filterNow, messagesPerChannel: 40)
        let (_, channels) = try await guildAndChannels(client)
        let channel = channels.first { $0.name == "general" }!
        let plain = try await client.searchMessages(SearchQuery(), scope: .channel(channel.id))
        let filtered = try await client.searchMessages(
            SearchQuery(filters: [.link("https://example.com"), .embed("rich"), .filename("a.pdf"), .ext("pdf"), .slop(2), .nsfw(true)]),
            scope: .channel(channel.id))
        #expect(plain.totalResults == 0)
        #expect(filtered.totalResults == 40)
    }
}
