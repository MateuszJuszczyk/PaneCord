import Foundation
import Observation

/// One mention the account received. Message IDs are globally unique, so they
/// identify a row without a channel-qualified key.
public struct MentionInboxEntry: Identifiable, Hashable, Codable, Sendable {
    public var channel: Snowflake
    public var message: Snowflake
    public var guild: Snowflake?
    public var authorID: Snowflake
    public var authorName: String
    public var preview: String
    public var isUnread: Bool
    /// The account was named itself. Nil in rows saved before this was known.
    var isDirect: Bool?
    public var id: Snowflake { message }

    /// Whether the mention is one for everyone or a role, which a muted place keeps quiet about.
    var isForMany: Bool { isDirect.map { !$0 } ?? (preview.contains("@everyone") || preview.contains("@here")) }

    /// Discord snowflakes encode the creation time in the high bits.
    public var timestamp: Date {
        Date(timeIntervalSince1970: Double((message >> 22) + 1_420_070_400_000) / 1000)
    }
}

/// Bounded list of mentions for the inbox panel. The core decides which messages
/// are mention candidates; this store only keeps the newest ones and their read
/// state. DMs are excluded because the sidebar already carries their unread state.
@MainActor @Observable
public final class MentionInboxStore {
    public static let limit = 100
    public static let key = "PaneCordMentionInboxV1"
    public static let previewLimit = 140

    public private(set) var entries: [MentionInboxEntry] = []
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var account: Snowflake?

    // Retain only IDs, never the text of removed mentions. Snowflakes sort by time.
    private struct Exclusions: Codable {
        var through: Snowflake = 0
        var dismissed: Set<Snowflake> = []

        // Optional for stores written before dismissals tracked their channel.
        var legacy: Set<Snowflake>?
        var channels: [Snowflake: Snowflake]?
        var cutoffs: [Snowflake: Snowflake]?

        mutating func dismiss(_ id: Snowflake, channel: Snowflake) {
            dismissed.insert(id)
            if channels == nil { channels = [:] }
            channels?[id] = channel
        }

        @MainActor mutating func compact() {
            let limit = MentionInboxStore.limit
            guard dismissed.count > 2 * limit else { return }
            // Older versions saved up to 200 IDs with no channel. They cannot
            // safely advance a cutoff, so keep them until an explicit clear.
            let unscoped = dismissed.filter { channels?[$0] == nil }
            if !unscoped.isEmpty {
                legacy = Set((legacy ?? []).union(unscoped).sorted(by: >).prefix(2 * limit))
                dismissed.subtract(unscoped)
            }
            guard dismissed.count > 2 * limit else { return }
            var marks = cutoffs ?? [:]
            for id in dismissed.sorted(by: >).dropFirst(limit) {
                dismissed.remove(id)
                guard let channel = channels?.removeValue(forKey: id) else { continue }
                marks[channel] = max(marks[channel] ?? 0, id)
            }
            cutoffs = Dictionary(uniqueKeysWithValues: marks.sorted { $0.value > $1.value }
                .prefix(2 * limit).map { ($0.key, $0.value) })
        }

        func contains(_ id: Snowflake, channel: Snowflake) -> Bool {
            id <= through || legacy?.contains(id) == true || dismissed.contains(id) || id <= (cutoffs?[channel] ?? 0)
        }
    }
    @ObservationIgnored private var exclusions = Exclusions()

