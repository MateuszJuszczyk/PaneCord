import Foundation
import Testing
@testable import PaneCordKit

@MainActor
private final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

private func snowflake(at date: Date, sequence: UInt64 = 0) -> Snowflake {
    (UInt64(date.timeIntervalSince1970 * 1000) - 1_420_070_400_000) << 22 | sequence
}

private func event(channel: Snowflake = 10, message: Snowflake, guild: Snowflake? = 1, author: Snowflake = 99,
                   content: String = "hello", mentionsMe: Bool = false, isDM: Bool = false) -> IncomingNotification {
    IncomingNotification(channel: channel, message: message, guild: guild, authorID: author, authorName: "Ada",
                         content: content, mentionsMe: mentionsMe, isDM: isDM)
}

private func suiteDefaults() -> UserDefaults {
    let name = "panecord-pulse-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@MainActor
private func makeStore(_ clock: TestClock, defaults: UserDefaults? = nil, account: Snowflake = 1) -> PulseStore {
    let store = PulseStore(defaults: defaults, clock: { clock.now })
    store.activate(account: account)
    return store
}

@MainActor
@Suite("Pulse")
struct PulseStoreTests {
    // MARK: Name matching

    @Test func matchesNamesCaseInsensitivelyOnWordBoundaries() {
        let names = ["Mateusz", "matt_j"]
        #expect(PulseStore.mentionsName("ask mateusz about it", names: names))
        #expect(PulseStore.mentionsName("MATT_J, you there?", names: names))
        #expect(PulseStore.mentionsName("(Mateusz)", names: names))
        #expect(!PulseStore.mentionsName("Mateuszek is here", names: names))
        #expect(!PulseStore.mentionsName("xmatt_j", names: names))
        #expect(!PulseStore.mentionsName("ping @Mateusz", names: names))
        #expect(!PulseStore.mentionsName("a b c", names: ["a"]))
    }

    @Test func recordsUnpingedMentionsIncludingAliasesButNotPingsOrDMs() {
        let clock = TestClock()
        let store = makeStore(clock)
        store.addNickname("Matti")
        store.record(event(message: snowflake(at: clock.now, sequence: 1), content: "Mateusz knows"), names: ["Mateusz"], viewing: false)
        store.record(event(message: snowflake(at: clock.now, sequence: 2), content: "matti?"), names: ["Mateusz"], viewing: false)
        store.record(event(message: snowflake(at: clock.now, sequence: 3), content: "@Mateusz", mentionsMe: true), names: ["Mateusz"], viewing: false)
        store.record(event(message: snowflake(at: clock.now, sequence: 4), content: "Mateusz in DM", isDM: true), names: ["Mateusz"], viewing: false)
        store.record(event(message: snowflake(at: clock.now, sequence: 5), content: "Mateusz here"), names: ["Mateusz"], viewing: true)
        store.record(event(message: snowflake(at: clock.now, sequence: 5), content: "Mateusz here"), names: ["Mateusz"], viewing: false)
        #expect(store.mentions.map(\.message) == [snowflake(at: clock.now, sequence: 5), snowflake(at: clock.now, sequence: 2),
                                                   snowflake(at: clock.now, sequence: 1)])
    }

    @Test func openingAChannelMarksItsMentionsRead() {
        let clock = TestClock()
        let store = makeStore(clock)
        store.record(event(channel: 10, message: snowflake(at: clock.now), content: "Ada?"), names: ["Ada"], viewing: false)
        store.recordOpen(channel: 10)
        #expect(store.aboutYou(excluding: []).isEmpty)
        #expect(store.mentions.count == 1)
    }

    // MARK: Dedup

    @Test func aboutYouNeverRepeatsAWaitingConversation() {
        let clock = TestClock()
        let store = makeStore(clock)
        store.record(event(channel: 10, message: snowflake(at: clock.now, sequence: 1), content: "Ada"), names: ["Ada"], viewing: false)
        store.record(event(channel: 20, message: snowflake(at: clock.now, sequence: 2), content: "Ada"), names: ["Ada"], viewing: false)
        #expect(store.aboutYou(excluding: [10]).map(\.channel) == [20])
        let duplicate = PulseMention(channel: 30, message: 7, guild: nil, authorID: 1, authorName: "", preview: "", isUnread: true)
        #expect(PulseStore.deduplicated([duplicate, duplicate], excluding: []).count == 1)
    }

    // MARK: Weekly trend

    @Test func weeklyTrendComparesWithLastWeek() {
        let clock = TestClock()
        let store = makeStore(clock)
        for index in 0..<2 {
            store.record(event(message: snowflake(at: clock.now, sequence: UInt64(index)), content: "Ada"), names: ["Ada"], viewing: false)
        }
        #expect(store.weeklyTrend().count == 2)
        #expect(store.weeklyTrend().delta == nil)
        clock.advance(7 * 86_400)
        for index in 0..<3 {
            store.record(event(message: snowflake(at: clock.now, sequence: UInt64(index)), content: "Ada"), names: ["Ada"], viewing: false)
        }
        #expect(store.weeklyTrend().count == 3)
        #expect(store.weeklyTrend().delta == 50)
    }

    // MARK: Waiting for you

    @Test func snoozeExpiresAndDismissResurfacesOnANewerMessage() {
        let clock = TestClock()
        let store = makeStore(clock)
        let first = PulseWaitingCandidate(channel: 5, latestMessage: snowflake(at: clock.now))
        store.snooze(channel: 5, for: 3_600)
        #expect(store.waiting([first]).isEmpty)
        clock.advance(3_601)
        #expect(store.waiting([first]) == [first])

        store.dismissWaiting(channel: 5, latestMessage: first.latestMessage)
        #expect(store.waiting([first]).isEmpty)
        let newer = PulseWaitingCandidate(channel: 5, latestMessage: snowflake(at: clock.now))
        #expect(store.waiting([newer]) == [newer])
    }

    @Test func waitingIsOrderedLongestFirstAndClearedByReplying() {
        let clock = TestClock()
        let store = makeStore(clock)
        let old = PulseWaitingCandidate(channel: 1, latestMessage: snowflake(at: clock.now.addingTimeInterval(-7_200)))
        let recent = PulseWaitingCandidate(channel: 2, latestMessage: snowflake(at: clock.now))
        #expect(store.waiting([recent, old]).map(\.channel) == [1, 2])
        store.dismissWaiting(channel: 2, latestMessage: recent.latestMessage)
        store.recordOutgoing(channel: 2, recipients: [42])
        #expect(store.dismissedWaiting[2] == nil)
        #expect(store.contactStats[42]?.interactions == 1)
    }

    // MARK: Noise

    @Test func noisyChannelsNeedBurstsWhileUnopenedAndRespectDismiss() {
        let clock = TestClock()
        let store = makeStore(clock)
        for _ in 0..<PulseStore.noisyBurstThreshold {
            store.record(event(channel: 10, message: snowflake(at: clock.now)), names: [], viewing: false)
            store.record(event(channel: 10, message: snowflake(at: clock.now, sequence: 1)), names: [], viewing: false)
            clock.advance(PulseStore.burstGap)
        }
        #expect(store.noisyChannels(unmuted: [10]).first?.bursts == PulseStore.noisyBurstThreshold)
        #expect(store.noisyChannels(unmuted: [10]).first?.daysSinceOpened == nil)
        #expect(store.noisyChannels(unmuted: []).isEmpty)

        store.recordOpen(channel: 10)
        #expect(store.noisyChannels(unmuted: [10]).isEmpty)

        clock.advance(Double(PulseStore.noisyQuietDays) * 86_400)
        for _ in 0..<PulseStore.noisyBurstThreshold {
            store.record(event(channel: 10, message: snowflake(at: clock.now)), names: [], viewing: false)
            clock.advance(PulseStore.burstGap)
        }
        #expect(store.noisyChannels(unmuted: [10]).first?.daysSinceOpened == PulseStore.noisyQuietDays)
        store.dismissMuteSuggestion(channel: 10)
        #expect(store.noisyChannels(unmuted: [10]).isEmpty)
    }

    // MARK: Fading

    @Test func fadingConnectionsNeedHistoryAndSilenceAndCanBeHidden() {
        let clock = TestClock()
        let store = makeStore(clock)
        for index in 0..<PulseStore.fadingMinInteractions {
            store.record(event(channel: 3, message: UInt64(index + 1), guild: nil, author: 7, isDM: true), names: [], viewing: false)
        }
        store.record(event(channel: 4, message: 9, guild: nil, author: 8, isDM: true), names: [], viewing: false)
        #expect(store.fading(known: [7, 8]).isEmpty)
        clock.advance(Double(PulseStore.fadingDays) * 86_400)
        #expect(store.fading(known: [7, 8]) == [7])
        #expect(store.fading(known: [8]).isEmpty)
        store.hideFading(user: 7)
        #expect(store.fading(known: [7, 8]).isEmpty)
    }

    // MARK: Accounts

    @Test func accountsAreIsolatedAndPersisted() {
        let clock = TestClock()
        let defaults = suiteDefaults()
        let store = makeStore(clock, defaults: defaults, account: 1)
        store.addNickname("Matti")
        store.record(event(message: snowflake(at: clock.now), content: "Matti"), names: [], viewing: false)
        store.activate(account: 2)
        #expect(store.nicknames.isEmpty)
        #expect(store.mentions.isEmpty)
        store.activate(account: 1)
        #expect(store.nicknames == ["Matti"])
        #expect(store.mentions.count == 1)

        let reloaded = makeStore(clock, defaults: defaults, account: 1)
        #expect(reloaded.nicknames == ["Matti"])
        #expect(reloaded.mentions.count == 1)
    }

    @Test func nicknamesRejectBlanksAndDuplicates() {
        let store = makeStore(TestClock())
        store.addNickname(" Matti ")
        store.addNickname("matti")
        store.addNickname("x")
        #expect(store.nicknames == ["Matti"])
        store.removeNickname("Matti")
        #expect(store.nicknames.isEmpty)
    }

    // MARK: Time

    @Test func compactTimeAndOverdueThreshold() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(PulseStore.compactTime(since: now.addingTimeInterval(-30), now: now) == "now")
        #expect(PulseStore.compactTime(since: now.addingTimeInterval(-12 * 60), now: now) == "12m")
        #expect(PulseStore.compactTime(since: now.addingTimeInterval(-2 * 3_600), now: now) == "2h")
        #expect(PulseStore.compactTime(since: now.addingTimeInterval(-26 * 3_600), now: now) == "1d")
        #expect(PulseStore.compactTime(since: now.addingTimeInterval(60), now: now) == "now")
        #expect(!PulseStore.isOverdue(since: now.addingTimeInterval(-86_399), now: now))
        #expect(PulseStore.isOverdue(since: now.addingTimeInterval(-86_400), now: now))
    }
}

@MainActor @Test func pulseAndFriendsAndChannelsClearEachOther() async throws {
    let service = MockDiscordClient()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.selectPulse()
    #expect(model.showingPulse && !model.showingFriends && model.selectedChannelID == nil)
    await model.selectFriends()
    #expect(model.showingFriends && !model.showingPulse)
    await model.selectPulse()
    #expect(model.showingPulse && !model.showingFriends)
    let guild = try #require(try await service.guilds().first?.allGuilds.first?.id)
    await model.select(scope: .guild(guild))
    #expect(!model.showingPulse)
    await model.selectPulse()
    let channel = try #require(try await service.channels(guild: guild).first { $0.kind == .text }?.id)
    await model.select(channel: channel, loadHistory: false)
    #expect(!model.showingPulse && model.selectedChannelID == channel)
    #expect((model.pulse.channelStats[channel]?.opens ?? 0) >= 1)
}
