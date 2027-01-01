import Foundation
import Synchronization
import PaneCordCore

/// UI projection of the account data owned and fetched by Rust.
public actor CoreDiscordClient: DiscordClientService, AccountGIFFavoritesService {
    public nonisolated let loadsChannelsOnDemand = true
    public nonisolated let supportsReadStates = true
    public func guildMentionCounts() async -> [Snowflake: Int] {
        Dictionary(client.guildMentionCounts().map { ($0.guild, Int(clamping: $0.count)) }, uniquingKeysWith: +)
    }
    public func readStates(ids: [Snowflake]) async throws -> [ChannelReadState] {
        try client.channelReadStates(ids: ids).map { ChannelReadState(channelID: $0.channelId, known: $0.known, acknowledgedID: $0.lastMessageId, projectedMentionCount: $0.mentionCount) }
    }
    public func acknowledge(channel: Snowflake, message: Snowflake) async throws {
        try await client.acknowledgeMessage(channel: channel, message: message)
    }
    public func markUnread(channel: Snowflake, cursor: Snowflake, mentionCount: Int) async throws {
        try await client.markUnread(channel: channel, cursor: cursor, mentionCount: UInt32(clamping: max(0, mentionCount)))
    }
    public func acknowledgeBulk(_ states: [(channel: Snowflake, message: Snowflake)]) async throws -> Int {
        guard !states.isEmpty else { return 0 }
        let inputs = states.map { ReadStateInput(channelId: $0.channel, messageId: $0.message) }
        return Int(clamping: try await client.acknowledgeBulk(states: inputs))
    }
    public nonisolated let client: PaneClient
    // Rust replaces the typing generation on open and forgets the message cache
    // on close. Serialize both transitions with the window selections, including
    // synchronous registry teardown while an activation is queued.
    private struct Selection: Sendable {
        var channel: Snowflake?
        var visible = true
        var active: Snowflake? { visible ? channel : nil }
    }
    private final class Subscriptions: Sendable {
        let windows = Mutex<[UUID: Selection]>([:])
    }
    private nonisolated let subscriptions: Subscriptions
    private nonisolated let window = UUID()

    public init(client: PaneClient) {
        self.client = client
        subscriptions = Subscriptions()
        client.enableNarrowAccountChanges()
        subscriptions.windows.withLock { $0[window] = Selection() }
    }

    private init(sharing primary: CoreDiscordClient) {
        client = primary.client
        subscriptions = primary.subscriptions
        subscriptions.windows.withLock { $0[window] = Selection() }
    }

    nonisolated func windowClient() -> CoreDiscordClient { CoreDiscordClient(sharing: self) }

    private nonisolated func updateSelection(_ change: (inout Selection?) -> Void) {
        subscriptions.windows.withLock { windows in
            guard let previous = windows.removeValue(forKey: window) else { return }
            var next: Selection? = previous
            change(&next)
            if previous.active != next?.active {
                if let old = previous.active, !windows.values.contains(where: { $0.active == old }) {
                    client.closeChannel(channel: old)
                }
                if let new = next?.active, !windows.values.contains(where: { $0.active == new }) {
                    client.openChannel(channel: new)
                }
            }
            windows[window] = next
        }
    }

    public func activate(channel: Snowflake?) async {
        guard !Task.isCancelled else { return }
        updateSelection { $0?.channel = channel }
    }

    nonisolated func setWindowVisible(_ visible: Bool) { updateSelection { $0?.visible = visible } }
    nonisolated func releaseWindow() { updateSelection { $0 = nil } }
    deinit { releaseWindow() }

    public func currentUser() async throws -> User {
        if let cached = client.accountProjection().user, cached.username != "Unknown user" { return Self.user(cached) }
        return Self.user(try await client.accountUser())
    }
    public func modifyCurrentUser(username: String?, globalName: String?, avatar: String?, clearAvatar: Bool) async throws -> User {
        guard username != nil || globalName != nil || avatar != nil || clearAvatar else {
            throw DiscordServiceError.sendFailed("empty profile patch")
        }
        guard !(avatar != nil && clearAvatar) else { throw DiscordServiceError.sendFailed("avatar and clearAvatar") }
        return Self.user(try await client.modifyCurrentUser(username: username, globalName: globalName,
                                                            avatar: avatar, clearAvatar: clearAvatar))
    }
    public func accountProfile(user: Snowflake, patch: AccountProfilePatch?) async throws -> AccountProfileDetails {
        let input = patch.map { patch in
            AccountProfilePatchView(bio: patch.bio, pronouns: patch.pronouns,
                                    accentColor: patch.accentColor.map { change in
                switch change {
                case .set(let rgb): .set(rgb: rgb)
                case .clear: .clear
                }
            })
        }
        let result = try await client.accountProfile(user: user, patch: input)
        return AccountProfileDetails(bio: result.bio, pronouns: result.pronouns,
                                     accentColor: result.accentColor, canEditAccentColor: result.canEditAccentColor,
                                     bannerURL: result.bannerUrl.flatMap(URL.init(string:)))
    }
    public func modifyUserSettings(_ patch: AccountSettingsPatch) async throws {
        guard !patch.isEmpty else { throw DiscordServiceError.sendFailed("empty settings patch") }
        try await client.modifyUserSettings(patch: UserSettingsPatch(
            status: patch.status?.rawValue, customStatusText: patch.customStatusText,
            customStatusEmoji: patch.customStatusEmoji, clearCustomStatus: patch.clearCustomStatus,
            theme: patch.theme, locale: patch.locale, messageDisplayCompact: patch.messageDisplayCompact,
            inlineAttachmentMedia: patch.inlineAttachmentMedia, renderEmbeds: patch.renderEmbeds,
            gifAutoPlay: patch.gifAutoPlay, animateEmoji: patch.animateEmoji,
            explicitContentFilter: patch.explicitContentFilter,
            friendSourceFlags: patch.friendSourceFlags.map {
                FriendSourceFlagsView(all: $0.all, mutualGuilds: $0.mutualGuilds,
                                      mutualFriends: $0.mutualFriends)
            },
            defaultGuildsRestricted: patch.defaultGuildsRestricted,
            restrictedGuilds: patch.restrictedGuilds,
            allowAccessibilityDetection: patch.allowAccessibilityDetection,
            detectPlatformAccounts: patch.detectPlatformAccounts,
            passwordless: patch.passwordless, contactSyncEnabled: patch.contactSyncEnabled,
            activityJoiningRestricted: patch.activityJoiningRestricted,
            viewNsfwGuilds: patch.viewNsfwGuilds, viewNsfwCommands: patch.viewNsfwCommands,
            developerMode: patch.developerMode, disableGamesTab: patch.disableGamesTab,
            enableTtsCommand: patch.enableTtsCommand,
            streamNotificationsEnabled: patch.streamNotificationsEnabled,
            showCurrentGame: patch.showCurrentGame))
    }
    public func guilds() async throws -> [GuildNode] { Self.guilds(client.accountProjection()) }
    public func activeSessions() async throws -> [ActiveSession] {
        try await client.activeSessions().map(Self.activeSession)
    }
    public func revokeSession(_ session: String) async throws {
        guard !session.isEmpty else { throw DiscordServiceError.unknownChannel }
        try await client.revokeSession(session: session)
    }
    public func authorizedApplications() async throws -> [AuthorizedApplication] {
        try await client.authorizedApplications().map(Self.authorizedApplication)
    }
    public func revokeAuthorizedApplication(_ application: Snowflake) async throws {
        guard application != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.revokeAuthorizedApplication(id: application)
    }
    nonisolated static func activeSession(_ view: ActiveSessionView) -> ActiveSession {
        ActiveSession(id: view.id, client: view.clientInfo?.client ?? "",
                      os: view.clientInfo?.os ?? "", platform: view.clientInfo?.platform ?? "",
                      location: view.clientInfo?.location ?? "", isCurrent: view.current)
    }
    nonisolated static func authorizedApplication(_ view: AuthorizedApplicationView) -> AuthorizedApplication {
        AuthorizedApplication(id: view.id, name: view.name, icon: view.icon,
                              description: view.description, scopes: view.scopes, isBot: view.isBot)
    }
    public func accountPresentation() async -> AccountPresentation? {
        let snapshot = client.accountProjection()
        return AccountPresentation(user: snapshot.user.map(Self.user), guilds: Self.guilds(snapshot),
                                   privateChannels: Self.privateChannels(snapshot),
                                   userSettings: Self.userSettings(snapshot))
    }
    public func userSettings() async -> UserSettings? { Self.userSettings(client.accountProjection()) }
    public func knownUsers(ids: [Snowflake]) async -> [User] { client.projectedUsers(ids: ids).map(Self.user) }
    nonisolated static func guilds(_ snapshot: AccountProjection) -> [GuildNode] {
        let guilds = Dictionary(uniqueKeysWithValues: snapshot.guilds.map {
            ($0.id, Guild(id: $0.id, name: $0.name, iconHue: 0, iconURL: $0.iconUrl.flatMap(URL.init(string:))))
        })
        var seen: Set<Snowflake> = []
        var nodes: [GuildNode] = []
        for folder in snapshot.folders {
            let entries = folder.guildIds.compactMap { id -> Guild? in
                guard !seen.contains(id), let guild = guilds[id] else { return nil }
                seen.insert(id); return guild
            }
            guard !entries.isEmpty else { continue }
            if let id = folder.id {
                nodes.append(.folder(GuildFolder(id: id, name: folder.name ?? entries.map(\.name).joined(separator: ", "), hue: 0, guilds: entries, color: folder.color)))
            } else { nodes += entries.map(GuildNode.guild) }
        }
        nodes += snapshot.guilds.compactMap { seen.contains($0.id) ? nil : guilds[$0.id].map(GuildNode.guild) }
        return nodes
    }
    nonisolated static func privateChannels(_ snapshot: AccountProjection) -> [PrivateChannel] {
        privateChannels(snapshot.privateChannels)
    }
    nonisolated static func privateChannels(_ channels: [AccountChannel]) -> [PrivateChannel] {
        channels.map { c in
            var result = PrivateChannel(id: c.id, recipients: c.recipients.map(Self.user), name: c.name.isEmpty ? nil : c.name,
                                        isGroup: c.kind == 3, iconURL: c.iconUrl.flatMap(httpsURL),
                                        isMessageRequest: c.isMessageRequest)
            result.latestMessageID = c.lastMessageId
            return result
        }
    }
    public func channelVisibilities(guild: Snowflake) async -> [Snowflake: ChannelVisibilityState] {
        Self.visibilityPolicy(client.guildChannelVisibilities(guild: guild) ?? [])
    }
    public func manageableChannels(guild: Snowflake) async -> Set<Snowflake> {
        Set(client.guildManageableChannels(guild: guild) ?? [])
    }
    public func accountPremiumType() async -> Int? { client.accountPremiumType().map(Int.init) }
    public func nitroBoostsStatus() async -> NitroBoostsStatus? {
        let value = client.nitroBoostsStatus()
        return NitroBoostsStatus(
            premiumType: value.premiumType.map(Int.init),
            servers: value.guilds.map {
                .init(id: $0.id, name: $0.name, tier: $0.premiumTier.map(Int.init),
                      boosts: $0.premiumSubscriptionCount.map(Int.init))
            })
    }
    public func channelPermission(channel: Snowflake, flag: PermissionFlag) async -> ChannelVisibilityState {
        guard channel != 0 else { return .unknown }
        switch client.channelPermission(channel: channel, bit: flag.bit) {
        case .allowed: return .allowed
        case .denied: return .denied
        case .unknown: return .unknown
        }
    }
    nonisolated static func visibilityPolicy(_ entries: [ChannelVisibilityEntry]) -> [Snowflake: ChannelVisibilityState] {
        entries.reduce(into: [:]) { result, entry in
            switch entry.visibility {
            case .allowed: result[entry.channelId] = .allowed
            case .denied: result[entry.channelId] = .denied
            case .unknown: result[entry.channelId] = .unknown
            }
        }
    }
    /// Every guild's switcher-relevant channels in one FFI call.
    public func quickSwitcherChannels() async -> [Channel]? {
        client.quickSwitcherChannels().compactMap { value -> Channel? in
            guard value.visibility != .denied, let raw = value.kind, let name = value.name, !name.isEmpty else { return nil }
            let kind: ChannelKind
            switch raw {
            case 0, 10, 11, 12: kind = .text
            case 5: kind = .announcement
            case 15: kind = .forum
            case 16: kind = .media
            case 2: kind = .voice
            case 13: kind = .stage
            default: return nil
            }
            var channel = Channel(id: value.channelId, guildID: value.guildId, name: name, kind: kind, parentID: value.parentId,
                                  position: value.position.map { Int(clamping: $0) } ?? Int.max, topic: value.topic)
            channel.threadKind = ThreadChannelKind(rawValue: UInt32(clamping: raw))
            return channel
        }
    }
    public func projectedChannels(guild: Snowflake) async -> ChannelNavigationListing? {
        guard let listing = client.projectedGuildChannels(guild: guild) else {
            return ChannelNavigationListing(guildExists: false, received: false, channels: [], knownIDs: [], usable: false)
        }
        return Self.navigationListing(listing)
    }
    nonisolated static func navigationListing(_ listing: GuildChannelListing) -> ChannelNavigationListing {
        var channels: [Channel] = []
        var threads: [Channel] = []
        var usable = true
        for value in listing.channels {
            let kind: ChannelKind
            let isThread = [10, 11, 12].contains(value.kind)
            switch value.kind {
            case 0: kind = .text
            case 4: kind = .category
            case 5: kind = .announcement
            case 15: kind = .forum
            case 16: kind = .media
            case 2: kind = .voice
            case 13: kind = .stage
            case 10, 11, 12: kind = .text // Stored separately; never a sidebar text channel.
            default: continue
            }
            guard let name = value.name, !name.isEmpty else { usable = false; continue }
            var channel = Channel(id: value.id, guildID: listing.guildId, name: name, kind: kind,
                                  parentID: value.parentId, position: value.position.map { Int(clamping: $0) } ?? Int.max,
                                  topic: value.topic, isNSFW: value.nsfw ?? false,
                                  slowmode: Int(clamping: value.rateLimitPerUser ?? 0))
            channel.threadKind = value.kind.flatMap { ThreadChannelKind(rawValue: UInt32(clamping: $0)) }
            channel.threadArchived = value.threadMetadata?.archived
            channel.threadLocked = value.threadMetadata?.locked
            channel.threadOwnerID = value.ownerId
            channel.isThreadMember = value.threadMember != nil
            channel.voiceStartTime = value.voiceStartTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            channel.voiceStatus = value.voiceStatus
            channel.liveStreams = value.liveStreams.compactMap { stream in
                stream.userId.map { ChannelLiveStream(user: $0, key: stream.streamKey) }
            }
            channel.latestMessageID = value.lastMessageId
            channel.isPrivate = value.isPrivate
            if isThread { threads.append(channel) } else { channels.append(channel) }
        }
        return ChannelNavigationListing(received: listing.listReceived, channels: channels, threads: threads,
                                        knownIDs: Set(listing.channels.map(\.id)), usable: usable)
    }
    public func channels(guild: Snowflake) async throws -> [Channel] {
        try await client.guildChannels(guild: guild).compactMap { c -> Channel? in
            let kind: ChannelKind
            switch c.kind {
            case 0: kind = .text
            case 4: kind = .category
            case 5: kind = .announcement
            case 15: kind = .forum
            case 16: kind = .media
            case 2: kind = .voice
            case 13: kind = .stage
            default: return nil
            }
            // The REST channel object carries no start time; only the gateway projection does.
            return Channel(id: c.id, guildID: guild, name: c.name, kind: kind, parentID: c.parentId,
                           position: Int(c.position), topic: c.topic, isNSFW: c.nsfw ?? false,
                           slowmode: Int(c.slowmode), appliedTags: c.appliedTags, rtcRegion: c.rtcRegion)
        }
    }
    public func cachedMessages(channel: Snowflake, limit: Int) async -> [Message] {
        await client.cachedChannelMessages(channel: channel, limit: UInt32(clamping: limit)).map(Self.message)
    }
    public func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        try await client.channelMessagesAround(channel: channel, around: message, limit: UInt32(clamping: limit)).map(Self.message)
    }
    public func archivedThreads(guild: Snowflake, parent: Snowflake, kind: ThreadListKind, before: String?, limit: Int) async throws -> ArchivedThreadPage {
        let page: ArchivedThreadPageView
        switch kind {
        case .active: throw DiscordServiceError.unknownChannel
        case .publicArchive:
            page = try await client.publicArchivedThreads(parent: parent, before: before, limit: UInt32(clamping: limit))
        case .joinedPrivateArchive:
            if let before, UInt64(before) == nil { throw DiscordServiceError.unknownChannel }
            page = try await client.joinedPrivateArchivedThreads(parent: parent, before: before.flatMap(UInt64.init), limit: UInt32(clamping: limit))
        }
        return ArchivedThreadPage(threads: page.threads.map { entry in
            ArchivedThreadEntry(channel: Self.listedThread(entry.channel, guild: guild), archiveTimestamp: entry.archiveTimestamp)
        }, hasMore: page.hasMore)
    }
    public func createThread(from message: Message, parent: Channel, name: String) async throws -> Channel {
        guard parent.id != 0, parent.guildID != 0, parent.threadKind == nil,
              parent.kind == .text || parent.kind == .announcement, message.channelID == parent.id,
              message.id != 0, message.delivery == .sent, (1...100).contains(name.unicodeScalars.count) else { throw DiscordServiceError.unknownChannel }
        let c = try await client.createThreadFromMessage(parent: parent.id, parentKind: parent.kind == .announcement ? 5 : 0,
                                                        message: message.id, name: name, archive: nil, slowmode: nil)
        guard c.id != 0, [10,11,12].contains(c.kind), c.parentId == parent.id,
              c.guildId == nil || c.guildId == parent.guildID else { throw DiscordServiceError.unknownChannel }
        return Channel(id: c.id, guildID: parent.guildID, name: c.name, kind: .text, parentID: parent.id, position: Int(c.position),
                       topic: c.topic, threadKind: ThreadChannelKind(rawValue: UInt32(c.kind)), threadArchived: c.threadArchived)
    }
    public func editThread(_ thread: Channel, parent: Snowflake, guild: Snowflake, name: String?, archived: Bool?) async throws -> Channel {
        guard parent != 0, guild != 0, thread.id != parent, thread.id != 0,
              thread.guildID == guild, thread.parentID == parent, let kind = thread.threadKind,
              (name != nil) != (archived != nil) else { throw DiscordServiceError.unknownChannel }
        let c = try await client.editThread(thread: thread.id, kind: kind.rawValue, name: name, archived: archived)
        guard c.id == thread.id, [10,11,12].contains(c.kind), c.parentId == nil || c.parentId == parent,
              c.guildId == nil || c.guildId == guild else { throw DiscordServiceError.unknownChannel }
        return Channel(id: c.id, guildID: guild, name: c.name, kind: .text, parentID: c.parentId ?? parent,
                       position: Int(c.position), topic: c.topic, threadKind: ThreadChannelKind(rawValue: UInt32(c.kind)), threadArchived: c.threadArchived)
    }
    public func setThreadMembership(_ thread: Channel, parent: Snowflake, guild: Snowflake, join: Bool) async throws {
        guard parent != 0, guild != 0, thread.id != parent, thread.id != 0,
              thread.guildID == guild, thread.parentID == parent, let kind = thread.threadKind else { throw DiscordServiceError.unknownChannel }
        try await client.threadMembership(thread: thread.id, kind: kind.rawValue, join: join)
    }
    public func activeThreads(guild: Snowflake, parent: Snowflake) async throws -> [Channel] {
        try await client.activeThreads(guild: guild, parent: parent).map { Self.listedThread($0, guild: guild) }
    }
    public func activeForumPosts(guild: Snowflake, parent: Snowflake, offset: UInt32) async throws -> ActiveForumPostPage {
        let page = try await client.activeForumPosts(guild: guild, parent: parent, offset: offset)
        let starters = Dictionary(
            page.starterMessages.map { ($0.channelId, Self.message($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        return ActiveForumPostPage(
            threads: page.threads.map { Self.listedThread($0, guild: guild) },
            nextOffset: page.nextOffset,
            pinnedThreadIDs: Set(page.pinnedThreadIds),
            starterMessages: starters
        )
    }
    nonisolated static func listedThread(_ c: AccountChannel, guild: Snowflake) -> Channel {
        var channel = Channel(id: c.id, guildID: guild, name: c.name, kind: .text, parentID: c.parentId,
                              position: Int(c.position), topic: c.topic, threadKind: ThreadChannelKind(rawValue: UInt32(c.kind)),
                              threadArchived: c.threadArchived, appliedTags: c.appliedTags)
        channel.isThreadMember = c.isThreadMember
        channel.threadLocked = c.threadLocked
        channel.threadOwnerID = c.threadOwnerId
        channel.latestMessageID = c.lastMessageId
        channel.threadReplyCount = c.messageCount
        return channel
    }
    public func relationships() async -> [RelationshipEntry] {
        client.projectedRelationships().map {
            RelationshipEntry(id: $0.userId, kind: $0.kind, nickname: $0.nickname,
                              user: $0.user.map(Self.user), ignored: $0.ignored)
        }
    }
    public func sendFriendRequest(username: String) async throws {
        try await client.sendFriendRequestByUsername(username: username)
    }
    public func relationshipAction(_ action: FriendAction, user: Snowflake) async throws {
        let bridgeAction: RelationshipAction
        switch action {
        case .add: bridgeAction = .add
        case .accept: bridgeAction = .accept
        case .remove: bridgeAction = .remove
        case .block: bridgeAction = .block
        case .ignore: bridgeAction = .ignore
        case .unignore: bridgeAction = .unignore
        }
        try await CaptchaRetry.run { captcha in
            try await client.relationshipAction(userId: user, action: bridgeAction, captcha: captcha)
        }
    }
    public func openDM(user: Snowflake) async throws -> PrivateChannel {
        let channel = try await CaptchaRetry.run { captcha in try await client.openDm(userId: user, captcha: captcha) }
        return Self.privateChannels([channel])[0]
    }
    public func acceptMessageRequest(channel: Snowflake) async throws {
        try await client.acceptMessageRequest(channel: channel)
    }
    public func setUserNote(_ user: Snowflake, note: String) async throws -> String {
        try await client.setUserNote(userId: user, note: note)
    }
    public func userNotes() async -> [Snowflake: String] {
        Dictionary(client.projectedUserNotes().map { ($0.userId, $0.note) }, uniquingKeysWith: { _, new in new })
    }
    public func userConnections() async throws -> [AccountConnection] {
        try await client.userConnections().map(Self.connection)
    }
    public func deleteUserConnection(kind: String, id: String) async throws {
        try await client.deleteUserConnection(kind: kind, id: id)
    }
    public func connectionAuthorizeURL(kind: String) async throws -> URL {
        let raw = try await client.connectionAuthorizeUrl(kind: kind)
        guard let url = URL(string: raw), url.scheme == "https" else {
            throw DiscordServiceError.sendFailed("Invalid connection authorization address")
        }
        return url
    }
    public func setRichPresenceIPC(enabled: Bool) async throws -> String? {
        if enabled {
            return try client.startRpcIpc()
        }
        try client.stopRpcIpc()
        return nil
    }
    nonisolated static func connection(_ value: ConnectionView) -> AccountConnection {
        AccountConnection(id: value.id, name: value.name, kind: value.kind,
                          revoked: value.revoked, verified: value.verified,
                          friendSync: value.friendSync, showActivity: value.showActivity,
                          twoWayLink: value.twoWayLink, visibility: value.visibility)
    }
    public func guildWidgetSettings(guild: Snowflake) async throws -> GuildWidgetSettings {
        Self.widgetSettings(try await client.guildWidgetSettings(guild: guild))
    }
    public func modifyGuildWidget(guild: Snowflake, enabled: Bool, channel: Snowflake?) async throws -> GuildWidgetSettings {
        Self.widgetSettings(try await client.modifyGuildWidget(guild: guild, enabled: enabled, channel: channel))
    }
    public func guildWidget(guild: Snowflake) async throws -> GuildWidget {
        Self.widget(try await client.guildWidget(guild: guild))
    }
    public func guildFolders() async throws -> GuildFolderLayout {
        Self.folderLayout(try await client.guildFolders())
    }
    public func saveGuildFolders(base: GuildFolderLayout, folders: [GuildFolderEntry]) async throws -> GuildFolderLayout {
        Self.folderLayout(try await client.saveGuildFolders(base: Self.folderLayoutView(base), folders: folders.map(Self.folderView)))
    }
    public func privacySettings() async throws -> PrivacySettings {
        Self.privacySettings(try await client.privacySettings())
    }
    public func savePrivacySettings(base: PrivacySettings, filterRequests: Bool?, unfilteredGuilds: [Snowflake]) async throws -> PrivacySettings {
        Self.privacySettings(try await client.savePrivacySettings(
            base: Self.privacySettingsView(base),
            filterRequests: filterRequests,
            unfilteredGuilds: unfilteredGuilds))
    }
    nonisolated static func privacySettings(_ value: PrivacySettingsView) -> PrivacySettings {
        PrivacySettings(filterRequests: value.filterRequests,
                        unfilteredGuilds: value.unfilteredGuilds,
                        version: value.version)
    }
    nonisolated static func privacySettingsView(_ value: PrivacySettings) -> PrivacySettingsView {
        PrivacySettingsView(filterRequests: value.filterRequests,
                            unfilteredGuilds: value.unfilteredGuilds,
                            version: value.version)
    }
    public func voiceSettings() async throws -> VoiceSettings {
        Self.voiceSettings(try await client.voiceSettings())
    }
    public func saveVoiceIdleTimeout(base: UInt32?, seconds: UInt32) async throws -> VoiceSettings {
        Self.voiceSettings(try await client.saveVoiceIdleTimeout(base: base, seconds: seconds))
    }
    public func emojiFrecency() async throws -> EmojiFrecency {
        Self.emojiFrecency(try await client.emojiFrecency())
    }
    public func recordEmojiUse(key: String, reaction: Bool) async throws -> EmojiFrecency {
        Self.emojiFrecency(try await client.recordEmojiUse(key: key, reaction: reaction))
    }
    nonisolated static func emojiFrecency(_ value: EmojiFrecencyView) -> EmojiFrecency {
        EmojiFrecency(messages: value.messages, reactions: value.reactions, version: value.version)
    }
    nonisolated static func voiceSettings(_ value: VoiceSettingsView) -> VoiceSettings {
        VoiceSettings(idleTimeout: value.idleTimeout, version: value.version)
    }
    nonisolated static func folderLayout(_ value: GuildFolderLayoutView) -> GuildFolderLayout {
        GuildFolderLayout(folders: value.folders.map {
            GuildFolderEntry(id: $0.id, guildIDs: $0.guildIds, name: $0.name, color: $0.color)
        }, version: value.version)
    }
    nonisolated static func folderLayoutView(_ value: GuildFolderLayout) -> GuildFolderLayoutView {
        GuildFolderLayoutView(folders: value.folders.map(folderView), version: value.version)
    }
    nonisolated static func folderView(_ value: GuildFolderEntry) -> GuildFolderView {
        GuildFolderView(id: value.id, guildIds: value.guildIDs, name: value.name, color: value.color)
    }
    nonisolated static func widgetSettings(_ value: GuildWidgetSettingsView) -> GuildWidgetSettings {
        GuildWidgetSettings(enabled: value.enabled, channelID: value.channelId)
    }
    nonisolated static func widget(_ value: GuildWidgetView) -> GuildWidget {
        GuildWidget(name: value.name,
                    instantInvite: value.instantInvite.flatMap(URL.init(string:)),
                    presenceCount: Int(clamping: value.presenceCount),
                    channels: value.channels.map {
                        WidgetChannel(id: $0.id, name: $0.name, position: Int(clamping: $0.position))
                    },
                    members: value.members.map {
                        WidgetMember(username: $0.username,
                                     status: $0.status.flatMap(PresenceStatus.init(rawValue:)) ?? .unknown,
                                     avatarURL: $0.avatarUrl.flatMap(URL.init(string:)))
                    })
    }
    public func createChannelInvite(channel: Snowflake, maxAge: Int, maxUses: Int, temporary: Bool, unique: Bool) async throws -> ChannelInvite {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.invite(try await client.createChannelInvite(
            channel: channel,
            maxAge: UInt32(clamping: maxAge),
            maxUses: UInt32(clamping: maxUses),
            temporary: temporary,
            unique: unique))
    }
    public func channelInvites(channel: Snowflake) async throws -> [ChannelInvite] {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.channelInvites(channel: channel).map(Self.invite)
    }
    public func guildInvites(guild: Snowflake) async throws -> [ChannelInvite] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildInvites(guild: guild).map(Self.invite)
    }
    public func deleteInvite(code: String) async throws {
        guard !code.isEmpty else { throw DiscordServiceError.unknownChannel }
        try await client.deleteInvite(code: code)
    }
    nonisolated static func invite(_ value: ChannelInviteView) -> ChannelInvite {
        ChannelInvite(code: value.code,
                      guildID: value.guildId,
                      channelID: value.channelId,
                      inviter: value.inviter.map(Self.user),
                      uses: Int(clamping: value.uses),
                      maxUses: Int(clamping: value.maxUses),
                      maxAge: Int(clamping: value.maxAge),
                      temporary: value.temporary,
                      createdAt: value.createdAt.flatMap(Self.isoDate),
                      expiresAt: value.expiresAt.flatMap(Self.isoDate))
    }
    public func privateChannels() async throws -> [PrivateChannel] { Self.privateChannels(client.projectedPrivateChannels()) }
    public func dmCalls() async -> [DiscordCall] { client.dmCalls().map(Self.call) }
    public func dmCall(channel: Snowflake) async -> DiscordCall? { client.dmCall(channel: channel).map(Self.call) }
    nonisolated static func call(_ view: CallView) -> DiscordCall {
        DiscordCall(channelID: view.channelId, ringing: view.ringing, unavailable: view.unavailable)
    }
    nonisolated static func notificationSettings(_ value: ChannelNotificationSettingsView) -> ChannelNotificationSettings {
        ChannelNotificationSettings(known: value.known, messageNotifications: value.messageNotifications, muted: value.muted,
                                    muteWindow: value.muteConfig.map { ChannelMuteWindow(selectedTimeWindow: $0.selectedTimeWindow, endTime: $0.endTime.flatMap(Self.isoDate)) },
                                    suppressEveryone: value.suppressEveryone, suppressRoles: value.suppressRoles,
                                    guildMessageNotifications: value.guildMessageNotifications, guildMuted: value.guildMuted)
    }
    public func readChannelNotifications(guild: Snowflake, channel: Snowflake) async throws -> ChannelNotificationSettings {
        Self.notificationSettings(try await client.readChannelNotifications(guild: guild, channel: channel))
    }
    public func updateChannelNotifications(guild: Snowflake, channel: Snowflake, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow? = nil, clearMuteWindow: Bool = false, suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil) async throws -> ChannelNotificationSettings {
        Self.notificationSettings(try await client.updateChannelNotifications(guild: guild, channel: channel, messageNotifications: messageNotifications, muted: muted,
                                                                            muteConfig: muteWindow.map { ChannelMuteConfig(selectedTimeWindow: $0.selectedTimeWindow, endTime: $0.endTime.map(Self.isoString)) },
                                                                            clearMuteConfig: clearMuteWindow,
                                                                            suppressEveryone: suppressEveryone, suppressRoles: suppressRoles))
    }
    nonisolated static func guildNotificationSettings(_ value: GuildNotificationSettingsView) -> GuildNotificationSettings {
        GuildNotificationSettings(known: value.known, messageNotifications: value.messageNotifications,
                                  muted: value.muted,
                                  muteWindow: value.muteConfig.map { ChannelMuteWindow(selectedTimeWindow: $0.selectedTimeWindow, endTime: $0.endTime.flatMap(Self.isoDate)) },
                                  suppressEveryone: value.suppressEveryone, suppressRoles: value.suppressRoles,
                                  mobilePush: value.mobilePush,
                                  channelOverrideCount: Int(clamping: value.channelOverrideCount))
    }
    public func notificationScopes() async -> [Snowflake: NotificationScope] {
        func date(_ milliseconds: Int64?) -> Date? {
            milliseconds.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) }
        }
        return Dictionary(client.notificationScopes().map { scope in
            let channels = scope.channels.map {
                ($0.channelId, NotificationChoice(muted: $0.muted, mutedUntil: date($0.mutedUntilMs),
                                                  level: $0.messageNotifications))
            }
            return (scope.guildId, NotificationScope(
                server: NotificationChoice(muted: scope.muted, mutedUntil: date(scope.mutedUntilMs),
                                           level: scope.messageNotifications),
                suppressEveryone: scope.suppressEveryone, suppressRoles: scope.suppressRoles,
                mobilePush: scope.mobilePush ?? true,
                channels: Dictionary(channels, uniquingKeysWith: { _, new in new }),
                listed: scope.optInChannels ? Set(scope.channels.filter(\.optedIn).map(\.channelId)) : nil,
                hidesMuted: scope.hideMutedChannels))
        }, uniquingKeysWith: { _, new in new })
    }
    public func guildPermissions() async -> [Snowflake: UInt64] {
        Dictionary(client.guildPermissions().map { ($0.guildId, $0.bits) }, uniquingKeysWith: { _, new in new })
    }
    public func readGuildNotifications(guild: Snowflake) async throws -> GuildNotificationSettings {
        Self.guildNotificationSettings(try await client.readGuildNotifications(guild: guild))
    }
    public func updateGuildNotifications(guild: Snowflake, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow? = nil, clearMuteWindow: Bool = false, suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil, mobilePush: Bool? = nil) async throws -> GuildNotificationSettings {
        Self.guildNotificationSettings(try await client.updateGuildNotifications(
            guild: guild, messageNotifications: messageNotifications, muted: muted,
            muteConfig: muteWindow.map { ChannelMuteConfig(selectedTimeWindow: $0.selectedTimeWindow, endTime: $0.endTime.map(Self.isoString)) },
            clearMuteConfig: clearMuteWindow,
            suppressEveryone: suppressEveryone, suppressRoles: suppressRoles, mobilePush: mobilePush))
    }
    public func pins(channel: Snowflake) async throws -> [Message] {
        try await client.channelPins(channel: channel).map(Self.message)
    }

    public func historyPage(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> (messages: [Message], nextBefore: Snowflake?) {
        var cursor = before
        while true {
            try Task.checkCancellation()
            let page = try await client.channelHistoryPage(channel: channel, before: cursor, limit: UInt32(clamping: limit))
            // A whole wire page may have been deleted while it was loading.
            guard page.messages.isEmpty, let next = page.nextBefore, next < (cursor ?? .max) else {
                return (page.messages.map(Self.message), page.nextBefore)
            }
            cursor = next
        }
    }

    public func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        return try await client.channelMessages(channel: channel, before: before, limit: UInt32(clamping: limit)).map(Self.message)
    }
    public func messages(channel: Snowflake, after: Snowflake, limit: Int) async throws -> [Message] {
        return try await client.channelMessagesAfter(channel: channel, after: after, limit: UInt32(clamping: limit)).map(Self.message)
    }
    public func messages(channel: Snowflake, around: Snowflake, limit: Int) async throws -> [Message] {
        return try await client.channelMessagesAround(channel: channel, around: around, limit: UInt32(clamping: limit)).map(Self.message)
    }
    public func selectMembers(guild: Snowflake?, channel: Snowflake?) async {
        if let guild, let channel { client.selectMemberList(guildId: guild, channelId: channel) }
        else { client.clearMemberList() }
    }
    public func requestMoreMembers(retry: Bool) async {
        client.requestMoreMembers(retry: retry)
    }
    public func members(guild: Snowflake) async throws -> [Member] {
        let snapshot = client.guildMembers(guildId: guild)
        let table = Self.roleTable(snapshot.roles ?? [])
        return snapshot.knownMembers.compactMap { Self.member($0, roleTable: table) }
    }
    /// The core projects the guild role list from READY, which carries the hoist,
    /// mentionable and managed flags alongside the name, colour and position.
    public func guildRoleMemberCounts(guild: Snowflake) async throws -> [Snowflake: Int] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let counts = try await client.guildRoleMemberCounts(guild: guild)
        return Dictionary(counts.map { ($0.roleId, Int(clamping: $0.count)) },
                          uniquingKeysWith: { first, _ in first })
    }
    public func guildRoles(guild: Snowflake) async throws -> [Role] {
        (client.guildRoles(guildId: guild) ?? []).compactMap { role in
            guard let name = role.name else { return nil }
            return Role(id: role.id, name: name, color: role.color.map(UInt32.init(clamping:)),
                        position: Int(clamping: role.position ?? 0), isHoisted: role.hoist ?? false,
                        isMentionable: role.mentionable ?? false, isManaged: role.managed ?? false)
        }
    }
    public func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation {
        let snapshot = client.guildMembers(guildId: guild)
        let roles = Self.roleTable(snapshot.roles ?? [])
        if !snapshot.partial {
            let members = snapshot.knownMembers.compactMap { Self.member($0, roleTable: roles) }
            return MemberPresentation(members: members, isLoading: false, isPartial: false)
        }
        guard let list = client.memberList(), list.guildId == guild, list.channelId == channel else {
            let cached = snapshot.knownMembers.compactMap { Self.member($0, roleTable: roles) }
            return MemberPresentation(members: cached, isLoading: false, isPartial: true)
        }
        let listed = list.slots.compactMap { slot -> MemberView? in
            guard case .member(let value) = slot.item else { return nil }
            return value
        }
        // Rows scrolled out of the subscription follow the live ones, which win on duplicates.
        var seen: Set<Snowflake> = []
        let members = (listed + list.retained).compactMap { value -> Member? in
            guard seen.insert(value.userId).inserted else { return nil }
            return Self.member(value, roleTable: roles)
        }
        return MemberPresentation(members: members, isLoading: list.loading, isPartial: list.partial,
                                  hasMore: list.hasMore, isLoadingMore: list.loadingMore)
    }
    /// A guild's roles projected once, keyed by id with their list order, so mapping a
    /// member list is O(members × own roles) instead of O(members × guild roles).
    typealias RoleTable = [UInt64: (order: Int, role: Role)]
    nonisolated static func roleTable(_ roles: [MemberRole]) -> RoleTable {
        var table: RoleTable = [:]
        table.reserveCapacity(roles.count)
        for (order, value) in roles.enumerated() where table[value.id] == nil {
            table[value.id] = (order, Role(id: value.id, name: value.name ?? LocalizedString.string("chat.composer.role"), color: value.color.flatMap { UInt32(exactly: $0) }.flatMap { $0 == 0 ? nil : $0 }, position: Int(clamping: value.position ?? 0), isHoisted: value.hoist ?? false, isMentionable: value.mentionable ?? false, isManaged: value.managed ?? false))
        }
        return table
    }
    nonisolated static func member(_ value: MemberView, roles: [MemberRole]) -> Member? {
        member(value, roleTable: roleTable(roles))
    }
    nonisolated static func member(_ value: MemberView, roleTable: RoleTable) -> Member? {
        guard let accountUser = value.user else { return nil }
        var user = Self.user(accountUser)
        if let avatar = value.guildAvatarUrl.flatMap(URL.init(string:)) { user.avatarURL = avatar }
        var seen: Set<UInt64> = []
        let projectedRoles = value.roleIds.compactMap { id in seen.insert(id).inserted ? roleTable[id] : nil }
            .sorted { $0.order < $1.order }.map(\.role)
        return Member(user: user, nickname: value.nick, roles: projectedRoles,
                      timeoutUntil: value.timeoutUntil.flatMap(Self.isoDate),
                      isServerMuted: value.mute ?? false, isServerDeafened: value.deaf ?? false)
    }

    /// Discord sends ISO 8601 with fractional seconds; accept both forms.
    nonisolated static func isoDate(_ value: String) -> Date? {
        if let date = fractionalISO.date(from: value) { return date }
        return plainISO.date(from: value)
    }
    // ISO8601DateFormatter is thread-safe; building one per member was measurable on big lists.
    nonisolated(unsafe) private static let fractionalISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let plainISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    public func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await sendMessage(channel: channel, draft: draft, progress: nil)
    }
    public func sendMessage(channel: Snowflake, draft: MessageDraft, progress: UploadProgressHandler?) async throws -> Message {
        if draft.files.isEmpty {
            return Self.message(try await client.sendChatMessage(channel: channel, content: draft.content, nonce: draft.nonce, replyTo: draft.replyTo, silent: draft.silent, tts: draft.tts))
        }
        let files = draft.files.map { UploadFile(filename: $0.filename, bytes: $0.data, durationSecs: $0.durationSecs, waveform: $0.waveform) }
        let transfer = progress.map { AttachmentTransfer(observer: ComposerUploadObserver(update: $0)) }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return Self.message(try await client.sendAttachmentBatch(channel: channel, content: draft.content,
                nonce: draft.nonce, replyTo: draft.replyTo, files: files, silent: draft.silent, tts: draft.tts,
                staged: draft.uploadPath == .staged, transfer: transfer))
        } onCancel: { transfer?.cancel() }
    }
    public func editMessage(channel: Snowflake, message: Snowflake, content: String) async throws -> Message {
        Self.message(try await client.editChatMessage(channel: channel, message: message, content: content))
    }
    public func deleteMessage(channel: Snowflake, message: Snowflake) async throws {
        try await client.deleteChatMessage(channel: channel, message: message)
    }
    public func bulkDeleteMessages(channel: Snowflake, ids: [Snowflake]) async throws -> Int {
        Int(try await client.bulkDeleteMessages(channel: channel, ids: ids))
    }
    public func setReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws {
        let emoji = reaction.custom.map { "\($0.name):\($0.id)" } ?? reaction.emoji
        try await client.setReaction(channel: channel, message: message, emoji: emoji, add: add)
    }
    public func setBurstReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws {
        let emoji = reaction.custom.map { "\($0.name):\($0.id)" } ?? reaction.emoji
        try await client.setBurstReaction(channel: channel, message: message, emoji: emoji, add: add)
    }
    public func reactionUsers(channel: Snowflake, message: Snowflake, reaction: Reaction,
                              after: Snowflake?, limit: Int) async throws -> [User] {
        guard channel != 0, message != 0, (1...100).contains(limit) else {
            throw DiscordServiceError.unknownChannel
        }
        if let after, after == 0 { throw DiscordServiceError.unknownChannel }
        let emoji = reaction.custom.map { "\($0.name):\($0.id)" } ?? reaction.emoji
        guard !emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DiscordServiceError.unknownChannel
        }
        return try await client.reactionUsers(channel: channel, message: message, emoji: emoji,
                                              after: after, limit: UInt32(limit)).map(Self.user)
    }
    nonisolated public static func user(_ value: AccountUser) -> User {
        User(id: value.id, username: value.username, displayName: value.displayName, avatarHue: 0,
             status: value.status.flatMap(PresenceStatus.init(rawValue:)) ?? (value.status == "invisible" ? .offline : .unknown),
             isBot: value.bot, avatarURL: value.avatarUrl.flatMap(URL.init(string:)), activities: value.activities,
             customStatusText: value.activityViews.first { $0.kind == RichActivity.customStatusKind }?.state,
             richActivities: richActivities(value.activityViews),
             avatarDecoration: decoration(value.avatarDecoration),
             nameplate: nameplate(value.nameplate),
             nameStyle: nameStyle(value.nameStyle),
             guildTag: guildTag(value.guildTag))
    }
    nonisolated static func guildTag(_ value: GuildTagView?) -> GuildTag? {
        value.map { GuildTag(guildID: $0.guildId, tag: $0.tag, badgeURL: $0.badgeUrl.flatMap(URL.init(string:))) }
    }
    /// A decoration whose preset address the core could not build is dropped rather than drawn
    /// as a broken image.
    nonisolated static func decoration(_ value: AvatarDecorationView?) -> AvatarDecoration? {
        guard let value, let url = URL(string: value.url), url.scheme?.lowercased() == "https",
              url.host != nil else { return nil }
        return AvatarDecoration(
            asset: value.asset, sku: value.sku, url: url, isAnimated: value.animated,
            expiresAt: value.expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0)) })
    }
    /// A nameplate whose artwork address the core could not build is dropped rather than drawn
    /// as a broken image. The animated address is optional, so a bad one only loses the hover
    /// animation.
    nonisolated static func nameplate(_ value: NameplateView?) -> Nameplate? {
        guard let value, let url = URL(string: value.url), url.scheme?.lowercased() == "https",
              url.host != nil else { return nil }
        return Nameplate(
            asset: value.asset, sku: value.sku, label: value.label,
            palette: palette(value.palette), url: url,
            animatedURL: value.animatedUrl.flatMap(httpsURL),
            expiresAt: value.expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0)) })
    }
    /// A style the core rejected never reaches the view, so a name is never painted with a
    /// gradient the account does not own.
    nonisolated static func nameStyle(_ value: NameStyleView?) -> NameStyle? {
        guard let value, !value.colors.isEmpty, value.colors.count <= 4,
              value.colors.allSatisfy({ $0 <= 0xFF_FFFF }) else { return nil }
        return NameStyle(font: value.font, effect: effect(value.effect), colors: value.colors)
    }
    nonisolated static func effect(_ value: NameEffectView) -> NameEffect {
        switch value {
        case .solid: .solid
        case .gradient: .gradient
        case .neon: .neon
        case .toon: .toon
        case .pop: .pop
        case .glow: .glow
        case .prism: .prism
        case .gummy: .gummy
        }
    }
    /// A decoration address is only usable when it is an absolute https URL with a host, so a
    /// relative or non-https value never reaches the media pipeline.
    nonisolated static func httpsURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.host != nil else { return nil }
        return url
    }
    nonisolated static func palette(_ value: NameplatePaletteView) -> NameplatePalette {
        switch value {
        case .none: .none
        case .crimson: .crimson
        case .berry: .berry
        case .sky: .sky
        case .teal: .teal
        case .forest: .forest
        case .bubbleGum: .bubbleGum
        case .violet: .violet
        case .cobalt: .cobalt
        case .clover: .clover
        case .lemon: .lemon
        case .white: .white
        case .black: .black
        }
    }
    /// An activity asset is a CDN URL when the core could resolve one and a bare hash
    /// otherwise; a hash has no host, so it falls back to the placeholder.
    nonisolated static func activityURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }
    /// Custom statuses are dropped: they are a status line, not a presence.
    nonisolated static func richActivities(_ values: [ActivityView]) -> [RichActivity] {
        values.compactMap { value in
            guard value.kind != RichActivity.customStatusKind else { return nil }
            return RichActivity(
                kind: value.kind, name: value.name, state: value.state, details: value.details,
                url: activityURL(value.url), emojiName: value.emoji?.name,
                largeImage: activityURL(value.assets?.largeImage), largeText: value.assets?.largeText,
                smallImage: activityURL(value.assets?.smallImage), smallText: value.assets?.smallText,
                start: value.timestamps?.start.map { date(Int64(clamping: $0)) },
                end: value.timestamps?.end.map { date(Int64(clamping: $0)) },
                partyCurrent: value.party?.current.map { Int(clamping: $0) },
                partyMax: value.party?.max.map { Int(clamping: $0) },
                buttons: value.buttons.compactMap { button in
                    activityURL(button.url).map { RichActivityButton(label: button.label, url: $0) }
                }, spotifyTrackID: value.spotifyTrackId)
        }
    }
    nonisolated public static func message(_ value: MessageView) -> Message {
        let author = User(id: value.author.id, username: value.author.username, displayName: value.author.displayName, avatarHue: 0,
                          status: .unknown, isBot: value.author.bot, avatarURL: value.author.avatarUrl.flatMap(URL.init(string:)),
                          avatarDecoration: decoration(value.author.avatarDecoration),
                          nameplate: nameplate(value.author.nameplate),
                          nameStyle: nameStyle(value.author.nameStyle),
                          guildTag: guildTag(value.author.guildTag))
        let reply = value.reply.map { r -> ReplyPreview in
            let state: ReplyPreview.State = switch r.state { case .present: .present; case .deleted: .deleted; case .unknown: .unknown }
            let replyAuthor = User(id: r.authorId ?? 0, username: r.authorName ?? "", displayName: r.authorName ?? "", avatarHue: 0, status: .unknown,
                                   avatarURL: r.authorAvatarUrl.flatMap(URL.init(string:)))
            return ReplyPreview(messageID: r.messageId ?? 0, author: replyAuthor, excerpt: r.excerpt, state: state, hasMedia: r.hasMedia)
        }
        var message = Message(
            id: value.id, channelID: value.channelId, author: author, content: value.content, timestamp: date(value.timestampMs),
            editedAt: value.editedMs.map(date), reply: reply,
            reactions: value.reactions.map { r in
                Reaction(emoji: r.emoji.name, count: Int(r.count), me: r.me,
                         custom: r.emoji.id.map { CustomEmoji(id: $0, name: r.emoji.name, animated: r.emoji.animated, url: r.emoji.url.flatMap(URL.init(string:))) },
                         burstCount: Int(r.burstCount), meBurst: r.meBurst)
            },
            attachments: value.attachments.map(attachment),
            mentionsMe: value.mentionsMe, nonce: value.nonce,
            kind: Int(value.kind), flags: value.flags, systemText: value.systemText, hideContent: value.hideContent,
            embeds: value.embeds.map(embed), stickers: value.stickers.map(sticker),
            forward: value.forward.map { f in
                { var forward = ForwardedMessage(content: f.content, timestamp: f.timestampMs.map(date), attachments: f.attachments.map(attachment),
                                 embeds: f.embeds.map(embed), stickers: f.stickers.map(sticker)); forward.poll = poll(f.pollJson); return forward }()
            },
            mentionRefs: value.mentions.map { m in
                let kind: MentionRef.Kind = switch m.kind { case .user: .user; case .role: .role; case .channel: .channel }
                return MentionRef(kind: kind, id: m.id, name: m.name, color: m.color)
            },
            customEmoji: value.customEmoji.compactMap { e in e.id.map { CustomEmoji(id: $0, name: e.name, animated: e.animated, url: e.url.flatMap(URL.init(string:))) } },
            components: value.components.map { c in
                MessageComponent(parent: c.parent.map(Int.init), kind: Int(c.kind), isAccessory: c.accessory, content: c.content, accentColor: c.accentColor,
                                 spoiler: c.spoiler, media: c.media.map { m in
                                     ComponentMedia(media: EmbedMedia(url: URL(string: m.url), proxyURL: m.proxyUrl.flatMap(URL.init(string:)),
                                                                      width: m.width.map(Int.init), height: m.height.map(Int.init),
                                                                      isAnimated: isGIF(m)),
                                                    altText: m.description, spoiler: m.spoiler)
                                 },
                                 divider: c.divider, spacing: Int(c.spacing), label: c.label, url: c.url.flatMap(URL.init(string:)), style: Int(c.style),
                                 attachmentIndex: c.attachmentIndex.map(Int.init),
                                 customID: c.customId, placeholder: c.placeholder,
                                 minValues: c.minValues.map(Int.init), maxValues: c.maxValues.map(Int.init),
                                 options: c.options.map { o in
                                     MessageSelectOption(label: o.label, description: o.description,
                                                         emoji: o.emoji.map { e in
                                                             ComponentEmoji(name: e.name.isEmpty ? nil : e.name, id: e.id, animated: e.animated)
                                                         },
                                                         value: o.value)
                                 },
                                 emoji: c.emoji.map { e in
                                     ComponentEmoji(name: e.name.isEmpty ? nil : e.name, id: e.id, animated: e.animated)
                                 },
                                 disabled: c.disabled)
            },
            pinned: value.pinned, guildID: value.guildId, tts: value.tts)
        message.systemRecipient = value.systemRecipient.map { MentionRef(kind: .user, id: $0.id, name: $0.name) }
        message.interactionApplicationID = value.interactionApplicationId
        message.poll = poll(value.pollJson)
        if message.attachments.isEmpty, Embed.isOnlyGIF(content: message.content, embeds: message.embeds) { message.hideContent = true }
        return message
    }
    nonisolated static func poll(_ json: String?) -> Poll? { json.flatMap { try? JSONDecoder().decode(Poll.self, from: Data($0.utf8)) } }
    nonisolated private static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
    nonisolated static func attachment(_ a: AttachmentView) -> Attachment {
        Attachment(id: a.id, filename: a.filename, width: a.width.map(Int.init), height: a.height.map(Int.init), placeholderHue: 0,
                   url: URL(string: a.url), proxyURL: URL(string: a.proxyUrl), contentType: a.contentType, size: Int(clamping: a.size),
                   altText: a.description, isSpoiler: a.isSpoiler, isAnimated: a.isAnimated, durationSecs: a.durationSecs, waveform: Array(a.waveform))
    }
    /// The picture of a component names its type, or else its file does.
    nonisolated static func isGIF(_ m: ComponentMediaView) -> Bool {
        m.contentType == "image/gif" || URL(string: m.url)?.pathExtension.lowercased() == "gif"
    }
    nonisolated static func media(_ m: EmbedMediaView?) -> EmbedMedia? {
        m.map { EmbedMedia(url: URL(string: $0.url), proxyURL: $0.proxyUrl.flatMap(URL.init(string:)), width: $0.width.map(Int.init), height: $0.height.map(Int.init),
                           isAnimated: $0.isAnimated) }
    }
    nonisolated static func embed(_ e: EmbedView) -> Embed {
        Embed(kind: e.kind, url: e.url.flatMap(URL.init(string:)), title: e.title, description: e.description, color: e.color,
              timestamp: e.timestampMs.map(date), providerName: e.providerName, authorName: e.author?.name,
              authorURL: e.author?.url.flatMap(URL.init(string:)), authorIconURL: e.author?.iconUrl.flatMap(URL.init(string:)),
              footerText: e.footer?.text, footerIconURL: e.footer?.iconUrl.flatMap(URL.init(string:)),
              fields: e.fields.map { EmbedField(name: $0.name, value: $0.value, inline: $0.inline) },
              thumbnail: media(e.thumbnail), image: media(e.image), video: media(e.video), audio: media(e.audio), images: e.images.compactMap { media($0) })
    }
    nonisolated static func sticker(_ s: StickerView) -> Sticker {
        Sticker(id: s.id, name: s.name, format: Sticker.Format(rawValue: Int(s.format)) ?? .unknown,
                url: s.url.flatMap(URL.init(string:)), description: s.description ?? "", tags: s.tags)
    }
    nonisolated static func stickerPack(_ p: StickerPackView) -> StickerPack {
        StickerPack(id: p.id, name: p.name, description: p.description ?? "",
                    stickers: p.stickers.map(Self.sticker))
    }
    nonisolated static func emoji(_ value: GuildEmojiView) -> CustomEmoji {
        CustomEmoji(id: value.id, name: value.name, animated: value.animated,
                    url: value.url.flatMap(URL.init(string:)), available: value.available)
    }
}

