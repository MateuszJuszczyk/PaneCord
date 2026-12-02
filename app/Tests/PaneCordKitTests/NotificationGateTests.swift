import Foundation
import Testing
@testable import PaneCordKit

private func candidate(
    channel: Snowflake = 1,
    message: Snowflake = 2,
    mentionsMe: Bool = false,
    isDM: Bool = false
) -> IncomingNotification {
    IncomingNotification(
        channel: channel, message: message, guild: isDM ? nil : 9, authorID: 7,
        authorName: "Ada", content: "hello", mentionsMe: mentionsMe, isDM: isDM
    )
}

private func gate(
    _ kind: NotificationKind,
    presence: PresenceStatus = .online,
    _ preferences: NotificationPreferences = NotificationPreferences()
) -> NotificationGate {
    NotificationGate(presence: presence, preferences: preferences, kind: kind)
}

struct NotificationGateTests {
    @Test func mentionFollowsItsSwitch() {
        #expect(gate(.mention).decision == NotificationDecision(delivers: true, playsSound: true))
        var off = NotificationPreferences()
        off.notifyOnMention = false
        #expect(gate(.mention, off).decision == .suppressed)
    }

    @Test func directMessageFollowsItsSwitch() {
        #expect(gate(.directMessage).decision.delivers)
        var off = NotificationPreferences()
        off.notifyOnDirectMessage = false
        #expect(gate(.directMessage, off).decision == .suppressed)
    }

    @Test func guildMessageIsOffByDefaultAndFollowsItsSwitch() {
        #expect(gate(.guildMessage).decision == .suppressed)
        var on = NotificationPreferences()
        on.notifyOnGuildMessage = true
        #expect(gate(.guildMessage, on).decision.delivers)
    }

    @Test func doNotDisturbSuppressesEveryKind() {
        let all = NotificationPreferences(
            notifyOnMention: true, notifyOnDirectMessage: true, notifyOnGuildMessage: true,
            notifyWhileDoNotDisturb: false, playSound: true
        )
        for kind in NotificationKind.allCases {
            #expect(gate(kind, presence: .dnd, all).decision == .suppressed, "\(kind) leaked through Do Not Disturb")
        }
    }

    @Test func doNotDisturbOverrideDeliversEveryKind() {
        let override = NotificationPreferences(
            notifyOnMention: true, notifyOnDirectMessage: true, notifyOnGuildMessage: true,
            notifyWhileDoNotDisturb: true, playSound: true
        )
        for kind in NotificationKind.allCases {
            #expect(gate(kind, presence: .dnd, override).decision.delivers, "\(kind) was suppressed under the override")
        }
        // The override re-enables delivery, not a switch the user turned off.
        var mentionOff = override
        mentionOff.notifyOnMention = false
        #expect(gate(.mention, presence: .dnd, mentionOff).decision == .suppressed)
    }

    @Test func otherPresencesDoNotSuppress() {
        for presence in [PresenceStatus.online, .idle, .offline, .unknown] {
            #expect(gate(.mention, presence: presence).decision.delivers, "\(presence) suppressed a mention")
        }
    }

    @Test func soundFollowsItsSwitch() {
        var silent = NotificationPreferences()
        silent.playSound = false
        #expect(gate(.mention, silent).decision == NotificationDecision(delivers: true, playsSound: false))
        #expect(gate(.directMessage, silent).decision.playsSound == false)
        // A suppressed candidate never plays a sound, whatever the switch says.
        #expect(gate(.guildMessage, NotificationPreferences(playSound: true)).decision.playsSound == false)
    }

    @Test func kindComesFromTheEvent() {
        #expect(NotificationKind(candidate(mentionsMe: true)) == .mention)
        #expect(NotificationKind(candidate(isDM: true)) == .directMessage)
        #expect(NotificationKind(candidate(mentionsMe: true, isDM: true)) == .directMessage)
        #expect(NotificationKind(candidate()) == .guildMessage)
    }
}

struct NotificationPreferencesStoreTests {
    private func suite() throws -> (UserDefaults, String) {
        let name = "PaneCord.NotificationGateTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        return (defaults, name)
    }

    @Test func defaultsMatchTheDocumentedValues() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = NotificationPreferencesStore(defaults: defaults).load()
        #expect(preferences.notifyOnMention)
        #expect(preferences.notifyOnDirectMessage)
        #expect(preferences.notifyOnGuildMessage == false)
        #expect(preferences.notifyWhileDoNotDisturb == false)
        #expect(preferences.playSound)
    }

    @Test func preferencesRoundTripThroughTheStore() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let saved = NotificationPreferences(
            notifyOnMention: false, notifyOnDirectMessage: false, notifyOnGuildMessage: true,
            notifyWhileDoNotDisturb: true, playSound: false
        )
        NotificationPreferencesStore(defaults: defaults).save(saved)
        #expect(NotificationPreferencesStore(defaults: defaults).load() == saved)
        // A second store over the same defaults sees the same values, so nothing is cached.
        #expect(NotificationPreferencesStore(defaults: defaults).load() == saved)
    }

    @Test func everySwitchHasItsOwnKey() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = NotificationPreferencesStore(defaults: defaults)
        store.save(NotificationPreferences(notifyOnGuildMessage: true))
        #expect(defaults.object(forKey: NotificationPreferencesStore.guildMessageKey) as? Bool == true)
        #expect(defaults.object(forKey: NotificationPreferencesStore.mentionKey) as? Bool == true)
        #expect(defaults.object(forKey: NotificationPreferencesStore.soundKey) as? Bool == true)
        #expect(defaults.object(forKey: NotificationPreferencesStore.whileDoNotDisturbKey) as? Bool == false)
    }
}

