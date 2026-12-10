import Foundation

/// What the mock account changed through `NavigationAdminService`, layered over the seeded world.
actor MockNavigationState {
    private var placements: [Snowflake: [Snowflake: ChannelPlacement]] = [:]
    private(set) var pinned: Set<Snowflake> = []
    private(set) var threadFlags: [Snowflake: UInt64] = [:]
    private(set) var forum: [Snowflake: ForumSettings] = [:]
    private(set) var watchedThread: Snowflake?

    func move(guild: Snowflake, _ moved: [ChannelPlacement]) {
        for placement in moved { placements[guild, default: [:]][placement.id] = placement }
    }

    /// The channels with every move the account made applied.
    func arrange(guild: Snowflake, _ channels: [Channel]) -> [Channel] {
        guard let moves = placements[guild] else { return channels }
        return channels.map { channel in
            guard let move = moves[channel.id] else { return channel }
            var arranged = channel
            arranged.position = move.position
            if move.changesParent { arranged.parentID = move.parentID }
            return arranged
        }
    }

    func setPinned(_ thread: Snowflake, _ value: Bool) {
        if value { pinned.insert(thread) } else { pinned.remove(thread) }
    }
    func setFlags(_ thread: Snowflake, _ flags: UInt64) { threadFlags[thread] = flags }
    func settings(_ channel: Snowflake) -> ForumSettings { forum[channel] ?? ForumSettings() }
    func save(_ channel: Snowflake, _ settings: ForumSettings) { forum[channel] = settings }
    func watch(_ thread: Snowflake?) { watchedThread = thread }
}

extension MockDiscordClient {
    /// The mock account owns every server, so nothing outranks it.
    public func guildStanding() async -> [Snowflake: GuildStanding] {
        guard let me = try? await currentUser(), let nodes = try? await guilds() else { return [:] }
        return Dictionary(nodes.flatMap(\.allGuilds).map { ($0.id, GuildStanding(ownerID: me.id, highestRole: Int.max)) },
                          uniquingKeysWith: { first, _ in first })
    }

    public func moveChannels(guild: Snowflake, _ placements: [ChannelPlacement]) async throws {
        try await delay()
        guard guild != 0, !placements.isEmpty else { throw DiscordServiceError.unknownChannel }
        await navigationState.move(guild: guild, placements)
    }

    public func setThreadPinned(_ thread: Snowflake, pinned: Bool) async throws {
        try await delay()
        guard thread != 0 else { throw DiscordServiceError.unknownChannel }
        await navigationState.setPinned(thread, pinned)
    }

    public func updateThreadNotifications(thread: Snowflake, flags: UInt64?, muted: Bool?,
                                          mute: ChannelMuteWindow?) async throws -> UInt64? {
        try await delay()
        guard thread != 0 else { throw DiscordServiceError.unknownChannel }
        if let flags { await navigationState.setFlags(thread, flags) }
        return await navigationState.threadFlags[thread]
    }

    public func forumSettings(channel: Snowflake) async throws -> ForumSettings {
        try await delay()
        return await navigationState.settings(channel)
    }

    public func saveForumSettings(channel: Snowflake, _ settings: ForumSettings) async throws -> ForumSettings {
        try await delay()
        guard settings.defaultThreadSlowmode >= 0, settings.defaultThreadSlowmode <= 21_600,
              (0...2).contains(settings.defaultLayout) else { throw DiscordServiceError.unknownChannel }
        await navigationState.save(channel, settings)
        return settings
    }

    public func watchThreadRoster(_ thread: Snowflake?) async {
        await navigationState.watch(thread)
    }
}
