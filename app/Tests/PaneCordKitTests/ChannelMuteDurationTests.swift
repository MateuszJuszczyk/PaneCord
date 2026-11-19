import Foundation
import Testing
@testable import PaneCordKit

@Suite struct ChannelMuteDurationTests {
    @Test func everyWindowHasItsOwnTitle() {
        let titles = ChannelMuteDuration.all.map(\.title)
        #expect(titles.count == 5)
        #expect(Set(titles).count == titles.count, "two windows must not read the same")
        #expect(titles.allSatisfy { !$0.isEmpty })
    }

    @Test func theWindowsAreTheFiveDiscordOffers() {
        #expect(ChannelMuteDuration.all.map(\.seconds) == [900, 3_600, 28_800, 86_400, 0])
        #expect(ChannelMuteDuration.untilTurnedBackOn.seconds == 0)
        #expect(ChannelMuteDuration.all.last == ChannelMuteDuration.untilTurnedBackOn)
    }

    @Test func aWindowWithNoEndTimeIsTheForeverOne() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(ChannelMuteDuration.untilTurnedBackOn.window(from: now).endTime == nil)
        let hour = ChannelMuteDuration(id: "3600", seconds: 3_600)
        #expect(hour.window(from: now).endTime == now.addingTimeInterval(3_600))
        #expect(hour.window(from: now).selectedTimeWindow == 3_600)
    }

    @Test func anUnknownWindowFallsBackToSeconds() {
        let odd = ChannelMuteDuration(id: "42", seconds: 42)
        #expect(odd.title.contains("42"), "a window Discord adds later still reads as a number")
    }
}