@MainActor
@Suite("Notification delivery wiring")
struct NotificationDeliveryWiringTests {
    private final class Recorder {
        var posted: [Snowflake] = []
        var postedGuild: [Snowflake] = []
        var sounds = 0
    }

    private func delivery(_ recorder: Recorder, appActive: Bool = false, enabled: Bool = true) -> NotificationDelivery {
        NotificationDelivery(
            post: { event, _ in recorder.posted.append(event.message) },
            postGuildMessage: { event in recorder.postedGuild.append(event.message) },
            playSound: { recorder.sounds += 1 },
            appActive: { appActive },
            enabled: { enabled }
        )
    }

    @Test func aSuppressedCandidatePostsNothingAndStaysSilent() {
        let recorder = Recorder()
        let decision = delivery(recorder).deliver(
            candidate(message: 5), selectedChannel: nil, presence: .online,
            preferences: NotificationPreferences()
        )
        #expect(decision == .suppressed)
        #expect(recorder.posted.isEmpty && recorder.postedGuild.isEmpty && recorder.sounds == 0)
    }

    @Test func aDeliveredMentionPostsThroughTheServiceAndPlaysOneSound() {
        let recorder = Recorder()
        let decision = delivery(recorder).deliver(
            candidate(message: 5, mentionsMe: true), selectedChannel: nil, presence: .online,
            preferences: NotificationPreferences()
        )
        #expect(decision == NotificationDecision(delivers: true, playsSound: true))
        #expect(recorder.posted == [5] && recorder.postedGuild.isEmpty)
        #expect(recorder.sounds == 1)
    }

    @Test func aDeliveredGuildMessageUsesTheGuildPath() {
        let recorder = Recorder()
        let preferences = NotificationPreferences(notifyOnGuildMessage: true)
        let decision = delivery(recorder).deliver(
            candidate(message: 6), selectedChannel: nil, presence: .online, preferences: preferences
        )
        #expect(decision.delivers)
        #expect(recorder.postedGuild == [6] && recorder.posted.isEmpty)
        #expect(recorder.sounds == 1)
    }

    @Test func aGuildMessageInTheChannelBeingReadStaysQuietWhileActive() {
        let recorder = Recorder()
        let preferences = NotificationPreferences(notifyOnGuildMessage: true)
        delivery(recorder, appActive: true).deliver(
            candidate(channel: 3, message: 6), selectedChannel: 3, presence: .online,
            preferences: preferences
        )
        #expect(recorder.postedGuild.isEmpty && recorder.sounds == 0)
        // The same message in another channel is delivered.
        delivery(recorder, appActive: true).deliver(
            candidate(channel: 4, message: 7), selectedChannel: 3, presence: .online,
            preferences: preferences
        )
        #expect(recorder.postedGuild == [7])
    }

    @Test func serverSuppressionStopsDesktopPostsAndSoundForLocallyEnabledCandidates() {
        let recorder = Recorder()
        let service = delivery(recorder)
        let preferences = NotificationPreferences(notifyOnGuildMessage: true)
        for mentionsMe in [false, true] {
            var event = candidate(mentionsMe: mentionsMe)
            event.desktopEligible = false
            #expect(service.deliver(event, selectedChannel: nil, presence: .online, preferences: preferences) == .suppressed)
        }
        #expect(recorder.posted.isEmpty && recorder.postedGuild.isEmpty && recorder.sounds == 0)
    }

    @Test func aSilentPreferencePostsWithoutPlayingASound() {
        let recorder = Recorder()
        delivery(recorder).deliver(
            candidate(message: 5, isDM: true), selectedChannel: nil, presence: .online,
            preferences: NotificationPreferences(playSound: false)
        )
        #expect(recorder.posted == [5])
        #expect(recorder.sounds == 0)
    }

    @Test func doNotDisturbStopsTheDeliveryPath() {
        let recorder = Recorder()
        delivery(recorder).deliver(
            candidate(message: 5, isDM: true), selectedChannel: nil, presence: .dnd,
            preferences: NotificationPreferences()
        )
        #expect(recorder.posted.isEmpty && recorder.sounds == 0)
    }

    @Test func theMasterSwitchStopsPostsAndSound() {
        let recorder = Recorder()
        let preferences = NotificationPreferences(notifyOnGuildMessage: true)
        delivery(recorder, enabled: false).deliver(
            candidate(message: 5, mentionsMe: true), selectedChannel: nil, presence: .online,
            preferences: preferences
        )
        delivery(recorder, enabled: false).deliver(
            candidate(message: 6), selectedChannel: nil, presence: .online, preferences: preferences
        )
        #expect(recorder.posted.isEmpty && recorder.postedGuild.isEmpty && recorder.sounds == 0)
    }

    @Test func aMentionInTheChannelBeingReadStaysSilentWhileActive() {
        let recorder = Recorder()
        delivery(recorder, appActive: true).deliver(
            candidate(channel: 3, message: 5, mentionsMe: true), selectedChannel: 3,
            presence: .online, preferences: NotificationPreferences()
        )
        #expect(recorder.sounds == 0)
    }
}
