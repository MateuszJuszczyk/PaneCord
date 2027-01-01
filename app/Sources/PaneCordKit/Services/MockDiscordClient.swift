import Foundation

/// Deterministic in-memory Discord. Same `seed` + `now` ⇒ identical data.
public actor MockDiscordClient: DiscordClientService, ForumClientService, ThreadAdministrationService {
    var accountSecurity = MockAccountSecurity()
    public nonisolated let seed: UInt64
    public nonisolated let now: Date
    public nonisolated let messagesPerChannel: Int
    /// Simulated network latency for every call.
    public var latency: Duration
    /// When true, `sendMessage` throws (used by tests and to demo the failed state).
    public var failSends = false
    /// When true, the application-command calls throw.
    public var failCommands = false
    /// When true, `sendComponentInteraction` throws.
    public var failComponentInteractions = false
    /// When true, `embeddedApplications` throws.
    public var failEmbeddedApplications = false
    /// When true, `saveBadgeSettings` throws.
    public var failBadgeSettings = false
    /// Catalog artwork per profile effect SKU. A SKU with no entry has no effect.
    public var profileEffects: [Snowflake: ProfileEffect] = [:]
    /// SKUs whose effect lookup throws, so a caller can exercise the failure path.
    public var profileEffectFailures: Set<Snowflake> = []
    /// Every SKU whose effect was asked for, in order, including repeats.
    public private(set) var profileEffectRequests: [Snowflake] = []
    /// Catalog decoration per profile frame SKU. A SKU with no entry has no frame.
    public var profileFrames: [Snowflake: ProfileFrame] = [:]
    /// SKUs whose frame lookup throws, so a caller can exercise the failure path.
    public var profileFrameFailures: Set<Snowflake> = []
    /// Every SKU whose frame was asked for, in order, including repeats.
    public private(set) var profileFrameRequests: [Snowflake] = []

    /// The account's own badge display settings, written in this session.
    private var badgeSettings = BadgeSettings()
    /// Every ring this session started, as `(channel, recipient)`. Nil recipient rings all.
    public private(set) var rings: [(channel: Snowflake, recipient: Snowflake?)] = []
    /// Every emoji burst this session sent, so a test can assert what was asked for.
    public private(set) var sentVoiceEffects: [(channel: Snowflake, emojiID: Snowflake?, emojiName: String?, animationID: UInt32)] = []
    /// The upload path each send with files took, in order.
    public private(set) var uploadPaths: [MessageUploadPath] = []
    /// The content of every message sent with the silent flag, in send order.
    public private(set) var silentSends: [String] = []
    /// The content of every message sent with the text-to-speech flag, in send order.
    public private(set) var ttsSends: [String] = []
    /// Permission bits a channel overwrite decides for the signed-in account. A channel with
    /// no entry falls back to the guild role bitfield, which is what the mock seeds.
    private var channelPermissions: [Snowflake: [PermissionFlag: ChannelVisibilityState]] = [:]
    /// Records one channel's answer for one permission bit, standing in for an overwrite.
    public func setChannelPermission(_ flag: PermissionFlag, channel: Snowflake, state: ChannelVisibilityState) {
        channelPermissions[channel, default: [:]][flag] = state
    }
    private var notificationSettings: [Snowflake: [Snowflake: ChannelNotificationSettings]] = [:]
    /// Guild-wide settings written in this session; a guild with no entry reads its default.
    private var guildNotificationSettings: [Snowflake: GuildNotificationSettings] = [:]
    /// The account's channel list as another device would have set it. A test seeds one.
    private var channelLists: [Snowflake: (listed: Set<Snowflake>?, hidesMuted: Bool)] = [:]
    func mockSetChannelList(guild: Snowflake, listed: Set<Snowflake>?, hidesMuted: Bool = false) {
        channelLists[guild] = (listed, hidesMuted)
    }
    private let world: World
    /// Layout, pin and forum-settings changes made through `NavigationAdminService`.
    let navigationState = MockNavigationState()
    private var messageCache: [Snowflake: [Message]] = [:]
    /// Pinned message ids per channel, layered over the seeded history.
    private var pinnedIDs: [Snowflake: Set<Snowflake>] = [:]
    /// Announcement channels followed into a target channel, keyed by source channel.
    private var followedChannels: [Snowflake: FollowedChannel] = [:]
    /// The channels following each announcement channel, keyed by the announcement channel.
    private var followers: [Snowflake: [ChannelFollower]] = [:]
    private var sendSequence: UInt64 = 0
    private var friendOverrides: [Snowflake: UInt64] = [:]
    /// Private notes the account keeps about other users, layered over the seeded set.
    private var notesByUser: [Snowflake: String] = [:]
    /// Widget settings per guild, layered over the disabled default.
    private var widgetSettings: [Snowflake: GuildWidgetSettings] = [:]
    /// The rail layout written in this session. Nil means the seeded order, which is one
    /// standalone entry per guild.
    private var folderLayout: GuildFolderLayout?
    /// Every layout this session saved, in order, so a test can see what was written.
    public private(set) var savedFolderLayouts: [GuildFolderLayout] = []
    /// The messaging privacy written in this session. Nil means the seeded default.
    private var privacy: PrivacySettings?
    /// Every privacy shape this session saved, in order, so a test can see what was written.
    public private(set) var savedPrivacySettings: [PrivacySettings] = []
    /// The voice idle timeout written in this session. Nil means the seeded default.
    private var voice: VoiceSettings?
    /// Every voice shape this session saved, in order, so a test can see what was written.
    public private(set) var savedVoiceSettings: [VoiceSettings] = []
    /// The emoji rankings written in this session. Nil means the seeded default.
    private var frecency: EmojiFrecency?
    /// Every ranking shape this session saved, in order, so a test can see what was written.
    public private(set) var savedEmojiFrecency: [EmojiFrecency] = []
    /// Connection types whose authorization address was asked for, in order.
    public private(set) var connectionAuthorizeRequests: [String] = []
    /// Whether `connectionAuthorizeURL` should fail, so the model's error path is reachable.
    public var failConnectionAuthorize = false
    /// The Rich Presence IPC states the app asked for, in order; nil entries are stops.
    public private(set) var richPresenceIPCRequests: [Bool] = []
    /// Whether the IPC server should refuse to start.
    public var failRichPresenceIPC = false
    /// The account's connected accounts, seeded so the settings pane has rows to show.
    private var connections: [AccountConnection] = [
        AccountConnection(id: "octocat", name: "octocat", kind: "github",
                          revoked: false, verified: true, friendSync: false,
                          showActivity: true, twoWayLink: false, visibility: 0),
        AccountConnection(id: "76561198000000000", name: "player", kind: "steam",
                          revoked: false, verified: true, friendSync: true,
                          showActivity: true, twoWayLink: true, visibility: 1),
    ]
    /// Invites created in this session, keyed by channel.
    private var invitesByChannel: [Snowflake: [ChannelInvite]] = [:]
    private var inviteSequence: UInt64 = 0
    private var removedFriends: Set<Snowflake> = []
    /// Users the account hides without blocking.
    private var ignoredUsers: Set<Snowflake> = []
    private var groupDMs: [PrivateChannel] = []
    /// Mutations layered over the seeded direct messages, so a rename or a recipient change
    /// is visible on the seeded group as well as on a created one.
    private var dmOverrides: [Snowflake: PrivateChannel] = [:]
    /// Guilds created from a template, appended to the seeded rail so a create is observable.
    private var createdGuilds: [Guild] = []
    private var presenceOverride: PresenceStatus?
    private var customStatusOverride: String?
    private var profileOverride: ProfileOverride?
    private var accountSettings = AccountSettingsPatch()
    /// The read-only privacy values the mock reports, standing in for the settings-proto
    /// payload Discord sends instead of the legacy settings event.
    private var privacyFilterRequests: Bool?
    private var privacyUnfilteredGuilds: [Snowflake] = []
    // Profile extras (MockDiscordClient+Profiles.swift).
    public var friendNicknames: [Snowflake: String] = [:]
    public var serverProfiles: [Snowflake: ServerProfile] = [:]
    public var serverProfilePatches: [ServerProfilePatch] = []
    public var gamesCatalog: [Snowflake: GameInfo] = [:]
    public var gameRequests: [[Snowflake]] = []
    public var customActivities: [CustomActivity?] = []
    public var failCustomActivity = false
    public var spotifyToken = "mock-spotify-token"
    public var spotifyTokenRequests: [String] = []
    public var spotifyActivities: [SpotifyTrack?] = []
    public var profileOverrides: [Snowflake: UserProfile] = [:]
    /// When set, privacy saves wait for `mockReleasePrivacySave()` (oldest first),
    /// so a test can hold an optimistic save in flight. Actor reentrancy lets other
    /// calls run while one waits.
    private var privacySaveWaiters: [CheckedContinuation<Void, Never>] = []
    private var privacySaveFailure = false
    public func mockGatePrivacySaves() { privacySaveGateArmed = true }
    private var privacySaveGateArmed = false
    public func mockFailPrivacySaves(_ value: Bool) { privacySaveFailure = value }
    public func mockReleasePrivacySave() {
        privacySaveGateArmed = false
        guard !privacySaveWaiters.isEmpty else { return }
        privacySaveWaiters.removeFirst().resume()
    }
    public var failVoiceSaves = false
    public var failFolderSaves = false
    func mockSetFailVoiceSaves(_ value: Bool) { failVoiceSaves = value }
    func mockSetFailFolderSaves(_ value: Bool) { failFolderSaves = value }
    // Reporting (MockDiscordClient+Reports.swift).
    public var reportedMenus: [ReportTargetKind] = []
    public var submittedReports: [ReportSubmission] = []
    public var createdReasonReports: [(target: ReportTarget, reason: Int64)] = []
    public var failReportMenu = false
    public var failReportSubmit = false
    public var failReportReasons = false
    func mockSetPrivacyRequests(filtered: Bool?, unfiltered: [Snowflake]) {
        privacyFilterRequests = filtered
        privacyUnfilteredGuilds = unfiltered
    }
    /// Server settings written through the mock, keyed by guild.
    private var guildSettingsOverrides: [Snowflake: GuildSettings] = [:]
    /// Vanity codes claimed through the mock, keyed by guild.
    private var vanityOverrides: [Snowflake: GuildVanityURL] = [:]
    /// Membership screening forms saved over the seeded one, keyed by guild.
    private var screeningOverrides: [Snowflake: MembershipScreening] = [:]
    /// Screening answers the mock accepted, keyed by guild.
    private var screeningSubmissions: [Snowflake: ScreeningSubmission] = [:]

    /// The account fields a profile edit replaces, so `currentUser()` reflects them.
    private struct ProfileOverride {
        var username: String
        var displayName: String
        var avatarURL: URL?
    }

    public init(seed: UInt64 = 0x5EED_CAFE, now: Date = Date(), messagesPerChannel: Int = 300, latency: Duration = .zero) {
        self.seed = seed
        self.now = now
        self.messagesPerChannel = messagesPerChannel
        self.latency = latency
        self.world = World(seed: seed, now: now)
        MediaPipeline.mockSchemeEnabled = true
    }

    public func setFailSends(_ value: Bool) { failSends = value }
    public func setFailCommands(_ value: Bool) { failCommands = value }
    public func setFailComponentInteractions(_ value: Bool) { failComponentInteractions = value }
    public func setFailEmbeddedApplications(_ value: Bool) { failEmbeddedApplications = value }
    public func setFailBadgeSettings(_ value: Bool) { failBadgeSettings = value }
    public func setLatency(_ value: Duration) { latency = value }
    /// Seeds the catalog artwork for one effect SKU.
    public func setProfileEffect(_ effect: ProfileEffect?, sku: Snowflake) {
        profileEffects[sku] = effect
    }
    /// Makes the effect lookup for one SKU throw.
    public func setProfileEffectFailure(_ sku: Snowflake, failing: Bool) {
        if failing { profileEffectFailures.insert(sku) } else { profileEffectFailures.remove(sku) }
    }
    /// Every SKU whose effect was asked for, in order.
    public func requestedProfileEffects() -> [Snowflake] { profileEffectRequests }
    /// Seeds the catalog decoration for one frame SKU.
    public func setProfileFrame(_ frame: ProfileFrame?, sku: Snowflake) {
        profileFrames[sku] = frame
    }
    /// Makes the frame lookup for one SKU throw.
    public func setProfileFrameFailure(_ sku: Snowflake, failing: Bool) {
        if failing { profileFrameFailures.insert(sku) } else { profileFrameFailures.remove(sku) }
    }
    /// Every SKU whose frame was asked for, in order.
    public func requestedProfileFrames() -> [Snowflake] { profileFrameRequests }

    // MARK: DiscordClientService

    public func currentUser() async throws -> User {
        try await delay()
        var user = world.me
        if let profileOverride {
            user.username = profileOverride.username
            user.displayName = profileOverride.displayName
            user.avatarURL = profileOverride.avatarURL
        }
        if let presenceOverride { user.status = presenceOverride }
        if let customStatusOverride {
            user.customStatusText = customStatusOverride.isEmpty ? nil : customStatusOverride
            user.activities = customStatusOverride.isEmpty ? [] : [customStatusOverride]
        }
        return user
    }
    public func modifyCurrentUser(username: String?, globalName: String?, avatar: String?, clearAvatar: Bool) async throws -> User {
        guard username != nil || globalName != nil || avatar != nil || clearAvatar else {
            throw DiscordServiceError.sendFailed("empty profile patch")
        }
        guard !(avatar != nil && clearAvatar) else { throw DiscordServiceError.sendFailed("avatar and clearAvatar") }
        try await delay()
        var profile = profileOverride ?? ProfileOverride(username: world.me.username,
                                                         displayName: world.me.displayName,
                                                         avatarURL: world.me.avatarURL)
        if let username { profile.username = username }
        if let globalName { profile.displayName = globalName }
        if clearAvatar { profile.avatarURL = nil }
        if let avatar { profile.avatarURL = URL(string: avatar) }
        profileOverride = profile
        return try await currentUser()
    }
    public func modifyUserSettings(_ patch: AccountSettingsPatch) async throws {
        guard !patch.isEmpty else { throw DiscordServiceError.sendFailed("empty settings patch") }
        try await delay()
        if let status = patch.status {
            accountSettings.status = status
            presenceOverride = status.presence
        }
        if patch.clearCustomStatus {
            accountSettings.customStatusText = nil
            accountSettings.customStatusEmoji = nil
            customStatusOverride = ""
        }
        if let text = patch.customStatusText {
            accountSettings.customStatusText = text
            customStatusOverride = text
        }
        if let emoji = patch.customStatusEmoji { accountSettings.customStatusEmoji = emoji }
        if let theme = patch.theme { accountSettings.theme = theme }
        if let locale = patch.locale { accountSettings.locale = locale }
        if let value = patch.messageDisplayCompact { accountSettings.messageDisplayCompact = value }
        if let value = patch.inlineAttachmentMedia { accountSettings.inlineAttachmentMedia = value }
        if let value = patch.renderEmbeds { accountSettings.renderEmbeds = value }
        if let value = patch.gifAutoPlay { accountSettings.gifAutoPlay = value }
        if let value = patch.animateEmoji { accountSettings.animateEmoji = value }
        if let value = patch.explicitContentFilter { accountSettings.explicitContentFilter = value }
        if let value = patch.friendSourceFlags { accountSettings.friendSourceFlags = value }
        if let value = patch.defaultGuildsRestricted { accountSettings.defaultGuildsRestricted = value }
        if let value = patch.restrictedGuilds { accountSettings.restrictedGuilds = value }
        if let value = patch.allowAccessibilityDetection { accountSettings.allowAccessibilityDetection = value }
        if let value = patch.detectPlatformAccounts { accountSettings.detectPlatformAccounts = value }
        if let value = patch.passwordless { accountSettings.passwordless = value }
        if let value = patch.contactSyncEnabled { accountSettings.contactSyncEnabled = value }
        if let value = patch.activityJoiningRestricted { accountSettings.activityJoiningRestricted = value }
        if let value = patch.viewNsfwGuilds { accountSettings.viewNsfwGuilds = value }
        if let value = patch.viewNsfwCommands { accountSettings.viewNsfwCommands = value }
        if let value = patch.developerMode { accountSettings.developerMode = value }
        if let value = patch.disableGamesTab { accountSettings.disableGamesTab = value }
        if let value = patch.enableTtsCommand { accountSettings.enableTtsCommand = value }
        if let value = patch.streamNotificationsEnabled { accountSettings.streamNotificationsEnabled = value }
        if let value = patch.showCurrentGame { accountSettings.showCurrentGame = value }
    }
    /// The settings the mock has been told about, so a round-trip is observable.
    public func mockAccountSettings() -> AccountSettingsPatch { accountSettings }
    /// The same preferences as the projection reports them, so a write is observable
    /// through the path the app reads.
    public func userSettings() async -> UserSettings? {
        UserSettings(theme: accountSettings.theme, locale: accountSettings.locale,
                     messageDisplayCompact: accountSettings.messageDisplayCompact,
                     inlineAttachmentMedia: accountSettings.inlineAttachmentMedia,
                     renderEmbeds: accountSettings.renderEmbeds,
                     gifAutoPlay: accountSettings.gifAutoPlay,
                     animateEmoji: accountSettings.animateEmoji,
                     explicitContentFilter: accountSettings.explicitContentFilter,
                     friendSourceFlags: accountSettings.friendSourceFlags,
                     defaultGuildsRestricted: accountSettings.defaultGuildsRestricted,
                     restrictedGuilds: accountSettings.restrictedGuilds ?? [],
                     allowAccessibilityDetection: accountSettings.allowAccessibilityDetection,
                     detectPlatformAccounts: accountSettings.detectPlatformAccounts,
                     passwordless: accountSettings.passwordless,
                     contactSyncEnabled: accountSettings.contactSyncEnabled,
                     activityJoiningRestricted: accountSettings.activityJoiningRestricted,
                     viewNsfwGuilds: accountSettings.viewNsfwGuilds,
                     viewNsfwCommands: accountSettings.viewNsfwCommands,
                     developerMode: accountSettings.developerMode,
                     disableGamesTab: accountSettings.disableGamesTab,
                     enableTtsCommand: accountSettings.enableTtsCommand,
                     streamNotificationsEnabled: accountSettings.streamNotificationsEnabled,
                     showCurrentGame: accountSettings.showCurrentGame,
                     filterRequests: privacyFilterRequests,
                     unfilteredGuilds: privacyUnfilteredGuilds)
    }
    public func guilds() async throws -> [GuildNode] { try await delay(); return world.nodes + createdGuilds.map(GuildNode.guild) }
    public func shopCollections() async throws -> [ShopCollection]? {
        try await delay()
        func art(_ kind: String, _ name: String, _ hue: String) -> URL { MockMedia.url(kind, name, ["hue": hue, "animated": "1"]) }
        return [
            ShopCollection(id: 1, name: "Fantasy", summary: "Demo collection", banner: art("image", "fantasy", "0.78"), items: [
                .init(id: 2, name: "Golden Halo", summary: "An avatar decoration", cosmetics: [
                    .decoration(AvatarDecoration(asset: "halo", sku: 2, url: art("sticker", "halo", "0.12"), isAnimated: true)),
                ]),
                .init(id: 3, name: "Starfall", summary: "A profile effect", cosmetics: [
                    .effect(sku: 3, preview: art("sticker", "starfall", "0.6")),
                ]),
            ]),
            ShopCollection(id: 5, name: "Neon Nights", summary: "Demo collection", banner: art("image", "neon", "0.9"), items: [
                .init(id: 6, name: "Skyline", summary: "A nameplate", cosmetics: [
                    .nameplate(Nameplate(asset: "skyline", sku: 6, label: "Skyline", palette: .violet,
                                         url: art("image", "skyline", "0.7"), animatedURL: art("gif", "skyline", "0.7"))),
                ]),
            ]),
        ]
    }
    public func activeQuests() async throws -> [ShopQuest]? {
        try await delay()
        return [ShopQuest(id: 4, name: "Play the demo", game: "Demo Game", reward: "700 Orbs", orbs: 700,
                          expiresAt: Date().addingTimeInterval(604_800), percent: 40)]
    }
    public func orbsBalance() async throws -> UInt64? { try await delay(); return 1200 }
    public func nitroBoostsStatus() async -> NitroBoostsStatus? {
        let guilds = (world.nodes + createdGuilds.map(GuildNode.guild)).flatMap { node -> [Guild] in
            switch node {
            case .guild(let guild): [guild]
            case .folder(let folder): folder.guilds
            }
        }
        return NitroBoostsStatus(premiumType: 0, servers: guilds.enumerated().map { index, guild in
            .init(id: guild.id, name: guild.name, tier: index == 0 ? 2 : 0, boosts: index == 0 ? 9 : 0)
        })
    }

    /// Deterministic signed-in sessions: this Mac, a phone and a browser elsewhere.
    public func activeSessions() async throws -> [ActiveSession] {
        try await delay()
        return sessions()
    }

    /// Revoked sessions layered over the seeded list, so a revoke stays observable
    /// through `activeSessions`. The current session is never revoked.
    private var sessionOverrides: [ActiveSession]?
    private func sessions() -> [ActiveSession] {
        if let sessionOverrides { return sessionOverrides }
        return [
            ActiveSession(id: "mock-session-current", client: "PaneCord", os: "macOS",
                          platform: "desktop", location: "Warsaw, Poland", isCurrent: true),
            ActiveSession(id: "mock-session-phone", client: "Discord Client", os: "iOS",
                          platform: "mobile", location: "Warsaw, Poland"),
            ActiveSession(id: "mock-session-browser", client: "Chrome", os: "Windows",
                          platform: "web", location: "Berlin, Germany"),
        ]
    }
    public func revokeSession(_ session: String) async throws {
        try await delay()
        guard !session.isEmpty else { throw DiscordServiceError.unknownChannel }
        var list = sessions()
        guard let index = list.firstIndex(where: { $0.id == session }) else {
            throw DiscordServiceError.unknownChannel
        }
        guard !list[index].isCurrent else { throw DiscordServiceError.sendFailed("current session") }
        list.remove(at: index)
        sessionOverrides = list
    }

    /// Deterministic authorized applications: one that only reads and one with a bot user.
    public func authorizedApplications() async throws -> [AuthorizedApplication] {
        try await delay()
        return applications()
    }

    /// Revoked applications layered over the seeded list, so a revoke stays observable
    /// through `authorizedApplications`.
    private var applicationOverrides: [AuthorizedApplication]?
    private func applications() -> [AuthorizedApplication] {
        if let applicationOverrides { return applicationOverrides }
        return [
            AuthorizedApplication(id: 0x0D00_0000_0000_0001, name: "PaneCord Test",
                                  description: "Reads your servers and posts messages.",
                                  scopes: ["identify", "guilds"]),
            AuthorizedApplication(id: 0x0D00_0000_0000_0002, name: "Music Bot",
                                  description: "Joins voice channels and plays music.",
                                  scopes: ["bot", "applications.commands"], isBot: true),
        ]
    }
    public func revokeAuthorizedApplication(_ application: Snowflake) async throws {
        try await delay()
        guard application != 0 else { throw DiscordServiceError.unknownChannel }
        var list = applications()
        guard let index = list.firstIndex(where: { $0.id == application }) else {
            throw DiscordServiceError.unknownChannel
        }
        list.remove(at: index)
        applicationOverrides = list
    }

    public func channels(guild: Snowflake) async throws -> [Channel] {
        try await delay()
        let seeded = (world.channels[guild] ?? []).map { channel in
            guard let status = voiceStatusOverrides[channel.id] else { return channel }
            var updated = channel
            updated.voiceStatus = status.isEmpty ? nil : status
            return updated
        }
        return await navigationState.arrange(guild: guild, seeded)
    }

    /// The mock account moderates every messageable channel, so message moderation is reachable.
    public func manageableChannels(guild: Snowflake) async -> Set<Snowflake> {
        Set((world.channels[guild] ?? []).filter { $0.kind.isMessageable }.map(\.id))
    }
    /// A recorded overwrite wins; otherwise the signed-in member's roles decide, which is the
    /// same answer the app used before channel overwrites were consulted.
    public func channelPermission(channel: Snowflake, flag: PermissionFlag) async -> ChannelVisibilityState {
        if let state = channelPermissions[channel]?[flag] { return state }
        guard let guild = world.channels.first(where: { $0.value.contains { $0.id == channel } })?.key,
              let seeded = world.members[guild]?.first(where: { $0.id == world.me.id }) else {
            return .unknown
        }
        // What everyone may do in the seeded servers.
        if flag == .sendMessages || flag == .sendMessagesInThreads { return .allowed }
        let member = applyingMuteMembers(seeded, guild: guild)
        return member.roles.contains { $0.permissions & flag.bit != 0 } ? .allowed : .denied
    }

    private var threadMemberships: [Snowflake: Bool] = [:]
    func mockThreadMembership(_ id: Snowflake) -> Bool? { threadMemberships[id] }
    public func setThreadMembership(_ thread: Channel, parent: Snowflake, guild: Snowflake, join: Bool) async throws {
        guard thread.threadKind != nil, thread.parentID == parent, thread.guildID == guild, thread.id != parent,
              (world.channels[guild] ?? []).contains(where: { $0.id == parent && ($0.kind.isMessageable || $0.kind.holdsPosts) }),
              mockThreads(guild: guild, parent: parent).contains(where: { $0.id == thread.id }) else { throw DiscordServiceError.unknownChannel }
        try await delay()
        threadMemberships[thread.id] = join
    }
    private var createdThreads: [Snowflake: Channel] = [:]
    /// Forum and media channels made during this session, so their posts work like seeded ones.
    private var createdPostChannels: [Channel] = []
    private func postAwareChannels(_ guild: Snowflake) -> [Channel] {
        (world.channels[guild] ?? []) + createdPostChannels.filter { $0.guildID == guild }
    }
    public func createThread(from message: Message, parent: Channel, name: String) async throws -> Channel {
        guard parent.threadKind == nil, parent.kind == .text || parent.kind == .announcement,
              parent.guildID != 0, (world.channels[parent.guildID] ?? []).contains(where: { $0.id == parent.id }),
              message.channelID == parent.id, message.delivery == .sent, message.id != 0,
              messageCache[parent.id]?.contains(where: { $0.id == message.id }) == true,
              createdThreads[message.id] == nil, (1...100).contains(name.unicodeScalars.count) else { throw DiscordServiceError.unknownChannel }
        try await delay()
        guard createdThreads[message.id] == nil else { throw DiscordServiceError.unknownChannel }
        let thread = Channel(id: message.id, guildID: parent.guildID, name: name, kind: .text, parentID: parent.id, position: 0,
                             threadKind: parent.kind == .announcement ? .announcement : .public, threadArchived: false)
        createdThreads[message.id] = thread
        return thread
    }
    private var threadNames: [Snowflake: String] = [:]
    private var threadArchives: [Snowflake: Bool] = [:]
    /// Forum tags applied to one post, layered over the seeded assignment.
    private var threadTags: [Snowflake: [Snowflake]] = [:]
    private func mockThreads(guild: Snowflake, parent: Snowflake) -> [Channel] {
        guard postAwareChannels(guild).contains(where: { $0.id == parent && ($0.kind.isMessageable || $0.kind.holdsPosts) }) else { return [] }
        let baseline = [(UInt64(0x8000000000000000), "example-thread", ThreadChannelKind.public, false),
                (UInt64(0x7000000000000000), "archived-discussion", .public, true),
                (UInt64(0x6000000000000000), "joined-private-discussion", .private, true)].enumerated().map { index, entry in
            let (mask, name, kind, archived) = entry
            let id = parent ^ mask
            // A forum post carries the tags the mock's forum declares, so the filter chips
            // have something to narrow. The third post stays untagged.
            let tags: [Snowflake] = postAwareChannels(guild).contains { $0.id == parent && $0.kind.holdsPosts }
                ? (index == 0 ? [1] : index == 1 ? [2] : [])
                : []
            return Channel(id: id, guildID: guild, name: threadNames[id] ?? name, kind: .text, parentID: parent, position: 0,
                           threadKind: kind, threadArchived: threadArchives[id] ?? archived,
                           appliedTags: tags)
        }
        return (baseline + createdThreads.values.filter { $0.guildID == guild && $0.parentID == parent }.sorted { $0.id < $1.id }).map { channel in
            var channel = channel
            channel.name = threadNames[channel.id] ?? channel.name
            channel.threadArchived = threadArchives[channel.id] ?? channel.threadArchived
            channel.appliedTags = threadTags[channel.id] ?? channel.appliedTags
            // The seeded private thread is one the account is already in; everything else
            // follows whatever the join and leave calls recorded.
            channel.isThreadMember = threadMemberships[channel.id] ?? (channel.threadKind == .private)
            channel.threadLocked = threadLocks[channel.id] ?? false
            channel.threadOwnerID = world.me.id
            return channel
        }
    }
    public func fetchThread(guild: Snowflake, thread: Snowflake) async throws -> Channel {
        try await delay()
        let parents = (world.channels[guild] ?? []).filter { $0.kind.isMessageable || $0.kind.holdsPosts }
        for parent in parents {
            if let found = mockThreads(guild: guild, parent: parent.id).first(where: { $0.id == thread }) { return found }
        }
        throw DiscordServiceError.unknownChannel
    }
    public func editThread(_ thread: Channel, parent: Snowflake, guild: Snowflake, name: String?, archived: Bool?) async throws -> Channel {
        guard (name != nil) != (archived != nil), thread.guildID == guild, thread.parentID == parent, thread.threadKind != nil,
              mockThreads(guild: guild, parent: parent).contains(where: { $0.id == thread.id }),
              name.map({ (1...100).contains($0.unicodeScalars.count) }) ?? true else { throw DiscordServiceError.unknownChannel }
        try await delay()
        if let name { threadNames[thread.id] = name }
        if let archived { threadArchives[thread.id] = archived }
        return mockThreads(guild: guild, parent: parent).first { $0.id == thread.id }!
    }
    public func archivedThreads(guild: Snowflake, parent: Snowflake, kind: ThreadListKind, before: String?, limit: Int) async throws -> ArchivedThreadPage {
        try await delay()
        guard before == nil, kind != .active else { return ArchivedThreadPage(threads: [], hasMore: false) }
        let channels = mockThreads(guild: guild, parent: parent).filter { channel in
            channel.threadArchived == true && (kind == .publicArchive ? channel.threadKind == .public : channel.threadKind == .private && threadMemberships[channel.id] != false)
        }
        return ArchivedThreadPage(threads: channels.map { ArchivedThreadEntry(channel: $0, archiveTimestamp: "2026-01-01T00:00:00Z") }, hasMore: false)
    }
    public func activeThreads(guild: Snowflake, parent: Snowflake) async throws -> [Channel] {
        try await delay()
        return mockThreads(guild: guild, parent: parent).filter { $0.threadArchived == false }
    }
    public func activeForumPosts(guild: Snowflake, parent: Snowflake, offset: UInt32) async throws -> ActiveForumPostPage {
        guard postAwareChannels(guild).contains(where: { $0.id == parent && $0.kind.holdsPosts }) else {
            throw DiscordServiceError.unknownChannel
        }
        let posts = try await activeThreads(guild: guild, parent: parent)
            .filter { $0.threadKind == .public }
            .sorted { (max($0.id, $0.latestMessageID ?? $0.id), $0.id) > (max($1.id, $1.latestMessageID ?? $1.id), $1.id) }
            .prefix(200)
        let first = min(Int(offset), posts.count)
        let end = min(first + 25, posts.count)
        let pinned = await navigationState.pinned
        return ActiveForumPostPage(threads: Array(posts[first..<end]), nextOffset: end < posts.count ? UInt32(end) : nil,
                                   pinnedThreadIDs: Set(posts.map(\.id)).intersection(pinned),
                                   starterMessages: Dictionary(uniqueKeysWithValues: posts[first..<end].compactMap { post in
                                       messageCache[post.id]?.first { $0.id == post.id }.map { (post.id, $0) }
                                   }))
    }

    public func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails {
        try await delay()
        guard postAwareChannels(guild).contains(where: { $0.id == channel && $0.kind.holdsPosts }) else { throw DiscordServiceError.unknownChannel }
        return ForumDetails(channel: channel, guild: guild, requireTag: true, tags: forumTags(channel: channel))
    }
    /// The seeded tag pair, replaced by whatever `setForumTags` last wrote.
    private var forumTagOverrides: [Snowflake: [ForumTag]] = [:]
    private var nextForumTagID: Snowflake = 0x0E00_0000_0000_0101
    private func forumTags(channel: Snowflake) -> [ForumTag] {
        forumTagOverrides[channel] ?? [ForumTag(id: 1, name: "Discussion", moderated: false),
                                       ForumTag(id: 2, name: "Announcement", moderated: true)]
    }
    public func setForumTags(guild: UInt64, channel: UInt64, tags: [ForumTagDraft]) async throws -> [ForumTag] {
        try await delay()
        guard postAwareChannels(guild).contains(where: { $0.id == channel && $0.kind.holdsPosts }) else {
            throw DiscordServiceError.unknownChannel
        }
        let drafts = try ForumTagRules.validate(tags)
        let known = Set(forumTags(channel: channel).map(\.id))
        var written: [ForumTag] = []
        for draft in drafts {
            if let id = draft.id {
                guard known.contains(id) else { throw DiscordServiceError.unknownChannel }
                written.append(ForumTag(id: id, name: draft.name, moderated: draft.moderated,
                                        emojiID: draft.emojiID, emojiName: draft.emojiName))
            } else {
                nextForumTagID += 1
                written.append(ForumTag(id: nextForumTagID, name: draft.name, moderated: draft.moderated,
                                        emojiID: draft.emojiID, emojiName: draft.emojiName))
            }
        }
        forumTagOverrides[channel] = written
        return written
    }
    public func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>) async throws -> Channel {
        let details = try await forumDetails(guild: parent.guildID, channel: parent.id)
        let moderator = await canApplyModeratorTags(channel: parent.id)
        guard details.valid(title: title, content: content, selected: tags, moderator: moderator) else { throw DiscordServiceError.unknownChannel }
        sendSequence += 1
        let id = UInt64(0x9000000000000000) + sendSequence
        let post = Channel(id: id, guildID: parent.guildID, name: title, kind: .text, parentID: parent.id, position: 0, threadKind: .public, threadArchived: false)
        createdThreads[id] = post
        messageCache[id] = [Message(id: id, channelID: id, author: world.me, content: content, timestamp: now)]
        return post
    }

    public func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>,
                                files: [MessageUpload]) async throws -> Channel {
        let details = try await forumDetails(guild: parent.guildID, channel: parent.id)
        // A post needs text or a file; Discord rejects an empty first message.
        let moderator = await canApplyModeratorTags(channel: parent.id)
        guard files.isEmpty
            ? details.valid(title: title, content: content, selected: tags, moderator: moderator)
            : (details.valid(title: title, content: content.isEmpty ? "x" : content, selected: tags, moderator: moderator) && files.count <= 10)
        else { throw DiscordServiceError.unknownChannel }
        sendSequence += 1
        let id = UInt64(0x9000000000000000) + sendSequence
        let post = Channel(id: id, guildID: parent.guildID, name: title, kind: .text, parentID: parent.id,
                           position: 0, threadKind: .public, threadArchived: false,
                           appliedTags: tags.sorted())
        createdThreads[id] = post
        messageCache[id] = [Message(id: id, channelID: id, author: world.me, content: content, timestamp: now,
                                    attachments: files.enumerated().map { index, file in
                                        Attachment(id: id &+ UInt64(index), filename: file.filename,
                                                   width: nil, height: nil, placeholderHue: 0.5,
                                                   size: file.data.count)
                                    })]
        return post
    }

    public func setForumPostTags(_ post: Channel, guild: UInt64, tags: Set<UInt64>) async throws -> Channel {
        guard let parent = post.parentID, post.threadKind == .public, tags.count <= 5,
              mockThreads(guild: guild, parent: parent).contains(where: { $0.id == post.id }) else { throw DiscordServiceError.unknownChannel }
        let details = try await forumDetails(guild: guild, channel: parent)
        let moderator = await canApplyModeratorTags(channel: parent)
        let applied = mockThreads(guild: guild, parent: parent).first { $0.id == post.id }?.appliedTags ?? []
        guard details.allowsTags(tags, applied: applied, moderator: moderator) else { throw DiscordServiceError.unknownChannel }
        try await delay()
        threadTags[post.id] = tags.sorted()
        return mockThreads(guild: guild, parent: parent).first { $0.id == post.id }!
    }

    private var threadLocks: [Snowflake: Bool] = [:]
    func mockThreadLocked(_ thread: Snowflake) -> Bool? { threadLocks[thread] }
    public func createStandaloneThread(parent: Channel, name: String, privateThread: Bool, invitable: Bool) async throws -> Channel {
        guard parent.kind == .text, parent.threadKind == nil, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.unicodeScalars.count <= 100,
              world.channels[parent.guildID]?.contains(where: { $0.id == parent.id && $0.kind == .text }) == true else { throw DiscordServiceError.unknownChannel }
        try await delay()
        sendSequence += 1
        let id = UInt64(0xA000000000000000) + sendSequence
        let thread = Channel(id: id, guildID: parent.guildID, name: name, kind: .text, parentID: parent.id, position: 0, threadKind: privateThread ? .private : .public, threadArchived: false)
        createdThreads[id] = thread
        messageCache[id] = []
        return thread
    }
    public func setThreadLocked(_ thread: Channel, locked: Bool) async throws {
        guard let parent = thread.parentID, mockThreads(guild: thread.guildID, parent: parent).contains(where: { $0.id == thread.id }) else { throw DiscordServiceError.unknownChannel }
        try await delay()
        threadLocks[thread.id] = locked
    }

    public func relationships() async -> [RelationshipEntry] {
        let users = Dictionary(world.dms.flatMap(\.recipients).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(users.keys).union(friendOverrides.keys).subtracting(removedFriends)
        return ids.sorted().map {
            RelationshipEntry(id: $0, kind: relationshipKind($0), nickname: friendNicknames[$0],
                              user: users[$0], ignored: ignoredUsers.contains($0))
        }
    }

    /// The relationship kind the mock reports for one user: an override, the seeded
    /// incoming request, or a friend.
    private func relationshipKind(_ user: Snowflake) -> UInt64? {
        if let override = friendOverrides[user] { return override }
        return world.requestUsers.contains(user) ? 3 : 1
    }

    public func sendFriendRequest(username: String) async throws {
        try await delay()
        guard !username.isEmpty else { throw DiscordServiceError.unknownChannel }
    }
    public func relationshipAction(_ action: FriendAction, user: Snowflake) async throws {
        try await delay()
        guard user != 0, user != world.me.id else { throw DiscordServiceError.unknownChannel }
        switch action {
        case .add: friendOverrides[user] = 4; removedFriends.remove(user)
        case .accept:
            guard relationshipKind(user) == 3 else { throw DiscordServiceError.unknownChannel }
            friendOverrides[user] = 1
        case .remove: friendOverrides[user] = nil; removedFriends.insert(user)
        case .block: friendOverrides[user] = 2; removedFriends.remove(user)
        case .ignore: ignoredUsers.insert(user)
        case .unignore: ignoredUsers.remove(user)
        }
    }
    public func openDM(user: Snowflake) async throws -> PrivateChannel {
        try await delay()
        guard let channel = world.dms.first(where: { $0.recipients.count == 1 && $0.recipients[0].id == user }) else { throw DiscordServiceError.unknownChannel }
        return channel
    }
    public func setUserNote(_ user: Snowflake, note: String) async throws -> String {
        try await delay()
        guard user != 0, user != world.me.id else { throw DiscordServiceError.unknownChannel }
        guard note.count <= 256 else { throw DiscordServiceError.unknownChannel }
        notesByUser[user] = note.isEmpty ? nil : note
        return note
    }
    public func userNotes() async -> [Snowflake: String] { notesByUser }
    public func userConnections() async throws -> [AccountConnection] {
        try await delay()
        return connections
    }
    public func deleteUserConnection(kind: String, id: String) async throws {
        try await delay()
        guard !kind.isEmpty, !id.isEmpty else { throw DiscordServiceError.unknownChannel }
        guard connections.contains(where: { $0.kind == kind && $0.id == id }) else {
            throw DiscordServiceError.unknownChannel
        }
        connections.removeAll { $0.kind == kind && $0.id == id }
    }
    public func connectionAuthorizeURL(kind: String) async throws -> URL {
        try await delay()
        guard !failConnectionAuthorize, AccountConnection.addableKinds.contains(kind) else {
            throw DiscordServiceError.unknownChannel
        }
        connectionAuthorizeRequests.append(kind)
        return URL(string: "https://discord.com/connections/\(kind)/authorize?fixture=1")!
    }
    func mockSetFailConnectionAuthorize(_ value: Bool) { failConnectionAuthorize = value }
    /// Simulates finishing that provider's browser flow: the connection appears, as it
    /// would after the `discord.com` callback page creates it server-side.
    func mockSimulateConnectionAdded(kind: String) {
        guard !connections.contains(where: { $0.kind == kind }) else { return }
        connections.append(AccountConnection(id: "mock-\(kind)", name: "mock-\(kind)",
                                             kind: kind, revoked: false, verified: true,
                                             visibility: 0))
    }
    public func setRichPresenceIPC(enabled: Bool) async throws -> String? {
        try await delay()
        richPresenceIPCRequests.append(enabled)
        guard enabled else { return nil }
        guard !failRichPresenceIPC else { throw DiscordServiceError.sendFailed("no free IPC socket") }
        return "/tmp/discord-ipc-0"
    }
    public func guildWidgetSettings(guild: Snowflake) async throws -> GuildWidgetSettings {
        try await delay()
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return widgetSettings[guild] ?? GuildWidgetSettings()
    }
    public func modifyGuildWidget(guild: Snowflake, enabled: Bool, channel: Snowflake?) async throws -> GuildWidgetSettings {
        try await delay()
        guard guild != 0, channel != 0 else { throw DiscordServiceError.unknownChannel }
        // A disabled widget cannot name a channel, so the channel is dropped.
        let stored = GuildWidgetSettings(enabled: enabled, channelID: enabled ? channel : nil)
        widgetSettings[guild] = stored
        return stored
    }
    public func guildFolders() async throws -> GuildFolderLayout {
        try await delay()
        return folderLayout ?? seededFolderLayout
    }
    public func saveGuildFolders(base: GuildFolderLayout, folders: [GuildFolderEntry]) async throws -> GuildFolderLayout {
        try await delay()
        if failFolderSaves { throw DiscordServiceError.unknownChannel }
        let current = folderLayout ?? seededFolderLayout
        // A stale base is refused, exactly as the server refuses one.
        guard current.folders == base.folders else { throw DiscordServiceError.unknownChannel }
        let next = GuildFolderLayout(folders: folders, version: current.version + 1)
        folderLayout = next
        savedFolderLayouts.append(next)
        return next
    }
    public func privacySettings() async throws -> PrivacySettings {
        try await delay()
        return privacy ?? seededPrivacySettings
    }
    public func savePrivacySettings(base: PrivacySettings, filterRequests: Bool?, unfilteredGuilds: [Snowflake]) async throws -> PrivacySettings {
        try await delay()
        if privacySaveGateArmed {
            await withCheckedContinuation { privacySaveWaiters.append($0) }
        }
        if privacySaveFailure { throw DiscordServiceError.unknownChannel }
        let current = privacy ?? seededPrivacySettings
        // A stale base is refused, exactly as the server refuses one.
        guard current.filterRequests == base.filterRequests,
              current.unfilteredGuilds == base.unfilteredGuilds
        else { throw DiscordServiceError.unknownChannel }
        let next = PrivacySettings(filterRequests: filterRequests,
                                   unfilteredGuilds: unfilteredGuilds.sorted(),
                                   version: current.version + 1)
        privacy = next
        savedPrivacySettings.append(next)
        return next
    }
    /// Requests from strangers are filtered and no server is exempt.
    private var seededPrivacySettings: PrivacySettings {
        PrivacySettings(filterRequests: true, unfilteredGuilds: [], version: 1)
    }
    public func voiceSettings() async throws -> VoiceSettings {
        try await delay()
        return voice ?? seededVoiceSettings
    }
    public func saveVoiceIdleTimeout(base: UInt32?, seconds: UInt32) async throws -> VoiceSettings {
        try await delay()
        if failVoiceSaves { throw DiscordServiceError.unknownChannel }
        guard VoiceSettings.idleTimeoutRange.contains(seconds) else {
            throw DiscordServiceError.unknownChannel
        }
        let current = voice ?? seededVoiceSettings
        // A stale base is refused, exactly as the server refuses one.
        guard current.idleTimeout == base else { throw DiscordServiceError.unknownChannel }
        let next = VoiceSettings(idleTimeout: seconds, version: current.version + 1)
        voice = next
        savedVoiceSettings.append(next)
        return next
    }
    /// Five minutes, the value Discord's own client starts from.
    private var seededVoiceSettings: VoiceSettings {
        VoiceSettings(idleTimeout: 300, version: 1)
    }
    public func emojiFrecency() async throws -> EmojiFrecency {
        try await delay()
        return frecency ?? seededEmojiFrecency
    }
    public func recordEmojiUse(key: String, reaction: Bool) async throws -> EmojiFrecency {
        try await delay()
        guard !key.isEmpty, key.count <= 64 else { throw DiscordServiceError.unknownChannel }
        let current = frecency ?? seededEmojiFrecency
        var next = current
        // A key already ranked moves to the front rather than appearing twice.
        next.messages.removeAll { $0 == key }
        next.reactions.removeAll { $0 == key }
        if reaction { next.reactions.insert(key, at: 0) } else { next.messages.insert(key, at: 0) }
        next.version = current.version + 1
        frecency = next
        savedEmojiFrecency.append(next)
        return next
    }
    /// Two message keys and one reaction key, so the picker has a category to draw.
    private var seededEmojiFrecency: EmojiFrecency {
        EmojiFrecency(messages: ["joy", "wave"], reactions: ["tada"], version: 1)
    }
    /// One standalone entry per guild, in the seeded rail order.
    private var seededFolderLayout: GuildFolderLayout {
        GuildFolderLayout(folders: world.nodes.flatMap { node -> [GuildFolderEntry] in
            switch node {
            case .guild(let guild): [GuildFolderEntry(guildIDs: [guild.id])]
            case .folder(let folder): folder.guilds.map { GuildFolderEntry(guildIDs: [$0.id]) }
            }
        }, version: 1)
    }
    public func guildWidget(guild: Snowflake) async throws -> GuildWidget {
        try await delay()
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let settings = widgetSettings[guild] ?? GuildWidgetSettings()
        guard settings.enabled else { throw DiscordServiceError.unknownChannel }
        let channels = (world.channels[guild] ?? [])
            .filter { $0.kind == .text }
            .prefix(5)
            .map { WidgetChannel(id: $0.id, name: $0.name, position: $0.position) }
        let members = (world.members[guild] ?? [])
            .filter { $0.user.status != .offline }
            .prefix(8)
            .map { WidgetMember(username: $0.displayName, status: $0.user.status) }
        return GuildWidget(name: world.nodes.compactMap { node -> Guild? in
            if case .guild(let value) = node, value.id == guild { return value }
            return nil
        }.first?.name ?? "Server",
                           instantInvite: URL(string: "https://discord.gg/panecord"),
                           presenceCount: members.count,
                           channels: Array(channels),
                           members: Array(members))
    }

    public func createChannelInvite(channel: Snowflake, maxAge: Int, maxUses: Int, temporary: Bool, unique: Bool) async throws -> ChannelInvite {
        try await delay()
        guard channel != 0, maxAge >= 0, maxAge <= 604_800, maxUses >= 0, maxUses <= 100 else {
            throw DiscordServiceError.unknownChannel
        }
        // `unique` asks for a fresh code even when an equivalent invite exists, which is
        // what the mock always does because it never reuses a code.
        inviteSequence += 1
        let invite = ChannelInvite(code: "panecord\(inviteSequence)",
                                   guildID: guildID(ofChannel: channel),
                                   channelID: channel,
                                   inviter: world.me,
                                   uses: 0,
                                   maxUses: maxUses,
                                   maxAge: maxAge,
                                   temporary: temporary,
                                   createdAt: Date(),
                                   expiresAt: maxAge > 0 ? Date().addingTimeInterval(TimeInterval(maxAge)) : nil)
        invitesByChannel[channel, default: []].append(invite)
        return invite
    }
    public func channelInvites(channel: Snowflake) async throws -> [ChannelInvite] {
        try await delay()
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        return invitesByChannel[channel] ?? []
    }
    public func guildInvites(guild: Snowflake) async throws -> [ChannelInvite] {
        try await delay()
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return invitesByChannel
            .filter { guildID(ofChannel: $0.key) == guild }
            .values
            .flatMap { $0 }
            .sorted { $0.code < $1.code }
    }
    public func deleteInvite(code: String) async throws {
        try await delay()
        guard let channel = invitesByChannel.first(where: { $0.value.contains { $0.code == code } })?.key else {
            throw DiscordServiceError.unknownChannel
        }
        invitesByChannel[channel]?.removeAll { $0.code == code }
        if invitesByChannel[channel]?.isEmpty == true { invitesByChannel[channel] = nil }
    }

    /// The guild a channel belongs to, or nil for a private channel.
    private func guildID(ofChannel channel: Snowflake) -> Snowflake? {
        world.channels.first { $0.value.contains { $0.id == channel } }?.key
    }

    public func privateChannels() async throws -> [PrivateChannel] {
        try await delay()
        #if DEBUG
        if MockStress.enabled { return [PrivateChannel(id: MockStress.channelID, recipients: [], name: "Synthetic stress")] }
        #endif
        return (world.dms + groupDMs)
            .filter { !leftDMs.contains($0.id) }
            .map { dmOverrides[$0.id] ?? $0 }
    }

    public func acceptMessageRequest(channel: Snowflake) async throws {
        guard var request = try await privateChannels().first(where: { $0.id == channel && $0.isMessageRequest }) else {
            throw DiscordServiceError.unknownChannel
        }
        request.isMessageRequest = false
        dmOverrides[channel] = request
    }

    /// Live direct-message calls, keyed by channel. A test seeds one to reach the banner.
    private var dmCallOverrides: [Snowflake: DiscordCall] = [:]
    func mockSetDMCall(_ call: DiscordCall?) {
        guard let call else { return }
        dmCallOverrides[call.channelID] = call
    }
    func mockClearDMCall(channel: Snowflake) { dmCallOverrides[channel] = nil }
    public func dmCalls() async -> [DiscordCall] { dmCallOverrides.values.sorted { $0.channelID < $1.channelID } }
    public func dmCall(channel: Snowflake) async -> DiscordCall? { dmCallOverrides[channel] }

    public func members(guild: Snowflake) async throws -> [Member] {
        try await delay()
        return (world.members[guild] ?? []).map {
            applyingModeration(applyingMuteMembers(applyingVoiceState($0), guild: guild), guild: guild)
        }
    }

    public func guildRoleMemberCounts(guild: Snowflake) async throws -> [Snowflake: Int] {
        try await delay()
        guard guild != 0, let list = roles(guild: guild) else { throw DiscordServiceError.unknownChannel }
        // Count the seeded members that hold each role, so a role nobody holds is absent
        // rather than a fabricated zero.
        let members = world.members[guild] ?? []
        var counts: [Snowflake: Int] = [:]
        for role in list {
            let count = members.filter { member in member.roles.contains { $0.id == role.id } }.count
            if count > 0 { counts[role.id] = count }
        }
        return counts
    }
    public func guildRoles(guild: Snowflake) async throws -> [Role] {
        try await delay()
        return roles(guild: guild) ?? []
    }

    public func readChannelNotifications(guild: Snowflake, channel: Snowflake) async throws -> ChannelNotificationSettings {
        try await delay()
        return notificationSettings[guild]?[channel] ?? ChannelNotificationSettings(known: true, messageNotifications: nil, muted: nil, guildMessageNotifications: 1, guildMuted: false)
    }
    public func updateChannelNotifications(guild: Snowflake, channel: Snowflake, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow? = nil, clearMuteWindow: Bool = false, suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil) async throws -> ChannelNotificationSettings {
        var settings = try await readChannelNotifications(guild: guild, channel: channel)
        if let messageNotifications { settings.messageNotifications = messageNotifications }
        if let muted { settings.muted = muted }
        if clearMuteWindow { settings.muteWindow = nil } else if let muteWindow { settings.muteWindow = muteWindow }
        if let suppressEveryone { settings.suppressEveryone = suppressEveryone }
        if let suppressRoles { settings.suppressRoles = suppressRoles }
        notificationSettings[guild, default: [:]][channel] = settings
        return settings
    }
    public func notificationScopes() async -> [Snowflake: NotificationScope] {
        var scopes: [Snowflake: NotificationScope] = [:]
        for (guild, channels) in notificationSettings {
            scopes[guild, default: NotificationScope()].channels = channels.mapValues {
                NotificationChoice(muted: $0.muted ?? false, mutedUntil: $0.muteWindow?.endTime,
                                   level: $0.messageNotifications)
            }
        }
        for (guild, settings) in guildNotificationSettings {
            scopes[guild, default: NotificationScope()].server = NotificationChoice(
                muted: settings.muted ?? false, mutedUntil: settings.muteWindow?.endTime,
                level: settings.messageNotifications)
            scopes[guild]?.suppressEveryone = settings.suppressEveryone ?? false
            scopes[guild]?.suppressRoles = settings.suppressRoles ?? false
            scopes[guild]?.mobilePush = settings.mobilePush ?? true
        }
        for (guild, list) in channelLists {
            scopes[guild, default: NotificationScope()].listed = list.listed
            scopes[guild]?.hidesMuted = list.hidesMuted
        }
        return scopes
    }
    /// The mock account owns its servers, unless a test says otherwise.
    public func guildPermissions() async -> [Snowflake: UInt64] {
        let owned = (world.nodes + createdGuilds.map(GuildNode.guild)).flatMap(\.allGuilds)
        return Dictionary(owned.map { ($0.id, UInt64.max) }, uniquingKeysWith: { first, _ in first })
            .merging(setPermissions) { $1 }
    }
    private var setPermissions: [Snowflake: UInt64] = [:]
    func mockSetPermissions(_ flags: [PermissionFlag], guild: Snowflake) {
        setPermissions[guild] = flags.reduce(0) { $0 | $1.bit }
    }

    public func readGuildNotifications(guild: Snowflake) async throws -> GuildNotificationSettings {
        try await delay()
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        return guildNotificationSettings[guild]
            ?? GuildNotificationSettings(known: true, messageNotifications: 1, muted: false,
                                         suppressEveryone: false, suppressRoles: false,
                                         mobilePush: true,
                                         channelOverrideCount: notificationSettings[guild]?.count ?? 0)
    }
    public func updateGuildNotifications(guild: Snowflake, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow? = nil, clearMuteWindow: Bool = false, suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil, mobilePush: Bool? = nil) async throws -> GuildNotificationSettings {
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        if let messageNotifications, messageNotifications > 2 { throw DiscordServiceError.unknownChannel }
        var settings = try await readGuildNotifications(guild: guild)
        if let messageNotifications { settings.messageNotifications = messageNotifications }
        if let muted { settings.muted = muted }
        if clearMuteWindow { settings.muteWindow = nil } else if let muteWindow { settings.muteWindow = muteWindow }
        if let suppressEveryone { settings.suppressEveryone = suppressEveryone }
        if let suppressRoles { settings.suppressRoles = suppressRoles }
        if let mobilePush { settings.mobilePush = mobilePush }
        guildNotificationSettings[guild] = settings
        return settings
    }
    public func pins(channel: Snowflake) async throws -> [Message] {
        try await delay()
        let all = try history(channel)
        let ids = pinnedIDs[channel] ?? []
        let pinned = all.filter { ids.contains($0.id) }
        return pinned.isEmpty ? Array(all.suffix(3).reversed()) : Array(pinned.reversed())
    }

    public func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await delay()
        let all = try history(channel)
        let end: Int
        if let before {
            // First index whose id >= before (ids are ascending).
            var lo = 0, hi = all.count
            while lo < hi { let mid = (lo + hi) / 2; if all[mid].id < before { lo = mid + 1 } else { hi = mid } }
            end = lo
        } else {
            end = all.count
        }
        return Array(all[max(0, end - limit)..<end])
    }

    public func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        try await delay()
        let all = try history(channel)
        guard let index = all.firstIndex(where: { $0.id == message }) else { return [] }
        let count = min(100, max(1, limit))
        let start = max(0, min(index - count / 2, all.count - count))
        return Array(all[start..<min(all.count, start + count)])
    }

    public func messages(channel: Snowflake, after: Snowflake, limit: Int) async throws -> [Message] {
        try await delay()
        let all = try history(channel)
        // First index whose id > after (ids are ascending).
        var lo = 0, hi = all.count
        while lo < hi { let mid = (lo + hi) / 2; if all[mid].id <= after { lo = mid + 1 } else { hi = mid } }
        return Array(all[lo..<min(all.count, lo + max(0, limit))])
    }

    public func messages(channel: Snowflake, around: Snowflake, limit: Int) async throws -> [Message] {
        try await messagesAround(channel: channel, message: around, limit: limit)
    }
    public func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await delay()
        if failSends { throw DiscordServiceError.sendFailed("Mock send failure") }
        if !draft.files.isEmpty { uploadPaths.append(draft.uploadPath) }
        if draft.silent { silentSends.append(draft.content) }
        if draft.tts { ttsSends.append(draft.content) }
        var all = try history(channel)
        sendSequence += 1
        let date = max(Date(), (all.last?.timestamp ?? now).addingTimeInterval(1))
        let reply = draft.replyTo.flatMap { id in all.first { $0.id == id } }.map {
            ReplyPreview(messageID: $0.id, author: $0.author, excerpt: String($0.content.prefix(90)))
        }
        let mentioned = world.users.filter { draft.content.contains("<@\($0.id)>") }
        let message = Message(id: SnowflakeCodec.make(date: date, sequence: sendSequence), channelID: channel, author: world.me,
                              content: draft.content, timestamp: date, reply: reply,
                              attachments: draft.files.enumerated().map { index, file in Attachment(id: UInt64(index + 1), filename: file.filename, width: nil, height: nil, placeholderHue: 0, size: file.data.count) },
                              mentions: mentioned, nonce: draft.nonce, tts: draft.tts)
        all.append(message)
        messageCache[channel] = all
        return message
    }

    public func editMessage(channel: Snowflake, message: Snowflake, content: String) async throws -> Message {
        try await delay()
        var all = try history(channel)
        guard let index = all.firstIndex(where: { $0.id == message && $0.author.id == world.me.id }) else { throw DiscordServiceError.unknownChannel }
        all[index].content = content
        all[index].editedAt = Date()
        messageCache[channel] = all
        return all[index]
    }
    public func deleteMessage(channel: Snowflake, message: Snowflake) async throws {
        try await delay()
        var all = try history(channel)
        // The mock account moderates every messageable channel, so it may remove any message there.
        guard let index = all.firstIndex(where: { $0.id == message }) else { throw DiscordServiceError.unknownChannel }
        all.remove(at: index)
        messageCache[channel] = all
    }

    public func bulkDeleteMessages(channel: Snowflake, ids: [Snowflake]) async throws -> Int {
        try await delay()
        guard channel != 0, (2...100).contains(ids.count), Set(ids).count == ids.count else {
            throw DiscordServiceError.unknownChannel
        }
        var all = try history(channel)
        let wanted = Set(ids)
        let before = all.count
        all.removeAll { wanted.contains($0.id) }
        messageCache[channel] = all
        return before - all.count
    }

    public func setReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws {
        try await delay()
        var all = try history(channel)
        guard let index = all.firstIndex(where: { $0.id == message }) else { throw DiscordServiceError.unknownChannel }
        var reactions = all[index].reactions
        if let i = reactions.firstIndex(where: { $0.key == reaction.key }) {
            if reactions[i].me != add { reactions[i].count += add ? 1 : -1; reactions[i].me = add }
            if reactions[i].count <= 0 { reactions.remove(at: i) }
        } else if add {
            var added = reaction; added.count = 1; added.me = true; reactions.append(added)
        }
        all[index].reactions = reactions; messageCache[channel] = all
    }
    public func setBurstReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws {
        try await delay()
        var all = try history(channel)
        guard let index = all.firstIndex(where: { $0.id == message }) else { throw DiscordServiceError.unknownChannel }
        var reactions = all[index].reactions
        if let i = reactions.firstIndex(where: { $0.key == reaction.key }) {
            if reactions[i].meBurst != add {
                reactions[i].count += add ? 1 : -1; reactions[i].burstCount += add ? 1 : -1; reactions[i].meBurst = add
            }
            if reactions[i].count <= 0 { reactions.remove(at: i) }
        } else if add {
            var added = reaction; added.count = 1; added.burstCount = 1; added.meBurst = true; reactions.append(added)
        }
        all[index].reactions = reactions; messageCache[channel] = all
    }
    /// The mock has no per-reaction membership, so it answers with the account itself when
    /// the reaction is the user's own and with the message author otherwise. That is enough
    /// to exercise the sheet's empty, one-row and paging states.
    public func reactionUsers(channel: Snowflake, message: Snowflake, reaction: Reaction,
                              after: Snowflake?, limit: Int) async throws -> [User] {
        try await delay()
        guard channel != 0, message != 0, (1...100).contains(limit) else {
            throw DiscordServiceError.unknownChannel
        }
        if let after, after == 0 { throw DiscordServiceError.unknownChannel }
        let all = try history(channel)
        guard let row = all.first(where: { $0.id == message }),
              let match = row.reactions.first(where: { $0.key == reaction.key }) else {
            throw DiscordServiceError.unknownChannel
        }
        var users: [User] = []
        if match.me { users.append(world.me) }
        if row.author.id != world.me.id { users.append(row.author) }
        guard let after else { return Array(users.prefix(limit)) }
        return Array(users.filter { $0.id > after }.prefix(limit))
    }

    // MARK: Basic Discord actions

    public func sendTyping(channel: Snowflake) async throws {
        try await delay()
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
    }
    public func setPin(channel: Snowflake, message: Snowflake, pinned: Bool) async throws {
        try await delay()
        guard channel != 0, message != 0 else { throw DiscordServiceError.unknownChannel }
        var all = try history(channel)
        guard let index = all.firstIndex(where: { $0.id == message }) else { throw DiscordServiceError.unknownChannel }
        if pinned { pinnedIDs[channel, default: []].insert(message) }
        else { pinnedIDs[channel, default: []].remove(message) }
        all[index].pinned = pinned
        messageCache[channel] = all
    }
    public func forwardMessage(_ message: Message, to channel: Snowflake) async throws -> Message {
        try await delay()
        guard message.id != 0, channel != 0 else { throw DiscordServiceError.unknownChannel }
        var all = try history(channel)
        sendSequence += 1
        let date = max(Date(), (all.last?.timestamp ?? now).addingTimeInterval(1))
        let forwarded = Message(id: SnowflakeCodec.make(date: date, sequence: sendSequence), channelID: channel,
                                author: world.me, content: "", timestamp: date,
                                forward: ForwardedMessage(content: message.content, timestamp: message.timestamp,
                                                          attachments: message.attachments, embeds: message.embeds,
                                                          stickers: message.stickers))
        all.append(forwarded)
        messageCache[channel] = all
        return forwarded
    }
    public func crosspostMessage(channel: Snowflake, message: Snowflake) async throws -> Message {
        try await delay()
        guard channel != 0, message != 0 else { throw DiscordServiceError.unknownChannel }
        var all = try history(channel)
        guard let index = all.firstIndex(where: { $0.id == message }) else { throw DiscordServiceError.unknownChannel }
        all[index].flags |= MessageFlags.crossposted
        messageCache[channel] = all
        return all[index]
    }
    public func followAnnouncementChannel(channel: Snowflake, webhookChannel: Snowflake) async throws -> FollowedChannel {
        try await delay()
        guard channel != 0, webhookChannel != 0, channel != webhookChannel else {
            throw DiscordServiceError.unknownChannel
        }
        guard world.channels.values.contains(where: { $0.contains { $0.id == channel && $0.kind == .announcement } }),
              world.messageableChannels.contains(webhookChannel) else { throw DiscordServiceError.unknownChannel }
        let followed = FollowedChannel(channelID: channel,
                                       webhookID: SnowflakeCodec.make(date: now, sequence: 900_000 + UInt64(followedChannels.count)))
        followedChannels[channel] = followed
        followers[channel, default: []].append(
            ChannelFollower(webhookID: followed.webhookID, channelID: webhookChannel))
        return followed
    }
    /// The follow the mock recorded for one announcement channel, if any.
    func mockFollowedChannel(_ channel: Snowflake) -> FollowedChannel? { followedChannels[channel] }
    /// Every channel following one announcement channel, in the order they were followed.
    public func channelFollowers(channel: Snowflake) async throws -> [ChannelFollower] {
        try await delay()
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        return followers[channel] ?? []
    }
    /// Stop one channel from following. The webhook must be one this mock handed out.
    public func unfollowChannel(channel: Snowflake, webhook: Snowflake) async throws {
        try await delay()
        guard channel != 0, webhook != 0 else { throw DiscordServiceError.unknownChannel }
        guard var list = followers[channel], list.contains(where: { $0.webhookID == webhook }) else {
            throw DiscordServiceError.unknownChannel
        }
        list.removeAll { $0.webhookID == webhook }
        followers[channel] = list
        if followedChannels[channel]?.webhookID == webhook { followedChannels[channel] = nil }
    }
    /// Seeds one follower of an announcement channel, as if another channel had followed it.
    func seedFollower(_ follower: ChannelFollower, of channel: Snowflake) {
        followers[channel, default: []].append(follower)
    }
    public func userProfile(user: Snowflake, guild: Snowflake?) async throws -> UserProfile {
        try await delay()
        let known = ([world.me] + world.users + world.dms.flatMap(\.recipients)).first { $0.id == user }
        guard let known else { throw DiscordServiceError.unknownChannel }
        if let override = profileOverrides[user] { return override }
        let mutual = world.dms.flatMap(\.recipients).filter { $0.id != user && $0.id != world.me.id }
        return UserProfile(user: known, bio: nil, pronouns: nil,
                           mutualFriends: Array(Set(mutual.map(\.id))).compactMap { id in mutual.first { $0.id == id } },
                           mutualFriendsCount: Set(mutual.map(\.id)).count)
    }
    public func createGroupDM(recipients: [Snowflake]) async throws -> PrivateChannel {
        try await delay()
        let users = recipients.compactMap { id in world.users.first { $0.id == id } }
        guard users.count == recipients.count, (2...9).contains(users.count) else { throw DiscordServiceError.unknownChannel }
        sendSequence += 1
        let channel = PrivateChannel(id: SnowflakeCodec.make(date: now, sequence: sendSequence), recipients: users)
        groupDMs.append(channel)
        return channel
    }
    /// The current state of one direct message, seeded or created, with any mutation applied.
    private func currentDM(_ channel: Snowflake) -> PrivateChannel? {
        dmOverrides[channel] ?? (world.dms + groupDMs).first { $0.id == channel }
    }
    public func editGroupDM(channel: Snowflake, name: String?, clearName: Bool, icon: String?, clearIcon: Bool) async throws -> PrivateChannel {
        try await delay()
        guard var dm = currentDM(channel) else { throw DiscordServiceError.unknownChannel }
        if clearName { dm.name = nil }
        if let name { dm.name = name }
        dmOverrides[channel] = dm
        return dm
    }
    public func addGroupRecipient(channel: Snowflake, user: Snowflake) async throws {
        try await delay()
        guard var dm = currentDM(channel),
              let known = world.users.first(where: { $0.id == user }),
              !dm.recipients.contains(where: { $0.id == user }) else { throw DiscordServiceError.unknownChannel }
        dm.recipients.append(known)
        dmOverrides[channel] = dm
    }
    public func removeGroupRecipient(channel: Snowflake, user: Snowflake) async throws {
        try await delay()
        guard var dm = currentDM(channel) else { throw DiscordServiceError.unknownChannel }
        dm.recipients.removeAll { $0.id == user }
        dmOverrides[channel] = dm
    }
    public func leaveChannel(_ channel: Snowflake) async throws {
        try await delay()
        groupDMs.removeAll { $0.id == channel }
        leftDMs.insert(channel)
    }
    /// Conversations this account has left. The seeded ones live in the immutable world, so
    /// leaving is recorded here rather than by removing the row.
    private var leftDMs: Set<Snowflake> = []

    /// Leaving drops the conversation from this account's list without touching the other
    /// recipients, which is what the recipients route does.
    public func leaveGroupDM(_ channel: Snowflake) async throws {
        try await delay()
        guard channel != 0,
              (world.dms + groupDMs).contains(where: { $0.id == channel }),
              !leftDMs.contains(channel) else {
            throw DiscordServiceError.unknownChannel
        }
        leftDMs.insert(channel)
        groupDMs.removeAll { $0.id == channel }
    }
    public func invitePreview(code: String) async throws -> InvitePreview {
        try await delay()
        guard !code.isEmpty else { throw DiscordServiceError.unknownChannel }
        let guild = world.nodes.flatMap(\.allGuilds).first
        return InvitePreview(code: code, guildID: guild?.id, guildName: guild?.name,
                             channelID: world.channels.values.flatMap { $0 }.first?.id,
                             channelName: world.channels.values.flatMap { $0 }.first?.name,
                             memberCount: world.members.values.flatMap { $0 }.count)
    }
    public func joinInvite(code: String) async throws -> JoinedGuild {
        try await delay()
        guard !code.isEmpty, let guild = world.nodes.flatMap(\.allGuilds).first else { throw DiscordServiceError.unknownChannel }
        return JoinedGuild(id: guild.id, name: guild.name)
    }
    public func leaveGuild(_ guild: Snowflake) async throws {
        try await delay()
        guard world.nodes.flatMap(\.allGuilds).contains(where: { $0.id == guild }) else { throw DiscordServiceError.unknownChannel }
    }
    public func guildMember(guild: Snowflake, user: Snowflake) async throws -> Member? {
        try await delay()
        return world.members[guild]?.first { $0.id == user }
    }
    /// The catalog artwork for one effect SKU, or nil when the account owns no such effect.
    public func profileEffect(sku: Snowflake) async throws -> ProfileEffect? {
        try await delay()
        profileEffectRequests.append(sku)
        if profileEffectFailures.contains(sku) { throw DiscordServiceError.unknownChannel }
        return profileEffects[sku]
    }
    /// The catalog decoration for one frame SKU, or nil when the account owns no such frame.
    public func profileFrame(sku: Snowflake) async throws -> ProfileFrame? {
        try await delay()
        profileFrameRequests.append(sku)
        if profileFrameFailures.contains(sku) { throw DiscordServiceError.unknownChannel }
        return profileFrames[sku]
    }
    /// A deterministic catalog: the signed-in account owns two badges, everyone else owns one,
    /// and an unknown user has none.
    public func userBadges(user: Snowflake?) async throws -> [UserBadge] {
        try await delay()
        let target = user ?? world.me.id
        if target == world.me.id {
            let owned = [
                UserBadge(badgeID: 1, name: LocalizedString.string("mock.badges.staff"),
                          description: LocalizedString.string("mock.badges.staffDetail"),
                          owned: true, iconURL: nil, rarity: .mythic),
                UserBadge(badgeID: 2, name: LocalizedString.string("mock.badges.beta"),
                          owned: true, isEarnable: true, currentTier: "gold", nextTier: "diamond",
                          tiers: [BadgeTier(key: "gold", name: "Gold"), BadgeTier(key: "diamond", name: "Diamond")],
                          progress: BadgeProgress(current: 3, threshold: 4),
                          obtainedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            ]
            // The catalog reflects the settings written in this session, in their order.
            let order = badgeSettings.displayOrder(owned: owned.map(\.badgeID))
            return (order + badgeSettings.hidden).compactMap { id in
                owned.first { $0.badgeID == id }.map { badge in
                    var badge = badge
                    badge.hidden = badgeSettings.isHidden(id)
                    return badge
                }
            }
        }
        let known = world.dms.flatMap(\.recipients).contains { $0.id == target }
            || (world.members.values.flatMap { $0 }).contains { $0.id == target }
        guard known else { return [] }
        return [
            UserBadge(badgeID: 3, name: LocalizedString.string("mock.badges.early"),
                      owned: true, rarity: .common),
        ]
    }

    /// Ringing is recorded so a test can assert what was asked for; nothing is delivered.
    public func ringCall(channel: Snowflake, recipient: Snowflake?) async throws {
        try await delay()
        guard channel != 0, recipient != 0 else { throw DiscordServiceError.unknownChannel }
        rings.append((channel: channel, recipient: recipient))
    }
    /// Stopping a ring forgets every ring this session started in that channel.
    public func stopRinging(channel: Snowflake) async throws {
        try await delay()
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        rings.removeAll { $0.channel == channel }
    }

    public func editableBadges() async throws -> [UserBadge] {
        try await userBadges(user: nil).filter(\.owned)
    }

    /// Badge settings are session state: a write replaces them and the next read returns it.
    public func saveBadgeSettings(_ settings: BadgeSettings) async throws -> BadgeSettings {
        try await delay()
        if failBadgeSettings { throw DiscordServiceError.unknownChannel }
        badgeSettings = settings
        return settings
    }

    /// A deterministic card per guild: the first guild carries a description, a brand colour
    /// and two badges so the sheet has something to render; every other guild is bare.
    public func guildProfile(guild: Snowflake) async throws -> GuildProfile {
        try await delay()
        guard let node = world.nodes.flatMap(\.allGuilds).first(where: { $0.id == guild }) else {
            throw DiscordServiceError.unknownChannel
        }
        let members = world.members[guild] ?? []
        let online = members.filter { $0.user.status != .offline && $0.user.status != .unknown }.count
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else {
            return GuildProfile(id: guild, name: node.name, memberCount: members.count)
        }
        return GuildProfile(
            id: guild,
            name: node.name,
            iconHash: "mock",
            description: LocalizedString.string("mock.guildProfile.description"),
            brandColor: 0x58_65F2,
            traits: [
                GuildProfileTrait(label: LocalizedString.string("mock.guildProfile.community"), position: 0),
                GuildProfileTrait(label: LocalizedString.string("mock.guildProfile.verified"),
                                  emojiName: "✅", position: 1),
            ],
            onlineCount: online,
            memberCount: members.count
        )
    }
    public func searchGuildMembers(guild: Snowflake, query: String, limit: Int) async throws -> [Member] {
        try await delay()
        let value = query.lowercased()
        return (world.members[guild] ?? []).filter {
            $0.displayName.lowercased().contains(value) || $0.user.username.lowercased().contains(value)
        }.prefix(max(1, limit)).map { $0 }
    }
    public func searchMembers(guild: Snowflake, filter: MemberSearchFilter) async throws -> MemberSearchPage {
        try await delay()
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let needle = filter.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let wanted = Set(filter.roleIDs)
        var matches = (world.members[guild] ?? []).filter { member in
            let named = needle.isEmpty
                || member.displayName.lowercased().contains(needle)
                || member.user.username.lowercased().contains(needle)
            let roled = wanted.isEmpty || !wanted.isDisjoint(with: member.roles.map(\.id))
            let joined = filter.joinedAfter.map { cutoff in
                Self.mockJoinedAt(member).map { $0 >= cutoff } ?? false
            } ?? true
            return named && roled && joined
        }
        switch filter.sort {
        case .relevance:
            // Closest match first: an exact name beats a prefix, which beats a substring.
            matches.sort { Self.mockRelevance($0, needle) > Self.mockRelevance($1, needle) }
        case .joinedAt:
            matches.sort { (Self.mockJoinedAt($0) ?? .distantPast) < (Self.mockJoinedAt($1) ?? .distantPast) }
        case .joinedAtDescending:
            matches.sort { (Self.mockJoinedAt($0) ?? .distantPast) > (Self.mockJoinedAt($1) ?? .distantPast) }
        case .username:
            matches.sort { $0.user.username.lowercased() < $1.user.username.lowercased() }
        }
        let total = matches.count
        // The cursor is the last member of the previous page, so skip everything up to it.
        if let after = filter.after, let index = matches.firstIndex(where: { $0.id == after.userID }) {
            matches = Array(matches[(index + 1)...])
        }
        let page = Array(matches.prefix(Self.memberSearchPageSize))
        let next = matches.count > page.count
            ? page.last.flatMap { last in Self.mockJoinedAt(last).map { MemberSearchCursor(userID: last.id, joinedAt: $0) } }
            : nil
        return MemberSearchPage(members: page, total: total, next: next)
    }
    /// The mock has no join dates, so it derives a stable one from the user id. Two members
    /// therefore never share a date, which keeps the cursor unambiguous.
    static func mockJoinedAt(_ member: Member) -> Date? {
        Date(timeIntervalSince1970: 1_600_000_000 + Double(member.id % 100_000) * 60)
    }
    static func mockRelevance(_ member: Member, _ needle: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        let name = member.displayName.lowercased()
        let username = member.user.username.lowercased()
        if name == needle || username == needle { return 3 }
        if name.hasPrefix(needle) || username.hasPrefix(needle) { return 2 }
        return 1
    }
    static let memberSearchPageSize = 100
    public func modifyGuildMember(guild: Snowflake, user: Snowflake, nick: String?, clearNick: Bool, roles: [Snowflake]?) async throws -> Member {
        try await delay()
        guard var member = world.members[guild]?.first(where: { $0.id == user }) else { throw DiscordServiceError.unknownChannel }
        if clearNick { member.nickname = nil }
        if let nick { member.nickname = nick }
        if let roles { member.roles = (self.roles(guild: guild) ?? []).filter { roles.contains($0.id) } }
        return member
    }
    public func addGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws {
        try await delay()
        guard var member = world.members[guild]?.first(where: { $0.id == user }) else {
            throw DiscordServiceError.unknownChannel
        }
        guard let value = (roles(guild: guild) ?? []).first(where: { $0.id == role }) else {
            throw DiscordServiceError.unknownChannel
        }
        if !member.roles.contains(where: { $0.id == role }) { member.roles.append(value) }
    }
    public func removeGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws {
        try await delay()
        guard var member = world.members[guild]?.first(where: { $0.id == user }) else {
            throw DiscordServiceError.unknownChannel
        }
        member.roles.removeAll { $0.id == role }
    }
    public func kickGuildMember(guild: Snowflake, user: Snowflake) async throws { try await delay() }
    public func timeoutGuildMember(guild: Snowflake, user: Snowflake, until: Date?) async throws -> Member {
        try await delay()
        guard var member = world.members[guild]?.first(where: { $0.id == user }) else {
            throw DiscordServiceError.unknownChannel
        }
        member.timeoutUntil = until
        return member
    }
    /// The last voice state the mock applied, so tests can observe the call.
    struct MockVoiceState: Equatable, Sendable {
        var mute: Bool?
        var deaf: Bool?
        /// The voice channel the member was moved to, or nil when they were disconnected.
        var channel: Snowflake?
        /// True once a move or disconnect was applied, so a nil channel is not read as
        /// "never moved".
        var moved = false
    }
    private var voiceStates: [Snowflake: MockVoiceState] = [:]
    func mockVoiceState(_ user: Snowflake) -> MockVoiceState? { voiceStates[user] }
    /// The voice channel a member was moved to in this session, or nil when they were
    /// disconnected or never moved.
    func mockVoiceChannel(_ user: Snowflake) -> Snowflake? {
        guard let state = voiceStates[user], state.moved else { return nil }
        return state.channel
    }
    /// The world is immutable, so an applied voice state is layered on when a member is read.
    private func applyingVoiceState(_ member: Member) -> Member {
        guard let state = voiceStates[member.id] else { return member }
        var member = member
        if let mute = state.mute { member.isServerMuted = mute }
        if let deaf = state.deaf { member.isServerDeafened = deaf }
        return member
    }
    /// Guilds where the signed-in account holds `MUTE_MEMBERS`, so the stage panel's
    /// moderator path is reachable.
    private var muteMemberGuilds: Set<Snowflake> = []
    /// Grants the signed-in account `MUTE_MEMBERS` in one guild.
    func mockGrantMuteMembers(guild: Snowflake) { muteMemberGuilds.insert(guild) }
    /// Guilds where the signed-in account holds the moderation permissions, so the member
    /// list's bulk actions are reachable.
    private var moderationGuilds: Set<Snowflake> = []
    /// Grants the signed-in account kick, ban, timeout and nickname permissions in one guild.
    func mockGrantModeration(guild: Snowflake) { moderationGuilds.insert(guild) }
    /// Guilds where the signed-in account holds `ADMINISTRATOR`.
    private var administratorGuilds: Set<Snowflake> = []
    /// Simulates the guild giving the signed-in member `ADMINISTRATOR`, which grants every
    /// permission at once without naming any of them.
    func mockGrantAdministrator(guild: Snowflake) { administratorGuilds.insert(guild) }
    /// Simulates the guild granting one permission to `@everyone`, so a test can watch the
    /// signed-in member inherit it without holding a role of their own.
    func mockGrantEveryone(guild: Snowflake, flag: PermissionFlag) {
        guard var list = roles(guild: guild) else { return }
        list = list.map { role in
            guard role.id == guild else { return role }
            var role = role
            role.permissions |= flag.bit
            return role
        }
        roleOverrides[guild] = list
    }
    /// The world is immutable, so a granted permission is layered on when a member is read.
    private func applyingModeration(_ member: Member, guild: Snowflake) -> Member {
        guard member.id == world.me.id else { return member }
        let administrator = administratorGuilds.contains(guild)
        guard administrator || moderationGuilds.contains(guild) else { return member }
        let bits = administrator
            ? PermissionFlag.administrator.bit
            : PermissionFlag.kickMembers.bit | PermissionFlag.banMembers.bit
                | PermissionFlag.moderateMembers.bit | PermissionFlag.manageNicknames.bit
        var member = member
        member.roles = member.roles.map { role in
            var role = role
            role.permissions |= bits
            return role
        }
        return member
    }
    /// The world is immutable, so a granted permission is layered on when a member is read.
    private func applyingMuteMembers(_ member: Member, guild: Snowflake) -> Member {
        guard muteMemberGuilds.contains(guild), member.id == world.me.id else { return member }
        var member = member
        member.roles = member.roles.map { role in
            var role = role
            role.permissions |= PermissionFlag.muteMembers.bit
            return role
        }
        return member
    }
    public func moveMemberVoice(guild: Snowflake, user: Snowflake, channel: Snowflake?) async throws -> Member {
        try await delay()
        guard let member = world.members[guild]?.first(where: { $0.id == user }) else {
            throw DiscordServiceError.unknownChannel
        }
        if let channel {
            guard world.channels[guild]?.contains(where: { $0.id == channel }) == true else {
                throw DiscordServiceError.unknownChannel
            }
        }
        var state = voiceStates[user] ?? MockVoiceState()
        state.channel = channel
        state.moved = true
        voiceStates[user] = state
        return applyingVoiceState(member)
    }
    public func setMemberVoiceState(guild: Snowflake, user: Snowflake, mute: Bool?, deaf: Bool?) async throws -> Member {
        try await delay()
        guard let member = world.members[guild]?.first(where: { $0.id == user }) else {
            throw DiscordServiceError.unknownChannel
        }
        let previous = voiceStates[user]
        voiceStates[user] = MockVoiceState(mute: mute ?? previous?.mute, deaf: deaf ?? previous?.deaf)
        return applyingVoiceState(member)
    }
    /// Voice occupancy per channel. The first voice and the first stage channel of every guild
    /// start with two participants so the panel has something to show; one is speaking and one
    /// is playing a soundboard sound, and the join, leave and speaking helpers mutate it.
    private var voiceOccupancy: [Snowflake: [VoiceParticipant]] = [:]
    /// Thread rosters the gateway would have reported, keyed by thread id.
    private var threadRosters: [Snowflake: ThreadRoster] = [:]
    /// Request-to-speak timestamps per channel and user, layered over the occupancy.
    private var speakRequests: [Snowflake: [Snowflake: Date]] = [:]
    /// Suppression changes layered over the seeded roster, so a move between the
    /// audience and the speakers stays observable through `voiceParticipants`.
    private var suppressedOverrides: [Snowflake: [Snowflake: Bool]] = [:]
    private func seededVoiceOccupancy(_ channel: Snowflake) -> [VoiceParticipant] {
        guard world.users.count >= 2,
              let guild = world.channels.first(where: { $0.value.contains { $0.id == channel } })?.key,
              let kind = world.channels[guild]?.first(where: { $0.id == channel })?.kind,
              kind == .voice || kind == .stage,
              world.channels[guild]?.first(where: { $0.kind == kind })?.id == channel else { return [] }
        return [VoiceParticipant(user: world.users[0].id, muted: true, speaking: true, cameraOn: true),
                VoiceParticipant(user: world.users[1].id, selfMuted: true, selfDeafened: true,
                                 speakingSoundboard: true, streaming: true)]
    }
    private func occupancy(_ channel: Snowflake) -> [VoiceParticipant] {
        let base = voiceOccupancy[channel] ?? seededVoiceOccupancy(channel)
        let requests = speakRequests[channel] ?? [:]
        let suppressed = suppressedOverrides[channel] ?? [:]
        guard !requests.isEmpty || !suppressed.isEmpty else { return base }
        return base.map { participant in
            var participant = participant
            if requests[participant.user] != nil { participant.requestedToSpeak = true }
            if let value = suppressed[participant.user] { participant.suppressed = value }
            return participant
        }
    }
    public func voiceParticipants(guild: Snowflake, channel: Snowflake) async throws -> [VoiceParticipant] {
        try await delay()
        guard guild != 0, channel != 0,
              world.channels[guild]?.contains(where: {
                  $0.id == channel && ($0.kind == .voice || $0.kind == .stage)
              }) == true else {
            throw DiscordServiceError.unknownChannel
        }
        return occupancy(channel)
    }
    public func sendVoiceChannelEffect(channel: Snowflake, emojiID: Snowflake?, emojiName: String?, animationID: UInt32) async throws {
        try await delay()
        guard channel != 0, (emojiID != nil) != (emojiName != nil) else {
            throw DiscordServiceError.unknownChannel
        }
        sentVoiceEffects.append((channel: channel, emojiID: emojiID, emojiName: emojiName,
                                 animationID: animationID))
    }
    public func threadRoster(thread: Snowflake) async -> ThreadRoster? {
        try? await delay()
        return threadRosters[thread]
    }
    /// Seeds a thread roster, so the thread list has members to show.
    func mockSetThreadRoster(_ roster: ThreadRoster) {
        threadRosters[roster.threadID] = roster
    }
    /// Simulates a member joining the channel, so a test can watch the list grow.
    func mockJoinVoice(channel: Snowflake, user: Snowflake) {
        guard !occupancy(channel).contains(where: { $0.user == user }) else { return }
        voiceOccupancy[channel] = occupancy(channel) + [VoiceParticipant(user: user)]
    }
    /// Simulates a member leaving the channel, so a test can watch the list shrink.
    func mockLeaveVoice(channel: Snowflake, user: Snowflake) {
        voiceOccupancy[channel] = occupancy(channel).filter { $0.user != user }
    }
    /// Simulates the gateway reporting microphone or soundboard activity, so a test can watch
    /// the speaking indicator change.
    func mockSetSpeaking(channel: Snowflake, user: Snowflake, speaking: Bool, soundboard: Bool = false) {
        voiceOccupancy[channel] = occupancy(channel).map { participant in
            guard participant.user == user else { return participant }
            var participant = participant
            participant.speaking = speaking
            participant.speakingSoundboard = soundboard
            return participant
        }
    }
    /// Simulates the gateway reporting a stream's viewer count or pause, so a test can watch
    /// the participant row change without a live stream.
    func mockSetStreamViewers(channel: Snowflake, user: Snowflake, viewers: UInt64?, paused: Bool = false) {
        voiceOccupancy[channel] = occupancy(channel).map { participant in
            guard participant.user == user else { return participant }
            var participant = participant
            participant.streaming = true
            participant.streamViewers = viewers
            participant.streamPaused = paused
            return participant
        }
    }
    /// Video frames the mock was asked to send, so a test can watch the send path without a
    /// camera or a transport.
    private var sentVideoFrames: [Data] = []
    private var selfVideo = false
    private var selfStream = false
    func mockSubmitVideoFrame(_ frame: Data) { sentVideoFrames.append(frame) }
    var mockSentVideoFrames: [Data] { sentVideoFrames }
    func mockSetSelfVideo(_ on: Bool) { selfVideo = on }
    var mockSelfVideo: Bool { selfVideo }
    func mockSetSelfStream(_ on: Bool) { selfStream = on }
    var mockSelfStream: Bool { selfStream }
    public func requestToSpeak(guild: Snowflake, channel: Snowflake, user: Snowflake?,
                               timestamp: Date?) async throws {
        try await delay()
        guard guild != 0, channel != 0, isStageChannel(channel) else {
            throw DiscordServiceError.unknownChannel
        }
        let target = user ?? world.me.id
        guard occupancy(channel).contains(where: { $0.user == target }) else {
            throw DiscordServiceError.sendFailed("the member is not in the stage channel")
        }
        if let timestamp {
            speakRequests[channel, default: [:]][target] = timestamp
        } else {
            speakRequests[channel]?[target] = nil
        }
    }
    /// Move one member between the audience and the speakers of a stage channel. The
    /// channel is found from the roster, because the route names only the guild and the
    /// member.
    public func setVoiceSuppressed(guild: Snowflake, user: Snowflake, suppressed: Bool) async throws {
        try await delay()
        guard guild != 0, user != 0 else { throw DiscordServiceError.unknownChannel }
        let stages = (world.channels[guild] ?? []).filter { $0.kind == .stage }
        guard let channel = stages.first(where: { occupancy($0.id).contains { $0.user == user } }) else {
            throw DiscordServiceError.sendFailed("the member is not in a stage channel")
        }
        suppressedOverrides[channel.id, default: [:]][user] = suppressed
        // As Discord does: unsuppressing another member invites them (their request
        // timestamp is set), and suppressing them takes the timestamp away.
        if suppressed {
            speakRequests[channel.id]?[user] = nil
        } else if speakRequests[channel.id]?[user] == nil {
            speakRequests[channel.id, default: [:]][user] = Date()
        }
    }
    public func setSelfVoiceSuppressed(guild: Snowflake, suppressed: Bool) async throws {
        try await delay()
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let me = world.me.id
        let stages = (world.channels[guild] ?? []).filter { $0.kind == .stage }
        guard let channel = stages.first(where: { occupancy($0.id).contains { $0.user == me } }) else {
            throw DiscordServiceError.sendFailed("not in a stage channel")
        }
        suppressedOverrides[channel.id, default: [:]][me] = suppressed
        // Unsuppressing yourself accepts an invite or takes the stage as a moderator:
        // either way there is no outstanding request afterwards.
        speakRequests[channel.id]?[me] = nil
    }
    /// The suppression the mock holds for one member, so a write is observable.
    func mockSuppressed(channel: Snowflake, user: Snowflake) -> Bool? {
        suppressedOverrides[channel]?[user]
    }
    /// The request-to-speak timestamp the mock holds for one member, so a write is observable.
    func mockRequestToSpeak(channel: Snowflake, user: Snowflake) -> Date? {
        speakRequests[channel]?[user]
    }
    /// Stage mutations layered over the seeded world, so a start, edit or end stays
    /// observable through `stageInstance`. An ended stage is remembered so the seeded
    /// instance does not come back.
    private var stageOverrides: [Snowflake: StageInstance] = [:]
    private var endedStages: Set<Snowflake> = []
    private var nextStageInstanceID: Snowflake = 0x0E7E_0000_0000_0100
    private func isStageChannel(_ channel: Snowflake) -> Bool {
        world.channels.values.contains { $0.contains { $0.id == channel && $0.kind == .stage } }
    }
    /// The first guild's stage channel starts live so the panel has something to show.
    private func seededStageInstance(_ channel: Snowflake) -> StageInstance? {
        guard let guild = world.nodes.flatMap(\.allGuilds).first?.id,
              world.channels[guild]?.first(where: { $0.kind == .stage })?.id == channel else { return nil }
        return StageInstance(id: channel &+ 0x0E7E, channelID: channel,
                             topic: "Launch party", privacyLevel: .guildOnly)
    }
    private func liveStage(_ channel: Snowflake) -> StageInstance? {
        if let override = stageOverrides[channel] { return override }
        return endedStages.contains(channel) ? nil : seededStageInstance(channel)
    }
    public func stageInstance(channel: Snowflake) async throws -> StageInstance? {
        try await delay()
        guard channel != 0, isStageChannel(channel) else { throw DiscordServiceError.unknownChannel }
        return liveStage(channel)
    }
    public func startStage(channel: Snowflake, topic: String, privacyLevel: UInt8?, sendStartNotification: Bool?) async throws -> StageInstance {
        try await delay()
        guard channel != 0, isStageChannel(channel) else { throw DiscordServiceError.unknownChannel }
        guard StageInstance.validationFailure(topic: topic) == nil else {
            throw DiscordServiceError.sendFailed("invalid stage topic")
        }
        if let privacyLevel, StageInstance.PrivacyLevel(rawValue: privacyLevel) == nil {
            throw DiscordServiceError.sendFailed("invalid privacy level")
        }
        guard liveStage(channel) == nil else { throw DiscordServiceError.sendFailed("a stage is already live") }
        nextStageInstanceID += 1
        let instance = StageInstance(id: nextStageInstanceID, channelID: channel, topic: topic,
                                     privacyLevel: privacyLevel.flatMap(StageInstance.PrivacyLevel.init(rawValue:)) ?? .guildOnly)
        stageOverrides[channel] = instance
        endedStages.remove(channel)
        return instance
    }
    public func modifyStage(channel: Snowflake, topic: String?, privacyLevel: UInt8?) async throws -> StageInstance {
        try await delay()
        guard channel != 0, isStageChannel(channel) else { throw DiscordServiceError.unknownChannel }
        guard topic != nil || privacyLevel != nil else { throw DiscordServiceError.sendFailed("empty stage patch") }
        if let topic, StageInstance.validationFailure(topic: topic) != nil {
            throw DiscordServiceError.sendFailed("invalid stage topic")
        }
        if let privacyLevel, StageInstance.PrivacyLevel(rawValue: privacyLevel) == nil {
            throw DiscordServiceError.sendFailed("invalid privacy level")
        }
        guard var instance = liveStage(channel) else { throw DiscordServiceError.unknownChannel }
        if let topic { instance.topic = topic }
        if let level = privacyLevel.flatMap(StageInstance.PrivacyLevel.init(rawValue:)) { instance.privacyLevel = level }
        stageOverrides[channel] = instance
        return instance
    }
    public func endStage(channel: Snowflake) async throws {
        try await delay()
        guard channel != 0, isStageChannel(channel) else { throw DiscordServiceError.unknownChannel }
        guard liveStage(channel) != nil else { throw DiscordServiceError.unknownChannel }
        stageOverrides[channel] = nil
        endedStages.insert(channel)
    }
    public func banGuildMember(guild: Snowflake, user: Snowflake, deleteMessageSeconds: Int?) async throws { try await delay() }
    public func unbanGuildMember(guild: Snowflake, user: Snowflake) async throws { try await delay() }
    public func guildBans(guild: Snowflake, limit: Int, before: Snowflake?) async throws -> [GuildBan] {
        try await delay()
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        let banned = world.users.filter { $0.id % 11 == 0 }.prefix(max(0, limit))
        return banned.map { GuildBan(user: $0, reason: $0.id % 22 == 0 ? "Repeated spam" : nil) }
    }
    public func guildAuditLog(guild: Snowflake, limit: Int, filter: AuditLogFilter) async throws -> AuditLogPage {
        try await delay()
        guard guild != 0 else { throw DiscordServiceError.unknownChannel }
        if let user = filter.userID, user == 0 { throw DiscordServiceError.unknownChannel }
        if let action = filter.actionType, action == 0 || action > 1000 {
            throw DiscordServiceError.unknownChannel
        }
        if filter.before == 0 || filter.after == 0 { throw DiscordServiceError.unknownChannel }
        let actors = world.users.filter { $0.id % 7 == 0 }
        guard !actors.isEmpty else { return AuditLogPage(entries: [], users: []) }
        let channel = world.channels[guild]?.first { $0.kind == .text }?.id ?? 0
        // Each seed carries the diff Discord would report for that action, so the
        // viewer has a created, a removed and a two-sided change to render.
        let seeds: [(action: UInt64, changes: [AuditLogChange], options: String?)] = [
            (31, [AuditLogChange(key: "color", oldValue: "0", newValue: "3447003")], nil),
            (11, [AuditLogChange(key: "name", oldValue: "general", newValue: "welcome")], nil),
            (25, [AuditLogChange(key: "$add", newValue: "Moderator")], nil),
            (25, [AuditLogChange(key: "$remove", oldValue: "Moderator")], nil),
            (73, [], "{\"channel_id\":\"\(channel)\",\"count\":\"5\"}"),
            (10, [], nil),
            (20, [], nil),
            (22, [], nil),
            (72, [], nil),
            (80, [], nil),
        ]
        let count = min(max(0, limit), 24)
        // The actor and action filters narrow the seeds before the page is cut, so a
        // filtered page is shorter rather than padded with entries that do not match.
        let matching = (0..<count).filter { index in
            if let user = filter.userID, actors[index % actors.count].id != user { return false }
            if let action = filter.actionType, UInt64(seeds[index % seeds.count].action) != action {
                return false
            }
            return true
        }
        let entries = matching.map { index -> AuditLogEntry in
            let actor = actors[index % actors.count]
            let seed = seeds[index % seeds.count]
            let id = filter.before.map { $0 > UInt64(index + 1) ? $0 - UInt64(index + 1) : 0 }
                ?? (9_000_000_000_000_000 - UInt64(index))
            return AuditLogEntry(id: id, actionType: seed.action,
                                 userID: actor.id,
                                 targetID: index % 3 == 0 ? String(actor.id) : nil,
                                 reason: index % 4 == 0 ? "Routine cleanup" : nil,
                                 changes: seed.changes,
                                 options: seed.options)
        }
        // `after` keeps only the entries newer than the cursor, which is the opposite end
        // of the page from `before`.
        let visible = filter.after.map { cursor in entries.filter { $0.id > cursor } } ?? entries
        return AuditLogPage(entries: visible, users: actors)
    }
    /// Role mutations layered over the seeded world, so a create, edit, delete or
    /// reorder stays observable through `guildRoles`.
    private var roleOverrides: [Snowflake: [Role]] = [:]
    private var nextRoleID: Snowflake = 0x0BAD_0000_0000_0001
    private func roles(guild: Snowflake) -> [Role]? { roleOverrides[guild] ?? world.roles[guild] }
    public func createGuildRole(guild: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?) async throws -> Role {
        try await delay()
        guard guild != 0, var list = roles(guild: guild) else { throw DiscordServiceError.unknownChannel }
        nextRoleID += 1
        // New roles sit just above @everyone, so push everything else up one step.
        let position = 1
        list = list.map { role in
            var role = role
            if role.position >= position { role.position += 1 }
            return role
        }
        let role = Role(id: nextRoleID, name: name ?? "new role", color: color.flatMap { $0 == 0 ? nil : $0 },
                        position: position, isHoisted: hoist ?? false, isMentionable: mentionable ?? false)
        list.append(role)
        roleOverrides[guild] = list
        return role
    }
    public func modifyGuildRole(guild: Snowflake, role: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?, permissions: UInt64?) async throws -> Role {
        try await delay()
        guard guild != 0, role != 0, var list = roles(guild: guild),
              let index = list.firstIndex(where: { $0.id == role }), !list[index].isManaged else {
            throw DiscordServiceError.unknownChannel
        }
        if let name { list[index].name = name }
        if let color { list[index].color = color == 0 ? nil : color }
        if let hoist { list[index].isHoisted = hoist }
        if let mentionable { list[index].isMentionable = mentionable }
        if let permissions { list[index].permissions = permissions }
        roleOverrides[guild] = list
        return list[index]
    }
    public func deleteGuildRole(guild: Snowflake, role: Snowflake) async throws {
        try await delay()
        guard guild != 0, role != 0, role != guild, var list = roles(guild: guild),
              let index = list.firstIndex(where: { $0.id == role }), !list[index].isManaged else {
            throw DiscordServiceError.unknownChannel
        }
        list.remove(at: index)
        roleOverrides[guild] = list
    }
    public func modifyGuildRolePositions(guild: Snowflake, positions: [(role: Snowflake, position: Int)]) async throws -> [Role] {
        try await delay()
        guard guild != 0, !positions.isEmpty, var list = roles(guild: guild) else {
            throw DiscordServiceError.unknownChannel
        }
        for entry in positions {
            guard entry.role != 0, let index = list.firstIndex(where: { $0.id == entry.role }),
                  !list[index].isManaged else { throw DiscordServiceError.unknownChannel }
            list[index].position = entry.position
        }
        roleOverrides[guild] = list
        return list.sorted { $0.position > $1.position }
    }
    public func editChannel(_ channel: Channel, name: String?, topic: String?, clearTopic: Bool, slowmode: Int?, nsfw: Bool?) async throws -> Channel {
        try await delay()
        if let slowmode, slowmode < 0 || slowmode > 21_600 { throw DiscordServiceError.unknownChannel }
        var value = channel
        if let name { value.name = name }
        if clearTopic { value.topic = nil }
        if let topic { value.topic = topic }
        if let nsfw { value.isNSFW = nsfw }
        if let slowmode { value.slowmode = slowmode }
        return value
    }
    public func createGuildChannel(guild: Snowflake, name: String, kind: ChannelKind, parent: Snowflake?, topic: String?, region: String?) async throws -> Channel {
        try await delay()
        sendSequence += 1
        // Only a voice or stage channel carries a region, matching the core's check.
        let applied = (kind == .voice || kind == .stage) ? region : nil
        let created = Channel(id: SnowflakeCodec.make(date: now, sequence: sendSequence), guildID: guild, name: name,
                              kind: kind, parentID: parent, position: 0, topic: topic, rtcRegion: applied)
        if kind.holdsPosts { createdPostChannels.append(created) }
        return created
    }
    public func deleteChannel(_ channel: Snowflake) async throws { try await delay() }

    /// The regions the mock offers. `us-east` is the closest one, `rotating` is deprecated,
    /// so a picker has both states to show.
    private static let mockRegions: [VoiceRegion] = [
        VoiceRegion(id: "us-east", name: "US East", isOptimal: true, isPrimary: true),
        VoiceRegion(id: "eu-central", name: "Central Europe"),
        VoiceRegion(id: "ap-south", name: "South Asia"),
        VoiceRegion(id: "rotating", name: "Rotating", isDeprecated: true),
    ]

    public func voiceRegions() async throws -> [VoiceRegion] {
        try await delay()
        return Self.mockRegions
    }

    /// The first guild restricts its regions to two, so the guild subset differs from the
    /// global list.
    public func guildVoiceRegions(guild: Snowflake) async throws -> [VoiceRegion] {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else { return Self.mockRegions }
        return Array(Self.mockRegions.prefix(2))
    }

    /// Region overrides layered over the seeded world, so a set stays observable.
    private var regionOverrides: [Snowflake: String?] = [:]
    /// Voice channel status lines layered over the seeded world, so a set and a clear stay
    /// observable through `channels(guild:)`.
    private var voiceStatusOverrides: [Snowflake: String] = [:]

    public func setChannelRegion(_ channel: Snowflake, region: String?) async throws -> Channel {
        try await delay()
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        guard let guild = world.channels.first(where: { $0.value.contains { $0.id == channel } })?.key,
              let existing = world.channels[guild]?.first(where: { $0.id == channel }) else {
            throw DiscordServiceError.unknownChannel
        }
        guard existing.kind == .voice || existing.kind == .stage else {
            throw DiscordServiceError.unknownChannel
        }
        if let region, !Self.mockRegions.contains(where: { $0.id == region }) {
            throw DiscordServiceError.unknownChannel
        }
        regionOverrides[channel] = region
        var updated = existing
        updated.rtcRegion = region
        return updated
    }

    public func setVoiceChannelStatus(channel: Snowflake, status: String?) async throws {
        try await delay()
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        guard let existing = world.channels.values.joined().first(where: { $0.id == channel }) else {
            throw DiscordServiceError.unknownChannel
        }
        guard existing.kind == .voice || existing.kind == .stage else {
            throw DiscordServiceError.unknownChannel
        }
        if let status, status.count > 500 {
            throw DiscordServiceError.unknownChannel
        }
        // An empty string records a clear, so a seeded status does not come back.
        voiceStatusOverrides[channel] = status ?? ""
    }

    /// Permission overwrite mutations layered over the seeded world, so a set and a
    /// delete stay observable through `channelPermissionOverwrites`.
    private var overwriteOverrides: [Snowflake: [PermissionOverwrite]] = [:]
    private func overwrites(channel: Snowflake) -> [PermissionOverwrite]? {
        overwriteOverrides[channel] ?? seededOverwrites(channel)
    }
    /// The guild's moderator role may manage messages here and one member may not send
    /// them, so the editor has both kinds of overwrite to show.
    private func seededOverwrites(_ channel: Snowflake) -> [PermissionOverwrite]? {
        guard let guild = world.channels.first(where: { $0.value.contains { $0.id == channel } })?.key,
              let moderator = roles(guild: guild)?.first(where: { $0.name == "Moderator" }),
              let member = world.members[guild]?.first(where: { !$0.user.isBot && $0.user.id != world.me.id }) else { return nil }
        return [PermissionOverwrite(target: moderator.id, isRole: true, allow: PermissionFlag.manageMessages.bit, deny: 0),
                PermissionOverwrite(target: member.id, isRole: false, allow: 0, deny: PermissionFlag.sendMessages.bit)]
    }
    public func channelPermissionOverwrites(channel: Snowflake) async throws -> [PermissionOverwrite] {
        try await delay()
        guard channel != 0, let list = overwrites(channel: channel) else { throw DiscordServiceError.unknownChannel }
        return list
    }
    public func setChannelPermissionOverwrite(channel: Snowflake, target: Snowflake, isRole: Bool, allow: UInt64, deny: UInt64) async throws {
        try await delay()
        guard channel != 0, target != 0, var list = overwrites(channel: channel) else { throw DiscordServiceError.unknownChannel }
        let value = PermissionOverwrite(target: target, isRole: isRole, allow: allow, deny: deny)
        if let index = list.firstIndex(where: { $0.target == target }) { list[index] = value } else { list.append(value) }
        overwriteOverrides[channel] = list
    }
    public func deleteChannelPermissionOverwrite(channel: Snowflake, target: Snowflake) async throws {
        try await delay()
        guard channel != 0, target != 0, var list = overwrites(channel: channel) else { throw DiscordServiceError.unknownChannel }
        list.removeAll { $0.target == target }
        overwriteOverrides[channel] = list
    }
    public func setPresence(status: PresenceStatus, customStatus: String?) async throws {
        try await delay()
        presenceOverride = status
        customStatusOverride = customStatus
    }
    public func requestMembers(guild: Snowflake) async throws { try await delay() }

    /// The channel the seeded webhooks belong to: the first text channel of the first guild.
    private var webhookChannel: Snowflake? {
        guard let guild = world.nodes.first?.allGuilds.first?.id else { return nil }
        return (world.channels[guild] ?? []).first { $0.kind == .text }?.id
    }

    /// Webhook mutations layered over the seeded pair, so a create or delete stays
    /// observable through `channelWebhooks`.
    private var webhookOverrides: [Snowflake: [Webhook]] = [:]
    private var nextWebhookID: Snowflake = 0x0D00_0000_0000_0101
    private func webhooks(channel: Snowflake) -> [Webhook] {
        if let override = webhookOverrides[channel] { return override }
        guard channel == webhookChannel else { return [] }
        return Self.mockWebhookNames.enumerated().map { index, name in
            Webhook(id: 0x0D00_0000_0000_0001 &+ UInt64(index), name: name, channelID: channel,
                    token: "mock-webhook-token-\(index)",
                    avatarURL: MockMedia.url("emoji", String(name.prefix(1)),
                                             ["hue": "\(Double(index) / 3)", "animated": "0"]),
                    owner: world.me)
        }
    }
    /// The channel whose webhook list holds `webhook`, so a delete targets the channel
    /// the sheet was opened for.
    private func webhookOwner(_ webhook: Snowflake) -> Snowflake? {
        if let channel = webhookOverrides.first(where: { $0.value.contains { $0.id == webhook } })?.key {
            return channel
        }
        guard let channel = webhookChannel, webhooks(channel: channel).contains(where: { $0.id == webhook }) else {
            return nil
        }
        return channel
    }
    private func knownChannel(_ channel: Snowflake) -> Bool {
        world.channels.values.contains { $0.contains { $0.id == channel } }
    }
    public func channelWebhooks(channel: Snowflake) async throws -> [Webhook] {
        try await delay()
        guard channel != 0, knownChannel(channel) else { throw DiscordServiceError.unknownChannel }
        return webhooks(channel: channel)
    }
    public func createChannelWebhook(channel: Snowflake, name: String, avatar: String?) async throws -> Webhook {
        try await delay()
        guard channel != 0, knownChannel(channel), !name.isEmpty else { throw DiscordServiceError.unknownChannel }
        nextWebhookID += 1
        let webhook = Webhook(id: nextWebhookID, name: name, channelID: channel,
                              token: "mock-webhook-token-\(nextWebhookID)",
                              avatarURL: avatar == nil ? nil
                                  : MockMedia.url("emoji", String(name.prefix(1)), ["hue": "0.5", "animated": "0"]),
                              owner: world.me)
        webhookOverrides[channel] = webhooks(channel: channel) + [webhook]
        return webhook
    }
    public func deleteWebhook(_ webhook: Snowflake) async throws {
        try await delay()
        guard webhook != 0, let channel = webhookOwner(webhook) else { throw DiscordServiceError.unknownChannel }
        webhookOverrides[channel] = webhooks(channel: channel).filter { $0.id != webhook }
    }
    /// Every webhook the guild's channels hold, with `guildID` filled in the way the
    /// guild-wide route reports it.
    public func guildWebhooks(guild: Snowflake) async throws -> [Webhook] {
        try await delay()
        guard guild != 0, let channels = world.channels[guild] else { throw DiscordServiceError.unknownChannel }
        return channels.flatMap { channel in
            webhooks(channel: channel.id).map { webhook in
                var copy = webhook
                copy.guildID = guild
                return copy
            }
        }
    }
    public func modifyWebhook(_ webhook: Snowflake, name: String?, channel: Snowflake?,
                              avatar: String?) async throws -> Webhook {
        try await delay()
        guard webhook != 0, let owner = webhookOwner(webhook),
              let existing = webhooks(channel: owner).first(where: { $0.id == webhook }) else {
            throw DiscordServiceError.unknownChannel
        }
        let target = channel ?? owner
        guard knownChannel(target) else { throw DiscordServiceError.unknownChannel }
        if let name, name.isEmpty { throw DiscordServiceError.unknownChannel }
        var updated = existing
        if let name { updated.name = name }
        updated.channelID = target
        if avatar != nil {
            updated.avatarURL = MockMedia.url("emoji", String(updated.name.prefix(1)),
                                              ["hue": "0.5", "animated": "0"])
        }
        webhookOverrides[owner] = webhooks(channel: owner).filter { $0.id != webhook }
        webhookOverrides[target] = webhooks(channel: target) + [updated]
        return updated
    }

    /// Deterministic per-guild emoji. The third one is unavailable so the picker's
    /// disabled state is exercised without a live account.
    public func guildEmojis(guild: Snowflake) async throws -> [CustomEmoji] {
        try await delay()
        guard world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return emojis(guild: guild)
    }

    /// Emoji mutations layered over the seeded world, so an upload, rename or delete
    /// stays observable through `guildEmojis`.
    private var emojiOverrides: [Snowflake: [CustomEmoji]] = [:]
    private var nextEmojiID: Snowflake = 0x0E00_0000_0000_0001
    private func emojis(guild: Snowflake) -> [CustomEmoji] {
        if let override = emojiOverrides[guild] { return override }
        return Self.mockEmojiNames.enumerated().map { index, name in
            let animated = index % 2 == 1
            return CustomEmoji(id: guild &+ UInt64(index + 1), name: name, animated: animated,
                               url: MockMedia.url("emoji", name, ["hue": "\(Double(index) / 6)", "animated": animated ? "1" : "0"]),
                               available: index != 2)
        }
    }
    public func createGuildEmoji(guild: Snowflake, name: String, image: String, roles: [Snowflake]?) async throws -> CustomEmoji {
        try await delay()
        guard guild != 0, world.channels[guild] != nil, !name.isEmpty, !image.isEmpty else {
            throw DiscordServiceError.unknownChannel
        }
        nextEmojiID += 1
        let animated = image.hasPrefix("data:image/gif")
        let emoji = CustomEmoji(id: nextEmojiID, name: name, animated: animated,
                                url: MockMedia.url("emoji", name, ["hue": "0.5", "animated": animated ? "1" : "0"]))
        emojiOverrides[guild] = emojis(guild: guild) + [emoji]
        return emoji
    }
    public func modifyGuildEmoji(guild: Snowflake, emoji: Snowflake, name: String?, roles: [Snowflake]?) async throws -> CustomEmoji {
        try await delay()
        guard guild != 0, emoji != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        var list = emojis(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == emoji }) else { throw DiscordServiceError.unknownChannel }
        if let name { list[index].name = name }
        emojiOverrides[guild] = list
        return list[index]
    }
    public func deleteGuildEmoji(guild: Snowflake, emoji: Snowflake) async throws {
        try await delay()
        guard guild != 0, emoji != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        var list = emojis(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == emoji }) else { throw DiscordServiceError.unknownChannel }
        list.remove(at: index)
        emojiOverrides[guild] = list
    }

    public func guildStickers(guild: Snowflake) async throws -> [Sticker] {
        try await delay()
        guard world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return stickers(guild: guild)
    }

    /// Two global packs, so the picker has something to show in a direct message, where no
    /// guild sticker exists.
    public func stickerPacks() async throws -> [StickerPack] {
        try await delay()
        return Self.mockStickerPacks
    }

    /// One sticker by id, searched across every guild's stickers and then the global packs.
    /// A guild sticker wins over a pack sticker with the same id, which cannot happen in the
    /// seeded world but keeps the lookup deterministic.
    public func sticker(_ sticker: Snowflake) async throws -> Sticker {
        try await delay()
        guard sticker != 0 else { throw DiscordServiceError.unknownChannel }
        let guildStickers = world.channels.keys.sorted().flatMap { stickers(guild: $0) }
        let packStickers = Self.mockStickerPacks.flatMap(\.stickers)
        guard let match = (guildStickers + packStickers).first(where: { $0.id == sticker }) else {
            throw DiscordServiceError.unknownChannel
        }
        return match
    }

    /// A preview image for a well-formed stream key, nil for anything else. The mock does not
    /// model live streams, so the address is synthetic but shaped like the real one.
    public func streamPreview(key: String) async throws -> URL? {
        try await delay()
        let parts = key.split(separator: ":", omittingEmptySubsequences: false)
        let shapeIsValid = (parts.count == 4 && parts[0] == "guild") || (parts.count == 3 && parts[0] == "call")
        guard shapeIsValid, parts.dropFirst().allSatisfy({ UInt64($0).map { $0 != 0 } == true }) else {
            return nil
        }
        return MockMedia.url("stream", key, ["hue": "0.58"])
    }

    /// Sticker mutations layered over the seeded world, so an upload, rename or delete
    /// stays observable through `guildStickers`.
    private var stickerOverrides: [Snowflake: [Sticker]] = [:]
    private var nextStickerID: Snowflake = 0x0E00_0000_0000_0101
    private func stickers(guild: Snowflake) -> [Sticker] {
        if let override = stickerOverrides[guild] { return override }
        return Self.mockStickerNames.enumerated().map { index, name in
            let format: Sticker.Format = index == 1 ? .gif : .png
            return Sticker(id: guild &+ UInt64(100 + index), name: name, format: format,
                           url: MockMedia.url("sticker", name, ["hue": "\(Double(index) / 4)", "animated": format == .gif ? "1" : "0"]),
                           description: "\(name) sticker", tags: name.lowercased())
        }
    }
    public func createGuildSticker(guild: Snowflake, name: String, description: String, tags: String, image: String) async throws -> Sticker {
        try await delay()
        guard guild != 0, world.channels[guild] != nil, !name.isEmpty, !image.isEmpty else {
            throw DiscordServiceError.unknownChannel
        }
        nextStickerID += 1
        let format: Sticker.Format = image.hasPrefix("data:image/gif") ? .gif
            : image.hasPrefix("data:image/apng") ? .apng : .png
        let sticker = Sticker(id: nextStickerID, name: name, format: format,
                              url: MockMedia.url("sticker", name, ["hue": "0.5", "animated": format == .gif ? "1" : "0"]),
                              description: description, tags: tags)
        stickerOverrides[guild] = stickers(guild: guild) + [sticker]
        return sticker
    }
    public func modifyGuildSticker(guild: Snowflake, sticker: Snowflake, name: String?, description: String?, tags: String?) async throws -> Sticker {
        try await delay()
        guard guild != 0, sticker != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        var list = stickers(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == sticker }) else { throw DiscordServiceError.unknownChannel }
        if let name { list[index].name = name }
        if let description { list[index].description = description }
        if let tags { list[index].tags = tags }
        stickerOverrides[guild] = list
        return list[index]
    }
    public func deleteGuildSticker(guild: Snowflake, sticker: Snowflake) async throws {
        try await delay()
        guard guild != 0, sticker != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        var list = stickers(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == sticker }) else { throw DiscordServiceError.unknownChannel }
        list.remove(at: index)
        stickerOverrides[guild] = list
    }

    /// Discord's default sounds, available in every guild. Deterministic, so the picker
    /// shows the same grid on every launch.
    public func defaultSoundboardSounds() async throws -> [SoundboardSound] {
        try await delay()
        return Self.mockDefaultSounds.enumerated().map { index, entry in
            SoundboardSound(id: 0x0F00_0000_0000_0001 &+ UInt64(index), guildID: nil,
                            name: entry.name, emojiName: entry.emoji, isDefault: true)
        }
    }

    /// Deterministic per-guild sounds. The third one is unavailable so the picker's
    /// disabled state is exercised without a live account.
    public func guildSoundboardSounds(guild: Snowflake) async throws -> [SoundboardSound] {
        try await delay()
        guard world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return soundboardSounds(guild: guild)
    }

    /// Sound mutations layered over the seeded world, so an upload, rename or delete stays
    /// observable through `guildSoundboardSounds`.
    private var soundboardOverrides: [Snowflake: [SoundboardSound]] = [:]
    private var nextSoundboardID: Snowflake = 0x0F00_0000_0000_0101
    /// The last sound `sendSoundboardSound` accepted, so a test can observe a play.
    public private(set) var lastPlayedSound: (channel: Snowflake, sound: Snowflake)?
    private func soundboardSounds(guild: Snowflake) -> [SoundboardSound] {
        if let override = soundboardOverrides[guild] { return override }
        return Self.mockGuildSounds.enumerated().map { index, entry in
            SoundboardSound(id: guild &+ UInt64(300 + index), guildID: guild, name: entry.name,
                            volume: index == 1 ? 0.8 : 1, emojiName: entry.emoji,
                            available: index != 2)
        }
    }
    public func createGuildSoundboardSound(guild: Snowflake, name: String, sound: String, volume: Double?, emojiName: String?) async throws -> SoundboardSound {
        try await delay()
        guard guild != 0, world.channels[guild] != nil, !name.isEmpty, !sound.isEmpty else {
            throw DiscordServiceError.unknownChannel
        }
        nextSoundboardID += 1
        let created = SoundboardSound(id: nextSoundboardID, guildID: guild, name: name,
                                      volume: volume ?? 1, emojiName: emojiName)
        soundboardOverrides[guild] = soundboardSounds(guild: guild) + [created]
        return created
    }
    public func modifyGuildSoundboardSound(guild: Snowflake, sound: Snowflake, name: String?, volume: Double?, emojiName: String?) async throws -> SoundboardSound {
        try await delay()
        guard guild != 0, sound != 0, world.channels[guild] != nil,
              name != nil || volume != nil || emojiName != nil else {
            throw DiscordServiceError.unknownChannel
        }
        var list = soundboardSounds(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == sound }) else { throw DiscordServiceError.unknownChannel }
        if let name { list[index].name = name }
        if let volume { list[index].volume = volume }
        if let emojiName { list[index].emojiName = emojiName }
        soundboardOverrides[guild] = list
        return list[index]
    }
    public func deleteGuildSoundboardSound(guild: Snowflake, sound: Snowflake) async throws {
        try await delay()
        guard guild != 0, sound != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        var list = soundboardSounds(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == sound }) else { throw DiscordServiceError.unknownChannel }
        list.remove(at: index)
        soundboardOverrides[guild] = list
    }
    /// A play is recorded only for a sound the guild can actually use, so an unavailable
    /// sound fails the way the core would.
    public func sendSoundboardSound(channel: Snowflake, sound: Snowflake) async throws {
        try await delay()
        guard channel != 0, sound != 0 else { throw DiscordServiceError.unknownChannel }
        guard let guild = world.channels.first(where: { $0.value.contains { $0.id == channel } })?.key else {
            throw DiscordServiceError.unknownChannel
        }
        let defaults = try await defaultSoundboardSounds()
        let guildSounds = try await guildSoundboardSounds(guild: guild)
        guard let match = (defaults + guildSounds).first(where: { $0.id == sound }) else {
            throw DiscordServiceError.unknownChannel
        }
        guard match.available else { throw DiscordServiceError.sendFailed("That sound is unavailable.") }
        lastPlayedSound = (channel, sound)
    }

    /// Deterministic chat-input commands: one with a required string option and a choice
    /// list, one with a required boolean.
    public func applicationCommands(guild: Snowflake?) async throws -> [ApplicationCommand] {
        try await delay()
        guard !failCommands else { throw DiscordServiceError.sendFailed("commands unavailable") }
        return Self.mockCommands
    }

    /// The index route answers with the same seeded commands, so the composer sees one
    /// catalog whichever route it takes.
    public func applicationCommandIndex(channel: Snowflake, guild: Snowflake?) async throws -> [ApplicationCommand] {
        try await delay()
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        guard !failCommands else { throw DiscordServiceError.sendFailed("commands unavailable") }
        return Self.mockCommands
    }

    /// The last command `invokeApplicationCommand` accepted, so a test can observe it.
    public private(set) var lastCommandInvocation: CommandInvocation?

    public struct CommandInvocation: Equatable, Sendable {
        public var command: ApplicationCommand
        public var guild: Snowflake?
        public var channel: Snowflake
        public var options: [CommandOptionValue]
    }

    /// A command the mock does not seed, or one missing a required option, fails the way the
    /// core would.
    public func invokeApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake, options: [CommandOptionValue]) async throws -> String {
        try await delay()
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        guard !failCommands else { throw DiscordServiceError.sendFailed("commands unavailable") }
        guard let seeded = Self.mockCommands.first(where: { $0.id == command.id }) else {
            throw DiscordServiceError.unknownChannel
        }
        let provided = Set(options.map(\.name))
        guard seeded.requiredOptions.allSatisfy({ provided.contains($0.name) }) else {
            throw DiscordServiceError.sendFailed("A required option is missing.")
        }
        lastCommandInvocation = CommandInvocation(command: seeded, guild: guild, channel: channel, options: options)
        return "{\"type\":4,\"data\":{\"content\":\"\(seeded.name)\"}}"
    }

    /// The suggestions the mock answers an autocomplete request with, filtered by the
    /// focused text. A test can read `lastAutocomplete` to see what was asked.
    static let mockAutocompleteChoices = ["alpha", "beta", "gamma", "delta"]

    public func autocompleteApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake,
                                               options: [CommandOptionValue], focused: String,
                                               value: String) async throws -> [CommandChoice] {
        try await delay()
        guard channel != 0 else { throw DiscordServiceError.unknownChannel }
        guard !failCommands else { throw DiscordServiceError.sendFailed("commands unavailable") }
        guard !focused.isEmpty else { throw DiscordServiceError.sendFailed("no focused option") }
        guard Self.mockCommands.contains(where: { $0.id == command.id }) else {
            throw DiscordServiceError.unknownChannel
        }
        lastAutocomplete = AutocompleteRequest(command: command.id, guild: guild, channel: channel,
                                               options: options, focused: focused, value: value)
        let query = value.lowercased()
        return Self.mockAutocompleteChoices
            .filter { query.isEmpty || $0.hasPrefix(query) }
            .map { CommandChoice(name: $0.capitalized, value: $0) }
    }

    /// One autocomplete request the mock answered.
    public struct AutocompleteRequest: Equatable, Sendable {
        public var command: Snowflake
        public var guild: Snowflake?
        public var channel: Snowflake
        public var options: [CommandOptionValue]
        public var focused: String
        public var value: String
    }

    /// The last autocomplete request the mock answered, so a test can observe it.
    public private(set) var lastAutocomplete: AutocompleteRequest?

    /// The last component interaction the mock accepted, so a test can observe it.
    public private(set) var lastComponentInteraction: ComponentInteraction?
    /// The last modal submit the mock accepted, so a test can observe it.
    public private(set) var lastModalSubmit: (form: ModalForm, values: [ModalInputValue])?
    /// The last activity invite the mock was asked to create.
    public private(set) var lastActivityInvite: (channel: Snowflake, application: Snowflake, maxAge: Int, maxUses: Int)?

    /// Answers a press with an ephemeral message, the way a bot that only acknowledges does.
    public func sendComponentInteraction(_ interaction: ComponentInteraction) async throws -> String {
        try await delay()
        guard interaction.channel != 0, !interaction.customID.isEmpty else { throw DiscordServiceError.unknownChannel }
        guard !failComponentInteractions else { throw DiscordServiceError.sendFailed("interactions unavailable") }
        lastComponentInteraction = interaction
        return "{\"type\":4,\"data\":{\"content\":\"ok\",\"flags\":64}}"
    }

    /// Answers a modal submit with an ephemeral message, the way a bot that only
    /// acknowledges does.
    public func submitModal(_ form: ModalForm, values: [ModalInputValue]) async throws -> String {
        try await delay()
        guard form.channel != 0, !form.customID.isEmpty, !values.isEmpty else {
            throw DiscordServiceError.unknownChannel
        }
        guard !failComponentInteractions else { throw DiscordServiceError.sendFailed("interactions unavailable") }
        lastModalSubmit = (form, values)
        return "{\"type\":4,\"data\":{\"content\":\"submitted\",\"flags\":64}}"
    }

    /// The applications the mock offers as activities. Two have icons and one does not,
    /// so the row's fallback is reachable.
    static let mockEmbeddedApplications: [EmbeddedApplication] = [
        EmbeddedApplication(id: 0x0C00_0000_0000_0200, name: "Watch Together",
                              icon: "a_1f3a2b4c5d6e7f8091a2b3c4d5e6f708",
                              description: "Watch videos with friends in a voice channel.",
                              summary: "Watch videos together"),
        EmbeddedApplication(id: 0x0C00_0000_0000_0201, name: "Sketch Heads",
                              icon: "b_2e4f6a8c0d1e3f5a7b9c1d3e5f7a9b0c",
                              description: "Draw and guess with the channel.",
                              summary: "Draw and guess"),
        EmbeddedApplication(id: 0x0C00_0000_0000_0202, name: "Chess in the Park",
                              description: "Play chess in the channel.",
                              summary: ""),
    ]

    public func embeddedApplications(guild: Snowflake?) async throws -> [EmbeddedApplication] {
        try await delay()
        guard !failEmbeddedApplications else { throw DiscordServiceError.sendFailed("activities unavailable") }
        return Self.mockEmbeddedApplications
    }

    public func createActivityInvite(channel: Snowflake, application: Snowflake, maxAge: Int, maxUses: Int) async throws -> ActivityInvite {
        try await delay()
        guard channel != 0, application != 0 else { throw DiscordServiceError.unknownChannel }
        guard Self.mockEmbeddedApplications.contains(where: { $0.id == application }) else {
            throw DiscordServiceError.sendFailed("unknown activity")
        }
        guard ActivityInviteLimits.rejection(maxAge: maxAge, maxUses: maxUses) == nil else {
            throw DiscordServiceError.sendFailed("invite limits out of range")
        }
        lastActivityInvite = (channel, application, maxAge, maxUses)
        return ActivityInvite(code: "activity-\(application)", applicationID: application)
    }

    static let mockCommands: [ApplicationCommand] = [
        ApplicationCommand(
            id: 0x0C00_0000_0000_0001, applicationID: 0x0C00_0000_0000_0100, name: "poll",
            description: "Ask the channel a question",
            options: [
                CommandOption(name: "question", description: "What to ask", kind: .string, required: true,
                              choices: [CommandChoice(name: "Yes or no", value: "yesno"),
                                        CommandChoice(name: "Pick one", value: "pick")]),
            ]),
        ApplicationCommand(
            id: 0x0C00_0000_0000_0002, applicationID: 0x0C00_0000_0000_0100, name: "shrug",
            description: "Post a shrug",
            options: [
                CommandOption(name: "loud", description: "Uppercase the shrug", kind: .boolean, required: true),
            ]),
    ]

    /// Deterministic per-guild AutoModeration rules: a keyword rule that is on, a mention
    /// spam rule that is off and a keyword-preset rule.
    public func automodRules(guild: Snowflake) async throws -> [AutoModRule] {
        try await delay()
        guard world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return moderationRules(guild: guild)
    }

    /// Rule mutations layered over the seeded world, so a toggle, rename or delete stays
    /// observable through `automodRules`.
    private var autoModOverrides: [Snowflake: [AutoModRule]] = [:]
    private func moderationRules(guild: Snowflake) -> [AutoModRule] {
        if let override = autoModOverrides[guild] { return override }
        return [
            AutoModRule(id: guild &+ 0x0A01, name: "Block banned words", enabled: true,
                        eventType: .messageSend, triggerType: .keyword, keywordCount: 3,
                        actionTitles: ["members.automod.action.blockMessage", "members.automod.action.sendAlert"],
                        exemptRoleCount: 1, exemptChannelCount: 2),
            AutoModRule(id: guild &+ 0x0A02, name: "Mention spam", enabled: false,
                        eventType: .messageSend, triggerType: .mentionSpam, mentionLimit: 5,
                        actionTitles: ["members.automod.action.blockMessage", "members.automod.action.timeout"],
                        exemptChannelCount: 1),
            AutoModRule(id: guild &+ 0x0A03, name: "Discord presets", enabled: true,
                        eventType: .messageSend, triggerType: .keywordPreset, keywordCount: 2,
                        actionTitles: ["members.automod.action.blockMessage"]),
        ]
    }
    /// The catalog key for each action a draft asks for, in the order the core reports them.
    private static func actionKeys(for draft: AutoModRuleDraft) -> [String] {
        var keys: [String] = []
        if draft.blockMessage { keys.append("members.automod.action.blockMessage") }
        if draft.alertChannel != nil { keys.append("members.automod.action.sendAlert") }
        if draft.timeoutSeconds != nil { keys.append("members.automod.action.timeout") }
        return keys
    }
    /// A created rule joins the guild's list, so a create stays observable through
    /// `automodRules`.
    private var nextAutoModRuleID: Snowflake = 0x0A10
    public func createAutoModRule(_ draft: AutoModRuleDraft, guild: Snowflake) async throws -> AutoModRule {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        let rule = AutoModRule(
            id: guild &+ nextAutoModRuleID, name: draft.name, enabled: draft.enabled,
            eventType: draft.eventType, triggerType: draft.triggerType,
            keywordCount: draft.keywords.count + draft.regexPatterns.count + draft.presets.count,
            mentionLimit: draft.mentionLimit, actionTitles: Self.actionKeys(for: draft),
            exemptRoleCount: draft.exemptRoles.count, exemptChannelCount: draft.exemptChannels.count)
        nextAutoModRuleID += 1
        var list = moderationRules(guild: guild)
        list.append(rule)
        autoModOverrides[guild] = list
        return rule
    }
    public func modifyAutomodRule(guild: Snowflake, rule: Snowflake, enabled: Bool?, name: String?) async throws -> AutoModRule {
        try await delay()
        guard guild != 0, rule != 0, enabled != nil || name != nil, world.channels[guild] != nil else {
            throw DiscordServiceError.unknownChannel
        }
        var list = moderationRules(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == rule }) else { throw DiscordServiceError.unknownChannel }
        if let enabled { list[index].enabled = enabled }
        if let name { list[index].name = name }
        autoModOverrides[guild] = list
        return list[index]
    }
    public func deleteAutomodRule(guild: Snowflake, rule: Snowflake) async throws {
        try await delay()
        guard guild != 0, rule != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        var list = moderationRules(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == rule }) else { throw DiscordServiceError.unknownChannel }
        list.remove(at: index)
        autoModOverrides[guild] = list
    }

    /// Deterministic per-guild scheduled events: an upcoming voice event, a running
    /// external event and a finished stage event.
    public func scheduledEvents(guild: Snowflake) async throws -> [ScheduledEvent] {
        try await delay()
        guard world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return events(guild: guild)
    }

    /// Event mutations layered over the seeded world, so a create, edit or delete stays
    /// observable through `scheduledEvents`.
    private var scheduledEventOverrides: [Snowflake: [ScheduledEvent]] = [:]
    private var nextScheduledEventID: Snowflake = 0x0E7E_0000_0000_0001
    /// A stand-in for the hash Discord computes from an uploaded cover. The mock keeps the
    /// data URI's tail so two different covers stay distinguishable.
    private static func coverHash(_ dataURI: String) -> String {
        let tail = dataURI.split(separator: ",").last.map(String.init) ?? dataURI
        return "cover" + String(tail.suffix(8))
    }
    private func events(guild: Snowflake) -> [ScheduledEvent] {
        if let override = scheduledEventOverrides[guild] { return override }
        let voice = world.channels[guild]?.filter { $0.kind == .voice }
        return [
            ScheduledEvent(id: guild &+ 0x0B01, name: "Friday game night", description: "Bring a controller.",
                           start: now.addingTimeInterval(86_400), end: now.addingTimeInterval(93_600),
                           status: .scheduled, entityType: .voice, channelID: voice?.first?.id,
                           interestedCount: 12),
            ScheduledEvent(id: guild &+ 0x0B02, name: "Community meetup", description: "Anyone can come.",
                           start: now.addingTimeInterval(-3_600), status: .active, entityType: .external,
                           location: "The Old Library", interestedCount: 34),
            ScheduledEvent(id: guild &+ 0x0B03, name: "Release retrospective", description: "What shipped.",
                           start: now.addingTimeInterval(-604_800), end: now.addingTimeInterval(-601_200),
                           status: .completed, entityType: .stage, channelID: voice?.last?.id,
                           interestedCount: 7),
        ]
    }
    public func createScheduledEvent(guild: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent {
        try await delay()
        guard guild != 0, world.channels[guild] != nil, let name = draft.name, !name.isEmpty,
              let start = draft.start, let entityType = draft.entityType else {
            throw DiscordServiceError.unknownChannel
        }
        if let failure = draft.validationFailure { throw DiscordServiceError.sendFailed(failure.message) }
        nextScheduledEventID += 1
        let event = ScheduledEvent(id: nextScheduledEventID, name: name, description: draft.description,
                                   start: start, end: draft.end, status: .scheduled, entityType: entityType,
                                   channelID: draft.channelID, location: draft.location,
                                   imageHash: draft.image.map(Self.coverHash), guildID: guild,
                                   recurrenceRule: draft.recurrenceRule)
        var list = events(guild: guild)
        list.append(event)
        scheduledEventOverrides[guild] = list
        return event
    }
    public func modifyScheduledEvent(guild: Snowflake, event: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent {
        try await delay()
        guard guild != 0, event != 0, !draft.isEmpty, world.channels[guild] != nil else {
            throw DiscordServiceError.unknownChannel
        }
        if let failure = draft.validationFailure { throw DiscordServiceError.sendFailed(failure.message) }
        var list = events(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == event }) else { throw DiscordServiceError.unknownChannel }
        if let name = draft.name { list[index].name = name }
        if let description = draft.description { list[index].description = description }
        if let start = draft.start { list[index].start = start; list[index].rawStart = nil }
        if let end = draft.end { list[index].end = end }
        if let status = draft.status { list[index].status = status }
        if let entityType = draft.entityType { list[index].entityType = entityType }
        if let channel = draft.channelID { list[index].channelID = channel }
        if let location = draft.location { list[index].location = location }
        if let image = draft.image { list[index].imageHash = Self.coverHash(image) }
        if draft.clearImage { list[index].imageHash = nil }
        if let rule = draft.recurrenceRule { list[index].recurrenceRule = rule }
        scheduledEventOverrides[guild] = list
        return list[index]
    }
    public func deleteScheduledEvent(guild: Snowflake, event: Snowflake) async throws {
        try await delay()
        guard guild != 0, event != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        var list = events(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == event }) else { throw DiscordServiceError.unknownChannel }
        list.remove(at: index)
        scheduledEventOverrides[guild] = list
    }
    public func scheduledEventInterested(guild: Snowflake, event: Snowflake) async throws -> [User] {
        try await delay()
        guard guild != 0, event != 0, world.channels[guild] != nil,
              events(guild: guild).contains(where: { $0.id == event }) else {
            throw DiscordServiceError.unknownChannel
        }
        return Array(world.users.prefix(3))
    }
    public func scheduledEventExceptions(guild: Snowflake, event: Snowflake) async throws -> [ScheduledEventException] {
        try await delay()
        guard guild != 0, event != 0, world.channels[guild] != nil,
              let found = events(guild: guild).first(where: { $0.id == event }) else {
            throw DiscordServiceError.unknownChannel
        }
        return found.exceptions
    }
    public func createScheduledEventException(guild: Snowflake, event: Snowflake, start: Date?, end: Date?, isCanceled: Bool) async throws -> ScheduledEventException {
        try await delay()
        guard guild != 0, event != 0, world.channels[guild] != nil else {
            throw DiscordServiceError.unknownChannel
        }
        // A cancelled occurrence names no time, and a moved one must name a start.
        if isCanceled ? (start != nil || end != nil) : start == nil {
            throw DiscordServiceError.unknownChannel
        }
        var list = events(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == event }) else {
            throw DiscordServiceError.unknownChannel
        }
        guard list[index].recurrenceRule != nil else {
            // Only a recurring event has occurrences to cancel or move.
            throw DiscordServiceError.unknownChannel
        }
        let exception = ScheduledEventException(eventID: event, start: start, end: end,
                                                isCanceled: isCanceled)
        list[index].exceptions.append(exception)
        scheduledEventOverrides[guild] = list
        return exception
    }
    public func modifyScheduledEventException(guild: Snowflake, event: Snowflake, exception: Snowflake, start: Date?, end: Date?, isCanceled: Bool) async throws -> ScheduledEventException {
        try await delay()
        guard guild != 0, event != 0, exception != 0, world.channels[guild] != nil else {
            throw DiscordServiceError.unknownChannel
        }
        if isCanceled ? (start != nil || end != nil) : start == nil {
            throw DiscordServiceError.unknownChannel
        }
        var list = events(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == event }) else {
            throw DiscordServiceError.unknownChannel
        }
        // An exception is identified by the occurrence it replaces, so the mock matches on
        // the event and the position rather than inventing a second identifier.
        guard let position = list[index].exceptions.firstIndex(where: { $0.eventID == exception }) else {
            throw DiscordServiceError.unknownChannel
        }
        let updated = ScheduledEventException(eventID: event, start: start, end: end,
                                              isCanceled: isCanceled)
        list[index].exceptions[position] = updated
        scheduledEventOverrides[guild] = list
        return updated
    }
    public func deleteScheduledEventException(guild: Snowflake, event: Snowflake, exception: Snowflake) async throws {
        try await delay()
        guard guild != 0, event != 0, exception != 0, world.channels[guild] != nil else {
            throw DiscordServiceError.unknownChannel
        }
        var list = events(guild: guild)
        guard let index = list.firstIndex(where: { $0.id == event }) else {
            throw DiscordServiceError.unknownChannel
        }
        guard let position = list[index].exceptions.firstIndex(where: { $0.eventID == exception }) else {
            throw DiscordServiceError.unknownChannel
        }
        list[index].exceptions.remove(at: position)
        scheduledEventOverrides[guild] = list
    }

    /// The first guild has a welcome screen; every other guild has none, so the empty state
    /// is reachable.
    public func welcomeScreen(guild: Snowflake) async throws -> WelcomeScreen {
        try await delay()
        guard world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return welcomeScreenValue(guild: guild)
    }

    /// A save layered over the seeded screen, so a modification stays observable through
    /// `welcomeScreen`. A disabled screen is stored empty because the model derives
    /// `isEnabled` from the content.
    private var welcomeScreenOverrides: [Snowflake: WelcomeScreen] = [:]
    private func welcomeScreenValue(guild: Snowflake) -> WelcomeScreen {
        if let override = welcomeScreenOverrides[guild] { return override }
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else {
            return WelcomeScreen(guildID: guild)
        }
        let text = (world.channels[guild] ?? []).filter(\.kind.isMessageable).sorted { $0.position < $1.position }
        var channels: [WelcomeChannel] = []
        if let first = text.first {
            channels.append(WelcomeChannel(channelID: first.id, description: "Read the rules", emojiName: "wave"))
        }
        if let second = text.dropFirst().first {
            channels.append(WelcomeChannel(channelID: second.id, description: "Say hello"))
        }
        return WelcomeScreen(
            guildID: guild,
            description: "Welcome to PaneCord. Read the rules, then introduce yourself.",
            channels: channels)
    }
    public func modifyWelcomeScreen(guild: Snowflake, description: String?, channels: [WelcomeChannel], enabled: Bool) async throws -> WelcomeScreen {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        let screen = WelcomeScreen(guildID: guild, description: description, channels: channels)
        guard screen.validationFailure == nil else { throw DiscordServiceError.unknownChannel }
        let stored = enabled ? screen : WelcomeScreen(guildID: guild)
        welcomeScreenOverrides[guild] = stored
        return stored
    }

    /// Discovery categories are a fixed list, so the sheet's left column is stable across
    /// launches. Category ids are small integers, as Discord sends them.
    private static let mockDiscoveryCategories: [(id: Snowflake, name: String, primary: Bool)] = [
        (1, "Gaming", true), (2, "Music", false), (3, "Science & Tech", false),
        (4, "Education", false), (5, "Hobbies", false),
    ]
    /// The page size the core accepts, and the size the mock uses when a caller omits one.
    private static let mockDiscoveryPageSize = 24
    /// How many guilds each category lists, so a full first page leaves a short second one.
    private static let mockDiscoveryGuildCount = 30
    private static let mockDiscoveryNames = [
        "Pixel Forge", "Night Owls", "Rust Belt", "Synth Garden", "Paper Planes",
        "Deep Field", "Copper Kettle", "Slow Sunday", "Tide Pool", "Lantern Room",
    ]

    /// The first guild is listed under Gaming; every other guild is not listed, so the
    /// sheet's unlisted state is reachable.
    public func guildDiscovery(guild: Snowflake) async throws -> GuildDiscovery? {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return discoveryValue(guild: guild)
    }

    /// Only the first guild satisfies the listing requirements, so the ineligible state is
    /// reachable too.
    public func guildDiscoveryValid(guild: Snowflake) async throws -> Bool {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return guild == world.nodes.flatMap(\.allGuilds).first?.id
    }

    /// Only the first guild has a preview, so the not-previewable state is reachable. The
    /// counts and the emoji list are fixed so a test can assert on them.
    public func guildPreview(guild: Snowflake) async throws -> GuildPreview? {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else { return nil }
        let name = world.nodes.flatMap(\.allGuilds).first?.name ?? "Guild"
        return GuildPreview(
            id: guild,
            name: name,
            iconHash: "mock-icon",
            discoverySplashHash: "mock-splash",
            description: "A mock guild used by the offline test suite.",
            features: ["COMMUNITY", "DISCOVERABLE", "NEWS", "SOME_INTERNAL_FLAG"],
            emojis: [
                GuildPreviewEmoji(id: 1, name: "wave", isAnimated: true, isAvailable: true),
                GuildPreviewEmoji(name: "smile", isAvailable: true),
            ],
            stickers: [
                GuildPreviewSticker(id: 2, name: "hello", description: "A wave",
                                    tags: "wave", formatType: 1, isAvailable: true),
            ],
            memberCount: 1_284,
            presenceCount: 96)
    }

    /// Deterministic per-guild templates. Only the first guild has any, so the sheet's empty
    /// state is reachable.
    private static let mockTemplateSpecs: [(code: String, name: String, description: String, uses: UInt64)] = [
        ("community", "Community Hub", "Announcements, rules and a general chat.", 1_284),
        ("project", "Project Team", "A private space for a small team.", 96),
        ("study", "Study Group", "Weekly sessions and a shared reading list.", 7),
    ]

    /// A guild the mock knows about: one of the seeded guilds or one created from a template.
    private func guildExists(_ guild: Snowflake) -> Bool {
        world.channels[guild] != nil || createdGuilds.contains { $0.id == guild }
    }

    private func templates(guild: Snowflake) -> [GuildTemplate] {
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else { return [] }
        return Self.mockTemplateSpecs.enumerated().map { index, spec in
            let created = now.addingTimeInterval(-Double(index + 1) * 86_400)
            return GuildTemplate(
                code: spec.code, name: spec.name, description: spec.description,
                usageCount: Int(clamping: spec.uses), creatorID: world.me.id,
                createdAt: created, rawCreatedAt: ISO8601DateFormatter().string(from: created),
                sourceGuildID: guild, isDirty: false)
        }
    }

    public func guildTemplates(guild: Snowflake) async throws -> [GuildTemplate] {
        try await delay()
        guard guild != 0, guildExists(guild) else { throw DiscordServiceError.unknownChannel }
        return templates(guild: guild)
    }

    public func guildTemplate(code: String) async throws -> GuildTemplate {
        try await delay()
        guard !code.isEmpty,
              let template = world.nodes.flatMap(\.allGuilds)
                  .flatMap({ templates(guild: $0.id) })
                  .first(where: { $0.code == code }) else {
            throw DiscordServiceError.unknownChannel
        }
        return template
    }

    /// A code the mock does not seed is rejected, so a failed create leaves the rail alone.
    public func createGuildFromTemplate(code: String, name: String, icon: String?) async throws -> Snowflake {
        try await delay()
        guard !code.isEmpty, !name.isEmpty,
              world.nodes.flatMap(\.allGuilds).contains(where: { guild in
                  templates(guild: guild.id).contains { $0.code == code }
              }) else {
            throw DiscordServiceError.unknownChannel
        }
        let id = 0x7E30_0000_0000_0000 &+ Snowflake(createdGuilds.count + 1)
        createdGuilds.append(Guild(id: id, name: name, iconHue: 0,
                                   iconURL: icon.flatMap(URL.init(string:))))
        return id
    }

    /// A blank server needs no template, so only the name is checked. The guild is appended
    /// to the rail the same way a template create does.
    public func createGuild(name: String, icon: String?) async throws -> Snowflake {
        try await delay()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...100).contains(trimmed.count) else { throw DiscordServiceError.unknownChannel }
        let id = 0x7E30_0000_0000_0000 &+ Snowflake(createdGuilds.count + 1)
        createdGuilds.append(Guild(id: id, name: trimmed, iconHue: 0,
                                   iconURL: icon.flatMap(URL.init(string:))))
        return id
    }

    public func guildSettings(guild: Snowflake) async -> GuildSettings? {
        guard let base = seededGuildSettings(guild) else { return nil }
        return guildSettingsOverrides[guild] ?? base
    }

    public func modifyGuild(guild: Snowflake, patch: GuildSettingsPatch) async throws -> GuildSettings {
        try await delay()
        guard guild != 0, let base = await guildSettings(guild: guild) else {
            throw DiscordServiceError.unknownChannel
        }
        guard !patch.isEmpty else { throw DiscordServiceError.sendFailed("empty guild patch") }
        var updated = base
        if let name = patch.name { updated.name = name }
        if patch.clearIcon { updated.iconURL = nil }
        else if let icon = patch.icon { updated.iconURL = URL(string: icon) }
        if patch.clearBanner { updated.bannerURL = nil }
        else if let banner = patch.banner { updated.bannerURL = URL(string: banner) }
        if patch.clearSplash { updated.splashURL = nil }
        else if let splash = patch.splash { updated.splashURL = URL(string: splash) }
        if patch.clearDescription { updated.description = nil }
        else if let description = patch.description { updated.description = description }
        if let value = patch.verificationLevel { updated.verificationLevel = value }
        if let value = patch.defaultMessageNotifications { updated.defaultMessageNotifications = value }
        if let value = patch.explicitContentFilter { updated.explicitContentFilter = value }
        if patch.clearAFKChannel { updated.afkChannelID = nil }
        else if let channel = patch.afkChannelID { updated.afkChannelID = channel }
        if let value = patch.afkTimeout { updated.afkTimeout = value }
        if patch.clearSystemChannel { updated.systemChannelID = nil }
        else if let channel = patch.systemChannelID { updated.systemChannelID = channel }
        if let value = patch.systemChannelFlags { updated.systemChannelFlags = value }
        if let value = patch.mfaLevel { updated.mfaLevel = value }
        if let value = patch.preferredLocale { updated.preferredLocale = value }
        guildSettingsOverrides[guild] = updated
        return updated
    }

    public func guildVanityURL(guild: Snowflake) async throws -> GuildVanityURL {
        guard let base = seededVanityURL(guild) else { throw DiscordServiceError.unknownChannel }
        return vanityOverrides[guild] ?? base
    }

    public func modifyGuildVanityURL(guild: Snowflake, code: String) async throws -> GuildVanityURL {
        try await delay()
        guard guild != 0, let base = try? await guildVanityURL(guild: guild) else {
            throw DiscordServiceError.unknownChannel
        }
        if let error = GuildVanityValidation.codeError(code) {
            throw DiscordServiceError.sendFailed(error)
        }
        let updated = GuildVanityURL(code: code, uses: base.uses)
        vanityOverrides[guild] = updated
        return updated
    }

    /// The vanity state before any write. The first guild in the rail has claimed a code so
    /// the claimed controls are reachable; every other guild reports none.
    private func seededVanityURL(_ guild: Snowflake) -> GuildVanityURL? {
        guard guild != 0, world.nodes.flatMap(\.allGuilds).contains(where: { $0.id == guild }) else {
            return nil
        }
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else { return GuildVanityURL() }
        return GuildVanityURL(code: "panecord", uses: 42)
    }

    /// The settings the mock reports before any write, so the sheet has something to show.
    /// The first guild in the rail is a community server with every field set; the rest are
    /// bare, so the empty-ish state is reachable.
    private func seededGuildSettings(_ guild: Snowflake) -> GuildSettings? {
        guard guild != 0, let node = world.nodes.flatMap(\.allGuilds).first(where: { $0.id == guild }) else {
            return nil
        }
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else {
            return GuildSettings(id: guild, name: node.name, verificationLevel: 0,
                                 defaultMessageNotifications: 0, explicitContentFilter: 0,
                                 afkTimeout: 300, systemChannelFlags: 0, mfaLevel: 0,
                                 preferredLocale: "en-US")
        }
        return GuildSettings(
            id: guild, name: node.name, ownerID: world.me.id,
            iconURL: URL(string: "https://cdn.discordapp.com/icons/\(guild)/hash.webp"),
            bannerURL: URL(string: "https://cdn.discordapp.com/banners/\(guild)/hash.webp"),
            description: "A place to talk about the app.",
            verificationLevel: 2, defaultMessageNotifications: 1, explicitContentFilter: 2,
            afkChannelID: 3, afkTimeout: 300, systemChannelID: 2, systemChannelFlags: 1,
            mfaLevel: 0, preferredLocale: "en-GB", features: ["COMMUNITY", "NEWS"])
    }

    public func guildDiscoveryCategories(guild: Snowflake) async throws -> [DiscoveryCategory] {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return Self.mockDiscoveryCategories.map {
            DiscoveryCategory(id: $0.id, name: $0.name, isPrimary: $0.primary)
        }
    }

    /// A page of the category's guilds. The core accepts a limit of 1 to 24, so a limit
    /// outside that range is rejected here as well.
    public func discoveryGuilds(category: Snowflake, offset: Int?, limit: Int?) async throws -> [DiscoveryGuild] {
        try await delay()
        guard category != 0, Self.mockDiscoveryCategories.contains(where: { $0.id == category }) else {
            throw DiscordServiceError.unknownChannel
        }
        if let limit, !(1...Self.mockDiscoveryPageSize).contains(limit) {
            throw DiscordServiceError.unknownChannel
        }
        let start = max(0, offset ?? 0)
        guard start < Self.mockDiscoveryGuildCount else { return [] }
        let end = min(start + (limit ?? Self.mockDiscoveryPageSize), Self.mockDiscoveryGuildCount)
        return (start..<end).map { discoveryGuild(category: category, index: $0) }
    }

    private func discoveryValue(guild: Snowflake) -> GuildDiscovery {
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else {
            return GuildDiscovery(guildID: guild)
        }
        return GuildDiscovery(
            guildID: guild, primaryCategoryID: 1, keywords: ["panecord", "swift", "rust"],
            emojiDiscoverable: true, customBrowseEnabled: true,
            customBrowseDescription: "A native Discord client, built in the open.",
            customBrowsePrimaryColor: "#5865F2", customBrowseSecondaryColor: "#23272A",
            customBrowseEmoji: "emoji_hash", customBrowseEmojiID: 0x0E0E_0000_0000_0001,
            customBrowseEmojiName: "wave", customBrowseEmojiAnimated: false)
    }

    /// The id is derived from the category and the position, so paging is stable and every
    /// guild has its own id.
    private func discoveryGuild(category: Snowflake, index: Int) -> DiscoveryGuild {
        let name = Self.mockDiscoveryNames[index % Self.mockDiscoveryNames.count]
        return DiscoveryGuild(
            id: 0x0D15_C0DE_0000_0000 &+ category &* 0x1000 &+ Snowflake(index + 1),
            name: "\(name) \(index + 1)",
            description: "A community for \(name.lowercased()) fans.",
            memberCount: 1_200 + index * 137,
            presenceCount: 90 + index * 11,
            isVerified: index % 7 == 0,
            isPartnered: index % 11 == 0,
            primaryCategoryID: category)
    }

    /// The first guild has an onboarding configuration; every other guild has none, so the
    /// sheet's empty state is reachable.
    public func guildOnboarding(guild: Snowflake) async throws -> GuildOnboarding? {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        return onboardingValue(guild: guild)
    }

    /// A save layered over the seeded configuration, so a modification stays observable
    /// through `guildOnboarding`.
    private var onboardingOverrides: [Snowflake: GuildOnboarding] = [:]
    private func onboardingValue(guild: Snowflake) -> GuildOnboarding? {
        let picked = onboardingSubmissions[guild]?.answers.flatMap(\.optionIDs) ?? []
        if var override = onboardingOverrides[guild] {
            override.responses = picked
            return override
        }
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else { return nil }
        let text = (world.channels[guild] ?? []).filter(\.kind.isMessageable).sorted { $0.position < $1.position }
        let first = text.first?.id
        let second = text.dropFirst().first?.id
        return GuildOnboarding(
            guildID: guild,
            enabled: true,
            defaultChannelIDs: [first, second].compactMap { $0 },
            prompts: [
                OnboardingPrompt(
                    id: 0x0B0A_0000_0000_0001,
                    title: "What brings you here?",
                    singleSelect: true,
                    required: true,
                    inOnboarding: true,
                    options: [
                        OnboardingPromptOption(id: 0x0B0A_0000_0000_0011, title: "Chatting",
                                               description: "Join the conversation",
                                               channelIDs: [first].compactMap { $0 }),
                        OnboardingPromptOption(id: 0x0B0A_0000_0000_0012, title: "Building",
                                               description: "Follow the project",
                                               channelIDs: [second].compactMap { $0 }),
                    ]),
                OnboardingPrompt(
                    id: 0x0B0A_0000_0000_0002,
                    title: "How did you find us?",
                    singleSelect: false,
                    required: false,
                    inOnboarding: true,
                    options: [
                        OnboardingPromptOption(id: 0x0B0A_0000_0000_0021, title: "A friend",
                                               description: "Someone sent me an invite"),
                        OnboardingPromptOption(id: 0x0B0A_0000_0000_0022, title: "Search",
                                               description: "I found the server while browsing"),
                    ]),
            ],
            responses: picked,
            mode: 0)
    }

    /// A configuration the core would reject is refused here too, so a failed save leaves
    /// the stored one alone.
    public func modifyGuildOnboarding(guild: Snowflake, enabled: Bool, defaultChannelIDs: [Snowflake],
                                      prompts: [OnboardingPrompt], mode: UInt8) async throws -> GuildOnboarding {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        let configuration = GuildOnboarding(guildID: guild, enabled: enabled,
                                            defaultChannelIDs: defaultChannelIDs,
                                            prompts: prompts, mode: mode)
        guard configuration.validationFailure == nil else { throw DiscordServiceError.unknownChannel }
        onboardingOverrides[guild] = configuration
        return configuration
    }

    /// The answers the member last submitted, so a test can observe what reached the service.
    private(set) var onboardingSubmissions: [Snowflake: OnboardingAnswers] = [:]

    /// The core reads the form again and refuses an answer it does not offer, so the mock
    /// refuses the same ones rather than accepting anything.
    public func submitGuildOnboarding(guild: Snowflake, answers: OnboardingAnswers) async throws {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        guard let form = onboardingValue(guild: guild), form.enabled, !form.prompts.isEmpty else {
            throw DiscordServiceError.unknownChannel
        }
        guard answers.validationFailure(for: form) == nil else {
            throw DiscordServiceError.unknownChannel
        }
        onboardingSubmissions[guild] = answers
    }

    /// Integrations the mock has removed, so a delete stays observable through the list.
    private var deletedIntegrations: Set<Snowflake> = []

    /// The first guild has two integrations; every other guild has none, so the sheet's
    /// empty state is reachable. Discord does not let a client add one.
    public func guildIntegrations(guild: Snowflake) async throws -> [GuildIntegration] {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else { return [] }
        let account = IntegrationAccount(id: world.me.id, name: world.me.username)
        return [
            GuildIntegration(id: 0x1A7E_0000_0000_0001, name: "Twitch", kind: "twitch",
                             enabled: true, account: account, syncing: true, roleConnections: false),
            GuildIntegration(id: 0x1A7E_0000_0000_0002, name: "YouTube", kind: "youtube",
                             enabled: false, account: account, syncing: false, roleConnections: true),
        ].filter { !deletedIntegrations.contains($0.id) }
    }

    public func deleteGuildIntegration(guild: Snowflake, integration: Snowflake) async throws {
        try await delay()
        guard guild != 0, integration != 0, world.channels[guild] != nil else {
            throw DiscordServiceError.unknownChannel
        }
        guard try await guildIntegrations(guild: guild).contains(where: { $0.id == integration }) else {
            throw DiscordServiceError.unknownChannel
        }
        deletedIntegrations.insert(integration)
    }

    /// Join requests the mock has decided on, keyed by request id. The seeded page is
    /// immutable, so a decision is layered on when the list is read.
    private var joinRequestDecisions: [String: (JoinRequestStatus, Date)] = [:]
    /// Requests the mock has withdrawn, which drop out of every list.
    private var withdrawnJoinRequests: Set<String> = []

    /// The seeded page of join requests. The first guild has three waiting and one already
    /// approved; every other guild has none, so the empty state is reachable.
    private func seededJoinRequests(_ guild: Snowflake) -> [GuildJoinRequest] {
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else { return [] }
        let applicants = Array(world.users.sorted { $0.id < $1.id }.prefix(3))
        guard applicants.count == 3 else { return [] }
        let base = now.addingTimeInterval(-86_400)
        return [
            GuildJoinRequest(
                id: "req-1", guildID: guild, userID: applicants[0].id,
                createdAt: base, applicationStatus: JoinRequestStatus.submitted.rawValue,
                formResponses: [
                    JoinRequestFormResponse(fieldType: "TERMS", label: "Rules", values: ["I agree"]),
                    JoinRequestFormResponse(fieldType: "TEXT_INPUT", label: "Why do you want to join?",
                                            values: ["To talk about the app."]),
                ],
                user: applicants[0]),
            GuildJoinRequest(
                id: "req-2", guildID: guild, userID: applicants[1].id,
                createdAt: base.addingTimeInterval(3_600),
                applicationStatus: JoinRequestStatus.submitted.rawValue,
                formResponses: [
                    JoinRequestFormResponse(fieldType: "MULTIPLE_CHOICE", label: "Interests",
                                            values: ["Design", "Swift"]),
                ],
                user: applicants[1]),
            GuildJoinRequest(
                id: "req-3", guildID: guild, userID: applicants[2].id,
                createdAt: base.addingTimeInterval(7_200),
                applicationStatus: JoinRequestStatus.submitted.rawValue,
                formResponses: [], user: applicants[2]),
            GuildJoinRequest(
                id: "req-4", guildID: guild, userID: applicants[0].id,
                createdAt: base.addingTimeInterval(10_800),
                actionedAt: base.addingTimeInterval(14_400),
                actionedByUserID: world.me.id,
                applicationStatus: JoinRequestStatus.approved.rawValue,
                formResponses: [], user: applicants[0]),
        ]
    }

    /// The seeded page with every decision and withdrawal applied.
    private func joinRequests(_ guild: Snowflake) -> [GuildJoinRequest] {
        seededJoinRequests(guild)
            .filter { !withdrawnJoinRequests.contains($0.id) }
            .map { request in
                guard let decision = joinRequestDecisions[request.id] else { return request }
                var request = request
                request.applicationStatus = decision.0.rawValue
                request.actionedAt = decision.1
                request.actionedByUserID = world.me.id
                return request
            }
    }

    public func guildJoinRequests(guild: Snowflake, status: JoinRequestStatus, limit: UInt32?,
                                  after: String?) async throws -> [GuildJoinRequest] {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        let limit = limit ?? 100
        guard limit > 0, limit <= 100 else { throw DiscordServiceError.unknownChannel }
        var page = joinRequests(guild).filter { $0.status == status }
        if let after {
            guard let index = page.firstIndex(where: { $0.id == after }) else {
                throw DiscordServiceError.unknownChannel
            }
            page = Array(page[(index + 1)...])
        }
        return Array(page.prefix(Int(limit)))
    }

    public func guildJoinRequest(guild: Snowflake, request: String) async throws -> GuildJoinRequest {
        try await delay()
        guard guild != 0, !request.isEmpty else { throw DiscordServiceError.unknownChannel }
        guard let found = joinRequests(guild).first(where: { $0.id == request }) else {
            throw DiscordServiceError.unknownChannel
        }
        return found
    }

    public func actionGuildJoinRequest(guild: Snowflake, request: String,
                                       action: JoinRequestAction) async throws -> GuildJoinRequest {
        try await delay()
        guard guild != 0, !request.isEmpty else { throw DiscordServiceError.unknownChannel }
        guard let found = joinRequests(guild).first(where: { $0.id == request }) else {
            throw DiscordServiceError.unknownChannel
        }
        // Discord only moves a request that is still waiting.
        guard found.isPending else { throw DiscordServiceError.sendFailed("request already actioned") }
        let status: JoinRequestStatus = action == .approve ? .approved : .rejected
        joinRequestDecisions[request] = (status, now)
        return try await guildJoinRequest(guild: guild, request: request)
    }

    public func deleteGuildJoinRequest(guild: Snowflake, request: String) async throws {
        try await delay()
        guard guild != 0, !request.isEmpty else { throw DiscordServiceError.unknownChannel }
        guard joinRequests(guild).contains(where: { $0.id == request }) else {
            throw DiscordServiceError.unknownChannel
        }
        withdrawnJoinRequests.insert(request)
    }

    /// The first guild has a two-field form; every other guild has an empty one, so the
    /// sheet's "no form yet" state is reachable.
    public func membershipScreening(guild: Snowflake) async throws -> MembershipScreening {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        guard guild == world.nodes.flatMap(\.allGuilds).first?.id else {
            return MembershipScreening(guildID: guild)
        }
        return screeningOverrides[guild] ?? MembershipScreening(
            guildID: guild, version: 1,
            description: "Read the rules before joining.",
            fields: [ScreeningField(kind: .terms, label: "I have read the rules", required: true),
                     ScreeningField(kind: .textInput, label: "How did you find us?", required: false,
                                    placeholder: "Optional")])
    }

    public func modifyMembershipScreening(guild: Snowflake, description: String?,
                                          fields: [ScreeningField]) async throws -> MembershipScreening {
        let current = try await membershipScreening(guild: guild)
        let candidate = MembershipScreening(guildID: guild, version: current.version,
                                            description: description, fields: fields)
        guard candidate.validationFailure == nil else { throw DiscordServiceError.unknownChannel }
        screeningOverrides[guild] = MembershipScreening(guildID: guild, version: current.version + 1,
                                                        description: description, fields: fields)
        return screeningOverrides[guild]!
    }

    /// The mock accepts any submission the core would accept and records it, so a test can
    /// assert the prompt cleared without a real account.
    public func submitMembershipScreening(guild: Snowflake, submission: ScreeningSubmission) async throws {
        try await delay()
        guard guild != 0, world.channels[guild] != nil else { throw DiscordServiceError.unknownChannel }
        if let failure = submission.validationFailure {
            throw DiscordServiceError.sendFailed(failure.message)
        }
        let form = try await membershipScreening(guild: guild)
        guard submission.version == form.version else {
            throw DiscordServiceError.sendFailed("stale screening version")
        }
        guard submission.missingRequired(in: form).isEmpty else {
            throw DiscordServiceError.sendFailed("a required field is unanswered")
        }
        screeningSubmissions[guild] = submission
    }

    /// The mock reports a fixed count derived from the day window, so a sheet can show a
    /// number without a real member list. A prune removes nobody from the seeded world.
    public func pruneCount(guild: Snowflake, days: Int, roles: [Snowflake]) async throws -> Int {
        try await delay()
        guard guild != 0, world.channels[guild] != nil,
              (GuildPrune.minimumDays...GuildPrune.maximumDays).contains(days) else {
            throw DiscordServiceError.unknownChannel
        }
        return max(0, days - 1) + roles.count
    }

    public func beginPrune(guild: Snowflake, days: Int, computeCount: Bool,
                           roles: [Snowflake]) async throws -> Int? {
        let count = try await pruneCount(guild: guild, days: days, roles: roles)
        return computeCount ? count : nil
    }

    public func sendSticker(channel: Snowflake, sticker: Snowflake, nonce: String) async throws -> Message {
        try await delay()
        if failSends { throw DiscordServiceError.sendFailed("Mock send failure") }
        guard let guild = world.channels.first(where: { $0.value.contains { $0.id == channel } })?.key else {
            throw DiscordServiceError.unknownChannel
        }
        var all = try history(channel)
        guard let known = try await guildStickers(guild: guild).first(where: { $0.id == sticker }) else {
            throw DiscordServiceError.unknownChannel
        }
        sendSequence += 1
        let date = max(Date(), (all.last?.timestamp ?? now).addingTimeInterval(1))
        let message = Message(id: SnowflakeCodec.make(date: date, sequence: sendSequence), channelID: channel, author: world.me,
                              content: "", timestamp: date, nonce: nonce, stickers: [known])
        all.append(message)
        messageCache[channel] = all
        return message
    }

    private static let mockEmojiNames = ["blob", "wave", "party", "rust", "sparkle", "cat"]
    private static let mockStickerPacks: [StickerPack] = [
        StickerPack(id: 0x0E00_0000_0000_0201, name: "Friends", description: "Say hello",
                    stickers: ["Wave", "Hug", "Thumbs Up"].enumerated().map { index, name in
                        Sticker(id: 0x0E00_0000_0000_0301 &+ UInt64(index), name: name, format: .png,
                                url: MockMedia.url("sticker", name, ["hue": "0.42", "animated": "0"]),
                                description: "\(name) sticker", tags: name.lowercased())
                    }),
        StickerPack(id: 0x0E00_0000_0000_0202, name: "Animals", description: "Pets and wildlife",
                    stickers: ["Cat", "Dog"].enumerated().map { index, name in
                        Sticker(id: 0x0E00_0000_0000_0401 &+ UInt64(index), name: name, format: .gif,
                                url: MockMedia.url("sticker", name, ["hue": "0.18", "animated": "1"]),
                                description: "\(name) sticker", tags: name.lowercased())
                    }),
    ]
    private static let mockStickerNames = ["Wave", "Rustacean", "Ship It"]
    private static let mockWebhookNames = ["Build bot", "Release notes"]
    private static let mockDefaultSounds: [(name: String, emoji: String)] = [
        ("Bass Drop", "🎵"), ("Drum", "🥁"), ("Gasp", "😮"), ("Snore", "😴"),
    ]
    private static let mockGuildSounds: [(name: String, emoji: String)] = [
        ("Airhorn", "📢"), ("Bruh", "😐"), ("Crickets", "🦗"), ("Sad Trombone", "🎺"),
    ]

    // MARK: Private

    func delay() async throws {
        if latency > .zero { try await Task.sleep(for: latency) }
    }

    private func history(_ channel: Snowflake) throws -> [Message] {
        #if DEBUG
        if channel == MockStress.channelID {
            guard MockStress.enabled else { throw DiscordServiceError.unknownChannel }
            return MockStress.messages()
        }
        #endif
        if let cached = messageCache[channel] { return cached }
        guard world.messageableChannels.contains(channel) || world.messageableChannels.contains(channel ^ 0x8000000000000000) else { throw DiscordServiceError.unknownChannel }
        let generated = world.generateMessages(channel: channel, count: messagesPerChannel, now: now, seed: seed)
        messageCache[channel] = generated
        return generated
    }
}