    /// `nil` disables persistence, which is how tests keep the real defaults clean.
    /// Nothing loads until `activate(account:)` names the account this store belongs to:
    /// entries are per account, so another account's mentions never show here.
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
    }

    /// The persisted key for one account's inbox.
    static func storageKey(_ account: Snowflake) -> String { "\(key).\(account)" }

    /// Never assign the legacy global history to an unverified owner.
    func activate(account: Snowflake?) {
        guard account != self.account else { return }
        self.account = account
        entries = []
        exclusions = Exclusions()
        guard let account, let defaults else { return }
        if let data = defaults.data(forKey: Self.storageKey(account) + ".excluded"),
           let saved = try? JSONDecoder().decode(Exclusions.self, from: data) {
            exclusions = saved
            exclusions.compact()
            if exclusions.dismissed.count != saved.dismissed.count { saveExclusions() }
        }
        if let data = defaults.data(forKey: Self.storageKey(account)),
           let decoded = try? JSONDecoder().decode([MentionInboxEntry].self, from: data) {
            entries = decoded.prefix(Self.limit).map {
                var row = $0
                row.preview = Self.preview(row.preview)
                return row
            }
            if entries != decoded { save() }
        }
    }

    public var unreadCount: Int { entries.reduce(0) { $0 + ($1.isUnread ? 1 : 0) } }

    /// Records a mention candidate. Non-mentions, DMs, duplicates and what was muted are ignored.
    public func record(_ event: IncomingNotification) {
        guard event.mentionsMe, !event.isQuiet, !event.isDM, event.message != 0, event.channel != 0 else { return }
        guard !exclusions.contains(event.message, channel: event.channel), !entries.contains(where: { $0.message == event.message }) else { return }
        insert(MentionInboxEntry(
            channel: event.channel,
            message: event.message,
            guild: event.guild,
            authorID: event.authorID,
            authorName: event.authorName,
            preview: Self.preview(event.content),
            isUnread: true,
            isDirect: event.mentionsDirectly
        ))
        save()
    }

    /// Adds mentions already present in a loaded timeline as read rows, so history
    /// never inflates the unread badge. A quiet channel only adds those that name the account.
    public func backfill(_ messages: [Message], channel: Snowflake, guild: Snowflake?, isQuiet: Bool = false) {
        var added = false
        for message in messages where message.mentionsMe && message.id != 0 {
            let isDirect = message.mentionRefs.contains { $0.kind == .user && $0.id == account } || message.mentions.contains { $0.id == account }
            if isQuiet, !isDirect { continue }
            guard !exclusions.contains(message.id, channel: channel), !entries.contains(where: { $0.message == message.id }) else { continue }
            insert(MentionInboxEntry(
                channel: channel,
                message: message.id,
                guild: guild,
                authorID: message.author.id,
                authorName: message.author.displayName,
                preview: Self.preview(message.content),
                isUnread: false,
                isDirect: isDirect
            ))
            added = true
        }
        if added { save() }
    }

    /// Apply edits and removals once per session, including channels without a viewer.
    func apply(_ mutations: [ChannelTimeline.Mutation], channel: Snowflake) {
        guard entries.contains(where: { $0.channel == channel }) else { return }
        var rows = entries
        for mutation in mutations {
            switch mutation {
            case .remove(let id):
                rows.removeAll { $0.channel == channel && $0.message == id }
            case .upsert(let message):
                guard let index = rows.firstIndex(where: { $0.channel == channel && $0.message == message.id }) else { continue }
                if message.mentionsMe {
                    rows[index].preview = Self.preview(message.content)
                } else {
                    rows.remove(at: index)
                }
            }
        }
        guard rows != entries else { return }
        entries = rows
        save()
    }

    /// Opening a channel clears its rows. Returns whether anything changed.
    @discardableResult
    public func markRead(channel: Snowflake, through: Snowflake = .max) -> Bool {
        markRead(through: [channel: through])
    }

    @discardableResult
    func markRead(through markers: [Snowflake: Snowflake]) -> Bool {
        var changed = false
        for index in entries.indices where entries[index].isUnread {
            let entry = entries[index]
            guard let marker = markers[entry.channel], entry.message <= marker else { continue }
            entries[index].isUnread = false
            changed = true
        }
        if changed { save() }
        return changed
    }

    @discardableResult
    public func markAllRead() -> Bool {
        guard unreadCount > 0 else { return false }
        for index in entries.indices { entries[index].isUnread = false }
        save()
        return true
    }

    public func dismiss(_ message: Snowflake) {
        guard let index = entries.firstIndex(where: { $0.message == message }) else { return }
        exclusions.dismiss(message, channel: entries[index].channel)
        exclusions.compact()
        saveExclusions()
        entries.remove(at: index)
        save()
    }

    public func clear() {
        exclusions.through = max(exclusions.through, entries.first?.message ?? 0, exclusions.dismissed.max() ?? 0, exclusions.legacy?.max() ?? 0)
        exclusions = Exclusions(through: max(exclusions.through, exclusions.cutoffs?.values.max() ?? 0))
        saveExclusions()
        entries.removeAll()
        save()
    }

    private func saveExclusions() {
        guard let defaults, let account, let data = try? JSONEncoder().encode(exclusions) else { return }
        defaults.set(data, forKey: Self.storageKey(account) + ".excluded")
    }

    func resetForSignOut() {
        exclusions = Exclusions()
        if let account { defaults?.removeObject(forKey: Self.storageKey(account) + ".excluded") }
        entries.removeAll()
        save()
    }

    /// Newest first. A snowflake orders chronologically, so the insert position is
    /// the first row older than the new one. Callers persist once per batch.
    private func insert(_ entry: MentionInboxEntry) {
        let index = entries.firstIndex { $0.message < entry.message } ?? entries.count
        entries.insert(entry, at: index)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    public static func preview(_ content: String) -> String {
        let collapsed = SpoilerParser.preview(content, mayBeTruncated: true)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(collapsed.prefix(previewLimit))
    }

    private func save() {
        guard let defaults, let account else { return }
        if entries.isEmpty {
            defaults.removeObject(forKey: Self.storageKey(account))
            return
        }
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.storageKey(account))
        }
    }
}
