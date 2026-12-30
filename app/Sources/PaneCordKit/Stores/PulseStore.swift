import Foundation
import Observation

/// A message that names the account (display name, username or a nickname the user set)
/// without an `@` ping. Message IDs are globally unique, so they identify a row.
public struct PulseMention: Identifiable, Hashable, Codable, Sendable {
    public var channel: Snowflake
    public var message: Snowflake
    public var guild: Snowflake?
    public var authorID: Snowflake
    public var authorName: String
    public var preview: String
    public var isUnread: Bool
    public var id: Snowflake { message }
    public var timestamp: Date { PulseStore.date(of: message) }
}

/// What Pulse knows about one guild channel, collected from live events and opens only.
public struct PulseChannelStat: Hashable, Codable, Sendable {
    /// Bursts of activity (messages more than `burstGap` apart) since the channel was last opened.
    public var burstsSinceOpen = 0
    public var lastEventAt: Date?
    public var opens = 0
    public var lastOpened: Date?
    /// The user said this channel is fine as it is; never suggest muting it again.
    public var muteSuggestionDismissed = false
}

/// What Pulse knows about one person the account talks to in DMs.
public struct PulseContactStat: Hashable, Codable, Sendable {
    public var interactions = 0
    public var lastMessage: Date?
}

/// A conversation that may be waiting on the user, as `AppModel` sees it right now.
public struct PulseWaitingCandidate: Hashable, Sendable {
    public var channel: Snowflake
    public var latestMessage: Snowflake
    public init(channel: Snowflake, latestMessage: Snowflake) {
        self.channel = channel; self.latestMessage = latestMessage
    }
    public var since: Date { PulseStore.date(of: latestMessage) }
}

/// A channel Pulse suggests muting, with the concrete reason it gives.
public struct PulseNoisyChannel: Hashable, Sendable {
    public var channel: Snowflake
    public var bursts: Int
    /// Nil when the channel was never opened since Pulse started collecting.
    public var daysSinceOpened: Int?
}

/// Local-only signals for the Pulse idle screen. Everything is collected from live gateway
/// events and local navigation; nothing is fetched in bulk and nothing leaves the Mac.
@MainActor @Observable
public final class PulseStore {
    public static let key = "PaneCordPulseV1"
    public static let mentionLimit = 100
    public static let burstGap: TimeInterval = 30 * 60
    public static let noisyBurstThreshold = 5
    public static let noisyQuietDays = 14
    public static let fadingDays = 21
    public static let fadingMinInteractions = 3
    nonisolated public static let overdue: TimeInterval = 24 * 60 * 60

    struct State: Codable, Equatable {
        var startedAt: Date
        var nicknames: [String] = []
        var mentions: [PulseMention] = []
        /// Unpinged mentions per week index (see `week(of:)`), for the week-over-week delta.
        var weekly: [Int: Int] = [:]
        var snoozedWaiting: [Snowflake: Date] = [:]
        /// Channel -> the newest message the user dismissed. A newer message resurfaces it.
        var dismissedWaiting: [Snowflake: Snowflake] = [:]
        var channelStats: [Snowflake: PulseChannelStat] = [:]
        var contactStats: [Snowflake: PulseContactStat] = [:]
        var hiddenFadingUsers: Set<Snowflake> = []
    }

    public private(set) var startedAt = Date()
    public private(set) var nicknames: [String] = []
    public private(set) var mentions: [PulseMention] = []
    private(set) var weekly: [Int: Int] = [:]
    public private(set) var snoozedWaiting: [Snowflake: Date] = [:]
    public private(set) var dismissedWaiting: [Snowflake: Snowflake] = [:]
    public private(set) var channelStats: [Snowflake: PulseChannelStat] = [:]
    public private(set) var contactStats: [Snowflake: PulseContactStat] = [:]
    public private(set) var hiddenFadingUsers: Set<Snowflake> = []
    /// The newest incoming DM text per conversation, this session only (never persisted).
    public private(set) var dmPreviews: [Snowflake: String] = [:]

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private(set) var account: Snowflake?
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// `nil` defaults disables persistence, which is how tests keep the real defaults clean.
    public init(defaults: UserDefaults? = nil, clock: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.clock = clock
    }

    static func storageKey(_ account: Snowflake) -> String { "\(key).\(account)" }

    /// Switches to one account's signals, or to none while signed out.
    func activate(account: Snowflake?) {
        guard account != self.account else { return }
        flush()
        self.account = account
        apply(State(startedAt: clock()))
        dmPreviews = [:]
        guard let account else { return }
        if let defaults, let data = defaults.data(forKey: Self.storageKey(account)),
           let decoded = try? JSONDecoder().decode(State.self, from: data) {
            apply(decoded)
        } else {
            save()
        }
    }

    private var state: State {
        State(startedAt: startedAt, nicknames: nicknames, mentions: mentions, weekly: weekly,
              snoozedWaiting: snoozedWaiting, dismissedWaiting: dismissedWaiting, channelStats: channelStats,
              contactStats: contactStats, hiddenFadingUsers: hiddenFadingUsers)
    }

