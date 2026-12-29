import Foundation
import Observation

/// A presentation-scoped snapshot. Projection reads are local; searching never performs I/O.
@MainActor @Observable
final class QuickSwitcherIndex {
    struct Entry: Identifiable, Hashable {
        let id: Snowflake
        let guildID: Snowflake?
        let title: String
        let subtitle: String
        let kind: ChannelKind?
        let hasUnread: Bool
        let loweredTitle: String
        let loweredScoped: String
        var isDM: Bool { guildID == nil }

        init(id: Snowflake, guildID: Snowflake?, title: String, subtitle: String, kind: ChannelKind?, hasUnread: Bool) {
            self.id = id
            self.guildID = guildID
            self.title = title
            self.subtitle = subtitle
            self.kind = kind
            self.hasUnread = hasUnread
            self.loweredTitle = title.lowercased()
            self.loweredScoped = (subtitle + " " + title).lowercased()
        }
    }

    private(set) var entries: [Entry] = []
    private(set) var isLoading = false
    private(set) var isPartial = false
    private var generation = 0

    func cancel() { generation += 1; isLoading = false }

    func build(service: any DiscordClientService, guilds: [Guild], cached: [Snowflake: [Channel]], privateChannels: [PrivateChannel]) async {
        generation += 1
        let current = generation
        // A list from the last build stays up while this one replaces it.
        isLoading = entries.isEmpty
        var result: [Entry] = []
        var seen: Set<Snowflake> = []
        var partial = false
        for dm in privateChannels where seen.insert(dm.id).inserted {
            result.append(Entry(id: dm.id, guildID: nil, title: dm.displayName, subtitle: LocalizedString.string("sidebar.title.directMessages"), kind: nil, hasUnread: dm.hasUnread))
        }
        // One FFI read for every guild when the core offers it; the per-guild path below
        // stays as the fallback for services without it.
        if let bulk = await service.quickSwitcherChannels() {
            guard !Task.isCancelled, generation == current else { return }
            let byGuild = Dictionary(grouping: bulk, by: \.guildID)
            for guild in guilds {
                for channel in (cached[guild.id] ?? []) + (byGuild[guild.id] ?? [])
                    where channel.guildID == guild.id && channel.kind.isMessageable && channel.kind != .category {
                    guard seen.insert(channel.id).inserted else { continue }
                    result.append(Entry(id: channel.id, guildID: guild.id, title: channel.name, subtitle: guild.name, kind: channel.kind, hasUnread: channel.hasUnread))
                }
            }
            entries = result
            isPartial = false
            isLoading = false
            return
        }
        for guild in guilds {
            let listing = await service.projectedChannels(guild: guild.id)
            let policy = await service.channelVisibilities(guild: guild.id)
            guard !Task.isCancelled, generation == current else { return }
            // A missing projection is normal for mock services with a complete model cache.
            if let listing {
                if !listing.guildExists || !listing.received || !listing.usable { partial = true }
            } else if cached[guild.id] == nil { partial = true }
            if listing?.guildExists == false { continue }
            let projected = listing.flatMap { $0.guildExists ? $0.channels + $0.threads : nil } ?? []
            // Cached rows carry fresher read state. A denied projection always wins.
            for channel in (cached[guild.id] ?? []) + projected where channel.guildID == guild.id && channel.kind.isMessageable && policy[channel.id] != .denied {
                guard seen.insert(channel.id).inserted else { continue }
                result.append(Entry(id: channel.id, guildID: guild.id, title: channel.name, subtitle: guild.name, kind: channel.kind, hasUnread: channel.hasUnread))
            }
        }
        guard !Task.isCancelled, generation == current else { return }
        entries = result
        isPartial = partial
        isLoading = false
    }

    func matches(_ query: String) -> [Entry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            var unread: [Entry] = []
            var read: [Entry] = []
            unread.reserveCapacity(8)
            read.reserveCapacity(12)
            for entry in entries {
                if entry.hasUnread {
                    if unread.count < 8 { unread.append(entry) }
                } else if read.count < 12 {
                    read.append(entry)
                }
                if unread.count == 8 && read.count == 12 { break }
            }
            return unread + read
        }
        var scored: [(Entry, Int, Int)] = []
        for (index, entry) in entries.enumerated() {
            let titleScore = AppModel.fuzzyScore(q, entry.loweredTitle)
            let scopedScore = AppModel.fuzzyScore(q, entry.loweredScoped)
            guard let score = titleScore.flatMap({ t in scopedScore.map { max(t, $0) } ?? t }) ?? scopedScore else { continue }
            scored.append((entry, score, index))
        }
        return scored.sorted { $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1 }.prefix(30).map(\.0)
    }
}