extension CoreDiscordClient {
    public func searchMessages(_ query: SearchQuery, scope: SearchScope) async throws -> SearchResultsPage {
        guard !query.isEmpty else { return SearchResultsPage(totalResults: 0, messages: []) }
        guard (0...9975).contains(query.offset) else { throw MessageSearchError.invalidFilter("Invalid search offset") }
        let snapshot = client.accountProjection()
        let id: UInt64
        let isGuild: Bool
        switch scope { case .guild(let value): id = value; isGuild = true; case .channel(let value): id = value; isGuild = false }
        // Everyone this account already knows: itself, DM partners, friends and, in a
        // server, the members loaded so far.
        let users = ([snapshot.user].compactMap { $0 } + snapshot.privateChannels.flatMap(\.recipients)
            + client.projectedRelationships().compactMap(\.user)).map(Self.user)
        var members: [Member] = []
        if isGuild, !query.from.isEmpty || query.mention != nil {
            members = try await self.members(guild: id)
        }
        func resolveUser(_ name: String) throws -> UInt64 {
            try MessageSearchModel.resolveUser(name, users: users, members: members)
        }
        let availableChannels = isGuild ? try await resolveSearchChannels(guild: id, names: query.channels) : []
        let channelIDs = try query.channels.map { name -> UInt64 in
            if let value = UInt64(name) { return value }
            let matches = availableChannels.filter { $0.name.lowercased() == name.lowercased() }
            guard matches.count == 1, let match = matches.first else { throw MessageSearchError.invalidFilter(LocalizedString.string("search.error.ambiguousChannel", name)) }
            return match.id
        }
        if isGuild {
            let policy = await channelVisibilities(guild: id)
            guard !channelIDs.contains(where: { policy[$0] == .denied }) else {
                throw MessageSearchError.invalidFilter(LocalizedString.string("search.error.channelDenied"))
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let bounds = try query.dateBounds(in: calendar)
        func snowflake(_ boundary: Date?) throws -> UInt64? {
            guard let boundary else { return nil }
            let ms = Int64(boundary.timeIntervalSince1970 * 1000) - 1_420_070_400_000
            guard ms >= 0, ms <= Int64(UInt64.max >> 22) else { throw MessageSearchError.invalidFilter(LocalizedString.string("search.error.dateRange")) }
            return UInt64(ms) << 22
        }
        let request = Self.searchRequest(query, authorIds: try query.from.map(resolveUser), channelIds: channelIDs,
                                         minId: try snowflake(bounds.from), maxId: try snowflake(bounds.until),
                                         mention: try query.mention.map(resolveUser))
        let page = try await client.searchMessages(id: id, guild: isGuild, query: request)
        return SearchResultsPage(totalResults: Int(clamping: page.totalResults), messages: page.messages.map(Self.message), consumedCount: Int(page.consumedCount))
    }

    /// Core search request for `query`. Authors, channels, date bounds and the mentioned user are
    /// resolved by the caller, since they need the account projection.
    nonisolated static func searchRequest(_ query: SearchQuery, authorIds: [UInt64], channelIds: [UInt64],
                                          minId: UInt64?, maxId: UInt64?, mention: UInt64?) -> SearchRequest {
        SearchRequest(
            content: query.text.isEmpty ? nil : query.text,
            authorIds: authorIds,
            channelIds: channelIds,
            has: query.has.map(\.rawValue),
            minId: minId,
            maxId: maxId,
            offset: UInt32(query.offset),
            sortBy: query.sortBy.map { field in
                switch field {
                case .relevance: .relevance
                case .timestamp: .timestamp
                }
            },
            sortOrder: query.sortOrder.map { direction in
                switch direction {
                case .descending: .descending
                case .ascending: .ascending
                }
            },
            pinned: query.pinned,
            mention: mention,
            link: query.link,
            embedType: query.embedType,
            attachmentFilename: query.filename,
            attachmentExtension: query.ext,
            includeNsfw: query.includeNSFW,
            slop: query.slop.flatMap { UInt32(exactly: $0) })
    }
}

extension CoreDiscordClient: PollClientService {
    public func createPoll(channel: Snowflake, draft: PollDraft) async throws {
        _ = try await client.createPoll(channel: channel, question: draft.question, answers: draft.answers, duration: draft.duration, multiselect: draft.multiselect)
    }
    public func votePoll(channel: Snowflake, message: Snowflake, answers: [UInt64]) async throws {
        try await client.votePoll(channel: channel, message: message, answerIds: answers)
    }
    public func endPoll(channel: Snowflake, message: Snowflake) async throws {
        _ = try await client.endPoll(channel: channel, message: message)
    }
}

extension CoreDiscordClient {
    public func sendTyping(channel: Snowflake) async throws {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.sendTyping(channel: channel)
    }
    public func setPin(channel: Snowflake, message: Snowflake, pinned: Bool) async throws {
        guard channel != 0, message != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.setMessagePin(channel: channel, message: message, pinned: pinned)
    }
    public func forwardMessage(_ message: Message, to channel: Snowflake) async throws -> Message {
        guard channel != 0, message.id != 0, message.channelID != 0, message.delivery == .sent else {
            throw DiscordServiceError.unknownChannel
        }
        let view = try await client.forwardMessage(targetChannel: channel, sourceChannel: message.channelID,
                                                   sourceMessage: message.id, guildId: message.guildID,
                                                   nonce: UUID().uuidString)
        return Self.message(view)
    }
    public func crosspostMessage(channel: Snowflake, message: Snowflake) async throws -> Message {
        guard channel != 0, message != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.message(try await client.crosspostMessage(channel: channel, message: message))
    }
    public func followAnnouncementChannel(channel: Snowflake, webhookChannel: Snowflake) async throws -> FollowedChannel {
        guard channel != 0, webhookChannel != 0, channel != webhookChannel else {
            throw DiscordServiceError.unknownChannel
        }
        let view = try await client.followAnnouncementChannel(channel: channel, webhookChannel: webhookChannel)
        return FollowedChannel(channelID: view.channelId, webhookID: view.webhookId)
    }
    public func userProfile(user: Snowflake, guild: Snowflake?) async throws -> UserProfile {
        guard user != 0 else { throw DiscordServiceError.unknownChannel }
        let value = try await client.userProfile(user: user, guild: guild)
        return UserProfile(
            user: Self.user(value.user),
            bio: value.bio, pronouns: value.pronouns,
            accentColor: value.accentColor.flatMap { UInt32(exactly: $0) },
            bannerURL: value.bannerUrl.flatMap(URL.init(string:)),
            guildID: value.guildId, guildName: value.guildName, guildNick: value.guildNick,
            guildAvatarURL: value.guildAvatarUrl.flatMap(URL.init(string:)), guildBio: value.guildBio,
            guildRoleIDs: value.guildRoleIds,
            mutualGuilds: value.mutualGuilds.map { MutualGuild(id: $0.id, name: $0.name, nick: $0.nick) },
            mutualFriends: value.mutualFriends.map(Self.user),
            mutualFriendsCount: value.mutualFriendsCount.map { Int(clamping: $0) },
            connectedAccounts: value.connectedAccounts.map {
                ConnectedAccount(kind: $0.kind, id: $0.id, name: $0.name, verified: $0.verified)
            },
            profileEffectSKU: value.profileEffectSku,
            profileFrameSKU: value.profileFrameSku,
            themeColors: value.themeColors.compactMap { UInt32(exactly: $0) },
            isPrivate: value.isPrivate, profileDetailsAvailable: value.profileDetailsAvailable,
            mutualsAvailable: value.mutualsAvailable, connectionsAvailable: value.connectionsAvailable,
            boards: value.board.map(Self.profileBoard))
    }
    public func profileEffect(sku: Snowflake) async throws -> ProfileEffect? {
        guard sku != 0 else { return nil }
        return Self.profileEffect(try await client.profileEffect(sku: sku))
    }
    /// A layer whose artwork address the core could not build is dropped rather than drawn as a
    /// broken image; an effect with no usable layer is dropped entirely.
    nonisolated static func profileEffect(_ value: ProfileEffectView?) -> ProfileEffect? {
        guard let value else { return nil }
        let layers = value.layers.compactMap { layer -> ProfileEffectLayer? in
            guard let url = httpsURL(layer.url) else { return nil }
            return ProfileEffectLayer(
                url: url, z: Int(layer.z),
                startMilliseconds: Int(clamping: layer.startMs),
                durationMilliseconds: Int(clamping: layer.durationMs),
                loopDelayMilliseconds: Int(clamping: layer.loopDelayMs),
                isLooping: layer.looping, x: Int(layer.x), y: Int(layer.y),
                width: layer.width == 0 ? nil : Int(layer.width),
                height: layer.height == 0 ? nil : Int(layer.height))
        }
        guard !layers.isEmpty else { return nil }
        return ProfileEffect(sku: value.sku, layers: layers)
    }
    public func channelFollowers(channel: Snowflake) async throws -> [ChannelFollower] {
        guard channel != 0 else { return [] }
        return try await client.channelFollowers(channel: channel).map(Self.channelFollower)
    }
    /// A follower that omits its target channel is still a follower, so it is kept: the webhook
    /// id alone is enough to undo the follow.
    nonisolated static func channelFollower(_ value: ChannelFollowerView) -> ChannelFollower {
        ChannelFollower(webhookID: value.webhookId,
                        channelID: value.channelId == 0 ? nil : value.channelId,
                        guildID: value.guildId == 0 ? nil : value.guildId,
                        name: value.name)
    }
    public func unfollowChannel(channel: Snowflake, webhook: Snowflake) async throws {
        guard channel != 0, webhook != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.unfollowChannel(channel: channel, webhook: webhook)
    }
    public func profileFrame(sku: Snowflake) async throws -> ProfileFrame? {
        guard sku != 0 else { return nil }
        return Self.profileFrame(try await client.profileFrame(sku: sku))
    }
    /// A frame with no usable layer is dropped rather than drawn as an empty decoration.
    nonisolated static func profileFrame(_ value: ProfileFrameView?) -> ProfileFrame? {
        guard let value else { return nil }
        let layers = value.layers.compactMap { layer -> ProfileFrameLayer? in
            guard layer.id != 0 else { return nil }
            let kind: FrameLayerKind
            switch layer.kind {
            case .staple: kind = .staple
            case .rail: kind = .rail
            case .border: kind = .border
            }
            let anchor: FrameAnchor
            switch layer.anchor {
            case .top: anchor = .top
            case .bottom: anchor = .bottom
            case .center: anchor = .center
            }
            return ProfileFrameLayer(id: layer.id, kind: kind, isFront: layer.front,
                                     anchor: anchor, isResponsive: layer.responsive)
        }
        guard !layers.isEmpty else { return nil }
        return ProfileFrame(sku: value.sku, label: value.label,
                            innerWidth: Int(clamping: value.innerWidth),
                            overflowTop: Int(clamping: value.overflowTop),
                            overflowBottom: Int(clamping: value.overflowBottom),
                            overflowHorizontal: Int(clamping: value.overflowHorizontal),
                            layers: layers)
    }
    public func createGroupDM(recipients: [Snowflake]) async throws -> PrivateChannel {
        guard let own = client.accountProjection().user?.id else { throw DiscordServiceError.unknownChannel }
        let unique = Array(Set(recipients)).sorted()
        guard (2...9).contains(unique.count), !unique.contains(own), !unique.contains(0) else {
            throw DiscordServiceError.unknownChannel
        }
        let channel = try await client.createGroupDm(recipients: unique)
        return Self.privateChannels([channel])[0]
    }
    public func editGroupDM(channel: Snowflake, name: String?, clearName: Bool, icon: String?, clearIcon: Bool) async throws -> PrivateChannel {
        guard channel != 0, !(name != nil && clearName), !(icon != nil && clearIcon), name != nil || clearName || icon != nil || clearIcon else {
            throw DiscordServiceError.unknownChannel
        }
        let value = try await client.editGroupDm(channel: channel, name: name, clearName: clearName, icon: icon, clearIcon: clearIcon)
        return Self.privateChannels([value])[0]
    }
    public func addGroupRecipient(channel: Snowflake, user: Snowflake) async throws {
        guard channel != 0, user != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.addGroupRecipient(channel: channel, user: user)
    }
    public func removeGroupRecipient(channel: Snowflake, user: Snowflake) async throws {
        guard channel != 0, user != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.removeGroupRecipient(channel: channel, user: user)
    }
    public func leaveChannel(_ channel: Snowflake) async throws {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.leaveChannel(channel: channel)
    }
    public func leaveGroupDM(_ channel: Snowflake) async throws {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.leaveGroupDm(channel: channel)
    }
    public func invitePreview(code: String) async throws -> InvitePreview {
        let value = try await client.invitePreview(code: code)
        return InvitePreview(
            code: value.code, guildID: value.guildId, guildName: value.guildName,
            guildIconURL: value.guildIconUrl.flatMap(URL.init(string:)), guildDescription: value.guildDescription,
            channelID: value.channelId, channelName: value.channelName,
            inviter: value.inviter.map(Self.user),
            memberCount: value.memberCount.map { Int(clamping: $0) },
            presenceCount: value.presenceCount.map { Int(clamping: $0) },
            expiresAt: Self.isoDate(value.expiresAt))
    }
    public func joinInvite(code: String) async throws -> JoinedGuild {
        let value = try await CaptchaRetry.run { captcha in try await client.joinInvite(code: code, captcha: captcha) }
        return JoinedGuild(id: value.id, name: value.name)
    }
    public func leaveGuild(_ guild: Snowflake) async throws {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.leaveGuild(guild: guild)
    }
    public func guildMember(guild: Snowflake, user: Snowflake) async throws -> Member? {
        guard guild != 0, user != 0 else { throw DiscordServiceError.unknownChannel }
        let roles = client.guildMembers(guildId: guild).roles ?? []
        return try await client.guildMember(guild: guild, user: user).flatMap { Self.member($0, roles: roles) }
    }
    public func userBadges(user: Snowflake?) async throws -> [UserBadge] {
        if let user, user == 0 { throw DiscordServiceError.unknownChannel }
        return try await client.userBadges(user: user).map(Self.badge)
    }
    func accountGIFFavorites(account: Snowflake, change: AccountGIFFavoriteChange?) async throws -> AccountGIFFavorites {
        let patch = change.map {
            GifFavoriteChange(version: $0.version, item: GifFavoriteItem(url: $0.favorite.link,
                source: $0.favorite.source?.absoluteString ?? "", width: $0.favorite.width, height: $0.favorite.height), saved: $0.saved)
        }
        let result = try await client.accountGifFavorites(user: account, change: patch)
        return AccountGIFFavorites(version: result.version, favorites: result.items.compactMap {
            FavoriteGIF(accountLink: $0.url, source: $0.source, width: $0.width, height: $0.height)
        })
    }

    public func searchGIFs(query: String?) async throws -> [GIFSearchResult] {
        let locale = Locale.current.identifier(.bcp47)
        return try await client.searchGifs(query: query, locale: locale).compactMap { row in
            guard let url = URL(string: row.url) else { return nil }
            return GIFSearchResult(id: row.id, title: row.title, url: url, previewURL: row.previewUrl.flatMap(URL.init(string:)),
                                   source: row.source.flatMap(URL.init(string:)), width: row.width, height: row.height)
        }
    }
    public func shopCollections() async throws -> [ShopCollection]? {
        try await client.shopCollections()?.map { collection in
            ShopCollection(id: collection.id, name: collection.name, summary: collection.summary,
                           banner: collection.bannerUrl.flatMap(URL.init(string:)),
                           items: collection.items.map {
                               .init(id: $0.id, name: $0.name, summary: $0.summary, cosmetics: $0.cosmetics.compactMap(Self.cosmetic))
                           })
        }
    }
    nonisolated static func cosmetic(_ value: CatalogCosmeticView) -> ShopCosmetic? {
        switch value {
        case .decoration(let value): decoration(value).map(ShopCosmetic.decoration)
        case .nameplate(let value): nameplate(value).map(ShopCosmetic.nameplate)
        case .effect(let sku, let preview): .effect(sku: sku, preview: preview.flatMap(URL.init(string:)))
        }
    }
    public func activeQuests() async throws -> [ShopQuest]? {
        let now = Date()
        return try await client.currentQuests()?.map { quest in
            ShopQuest(id: quest.id, name: quest.name, game: quest.game, reward: quest.reward, orbs: quest.orbs,
                      expiresAt: quest.expiresAt.flatMap(ShopQuest.date), percent: quest.percent.map(Int.init),
                      completed: quest.completed, claimed: quest.claimed)
        }.filter { $0.expiresAt.map { $0 > now } ?? true }
    }
    public func orbsBalance() async throws -> UInt64? { try await client.orbsBalance() }
    public func editableBadges() async throws -> [UserBadge] {
        try await client.editableBadges().map(Self.badge)
    }
    nonisolated private static func badge(_ badge: UserBadgeView) -> UserBadge {
        UserBadge(badgeID: badge.badgeId, name: badge.name, description: badge.description,
                      owned: badge.owned, hidden: badge.hidden, isEarnable: badge.isEarnable,
                      iconURL: badge.iconUrl.flatMap(URL.init(string:)),
                      rarity: badge.rarity.flatMap(BadgeRarity.init(rawValue:)),
                      currentTier: badge.currentTier, nextTier: badge.nextTier,
                      infoLabel: badge.infoLabel,
                      tiers: badge.tiers.map {
                          BadgeTier(key: $0.key, name: $0.name,
                                    iconURL: $0.iconUrl.flatMap(URL.init(string:)),
                                    milestone: $0.milestoneText)
                      },
                      progress: badge.progressCurrent.flatMap { current in
                          badge.progressThreshold.map {
                              BadgeProgress(current: current, threshold: $0, label: badge.progressLabel)
                          }
                      },
                      obtainedAt: badge.obtainedAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000) })
    }
    public func saveBadgeSettings(_ settings: BadgeSettings) async throws -> BadgeSettings {
        let saved = try await client.saveBadgeSettings(
            settings: BadgeSettingsView(order: settings.order, hidden: settings.hidden))
        return BadgeSettings(order: saved.order, hidden: saved.hidden)
    }
    public func ringCall(channel: Snowflake, recipient: Snowflake?) async throws {
        guard channel != 0, recipient != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.ringCall(channel: channel, recipient: recipient)
    }
    public func stopRinging(channel: Snowflake) async throws {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.stopRinging(channel: channel)
    }
    public func guildProfile(guild: Snowflake) async throws -> GuildProfile {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let view = try await client.guildProfile(guild: guild)
        return GuildProfile(
            id: view.id,
            name: view.name,
            iconHash: view.iconHash,
            description: view.description,
            brandColor: view.brandColor,
            traits: view.traits.map {
                GuildProfileTrait(label: $0.label, emojiName: $0.emojiName,
                                  emojiID: $0.emojiId, emojiAnimated: $0.emojiAnimated,
                                  position: $0.position)
            },
            onlineCount: view.onlineCount.map { Int(clamping: $0) },
            memberCount: view.memberCount.map { Int(clamping: $0) }
        )
    }
    public func searchGuildMembers(guild: Snowflake, query: String, limit: Int) async throws -> [Member] {
        guard guild != 0, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let roles = client.guildMembers(guildId: guild).roles ?? []
        return try await client.searchGuildMembers(guild: guild, query: query, limit: UInt32(clamping: limit))
            .compactMap { Self.member($0, roles: roles) }
    }
    public func searchMembers(guild: Snowflake, filter: MemberSearchFilter) async throws -> MemberSearchPage {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let roles = client.guildMembers(guildId: guild).roles ?? []
        let request = MemberSearchRequest(
            query: filter.query.trimmingCharacters(in: .whitespacesAndNewlines),
            roleIds: filter.roleIDs,
            joinedAfterMs: filter.joinedAfter.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) },
            sort: UInt8(clamping: filter.sort.rawValue),
            afterUserId: filter.after?.userID,
            afterJoinedAtMs: filter.after.map { Int64(($0.joinedAt.timeIntervalSince1970 * 1000).rounded()) }
        )
        let page = try await client.memberSearch(guild: guild, request: request)
        let members = page.members.compactMap { Self.member($0, roles: roles) }
        // Discord needs both cursor halves, so a page whose last member has no parseable
        // join date ends the walk rather than guessing a position.
        let next = page.nextUserId.flatMap { user in
            page.nextJoinedAtMs.map { ms in
                MemberSearchCursor(userID: user, joinedAt: Date(timeIntervalSince1970: Double(ms) / 1000))
            }
        }
        return MemberSearchPage(members: members, total: Int(clamping: page.total), next: next)
    }
    public func modifyGuildMember(guild: Snowflake, user: Snowflake, nick: String?, clearNick: Bool, roles: [Snowflake]?) async throws -> Member {
        guard guild != 0, user != 0, !(nick != nil && clearNick) else { throw DiscordServiceError.unknownChannel }
        let value = try await client.modifyGuildMember(guild: guild, user: user, nick: nick, clearNick: clearNick, roles: roles)
        guard let member = Self.member(value, roles: client.guildMembers(guildId: guild).roles ?? []) else {
            throw DiscordServiceError.unknownChannel
        }
        return member
    }
    public func addGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws {
        guard guild != 0, user != 0, role != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.addGuildMemberRole(guild: guild, user: user, role: role)
    }
    public func removeGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws {
        guard guild != 0, user != 0, role != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.removeGuildMemberRole(guild: guild, user: user, role: role)
    }
    public func kickGuildMember(guild: Snowflake, user: Snowflake) async throws {
        guard guild != 0, user != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.kickGuildMember(guild: guild, user: user)
    }
    public func timeoutGuildMember(guild: Snowflake, user: Snowflake, until: Date?) async throws -> Member {
        guard guild != 0, user != 0 else { throw DiscordServiceError.unknownChannel }
        let value = try await client.timeoutGuildMember(guild: guild, user: user,
                                                        until: until.map(Self.isoString))
        guard let member = Self.member(value, roles: client.guildMembers(guildId: guild).roles ?? []) else {
            throw DiscordServiceError.unknownChannel
        }
        return member
    }
    public func moveMemberVoice(guild: Snowflake, user: Snowflake, channel: Snowflake?) async throws -> Member {
        guard guild != 0, user != 0, channel != 0 else { throw DiscordServiceError.unknownChannel }
        let value = try await client.moveMemberVoice(guild: guild, user: user, channel: channel)
        guard let member = Self.member(value, roles: client.guildMembers(guildId: guild).roles ?? []) else {
            throw DiscordServiceError.unknownChannel
        }
        return member
    }
    public func setMemberVoiceState(guild: Snowflake, user: Snowflake, mute: Bool?, deaf: Bool?) async throws -> Member {
        guard guild != 0, user != 0, mute != nil || deaf != nil else { throw DiscordServiceError.unknownChannel }
        let value = try await client.setMemberVoiceState(guild: guild, user: user, mute: mute, deaf: deaf)
        guard let member = Self.member(value, roles: client.guildMembers(guildId: guild).roles ?? []) else {
            throw DiscordServiceError.unknownChannel
        }
        return member
    }

    public func voiceParticipants(guild: Snowflake, channel: Snowflake) async throws -> [VoiceParticipant] {
        // A direct-message call has no guild, and the core reads a guild of zero as the
        // guild-less roster such a call carries.
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        // A private call does not set `self_stream` on its participants, so a live stream is
        // the only signal that someone there is sharing their screen.
        return Self.voiceParticipants(client.voiceStates(guild: guild, channel: channel),
                                      streams: client.channelStreams(channel: channel))
    }
    public func sendVoiceChannelEffect(channel: Snowflake, emojiID: Snowflake?, emojiName: String?, animationID: UInt32) async throws {
        try await client.sendVoiceChannelEffect(channel: channel, emojiId: emojiID,
                                                emojiName: emojiName, animationId: animationID)
    }
    nonisolated static func voiceChannelEffect(_ view: VoiceChannelEffectView) -> VoiceChannelEffect {
        VoiceChannelEffect(channelID: view.channel, userID: view.user,
                           emojiID: view.emojiId, emojiName: view.emojiName,
                           animationType: view.animationType, animationID: view.animationId,
                           soundID: view.soundId, soundVolume: view.soundVolume)
    }
    public func threadRoster(thread: Snowflake) async -> ThreadRoster? {
        guard thread != 0, let view = client.threadRoster(thread: thread) else { return nil }
        return ThreadRoster(threadID: view.threadId,
                            memberCount: view.memberCount,
                            members: view.members.map {
                                ThreadMember(userID: $0.userId,
                                             joinTimestamp: $0.joinTimestamp,
                                             flags: $0.flags,
                                             name: $0.displayName)
                            })
    }
    nonisolated static func voiceParticipants(_ views: [VoiceStateView], streams: [StreamView]) -> [VoiceParticipant] {
        // A member can only share one screen at a time, so the last stream for a user wins.
        var byUser: [Snowflake: StreamView] = [:]
        for stream in streams {
            guard let user = stream.userId else { continue }
            byUser[user] = stream
        }
        return views.map { view in
            var participant = voiceParticipant(view)
            if let stream = byUser[view.userId] {
                participant.streaming = true
                participant.streamViewers = stream.viewerCount
                participant.streamPaused = stream.paused ?? false
            }
            return participant
        }
    }
    nonisolated static func voiceParticipant(_ view: VoiceStateView) -> VoiceParticipant {
        VoiceParticipant(user: view.userId, muted: view.mute ?? false, deafened: view.deaf ?? false,
                         selfMuted: view.selfMute ?? false, selfDeafened: view.selfDeaf ?? false,
                         suppressed: view.suppress ?? false,
                         requestedToSpeak: view.requestToSpeak != nil,
                         speaking: view.speaking, speakingSoundboard: view.speakingSoundboard,
                         cameraOn: view.selfVideo, streaming: view.selfStream)
    }
    public func stageInstance(channel: Snowflake) async throws -> StageInstance? {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.stageInstance(channel: channel).map(Self.stageInstance)
    }
    public func startStage(channel: Snowflake, topic: String, privacyLevel: UInt8?, sendStartNotification: Bool?) async throws -> StageInstance {
        guard channel != 0, StageInstance.validationFailure(topic: topic) == nil else {
            throw DiscordServiceError.unknownChannel
        }
        return Self.stageInstance(try await client.createStageInstance(
            channel: channel, topic: topic, privacyLevel: privacyLevel,
            sendStartNotification: sendStartNotification))
    }
    public func modifyStage(channel: Snowflake, topic: String?, privacyLevel: UInt8?) async throws -> StageInstance {
        guard channel != 0, topic != nil || privacyLevel != nil,
              topic.map({ StageInstance.validationFailure(topic: $0) == nil }) ?? true else {
            throw DiscordServiceError.unknownChannel
        }
        return Self.stageInstance(try await client.modifyStageInstance(
            channel: channel, topic: topic, privacyLevel: privacyLevel))
    }
    public func endStage(channel: Snowflake) async throws {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteStageInstance(channel: channel)
    }
    public func requestToSpeak(guild: Snowflake, channel: Snowflake, user: Snowflake?,
                               timestamp: Date?) async throws {
        guard guild != 0, channel != 0, user.map({ $0 != 0 }) ?? true else {
            throw DiscordServiceError.unknownChannel
        }
        let stamp = timestamp.map(Self.isoString)
        if let user {
            try await client.requestToSpeakFor(guild: guild, channel: channel, user: user, timestamp: stamp)
        } else {
            try await client.requestToSpeak(guild: guild, channel: channel, timestamp: stamp)
        }
    }
    public func setVoiceSuppressed(guild: Snowflake, user: Snowflake, suppressed: Bool) async throws {
        guard guild != 0, user != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.setVoiceSuppressed(guild: guild, user: user, suppressed: suppressed)
    }
    public func setSelfVoiceSuppressed(guild: Snowflake, suppressed: Bool) async throws {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.setSelfVoiceSuppressed(guild: guild, suppressed: suppressed)
    }
    /// The core reports the privacy level as a raw number, so a level this build does not
    /// know reads as guild-only.
    nonisolated static func stageInstance(_ view: StageInstanceView) -> StageInstance {
        StageInstance(id: view.id, channelID: view.channelId ?? 0, topic: view.topic,
                      privacyLevel: StageInstance.PrivacyLevel(rawValue: view.privacyLevel) ?? .guildOnly,
                      discoverableDisabled: view.discoverableDisabled)
    }

    nonisolated static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
    public func banGuildMember(guild: Snowflake, user: Snowflake, deleteMessageSeconds: Int?) async throws {
        guard guild != 0, user != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.banGuildMember(guild: guild, user: user,
                                        deleteMessageSeconds: deleteMessageSeconds.map { UInt32(clamping: $0) })
    }
    public func unbanGuildMember(guild: Snowflake, user: Snowflake) async throws {
        guard guild != 0, user != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.unbanGuildMember(guild: guild, user: user)
    }
    public func guildBans(guild: Snowflake, limit: Int, before: Snowflake?) async throws -> [GuildBan] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let bans = try await client.guildBans(guild: guild, limit: UInt32(clamping: limit), before: before)
        return bans.map { GuildBan(user: Self.user($0.user), reason: $0.reason) }
    }
    public func guildAuditLog(guild: Snowflake, limit: Int, filter: AuditLogFilter) async throws -> AuditLogPage {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let page = try await client.guildAuditLog(
            guild: guild, limit: UInt32(clamping: limit),
            filter: AuditLogFilterView(userId: filter.userID, actionType: filter.actionType.map(UInt16.init(clamping:)),
                                       before: filter.before, after: filter.after))
        return AuditLogPage(entries: page.entries.map(Self.auditLogEntry),
                            users: page.users.map(Self.user))
    }
    /// The core renders both sides of a change as text, so a nil side means the field
    /// was created or removed rather than left unchanged.
    nonisolated static func auditLogChange(_ view: AuditLogChangeView) -> AuditLogChange {
        AuditLogChange(key: view.key, oldValue: view.oldValue, newValue: view.newValue)
    }
    nonisolated static func auditLogEntry(_ view: AuditLogEntryView) -> AuditLogEntry {
        AuditLogEntry(id: view.id, actionType: view.actionType, userID: view.userId,
                      targetID: view.targetId, reason: view.reason,
                      changes: view.changes.map { Self.auditLogChange($0) },
                      options: view.options)
    }
    public func createGuildRole(guild: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?) async throws -> Role {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.role(try await client.createGuildRole(guild: guild, name: name, color: color.map(UInt64.init),
                                                          hoist: hoist, mentionable: mentionable))
    }
    public func modifyGuildRole(guild: Snowflake, role: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?, permissions: UInt64?) async throws -> Role {
        guard guild != 0, role != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.role(try await client.modifyGuildRole(guild: guild, role: role, name: name, color: color.map(UInt64.init),
                                                          hoist: hoist, mentionable: mentionable,
                                                          permissions: permissions.map(String.init)))
    }
    public func deleteGuildRole(guild: Snowflake, role: Snowflake) async throws {
        guard guild != 0, role != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteGuildRole(guild: guild, role: role)
    }
    public func modifyGuildRolePositions(guild: Snowflake, positions: [(role: Snowflake, position: Int)]) async throws -> [Role] {
        guard guild != 0, !positions.isEmpty, positions.allSatisfy({ $0.role != 0 }) else {
            throw DiscordServiceError.unknownChannel
        }
        let values = positions.map { GuildRolePosition(id: $0.role, position: Int64($0.position)) }
        return try await client.modifyGuildRolePositions(guild: guild, positions: values).map(Self.role)
    }
    public func createGuildEmoji(guild: Snowflake, name: String, image: String, roles: [Snowflake]?) async throws -> CustomEmoji {
        guard guild != 0, !name.isEmpty, !image.isEmpty else { throw DiscordServiceError.unknownChannel }
        return Self.emoji(try await client.createGuildEmoji(guild: guild, name: name, image: image, roles: roles))
    }
    public func modifyGuildEmoji(guild: Snowflake, emoji: Snowflake, name: String?, roles: [Snowflake]?) async throws -> CustomEmoji {
        guard guild != 0, emoji != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.emoji(try await client.modifyGuildEmoji(guild: guild, emoji: emoji, name: name, roles: roles))
    }
    public func deleteGuildEmoji(guild: Snowflake, emoji: Snowflake) async throws {
        guard guild != 0, emoji != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteGuildEmoji(guild: guild, emoji: emoji)
    }
    public func createGuildSticker(guild: Snowflake, name: String, description: String, tags: String, image: String) async throws -> Sticker {
        guard guild != 0, !name.isEmpty, !image.isEmpty else { throw DiscordServiceError.unknownChannel }
        return Self.sticker(try await client.createGuildSticker(guild: guild, name: name, description: description,
                                                                tags: tags, image: image))
    }
    public func modifyGuildSticker(guild: Snowflake, sticker: Snowflake, name: String?, description: String?, tags: String?) async throws -> Sticker {
        guard guild != 0, sticker != 0, name != nil || description != nil || tags != nil else {
            throw DiscordServiceError.unknownChannel
        }
        return Self.sticker(try await client.modifyGuildSticker(guild: guild, sticker: sticker, name: name,
                                                                description: description, tags: tags))
    }
    public func deleteGuildSticker(guild: Snowflake, sticker: Snowflake) async throws {
        guard guild != 0, sticker != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteGuildSticker(guild: guild, sticker: sticker)
    }
    /// The core reports colour 0 for "no colour", which `Role` spells as nil.
    nonisolated static func role(_ value: GuildRoleView) -> Role {
        Role(id: value.id, name: value.name, color: value.color == 0 ? nil : UInt32(clamping: value.color),
             position: Int(clamping: value.position), isHoisted: value.hoist,
             isMentionable: value.mentionable, isManaged: value.managed,
             permissions: UInt64(value.permissions) ?? 0)
    }
    public func editChannel(_ channel: Channel, name: String?, topic: String?, clearTopic: Bool, slowmode: Int?, nsfw: Bool?) async throws -> Channel {
        guard channel.id != 0, channel.guildID != 0, !(topic != nil && clearTopic),
              name != nil || topic != nil || clearTopic || slowmode != nil || nsfw != nil else {
            throw DiscordServiceError.unknownChannel
        }
        let value = try await client.editChannel(channel: channel.id, name: name, topic: topic, clearTopic: clearTopic,
                                                 slowmode: slowmode.map { UInt32(clamping: $0) }, nsfw: nsfw)
        guard let kind = Self.channelKind(value.kind) else { throw DiscordServiceError.unknownChannel }
        return Channel(id: value.id, guildID: channel.guildID, name: value.name, kind: kind,
                       parentID: value.parentId, position: Int(value.position), topic: value.topic,
                       isNSFW: value.nsfw ?? channel.isNSFW, slowmode: Int(value.slowmode),
                       threadKind: channel.threadKind, threadArchived: channel.threadArchived,
                       rtcRegion: value.rtcRegion)
    }
    public func createGuildChannel(guild: Snowflake, name: String, kind: ChannelKind, parent: Snowflake?, topic: String?, region: String?) async throws -> Channel {
        guard guild != 0, !name.isEmpty else { throw DiscordServiceError.unknownChannel }
        let wireKind: UInt32 = switch kind {
        case .text: 0
        case .voice: 2
        case .category: 4
        case .announcement: 5
        case .stage: 13
        case .forum: 15
        case .media: 16
        }
        let value = try await client.createGuildChannel(guild: guild, name: name, kind: wireKind, parent: parent, topic: topic, region: region)
        guard let resultKind = Self.channelKind(value.kind) else { throw DiscordServiceError.unknownChannel }
        return Channel(id: value.id, guildID: guild, name: value.name, kind: resultKind,
                       parentID: value.parentId, position: Int(value.position), topic: value.topic,
                       isNSFW: value.nsfw ?? false, slowmode: Int(value.slowmode), rtcRegion: value.rtcRegion)
    }
    public func deleteChannel(_ channel: Snowflake) async throws {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteChannel(channel: channel)
    }
    nonisolated static func voiceRegion(_ view: VoiceRegionView) -> VoiceRegion {
        VoiceRegion(id: view.id, name: view.name, isOptimal: view.optimal,
                    isDeprecated: view.deprecated, isCustom: view.custom,
                    isPrimary: view.primary)
    }
    public func voiceRegions() async throws -> [VoiceRegion] {
        try await client.voiceRegions().map(Self.voiceRegion)
    }
    public func guildVoiceRegions(guild: Snowflake) async throws -> [VoiceRegion] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildVoiceRegions(guild: guild).map(Self.voiceRegion)
    }
    public func setChannelRegion(_ channel: Snowflake, region: String?) async throws -> Channel {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        let value = try await client.setChannelRegion(channel: channel, region: region)
        guard let kind = Self.channelKind(value.kind), let guild = value.guildId else {
            throw DiscordServiceError.unknownChannel
        }
        return Channel(id: value.id, guildID: guild, name: value.name, kind: kind,
                       parentID: value.parentId, position: Int(value.position), topic: value.topic,
                       isNSFW: value.nsfw ?? false, slowmode: Int(value.slowmode), rtcRegion: value.rtcRegion)
    }
    public func setVoiceChannelStatus(channel: Snowflake, status: String?) async throws {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        // An empty string is the same as no status, so the UI has one case to draw.
        let trimmed = status?.trimmingCharacters(in: .whitespacesAndNewlines)
        try await client.setVoiceChannelStatus(channel: channel,
                                               status: (trimmed?.isEmpty ?? true) ? nil : trimmed)
    }
    public func channelPermissionOverwrites(channel: Snowflake) async throws -> [PermissionOverwrite] {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        // Not known is an error, not an empty list, or saving would drop what is there.
        guard let known = client.channelPermissionOverwrites(channel: channel) else { throw DiscordServiceError.unknownChannel }
        return known.map(Self.permissionOverwrite)
    }
    /// A nil or unparseable bitfield carries no known bits, so it reads as 0.
    nonisolated static func permissionOverwrite(_ value: PermissionOverwriteView) -> PermissionOverwrite {
        PermissionOverwrite(target: value.target, isRole: value.kind == 0,
                            allow: value.allow.flatMap { UInt64($0) } ?? 0,
                            deny: value.deny.flatMap { UInt64($0) } ?? 0)
    }
    public func setChannelPermissionOverwrite(channel: Snowflake, target: Snowflake, isRole: Bool, allow: UInt64, deny: UInt64) async throws {
        guard channel != 0, target != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.setChannelPermissionOverwrite(channel: channel, target: target, kind: isRole ? 0 : 1,
                                                       allow: String(allow), deny: String(deny))
    }
    public func deleteChannelPermissionOverwrite(channel: Snowflake, target: Snowflake) async throws {
        guard channel != 0, target != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteChannelPermissionOverwrite(channel: channel, target: target)
    }
    public func channelWebhooks(channel: Snowflake) async throws -> [Webhook] {
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.channelWebhooks(channel: channel).map(Self.webhook)
    }
    public func createChannelWebhook(channel: Snowflake, name: String, avatar: String?) async throws -> Webhook {
        guard channel != 0, !name.isEmpty else { throw DiscordServiceError.unknownChannel }
        return Self.webhook(try await client.createChannelWebhook(channel: channel, name: name, avatar: avatar))
    }
    public func deleteWebhook(_ webhook: Snowflake) async throws {
        guard webhook != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteWebhook(webhook: webhook)
    }
    public func guildWebhooks(guild: Snowflake) async throws -> [Webhook] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildWebhooks(guild: guild).map(Self.webhook)
    }
    public func modifyWebhook(_ webhook: Snowflake, name: String?, channel: Snowflake?,
                              avatar: String?) async throws -> Webhook {
        guard webhook != 0 else { throw DiscordServiceError.unknownChannel }
        if let channel, channel == 0 { throw DiscordServiceError.unknownChannel }
        if let name, name.isEmpty { throw DiscordServiceError.unknownChannel }
        if let avatar, avatar.isEmpty { throw DiscordServiceError.unknownChannel }
        return Self.webhook(try await client.modifyWebhook(webhook: webhook, name: name,
                                                           channel: channel, avatar: avatar))
    }
    nonisolated static func webhook(_ value: WebhookView) -> Webhook {
        Webhook(id: value.id, name: value.name, channelID: value.channelId,
                guildID: value.guildId, token: value.token,
                avatarURL: value.avatarUrl.flatMap(URL.init(string:)),
                owner: value.user.map(Self.user), applicationID: value.applicationId)
    }
    public func setPresence(status: PresenceStatus, customStatus: String?) async throws {
        let wire: String
        switch status {
        case .online: wire = "online"
        case .idle: wire = "idle"
        case .dnd: wire = "dnd"
        case .offline: wire = "invisible"
        case .unknown: throw DiscordServiceError.unknownChannel
        }
        try client.setPresence(status: wire, customStatus: customStatus)
    }
    public func requestMembers(guild: Snowflake) async throws {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        try client.requestGuildMembers(guildId: guild)
    }
    public func guildEmojis(guild: Snowflake) async throws -> [CustomEmoji] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildEmojis(guild: guild).map(Self.emoji)
    }
    public func guildStickers(guild: Snowflake) async throws -> [Sticker] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildStickers(guild: guild).map(Self.sticker)
    }
    public func stickerPacks() async throws -> [StickerPack] {
        try await client.stickerPacks().map(Self.stickerPack)
    }
    public func sticker(_ sticker: Snowflake) async throws -> Sticker {
        guard sticker != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.sticker(try await client.sticker(sticker: sticker))
    }
    public func streamPreview(key: String) async throws -> URL? {
        guard !key.isEmpty else { return nil }
        return try await client.streamPreview(key: key).flatMap(URL.init(string:))
    }
    public func sendSticker(channel: Snowflake, sticker: Snowflake, nonce: String) async throws -> Message {
        Self.message(try await client.sendSticker(channel: channel, sticker: sticker, nonce: nonce))
    }
    public func automodRules(guild: Snowflake) async throws -> [AutoModRule] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.automodRules(guild: guild).map(Self.autoModRule)
    }
    public func createAutoModRule(_ draft: AutoModRuleDraft, guild: Snowflake) async throws -> AutoModRule {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.autoModRule(try await client.createAutomodRule(
            guild: guild, name: draft.name, eventType: draft.eventType.rawValue,
            triggerType: draft.triggerType.rawValue, keywordFilter: draft.keywords,
            regexPatterns: draft.regexPatterns, presets: Data(draft.presets.map(\.rawValue)),
            allowList: draft.allowList,
            mentionLimit: draft.mentionLimit.map { UInt64(clamping: $0) },
            blockMessage: draft.blockMessage, alertChannel: draft.alertChannel,
            timeoutSeconds: draft.timeoutSeconds.map { UInt64(clamping: $0) },
            exemptRoles: draft.exemptRoles, exemptChannels: draft.exemptChannels,
            enabled: draft.enabled))
    }
    public func modifyAutomodRule(guild: Snowflake, rule: Snowflake, enabled: Bool?, name: String?) async throws -> AutoModRule {
        guard guild != 0, rule != 0, enabled != nil || name != nil else { throw DiscordServiceError.unknownChannel }
        return Self.autoModRule(try await client.modifyAutomodRule(guild: guild, rule: rule, enabled: enabled, name: name))
    }
    public func deleteAutomodRule(guild: Snowflake, rule: Snowflake) async throws {
        guard guild != 0, rule != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteAutomodRule(guild: guild, rule: rule)
    }
    public func scheduledEvents(guild: Snowflake) async throws -> [ScheduledEvent] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildScheduledEvents(guild: guild).map(Self.scheduledEvent)
    }
    public func createScheduledEvent(guild: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent {
        guard guild != 0, let name = draft.name, !name.isEmpty,
              let start = draft.start, let entityType = draft.entityType else {
            throw DiscordServiceError.unknownChannel
        }
        if let failure = draft.validationFailure { throw DiscordServiceError.sendFailed(failure.message) }
        return Self.scheduledEvent(try await client.createGuildScheduledEvent(
            guild: guild, name: name, description: draft.description,
            scheduledStartTime: Self.isoString(start),
            scheduledEndTime: draft.end.map(Self.isoString),
            entityType: entityType.rawValue,
            channel: draft.channelID, location: draft.location, image: draft.image,
            recurrenceRule: draft.recurrenceRule.map(Self.recurrenceRuleView)))
    }
    public func modifyScheduledEvent(guild: Snowflake, event: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent {
        guard guild != 0, event != 0, !draft.isEmpty else { throw DiscordServiceError.unknownChannel }
        if let failure = draft.validationFailure { throw DiscordServiceError.sendFailed(failure.message) }
        return Self.scheduledEvent(try await client.modifyGuildScheduledEvent(
            guild: guild, event: event, name: draft.name, description: draft.description,
            scheduledStartTime: draft.start.map(Self.isoString),
            scheduledEndTime: draft.end.map(Self.isoString),
            status: draft.status?.rawValue,
            channel: draft.channelID, location: draft.location,
            image: draft.image, clearImage: draft.clearImage,
            recurrenceRule: draft.recurrenceRule.map(Self.recurrenceRuleView)))
    }
    public func deleteScheduledEvent(guild: Snowflake, event: Snowflake) async throws {
        guard guild != 0, event != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteGuildScheduledEvent(guild: guild, event: event)
    }
    public func scheduledEventInterested(guild: Snowflake, event: Snowflake) async throws -> [User] {
        guard guild != 0, event != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildScheduledEventUsers(guild: guild, event: event).map(Self.user)
    }
    public func scheduledEventExceptions(guild: Snowflake, event: Snowflake) async throws -> [ScheduledEventException] {
        guard guild != 0, event != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildScheduledEventExceptions(guild: guild, event: event)
            .map(Self.scheduledEventException)
    }
    public func createScheduledEventException(guild: Snowflake, event: Snowflake, start: Date?, end: Date?, isCanceled: Bool) async throws -> ScheduledEventException {
        guard guild != 0, event != 0 else { throw DiscordServiceError.unknownChannel }
        // A cancelled occurrence names no time, and a moved one must name a start; the core
        // refuses both mistakes, so the check here only saves a round trip.
        if isCanceled ? (start != nil || end != nil) : start == nil {
            throw DiscordServiceError.unknownChannel
        }
        return Self.scheduledEventException(try await client.createGuildScheduledEventException(
            guild: guild, event: event,
            scheduledStartTime: start.map(Self.isoString),
            scheduledEndTime: end.map(Self.isoString),
            isCanceled: isCanceled))
    }
    public func modifyScheduledEventException(guild: Snowflake, event: Snowflake, exception: Snowflake, start: Date?, end: Date?, isCanceled: Bool) async throws -> ScheduledEventException {
        guard guild != 0, event != 0, exception != 0 else { throw DiscordServiceError.unknownChannel }
        if isCanceled ? (start != nil || end != nil) : start == nil {
            throw DiscordServiceError.unknownChannel
        }
        return Self.scheduledEventException(try await client.modifyGuildScheduledEventException(
            guild: guild, event: event, exception: exception,
            scheduledStartTime: start.map(Self.isoString),
            scheduledEndTime: end.map(Self.isoString),
            isCanceled: isCanceled))
    }
    public func deleteScheduledEventException(guild: Snowflake, event: Snowflake, exception: Snowflake) async throws {
        guard guild != 0, event != 0, exception != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteGuildScheduledEventException(guild: guild, event: event, exception: exception)
    }
    public func welcomeScreen(guild: Snowflake) async throws -> WelcomeScreen {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.welcomeScreen(try await client.guildWelcomeScreen(guild: guild))
    }
    public func modifyWelcomeScreen(guild: Snowflake, description: String?, channels: [WelcomeChannel], enabled: Bool) async throws -> WelcomeScreen {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.welcomeScreen(try await client.modifyGuildWelcomeScreen(
            guild: guild, description: description,
            channels: channels.map {
                WelcomeChannelView(channelId: $0.channelID, description: $0.description,
                                   emojiId: $0.emojiID, emojiName: $0.emojiName)
            },
            enabled: enabled))
    }
    /// Discord does not always echo the guild id, so an unattributed screen projects onto
    /// guild zero instead of failing the read.
    nonisolated static func welcomeScreen(_ view: PaneCordCore.WelcomeScreenView) -> WelcomeScreen {
        WelcomeScreen(
            guildID: view.guildId ?? 0,
            description: view.description,
            channels: view.welcomeChannels.map {
                WelcomeChannel(channelID: $0.channelId, description: $0.description,
                               emojiID: $0.emojiId, emojiName: $0.emojiName)
            })
    }
    /// The core reports the browse fields only for a guild that is listed, so an absent
    /// field stays nil rather than taking a default here.
    nonisolated static func guildDiscovery(_ view: GuildDiscoveryView) -> GuildDiscovery {
        GuildDiscovery(
            guildID: view.guildId,
            primaryCategoryID: view.primaryCategoryId,
            keywords: view.keywords,
            emojiDiscoverable: view.emojiDiscoverable,
            customBrowseEnabled: view.customBrowseEnabled,
            customBrowseDescription: view.customBrowseDescription,
            customBrowsePrimaryColor: view.customBrowsePrimaryColor,
            customBrowseSecondaryColor: view.customBrowseSecondaryColor,
            customBrowseBanner: view.customBrowseBanner,
            customBrowseEmoji: view.customBrowseEmoji,
            customBrowseEmojiID: view.customBrowseEmojiId,
            customBrowseEmojiName: view.customBrowseEmojiName,
            customBrowseEmojiAnimated: view.customBrowseEmojiAnimated)
    }
    nonisolated static func discoveryCategory(_ view: DiscoveryCategoryView) -> DiscoveryCategory {
        DiscoveryCategory(id: view.id, name: view.name, isPrimary: view.primary)
    }
    /// A count the core did not report stays nil, so the row omits it instead of showing zero.
    nonisolated static func discoveryGuild(_ view: DiscoveryGuildView) -> DiscoveryGuild {
        DiscoveryGuild(
            id: view.id,
            name: view.name,
            iconHash: view.icon,
            description: view.description,
            memberCount: view.approximateMemberCount.map { Int(clamping: $0) },
            presenceCount: view.approximatePresenceCount.map { Int(clamping: $0) },
            isVerified: view.verified,
            isPartnered: view.partnered,
            primaryCategoryID: view.primaryCategoryId)
    }
    public func guildDiscovery(guild: Snowflake) async throws -> GuildDiscovery? {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildDiscovery(guild: guild).map(Self.guildDiscovery)
    }
    public func guildDiscoveryCategories(guild: Snowflake) async throws -> [DiscoveryCategory] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildDiscoveryCategories(guild: guild).map(Self.discoveryCategory)
    }
    public func discoveryGuilds(category: Snowflake, offset: Int?, limit: Int?) async throws -> [DiscoveryGuild] {
        guard category != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.discoveryGuilds(category: category,
                                                 offset: offset.map { UInt64(clamping: $0) },
                                                 limit: limit.map { UInt64(clamping: $0) })
            .map(Self.discoveryGuild)
    }
    public func guildDiscoveryValid(guild: Snowflake) async throws -> Bool {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildDiscoveryValid(guild: guild)
    }
    /// A unicode emoji carries no id, so both fields stay optional rather than the row
    /// being dropped.
    nonisolated static func guildPreviewEmoji(_ view: PreviewEmojiView) -> GuildPreviewEmoji {
        GuildPreviewEmoji(id: view.id, name: view.name, isAnimated: view.animated,
                          isAvailable: view.available)
    }
    nonisolated static func guildPreviewSticker(_ view: PreviewStickerView) -> GuildPreviewSticker {
        GuildPreviewSticker(id: view.id, name: view.name, description: view.description,
                            tags: view.tags,
                            formatType: view.formatType.map { Int(clamping: $0) },
                            isAvailable: view.available)
    }
    /// A count the core did not report stays nil, so the sheet omits it instead of showing
    /// zero.
    nonisolated static func guildPreview(_ view: GuildPreviewView) -> GuildPreview {
        GuildPreview(
            id: view.id,
            name: view.name,
            iconHash: view.icon,
            splashHash: view.splash,
            discoverySplashHash: view.discoverySplash,
            description: view.description,
            features: view.features,
            emojis: view.emojis.map(Self.guildPreviewEmoji),
            stickers: view.stickers.map(Self.guildPreviewSticker),
            memberCount: view.approximateMemberCount.map { Int(clamping: $0) },
            presenceCount: view.approximatePresenceCount.map { Int(clamping: $0) })
    }
    public func guildPreview(guild: Snowflake) async throws -> GuildPreview? {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildPreview(guild: guild).map(Self.guildPreview)
    }
    /// A guild without onboarding reads as nil rather than an empty configuration.
    nonisolated static func guildOnboarding(_ view: GuildOnboardingView) -> GuildOnboarding {
        GuildOnboarding(
            guildID: view.guildId,
            enabled: view.enabled,
            defaultChannelIDs: view.defaultChannelIds,
            prompts: view.prompts.map(onboardingPrompt),
            responses: view.responses,
            mode: view.mode)
    }
    nonisolated static func onboardingPrompt(_ view: OnboardingPromptView) -> OnboardingPrompt {
        OnboardingPrompt(
            id: view.id,
            title: view.title,
            singleSelect: view.singleSelect,
            required: view.required,
            inOnboarding: view.inOnboarding,
            options: view.options.map(onboardingPromptOption))
    }
    nonisolated static func onboardingPromptOption(_ view: OnboardingPromptOptionView) -> OnboardingPromptOption {
        OnboardingPromptOption(
            id: view.id,
            title: view.title,
            description: view.description ?? "",
            channelIDs: view.channelIds,
            roleIDs: view.roleIds,
            emojiID: view.emojiId,
            emojiName: view.emojiName)
    }
    nonisolated static func onboardingPromptView(_ prompt: OnboardingPrompt) -> OnboardingPromptView {
        OnboardingPromptView(
            id: prompt.id,
            title: prompt.title,
            singleSelect: prompt.singleSelect,
            required: prompt.required,
            inOnboarding: prompt.inOnboarding,
            options: prompt.options.map { option in
                OnboardingPromptOptionView(
                    id: option.id,
                    title: option.title,
                    description: option.description.isEmpty ? nil : option.description,
                    channelIds: option.channelIDs,
                    roleIds: option.roleIDs,
                    emojiId: option.emojiID,
                    emojiName: option.emojiName)
            })
    }
    public func guildOnboarding(guild: Snowflake) async throws -> GuildOnboarding? {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildOnboarding(guild: guild).map(Self.guildOnboarding)
    }
    public func modifyGuildOnboarding(guild: Snowflake, enabled: Bool, defaultChannelIDs: [Snowflake],
                                      prompts: [OnboardingPrompt], mode: UInt8) async throws -> GuildOnboarding {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.guildOnboarding(try await client.modifyGuildOnboarding(
            guild: guild, enabled: enabled, defaultChannelIds: defaultChannelIDs,
            prompts: prompts.map(Self.onboardingPromptView), mode: mode))
    }
    public func submitGuildOnboarding(guild: Snowflake, answers: OnboardingAnswers) async throws {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.submitGuildOnboarding(
            guild: guild,
            answers: answers.answers.map {
                OnboardingAnswerView(promptId: $0.promptID, optionIds: $0.optionIDs)
            })
    }
    /// An integration Discord reports without an account keeps nil, so the row omits it.
    nonisolated static func guildIntegration(_ view: GuildIntegrationView) -> GuildIntegration {
        GuildIntegration(
            id: view.id,
            name: view.name,
            kind: view.kind,
            enabled: view.enabled,
            account: view.account.map { IntegrationAccount(id: $0.id, name: $0.name) },
            syncing: view.syncing,
            roleConnections: view.roleConnections)
    }
    public func deleteGuildIntegration(guild: Snowflake, integration: Snowflake) async throws {
        guard guild != 0, integration != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteGuildIntegration(guild: guild, integration: integration)
    }
    public func guildIntegrations(guild: Snowflake) async throws -> [GuildIntegration] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildIntegrations(guild: guild).map(Self.guildIntegration)
    }
    nonisolated static func joinRequest(_ view: GuildJoinRequestView) -> GuildJoinRequest {
        GuildJoinRequest(
            id: view.id,
            guildID: view.guildId,
            userID: view.userId,
            createdAt: Self.isoDate(view.createdAt),
            actionedAt: Self.isoDate(view.actionedAt),
            actionedByUserID: view.actionedByUserId,
            interviewChannelID: view.interviewChannelId,
            applicationStatus: view.applicationStatus,
            formResponses: view.formResponses.map {
                JoinRequestFormResponse(fieldType: $0.fieldType, label: $0.label, values: $0.values)
            },
            user: view.user.map(Self.user))
    }
    nonisolated static func joinRequestStatus(_ status: JoinRequestStatus) -> JoinRequestStatusView {
        switch status {
        case .submitted: .submitted
        case .approved: .approved
        case .rejected: .rejected
        }
    }
    nonisolated static func joinRequestAction(_ action: JoinRequestAction) -> JoinRequestActionView {
        switch action {
        case .approve: .approve
        case .reject: .reject
        }
    }
    public func guildJoinRequests(guild: Snowflake, status: JoinRequestStatus, limit: UInt32?,
                                  after: String?) async throws -> [GuildJoinRequest] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildJoinRequests(guild: guild, status: Self.joinRequestStatus(status),
                                                  limit: limit, after: after)
            .map(Self.joinRequest)
    }
    public func guildJoinRequest(guild: Snowflake, request: String) async throws -> GuildJoinRequest {
        guard guild != 0, !request.isEmpty else { throw DiscordServiceError.unknownChannel }
        return Self.joinRequest(try await client.guildJoinRequest(guild: guild, request: request))
    }
    public func actionGuildJoinRequest(guild: Snowflake, request: String,
                                       action: JoinRequestAction) async throws -> GuildJoinRequest {
        guard guild != 0, !request.isEmpty else { throw DiscordServiceError.unknownChannel }
        return Self.joinRequest(try await client.actionGuildJoinRequest(
            guild: guild, request: request, action: Self.joinRequestAction(action)))
    }
    public func deleteGuildJoinRequest(guild: Snowflake, request: String) async throws {
        guard guild != 0, !request.isEmpty else { throw DiscordServiceError.unknownChannel }
        try await client.deleteGuildJoinRequest(guild: guild, request: request)
    }
    public func membershipScreening(guild: Snowflake) async throws -> MembershipScreening {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.membershipScreening(try await client.membershipScreening(guild: guild), guild: guild)
    }
    public func modifyMembershipScreening(guild: Snowflake, description: String?,
                                          fields: [ScreeningField]) async throws -> MembershipScreening {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let views = fields.map { field in
            ScreeningFieldView(kind: field.kind == .terms ? .terms : .textInput, label: field.label,
                               required: field.required, placeholder: field.placeholder,
                               choices: field.choices)
        }
        return Self.membershipScreening(
            try await client.modifyMembershipScreening(guild: guild, description: description, fields: views),
            guild: guild)
    }
    public func submitMembershipScreening(guild: Snowflake, submission: ScreeningSubmission) async throws {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        if let failure = submission.validationFailure {
            throw DiscordServiceError.sendFailed(failure.message)
        }
        try await client.submitMembershipScreening(
            guild: guild,
            version: submission.version,
            answers: submission.answers.map { ScreeningAnswerView(label: $0.label, value: $0.value) })
    }
    nonisolated static func membershipScreening(_ view: MembershipScreeningView,
                                                guild: Snowflake) -> MembershipScreening {
        MembershipScreening(guildID: guild, version: view.version, description: view.description,
                            fields: view.fields.map { field in
                                ScreeningField(kind: field.kind == .terms ? .terms : .textInput,
                                               label: field.label, required: field.required,
                                               placeholder: field.placeholder, choices: field.choices)
                            })
    }
    public func pruneCount(guild: Snowflake, days: Int, roles: [Snowflake]) async throws -> Int {
        guard guild != 0, (GuildPrune.minimumDays...GuildPrune.maximumDays).contains(days) else {
            throw DiscordServiceError.unknownChannel
        }
        return Int(try await client.pruneCount(guild: guild, days: UInt16(days), roles: roles))
    }
    public func beginPrune(guild: Snowflake, days: Int, computeCount: Bool,
                           roles: [Snowflake]) async throws -> Int? {
        guard guild != 0, (GuildPrune.minimumDays...GuildPrune.maximumDays).contains(days) else {
            throw DiscordServiceError.unknownChannel
        }
        return try await client.beginPrune(guild: guild, days: UInt16(days),
                                           computeCount: computeCount, roles: roles).map(Int.init)
    }
    public func guildTemplate(code: String) async throws -> GuildTemplate {
        guard !code.isEmpty else { throw DiscordServiceError.unknownChannel }
        return Self.guildTemplate(try await client.guildTemplate(code: code))
    }
    public func guildTemplates(guild: Snowflake) async throws -> [GuildTemplate] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildTemplates(guild: guild).map(Self.guildTemplate)
    }
    public func createGuildFromTemplate(code: String, name: String, icon: String?) async throws -> Snowflake {
        guard !code.isEmpty, !name.isEmpty else { throw DiscordServiceError.unknownChannel }
        return try await client.createGuildFromTemplate(code: code, name: name, icon: icon)
    }
    public func createGuild(name: String, icon: String?) async throws -> Snowflake {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DiscordServiceError.unknownChannel
        }
        return try await client.createGuild(name: name, icon: icon)
    }
    public func guildSettings(guild: Snowflake) async -> GuildSettings? {
        client.guildSettings(guild: guild).map(Self.guildSettings)
    }
    public func modifyGuild(guild: Snowflake, patch: GuildSettingsPatch) async throws -> GuildSettings {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        guard !patch.isEmpty else { throw DiscordServiceError.sendFailed("empty guild patch") }
        return Self.guildSettings(try await client.modifyGuild(guild: guild, patch: GuildPatchView(
            name: patch.name,
            icon: patch.icon, clearIcon: patch.clearIcon,
            banner: patch.banner, clearBanner: patch.clearBanner,
            splash: patch.splash, clearSplash: patch.clearSplash,
            description: patch.description, clearDescription: patch.clearDescription,
            verificationLevel: patch.verificationLevel,
            defaultMessageNotifications: patch.defaultMessageNotifications,
            explicitContentFilter: patch.explicitContentFilter,
            afkChannelId: patch.afkChannelID, clearAfkChannel: patch.clearAFKChannel,
            afkTimeout: patch.afkTimeout,
            systemChannelId: patch.systemChannelID, clearSystemChannel: patch.clearSystemChannel,
            systemChannelFlags: patch.systemChannelFlags,
            mfaLevel: patch.mfaLevel, preferredLocale: patch.preferredLocale)))
    }
    public func guildVanityURL(guild: Snowflake) async throws -> GuildVanityURL {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return Self.guildVanityURL(try await client.guildVanityUrl(guild: guild))
    }
    public func modifyGuildVanityURL(guild: Snowflake, code: String) async throws -> GuildVanityURL {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        guard !code.isEmpty else { throw DiscordServiceError.sendFailed("empty vanity code") }
        return Self.guildVanityURL(try await client.modifyGuildVanityUrl(guild: guild, code: code))
    }
    nonisolated static func guildVanityURL(_ view: GuildVanityUrlView) -> GuildVanityURL {
        GuildVanityURL(code: view.code, uses: view.uses)
    }
    nonisolated static func guildSettings(_ view: GuildSettingsView) -> GuildSettings {
        GuildSettings(
            id: view.id,
            name: view.name,
            ownerID: view.ownerId,
            iconURL: view.iconUrl.flatMap(URL.init(string:)),
            bannerURL: view.bannerUrl.flatMap(URL.init(string:)),
            splashURL: view.splashUrl.flatMap(URL.init(string:)),
            description: view.description,
            verificationLevel: view.verificationLevel,
            defaultMessageNotifications: view.defaultMessageNotifications,
            explicitContentFilter: view.explicitContentFilter,
            afkChannelID: view.afkChannelId,
            afkTimeout: view.afkTimeout,
            systemChannelID: view.systemChannelId,
            systemChannelFlags: view.systemChannelFlags,
            mfaLevel: view.mfaLevel,
            preferredLocale: view.preferredLocale,
            features: view.features)
    }
    /// The role and channel lists travel as the core's JSON, which the app never reads.
    nonisolated static func guildTemplate(_ view: GuildTemplateView) -> GuildTemplate {
        GuildTemplate(
            code: view.code,
            name: view.name,
            description: view.description,
            usageCount: Int(clamping: view.usageCount),
            creatorID: view.creatorId,
            createdAt: Self.isoDate(view.createdAt),
            rawCreatedAt: view.createdAt,
            sourceGuildID: view.sourceGuildId,
            isDirty: view.isDirty ?? false,
            rolesJSON: view.rolesJson,
            channelsJSON: view.channelsJson)
    }
    /// The core reports status and entity type as raw numbers, so a kind this build does
    /// not know projects as `unknown` instead of failing the whole list.
    nonisolated static func scheduledEvent(_ view: ScheduledEventView) -> ScheduledEvent {
        ScheduledEvent(
            id: view.id,
            name: view.name,
            description: view.description,
            start: ScheduledEvent.parseTimestamp(view.scheduledStartTime),
            end: ScheduledEvent.parseTimestamp(view.scheduledEndTime),
            status: ScheduledEvent.Status(rawValue: view.status) ?? .unknown,
            entityType: ScheduledEvent.EntityType(rawValue: view.entityType) ?? .unknown,
            channelID: view.channelId,
            location: view.entityMetadata?.location,
            interestedCount: Int(clamping: view.userCount ?? 0),
            rawStart: view.scheduledStartTime,
            imageHash: view.image,
            guildID: view.guildId,
            recurrenceRule: view.recurrenceRule.map(Self.recurrenceRule),
            exceptions: view.exceptions.map(Self.scheduledEventException))
    }
    /// A frequency this build does not know projects as `unknown` rather than failing the
    /// whole event, so a newer rule still lists.
    nonisolated static func recurrenceRule(_ view: RecurrenceRuleView) -> RecurrenceRule {
        RecurrenceRule(
            start: view.start,
            end: view.end,
            frequency: RecurrenceRule.Frequency(rawValue: view.frequency) ?? .unknown,
            interval: Int(clamping: view.interval),
            byWeekday: [UInt8](view.byWeekday).map { Int($0) },
            byNWeekday: view.byNWeekday.map {
                RecurrenceRule.NWeekday(n: Int(clamping: $0.n), day: Int(clamping: $0.day))
            },
            byMonth: [UInt8](view.byMonth).map { Int($0) },
            byMonthDay: view.byMonthDay.map { Int(clamping: $0) },
            byYearDay: view.byYearDay.map { Int(clamping: $0) },
            count: view.count.map { Int(clamping: $0) })
    }
    /// The reverse of `recurrenceRule`, for a rule the user built in the editor.
    nonisolated static func recurrenceRuleView(_ rule: RecurrenceRule) -> RecurrenceRuleView {
        RecurrenceRuleView(
            start: rule.start,
            end: rule.end,
            frequency: rule.frequency.rawValue,
            interval: UInt8(clamping: rule.interval),
            // UniFFI maps a `Vec<u8>` to `Data`, so the byte lists cross as bytes.
            byWeekday: Data(rule.byWeekday.map { UInt8(clamping: $0) }),
            byNWeekday: rule.byNWeekday.map {
                NWeekdayView(n: Int8(clamping: $0.n), day: UInt8(clamping: $0.day))
            },
            byMonth: Data(rule.byMonth.map { UInt8(clamping: $0) }),
            byMonthDay: rule.byMonthDay.map { Int8(clamping: $0) },
            byYearDay: rule.byYearDay.map { Int16(clamping: $0) },
            count: rule.count.map { UInt8(clamping: $0) })
    }
    nonisolated static func scheduledEventException(_ view: ScheduledEventExceptionView) -> ScheduledEventException {
        ScheduledEventException(
            eventID: view.eventId,
            start: ScheduledEvent.parseTimestamp(view.scheduledStartTime),
            end: ScheduledEvent.parseTimestamp(view.scheduledEndTime),
            rawStart: view.scheduledStartTime,
            isCanceled: view.isCanceled)
    }
    /// The core reports trigger and action kinds as raw numbers, so a kind this build does
    /// not know projects as `unknown` instead of failing the whole list.
    nonisolated static func autoModRule(_ view: AutoModRuleView) -> AutoModRule {
        AutoModRule(
            id: view.id,
            name: view.name,
            enabled: view.enabled,
            eventType: AutoModRule.EventType(rawValue: view.eventType) ?? .unknown,
            triggerType: AutoModRule.TriggerType(rawValue: view.triggerType) ?? .unknown,
            keywordCount: view.triggerMetadata.keywordFilter.count + view.triggerMetadata.regexPatterns.count
                + view.triggerMetadata.presets.count,
            mentionLimit: view.triggerMetadata.mentionTotalLimit.map { Int(clamping: $0) },
            actionTitles: view.actions.map { Self.autoModActionTitle($0.kind) },
            exemptRoleCount: view.exemptRoles.count,
            exemptChannelCount: view.exemptChannels.count)
    }
    /// The catalog key for an action kind. The rule resolves it on every read, so the title
    /// follows the app's locale rather than the locale the rule was projected in.
    nonisolated static func autoModActionTitle(_ kind: UInt8) -> String {
        switch kind {
        case 1: "members.automod.action.blockMessage"
        case 2: "members.automod.action.sendAlert"
        case 3: "members.automod.action.timeout"
        default: "members.automod.action.unknown"
        }
    }
    nonisolated static func channelKind(_ kind: UInt8) -> ChannelKind? {
        switch kind {
        case 0: .text
        case 2: .voice
        case 4: .category
        case 5: .announcement
        case 13: .stage
        case 15: .forum
        case 16: .media
        default: nil
        }
    }
    nonisolated static func isoDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
    public func defaultSoundboardSounds() async throws -> [SoundboardSound] {
        try await client.defaultSoundboardSounds().map(Self.soundboardSound)
    }
    public func guildSoundboardSounds(guild: Snowflake) async throws -> [SoundboardSound] {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.guildSoundboardSounds(guild: guild).map(Self.soundboardSound)
    }
    public func createGuildSoundboardSound(guild: Snowflake, name: String, sound: String, volume: Double?, emojiName: String?) async throws -> SoundboardSound {
        guard guild != 0, !name.isEmpty, !sound.isEmpty else { throw DiscordServiceError.unknownChannel }
        return Self.soundboardSound(try await client.createGuildSoundboardSound(
            guild: guild, name: name, sound: sound, volume: volume, emojiId: nil, emojiName: emojiName))
    }
    public func modifyGuildSoundboardSound(guild: Snowflake, sound: Snowflake, name: String?, volume: Double?, emojiName: String?) async throws -> SoundboardSound {
        guard guild != 0, sound != 0, name != nil || volume != nil || emojiName != nil else {
            throw DiscordServiceError.unknownChannel
        }
        return Self.soundboardSound(try await client.modifyGuildSoundboardSound(
            guild: guild, sound: sound, name: name, volume: volume, emojiId: nil, emojiName: emojiName))
    }
    public func deleteGuildSoundboardSound(guild: Snowflake, sound: Snowflake) async throws {
        guard guild != 0, sound != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.deleteGuildSoundboardSound(guild: guild, sound: sound)
    }
    public func sendSoundboardSound(channel: Snowflake, sound: Snowflake) async throws {
        guard channel != 0, sound != 0 else { throw DiscordServiceError.unknownChannel }
        try await client.sendSoundboardSound(channel: channel, sound: sound)
    }
    /// A sound the core did not attribute to a guild is one of Discord's defaults, and a
    /// missing volume plays at full volume.
    nonisolated static func soundboardSound(_ view: SoundboardSoundView) -> SoundboardSound {
        SoundboardSound(id: view.id, guildID: view.guildId, name: view.name,
                        volume: view.volume ?? 1, emojiName: view.emojiName,
                        available: view.available, isDefault: view.guildId == nil)
    }
}

