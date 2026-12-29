import Foundation
import Observation

/// The account's own choices about which channels the sidebar lists: channels it removed from
/// the list, servers where muted channels are hidden, and favourite channels and conversations.
/// They live on this Mac, per account, on top of the list the account keeps in Discord
/// (`NotificationScope.listed` and `hidesMuted`), which PaneCord follows but does not change.
@MainActor @Observable
public final class ChannelListPreferences {
    public static let key = "PaneCordChannelListV1"

    /// Channels and categories removed from the list, per server.
    public private(set) var removed: [Snowflake: Set<Snowflake>] = [:]
    /// Channels and categories listed here although Discord's list leaves them out, per server.
    public private(set) var kept: [Snowflake: Set<Snowflake>] = [:]
    /// Servers that hide their muted channels.
    public private(set) var hidingMuted: Set<Snowflake> = []
    /// Servers that show their muted channels here although Discord hides them.
    public private(set) var showingMuted: Set<Snowflake> = []
    /// Channels and conversations kept on top of their list, in the order they were added.
    public private(set) var favourites: [Snowflake] = []

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var account: Snowflake?

    private struct Stored: Codable {
        var removed: [String: [UInt64]] = [:]
        var hidingMuted: [UInt64] = []
        /// Optional, so choices saved before these existed still decode.
        var favourites: [UInt64]?
        var kept: [String: [UInt64]]?
        var showingMuted: [UInt64]?
    }

    /// `nil` disables persistence, which is how tests keep the real defaults clean.
    public init(defaults: UserDefaults? = nil) { self.defaults = defaults }

    /// Switches to another account's choices, or to none while signed out.
    func activate(account: Snowflake?) {
        guard account != self.account else { return }
        self.account = account
        removed = [:]
        kept = [:]
        hidingMuted = []
        showingMuted = []
        favourites = []
        guard let account, let data = defaults?.data(forKey: storageKey(account)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        func perServer(_ stored: [String: [UInt64]]) -> [Snowflake: Set<Snowflake>] {
            Dictionary(stored.compactMap { key, ids in UInt64(key).map { ($0, Set(ids)) } }, uniquingKeysWith: { first, _ in first })
        }
        removed = perServer(stored.removed)
        kept = perServer(stored.kept ?? [:])
        hidingMuted = Set(stored.hidingMuted)
        showingMuted = Set(stored.showingMuted ?? [])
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
        setListed(value ? false : nil, channels: [channel], guild: guild)
    }

    /// Lists the channels here, leaves them out here, or, with nil, follows Discord's list again.
    func setListed(_ listed: Bool?, channels: [Snowflake], guild: Snowflake) {
        var removed = removed[guild] ?? [], kept = kept[guild] ?? []
        if listed == false { removed.formUnion(channels) } else { removed.subtract(channels) }
        if listed == true { kept.formUnion(channels) } else { kept.subtract(channels) }
        self.removed[guild] = removed.isEmpty ? nil : removed
        self.kept[guild] = kept.isEmpty ? nil : kept
        save()
    }

    /// Lists every channel of the server again.
    public func showAll(guild: Snowflake) {
        guard removed[guild] != nil else { return }
        removed[guild] = nil
        save()
    }

    public func setHidingMuted(_ value: Bool, guild: Snowflake) { setHidingMuted(value, guild: guild, discord: false) }

    /// `discord` is the account's own setting. A choice equal to it follows it from then on.
    func setHidingMuted(_ value: Bool, guild: Snowflake, discord: Bool) {
        if value, !discord { hidingMuted.insert(guild) } else { hidingMuted.remove(guild) }
        if !value, discord { showingMuted.insert(guild) } else { showingMuted.remove(guild) }
        save()
    }

    private func storageKey(_ account: Snowflake) -> String { "\(Self.key).\(account)" }

    private func save() {
        guard let defaults, let account else { return }
        func perServer(_ values: [Snowflake: Set<Snowflake>]) -> [String: [UInt64]] {
            Dictionary(uniqueKeysWithValues: values.map { (String($0.key), $0.value.sorted()) })
        }
        let stored = Stored(removed: perServer(removed), hidingMuted: hidingMuted.sorted(), favourites: favourites,
                            kept: perServer(kept), showingMuted: showingMuted.sorted())
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: storageKey(account)) }
    }
}

extension AppModel {
    /// Channels and categories the sidebar leaves out: the ones removed from the list here or in
    /// Discord, the muted ones where the server hides them, and everything under a hidden
    /// category. The open channel always stays, so the list never hides where the user is, and so
    /// does one with pings that only Discord's choices leave out.
    func isListed(_ channel: Channel, category: Channel?) -> Bool {
        if channel.id == selectedChannelID { return true }
        let guild = channel.guildID
        let isPinged = channel.mentionCount > 0
        let hidesMuted = isPinged ? channelList.hidingMuted.contains(guild) : hidesMutedChannels(guild)
        for item in [channel] + (category.map { [$0] } ?? []) {
            if channelList.isRemoved(item.id, guild: guild) { return false }
            if hidesMuted, notificationChoice(guild: guild, channel: item.id).isMuted() { return false }
        }
        // A category Discord leaves out still heads the channels picked one by one inside it.
        return channel.kind == .category || isPinged || isPicked(channel)
    }

    /// Whether Discord's own list has the channel: picked itself or through its category, or the
    /// server lists everything. A choice to list it on this Mac counts too.
    func isPicked(_ channel: Channel) -> Bool {
        guard let picked = notificationScopes[channel.guildID]?.listed else { return true }
        let kept = channelList.kept[channel.guildID] ?? []
        return [channel.id, channel.parentID].contains { id in id.map { picked.contains($0) || kept.contains($0) } ?? false }
    }

    /// The state of the channel's own switch in "Browse Channels".
    func isSwitchedOn(_ channel: Channel) -> Bool {
        !channelList.isRemoved(channel.id, guild: channel.guildID) && isPicked(channel)
    }

    /// Whether the channel is in the list, here and in Discord, whatever is muted.
    func hasRow(_ channel: Channel) -> Bool {
        isSwitchedOn(channel) && channel.parentID.map { channelList.isRemoved($0, guild: channel.guildID) } != true
    }

    /// Lists a channel or leaves it out on this Mac. A choice that matches Discord's list is not
    /// kept, so the channel goes on following it.
    func setListed(_ channel: Channel, _ listed: Bool) {
        let guild = channel.guildID
        channelList.setListed(nil, channels: [channel.id], guild: guild)
        if isPicked(channel) != listed { channelList.setListed(listed, channels: [channel.id], guild: guild) }
        applyReadStates()
    }

    /// Lists every channel of the server on this Mac.
    func listAllChannels(guild: Snowflake) {
        channelList.showAll(guild: guild)
        let hidden = (channelsByGuild[guild] ?? []).filter { !isPicked($0) }.map(\.id)
        if !hidden.isEmpty { channelList.setListed(true, channels: hidden, guild: guild) }
        applyReadStates()
    }

    func hidesMutedChannels(_ guild: Snowflake) -> Bool {
        if channelList.hidingMuted.contains(guild) { return true }
        return notificationScopes[guild]?.hidesMuted == true && !channelList.showingMuted.contains(guild)
    }

    func setHidesMutedChannels(_ value: Bool, guild: Snowflake) {
        channelList.setHidingMuted(value, guild: guild, discord: notificationScopes[guild]?.hidesMuted == true)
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
