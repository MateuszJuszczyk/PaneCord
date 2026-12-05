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
