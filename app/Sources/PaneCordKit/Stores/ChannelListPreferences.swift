import Foundation
import Observation

/// The account's own choices about which channels the sidebar lists: channels it removed from
/// the list, servers where muted channels are hidden, and favourite channels and conversations. They live on this Mac, per account;
/// Discord's synchronized opt-in list is a separate, unofficial settings flag this does not use.
@MainActor @Observable
public final class ChannelListPreferences {
    public static let key = "PaneCordChannelListV1"

    /// Channels and categories removed from the list, per server.
    public private(set) var removed: [Snowflake: Set<Snowflake>] = [:]
    /// Servers that hide their muted channels.
    public private(set) var hidingMuted: Set<Snowflake> = []
    /// Channels and conversations kept on top of their list, in the order they were added.
    public private(set) var favourites: [Snowflake] = []

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var account: Snowflake?

    private struct Stored: Codable {
        var removed: [String: [UInt64]] = [:]
        var hidingMuted: [UInt64] = []
        /// Optional, so choices saved before favourites existed still decode.
        var favourites: [UInt64]?
    }

    /// `nil` disables persistence, which is how tests keep the real defaults clean.
    public init(defaults: UserDefaults? = nil) { self.defaults = defaults }

    /// Switches to another account's choices, or to none while signed out.
    func activate(account: Snowflake?) {
        guard account != self.account else { return }
        self.account = account
        removed = [:]
        hidingMuted = []
        favourites = []
        guard let account, let data = defaults?.data(forKey: storageKey(account)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        removed = Dictionary(stored.removed.compactMap { key, ids in UInt64(key).map { ($0, Set(ids)) } },
                             uniquingKeysWith: { first, _ in first })
        hidingMuted = Set(stored.hidingMuted)
        favourites = stored.favourites ?? []
    }

    public func isFavourite(_ channel: Snowflake) -> Bool { favourites.contains(channel) }

    public func setFavourite(_ channel: Snowflake, _ value: Bool) {
        guard value != isFavourite(channel) else { return }
        if value { favourites.append(channel) } else { favourites.removeAll { $0 == channel } }
        save()
    }

    public func isRemoved(_ channel: Snowflake, guild: Snowflake) -> Bool { removed[guild]?.contains(channel) == true }

    public func setRemoved(_ channel: Snowflake, guild: Snowflake, _ value: Bool) {
        if value { removed[guild, default: []].insert(channel) } else { removed[guild]?.remove(channel) }
        if removed[guild]?.isEmpty == true { removed[guild] = nil }
        save()
    }

    /// Lists every channel of the server again.
    public func showAll(guild: Snowflake) {
        guard removed[guild] != nil else { return }
        removed[guild] = nil
        save()
    }

    public func setHidingMuted(_ value: Bool, guild: Snowflake) {
        if value { hidingMuted.insert(guild) } else { hidingMuted.remove(guild) }
        save()
    }

    private func storageKey(_ account: Snowflake) -> String { "\(Self.key).\(account)" }

    private func save() {
        guard let defaults, let account else { return }
        let stored = Stored(removed: Dictionary(uniqueKeysWithValues: removed.map { (String($0.key), $0.value.sorted()) }),
                            hidingMuted: hidingMuted.sorted(), favourites: favourites)
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: storageKey(account)) }
    }
}

extension AppModel {
    /// Channels and categories the sidebar leaves out: the ones removed from the list, the muted
    /// ones where the server hides them, and everything under a hidden category. The open
    /// channel always stays, so the list never hides where the user is.
    func isListed(_ channel: Channel, category: Channel?) -> Bool {
        if channel.id == selectedChannelID { return true }
        let guild = channel.guildID
        for item in [channel] + (category.map { [$0] } ?? []) {
            if channelList.isRemoved(item.id, guild: guild) { return false }
            if channelList.hidingMuted.contains(guild), notificationChoice(guild: guild, channel: item.id).isMuted() { return false }
        }
        return true
    }

    /// The server's favourite channels, in the order they were added.
    func favouriteChannels(guild: Snowflake) -> [Channel] {
        guard !channelList.favourites.isEmpty else { return [] }
        let channels = Dictionary((channelsByGuild[guild] ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return channelList.favourites.compactMap { channels[$0] }.filter { $0.kind != .category }
    }

    /// Conversations split into favourites, in the order they were added, and the rest.
    var favouriteAndOtherConversations: (favourites: [PrivateChannel], others: [PrivateChannel]) {
        let all = acceptedPrivateChannels
        let favourites = channelList.favourites.compactMap { id in all.first { $0.id == id } }
        guard !favourites.isEmpty else { return ([], all) }
        let ids = Set(favourites.map(\.id))
        return (favourites, all.filter { !ids.contains($0.id) })
    }

    /// Whether the server has anything the list could leave out, which is what the menu items
    /// are offered for.
    func hasListableChannels(in guild: Snowflake) -> Bool {
        (channelsByGuild[guild] ?? []).contains { $0.kind != .category && $0.threadKind == nil }
    }
}