// MARK: - World generation

extension MockDiscordClient {
    struct World: Sendable {
        let me: User
        let users: [User]
        let nodes: [GuildNode]
        let channels: [Snowflake: [Channel]]
        let members: [Snowflake: [Member]]
        /// Every role per guild, highest position first.
        let roles: [Snowflake: [Role]]
        let dms: [PrivateChannel]
        /// Recipients whose seeded relationship is an incoming message request.
        let requestUsers: Set<Snowflake>
        let messageableChannels: Set<Snowflake>
        /// Who talks in a channel (guild members or DM recipients + me).
        let participants: [Snowflake: [User]]

        init(seed: UInt64, now: Date) {
            var rng = SeededRandom(seed: seed)
            var nextID: Snowflake = 1_000_000_000_000
            func id() -> Snowflake { nextID += 1_000 + 7; return nextID }

            let me = User(
                id: id(), username: "jordan", displayName: "Jordan Lee", avatarHue: 0.62, status: .online,
                avatarURL: MockMedia.url("avatar", "jordan", ["hue": "0.62", "variant": "2", "bot": "0"])
            )
            let statuses: [PresenceStatus] = [.online, .online, .online, .idle, .dnd, .offline, .offline]
            var users = MockCorpus.people.enumerated().map { index, person in
                let (handle, name) = person
                let hue = Double(rng.int(0...359)) / 360
                let isBot = handle == "glassbot"
                let avatarURL = MockMedia.url("avatar", handle, [
                    "hue": String(format: "%.3f", hue),
                    "variant": "\(index % 5)",
                    "bot": isBot ? "1" : "0",
                ])
                return User(id: id(), username: handle, displayName: name, avatarHue: hue,
                            status: isBot ? .online : rng.pick(statuses), isBot: isBot, avatarURL: avatarURL)
            }
            // One member carries a full Rich Presence payload and one a bare activity, so the
            // profile card and the member row both have something to show.
            users[0].activities = ["Playing PaneCord"]
            users[0].richActivities = [RichActivity(
                kind: 0, name: "PaneCord", state: "In the Lounge", details: "Rendering the timeline",
                largeImage: MockMedia.url("image", "activity-panecord", ["w": "512", "h": "512", "hue": "0.58", "style": "abstract"]),
                largeText: "PaneCord", start: now.addingTimeInterval(-5_040), partyCurrent: 2, partyMax: 5,
                buttons: [RichActivityButton(label: "Join server", url: URL(string: "https://discord.gg/panecord")!)])]
            users[1].activities = ["Playing Rust"]
            users[1].richActivities = [RichActivity(kind: 0, name: "Rust")]
            self.me = me
            self.users = users

            let specs: [(name: String, slug: String, symbol: String?, hue: Double, unread: Bool, mentions: Int)] = [
                ("PaneCord", "panecord", "square.stack.3d.up.fill", 0.85, true, 3),
                ("Rustaceans", "rustaceans", "gearshape.2.fill", 0.05, true, 0),
                ("WebGPU Lab", "webgpu", "cube.transparent.fill", 0.56, false, 1),
                ("Swift Lounge", "swift", "swift", 0.04, false, 0),
                ("Design Club", "design", "paintpalette.fill", 0.78, true, 0),
                ("Synthwave Café", "synthwave", nil, 0.88, false, 0),
                ("Photography Club", "photo", "camera.aperture", 0.44, true, 0),
                ("Game Night", "gaming", "gamecontroller.fill", 0.66, true, 12),
            ]
            let guilds = specs.map { spec in
                var params = ["hue": String(format: "%.3f", spec.hue)]
                if let symbol = spec.symbol { params["symbol"] = symbol }
                return Guild(
                    id: id(), name: spec.name, iconHue: spec.hue, iconSymbol: spec.symbol,
                    hasUnread: spec.unread, mentionCount: spec.mentions,
                    iconURL: MockMedia.url("guild", spec.slug, params)
                )
            }
            nodes = [
                .guild(guilds[0]),
                .folder(GuildFolder(id: id(), name: "Work", hue: 0.58, guilds: [guilds[1], guilds[2]])),
            ] + guilds[3...].map { GuildNode.guild($0) }

            var channels: [Snowflake: [Channel]] = [:]
            var members: [Snowflake: [Member]] = [:]
            var rolesByGuild: [Snowflake: [Role]] = [:]
            var participants: [Snowflake: [User]] = [:]
            var messageable = Set<Snowflake>()
            let layout: [(String, [(String, ChannelKind)])] = [
                ("", [("welcome", .text)]),
                ("Information", [("announcements", .announcement), ("rules", .text)]),
                ("Text Channels", [("general", .text), ("random", .text), ("help", .forum), ("showcase", .text), ("off-topic", .text)]),
                ("Development", [("dev-chat", .text), ("code-review", .text), ("releases", .announcement)]),
                ("Voice", [("Lounge", .voice), ("Pairing Room", .voice)]),
                ("Stage", [("Town Hall", .stage)]),
            ]
            for guild in guilds {
                var list: [Channel] = []
                var position = 0
                for (categoryName, entries) in layout {
                    var parent: Snowflake?
                    if !categoryName.isEmpty {
                        let category = Channel(id: id(), guildID: guild.id, name: categoryName, kind: .category, position: position)
                        list.append(category); parent = category.id; position += 1
                    }
                    for (name, kind) in entries {
                        let unread = guild.hasUnread && kind.isMessageable && rng.chance(0.35)
                        let mentions = unread && guild.mentionCount > 0 && name == "general" ? guild.mentionCount : 0
                        // One voice channel is already in use, so the sidebar has a running
                        // clock to draw; the other is empty and has no call to time.
                        let started = kind == .voice && name == "Lounge" ? now.addingTimeInterval(-754) : nil
                        let channel = Channel(id: id(), guildID: guild.id, name: name, kind: kind, parentID: parent, position: position,
                                              topic: MockCorpus.topics[name], hasUnread: unread || mentions > 0, mentionCount: mentions,
                                              slowmode: MockCorpus.slowmode[name] ?? 0, voiceStartTime: started)
                        list.append(channel); position += 1
                        if kind.isMessageable { messageable.insert(channel.id) }
                    }
                }
                channels[guild.id] = list

                let roles = [
                    Role(id: id(), name: "Admin", color: 0xF2_3F43, position: 5, isHoisted: true),
                    Role(id: id(), name: "Moderator", color: 0x23_A55A, position: 4, isHoisted: true),
                    Role(id: id(), name: "Core Team", color: 0x58_65F2, position: 3, isHoisted: true),
                    Role(id: id(), name: "Contributor", color: 0xEB_459E, position: 2, isHoisted: false),
                    Role(id: id(), name: "Bots", color: 0xF0_B232, position: 1, isHoisted: true, isManaged: true),
                    // @everyone shares the guild ID and always sits at the bottom.
                    Role(id: guild.id, name: "@everyone", color: nil, position: 0, isHoisted: false),
                ]
                var guildMembers = [Member(user: me, roles: [roles[2], roles[3]])]
                for (index, user) in users.enumerated() {
                    var assigned: [Role] = []
                    if user.isBot { assigned = [roles[4]] }
                    else if index % 13 == 0 { assigned = [roles[0]] }
                    else if index % 7 == 1 { assigned = [roles[1]] }
                    else if index % 5 == 2 { assigned = [roles[2], roles[3]] }
                    else if rng.chance(0.3) { assigned = [roles[3]] }
                    guildMembers.append(Member(user: user, roles: assigned))
                }
                members[guild.id] = guildMembers
                rolesByGuild[guild.id] = roles
                let humans = users.filter { !$0.isBot }
                var talkers = [me] + (0..<12).map { _ in rng.pick(humans) }
                talkers = talkers.reduce(into: [User]()) { if !$0.contains($1) { $0.append($1) } }
                for channel in list where channel.kind.isMessageable {
                    participants[channel.id] = channel.name == "releases" ? [users.last!] + talkers.prefix(2) : talkers
                }
            }

            var dms: [PrivateChannel] = []
            for (index, userIndex) in [0, 3, 6, 11, 17].enumerated() {
                let dm = PrivateChannel(id: id(), recipients: [users[userIndex]], hasUnread: index < 2,
                                        mentionCount: index == 0 ? 2 : 0, isMessageRequest: userIndex == 17)
                dms.append(dm); messageable.insert(dm.id); participants[dm.id] = [me, users[userIndex]]
            }
            // The last seeded DM is an incoming request, so the split between accepted
            // conversations and message requests is observable.
            let requestUsers: Set<Snowflake> = [users[17].id]
            let group = PrivateChannel(id: id(), recipients: [users[1], users[4], users[9]], name: "Weekend Ride 🚵")
            dms.append(group); messageable.insert(group.id); participants[group.id] = [me] + group.recipients

            self.channels = channels
            self.members = members
            self.roles = rolesByGuild
            self.dms = dms
            self.requestUsers = requestUsers
            self.messageableChannels = messageable
            self.participants = participants
        }

