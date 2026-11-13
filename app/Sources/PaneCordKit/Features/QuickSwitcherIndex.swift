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
        var isDM: Bool { guildID == nil }
    }

    private(set) var entries: [Entry] = []
    private(set) var isLoading = false
    private(set) var isPartial = false
    private var generation = 0

    func cancel() { generation += 1; isLoading = false }

    func build(service: any DiscordClientService, guilds: [Guild], cached: [Snowflake: [Channel]], privateChannels: [PrivateChannel]) async {
        generation += 1
        let current = generation
        isLoading = true
        var result: [Entry] = []
        var seen: Set<Snowflake> = []
        var partial = false
        for dm in privateChannels where seen.insert(dm.id).inserted {
            result.append(Entry(id: dm.id, guildID: nil, title: dm.displayName, subtitle: "Direct Messages", kind: nil, hasUnread: dm.hasUnread))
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
        if q.isEmpty { return Array(entries.filter(\.hasUnread).prefix(8) + entries.filter { !$0.hasUnread }.prefix(12)) }
        return entries.enumerated().compactMap { index, entry -> (Entry, Int, Int)? in
            let titleScore = AppModel.fuzzyScore(q, entry.title.lowercased())
            let scopedScore = AppModel.fuzzyScore(q, (entry.subtitle + " " + entry.title).lowercased())
            guard let score = [titleScore, scopedScore].compactMap({ $0 }).max() else { return nil }
            return (entry, score, index)
        }.sorted { $0.1 == $1.1 ? $0.2 < $1.2 : $0.1 > $1.1 }.prefix(30).map(\.0)
    }
}
