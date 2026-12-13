import Testing
@testable import PaneCordKit

struct ChannelHistoryTests {
    @Test func backAndForwardWalkTheVisitedChannels() {
        var history = ChannelHistory()
        #expect(!history.canGoBack && !history.canGoForward)
        history.record(1); history.record(2); history.record(3)
        #expect(history.back() == 2)
        #expect(history.back() == 1)
        #expect(history.back() == nil)
        #expect(history.forward() == 2)
        #expect(history.current == 2)
        #expect(history.canGoBack && history.canGoForward)
    }

    @Test func landingOnTheCurrentEntryRecordsNothing() throws {
        var history = ChannelHistory()
        history.record(1); history.record(2)
        let target = history.back()
        // The model records the selection the back step opens; it must not add an entry.
        history.record(try #require(target))
        history.record(1)
        #expect(history.forward() == 2)
        #expect(history.forward() == nil)
    }

    @Test func aNewSelectionDropsTheForwardEntries() {
        var history = ChannelHistory()
        history.record(1); history.record(2); history.record(3)
        _ = history.back(); _ = history.back()
        history.record(4)
        #expect(!history.canGoForward)
        #expect(history.back() == 1)
        #expect(history.back() == nil)
    }

    @Test func historyKeepsTheNewestEntriesUpToTheLimit() {
        var history = ChannelHistory()
        for id in 1...UInt64(ChannelHistory.limit + 10) { history.record(id) }
        var steps = 0
        var oldest: UInt64?
        while let id = history.back() { oldest = id; steps += 1 }
        #expect(steps == ChannelHistory.limit - 1)
        #expect(oldest == 11)
    }
}

@MainActor @Test func backFromFriendsReturnsToTheChannelJustLeft() async throws {
    let service = MockDiscordClient()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    let guild = try #require(try await service.guilds().first?.allGuilds.first?.id)
    await model.select(scope: .guild(guild))
    let channels = try await service.channels(guild: guild).filter { $0.kind == .text }
    let (a, b) = (channels[0].id, channels[1].id)
    await model.select(channel: a, loadHistory: false)
    await model.select(channel: 99999999, loadHistory: false)
    await model.select(channel: b, loadHistory: false)
    await model.selectFriends()
    #expect(model.canNavigateBack)
    await model.goBack()
    #expect(model.selectedChannelID == b)
    await model.goBack()
    #expect(model.selectedChannelID == a)
    await model.goForward()
    #expect(model.selectedChannelID == b)
}