        func generateMessages(channel: Snowflake, count: Int, now: Date, seed: UInt64) -> [Message] {
            var rng = SeededRandom(seed: seed ^ (channel &* 0x2545_F491_4F6C_DD1D))
            let people = participants[channel] ?? users
            // Walk backwards from `now` to get timestamps that span several days.
            var times: [Date] = []
            var cursor = now.addingTimeInterval(-Double(rng.int(60...900)))
            for _ in 0..<count {
                times.append(cursor)
                let gap: Double = rng.chance(0.04) ? Double(rng.int(3_600...30_000)) : rng.chance(0.25) ? Double(rng.int(400...2_400)) : Double(rng.int(8...240))
                cursor = cursor.addingTimeInterval(-gap)
            }
            times.reverse()

            var result: [Message] = []
            result.reserveCapacity(count)
            var author = rng.pick(people)
            for (index, time) in times.enumerated() {
                if !rng.chance(0.45) { author = rng.pick(people) }
                let messageID = SnowflakeCodec.make(date: time, sequence: UInt64(index))
                var content: String
                var reply: ReplyPreview?
                var attachments: [Attachment] = []
                var mentions: [User] = []
                var mentionsMe = false
                let roll = Double.random(in: 0..<1, using: &rng)
                switch roll {
                case ..<0.50: content = rng.pick(MockCorpus.short)
                case ..<0.62: content = rng.pick(MockCorpus.long)
                case ..<0.69:
                    let (lang, code) = rng.pick(MockCorpus.code)
                    content = "here's the snippet:\n```\(lang)\n\(code)\n```"
                case ..<0.74: content = rng.pick(MockCorpus.links)
                case ..<0.82:
                    let target = rng.chance(0.4) ? me : rng.pick(people.filter { $0 != author } + [me])
                    content = rng.pick(MockCorpus.mentionLines).replacingOccurrences(of: "%@", with: "<@\(target.id)>")
                    mentions = [target]; mentionsMe = target == me && author != me
                case ..<0.88:
                    content = rng.chance(0.5) ? "" : rng.pick(["check this out", "new wallpaper candidate", "what do you think?"])
                    let (w, h, hue) = (rng.pick([1600, 1200, 900, 2048]), rng.pick([900, 1200, 1350, 1024]), Double(rng.int(0...359)) / 360)
                    let image = MockMedia.url("image", "\(messageID)", ["w": "\(w)", "h": "\(h)", "hue": "\(hue)", "style": rng.pick(["landscape", "abstract", "grid"])])
                    attachments = [Attachment(id: messageID &+ 1, filename: rng.pick(MockCorpus.images), width: w, height: h, placeholderHue: hue,
                                              url: image, proxyURL: image, contentType: "image/jpeg", size: 1_200_000)]
                default:
                    content = rng.pick(MockCorpus.replies)
                    if let target = result.suffix(12).randomElement(using: &rng) {
                        var plain = target.content
                        for user in target.mentions { plain = plain.replacingOccurrences(of: "<@\(user.id)>", with: "@\(user.displayName)") }
                        let excerpt = plain.isEmpty ? "Click to see attachment" : String(plain.prefix(90))
                        reply = ReplyPreview(messageID: target.id, author: target.author, excerpt: excerpt)
                        mentionsMe = target.author == me && author != me
                    }
                }
                var reactions: [Reaction] = []
                if rng.chance(0.16) {
                    var used = Set<String>()
                    for _ in 0..<rng.int(1...3) {
                        let e = rng.pick(MockCorpus.emoji)
                        if used.insert(e).inserted { reactions.append(Reaction(emoji: e, count: rng.int(1...14), me: rng.chance(0.3))) }
                    }
                }
                let edited = rng.chance(0.04) ? time.addingTimeInterval(120) : nil
                var message = Message(id: messageID, channelID: channel, author: author, content: content, timestamp: time, editedAt: edited,
                                      reply: reply, reactions: reactions, attachments: attachments, mentions: mentions, mentionsMe: mentionsMe)
                if result.isEmpty {
                    let sample = #"{"question":{"text":"What should we discuss?"},"answers":[{"answer_id":1,"poll_media":{"text":"Design"}},{"answer_id":2,"poll_media":{"text":"Development"}}],"expiry":null,"allow_multiselect":false,"layout_type":1}"#
                    message.poll = CoreDiscordClient.poll(sample)
                }
                result.append(message)
            }
            return result + showcase(channel: channel, after: result, now: now)
        }
    }
}