extension CoreDiscordClient {
    /// Guild commands and global commands for every application the account projection
    /// names, merged into one list. The list is empty until the gateway has named an
    /// application, which is a normal state rather than a failed load.
    public func applicationCommands(guild: Snowflake?) async throws -> [ApplicationCommand] {
        var merged: [ApplicationCommand] = []
        for application in Self.applicationIDs(client.accountProjection()) {
            if let guild {
                merged += try await client.guildApplicationCommands(application: application, guild: guild)
                    .map(Self.applicationCommand)
            }
            merged += try await client.globalApplicationCommands(application: application)
                .map(Self.applicationCommand)
        }
        return Self.mergedCommands(merged)
    }
    public func applicationCommandIndex(channel: Snowflake, guild: Snowflake?) async throws -> [ApplicationCommand] {
        guard channel != 0, guild != 0 else { throw DiscordServiceError.unknownChannel }
        return try await client.applicationCommandIndex(channel: channel, guild: guild)
            .map(Self.applicationCommand)
    }
    public func invokeApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake, options: [CommandOptionValue]) async throws -> String {
        guard let application = command.applicationID, application != 0, command.id != 0, channel != 0 else {
            throw DiscordServiceError.unknownChannel
        }
        return try await client.invokeApplicationCommand(application: application, guild: guild, channel: channel,
                                                         command: command.id, optionsJson: Self.optionsJSON(options))
    }
    public func autocompleteApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake,
                                               options: [CommandOptionValue], focused: String,
                                               value: String) async throws -> [CommandChoice] {
        guard let application = command.applicationID, application != 0, command.id != 0, channel != 0 else {
            throw DiscordServiceError.unknownChannel
        }
        guard !focused.isEmpty else { throw DiscordServiceError.sendFailed("no focused option") }
        let kind = Self.optionKind(named: focused, in: command) ?? .string
        let choices = try await client.autocompleteApplicationCommand(
            application: application, guild: guild, channel: channel, command: command.id,
            optionsJson: Self.optionsJSON(options), focused: focused,
            valueJson: Self.autocompleteValueJSON(value, kind: kind))
        return choices.map { CommandChoice(name: $0.name, value: $0.value) }
    }
    /// The declared kind of one option, searched through the nested option tree.
    nonisolated static func optionKind(named name: String, in command: ApplicationCommand) -> CommandOption.Kind? {
        func search(_ options: [CommandOption]) -> CommandOption.Kind? {
            for option in options {
                if option.name == name { return option.kind }
                if let found = search(option.options) { return found }
            }
            return nil
        }
        return search(command.options)
    }
    /// Presses a button or picks a select option. The core posts the type 3 callback and
    /// returns its body, which the caller classifies.
    public func sendComponentInteraction(_ interaction: ComponentInteraction) async throws -> String {
        guard interaction.applicationID != 0, interaction.channel != 0, interaction.message != 0,
              !interaction.customID.isEmpty else { throw DiscordServiceError.unknownChannel }
        guard let kind = Self.componentKind(interaction.componentType) else {
            throw DiscordServiceError.sendFailed("unsupported component type")
        }
        return try await client.messageComponentInteraction(
            application: interaction.applicationID, guild: interaction.guild,
            channel: interaction.channel, message: interaction.message,
            customId: interaction.customID, kind: kind, values: interaction.values)
    }
    /// Submits one filled-in modal form. The core posts the type 5 callback and returns its
    /// body, which the caller classifies.
    public func submitModal(_ form: ModalForm, values: [ModalInputValue]) async throws -> String {
        guard form.applicationID != 0, form.channel != 0, !form.customID.isEmpty else {
            throw DiscordServiceError.unknownChannel
        }
        guard !values.isEmpty else { throw DiscordServiceError.sendFailed("empty modal submit") }
        return try await client.submitModal(
            application: form.applicationID, guild: form.guild, channel: form.channel,
            customId: form.customID,
            inputs: values.map { ModalInputView(customId: $0.customID, value: $0.value) })
    }
    /// The core's component kind for one Discord component type, or nil for a type this
    /// build cannot press.
    nonisolated static func componentKind(_ componentType: Int) -> PaneCordCore.ComponentKind? {
        switch componentType {
        case 2: .button
        case 3: .stringSelect
        case 5: .userSelect
        case 6: .roleSelect
        case 7: .mentionableSelect
        case 8: .channelSelect
        default: nil
        }
    }
    /// Every application the gateway has named a command for, ascending. A zero id is
    /// dropped so a malformed payload cannot produce a request for application 0.
    nonisolated static func applicationIDs(_ snapshot: AccountProjection) -> [UInt64] {
        snapshot.applicationIds.filter { $0 != 0 }
    }
    public func embeddedApplications(guild: Snowflake?) async throws -> [EmbeddedApplication] {
        try await client.embeddedApplications(guild: guild).map(Self.embeddedApplication)
    }
    public func createActivityInvite(channel: Snowflake, application: Snowflake, maxAge: Int, maxUses: Int) async throws -> ActivityInvite {
        guard channel != 0, application != 0 else { throw DiscordServiceError.unknownChannel }
        let view = try await client.createActivityInvite(channel: channel, application: application,
                                                         maxAge: UInt32(clamping: maxAge),
                                                         maxUses: UInt32(clamping: maxUses))
        return ActivityInvite(code: view.code, applicationID: view.applicationId)
    }
    nonisolated static func embeddedApplication(_ view: EmbeddedApplicationView) -> EmbeddedApplication {
        EmbeddedApplication(id: view.id, name: view.name, icon: view.icon,
                              description: view.description, summary: view.summary,
                              isBotPublic: view.botPublic)
    }
    /// The account preferences the core projected. A preference the core has not
    /// reported stays nil rather than taking a default here.
    nonisolated static func userSettings(_ snapshot: AccountProjection) -> UserSettings {
        let settings = snapshot.settings
        return UserSettings(theme: settings.theme, locale: settings.locale,
                            messageDisplayCompact: settings.messageDisplayCompact,
                            inlineAttachmentMedia: settings.inlineAttachmentMedia,
                            renderEmbeds: settings.renderEmbeds,
                            gifAutoPlay: settings.gifAutoPlay,
                            animateEmoji: settings.animateEmoji,
                            explicitContentFilter: settings.explicitContentFilter,
                            friendSourceFlags: settings.friendSourceFlags.map {
                                FriendSourceFlags(all: $0.all, mutualGuilds: $0.mutualGuilds,
                                                  mutualFriends: $0.mutualFriends)
                            },
                            defaultGuildsRestricted: settings.defaultGuildsRestricted,
                            restrictedGuilds: settings.restrictedGuilds,
                            allowAccessibilityDetection: settings.allowAccessibilityDetection,
                            detectPlatformAccounts: settings.detectPlatformAccounts,
                            passwordless: settings.passwordless,
                            contactSyncEnabled: settings.contactSyncEnabled,
                            activityJoiningRestricted: settings.activityJoiningRestricted,
                            viewNsfwGuilds: settings.viewNsfwGuilds,
                            viewNsfwCommands: settings.viewNsfwCommands,
                            developerMode: settings.developerMode,
                            disableGamesTab: settings.disableGamesTab,
                            enableTtsCommand: settings.enableTtsCommand,
                            streamNotificationsEnabled: settings.streamNotificationsEnabled,
                            showCurrentGame: settings.showCurrentGame,
                            filterRequests: settings.filterRequests,
                            unfilteredGuilds: settings.unfilteredGuilds)
    }
    /// Guild commands come first, so a guild command wins over a global command with the
    /// same id. The result is sorted by name so the composer shows a stable order.
    nonisolated static func mergedCommands(_ commands: [ApplicationCommand]) -> [ApplicationCommand] {
        var seen: Set<Snowflake> = []
        let unique = commands.filter { seen.insert($0.id).inserted }
        return unique.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }
    /// The interaction payload's option array. Values travel as text, which is what the
    /// core forwards unchanged.
    nonisolated static func optionsJSON(_ options: [CommandOptionValue]) -> String {
        struct Entry: Encodable {
            let name: String
            let value: String
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(options.map { Entry(name: $0.name, value: $0.value) }),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }
    /// Encodes the focused option's text the way Discord expects: a number option sends a
    /// JSON number, everything else a JSON string.
    nonisolated static func autocompleteValueJSON(_ value: String, kind: CommandOption.Kind) -> String {
        switch kind {
        case .integer, .number:
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty, Double(trimmed) != nil { return trimmed }
            return "0"
        default:
            let encoder = JSONEncoder()
            guard let data = try? encoder.encode(value), let json = String(data: data, encoding: .utf8) else {
                return "\"\""
            }
            return json
        }
    }
    /// A kind this build does not know projects as `unknown` instead of failing the list.
    nonisolated static func applicationCommand(_ view: ApplicationCommandView) -> ApplicationCommand {
        ApplicationCommand(id: view.id, applicationID: view.applicationId, guildID: view.guildId,
                           name: view.name, description: view.description,
                           kind: ApplicationCommand.Kind(rawValue: view.kind) ?? .unknown,
                           options: view.options.map(Self.commandOption))
    }
    nonisolated static func commandOption(_ view: CommandOptionView) -> CommandOption {
        CommandOption(name: view.name, description: view.description,
                      kind: CommandOption.Kind(rawValue: view.kind) ?? .unknown,
                      required: view.required,
                      options: view.options.map(Self.commandOption),
                      choices: view.choices.map { CommandChoice(name: $0.name, value: $0.value) },
                      isAutocompletable: view.autocomplete)
    }
}


private final class ComposerUploadObserver: AttachmentUploadObserver {
    let handler: UploadProgressHandler
    init(update: @escaping UploadProgressHandler) { handler = update }

    func update(part: UInt32, attempt: UInt32, sent: UInt64, total: UInt64) {
        Task { @MainActor in handler(part, attempt, sent, total) }
    }
}
