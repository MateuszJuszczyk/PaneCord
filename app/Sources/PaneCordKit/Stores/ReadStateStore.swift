import Foundation

public struct ChannelReadState: Equatable, Sendable {
    public var channelID: Snowflake
    public var known: Bool
    public var acknowledgedID: Snowflake?
    /// Last server projection; local mention automations are incomplete.
    public var projectedMentionCount: UInt64?
    public init(channelID: Snowflake, known: Bool, acknowledgedID: Snowflake?, projectedMentionCount: UInt64?) {
        self.channelID = channelID; self.known = known; self.acknowledgedID = acknowledgedID
        self.projectedMentionCount = projectedMentionCount
    }
    public func unread(latest: Snowflake?) -> Bool? {
        guard known, let acknowledgedID, let latest else { return nil }
        return latest > acknowledgedID
    }
}

@MainActor
final class ReadStateStore {
    private(set) var states: [Snowflake: ChannelReadState] = [:]
    private var versions: [Snowflake: UInt64] = [:]
    private var epoch: UInt64 = 0
    /// Channels being read again. Their state is missing for a moment, which is not the same as
    /// having nothing unread, so the lists keep what they show until the read ends.
    private(set) var refreshing: Set<Snowflake> = []
    func reset() { epoch += 1; states.removeAll(); versions.removeAll(); refreshing.removeAll() }
    func invalidate(_ ids: Set<Snowflake>) { for id in ids { states.removeValue(forKey: id) } }
    // PaneClient.channel_read_states accepts at most 256 IDs.
    static func batches(_ ids: [Snowflake]) -> [[Snowflake]] {
        stride(from: 0, to: ids.count, by: 256).map { Array(ids[$0..<min($0 + 256, ids.count)]) }
    }

    func refresh(ids: Set<Snowflake>, service: any DiscordClientService) async {
        guard service.supportsReadStates else { return }
        let ordered = ids.sorted()
        let epoch = epoch
        var requestVersions: [Snowflake: UInt64] = [:]
        for id in ordered {
            versions[id, default: 0] += 1
            requestVersions[id] = versions[id]
            states.removeValue(forKey: id)
            refreshing.insert(id)
        }
        defer {
            // A newer read of the same channel ends it instead.
            if self.epoch == epoch { refreshing.subtract(ordered.filter { requestVersions[$0] == versions[$0] }) }
        }
        for chunk in Self.batches(ordered) {
            guard self.epoch == epoch else { return }
            let result = try? await service.readStates(ids: chunk)
            guard self.epoch == epoch else { return }
            guard let result else { continue }
            for state in result where requestVersions[state.channelID] == versions[state.channelID] {
                states[state.channelID] = state
            }
        }
    }
}