// MARK: - Message search (mock)

extension MockDiscordClient {
    /// Searches generated history. Matches every term in the content (mentions as `@name`),
    /// `from:` by username/display-name prefix, `in:` by channel name (guild scope only),
    /// `has:` by attachments/links (no embeds in mock data, so `embed` means "has a link"),
    /// `before:`/`after:` by local calendar day like Discord, `pinned:` by the pin state and
    /// `mention:` by user id or name. `sort:` orders by timestamp (message id) or by how often the
    /// terms appear; the direction defaults to newest first. The remaining filters are ignored.
    /// 25 per page.
    public func searchMessages(_ query: SearchQuery, scope: SearchScope) async throws -> SearchResultsPage {
        try await delay()
        guard !query.isEmpty else { return SearchResultsPage(totalResults: 0, messages: []) }
        let channelIDs: [Snowflake]
        switch scope {
        case .channel(let id):
            guard world.messageableChannels.contains(id) else { throw DiscordServiceError.unknownChannel }
            channelIDs = [id]
        case .guild(let id):
            let names = query.channels.map { $0.lowercased() }
            channelIDs = (world.channels[id] ?? []).filter { channel in
                channel.kind.isMessageable && (names.isEmpty || names.contains { channel.name.lowercased() == $0 || channel.name.lowercased().hasPrefix($0) })
            }.map(\.id)
        }
        let calendar = Calendar.current
        let bounds = try query.dateBounds(in: calendar)
        let terms = query.terms
        let from = query.from.map { $0.lowercased() }
        let has = query.has
        let pinned = query.pinned
        let mention = query.mention
        var matches: [Message] = []
        for channel in channelIDs {
            for message in try history(channel) {
                if let until = bounds.until, message.timestamp >= until { continue }
                if let from = bounds.from, message.timestamp < from { continue }
                if let pinned, message.pinned != pinned { continue }
                if let mention, !Self.mentions(message, name: mention) { continue }
                if !from.isEmpty, !from.contains(where: { message.author.username.lowercased().hasPrefix($0) || message.author.displayName.lowercased().hasPrefix($0) }) { continue }
                let hasLink = message.content.contains("http://") || message.content.contains("https://")
                let hasOK = has.allSatisfy { kind in
                    switch kind {
                    case .link, .embed: hasLink
                    case .image: message.attachments.contains { $0.isImage }
                    case .file: !message.attachments.isEmpty
                    }
                }
                guard hasOK else { continue }
                if !terms.isEmpty {
                    var plain = message.content
                    for user in message.mentions { plain = plain.replacingOccurrences(of: "<@\(user.id)>", with: "@\(user.displayName)") }
                    plain = plain.lowercased()
                    guard terms.allSatisfy({ plain.contains($0) }) else { continue }
                }
                matches.append(message)
            }
        }
        let ascending = query.sortOrder == .ascending
        if query.sortBy == .relevance, !terms.isEmpty {
            matches = matches
                .map { (message: $0, score: Self.relevance($0, terms: terms)) }
                .sorted { lhs, rhs in
                    if lhs.score != rhs.score { return ascending ? lhs.score < rhs.score : lhs.score > rhs.score }
                    return ascending ? lhs.message.id < rhs.message.id : lhs.message.id > rhs.message.id
                }
                .map(\.message)
        } else {
            matches.sort { ascending ? $0.id < $1.id : $0.id > $1.id }
        }
        let start = min(max(0, query.offset), matches.count)
        return SearchResultsPage(totalResults: matches.count, messages: Array(matches[start..<min(start + SearchQuery.pageSize, matches.count)]))
    }

