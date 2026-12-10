import Foundation

/// One user intent owns the complete asynchronous transition, even if scope changes away and back.
@MainActor enum QuickSwitcherNavigation {
    enum Outcome: Equatable { case opened, unavailable, superseded }
    static func open(_ entry: QuickSwitcherIndex.Entry, model: AppModel, intent: UUID) async -> Outcome {
        func current() -> Bool { !Task.isCancelled && model.navigationIntent == intent }
        guard current() else { return .superseded }
        let scope: SidebarScope = entry.guildID.map { .guild($0) } ?? .home
        // Cross-guild jumps go straight to the entry instead of opening #general first.
        if model.scope != scope { await model.select(scope: scope, preferredChannel: entry.id, intent: intent) }
        guard current(), model.scope == scope else { return .superseded }
        let available: Bool
        if let guild = entry.guildID {
            let listing = await model.service.projectedChannels(guild: guild)
            let policy = await model.service.channelVisibilities(guild: guild)
            guard current(), model.scope == scope else { return .superseded }
            if listing?.threads.contains(where: { $0.id == entry.id }) == true {
                await model.refreshProjectedChannels(guild: guild)
                guard current(), model.scope == scope else { return .superseded }
            }
            available = listing?.guildExists != false && policy[entry.id] != .denied
                && ((model.channelsByGuild[guild] ?? []).contains { $0.id == entry.id }
                    || listing?.threads.contains { $0.id == entry.id } == true)
        } else {
            available = model.privateChannels.contains { $0.id == entry.id }
        }
        guard available else { return .unavailable }
        if model.selectedChannelID != entry.id { await model.select(channel: entry.id, intent: intent) }
        guard current(), model.scope == scope, model.selectedChannelID == entry.id else { return .superseded }
        return .opened
    }
}