    private func apply(_ state: State) {
        startedAt = state.startedAt; nicknames = state.nicknames
        mentions = Array(state.mentions.prefix(Self.mentionLimit)); weekly = state.weekly
        snoozedWaiting = state.snoozedWaiting; dismissedWaiting = state.dismissedWaiting
        channelStats = state.channelStats; contactStats = state.contactStats
        hiddenFadingUsers = state.hiddenFadingUsers
    }

    /// Live messages arrive in bursts, so recording them coalesces writes for a moment.
    private func scheduleSave() {
        guard defaults != nil, saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes any pending change now.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        save()
    }

    private func save() {
        guard let defaults, let account else { return }
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Self.storageKey(account)) }
    }

    // MARK: Recording

    /// Records one live message from someone else. `names` are the account's display name and
    /// username; configured nicknames are added here. `viewing` is true when the user is
    /// already looking at that channel, so it neither counts as unread noise nor as a mention.
    public func record(_ event: IncomingNotification, names: [String], viewing: Bool) {
        guard event.channel != 0, event.message != 0 else { return }
        let now = clock()
        if event.isDM {
            var stat = contactStats[event.authorID] ?? PulseContactStat()
            stat.interactions += 1
            stat.lastMessage = now
            contactStats[event.authorID] = stat
            dmPreviews[event.channel] = MentionInboxStore.preview(event.content)
            scheduleSave()
            return
        }
        if !viewing {
            var stat = channelStats[event.channel] ?? PulseChannelStat()
            if stat.lastEventAt.map({ now.timeIntervalSince($0) >= Self.burstGap }) ?? true { stat.burstsSinceOpen += 1 }
            stat.lastEventAt = now
            channelStats[event.channel] = stat
        }
        if !viewing, !event.mentionsMe, !mentions.contains(where: { $0.message == event.message }),
           Self.mentionsName(event.content, names: names + nicknames) {
            let entry = PulseMention(channel: event.channel, message: event.message, guild: event.guild,
                                     authorID: event.authorID, authorName: event.authorName,
                                     preview: MentionInboxStore.preview(event.content), isUnread: true)
            let index = mentions.firstIndex { $0.message < entry.message } ?? mentions.count
            mentions.insert(entry, at: index)
            if mentions.count > Self.mentionLimit { mentions.removeLast(mentions.count - Self.mentionLimit) }
            let week = Self.week(of: now)
            weekly[week, default: 0] += 1
            weekly = weekly.filter { $0.key > week - 8 }
        }
        scheduleSave()
    }

    /// The user opened a channel: it is visited, its noise counter restarts and its unpinged
    /// mentions are read.
    public func recordOpen(channel: Snowflake) {
        guard channel != 0 else { return }
        var stat = channelStats[channel] ?? PulseChannelStat()
        stat.opens += 1
        stat.lastOpened = clock()
        stat.burstsSinceOpen = 0
        channelStats[channel] = stat
        markRead(channel: channel, persist: false)
        save()
    }

    /// The user sent a message in a DM: each recipient's contact stat moves forward and the
    /// conversation is no longer waiting.
    public func recordOutgoing(channel: Snowflake, recipients: [Snowflake]) {
        let now = clock()
        for user in recipients where user != 0 {
            var stat = contactStats[user] ?? PulseContactStat()
            stat.interactions += 1
            stat.lastMessage = now
            contactStats[user] = stat
        }
        snoozedWaiting[channel] = nil
        dismissedWaiting[channel] = nil
        save()
    }

    /// What the user opened, the last one first.
    public var lastOpened: [(channel: Snowflake, at: Date)] {
        channelStats.compactMap { channel, stat in stat.lastOpened.map { (channel, $0) } }
            .sorted { ($0.at, $0.channel) > ($1.at, $1.channel) }
    }

    // MARK: Nicknames

    public func addNickname(_ raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= 2, !nicknames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        nicknames.append(name)
        save()
    }

    public func removeNickname(_ name: String) {
        nicknames.removeAll { $0 == name }
        save()
    }

    // MARK: Waiting for you

    public func snooze(channel: Snowflake, for interval: TimeInterval) {
        snoozedWaiting[channel] = clock().addingTimeInterval(interval)
        save()
    }

    public func snooze(channel: Snowflake, until date: Date) {
        snoozedWaiting[channel] = date
        save()
    }

    public func dismissWaiting(channel: Snowflake, latestMessage: Snowflake) {
        dismissedWaiting[channel] = latestMessage
        save()
    }

    /// The candidates still waiting: not snoozed, not dismissed at (or after) their newest
    /// message. Longest-waiting first, since that is the most urgent.
    public func waiting(_ candidates: [PulseWaitingCandidate]) -> [PulseWaitingCandidate] {
        let now = clock()
        return candidates.filter { candidate in
            if let until = snoozedWaiting[candidate.channel], until > now { return false }
            if let dismissed = dismissedWaiting[candidate.channel], dismissed >= candidate.latestMessage { return false }
            return true
        }
        .sorted { $0.latestMessage < $1.latestMessage }
    }

    // MARK: About you

    /// Unread unpinged mentions, newest first, never repeating a channel already listed in
    /// Waiting for you.
    public func aboutYou(excluding waitingChannels: Set<Snowflake>) -> [PulseMention] {
        Self.deduplicated(mentions.filter(\.isUnread), excluding: waitingChannels)
    }

    nonisolated static func deduplicated(_ mentions: [PulseMention], excluding channels: Set<Snowflake>) -> [PulseMention] {
        var seen = Set<Snowflake>()
        return mentions.filter { !channels.contains($0.channel) && seen.insert($0.message).inserted }
    }

    @discardableResult
    public func markRead(channel: Snowflake) -> Bool { markRead(channel: channel, persist: true) }

    @discardableResult
    private func markRead(channel: Snowflake, persist: Bool) -> Bool {
        var changed = false
        for index in mentions.indices where mentions[index].channel == channel && mentions[index].isUnread {
            mentions[index].isUnread = false
            changed = true
        }
        if changed, persist { save() }
        return changed
    }

    public func dismissMention(_ message: Snowflake) {
        mentions.removeAll { $0.message == message }
        save()
    }

    /// Unpinged mentions this week and the change from last week in percent. The delta is nil
    /// when last week had none, since a percentage of zero means nothing.
    public func weeklyTrend() -> (count: Int, delta: Int?) {
        let week = Self.week(of: clock())
        let current = weekly[week] ?? 0
        guard let previous = weekly[week - 1], previous > 0 else { return (current, nil) }
        return (current, Int((Double(current - previous) / Double(previous) * 100).rounded()))
    }

    // MARK: Channels to mute

    /// Unmuted guild channels that keep collecting activity the user never opens.
    public func noisyChannels(unmuted: Set<Snowflake>) -> [PulseNoisyChannel] {
        let now = clock()
        return channelStats.compactMap { id, stat -> PulseNoisyChannel? in
            guard unmuted.contains(id), !stat.muteSuggestionDismissed, stat.burstsSinceOpen >= Self.noisyBurstThreshold else { return nil }
            let days = stat.lastOpened.map { Int(now.timeIntervalSince($0) / 86_400) }
            if let days, days < Self.noisyQuietDays { return nil }
            return PulseNoisyChannel(channel: id, bursts: stat.burstsSinceOpen, daysSinceOpened: days)
        }
        .sorted { ($0.bursts, $1.channel) > ($1.bursts, $0.channel) }
    }

    public func dismissMuteSuggestion(channel: Snowflake) {
        var stat = channelStats[channel] ?? PulseChannelStat()
        stat.muteSuggestionDismissed = true
        channelStats[channel] = stat
        save()
    }

    // MARK: Fading connections

    /// People among `known` (friends and DM contacts) the user used to talk to and who have
    /// been quiet for `fadingDays`. Quietest first.
    public func fading(known: Set<Snowflake>) -> [Snowflake] {
        let now = clock()
        return contactStats.compactMap { user, stat -> (Snowflake, Date)? in
            guard known.contains(user), !hiddenFadingUsers.contains(user), stat.interactions >= Self.fadingMinInteractions,
                  let last = stat.lastMessage, now.timeIntervalSince(last) >= Double(Self.fadingDays) * 86_400 else { return nil }
            return (user, last)
        }
        .sorted { ($0.1, $0.0) < ($1.1, $1.0) }
        .map(\.0)
    }

    public func hideFading(user: Snowflake) {
        hiddenFadingUsers.insert(user)
        save()
    }

    /// True while Pulse has collected for under two weeks, so the screen says so.
    public var isYoung: Bool { clock().timeIntervalSince(startedAt) < 14 * 86_400 }

    // MARK: Pure helpers

    /// Discord snowflakes encode the creation time in the high bits.
    nonisolated static func date(of snowflake: Snowflake) -> Date {
        Date(timeIntervalSince1970: Double((snowflake >> 22) + 1_420_070_400_000) / 1000)
    }

    nonisolated static func week(of date: Date) -> Int { Int((date.timeIntervalSince1970 / 604_800).rounded(.down)) }

    /// Whether `content` names the account as a whole word, case-insensitively. `@name` is a
    /// ping the mention inbox already covers, so it never counts here.
    nonisolated static func mentionsName(_ content: String, names: [String]) -> Bool {
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count >= 2 else { continue }
            let pattern = "(?<![\\p{L}\\p{N}_@])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\p{L}\\p{N}_])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            if regex.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)) != nil { return true }
        }
        return false
    }

    /// One compact relative time for the whole screen: `now`, `12m`, `2h`, `1d`.
    nonisolated static func compactTime(since date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return LocalizedString.string("pulse.time.now") }
        if seconds < 3_600 { return LocalizedString.string("pulse.time.minutes", Int(seconds / 60)) }
        if seconds < 86_400 { return LocalizedString.string("pulse.time.hours", Int(seconds / 3_600)) }
        return LocalizedString.string("pulse.time.days", Int(seconds / 86_400))
    }

    /// Waiting this long earns the amber badge; anything shorter stays plain secondary text.
    nonisolated static func isOverdue(since date: Date, now: Date) -> Bool { now.timeIntervalSince(date) >= overdue }
}