    /// `mention:` matches a user id or a username/display-name prefix, like `from:`.
    private static func mentions(_ message: Message, name: String) -> Bool {
        if let id = UInt64(name) { return message.mentions.contains { $0.id == id } }
        let lowered = name.lowercased()
        return message.mentions.contains {
            $0.username.lowercased().hasPrefix(lowered) || $0.displayName.lowercased().hasPrefix(lowered)
        }
    }

    /// How often the search terms appear in the message's plain text.
    private static func relevance(_ message: Message, terms: [String]) -> Int {
        var plain = message.content
        for user in message.mentions { plain = plain.replacingOccurrences(of: "<@\(user.id)>", with: "@\(user.displayName)") }
        plain = plain.lowercased()
        return terms.reduce(0) { total, term in total + plain.components(separatedBy: term).count - 1 }
    }
}

extension MockDiscordClient: PollClientService {
    public func createPoll(channel: Snowflake, draft: PollDraft) async throws {
        guard !draft.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              draft.question.count <= 300, (2...10).contains(draft.answers.count),
              draft.answers.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 55 }),
              (1...768).contains(draft.duration) else { throw DiscordServiceError.sendFailed("Invalid poll") }
        let message = try await sendMessage(channel: channel, draft: MessageDraft(content: "", nonce: UUID().uuidString))
        guard var all = messageCache[channel], let index = all.firstIndex(where: { $0.id == message.id }) else { throw DiscordServiceError.unknownChannel }
        let answers = draft.answers.enumerated().map { Poll.Answer(answerID: UInt64($0.offset + 1), media: Poll.Media(text: $0.element, emoji: nil)) }
        let expiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(Double(draft.duration) * 3600))
        all[index].poll = Poll(question: Poll.Media(text: draft.question, emoji: nil), answers: answers, expiry: expiry, allowMultiselect: draft.multiselect, layoutType: 1, results: Poll.Results(isFinalized: false, answerCounts: []))
        messageCache[channel] = all
    }
    public func votePoll(channel: Snowflake, message: Snowflake, answers: [UInt64]) async throws {
        try await delay()
        var all = try history(channel)
        guard let index = all.firstIndex(where: { $0.id == message }), var poll = all[index].poll,
              poll.results?.isFinalized != true, (poll.allowMultiselect || answers.count <= 1),
              Set(answers).count == answers.count, answers.allSatisfy({ id in poll.answers.contains { $0.answerID == id } }) else { throw DiscordServiceError.sendFailed("Invalid poll vote") }
        var counts = poll.results?.answerCounts ?? []
        for answer in poll.answers {
            let old = counts.first(where: { $0.id == answer.answerID }) ?? Poll.Count(id: answer.answerID, count: 0, meVoted: false)
            let selected = answers.contains(answer.answerID)
            let count = old.meVoted == selected ? old.count : (selected ? old.count + 1 : old.count.saturatingSubtract(1))
            counts.removeAll { $0.id == answer.answerID }
            counts.append(Poll.Count(id: answer.answerID, count: count, meVoted: selected))
        }
        poll.results = Poll.Results(isFinalized: false, answerCounts: counts); all[index].poll = poll; messageCache[channel] = all
    }
    public func endPoll(channel: Snowflake, message: Snowflake) async throws {
        try await delay()
        var all = try history(channel)
        guard let index = all.firstIndex(where: { $0.id == message && $0.author.id == world.me.id }), var poll = all[index].poll, poll.results?.isFinalized != true else { throw DiscordServiceError.sendFailed("Cannot end poll") }
        poll.results = Poll.Results(isFinalized: true, answerCounts: poll.results?.answerCounts ?? [])
        all[index].poll = poll; messageCache[channel] = all
    }
}
private extension UInt64 {
    func saturatingSubtract(_ value: UInt64) -> UInt64 { self >= value ? self - value : 0 }
}
