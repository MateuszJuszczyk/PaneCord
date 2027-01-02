import AppKit
import Foundation
import Observation
import PaneCordCore

/// What the sidebar is showing: Home (DMs) or a guild.
public enum SidebarScope: Hashable, Sendable {
    case home
    case guild(Snowflake)
}

/// Root UI state. Owns selection and per-channel timelines; all data comes from `service`.
@MainActor @Observable
public final class AppModel {
    public let service: any DiscordClientService
    private let ownsSessionServices: Bool
    @ObservationIgnored private(set) var isRetired = false
    @ObservationIgnored let readStates = ReadStateStore()
    @ObservationIgnored private weak var activeForum: ForumModel?

    func attachForum(_ forum: ForumModel) {
        guard selectedChannelID == forum.parent.id, scope == .guild(forum.parent.guildID) else { return }
        activeForum = forum
    }

    func detachForum(_ forum: ForumModel) {
        if activeForum === forum { activeForum = nil }
        forum.cancel()
    }

    func receiveForumActivity(_ activity: ForumActivity) {
        guard scope == .guild(activity.guildID), selectedChannelID == activity.forumID else { return }
        activeForum?.receiveActivity(activity)
    }

    /// Reconfigures Spotify sharing for the current account and chosen status.
    private func spotifyPresenceTask() {
        guard let spotifyPresence else { return }
        let account = currentUser?.id
        let visible = currentUser?.status != .offline
        Task { [weak self] in
            guard let self, !self.isRetired, self.currentUser?.id == account else { return }
            await spotifyPresence.configure(account: account, visible: visible)
        }
    }
    /// (Re)starts the Rich Presence IPC server for the current account when its toggle
    /// is on. Called with the other account-change hooks so a session that was not
    /// connected yet when the account first appeared retries once it is.
    private func richPresenceIPCTask() {
        guard let richPresenceIPC else { return }
        let account = currentUser?.id
        Task { [weak self] in
            guard let self, !self.isRetired, self.currentUser?.id == account else { return }
            await richPresenceIPC.configure(account: account)
        }
    }
    /// Channels in the current scope that are unread and have a message to acknowledge.
    /// A channel with no known latest message cannot be acknowledged, so it is left out.
    public var scopeReadTargets: [(channel: Snowflake, message: Snowflake)] {
        switch scope {
        case .home:
            return privateChannels.compactMap { channel in
                guard channel.hasUnread, let latest = channel.latestMessageID else { return nil }
                return (channel.id, latest)
            }
        case .guild(let id):
            return (channelsByGuild[id] ?? []).compactMap { channel in
                guard channel.hasUnread, let latest = channel.latestMessageID else { return nil }
                return (channel.id, latest)
            }
        }
    }
    /// Without read states the badge is local, so the action is always offered. With them it
    /// needs something unread to send.
    public var canMarkScopeRead: Bool {
        scopeReadAction != .pending && (!service.supportsReadStates || !scopeReadTargets.isEmpty)
    }
    /// Feedback for the scope-wide action, separate from the single-channel one.
    public private(set) var scopeReadAction: ChannelReadAction = .idle
    @ObservationIgnored private var scopeReadRequest: UUID?
    public enum ChannelReadAction: Equatable { case idle, pending, accepted, failed }
    public private(set) var channelReadAction: ChannelReadAction = .idle
    public var canMarkSelectedChannelRead: Bool {
        guard selectedChannel?.kind.holdsPosts != true, service.supportsReadStates, channelReadAction != .pending,
              let id = selectedChannelID,
              let latest = selectedChannel?.latestMessageID ?? selectedPrivateChannel?.latestMessageID,
              let state = readStates.states[id], state.known,
              let acknowledged = state.acknowledgedID else { return false }
        return latest > acknowledged
    }

    /// The acknowledged marker for one channel, or nil when the read state is unknown.
    /// `readStates` is not observed, so callers re-render through the channel arrays that
    /// `applyReadStates()` mutates.
    public func lastReadID(for channel: Snowflake) -> Snowflake? {
        guard let state = readStates.states[channel], state.known else { return nil }
        return state.acknowledgedID
    }

    public func markSelectedChannelRead() async {
        guard canMarkSelectedChannelRead, let id = selectedChannelID,
              let latest = selectedChannel?.latestMessageID ?? selectedPrivateChannel?.latestMessageID else { return }
        let generation = selectionGeneration
        channelReadAction = .pending
        do {
            try await acknowledgeAndUpdateInbox(channel: id, message: latest)
            guard selectionGeneration == generation, selectedChannelID == id else { return }
            await refreshReadStates(ids: [id])
            guard selectionGeneration == generation, selectedChannelID == id else { return }
            channelReadAction = .accepted
        } catch {
            guard selectionGeneration == generation, selectedChannelID == id else { return }
            channelReadAction = .failed
        }
    }
    public internal(set) var loadError: String?
    /// The last deep link that named something this account cannot open, cleared by the next
    /// selection or by dismissing the banner.
    public private(set) var deepLinkError: String?
    /// Whether the join sheet is open. A deep link and the rail's own button both drive it.
    public var isJoinServerPresented = false
    /// Whether the create-server sheet is open.
    public var isCreateServerPresented = false
    /// The invite code the join sheet starts with, when a link supplied one.
    public private(set) var pendingInviteCode: String?
    public private(set) var isBootstrapping = false
    public private(set) var currentUser: User? {
        didSet {
            guard !isRetired else { return }
            if currentUser?.id != oldValue?.id {
                cancelBulkSeries()
                gifFavorites.reset(account: currentUser?.id)
                channelList.activate(account: currentUser?.id)
                activateAccountLocalState(currentUser?.id)
                guard ownsSessionServices else { return }
                // Banners of the departing account are pulled down and late posts for it
                // are dropped by the service's account guard.
                NotificationService.shared.currentAccount = currentUser?.id
                if let departed = oldValue?.id { NotificationService.shared.removeDelivered(forAccount: departed) }
            }
            guard ownsSessionServices else { return }
            CosmeticPreferences.shared.ownID = currentUser?.id
            if currentUser == nil { customPresence?.configure(account: nil) }
            spotifyPresenceTask()
            richPresenceIPCTask()
        }
    }
    let gifFavorites: AccountGIFFavoriteStore
    /// Channels this account removed from the sidebar list, kept on this Mac.
    let channelList: ChannelListPreferences
    public private(set) var guildNodes: [GuildNode] = []
    /// The rail layout as Discord stores it, or nil before the first read. When it is
    /// present it is the rail's source of truth; the account projection is the fallback
    /// for the first paint.
    public private(set) var folderLayout: GuildFolderLayout?
    /// The last folder read or write failure, cleared by the next success.
    public private(set) var folderError: String?
    public private(set) var isSavingFolders = false
    /// The account's messaging privacy as the settings blob stores it, or nil before the
    /// first read. It is the base a save is built on, so it carries the data version.
    public private(set) var privacySettings: PrivacySettings?
    /// The last privacy read or write failure, cleared by the next success.
    public private(set) var privacyError: String?
    public private(set) var isSavingPrivacy = false
    /// The account's voice idle timeout as the settings blob stores it, or nil before the
    /// first read. It is the base a save is built on, so it carries the data version.
    public private(set) var voiceSettings: VoiceSettings?
    /// The last voice-settings read or write failure, cleared by the next success.
    public private(set) var voiceSettingsError: String?
    public private(set) var isSavingVoiceSettings = false
    /// The account's frequently used emoji, or nil before the first read. The picker shows a
    /// leading category from it, so a failure leaves the category out rather than empty.
    public private(set) var emojiFrecency: EmojiFrecency?
    /// The folder editor sheet, or nil when it is closed.
    public var folderEditor: GuildFolderEditorRequest?
    public internal(set) var privateChannels: [PrivateChannel] = []
    /// Live direct-message calls, ordered by channel id.
    public private(set) var dmCalls: [DiscordCall] = []
    /// The newest emoji burst per voice channel. A burst is drawn once, so only the latest
    /// one is kept and the view keys its animation on the burst's own id.
    public private(set) var voiceChannelEffects: [Snowflake: VoiceChannelEffect] = [:]
    /// Why the last emoji burst could not be sent, or nil.
    public private(set) var voiceEffectError: String?
    /// Retained guild lists whose visibility predates the last same-account READY; each is
    /// reloaded before a channel in it is selected or opened.
    @ObservationIgnored var staleGuildProjections: Set<Snowflake> = []
    public internal(set) var channelsByGuild: [Snowflake: [Channel]] = [:] {
        didSet { selectOptionsCache.removeAll() }
    }
    /// Every voice region Discord offers, as last read.
    public private(set) var voiceRegions: [VoiceRegion] = []
    /// The regions each guild may pick from, as last read.
    public private(set) var guildVoiceRegionsByGuild: [Snowflake: [VoiceRegion]] = [:]
    /// The last region read or write failure, cleared by the next success.
    public private(set) var voiceRegionError: String?
    /// The last voice channel status write failure, cleared by the next success.
    public private(set) var voiceStatusError: String?
    public private(set) var membersByGuild: [Snowflake: [Member]] = [:] {
        didSet {
            invalidateRenderCaches()
            membersRevision &+= 1
            guard !trimmingMembers else { return }
            for key in membersByGuild.keys where !memberRecency.contains(key) { memberRecency.append(key) }
            memberRecency.removeAll { membersByGuild[$0] == nil }
            trimMembers(keeping: Self.retainedMemberGuilds)
        }
    }
    /// Bumped on every member-list write, so views can key on it instead of comparing
    /// whole `[Member]` arrays on each body pass.
    public private(set) var membersRevision = 0
    /// How many guilds' member lists stay loaded. The selected guild is always kept.
    static let retainedMemberGuilds = 3
    /// Guilds with loaded members, least recently used first.
    @ObservationIgnored private(set) var memberRecency: [Snowflake] = []
    @ObservationIgnored private var trimmingMembers = false
    private var rolesByGuild: [Snowflake: [Role]] = [:] { didSet { selectOptionsCache.removeAll() } }
    @ObservationIgnored private var memberRenderCache: [Snowflake: (colors: [Snowflake: UInt32], names: [Snowflake: String])] = [:]
    /// What `memberRenderMaps` last returned for each guild with loaded members.
    @ObservationIgnored private var shownMembers: [Snowflake: (colors: [Snowflake: UInt32], names: [Snowflake: String])] = [:]
    @ObservationIgnored private var selectOptionsCache: [Snowflake: MessageSelectOptions] = [:]

    func invalidateRenderCaches() {
        memberRenderCache.removeAll()
        selectOptionsCache.removeAll()
    }

    private var selectedGuildID: Snowflake? {
        if case .guild(let id) = scope { return id }
        return nil
    }

    /// Drops the least recently used guilds' member lists down to `limit`, never the
    /// selected guild's. Called on every member write and by the background trim.
    func trimMembers(keeping limit: Int) {
        guard membersByGuild.count > limit else { return }
        let selected = selectedGuildID
        trimmingMembers = true
        defer { trimmingMembers = false }
        while membersByGuild.count > limit, let victim = memberRecency.first(where: { $0 != selected }) {
            memberRecency.removeAll { $0 == victim }
            membersByGuild.removeValue(forKey: victim)
            shownMembers[victim] = nil
        }
        invalidateRenderCaches()
    }

    private func touchMembers(guild: Snowflake) {
        guard memberRecency.last != guild else { return }
        memberRecency.removeAll { $0 == guild }
        memberRecency.append(guild)
    }

    /// Role colours and nicknames by user for one guild's rows, built once per member
    /// list instead of on every chat body pass. The list of a channel starts empty and never has
    /// everyone who wrote in it. Whoever is missing keeps the name and colour they were last shown
    /// with, so nobody changes names for a moment between two channels.
    func memberRenderMaps(guild: Snowflake) -> (colors: [Snowflake: UInt32], names: [Snowflake: String]) {
        let members = membersByGuild[guild] ?? [] // read first so the caller observes members
        if let cached = memberRenderCache[guild] { return cached }
        var (colors, names) = shownMembers[guild] ?? ([:], [:])
        for member in members {
            colors[member.id] = member.colorRole?.color
            names[member.id] = member.nickname
        }
        memberRenderCache[guild] = (colors, names)
        if !members.isEmpty { shownMembers[guild] = (colors, names) }
        return (colors, names)
    }
    /// The name someone was last shown with in a server.
    func shownNickname(_ user: Snowflake, guild: Snowflake) -> String? { shownMembers[guild]?.names[user] }
    public private(set) var memberPresentation: MemberPresentation?
    public internal(set) var memberLoadError: String?
    /// The last profile or account-settings failure, cleared by the next success.
    public private(set) var accountSettingsError: String?
    /// The account preferences the core projects, or nil before the first read.
    var localGames: LocalGameActivity?
    /// The user's own Rich Presence.
    public private(set) var customPresence: CustomPresence?
    /// Linked/local Spotify playback published as a Listening to Spotify presence.
    public private(set) var spotifyPresence: SpotifyPresence?
    /// The local Rich Presence IPC server games publish to, started for the account.
    public private(set) var richPresenceIPC: RichPresenceIPC?
    /// Names and artwork looked up for profile board games.
    var gameInfoByID: [Snowflake: GameInfo] = [:]
    public private(set) var userSettings: UserSettings? {
        didSet {
            guard !isRetired else { return }
            localGames?.configure(account: currentUser?.id, allowed: userSettings?.showCurrentGame == true)
            guard ownsSessionServices else { return }
            if userSettings != nil { customPresence?.configure(account: currentUser?.id) }
            spotifyPresenceTask()
            richPresenceIPCTask()
        }
    }
    /// Age-restricted channels the reader has opened past the interstitial this session.
    public private(set) var acknowledgedNSFWChannels: Set<Snowflake> = []
    /// Which incoming messages have already been read aloud, so an edit is not repeated.
    public private(set) var spokenMessages = SpokenMessage()
    /// The voice a spoken message goes through. A test replaces it to record the words.
    public var speech = SpeechDelivery.live
    /// Every place the account is signed in, as last read or confirmed by a revoke.
    public private(set) var activeSessions: [ActiveSession] = []
    /// Every application the account has authorized, as last read or confirmed by a revoke.
    public private(set) var authorizedApplications: [AuthorizedApplication] = []
    /// The last sessions or authorized-apps failure, cleared by the next success.
    public private(set) var sessionsError: String?
    /// Whether a sessions read or revoke is in flight.
    public private(set) var isLoadingSessions = false
    /// Pinned message ids per channel, as last read from the service or confirmed by a mutation.
    public private(set) var pinnedMessageIDs: [Snowflake: Set<Snowflake>] = [:]
    /// The last pin or unpin failure, cleared by the next success.
    public private(set) var pinError: String?
    /// Announcement channels followed into a target channel, keyed by source channel.
    public private(set) var followedChannels: [Snowflake: FollowedChannel] = [:]
    /// The channels following each announcement channel, filled on demand.
    public private(set) var channelFollowers: [Snowflake: [ChannelFollower]] = [:]
    /// The last follower-list failure, cleared by the next success.
    public private(set) var channelFollowersError: String?
    /// True while a follower list is in flight, so the sheet cannot ask twice.
    public private(set) var isLoadingChannelFollowers = false
    /// The webhook ids whose unfollow is in flight, so a row cannot be removed twice.
    public private(set) var unfollowingWebhooks: Set<Snowflake> = []
    /// The last crosspost or follow failure, cleared by the next success.
    public private(set) var announcementError: String?
    /// AutoModeration rules per guild, as last read or confirmed by a mutation.
    public private(set) var autoModRulesByGuild: [Snowflake: [AutoModRule]] = [:]
    /// The last AutoModeration failure, cleared by the next success.
    public private(set) var autoModError: String?
    /// Scheduled events per guild, as last read or confirmed by a mutation.
    public private(set) var scheduledEventsByGuild: [Snowflake: [ScheduledEvent]] = [:]
    /// The last scheduled-event failure, cleared by the next success.
    public private(set) var scheduledEventError: String?
    /// The guild welcome screen per guild, as last read or confirmed by a save.
    public private(set) var welcomeScreensByGuild: [Snowflake: WelcomeScreen] = [:]
    /// The last welcome-screen failure, cleared by the next success.
    public private(set) var welcomeScreenError: String?
    /// The live stage instance per stage channel, as last read or confirmed by a change.
    public private(set) var stageInstances: [Snowflake: StageInstance] = [:]
    /// The last stage failure, cleared by the next success.
    public private(set) var stageError: String?
    /// Discord's default soundboard sounds, as last read from the service.
    public private(set) var defaultSoundboardSounds: [SoundboardSound] = []
    /// Guild soundboard sounds per guild, as last read or confirmed by a mutation.
    public private(set) var soundboardSoundsByGuild: [Snowflake: [SoundboardSound]] = [:]
    /// The last soundboard failure, cleared by the next success.
    public private(set) var soundboardError: String?
    /// Discovery categories per guild, as last read from the service.
    public private(set) var discoveryCategoriesByGuild: [Snowflake: [DiscoveryCategory]] = [:]
    /// Discovery guilds per category, as last read or appended by a page.
    public private(set) var discoveryGuildsByCategory: [Snowflake: [DiscoveryGuild]] = [:]
    /// The guild's own discovery metadata, as last read from the service.
    public private(set) var guildDiscoveryByGuild: [Snowflake: GuildDiscovery] = [:]
    /// Whether each guild satisfies the listing requirements, as last read.
    public private(set) var guildDiscoveryEligibility: [Snowflake: Bool] = [:]
    /// Public previews per guild, as last read. A guild that is not previewable is absent.
    public private(set) var guildPreviews: [Snowflake: GuildPreview] = [:]
    /// Guilds whose preview was read and came back nil, so the sheet can say so instead of
    /// showing a spinner forever.
    public private(set) var guildPreviewUnavailable: Set<Snowflake> = []
    /// The guild whose preview is being read, so the sheet can show a spinner.
    public private(set) var guildPreviewLoading: Snowflake?
    /// The offset the next page of a category starts at.
    private var discoveryOffsets: [Snowflake: Int] = [:]
    /// Categories whose last page came back short, so no further page exists.
    private var discoveryExhausted: Set<Snowflake> = []
    /// The last discovery failure, cleared by the next success.
    public private(set) var discoveryError: String?
    /// The guild onboarding configuration per guild, as last read or confirmed by a save.
    public private(set) var onboardingByGuild: [Snowflake: GuildOnboarding] = [:]
    /// The last onboarding failure, cleared by the next success.
    public private(set) var onboardingError: String?
    /// Whether an onboarding read or save is in flight.
    public private(set) var isLoadingOnboarding = false
    /// The last member-side onboarding submission failure, cleared by the next success.
    public private(set) var onboardingSubmitError: String?
    /// Whether a member-side onboarding submission is in flight.
    public private(set) var isSubmittingOnboarding = false
    /// Integrations per guild, as last read from the service.
    public private(set) var integrationsByGuild: [Snowflake: [GuildIntegration]] = [:]
    /// The last integrations failure, cleared by the next success.
    public private(set) var integrationsError: String?
    /// Whether an integrations read is in flight.
    public private(set) var isLoadingIntegrations = false
    /// Join requests per guild and status, as last read from the service.
    public private(set) var joinRequestsByGuild: [Snowflake: [JoinRequestStatus: [GuildJoinRequest]]] = [:]
    /// The last join-request failure, cleared by the next success.
    public private(set) var joinRequestError: String?
    /// Whether a join-request read or decision is in flight.
    public private(set) var isLoadingJoinRequests = false
    /// Whether a further join-request page is in flight.
    public private(set) var isLoadingMoreJoinRequests = false
    /// Statuses whose last page came back short, so there is nothing more to read.
    public private(set) var exhaustedJoinRequests: [Snowflake: [JoinRequestStatus: Bool]] = [:]
    /// Membership screening forms per guild, as last read or confirmed by a save.
    public private(set) var screeningByGuild: [Snowflake: MembershipScreening] = [:]
    /// The last screening failure, cleared by the next success.
    public private(set) var screeningError: String?
    /// Whether a screening read or save is in flight.
    public private(set) var isLoadingScreening = false
    /// The guild whose screening form this member still owes, if any. Set by
    /// `checkScreeningPrompt`, cleared by a successful submission.
    public private(set) var screeningPromptGuild: Snowflake?
    /// The last screening submission failure, cleared by the next success.
    public private(set) var screeningSubmitError: String?
    /// Whether a screening submission is in flight.
    public private(set) var isSubmittingScreening = false
    /// The last prune count per guild, as last computed.
    public private(set) var pruneCountByGuild: [Snowflake: Int] = [:]
    /// The last prune failure, cleared by the next success.
    public private(set) var pruneError: String?
    /// Whether a prune count or prune is in flight.
    public private(set) var isLoadingPrune = false
    /// Webhooks per channel, as last read or confirmed by a mutation.
    public private(set) var webhooksByChannel: [Snowflake: [Webhook]] = [:]
    /// The last webhook failure, cleared by the next success.
    public private(set) var webhookError: String?
    /// Whether a webhook read or mutation is in flight.
    public private(set) var isLoadingWebhooks = false
    /// Every webhook in a guild, across all its channels, as last read or confirmed by a
    /// mutation. Kept apart from `webhooksByChannel` because the guild-wide list is the
    /// only one that can move a webhook between channels.
    public private(set) var guildWebhooksByGuild: [Snowflake: [Webhook]] = [:]
    /// Guild templates per guild, as last read from the service.
    public private(set) var guildTemplatesByGuild: [Snowflake: [GuildTemplate]] = [:]
    /// The last template failure, cleared by the next success.
    public var templateError: String?
    /// Server settings per guild, as last read or written.
    public private(set) var guildSettingsByGuild: [Snowflake: GuildSettings] = [:]
    /// The last server-settings failure, cleared by the next success.
    public private(set) var guildSettingsError: String?
    /// Whether a server-settings write is in flight.
    public private(set) var isSavingGuildSettings = false
    /// Vanity invites per guild, as last read or written.
    public private(set) var vanityURLByGuild: [Snowflake: GuildVanityURL] = [:]
    /// The last vanity failure, cleared by the next success.
    public private(set) var vanityError: String?
    /// Whether a vanity write is in flight.
    public private(set) var isSavingVanity = false
    /// Widget settings per guild, as last read from the service.
    public private(set) var widgetSettingsByGuild: [Snowflake: GuildWidgetSettings] = [:]
    /// The public widget payload per guild, as last read from the service.
    public private(set) var widgetByGuild: [Snowflake: GuildWidget] = [:]
    /// The last widget failure, cleared by the next success.
    public private(set) var widgetError: String?
    /// The account's connected accounts, as last read from the service.
    public private(set) var connections: [AccountConnection] = []
    /// The last connection failure, cleared by the next success.
    public var connectionError: String?
    /// Whether a connection read or removal is in flight.
    public var isLoadingConnections = false
    /// The connection type whose browser authorization is open, until a refresh lists it.
    /// The setter stays internal so the connections extension can drive it.
    public var pendingConnectionKind: String?
    /// Invites per channel, as last read from the service.
    public private(set) var invitesByChannel: [Snowflake: [ChannelInvite]] = [:]
    /// Invites per guild, as last read from the service.
    public private(set) var guildInvitesByGuild: [Snowflake: [ChannelInvite]] = [:]
    /// The last invite failure, cleared by the next success.
    public private(set) var inviteError: String?
    /// Whether an invite read or mutation is in flight.
    public private(set) var isLoadingInvites = false
    /// Guild-wide notification settings per guild, as last read from the service.
    public private(set) var guildNotificationsByGuild: [Snowflake: GuildNotificationSettings] = [:]
    /// The last guild-notification failure, cleared by the next success.
    public private(set) var guildNotificationError: String?
    /// Whether a guild-notification read or write is in flight.
    public private(set) var isLoadingGuildNotifications = false
    /// Mutes and levels for every server, channel and conversation, so a menu can draw its
    /// checkmarks without a request. Id 0 is direct and group messages.
    public private(set) var notificationScopes: [Snowflake: NotificationScope] = [:]
    /// Server-wide permission bits of the signed-in account.
    private(set) var guildPermissionBits: [Snowflake: UInt64] = [:]
    /// The account's place in each server's role hierarchy (see `AppModel+NavigationAdmin`).
    private(set) var guildStandings: [Snowflake: GuildStanding] = [:]
    /// The sheet or confirmation a context menu asked for.
    var menuRequest: MenuRequest?
    /// Channels the account is known not to be able to write in. See `refreshComposerLock`.
    var composerLocks: [Snowflake: ComposerLock] = [:]
    /// The server order the last account projection reported.
    @ObservationIgnored private var projectedRail: [String]?
    /// Bumped when something other than the composer edits a draft, so the composer rereads it.
    private(set) var draftRevision: UInt64 = 0
    /// Application commands per guild, as last read from the service. A nil guild caches
    /// under zero, which is the key the composer uses outside a guild.
    private var applicationCommandsByGuild: [Snowflake: [ApplicationCommand]] = [:]
    /// Badge catalogs, keyed by user id with 0 for the signed-in account.
    private var badgesByUser: [Snowflake: [UserBadge]] = [:]
    /// Catalog artwork per profile effect SKU. A SKU that resolved to nothing is cached as nil,
    /// so a profile reopened in the same session does not repeat the read.
    private var profileEffectsBySKU: [Snowflake: ProfileEffect?] = [:]
    /// The catalog artwork of each profile frame, filled on demand. A nil value is a cached
    /// "this SKU has no frame", so a user without one costs a single request.
    private var profileFramesBySKU: [Snowflake: ProfileFrame?] = [:]
    /// The account's own badge display settings, loaded on demand.
    public private(set) var badgeSettings = BadgeSettings()
    public private(set) var editableBadges: [UserBadge]?
    private var badgeReadGeneration = 0
    /// The last badge-settings failure, cleared by the next success.
    public private(set) var badgeSettingsError: String?
    /// True while a badge-settings write is in flight, so the sheet cannot post twice.
    public private(set) var isSavingBadgeSettings = false
    /// The direct-message channels this account is currently ringing.
    public private(set) var ringingChannels: Set<Snowflake> = []
    /// The last ring failure, cleared by the next success.
    public private(set) var ringError: String?
    /// The public card of each guild, filled on demand.
    public private(set) var guildProfiles: [Snowflake: GuildProfile] = [:]
    public private(set) var guildProfileError: String?
    /// The command index per channel, which is what the composer reads.
    private var applicationCommandsByChannel: [Snowflake: [ApplicationCommand]] = [:]
    /// The last slash-command failure, cleared by the next success.
    public private(set) var commandError: String?
    /// The last command answer the client has to render itself, or nil when there is none.
    public private(set) var interactionNotice: InteractionNotice?
    /// The modal form an application opened, or nil when no form is showing.
    public private(set) var modalForm: ModalForm? {
        didSet {
            // Every presentation gets its own token, even an identical form reopened
            // before a slow submit answered: the old answer must not close the new sheet.
            if modalForm != nil { modalPresentation = UUID() }
        }
    }
    @ObservationIgnored private var modalPresentation = UUID()
    /// True while a modal submit is in flight, so the sheet cannot post twice.
    public private(set) var isSubmittingModal = false
    /// The applications the client can launch as an embedded activity, loaded once.
    @ObservationIgnored private var activityShelfGuild: Snowflake?
    @ObservationIgnored private var activityShelfRequest: UUID?
    @ObservationIgnored private var activityShelfLoaded = false
    public private(set) var embeddedApplications: [EmbeddedApplication] = []
    /// The last activity failure, cleared by the next success.
    public private(set) var activityError: String?
    /// True while the activity list is being fetched.
    public private(set) var isLoadingActivities = false
    public var scope: SidebarScope = .home {
        didSet {
            if oldValue != scope {
                cancelBulkSeries()
                scopeReadAction = .idle
                scopeReadRequest = nil
            }
        }
    }
    public private(set) var selectedChannelID: Snowflake?
    /// Channels visited in this window, for Go ▸ Back and Forward.
    public private(set) var channelHistory = ChannelHistory()
    public private(set) var navigationIntent = UUID()
    @discardableResult func beginNavigationIntent() -> UUID {
        let intent = UUID()
        navigationIntent = intent
        return intent
    }
    public var collapsedCategories: Set<Snowflake> = []
    public var expandedFolders: Set<Snowflake> = []
    public var isMemberListVisible = true
    public var isQuickSwitcherPresented = false
    /// A toolbar popover a menu command or shortcut asked the window to open.
    public var requestedPopover: ToolbarPopover?
    /// Toolbar message search and its results panel.
    public let search: MessageSearchModel
    /// Mentions received while the session is open, newest first.
    public let inbox: MentionInboxStore
    /// Local-only signals for the Pulse idle screen.
    public let pulse: PulseStore
    public var typingUsers: [Snowflake: [User]] = [:]
    let voice: VoiceController
    public var micMuted: Bool { voice.muted }
    public var deafened: Bool { voice.deafened }
    public var appearance: AppearanceSettings {
        didSet {
            guard persistsAppearance else { return }
            appearance.save()
            Typography.shared.apply(theme: appearance.communityTheme)
            if appearance.mode != oldValue.mode { applyAppearanceMode() }
        }
    }

    @ObservationIgnored private var accountRefreshGeneration: UInt64 = 0
    @ObservationIgnored var resetGeneration: UInt64 = 0
    @ObservationIgnored var selectionGeneration: UInt64 = 0 {
        didSet { threadCreations = [:]; threadActions = [:]; channelReadAction = .idle; autoRead.update(nil); visibleReadTarget = nil; manualUnreadChannels.removeAll(); clearTyping(); followReadingInCounts() }
    }
    @ObservationIgnored private var searchNavigationGeneration: UInt64 = 0
    @ObservationIgnored private var channelReadGeneration: UInt64 = 0
    private var guildReadGenerations: [Snowflake: UInt64] = [:]
    var unfilteredChannelsByGuild: [Snowflake: [Channel]] = [:]
    private(set) var visibilityByGuild: [Snowflake: [Snowflake: ChannelVisibilityState]] = [:]
    /// Channels where the current user may delete other members' messages.
    private var manageableByGuild: [Snowflake: Set<Snowflake>] = [:]
    private var projectedIDs: [Snowflake: Set<Snowflake>] = [:]
    var threads: [Snowflake: Channel] = [:]
    @ObservationIgnored var timelines: [Snowflake: ChannelTimeline] = [:]
    @ObservationIgnored private var timelineRecency: [Snowflake] = []
    @ObservationIgnored private let persistsAppearance: Bool
    @ObservationIgnored private var lastChannelByScope: [SidebarScope: Snowflake] = [:]
    /// The guild channel a previous launch ended on, applied once the projection has loaded.
    @ObservationIgnored public var restoredSelection: ChannelSelection?
    /// Called after a selection settles, so the session can persist it.
    @ObservationIgnored public var selectionDidChange: ((ChannelSelection) -> Void)?
    /// Routes a notification action stamped for another account through the session,
    /// which owns the account roster. Set by `AppSession` on install.
    @ObservationIgnored var notificationAccountRouter: (@MainActor (Snowflake, NotificationIntent) async -> Void)?
    @ObservationIgnored private var typingTask: Task<Void, Never>?
    @ObservationIgnored private var typingLookup: Task<Void, Never>?
    @ObservationIgnored private var typingSentAt: [Snowflake: Date] = [:]
    @ObservationIgnored private var typingBackoffUntil: Date?
    @ObservationIgnored private var memberSearchGeneration: UInt64 = 0
    @ObservationIgnored private var memberSyncRequests: Set<Snowflake> = []
    @ObservationIgnored private var liveAuthors: [Snowflake: User] = [:]
    @ObservationIgnored private var knownUserIndex: [Snowflake: User] = [:]
    /// Bumped to stop a running bulk moderation/role series between members. Already
    /// applied members stay applied; the rest are reported as not attempted.
    @ObservationIgnored private var bulkSeriesGeneration: UInt64 = 0
    public func cancelBulkSeries() { bulkSeriesGeneration &+= 1 }
    @ObservationIgnored private var memberListRefreshRunning = false
    @ObservationIgnored private var memberListRefreshPending = false
    /// Guilds whose screening read failed this session; a failure means no prompt.
    @ObservationIgnored private var screeningUnavailable: Set<Snowflake> = []
    /// Drafts of every window of one account live in one shared store (keyed by the
    /// defaults instance and account), so two windows editing different channels cannot
    /// overwrite each other on flush, and the last edit to one channel wins by edit order
    /// rather than by whichever debounced save lands last. Models that persist nothing
    /// fall back to local storage.
    private final class SharedDraftStore {
        var drafts: [Snowflake: String] = [:]
        var recency: [Snowflake] = []
        /// Bumped when sign-out clears the account's drafts; stale models notice the
        /// mismatch and neither resurrect nor re-persist what was cleared.
        var generation: UInt64 = 0
        var loaded = false
    }
    private final class DraftAccounts {
        var stores: [Snowflake: SharedDraftStore] = [:]
    }
    // A deallocated defaults suite must never donate drafts to a new suite at the same address.
    private static let sharedDraftStores = NSMapTable<UserDefaults, DraftAccounts>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )
    @ObservationIgnored private var localDrafts: [Snowflake: String] = [:]
    @ObservationIgnored private var localDraftRecency: [Snowflake] = []
    @ObservationIgnored private var draftsSaveTask: Task<Void, Never>?
    @ObservationIgnored let persistsDrafts: Bool
    /// Where drafts and the mention inbox persist; nil disables both. Tests inject a suite.
    @ObservationIgnored let localStateDefaults: UserDefaults?
    @ObservationIgnored private var draftsAccount: Snowflake?
    @ObservationIgnored private var draftsStoreGeneration: UInt64 = 0

    private func sharedDraftStore(for account: Snowflake) -> SharedDraftStore? {
        guard persistsDrafts, let defaults = localStateDefaults else { return nil }
        let accounts = Self.sharedDraftStores.object(forKey: defaults) ?? DraftAccounts()
        if let store = accounts.stores[account] { return store }
        Self.sharedDraftStores.setObject(accounts, forKey: defaults)
        let store = SharedDraftStore()
        accounts.stores[account] = store
        return store
    }
    private var currentSharedDraftStore: SharedDraftStore? {
        draftsAccount.flatMap { sharedDraftStore(for: $0) }
    }
    private var drafts: [Snowflake: String] {
        get { currentSharedDraftStore?.drafts ?? localDrafts }
        set {
            if let store = currentSharedDraftStore { store.drafts = newValue } else { localDrafts = newValue }
        }
    }
    private var draftRecency: [Snowflake] {
        get { currentSharedDraftStore?.recency ?? localDraftRecency }
        set {
            if let store = currentSharedDraftStore { store.recency = newValue } else { localDraftRecency = newValue }
        }
    }
    private static let draftsKey = "PaneCordDraftsV1"

    /// The persisted key for one account's drafts.
    static func draftsStorageKey(_ account: Snowflake) -> String { "\(draftsKey).\(account)" }
    /// The page size the core accepts for a discovery category.
    private static let discoveryPageSize = 24
    @ObservationIgnored private let typingState: TypingStateStore
    @ObservationIgnored private var typingSelectionReady = false
    @ObservationIgnored private var typingRevision: UInt64 = 0

    @ObservationIgnored private var autoReadLoadingSelection = false
    @ObservationIgnored let invitePreviews = InvitePreviewCache()
    /// A formatting command from the menu bar; the focused composer applies it and clears it.
    var composerFormat: ComposerFormatRequest?
    /// Channels the user marked unread by hand. Auto-read leaves them alone until the
    /// selection changes, or the marker would jump straight back to the newest message.
    @ObservationIgnored var manualUnreadChannels: Set<Snowflake> = []
    @ObservationIgnored private(set) weak var visibleReadWindow: NSWindow?
    @ObservationIgnored private var visibleReadTarget: (channel: Snowflake, message: Snowflake)?
    /// The channel that was being read when the counts were last written. Its new pings are not
    /// shown, because they are on screen and are about to be marked read.
    @ObservationIgnored private var channelReadWhenApplied: Snowflake?
    /// Unread pings of guilds whose channels are not loaded yet.
    @ObservationIgnored private var guildMentionCounts: [Snowflake: Int] = [:]
    @ObservationIgnored private lazy var autoRead = AutoReadScheduler { [weak self] target in
        guard let self, self.autoReadTarget() == target else { throw CancellationError() }
        try await self.acknowledgeAndUpdateInbox(channel: target.channel, message: target.message)
        guard self.autoReadTarget() == target else { return }
        await self.refreshReadStates(ids: [target.channel])
    }

    func updateAutoReadVisibility(channel: Snowflake, message: Snowflake?, window: NSWindow? = nil) {
        defer { followReadingInCounts() }
        guard selectedChannelID == channel else { return }
        visibleReadWindow = window
        visibleReadTarget = message.map { (channel, $0) }
        reevaluateAutoRead()
    }

    /// Writes the counts again when the reader turns to a channel or leaves it: they are held back
    /// for the one being read and come back for the one left behind.
    private func followReadingInCounts() {
        guard service.supportsReadStates, channelBeingRead != channelReadWhenApplied else { return }
        applyReadStates()
    }

    /// The channel whose newest messages the reader is looking at right now.
    private var channelBeingRead: Snowflake? {
        guard let target = visibleReadTarget, target.channel == selectedChannelID,
              !manualUnreadChannels.contains(target.channel), isInFront(visibleReadWindow) else { return nil }
        return target.channel
    }
    /// Whether a window is the one being used. Replaced in tests, which have no key window.
    @ObservationIgnored var isInFront: (NSWindow?) -> Bool = { NSApp?.isActive == true && $0?.isKeyWindow == true }

    func reevaluateAutoRead() { autoRead.update(autoReadTarget()) }
    private func autoReadTarget() -> AutoReadScheduler.Target? {
        guard let window = visibleReadWindow, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible) else { return nil }
        guard service.supportsReadStates, !autoReadLoadingSelection, let visible = visibleReadTarget,
              selectedChannelID == visible.channel, !manualUnreadChannels.contains(visible.channel), let timeline = timelines[visible.channel],
              timeline.isLoaded, !timeline.isLoadingOlder, !timeline.isLoadingContext, timeline.contextTarget == nil,
              let latest = selectedChannel?.latestMessageID ?? selectedPrivateChannel?.latestMessageID,
              let state = readStates.states[visible.channel],
              AutoReadScheduler.eligible(visible: visible.message, latest: latest, known: state.known, acknowledged: state.acknowledgedID, appActive: NSApp?.isActive == true, windowKey: visibleReadWindow?.isKeyWindow == true) else { return nil }
        return .init(channel: visible.channel, message: latest, generation: selectionGeneration)
    }
    func stopAutoRead() { visibleReadWindow = nil; visibleReadTarget = nil; autoReadLoadingSelection = false; autoRead.reset() }

    public private(set) var showingFriends = false
    /// Whether the detail column shows the Pulse idle screen.
    public private(set) var showingPulse = false
    public private(set) var friends: [RelationshipEntry] = [] {
        didSet {
            var map: [Snowflake: String] = [:]
            for entry in friends { if map[entry.id] == nil, let nick = entry.nickname { map[entry.id] = nick } }
            friendNicknameByUserID = map
        }
    }
    /// Friend nicknames by user, rebuilt when `friends` changes, so DM rows look one up
    /// instead of scanning the friends list.
    @ObservationIgnored private(set) var friendNicknameByUserID: [Snowflake: String] = [:]
    public private(set) var friendsLoading = false
    @ObservationIgnored private(set) var friendsRefreshTask: Task<Void, Never>?
    private var friendsGeneration: UInt64 = 0
    public enum FriendActionStatus: Equatable { case pending, waiting, failed(String) }
    public private(set) var friendActions: [Snowflake: FriendActionStatus] = [:]
    public internal(set) var friendActionNotice: String?
    private var friendActionTokens: [Snowflake: UUID] = [:]
    private var friendActionKinds: [Snowflake: FriendAction] = [:]
    /// The relationship the service last reported per user, so the sidebar can tell a
    /// message request from an accepted conversation.
    private var relationshipsByUser: [Snowflake: RelationshipEntry] = [:]
    /// The newest message text per message request, as last read for the sidebar preview.
    public private(set) var requestPreviews: [Snowflake: String] = [:]
    /// The last message-request failure, cleared by the next success.
    public private(set) var requestError: String?
    /// Private notes the account keeps about other users, keyed by user id.
    public private(set) var notesByUser: [Snowflake: String] = [:]
    /// The last note write failure, cleared by the next success.
    public private(set) var noteError: String?

    /// The note the account keeps about one user, or nil when it has none.
    public func note(for user: Snowflake) -> String? { notesByUser[user] }

    /// Sets or clears the account's private note about one user. An empty note clears it.
    @discardableResult
    public func setUserNote(_ user: Snowflake, note: String) async -> Bool {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 256 else {
            noteError = LocalizedString.string("profile.noteTooLong")
            return false
        }
        do {
            let stored = try await service.setUserNote(user, note: trimmed)
            notesByUser[user] = stored.isEmpty ? nil : stored
            noteError = nil
            return true
        } catch {
            noteError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Reads the notes the account keeps, so a profile card can show one.
    public func refreshUserNotes() async {
        let generation = resetGeneration
        let notes = await service.userNotes()
        guard generation == resetGeneration else { return }
        notesByUser = notes
    }

    private func clearFriendAction(_ user: Snowflake) {
        friendActions[user] = nil; friendActionTokens[user] = nil; friendActionKinds[user] = nil
    }
    private func reserveFriendAction(_ user: Snowflake) -> Bool {
        if friendActions[user] == nil && friendActions.count >= 256 {
            if let old = friendActions.keys.sorted().first(where: { friendActions[$0] != .pending && friendActions[$0] != .waiting }) { clearFriendAction(old) }
            else { friendActionNotice = LocalizedString.string("friends.action.wait"); return false }
        }
        friendActionNotice = nil
        return true
    }
    private func confirmed(_ action: FriendAction, user: Snowflake) -> Bool {
        let kind = friends.first { $0.id == user }?.kind
        switch action {
        case .add: return kind == 4 || kind == 1
        case .accept: return kind == 1
        case .remove: return !friends.contains { $0.id == user }
        case .block: return kind == 2
        case .ignore: return friends.first { $0.id == user }?.ignored == true
        case .unignore: return friends.first { $0.id == user }?.ignored == false
        }
    }
    public func performFriendAction(_ action: FriendAction, user: Snowflake, expectedKind: UInt64? = nil) async {
        guard user != 0, user != currentUser?.id, friendActions[user] != .pending, friendActions[user] != .waiting else { return }
        guard reserveFriendAction(user) else { return }
        friendActionTokens[user] = nil; friendActionKinds[user] = nil
        if let expectedKind, friends.first(where: { $0.id == user })?.kind != expectedKind {
            friendActions[user] = .failed(LocalizedString.string("friends.error.changed")); return
        }
        if case .add = action, friends.contains(where: { $0.id == user }) {
            friendActions[user] = .failed(LocalizedString.string("friends.error.exists")); return
        }
        if case .accept = action, !friends.contains(where: { $0.id == user && $0.kind == 3 }) {
            friendActions[user] = .failed(LocalizedString.string("friends.error.requestGone")); return
        }
        let token = UUID(), epoch = resetGeneration
        friendActionTokens[user] = token; friendActionKinds[user] = action; friendActions[user] = .pending
        do {
            try await service.relationshipAction(action, user: user)
            guard resetGeneration == epoch, friendActionTokens[user] == token else { return }
            await refreshFriends()
            guard resetGeneration == epoch, friendActionTokens[user] == token else { return }
            if confirmed(action, user: user) { clearFriendAction(user); return }
            friendActions[user] = .waiting
            try? await Task.sleep(for: .seconds(10))
            guard resetGeneration == epoch, friendActionTokens[user] == token, friendActions[user] == .waiting else { return }
            friendActions[user] = .failed(LocalizedString.string("friends.error.unconfirmed"))
        } catch {
            guard resetGeneration == epoch, friendActionTokens[user] == token else { return }
            await refreshFriends()
            guard resetGeneration == epoch, friendActionTokens[user] == token else { return }
            if confirmed(action, user: user) { clearFriendAction(user) }
            else { friendActions[user] = .failed(LocalizedString.string("friends.error.failed")) }
        }
    }
    public func messageFriend(_ user: Snowflake) async {
        guard friendActions[user] != .pending, friendActions[user] != .waiting else { return }
        guard user != 0, user != currentUser?.id, reserveFriendAction(user) else { return }
        let token = UUID(), epoch = resetGeneration, selection = selectionGeneration, intent = navigationIntent
        friendActionKinds[user] = nil
        friendActionTokens[user] = token; friendActions[user] = .pending
        do {
            let channel = try await service.openDM(user: user)
            guard resetGeneration == epoch, friendActionTokens[user] == token else { return }
            guard channel.recipients.isEmpty || (channel.recipients.count == 1 && channel.recipients[0].id == user) else {
                friendActions[user] = .failed(LocalizedString.string("friends.error.mismatch")); return
            }
            if !privateChannels.contains(where: { $0.id == channel.id }) { privateChannels.insert(channel, at: 0) }
            clearFriendAction(user)
            guard selectionGeneration == selection, navigationIntent == intent else { return }
            await open(channel: channel.id)
        } catch {
            guard resetGeneration == epoch, friendActionTokens[user] == token else { return }
            friendActionTokens[user] = nil
            friendActions[user] = .failed(LocalizedString.string("sidebar.newMessage.failed"))
        }
    }

    /// The profile card's "Message @user" field: opens (or creates) the DM, switches to it and
    /// sends the text there. Returns false when the conversation could not be opened.
    @discardableResult
    public func sendDirectMessage(to user: Snowflake, text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, user != 0, user != currentUser?.id else { return false }
        do {
            guard let channel = try await resolveAndOpenDM(user) else { return false }
            return await send(text, to: channel)
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    private func loadFriends(ticket: UInt64) async {
        guard ticket == friendsGeneration else { return }
        friendsLoading = true
        let result = await service.relationships()
        guard ticket == friendsGeneration, !Task.isCancelled else { return }
        friends = result; friendsLoading = false
        for (user, action) in friendActionKinds where friendActions[user] != .pending && friendActions[user] != nil && confirmed(action, user: user) {
            clearFriendAction(user)
        }
    }
    /// Gives a friend a private nickname, or clears it with an empty one. Friends-only; it never
    /// changes a server nickname.
    @discardableResult
    public func setFriendNickname(_ user: Snowflake, nickname: String) async -> Bool {
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? nil : trimmed
        do {
            try await service.setFriendNickname(user: user, nickname: value)
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
        friends = friends.map { entry in
            entry.id != user ? entry : RelationshipEntry(id: entry.id, kind: entry.kind, nickname: value,
                                                         user: entry.user, ignored: entry.ignored)
        }
        if let entry = relationshipsByUser[user] {
            relationshipsByUser[user] = RelationshipEntry(id: entry.id, kind: entry.kind, nickname: value,
                                                          user: entry.user, ignored: entry.ignored)
        }
        return true
    }

    public func friendNickname(for user: Snowflake) -> String? {
        _ = friends.count // observe friends for callers' bodies
        return friendNicknameByUserID[user] ?? relationshipsByUser[user]?.nickname
    }

    public func refreshFriends() async {
        friendsGeneration &+= 1
        await loadFriends(ticket: friendsGeneration)
    }
    public func scheduleFriendsRefresh() {
        friendsGeneration &+= 1
        let ticket = friendsGeneration
        friendsRefreshTask?.cancel()
        friendsRefreshTask = Task { await loadFriends(ticket: ticket) }
    }
    public func resetFriends() {
        friendsGeneration &+= 1; friendsRefreshTask?.cancel(); friendsRefreshTask = nil
        friends = []; friendsLoading = false; showingFriends = false; showingPulse = false; friendActions = [:]; friendActionTokens = [:]; friendActionKinds = [:]; friendActionNotice = nil
    }
    public func selectFriends() async {
        navigationIntent = UUID(); selectionGeneration += 1
        let ticket = selectionGeneration
        scope = .home
        search.close()
        showingPulse = false; showingFriends = true; selectedChannelID = nil; memberPresentation = nil
        await service.selectMembers(guild: nil, channel: nil)
        guard ticket == selectionGeneration, showingFriends else { return }
        await service.activate(channel: nil)
        guard ticket == selectionGeneration, showingFriends else { return }
        await refreshFriends()
    }
    /// Shows the Pulse idle screen in the detail column, the way Friends does.
    public func selectPulse() async {
        navigationIntent = UUID(); selectionGeneration += 1
        let ticket = selectionGeneration
        scope = .home
        search.close()
        showingFriends = false; showingPulse = true; selectedChannelID = nil; memberPresentation = nil
        await service.selectMembers(guild: nil, channel: nil)
        guard ticket == selectionGeneration, showingPulse else { return }
        await service.activate(channel: nil)
    }

    // MARK: Message requests

    /// Conversations outside the server's pending message request list.
    public var acceptedPrivateChannels: [PrivateChannel] {
        privateChannels.filter { !MessageRequest.isRequest($0, relationship: relationship(of: $0)) }
    }

    /// One-to-one DMs held apart until the user accepts or blocks them.
    public var messageRequests: [PrivateChannel] {
        privateChannels.filter { MessageRequest.isRequest($0, relationship: relationship(of: $0)) }
    }

    public func isMessageRequest(_ channel: Snowflake) -> Bool {
        guard let request = privateChannels.first(where: { $0.id == channel }) else { return false }
        return MessageRequest.isRequest(request, relationship: relationship(of: request))
    }

    /// Whether the account asked for developer mode. It reveals the copy-id entries and
    /// nothing else; PaneCord has no other developer surface.
    public var developerMode: Bool { userSettings?.developerMode ?? false }

    /// Reads one incoming message aloud when it is marked for speech. Returns whether it
    /// spoke, so a caller can tell a skipped message from a spoken one.
    @discardableResult
    public func announceSpoken(_ message: Message) -> Bool {
        guard message.channelID == selectedChannelID else { return false }
        if case .guild = scope {
            guard let channel = selectedChannel, !needsAgeConfirmation(channel) else { return false }
        }
        let enabled = userSettings?.enableTtsCommand ?? true
        guard spokenMessages.shouldSpeak(message, me: currentUser?.id, enabled: enabled) else { return false }
        guard let text = SpokenMessage.text(for: message) else { return false }
        spokenMessages = spokenMessages.speaking(message.id)
        speech.speak(text)
        return true
    }

    /// The account's age-restriction state, as the chat reads it.
    public var ageRestriction: AgeRestriction {
        AgeRestriction(userSettings, acknowledged: acknowledgedNSFWChannels)
    }

    /// True when the channel is age-restricted and the reader has not yet agreed to see it.
    public func needsAgeConfirmation(_ channel: Channel) -> Bool {
        ageRestriction.needsConfirmation(channel)
    }

    /// Records that the reader agreed to see one age-restricted channel. The choice lasts
    /// for the session; the account flag is what makes it permanent.
    public func acknowledgeAgeRestriction(_ channel: Snowflake) {
        acknowledgedNSFWChannels.insert(channel)
    }

    // Check access at display time too. Persisted previews can outlive a permission
    // change, and an age acknowledgement only lasts for this session.
    func canPreviewMention(_ entry: MentionInboxEntry) -> Bool {
        guard let guildID = entry.guild, guild(guildID) != nil, !staleGuildProjections.contains(guildID),
              let channels = channelsByGuild[guildID], visibilityByGuild[guildID]?[entry.channel] != .denied,
              let channel = channels.first(where: { $0.id == entry.channel }) ?? threads[entry.channel],
              channel.guildID == guildID, !needsAgeConfirmation(channel) else { return false }
        if channel.threadKind != nil || threads[entry.channel] != nil {
            guard let parent = channel.parentID, let source = channels.first(where: { $0.id == parent }),
                  visibilityByGuild[guildID]?[parent] != .denied, !needsAgeConfirmation(source) else { return false }
        }
        return true
    }

    private func relationship(of channel: PrivateChannel) -> RelationshipEntry? {
        guard channel.recipients.count == 1 else { return nil }
        return relationshipsByUser[channel.recipients[0].id]
    }

    /// Reads the current block state so blocked senders are dropped from the request list.
    public func refreshRelationships() async {
        let generation = resetGeneration
        let entries = await service.relationships()
        guard generation == resetGeneration else { return }
        relationshipsByUser = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
    }

    /// Reads the newest message of each request so the sidebar can preview it.
    public func loadRequestPreviews() async {
        let requests = messageRequests
        guard !requests.isEmpty else { requestPreviews = [:]; return }
        let generation = resetGeneration
        var previews: [Snowflake: String] = [:]
        for request in requests {
            guard let message = try? await service.messages(channel: request.id, before: nil, limit: 1).last else { continue }
            previews[request.id] = message.content.isEmpty ? LocalizedString.string("notification.attachmentSent") : MentionInboxStore.preview(message.content)
        }
        guard generation == resetGeneration else { return }
        requestPreviews = previews
    }

    /// Opens a server-marked request for replies without changing the relationship.
    @discardableResult
    public func acceptMessageRequest(_ channel: Snowflake) async -> Bool {
        guard isMessageRequest(channel) else {
            requestError = LocalizedString.string("messages.request.noLongerRequest")
            return false
        }
        let epoch = resetGeneration
        do {
            try await service.acceptMessageRequest(channel: channel)
            guard resetGeneration == epoch else { return false }
            if let index = privateChannels.firstIndex(where: { $0.id == channel }) {
                privateChannels[index].isMessageRequest = false
            }
            requestError = nil
            return true
        } catch {
            guard resetGeneration == epoch else { return false }
            requestError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Blocks the sender of one message request, which also moves the conversation
    /// into the ordinary list.
    @discardableResult
    public func blockMessageRequest(_ channel: Snowflake) async -> Bool {
        guard let request = privateChannels.first(where: { $0.id == channel }),
              let recipient = request.recipients.first, request.recipients.count == 1 else {
            requestError = LocalizedString.string("messages.request.noLongerRequest")
            return false
        }
        return await blockMessageRequest(request, user: recipient.id)
    }

    private func blockMessageRequest(_ request: PrivateChannel, user: Snowflake) async -> Bool {
        guard MessageRequest.isRequest(request, relationship: relationshipsByUser[user]) else {
            requestError = LocalizedString.string("messages.request.noLongerRequest")
            return false
        }
        let epoch = resetGeneration
        do {
            try await service.relationshipAction(.block, user: user)
            guard resetGeneration == epoch else { return false }
            await refreshRelationships()
            guard resetGeneration == epoch else { return false }
            guard !isMessageRequest(request.id) else {
                requestError = LocalizedString.string("messages.request.stillPending")
                return false
            }
            requestError = nil
            return true
        } catch {
            guard resetGeneration == epoch else { return false }
            requestError = ServiceErrorMessage.text(error)
            return false
        }
    }

    public convenience init(service: any DiscordClientService = MockDiscordClient(), persistsAppearance: Bool = true, persistsDrafts: Bool = true, typingLifetime: Duration = .seconds(9), localStateDefaults: UserDefaults? = nil) {
        self.init(service: service, persistsAppearance: persistsAppearance, persistsDrafts: persistsDrafts,
                  typingLifetime: typingLifetime, localStateDefaults: localStateDefaults, sharedVoice: nil)
    }

    /// The designated initializer behind the public one, with an optional shared voice
    /// controller for a second main window (see `WindowModelRegistry`).
    init(service: any DiscordClientService = MockDiscordClient(), persistsAppearance: Bool = true, persistsDrafts: Bool = true, typingLifetime: Duration = .seconds(9), localStateDefaults: UserDefaults? = nil, sharedVoice: VoiceController? = nil, sharedSessionServices: (custom: CustomPresence?, spotify: SpotifyPresence?, ipc: RichPresenceIPC?)? = nil, sharedInbox: MentionInboxStore? = nil, sharedPulse: PulseStore? = nil) {
        self.service = service
        self.ownsSessionServices = sharedSessionServices == nil
        self.gifFavorites = AccountGIFFavoriteStore(service: service as? any AccountGIFFavoritesService)
        // A second main window for the same account shares the primary window's voice
        // controller, so both windows show one call instead of joining it twice.
        self.voice = sharedVoice ?? VoiceController(service: service as? any VoiceClientService)
        self.typingState = TypingStateStore(lifetime: typingLifetime)
        self.search = MessageSearchModel(service: service)
        // Session-wide presence services: a second window shares the primary model's
        // instances instead of running a second Spotify poll loop / IPC server over the
        // same account (voice was already shared this way).
        self.customPresence = sharedSessionServices?.custom ?? CustomPresence(defaults: persistsAppearance ? .standard : nil) { account, activity in
            try await service.setCustomActivity(account: account, activity: activity)
        }
        self.spotifyPresence = sharedSessionServices?.spotify ?? SpotifyPresence(defaults: persistsAppearance ? .standard : nil,
            connections: { try await service.userConnections() },
            accessToken: { try await service.spotifyAccessToken(connectionID: $0) },
            publish: { account, track in try await service.setSpotifyActivity(account: account, track: track) })
        self.richPresenceIPC = sharedSessionServices?.ipc ?? RichPresenceIPC(defaults: persistsAppearance ? .standard : nil) { enabled in
            try await service.setRichPresenceIPC(enabled: enabled)
        }
        // `persistsAppearance` is the flag that says this model owns persistent local
        // state; tests set it to false so they never touch the real defaults.
        // `localStateDefaults` overrides where drafts and the inbox persist (tests pass a
        // suite so account switching can be exercised without the real defaults).
        self.localStateDefaults = localStateDefaults ?? (persistsDrafts ? UserDefaults.standard : nil)
        self.inbox = sharedInbox ?? MentionInboxStore(defaults: localStateDefaults ?? (persistsAppearance ? .standard : nil))
        self.pulse = sharedPulse ?? PulseStore(defaults: localStateDefaults ?? (persistsAppearance ? .standard : nil))
        self.channelList = ChannelListPreferences(defaults: persistsAppearance ? .standard : nil)
        self.persistsAppearance = persistsAppearance
        self.persistsDrafts = persistsDrafts
        self.appearance = persistsAppearance ? .load() : AppearanceSettings()
        if persistsAppearance {
            _ = FontLibrary.shared
            Typography.shared.apply(theme: appearance.communityTheme)
        }
        // Drafts and the inbox load when `currentUser` names the account (see its didSet);
        // until then they stay empty rather than showing whatever account ran last.
        // A pending debounced draft save must not lose the last keystrokes at quit.
        if persistsDrafts {
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushDrafts() }
            })
        }
        if persistsAppearance {
            // Hidden app: give back decoded media, parse caches and inactive member lists.
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.trimForBackground() }
            })
            // In the background for a while: only the pictures, which are on disk and quick to read again.
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.trimPicturesLater() }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pictureTrim?.cancel() }
            })
        }
        if ownsSessionServices {
            voice.onStopChannel = { [weak self] channel in
                guard let self, !self.isRetired else { return }
                if self.isRinging(channel) { self.enqueueRing(.stop, channel: channel) }
            }
            voice.resolveChannelName = { [weak self] _, id in
                self?.channelName(id)
            }
            voice.ownUser = { [weak self] in self?.currentUser?.id }
            voice.onActiveChannelChange = { [weak self] _ in
                self?.syncIncomingCallAlert()
            }
        }
        followOutgoingRing()
    }

    /// Notification tokens removed in `deinit`, so a discarded model (account switch,
    /// logout) leaves no observer behind.
    @ObservationIgnored nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private(set) var pictureTrim: Task<Void, Never>?
    @ObservationIgnored private let incomingRingOwner = UUID()
    @ObservationIgnored let outgoingRingOwner = UUID()
    @ObservationIgnored private var notifiedIncomingCallIDs: Set<Snowflake> = []

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        let caller = outgoingRingOwner
        Task { @MainActor in DiscordSound.outgoingCall.setRinging(false, for: caller) }
        if ownsSessionServices {
            let owner = incomingRingOwner
            Task { @MainActor in DiscordSound.incomingCall.setRinging(false, for: owner) }
        }
    }

    /// A closed secondary or a departing primary may still be retained by
    /// SwiftUI or an in-flight read. Neither may publish back into the session.
    func retireWindow(sendVoiceLeave: Bool = true) {
        guard !isRetired else { return }
        isRetired = true
        DiscordSound.outgoingCall.setRinging(false, for: outgoingRingOwner)
        if ownsSessionServices {
            DiscordSound.incomingCall.setRinging(false, for: incomingRingOwner)
            notifiedIncomingCallIDs.removeAll()
            voice.stop(sendLeave: sendVoiceLeave)
            pulse.flush()
        }
        accountRefreshGeneration &+= 1
        cancelBulkSeries()
        selectionDidChange = nil
        notificationAccountRouter = nil
        guildFoldersLoad?.cancel()
        guildFoldersLoad = nil
        speech.stop()
        gifFavorites.reset(account: nil)
        resetFriends()
        stopAutoRead()
        clearTyping()
        discardUploadPayloads()
        flushDrafts()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        guard ownsSessionServices else { return }
        localGames?.configure(account: nil, allowed: false)
        localGames = nil
        customPresence?.configure(account: nil)
        if let spotifyPresence { Task { await spotifyPresence.tearDownForSignOut() } }
        if let richPresenceIPC { Task { await richPresenceIPC.configure(account: nil) } }
    }

    /// Releases memory the hidden app does not need: decoded images and render caches,
    /// every member list but the selected guild's, and timelines other than the selected
    /// one and those that must not be evicted (pending sends, uploads).
    /// Lightweight in-memory page cache for recently opened channels (newest 50 sent rows
    /// per channel, LRU capped at 64). Survives full-timeline eviction and background trims
    /// so revisiting an already-opened conversation paints synchronously with zero spinner;
    /// cleared on account switch / sign-out.
    @ObservationIgnored private var recentPages: [Snowflake: [Message]] = [:]
    @ObservationIgnored private var recentPageOrder: [Snowflake] = []
    private static let maxRecentPageChannels = 64
    private static let recentPageMessageLimit = 50

    private func rememberRecentPage(for id: Snowflake, from timeline: ChannelTimeline) {
        // Never snapshot an older jump/context window as the channel's latest page.
        guard timeline.contextTarget == nil else {
            recentPages.removeValue(forKey: id)
            recentPageOrder.removeAll { $0 == id }
            return
        }
        let sent = timeline.messages.filter { $0.delivery == .sent }
        if sent.isEmpty {
            if timeline.isLoaded {
                recentPages.removeValue(forKey: id)
                recentPageOrder.removeAll { $0 == id }
            }
            return
        }
        recentPages[id] = Array(sent.suffix(Self.recentPageMessageLimit))
        recentPageOrder.removeAll { $0 == id }
        recentPageOrder.append(id)
        while recentPageOrder.count > Self.maxRecentPageChannels {
            let oldest = recentPageOrder.removeFirst()
            recentPages.removeValue(forKey: oldest)
        }
    }

    /// Lets go of the pictures that are not on screen once the app was not used for some time.
    func trimPicturesLater(after delay: Duration = .seconds(120)) {
        pictureTrim?.cancel()
        pictureTrim = Task {
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            MediaPipeline.shared.trimForBackground()
            GIFSearchPreviewLoader.clear()
        }
    }

    public func trimForBackground() {
        MediaPipeline.shared.trimForBackground()
        ChatRenderCaches.trimForBackground()
        GIFSearchPreviewLoader.clear()
        Twemoji.clearCache()
        trimMembers(keeping: selectedGuildID.map { membersByGuild[$0] == nil ? 0 : 1 } ?? 0)
        for (id, timeline) in timelines where id != selectedChannelID && !timeline.preventsEviction {
            rememberRecentPage(for: id, from: timeline)
            timeline.retire()
            timelines.removeValue(forKey: id)
        }
        timelineRecency.removeAll { timelines[$0] == nil }
    }

    /// Applies the Light/Dark/System override app-wide. The `-PaneCordAppearance light|dark`
    /// launch argument wins (used for screenshots).
    public func applyAppearanceMode() {
        let mode = UserDefaults.standard.string(forKey: "PaneCordAppearance").flatMap(AppearanceMode.init(rawValue:)) ?? appearance.mode
        switch mode {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: Loading

    public func bootstrap() async {
        guard !isRetired, !isBootstrapping else { return }
        NotificationService.shared.requestAuthorization()
        isBootstrapping = true
        loadError = nil
        defer { isBootstrapping = false }
        bootstrapLoop: while !isRetired {
            let accountGeneration = accountRefreshGeneration
            let reset = resetGeneration
            do {
                let user: User
                let guilds: [GuildNode]
                let privateList: [PrivateChannel]
                let settings: UserSettings?
                // Read the whole projection in one FFI call when the service provides it.
                if let presentation = await service.accountPresentation() {
                    if let projected = presentation.user, projected.username != "Unknown user" {
                        user = projected
                    } else {
                        user = try await service.currentUser()
                    }
                    guilds = presentation.guilds
                    privateList = presentation.privateChannels
                    settings = presentation.userSettings
                } else {
                    user = try await service.currentUser()
                    guilds = try await service.guilds()
                    privateList = try await service.privateChannels()
                    settings = await service.userSettings()
                }
                guard accountGeneration == accountRefreshGeneration else { continue bootstrapLoop }
                currentUser = user
                guildNodes = guilds
                if let folderLayout { draw(rail: folderLayout) }
                privateChannels = privateList
                if let settings { userSettings = settings }
                await refreshMenuState()
                // The rail layout lives in the settings blob, not in the gateway payload. Fetch it
                // concurrently so restoring the last channel does not wait on a live REST round-trip.
                let foldersTask: Task<Void, Never>? = folderLayout == nil
                    ? Task { [weak self] in await self?.loadGuildFolders() }
                    : nil
                await refreshRelationships()
                await refreshReadStates(ids: Set(privateChannels.map(\.id)))
                for guild in guildNodes.flatMap(\.allGuilds) where !service.loadsChannelsOnDemand {
                    let policy = await service.channelVisibilities(guild: guild.id)
                    let raw = try await service.channels(guild: guild.id)
                    guard accountGeneration == accountRefreshGeneration else { continue bootstrapLoop }
                    visibilityByGuild[guild.id] = policy
                    manageableByGuild[guild.id] = await service.manageableChannels(guild: guild.id)
                    unfilteredChannelsByGuild[guild.id] = raw
                    listChannels(service.visibleChannels(raw, policy: policy), guild: guild.id)
                }
                #if DEBUG
                if MockStress.enabled, service is MockDiscordClient {
                    await select(scope: .home)
                    await select(channel: MockStress.channelID)
                    for batch in 0..<3 {
                        selectedTimeline?.apply(MockStress.reactions(batch: batch).map { .upsert($0) })
                        await Task.yield()
                    }
                    await foldersTask?.value
                    return
                }
                #endif
                let restored = restoredSelection
                restoredSelection = nil
                if let restored, await restoreSelection(restored) {
                    await foldersTask?.value
                    guard reset == resetGeneration else { continue bootstrapLoop }
                    return
                }
                if let first = guildNodes.first?.allGuilds.first {
                    await select(scope: .guild(first.id))
                }
                await foldersTask?.value
                guard reset == resetGeneration else { continue bootstrapLoop }
                return
            } catch {
                guard accountGeneration == accountRefreshGeneration else { continue bootstrapLoop }
                loadError = ServiceErrorMessage.text(error)
                return
            }
        }
    }

    /// Bumped when the gateway reports that a guild's emoji or stickers changed. A picker
    /// that cached the old list compares against this and reloads instead of showing it.
    public private(set) var emojiRevisions: [Snowflake: Int] = [:]

    public func invalidateEmoji(guild: Snowflake) {
        emojiRevisions[guild, default: 0] += 1
    }

    public func refreshAccount() async {
        guard !isRetired else { return }
        accountRefreshGeneration += 1
        let generation = accountRefreshGeneration
        guard let presentation = await service.accountPresentation(), accountRefreshGeneration == generation else { return }
        if let user = presentation.user, user != currentUser { currentUser = user }
        // Observation fires on every assignment, so unchanged lists are not reassigned.
        // A changed projection means the gateway saw another layout, so read it again below.
        // An unchanged one must not put the rail back in front of a layout saved here.
        let shape = presentation.guilds.map { "\($0.folderKey):\($0.allGuilds.map(\.id))" }
        if let projectedRail, projectedRail != shape { folderLayout = nil }
        projectedRail = shape
        if guildNodes != presentation.guilds {
            guildNodes = presentation.guilds
            PluginHost.shared.media.retainGuilds(Set(allGuilds.map(\.id)))
            if let folderLayout { draw(rail: folderLayout) }
        }
        if privateChannels != presentation.privateChannels {
            await replacePrivateChannels(presentation.privateChannels)
            guard generation == accountRefreshGeneration else { return }
        }
        // The rail layout lives in the settings blob, not in the gateway payload, so it is
        // read once per session rather than on every account refresh.
        if folderLayout == nil { await loadGuildFolders() }
        let settings: UserSettings?
        if let projected = presentation.userSettings {
            settings = projected
        } else {
            settings = await service.userSettings()
        }
        if let settings, accountRefreshGeneration == generation { userSettings = settings }
        await refreshMenuState()
        await refreshRelationships()
        await refreshUserNotes()
        await refreshReadStates(ids: Set(privateChannels.map(\.id)))
        await refreshDMCalls()
        let ids = Set(timelines.values.flatMap { $0.messages.map { $0.author.id } })
        let users = await service.knownUsers(ids: Array(ids))
        guard accountRefreshGeneration == generation else { return }
        let byID = Dictionary(uniqueKeysWithValues: users.map { ($0.id, $0) })
        liveAuthors = byID
        for timeline in timelines.values { timeline.updateUsers(byID) }
        await refreshMembers()
    }

    /// Coalesce each batch into one local read per projection.
    public func refreshAccountChanges(ids: Set<Snowflake>, all: Bool, privateChanged: Bool, broad: Bool, callsChanged: Bool = false) async {
        guard !isRetired else { return }
        if broad {
            // Gateway guild updates (account/guild invalidation) can carry role and
            // server-settings changes, so those caches reload on next read.
            rolesByGuild = [:]
            guildSettingsByGuild = [:]
            await refreshAccount()
            if callsChanged { await refreshDMCalls() }
            return
        }
        accountRefreshGeneration += 1
        let generation = accountRefreshGeneration
        // Intersect the changed ids first: only users the account can actually see
        // (the index, live authors, DM recipients, the signed-in user) are refetched,
        // so a presence tick for one author never rescans every timeline and member
        // list, and ids nobody can see cost no read at all.
        var candidates = Set(knownUserIndex.keys)
        candidates.formUnion(liveAuthors.keys)
        candidates.formUnion(privateChannels.flatMap { $0.recipients.map(\.id) })
        if let id = currentUser?.id { candidates.insert(id) }
        let changed = all ? candidates : ids.intersection(candidates)
        let users = changed.isEmpty ? [] : await service.knownUsers(ids: Array(changed))
        guard generation == accountRefreshGeneration else { return }
        let byID = Dictionary(users.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        if let id = currentUser?.id, let user = byID[id], user != currentUser { currentUser = user }
        liveAuthors.merge(byID) { _, new in new }
        for timeline in timelines.values where timeline.messages.contains(where: { byID[$0.author.id] != nil }) {
            timeline.updateUsers(byID)
        }
        for guild in Array(membersByGuild.keys) {
            guard var members = membersByGuild[guild] else { continue }
            var touched = false
            for index in members.indices {
                if let user = byID[members[index].user.id], members[index].user != user {
                    members[index].user = user
                    touched = true
                }
            }
            if touched { membersByGuild[guild] = members }
        }
        if var presentation = memberPresentation {
            var presentationChanged = false
            for index in presentation.members.indices {
                if let user = byID[presentation.members[index].id], presentation.members[index].user != user {
                    presentation.members[index].user = user
                    presentationChanged = true
                }
            }
            if presentationChanged { memberPresentation = presentation }
        }
        for index in privateChannels.indices {
            let updated = privateChannels[index].recipients.map { byID[$0.id] ?? $0 }
            if updated != privateChannels[index].recipients { privateChannels[index].recipients = updated }
        }
        if privateChanged {
            let channels = try? await service.privateChannels()
            guard generation == accountRefreshGeneration else { return }
            if let channels {
                await replacePrivateChannels(channels)
                guard generation == accountRefreshGeneration else { return }
                await refreshReadStates(ids: Set(channels.map(\.id)))
            }
            await refreshRelationships()
        }
        rebuildKnownUserIndex()
        // DM calls are refetched only when the gateway said they changed.
        if callsChanged { await refreshDMCalls() }
    }

    private func replacePrivateChannels(_ channels: [PrivateChannel]) async {
        let previous = selectedPrivateChannel
        privateChannels = channels
        if let previous, previous.isGroup, !channels.contains(where: { $0.id == previous.id }) {
            await selectFriends()
        }
    }

    @ObservationIgnored private var dmCallRead: UInt64 = 0

    /// Reads the live direct-message calls. A private call has no guild, so its roster and
    /// its ringing list arrive only through the call event.
    public func refreshDMCalls() async {
        guard !isRetired, let me = currentUser?.id else { return }
        dmCallRead &+= 1
        let read = dmCallRead, session = resetGeneration
        var calls = await service.dmCalls()
        guard !isRetired, session == resetGeneration, read == dmCallRead, currentUser?.id == me else { return }

        // A decline is local immediately. A repeated snapshot can still list us until
        // the gateway catches up. Keep other members of a group ringing.
        if !voice.dismissedIncomingRings.isEmpty {
            voice.dismissedIncomingRings = voice.dismissedIncomingRings.filter { id in
                calls.contains { $0.channelID == id && !$0.unavailable && $0.isRinging(me) }
            }
        }
        for index in calls.indices where voice.dismissedIncomingRings.contains(calls[index].channelID) {
            calls[index].ringing.removeAll { $0 == me }
        }
        if let pending = voice.pendingSwitch, pending.guild == 0, let old = dmCall(channel: pending.channel) {
            let next = calls.first { $0.channelID == pending.channel }
            if next?.unavailable != false || (old.isRinging(me) && next?.isRinging(me) != true) {
                voice.cancelSwitch()
            }
        }
        for id in ringingChannels.union(ringWrites.keys) {
            let next = calls.first { $0.channelID == id }
            let ended = next == nil && dmCall(channel: id) != nil
            let stopped = next?.ringing.isEmpty == true && dmCall(channel: id)?.ringing.isEmpty == false
            guard ended || stopped || next?.unavailable == true else { continue }
            ringingChannels.remove(id)
            // A gateway update can beat the REST response for the very same ring.
            if let write = ringWrites[id], case .ring = write.action { write.task.cancel() }
        }
        if calls != dmCalls { dmCalls = calls }
        syncIncomingCallAlert()
    }

    /// Keeps incoming call ringtone and background desktop notifications in sync at the
    /// session level so Menu Bar mode with all windows closed still rings and alerts.
    func syncIncomingCallAlert() {
        guard ownsSessionServices, !isRetired else { return }
        let activeIncoming = incomingCallChannel
        let shouldRing = activeIncoming.map { ringsAloud($0.id) } ?? false
        DiscordSound.incomingCall.setRinging(shouldRing, for: incomingRingOwner)
        let activeIDs = Set(dmCalls.filter { isIncomingCall($0) }.map(\.channelID))
        notifiedIncomingCallIDs.formIntersection(activeIDs)
        if let channel = activeIncoming, shouldRing, notifiedIncomingCallIDs.insert(channel.id).inserted {
            NotificationService.shared.postIncomingCall(
                channel: channel.id,
                name: channel.displayName,
                account: currentUser?.id
            )
        }
    }

    /// The newest projected presence for a message author. Rows keep the author they were
    /// drawn with; a presence-only change does not redraw them, so the profile card reads here.
    public func liveAuthor(_ id: Snowflake) -> User? { liveAuthors[id] }

    /// Re-reads the member list after its slots changed. One read runs at a time; changes
    /// that arrive meanwhile collapse into one more read.
    public func handleMemberListChanged(guild: Snowflake) async {
        guard case .guild(let selected) = scope, selected == guild else { return }
        if memberListRefreshRunning { memberListRefreshPending = true; return }
        memberListRefreshRunning = true
        defer { memberListRefreshRunning = false }
        repeat {
            memberListRefreshPending = false
            await refreshMembers()
        } while memberListRefreshPending
    }

    public func dmCall(channel: Snowflake) -> DiscordCall? {
        dmCalls.first { $0.channelID == channel }
    }

    /// Called when the member list is scrolled to its end.
    public func requestMoreMembers(retry: Bool = false) async {
        guard case .guild = scope else { return }
        await service.requestMoreMembers(retry: retry)
        await refreshMembers()
    }

    public func refreshMembers() async {
        guard case .guild(let guild) = scope, let channel = selectedChannelID else {
            memberPresentation = nil; memberLoadError = nil
            return
        }
        let generation = selectionGeneration
        do {
            let presentation = try await service.memberPresentation(guild: guild, channel: channel)
            guard selectionGeneration == generation, selectedChannelID == channel else { return }
            memberPresentation = presentation
            membersByGuild[guild] = presentation.members
            rebuildKnownUserIndex()
            memberLoadError = nil
        } catch {
            guard selectionGeneration == generation else { return }
            memberLoadError = ServiceErrorMessage.text(error)
        }
    }

    /// Requests the complete opcode-8 member directory once per guild per session.
    private func requestMemberSync(guild: Snowflake) async {
        guard !memberSyncRequests.contains(guild) else { return }
        memberSyncRequests.insert(guild)
        do { try await service.requestMembers(guild: guild) }
        catch { memberSyncRequests.remove(guild) }
    }

    /// Chunk completion refreshes the inspector from the merged account projection.
    public func handleMembersChanged(guild: Snowflake, complete: Bool) async {
        guard complete else { return }
        guard case .guild(let selected) = scope, selected == guild else { return }
        await refreshMembers()
    }

    // MARK: Lookups

    public var allGuilds: [Guild] { guildNodes.flatMap(\.allGuilds) }

    public func guild(_ id: Snowflake) -> Guild? { allGuilds.first { $0.id == id } }

    /// The guild that owns one channel, so a voice-scoped panel can load that guild's sounds.
    public func guild(owningChannel channel: Snowflake) -> Snowflake? {
        channelsByGuild.first { $0.value.contains { $0.id == channel } }?.key ?? threads[channel]?.guildID
    }

    public var selectedGuild: Guild? {
        if case .guild(let id) = scope { guild(id) } else { nil }
    }

    public var selectedChannel: Channel? {
        guard case .guild(let gid) = scope, let id = selectedChannelID else { return nil }
        return channelsByGuild[gid]?.first { $0.id == id } ?? threads[id].flatMap { $0.guildID == gid ? $0 : nil }
    }

    public var selectedPrivateChannel: PrivateChannel? {
        guard case .home = scope, let id = selectedChannelID else { return nil }
        return privateChannels.first { $0.id == id }
    }

    public var currentMembers: [Member] {
        switch scope {
        case .guild(let id): return membersByGuild[id] ?? []
        case .home:
            guard let dm = selectedPrivateChannel else { return [] }
            return (dm.recipients + [currentUser].compactMap { $0 }).map { Member(user: $0, roles: []) }
        }
    }

    public func member(_ userID: Snowflake) -> Member? {
        currentMembers.first { $0.user.id == userID }
    }

    /// Best-effort lookup for a user outside the current scope, used by the inbox
    /// where the author may belong to another guild or a DM.
    public func knownUser(_ userID: Snowflake) -> User? {
        if let own = currentUser, own.id == userID { return own }
        if let user = knownUserIndex[userID] { return user }
        return liveAuthors[userID]
    }

    /// Rebuilds the `[Snowflake: User]` index from the member lists, DM recipients and
    /// live authors, so `knownUser` is a dictionary hit instead of a scan per row.
    /// Called wherever members or users are refreshed.
    func rebuildKnownUserIndex() {
        var index: [Snowflake: User] = [:]
        for members in membersByGuild.values {
            for member in members { index[member.user.id] = member.user }
        }
        for channel in privateChannels {
            for recipient in channel.recipients { index[recipient.id] = recipient }
        }
        for (id, user) in liveAuthors { index[id] = user }
        if let currentUser { index[currentUser.id] = currentUser }
        knownUserIndex = index
    }

    /// Channels the composer can mention: the selected guild's channels plus its loaded threads.
    public var mentionableChannels: [Channel] {
        guard case .guild(let gid) = scope else { return [] }
        return (channelsByGuild[gid] ?? []) + threads.values.filter { $0.guildID == gid }
    }

    /// Roles the composer can mention in the selected guild, highest position first.
    public var mentionableRoles: [Role] {
        guard case .guild(let gid) = scope else { return [] }
        return rolesByGuild[gid] ?? []
    }

    /// The name a mention is shown with, or nil when this account does not know the user, role or channel.
    func mentionRef(_ kind: MentionRef.Kind, _ id: Snowflake) -> MentionRef? {
        switch kind {
        case .user:
            (member(id)?.displayName ?? knownUser(id)?.displayName).map { MentionRef(kind: .user, id: id, name: $0) }
        case .role:
            mentionableRoles.first { $0.id == id }.map { MentionRef(kind: .role, id: id, name: $0.name, color: $0.color) }
        case .channel:
            (mentionableChannels.first { $0.id == id } ?? channelsByGuild.values.lazy.flatMap { $0 }.first { $0.id == id })
                .map { MentionRef(kind: .channel, id: id, name: $0.name) }
        }
    }

    /// The guild-scoped choices a message's select menus resolve from. Discord sends no
    /// options for the user, role, mentionable and channel kinds, so the client builds them
    /// from the guild it already has loaded. A DM has no guild, so every list is empty.
    public func selectOptions(guild: Snowflake?) -> MessageSelectOptions {
        guard let guild, guild != 0 else { return .none }
        // Touch every input so a caller's body still observes them, then serve the cache.
        let sourceMembers = membersByGuild[guild] ?? []
        _ = rolesByGuild[guild]
        _ = channelsByGuild[guild]
        if let cached = selectOptionsCache[guild] { return cached }
        let members = sourceMembers.map { member in
            MessageSelectOption(label: member.user.displayName,
                                description: member.user.username.isEmpty ? nil : member.user.username,
                                value: String(member.user.id))
        }
        let roles = (rolesByGuild[guild] ?? []).filter { $0.id != guild }.map { role in
            MessageSelectOption(label: role.name, value: String(role.id))
        }
        let channels = (channelsByGuild[guild] ?? [])
            .filter { $0.kind != .category }
            .map { channel in
                MessageSelectOption(label: "#\(channel.name)", value: String(channel.id))
            }
        let options = MessageSelectOptions(members: members, roles: roles, channels: channels)
        selectOptionsCache[guild] = options
        return options
    }

    /// Loads one guild's role list once. A failure leaves it unloaded so the next
    /// selection retries instead of caching an empty list.
    public func loadRoles(guild: Snowflake, forceReload: Bool = false) async {
        if !forceReload, rolesByGuild[guild] != nil { return }
        guard let roles = try? await service.guildRoles(guild: guild) else { return }
        rolesByGuild[guild] = roles.sorted { $0.position > $1.position }
    }

    /// Drops one guild's cached roles, so the next read refetches. Called after every
    /// role mutation and when gateway guild updates invalidate the list.
    public func invalidateRoles(guild: Snowflake) {
        rolesByGuild[guild] = nil
    }

    /// Refetches one guild's roles into the cache. The Roles sheet calls this after a
    /// create, edit, delete or reorder so the cache never serves the pre-edit list.
    public func refreshRoles(guild: Snowflake) async {
        await loadRoles(guild: guild, forceReload: true)
    }

    /// The cached roles for one guild, or nil when never loaded.
    public func cachedRoles(guild: Snowflake) -> [Role]? { rolesByGuild[guild] }

    /// Roles a member can be given: everything except @everyone, which carries the guild
    /// ID, and integration-managed roles. Reads the cache `loadRoles` fills, so opening
    /// the member menu never refetches.
    public func assignableRoles(guild: Snowflake) -> [Role] {
        (rolesByGuild[guild] ?? []).filter { $0.id != guild && !$0.isManaged && canAssign($0, in: guild) }
    }

    /// Roles an AutoModeration rule can exempt: everything except @everyone, which carries
    /// the guild ID and is not a member.
    public func exemptableRoles(guild: Snowflake) -> [Role] {
        (rolesByGuild[guild] ?? []).filter { $0.id != guild }
    }

    // MARK: Server folders

    public func presentFolderEditor(_ request: GuildFolderEditorRequest) {
        folderEditor = request
    }

    public func dismissFolderEditor() {
        folderEditor = nil
    }

    /// Commit whatever the editor sheet holds: a new folder, or a rename and recolour.
    public func commitFolderEditor(_ request: GuildFolderEditorRequest) async {
        folderEditor = nil
        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch request.mode {
        case .create(let guilds):
            await createGuildFolder(name: name, guilds: guilds, color: request.color)
        case .edit(let folder):
            await editRail { layout in
                let renamed = layout.rename(folder: folder, to: name)
                let recolored = layout.recolor(folder: folder, to: request.color)
                return renamed || recolored
            }
        }
    }

    /// Reads the rail layout from the settings blob and rebuilds the rail from it. A
    /// failure leaves the account projection's order in place and surfaces through
    /// `folderError`.
    public func loadGuildFolders() async {
        // Startup asks from bootstrap and from the first account refresh; overlapping
        // calls share one settings-blob read instead of firing it two or three times.
        if let guildFoldersLoad { await guildFoldersLoad.value; return }
        let reset = resetGeneration
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let layout = try await self.service.guildFolders()
                guard reset == self.resetGeneration else { return }
                self.folderError = nil
                self.apply(folderLayout: layout)
            } catch {
                guard reset == self.resetGeneration else { return }
                self.folderError = ServiceErrorMessage.text(error)
            }
        }
        guildFoldersLoad = task
        await task.value
        if guildFoldersLoad == task { guildFoldersLoad = nil }
    }
    @ObservationIgnored private var guildFoldersLoad: Task<Void, Never>?

    /// Saves an edited layout. The edit is applied optimistically so the rail responds at
    /// once, then replaced by what Discord confirmed; a refused save restores the layout
    /// the rail had before.
    public func saveGuildFolders(_ layout: GuildFolderLayout) async {
        guard let base = folderLayout else {
            folderError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        let previous = base
        apply(folderLayout: layout)
        isSavingFolders = true
        defer { isSavingFolders = false }
        do {
            let saved = try await service.saveGuildFolders(base: base, folders: layout.folders)
            folderError = nil
            apply(folderLayout: saved)
        } catch {
            folderError = ServiceErrorMessage.text(error)
            // Restore only when nothing newer replaced the optimistic layout meanwhile.
            if folderLayout == layout { apply(folderLayout: previous) }
        }
    }

    /// Reads the account's messaging privacy from the settings blob. A failure leaves the
    /// last known shape in place and surfaces through `privacyError`.
    public func loadPrivacySettings() async {
        do {
            let settings = try await service.privacySettings()
            privacyError = nil
            privacySettings = settings
        } catch {
            privacyError = ServiceErrorMessage.text(error)
        }
    }

    /// Saves the two messaging-privacy facts the settings blob owns. The edit is applied
    /// optimistically, then replaced by what Discord confirmed; a refused save restores
    /// the shape the pane had before.
    public func savePrivacySettings(filterRequests: Bool?, unfilteredGuilds: [Snowflake]) async {
        guard let base = privacySettings else {
            privacyError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        let previous = base
        let optimistic = PrivacySettings(filterRequests: filterRequests,
                                         unfilteredGuilds: unfilteredGuilds,
                                         version: base.version)
        privacySettings = optimistic
        isSavingPrivacy = true
        defer { isSavingPrivacy = false }
        do {
            let saved = try await service.savePrivacySettings(
                base: base, filterRequests: filterRequests, unfilteredGuilds: unfilteredGuilds)
            privacyError = nil
            privacySettings = saved
        } catch {
            privacyError = ServiceErrorMessage.text(error)
            if privacySettings == optimistic { privacySettings = previous }
        }
    }

    /// Reads the account's voice idle timeout from the settings blob. A failure leaves the
    /// last known shape in place and surfaces through `voiceSettingsError`.
    public func loadVoiceSettings() async {
        do {
            let settings = try await service.voiceSettings()
            voiceSettingsError = nil
            voiceSettings = settings
        } catch {
            voiceSettingsError = ServiceErrorMessage.text(error)
        }
    }

    /// Saves the voice idle timeout. The edit is applied optimistically, then replaced by
    /// what Discord confirmed; a refused save restores the shape the pane had before.
    public func saveVoiceIdleTimeout(_ seconds: UInt32) async {
        guard let base = voiceSettings else {
            voiceSettingsError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        let previous = base
        let optimistic = VoiceSettings(idleTimeout: seconds, version: base.version)
        voiceSettings = optimistic
        isSavingVoiceSettings = true
        defer { isSavingVoiceSettings = false }
        do {
            let saved = try await service.saveVoiceIdleTimeout(base: base.idleTimeout,
                                                               seconds: seconds)
            voiceSettingsError = nil
            voiceSettings = saved
        } catch {
            voiceSettingsError = ServiceErrorMessage.text(error)
            if voiceSettings == optimistic { voiceSettings = previous }
        }
    }

    /// Reads the account's emoji rankings. A failure leaves the last known ranking in place
    /// and is not surfaced: the picker simply shows no frequently-used category.
    public func loadEmojiFrecency() async {
        guard let ranking = try? await service.emojiFrecency() else { return }
        emojiFrecency = ranking
    }

    /// Records one use of `key` and folds the confirmed ranking back in. A failure is
    /// ignored, because a ranking that did not save must not interrupt sending a message.
    public func recordEmojiUse(_ key: String, reaction: Bool) async {
        guard let ranking = try? await service.recordEmojiUse(key: key, reaction: reaction)
        else { return }
        emojiFrecency = ranking
    }

    /// Create a folder holding `guilds`, named and coloured as given.
    public func createGuildFolder(name: String, guilds: [Snowflake], color: UInt32?) async {
        await editRail { $0.createFolder(name: name, guilds: guilds, color: color) != nil }
    }

    public func renameGuildFolder(_ folder: Snowflake, to name: String) async {
        await editRail { $0.rename(folder: folder, to: name) }
    }

    public func recolorGuildFolder(_ folder: Snowflake, color: UInt32?) async {
        await editRail { $0.recolor(folder: folder, to: color) }
    }

    /// Dissolve a folder, leaving its servers standalone in the same place.
    public func dissolveGuildFolder(_ folder: Snowflake) async {
        await editRail { $0.dissolve(folder: folder) }
    }

    /// Put a server into a folder, or into a new one when `folder` is nil.
    public func moveGuild(_ guild: Snowflake, intoFolder folder: Snowflake?) async {
        await editRail { $0.move(guild: guild, into: folder) != nil }
    }

    /// Take a server out of its folder, leaving it standalone in the same place.
    public func removeGuildFromFolder(_ guild: Snowflake) async {
        await editRail { $0.remove(guild: guild) }
    }

    /// Move one rail entry to a new index.
    public func moveGuildEntry(key: String, to index: Int) async {
        await editRail { $0.moveEntry(key: key, to: index) }
    }

    /// Applies one drag on the rail.
    func dropOnRail(_ item: RailDragItem, on target: RailDropTarget) async {
        await editRail { $0.drop(item, on: target) }
    }

    /// Every rail edit goes through here. The rail moves at once, then the edit is replayed
    /// on a fresh read, because Discord refuses a save built on a layout another device has
    /// since changed. A failure is shown instead of leaving the rail silently unchanged.
    private func editRail(_ edit: (inout GuildFolderLayout) -> Bool) async {
        guard !isSavingFolders else { return }
        if let folderLayout {
            var preview = placingEveryGuild(folderLayout)
            if edit(&preview) { draw(rail: preview) }
        }
        isSavingFolders = true
        defer { isSavingFolders = false }
        let reset = resetGeneration
        do {
            let fresh = try await service.guildFolders()
            guard reset == resetGeneration else { return }
            folderError = nil
            apply(folderLayout: fresh)
            var next = placingEveryGuild(fresh)
            if edit(&next) { await saveGuildFolders(next) }
        } catch {
            guard reset == resetGeneration else { return }
            folderError = ServiceErrorMessage.text(error)
            if let folderLayout { draw(rail: folderLayout) }
        }
        if let folderError { loadError = folderError }
    }

    /// A server the stored layout does not mention is drawn at the end, so an edit has to
    /// give it that place before it can be moved.
    private func placingEveryGuild(_ layout: GuildFolderLayout) -> GuildFolderLayout {
        var layout = layout
        let placed = Set(layout.guildIDs)
        layout.folders += allGuilds.filter { !placed.contains($0.id) }
            .map { GuildFolderEntry(guildIDs: [$0.id]) }
        return layout
    }

    private func apply(folderLayout layout: GuildFolderLayout) {
        folderLayout = layout
        draw(rail: layout)
    }

    /// Rebuild the rail from a layout, keeping the guilds the account already knows. A
    /// guild the layout does not place keeps its place at the end, so a stale layout can
    /// never hide a server.
    private func draw(rail layout: GuildFolderLayout) {
        let known = Dictionary(uniqueKeysWithValues: allGuilds.map { ($0.id, $0) })
        var seen: Set<Snowflake> = []
        var nodes: [GuildNode] = []
        for entry in layout.folders {
            let guilds = entry.guildIDs.compactMap { id -> Guild? in
                guard !seen.contains(id), let guild = known[id] else { return nil }
                seen.insert(id)
                return guild
            }
            guard !guilds.isEmpty else { continue }
            if let id = entry.id {
                nodes.append(.folder(GuildFolder(
                    id: id,
                    name: entry.name ?? guilds.map(\.name).joined(separator: ", "),
                    hue: 0,
                    guilds: guilds,
                    color: entry.color
                )))
            } else {
                nodes += guilds.map(GuildNode.guild)
            }
        }
        nodes += allGuilds.filter { !seen.contains($0.id) }.map(GuildNode.guild)
        guildNodes = nodes
    }

    /// Reads one channel's webhooks and caches them. The sheet calls this on every open,
    /// so a webhook created elsewhere shows up instead of a stale list.
    public func loadWebhooks(channel: Snowflake) async {        guard channel != 0 else {
            webhookError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingWebhooks = true
        defer { isLoadingWebhooks = false }
        do {
            webhooksByChannel[channel] = try await service.channelWebhooks(channel: channel)
            webhookError = nil
        } catch {
            webhookError = ServiceErrorMessage.text(error)
        }
    }

    /// Creates one webhook and folds it into the cache. A failure surfaces through
    /// `webhookError` and leaves the cached list untouched.
    public func createWebhook(channel: Snowflake, name: String, avatar: String?) async {
        guard channel != 0, !name.isEmpty else {
            webhookError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingWebhooks = true
        defer { isLoadingWebhooks = false }
        do {
            let webhook = try await service.createChannelWebhook(channel: channel, name: name, avatar: avatar)
            webhookError = nil
            webhooksByChannel[channel, default: []].append(webhook)
        } catch {
            webhookError = ServiceErrorMessage.text(error)
        }
    }

    /// Deletes one webhook. A failure surfaces through `webhookError` and leaves the
    /// cached list untouched.
    public func deleteWebhook(_ webhook: Snowflake, channel: Snowflake) async {
        guard webhook != 0, channel != 0 else {
            webhookError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingWebhooks = true
        defer { isLoadingWebhooks = false }
        do {
            try await service.deleteWebhook(webhook)
            webhookError = nil
            webhooksByChannel[channel]?.removeAll { $0.id == webhook }
        } catch {
            webhookError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads one guild's webhooks across all its channels and caches them. The sheet calls
    /// this on every open, so a webhook created elsewhere shows up instead of a stale list.
    public func loadGuildWebhooks(guild: Snowflake) async {
        guard guild != 0 else {
            webhookError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingWebhooks = true
        defer { isLoadingWebhooks = false }
        do {
            guildWebhooksByGuild[guild] = try await service.guildWebhooks(guild: guild)
            webhookError = nil
        } catch {
            webhookError = ServiceErrorMessage.text(error)
        }
    }

    /// Renames a webhook, moves it to another channel, or replaces its avatar. The guild
    /// list is refolded from the response, and the per-channel caches are dropped because
    /// a move invalidates both the old and the new channel's list.
    public func modifyWebhook(_ webhook: Snowflake, guild: Snowflake, name: String?,
                              channel: Snowflake?, avatar: String?) async {
        guard webhook != 0, guild != 0 else {
            webhookError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingWebhooks = true
        defer { isLoadingWebhooks = false }
        do {
            let updated = try await service.modifyWebhook(webhook, name: name, channel: channel,
                                                          avatar: avatar)
            webhookError = nil
            if var list = guildWebhooksByGuild[guild],
               let index = list.firstIndex(where: { $0.id == webhook }) {
                list[index] = updated
                guildWebhooksByGuild[guild] = list
            }
            webhooksByChannel.removeAll()
        } catch {
            webhookError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads one guild's AutoModeration rules and caches them. The sheet calls this on every
    /// open, so a rule changed elsewhere shows up instead of a stale list.
    public func loadAutoModRules(guild: Snowflake) async {
        guard guild != 0 else {
            autoModError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            autoModRulesByGuild[guild] = try await service.automodRules(guild: guild)
            autoModError = nil
        } catch {
            autoModError = ServiceErrorMessage.text(error)
        }
    }

    /// Creates one rule and folds it into the cache. A failure surfaces through
    /// `autoModError` and leaves the cached list untouched.
    public func createAutoModRule(_ draft: AutoModRuleDraft, guild: Snowflake) async {
        guard guild != 0 else {
            autoModError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            let rule = try await service.createAutoModRule(draft, guild: guild)
            autoModError = nil
            autoModRulesByGuild[guild, default: []].append(rule)
        } catch {
            autoModError = ServiceErrorMessage.text(error)
        }
    }

    public func setAutoModRuleEnabled(_ rule: Snowflake, enabled: Bool) async {
        await modifyAutoModRule(rule, enabled: enabled, name: nil)
    }

    public func renameAutoModRule(_ rule: Snowflake, name: String) async {
        await modifyAutoModRule(rule, enabled: nil, name: name)
    }

    public func deleteAutoModRule(_ rule: Snowflake) async {
        guard let guild = autoModGuild(owning: rule) else {
            autoModError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            try await service.deleteAutomodRule(guild: guild, rule: rule)
            autoModError = nil
            autoModRulesByGuild[guild]?.removeAll { $0.id == rule }
        } catch {
            autoModError = ServiceErrorMessage.text(error)
        }
    }

    private func modifyAutoModRule(_ rule: Snowflake, enabled: Bool?, name: String?) async {
        guard let guild = autoModGuild(owning: rule) else {
            autoModError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            let updated = try await service.modifyAutomodRule(guild: guild, rule: rule, enabled: enabled, name: name)
            autoModError = nil
            guard var list = autoModRulesByGuild[guild] else { return }
            if let index = list.firstIndex(where: { $0.id == updated.id }) { list[index] = updated }
            else { list.append(updated) }
            autoModRulesByGuild[guild] = list
        } catch {
            autoModError = ServiceErrorMessage.text(error)
        }
    }

    /// The guild whose cached rule list holds `rule`, so a mutation targets the guild the
    /// sheet was opened for even after the sidebar scope moved on.
    private func autoModGuild(owning rule: Snowflake) -> Snowflake? {
        autoModRulesByGuild.first { $0.value.contains { $0.id == rule } }?.key
    }

    /// Reads one guild's scheduled events and caches them. The sheet calls this on every
    /// open, so an event changed elsewhere shows up instead of a stale list.
    public func loadScheduledEvents(guild: Snowflake) async {
        guard guild != 0 else {
            scheduledEventError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            scheduledEventsByGuild[guild] = try await service.scheduledEvents(guild: guild)
            scheduledEventError = nil
        } catch {
            scheduledEventError = ServiceErrorMessage.text(error)
        }
    }

    public func createScheduledEvent(_ guild: Snowflake, draft: ScheduledEventDraft) async {
        guard guild != 0 else {
            scheduledEventError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            let event = try await service.createScheduledEvent(guild: guild, draft: draft)
            scheduledEventError = nil
            guard var list = scheduledEventsByGuild[guild] else { return }
            list.append(event)
            scheduledEventsByGuild[guild] = list
        } catch {
            scheduledEventError = ServiceErrorMessage.text(error)
        }
    }

    public func modifyScheduledEvent(_ event: Snowflake, draft: ScheduledEventDraft) async {
        guard let guild = scheduledEventGuild(owning: event) else {
            scheduledEventError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            let updated = try await service.modifyScheduledEvent(guild: guild, event: event, draft: draft)
            scheduledEventError = nil
            guard var list = scheduledEventsByGuild[guild] else { return }
            if let index = list.firstIndex(where: { $0.id == updated.id }) { list[index] = updated }
            else { list.append(updated) }
            scheduledEventsByGuild[guild] = list
        } catch {
            scheduledEventError = ServiceErrorMessage.text(error)
        }
    }

    public func deleteScheduledEvent(_ event: Snowflake) async {
        guard let guild = scheduledEventGuild(owning: event) else {
            scheduledEventError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            try await service.deleteScheduledEvent(guild: guild, event: event)
            scheduledEventError = nil
            scheduledEventsByGuild[guild]?.removeAll { $0.id == event }
        } catch {
            scheduledEventError = ServiceErrorMessage.text(error)
        }
    }

    /// The guild whose cached event list holds `event`, so a mutation targets the guild the
    /// sheet was opened for even after the sidebar scope moved on.
    private func scheduledEventGuild(owning event: Snowflake) -> Snowflake? {
        scheduledEventsByGuild.first { $0.value.contains { $0.id == event } }?.key
    }

    /// Cancels one occurrence of a recurring event, or moves it to a new time. The cached
    /// event is updated from the answer so the sheet shows the new exception immediately.
    @discardableResult
    public func createScheduledEventException(_ event: Snowflake, start: Date?, end: Date?,
                                              isCanceled: Bool) async -> Bool {
        guard let guild = scheduledEventGuild(owning: event) else {
            scheduledEventError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        do {
            let exception = try await service.createScheduledEventException(
                guild: guild, event: event, start: start, end: end, isCanceled: isCanceled)
            scheduledEventError = nil
            appendException(exception, to: event, guild: guild)
            return true
        } catch {
            scheduledEventError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Drops one exception, which puts the occurrence back on its original schedule.
    @discardableResult
    public func deleteScheduledEventException(_ event: Snowflake, exception: Snowflake) async -> Bool {
        guard let guild = scheduledEventGuild(owning: event) else {
            scheduledEventError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        do {
            try await service.deleteScheduledEventException(guild: guild, event: event, exception: exception)
            scheduledEventError = nil
            guard var list = scheduledEventsByGuild[guild],
                  let index = list.firstIndex(where: { $0.id == event }) else { return true }
            list[index].exceptions.removeAll { $0.eventID == exception }
            scheduledEventsByGuild[guild] = list
            return true
        } catch {
            scheduledEventError = ServiceErrorMessage.text(error)
            return false
        }
    }

    private func appendException(_ exception: ScheduledEventException, to event: Snowflake,
                                 guild: Snowflake) {
        guard var list = scheduledEventsByGuild[guild],
              let index = list.firstIndex(where: { $0.id == event }) else { return }
        list[index].exceptions.append(exception)
        scheduledEventsByGuild[guild] = list
    }

    /// A gateway event says the guild's events changed, so a cached list is stale. The list
    /// is re-read rather than patched, because the event names no field that changed.
    public func handleScheduledEventsChanged(guild: Snowflake) async {
        guard scheduledEventsByGuild[guild] != nil else { return }
        await loadScheduledEvents(guild: guild)
    }

    /// Reads one guild's welcome screen and caches it. The sheet calls this on every open,
    /// so a screen changed elsewhere shows up instead of a stale copy.
    public func loadWelcomeScreen(guild: Snowflake) async {
        guard guild != 0 else {
            welcomeScreenError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            welcomeScreensByGuild[guild] = try await service.welcomeScreen(guild: guild)
            welcomeScreenError = nil
        } catch {
            welcomeScreenError = ServiceErrorMessage.text(error)
        }
    }

    /// Replaces one guild's welcome screen. A screen the core would reject is refused here,
    /// so an invalid update never reaches the network.
    public func saveWelcomeScreen(_ guild: Snowflake, description: String?, channels: [WelcomeChannel], enabled: Bool) async {
        guard guild != 0 else {
            welcomeScreenError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        let draft = WelcomeScreen(guildID: guild, description: description, channels: channels)
        if let failure = draft.validationFailure {
            welcomeScreenError = failure.message
            return
        }
        do {
            welcomeScreensByGuild[guild] = try await service.modifyWelcomeScreen(
                guild: guild, description: description, channels: channels, enabled: enabled)
            welcomeScreenError = nil
        } catch {
            welcomeScreenError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads the guild's discovery metadata and whether it is eligible to be listed, and
    /// caches both. The sheet calls this on every open, so a change made elsewhere shows up.
    public func guildDiscovery(for guild: Snowflake) async {
        guard guild != 0 else {
            discoveryError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            let discovery = try await service.guildDiscovery(guild: guild)
            let eligible = try await service.guildDiscoveryValid(guild: guild)
            guildDiscoveryByGuild[guild] = discovery
            guildDiscoveryEligibility[guild] = eligible
            discoveryError = nil
        } catch {
            discoveryError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads whether the guild satisfies the listing requirements and caches the answer.
    public func guildDiscoveryValid(for guild: Snowflake) async {
        guard guild != 0 else {
            discoveryError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            guildDiscoveryEligibility[guild] = try await service.guildDiscoveryValid(guild: guild)
            discoveryError = nil
        } catch {
            discoveryError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads a guild's public preview and caches it. A guild that is not previewable is
    /// recorded as unavailable rather than left absent, so the sheet can say so.
    public func guildPreview(for guild: Snowflake) async {
        guard guild != 0 else {
            discoveryError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        guildPreviewLoading = guild
        defer { if guildPreviewLoading == guild { guildPreviewLoading = nil } }
        do {
            let preview = try await service.guildPreview(guild: guild)
            if let preview {
                guildPreviews[guild] = preview
                guildPreviewUnavailable.remove(guild)
            } else {
                guildPreviews[guild] = nil
                guildPreviewUnavailable.insert(guild)
            }
            discoveryError = nil
        } catch {
            discoveryError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads one guild's templates and caches them. The sheet calls this on every open, so a
    /// template changed elsewhere shows up instead of a stale list.
    public func guildTemplates(for guild: Snowflake) async {
        guard guild != 0 else {
            templateError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            guildTemplatesByGuild[guild] = try await service.guildTemplates(guild: guild)
            templateError = nil
        } catch {
            templateError = ServiceErrorMessage.text(error)
        }
    }

    /// The server settings the service already knows, or nil for a guild it has never seen.
    public func guildSettings(for guild: Snowflake, refresh: Bool = false) async -> GuildSettings? {
        if !refresh, let cached = guildSettingsByGuild[guild] { return cached }
        let settings = await service.guildSettings(guild: guild)
        if let settings { guildSettingsByGuild[guild] = settings }
        return settings
    }

    /// Writes only the supplied server settings and folds the answer into the cache.
    public func updateGuildSettings(_ patch: GuildSettingsPatch, guild: Snowflake) async -> Bool {
        guard !patch.isEmpty else {
            guildSettingsError = ServiceErrorMessage.text(DiscordServiceError.sendFailed("empty guild patch"))
            return false
        }
        isSavingGuildSettings = true
        defer { isSavingGuildSettings = false }
        do {
            let updated = try await service.modifyGuild(guild: guild, patch: patch)
            guildSettingsByGuild[guild] = updated
            guildSettingsError = nil
            // The rail shows the name, so a rename has to reach it without a refresh.
            if let index = guildNodes.firstIndex(where: { $0.id == guild }),
               case .guild(var node) = guildNodes[index] {
                node.name = updated.name
                node.iconURL = updated.iconURL
                guildNodes[index] = .guild(node)
            }
            return true
        } catch {
            guildSettingsError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// The guild's vanity invite, read once and cached. Nil when the read fails.
    public func vanityURL(for guild: Snowflake) async -> GuildVanityURL? {
        if let cached = vanityURLByGuild[guild] { return cached }
        do {
            let value = try await service.guildVanityURL(guild: guild)
            vanityURLByGuild[guild] = value
            vanityError = nil
            return value
        } catch {
            vanityError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Claims or replaces the guild's vanity code and folds the answer into the cache.
    public func updateVanityURL(code: String, guild: Snowflake) async -> Bool {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let error = GuildVanityValidation.codeError(code) {
            vanityError = error
            return false
        }
        isSavingVanity = true
        defer { isSavingVanity = false }
        do {
            vanityURLByGuild[guild] = try await service.modifyGuildVanityURL(guild: guild, code: code)
            vanityError = nil
            return true
        } catch {
            vanityError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Creates a guild from a template, folds it into the rail and selects it. The service
    /// reports only the new id, so the name comes from the form.
    @discardableResult
    public func createGuildFromTemplate(code: String, name: String, icon: String? = nil) async -> Snowflake? {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !name.isEmpty else {
            templateError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return nil
        }
        do {
            let guild = try await service.createGuildFromTemplate(code: code, name: name, icon: icon)
            templateError = nil
            if !allGuilds.contains(where: { $0.id == guild }) {
                guildNodes.append(.guild(Guild(id: guild, name: name, iconHue: 0)))
            }
            await select(scope: .guild(guild))
            return guild
        } catch {
            templateError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Creates a blank guild, folds it into the rail and selects it. The service reports only
    /// the new id, so the name comes from the form.
    @discardableResult
    public func createGuild(name: String, icon: String? = nil) async -> Snowflake? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...100).contains(name.count) else {
            templateError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return nil
        }
        do {
            let guild = try await service.createGuild(name: name, icon: icon)
            templateError = nil
            if !allGuilds.contains(where: { $0.id == guild }) {
                guildNodes.append(.guild(Guild(id: guild, name: name, iconHue: 0)))
            }
            await select(scope: .guild(guild))
            return guild
        } catch {
            templateError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Reads every invite that points at one channel and caches them. The sheet calls this
    /// on every open, so an invite revoked elsewhere disappears.
    public func loadChannelInvites(channel: Snowflake) async {
        guard channel != 0 else {
            inviteError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingInvites = true
        defer { isLoadingInvites = false }
        do {
            invitesByChannel[channel] = try await service.channelInvites(channel: channel)
            inviteError = nil
        } catch {
            inviteError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads every invite in one guild and caches them.
    public func loadGuildInvites(guild: Snowflake) async {
        guard guild != 0 else {
            inviteError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingInvites = true
        defer { isLoadingInvites = false }
        do {
            guildInvitesByGuild[guild] = try await service.guildInvites(guild: guild)
            inviteError = nil
        } catch {
            inviteError = ServiceErrorMessage.text(error)
        }
    }

    /// Creates one invite and folds it into the channel's cached list.
    @discardableResult
    public func createInvite(channel: Snowflake, maxAge: Int, maxUses: Int, temporary: Bool = false) async -> ChannelInvite? {
        guard channel != 0 else {
            inviteError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return nil
        }
        do {
            let invite = try await service.createChannelInvite(channel: channel, maxAge: maxAge,
                                                               maxUses: maxUses, temporary: temporary,
                                                               unique: true)
            invitesByChannel[channel, default: []].append(invite)
            inviteError = nil
            return invite
        } catch {
            inviteError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Revokes one invite and drops it from both caches.
    @discardableResult
    public func revokeInvite(_ code: String) async -> Bool {
        guard !code.isEmpty else {
            inviteError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        do {
            try await service.deleteInvite(code: code)
            for (channel, list) in invitesByChannel {
                invitesByChannel[channel] = list.filter { $0.code != code }
            }
            for (guild, list) in guildInvitesByGuild {
                guildInvitesByGuild[guild] = list.filter { $0.code != code }
            }
            inviteError = nil
            return true
        } catch {
            inviteError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Reads one guild's notification settings and caches them. The sheet calls this on
    /// every open, so a change made elsewhere shows up.
    public func loadGuildNotifications(guild: Snowflake) async {
        guard guild != 0 else {
            guildNotificationError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingGuildNotifications = true
        defer { isLoadingGuildNotifications = false }
        do {
            guildNotificationsByGuild[guild] = try await service.readGuildNotifications(guild: guild)
            guildNotificationError = nil
        } catch {
            guildNotificationError = ServiceErrorMessage.text(error)
        }
    }

    /// Writes only the supplied guild-wide fields and caches what the server returns.
    @discardableResult
    public func saveGuildNotifications(guild: Snowflake, level: UInt64? = nil, muted: Bool? = nil,
                                       muteWindow: ChannelMuteWindow? = nil,
                                       clearMuteWindow: Bool = false,
                                       suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil,
                                       mobilePush: Bool? = nil) async -> GuildNotificationSettings? {
        guard guild != 0 else {
            guildNotificationError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return nil
        }
        isLoadingGuildNotifications = true
        defer { isLoadingGuildNotifications = false }
        do {
            let settings = try await service.updateGuildNotifications(
                guild: guild, messageNotifications: level, muted: muted, muteWindow: muteWindow,
                clearMuteWindow: clearMuteWindow,
                suppressEveryone: suppressEveryone, suppressRoles: suppressRoles,
                mobilePush: mobilePush)
            guildNotificationsByGuild[guild] = settings
            guildNotificationError = nil
            return settings
        } catch {
            guildNotificationError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Mute the guild for `duration`, ending `duration.seconds` after `now`. Internal because
    /// `ChannelMuteDuration` is a view-level convenience, not part of the service surface.
    func muteGuild(_ guild: Snowflake, for duration: ChannelMuteDuration,
                   now: Date = Date()) async {
        await saveGuildNotifications(guild: guild, muted: true, muteWindow: duration.window(from: now))
    }

    /// Drop the guild's mute override, sending an explicit null window so a stored
    /// mute window is cleared rather than left behind.
    func unmuteGuild(_ guild: Snowflake) async {
        await saveGuildNotifications(guild: guild, muted: false, clearMuteWindow: true)
    }

    /// Reads the account's connected accounts. The settings pane calls this on every open,
    /// so a connection added elsewhere shows up.
    public func loadConnections() async {
        isLoadingConnections = true
        defer { isLoadingConnections = false }
        do {
            connections = try await service.userConnections()
            connectionError = nil
        } catch {
            connectionError = ServiceErrorMessage.text(error)
        }
    }

    /// Removes one connected account and drops it from the cache. A failure keeps the row,
    /// so the user can retry rather than wonder where it went.
    public func removeConnection(_ connection: AccountConnection) async {
        isLoadingConnections = true
        defer { isLoadingConnections = false }
        do {
            try await service.deleteUserConnection(kind: connection.kind, id: connection.id)
            connections.removeAll { $0.kind == connection.kind && $0.id == connection.id }
            connectionError = nil
        } catch {
            connectionError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads one guild's widget settings and its public payload, and caches both. The
    /// sheet calls this on every open, so a change made elsewhere shows up.
    public func loadWidget(guild: Snowflake) async {
        guard guild != 0 else {
            widgetError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            widgetSettingsByGuild[guild] = try await service.guildWidgetSettings(guild: guild)
            widgetError = nil
        } catch {
            widgetError = ServiceErrorMessage.text(error)
            return
        }
        // A disabled widget has no public payload, so the preview is cleared rather than
        // reported as a failure.
        guard widgetSettingsByGuild[guild]?.enabled == true else {
            widgetByGuild[guild] = nil
            return
        }
        do {
            widgetByGuild[guild] = try await service.guildWidget(guild: guild)
        } catch {
            widgetByGuild[guild] = nil
            widgetError = ServiceErrorMessage.text(error)
        }
    }

    /// Enables or disables the widget and picks its invite channel, then re-reads both the
    /// settings and the preview.
    @discardableResult
    public func saveWidget(guild: Snowflake, enabled: Bool, channel: Snowflake?) async -> Bool {
        guard guild != 0 else {
            widgetError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        do {
            widgetSettingsByGuild[guild] = try await service.modifyGuildWidget(guild: guild, enabled: enabled, channel: channel)
            widgetError = nil
        } catch {
            widgetError = ServiceErrorMessage.text(error)
            return false
        }
        await loadWidget(guild: guild)
        return true
    }

    /// Reads one guild's onboarding configuration and caches it. The sheet calls this on
    /// every open, so a configuration changed elsewhere shows up instead of a stale copy.
    public func loadOnboarding(guild: Snowflake) async {
        guard guild != 0 else {
            onboardingError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingOnboarding = true
        defer { isLoadingOnboarding = false }
        do {
            if let configuration = try await service.guildOnboarding(guild: guild) {
                onboardingByGuild[guild] = configuration
            } else {
                onboardingByGuild[guild] = nil
            }
            onboardingError = nil
        } catch {
            onboardingError = ServiceErrorMessage.text(error)
        }
    }

    /// Replaces one guild's onboarding configuration. A configuration the core would reject
    /// is refused here, so an invalid update never reaches the network.
    public func saveOnboarding(_ guild: Snowflake, enabled: Bool, defaultChannelIDs: [Snowflake],
                               prompts: [OnboardingPrompt], mode: UInt8) async {
        guard guild != 0 else {
            onboardingError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        let draft = GuildOnboarding(guildID: guild, enabled: enabled,
                                    defaultChannelIDs: defaultChannelIDs,
                                    prompts: prompts, mode: mode)
        if let failure = draft.validationFailure {
            onboardingError = failure.message
            return
        }
        isLoadingOnboarding = true
        defer { isLoadingOnboarding = false }
        do {
            onboardingByGuild[guild] = try await service.modifyGuildOnboarding(
                guild: guild, enabled: enabled, defaultChannelIDs: defaultChannelIDs,
                prompts: prompts, mode: mode)
            onboardingError = nil
        } catch {
            onboardingError = ServiceErrorMessage.text(error)
        }
    }

    /// Submits this member's onboarding answers. On success the member's local flags are marked
    /// as onboarded, so the prompt does not reappear before the next account refresh.
    @discardableResult
    public func submitOnboarding(_ answers: OnboardingAnswers, guild: Snowflake) async -> Bool {
        guard guild != 0 else {
            onboardingSubmitError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        if let form = onboardingByGuild[guild], let failure = answers.validationFailure(for: form) {
            onboardingSubmitError = failure.message
            return false
        }
        isSubmittingOnboarding = true
        defer { isSubmittingOnboarding = false }
        do {
            try await service.submitGuildOnboarding(guild: guild, answers: answers)
            onboardingSubmitError = nil
            markOnboarded(guild: guild)
            return true
        } catch {
            onboardingSubmitError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// The submission route answers with no body, so the local member record is updated here.
    private func markOnboarded(guild: Snowflake) {
        guard let me = currentUser?.id else { return }
        func updated(_ member: Member) -> Member {
            var member = member
            member.flags |= MemberFlags.startedOnboarding | MemberFlags.completedOnboarding
            return member
        }
        if var members = membersByGuild[guild], let index = members.firstIndex(where: { $0.id == me }) {
            members[index] = updated(members[index])
            membersByGuild[guild] = members
        }
        if var presentation = memberPresentation,
           let index = presentation.members.firstIndex(where: { $0.id == me }) {
            presentation.members[index] = updated(presentation.members[index])
            memberPresentation = presentation
        }
    }

    /// Reads one guild's integrations and caches them. The sheet calls this on every open.
    public func loadIntegrations(guild: Snowflake) async {
        guard guild != 0 else {
            integrationsError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingIntegrations = true
        defer { isLoadingIntegrations = false }
        do {
            integrationsByGuild[guild] = try await service.guildIntegrations(guild: guild)
            integrationsError = nil
        } catch {
            integrationsError = ServiceErrorMessage.text(error)
        }
    }

    /// Removes one integration and reloads the list, because Discord does not echo the
    /// remaining rows back. Returns whether the delete succeeded.
    @discardableResult
    public func deleteIntegration(_ integration: Snowflake, guild: Snowflake) async -> Bool {
        guard guild != 0, integration != 0 else {
            integrationsError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        do {
            try await service.deleteGuildIntegration(guild: guild, integration: integration)
        } catch {
            integrationsError = ServiceErrorMessage.text(error)
            return false
        }
        await loadIntegrations(guild: guild)
        return true
    }

    /// Reads one page of join requests in one status and caches it. The sheet calls this on
    /// every open and on every status change, so a decision made elsewhere shows up.
    public func loadJoinRequests(guild: Snowflake, status: JoinRequestStatus) async {
        guard guild != 0 else {
            joinRequestError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingJoinRequests = true
        defer { isLoadingJoinRequests = false }
        do {
            let page = try await service.guildJoinRequests(guild: guild, status: status,
                                                           limit: Self.joinRequestPageSize, after: nil)
            joinRequestsByGuild[guild, default: [:]][status] = page
            exhaustedJoinRequests[guild, default: [:]][status] = page.count < Int(Self.joinRequestPageSize)
            joinRequestError = nil
        } catch {
            joinRequestError = ServiceErrorMessage.text(error)
        }
    }

    /// The page size the sheet asks for. The core caps a page at 100, so this stays well
    /// inside it and keeps the first read cheap.
    static let joinRequestPageSize: UInt32 = 25

    /// Whether a further page exists for this status. A status that was never read reports
    /// false, so the sheet does not offer Load More before the first read.
    public func hasMoreJoinRequests(guild: Snowflake, status: JoinRequestStatus) -> Bool {
        guard joinRequestsByGuild[guild]?[status] != nil else { return false }
        return exhaustedJoinRequests[guild]?[status] != true
    }

    /// Reads the next page for one status and appends it, using the last cached request id
    /// as the cursor. A page that adds nothing marks the status exhausted, so a server that
    /// ignores the cursor cannot make the button loop forever.
    public func loadMoreJoinRequests(guild: Snowflake, status: JoinRequestStatus) async {
        guard guild != 0, !isLoadingMoreJoinRequests,
              let cached = joinRequestsByGuild[guild]?[status], let last = cached.last else { return }
        isLoadingMoreJoinRequests = true
        defer { isLoadingMoreJoinRequests = false }
        do {
            let page = try await service.guildJoinRequests(guild: guild, status: status,
                                                           limit: Self.joinRequestPageSize, after: last.id)
            let known = Set(cached.map(\.id))
            let added = page.filter { !known.contains($0.id) }
            joinRequestsByGuild[guild, default: [:]][status] = cached + added
            exhaustedJoinRequests[guild, default: [:]][status] =
                page.count < Int(Self.joinRequestPageSize) || added.isEmpty
            joinRequestError = nil
        } catch {
            joinRequestError = ServiceErrorMessage.text(error)
        }
    }

    /// The cached page for one status, or an empty list before the first read.
    public func joinRequests(guild: Snowflake, status: JoinRequestStatus) -> [GuildJoinRequest] {
        joinRequestsByGuild[guild]?[status] ?? []
    }

    /// Approves or rejects one request and folds the answer into the cached page, moving the
    /// row from the pending list into the decided one.
    @discardableResult
    public func decideJoinRequest(_ request: GuildJoinRequest, guild: Snowflake,
                                  action: JoinRequestAction) async -> Bool {
        guard guild != 0, !request.id.isEmpty else {
            joinRequestError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        isLoadingJoinRequests = true
        defer { isLoadingJoinRequests = false }
        do {
            let updated = try await service.actionGuildJoinRequest(guild: guild, request: request.id,
                                                                   action: action)
            foldJoinRequest(updated, guild: guild)
            joinRequestError = nil
            return true
        } catch {
            joinRequestError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Withdraws one request without an approval or a rejection.
    @discardableResult
    public func deleteJoinRequest(_ request: GuildJoinRequest, guild: Snowflake) async -> Bool {
        guard guild != 0, !request.id.isEmpty else {
            joinRequestError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        isLoadingJoinRequests = true
        defer { isLoadingJoinRequests = false }
        do {
            try await service.deleteGuildJoinRequest(guild: guild, request: request.id)
            for status in JoinRequestStatus.allCases {
                joinRequestsByGuild[guild]?[status]?.removeAll { $0.id == request.id }
            }
            joinRequestError = nil
            return true
        } catch {
            joinRequestError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Replaces a request in every cached page, so a decision moves it between lists without
    /// a refetch.
    private func foldJoinRequest(_ request: GuildJoinRequest, guild: Snowflake) {
        for status in JoinRequestStatus.allCases {
            joinRequestsByGuild[guild]?[status]?.removeAll { $0.id == request.id }
        }
        guard let status = request.status else { return }
        joinRequestsByGuild[guild, default: [:]][status, default: []].insert(request, at: 0)
    }

    /// Reads one guild's membership screening form and caches it. The sheet calls this on
    /// every open, so a form changed elsewhere shows up instead of a stale copy.
    public func loadScreening(guild: Snowflake) async {
        guard guild != 0 else {
            screeningError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingScreening = true
        defer { isLoadingScreening = false }
        do {
            screeningByGuild[guild] = try await service.membershipScreening(guild: guild)
            screeningError = nil
        } catch {
            screeningError = ServiceErrorMessage.text(error)
        }
    }

    /// Replaces one guild's screening form. A form the core would reject is refused here,
    /// so an invalid update never reaches the network. Returns true on success.
    @discardableResult
    public func saveScreening(_ guild: Snowflake, description: String?,
                              fields: [ScreeningField]) async -> Bool {
        guard guild != 0 else {
            screeningError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        let draft = MembershipScreening(guildID: guild, description: description, fields: fields)
        if let failure = draft.validationFailure {
            screeningError = failure.message
            return false
        }
        isLoadingScreening = true
        defer { isLoadingScreening = false }
        do {
            screeningByGuild[guild] = try await service.modifyMembershipScreening(
                guild: guild, description: description, fields: fields)
            screeningError = nil
            return true
        } catch {
            screeningError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Clears the screening prompt without submitting, which is what dismissing the sheet
    /// does. The next guild selection asks again.
    public func dismissScreeningPrompt() {
        screeningPromptGuild = nil
        screeningSubmitError = nil
    }

    /// Decides whether this member still owes the guild's screening form. A guild with no
    /// form, or a member Discord already marked as screened, clears the prompt.
    public func checkScreeningPrompt(guild: Snowflake) async {
        guard guild != 0 else { return }
        let me = membersByGuild[guild]?.first { $0.id == currentUser?.id }
        if me?.hasCompletedScreening == true {
            screeningPromptGuild = nil
            return
        }
        // The form is read once per guild per session; switching channels never refetches it.
        if let form = screeningByGuild[guild] {
            screeningPromptGuild = form.fields.isEmpty ? nil : guild
            return
        }
        guard !screeningUnavailable.contains(guild) else { screeningPromptGuild = nil; return }
        do {
            let form = try await service.membershipScreening(guild: guild)
            screeningByGuild[guild] = form
            // The read is not cancelled by a later selection; never prompt for a guild left meanwhile.
            guard scope == .guild(guild) else { return }
            screeningPromptGuild = form.fields.isEmpty ? nil : guild
        } catch {
            // A guild that never configured screening answers with an error on some
            // accounts, so a failed read means no prompt rather than a blocking one.
            if !Task.isCancelled { screeningUnavailable.insert(guild) }
            if scope == .guild(guild) { screeningPromptGuild = nil }
        }
    }

    /// Submits this member's answers. On success the prompt clears and the member's local
    /// flags are marked as screened, so the prompt does not reappear before the next refresh.
    @discardableResult
    public func submitScreening(_ submission: ScreeningSubmission, guild: Snowflake) async -> Bool {
        guard guild != 0 else {
            screeningSubmitError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        if let failure = submission.validationFailure {
            screeningSubmitError = failure.message
            return false
        }
        isSubmittingScreening = true
        defer { isSubmittingScreening = false }
        do {
            try await service.submitMembershipScreening(guild: guild, submission: submission)
            screeningSubmitError = nil
            screeningPromptGuild = nil
            markScreened(guild: guild)
            return true
        } catch {
            screeningSubmitError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// The submission route answers with no body, so the local member record is updated here.
    private func markScreened(guild: Snowflake) {
        guard let me = currentUser?.id else { return }
        func updated(_ member: Member) -> Member {
            var member = member
            member.flags |= MemberFlags.completedOnboarding
            return member
        }
        if var members = membersByGuild[guild], let index = members.firstIndex(where: { $0.id == me }) {
            members[index] = updated(members[index])
            membersByGuild[guild] = members
        }
        if var presentation = memberPresentation,
           let index = presentation.members.firstIndex(where: { $0.id == me }) {
            presentation.members[index] = updated(presentation.members[index])
            memberPresentation = presentation
        }
    }

    /// Counts the members a prune would remove. A count is advisory: a failure leaves the
    /// previous number in place and reports the error, so the sheet can still prune.
    public func loadPruneCount(guild: Snowflake, days: Int, roles: [Snowflake]) async {
        guard guild != 0, (GuildPrune.minimumDays...GuildPrune.maximumDays).contains(days) else {
            pruneError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        isLoadingPrune = true
        defer { isLoadingPrune = false }
        do {
            pruneCountByGuild[guild] = try await service.pruneCount(guild: guild, days: days, roles: roles)
            pruneError = nil
        } catch {
            pruneError = ServiceErrorMessage.text(error)
        }
    }

    /// Removes the inactive members. Returns the removed count when Discord reported one,
    /// and nil on failure so the sheet keeps itself open.
    public func beginPrune(guild: Snowflake, days: Int, roles: [Snowflake]) async -> Int? {
        guard guild != 0, (GuildPrune.minimumDays...GuildPrune.maximumDays).contains(days) else {
            pruneError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return nil
        }
        isLoadingPrune = true
        defer { isLoadingPrune = false }
        do {
            let removed = try await service.beginPrune(guild: guild, days: days,
                                                       computeCount: true, roles: roles)
            pruneCountByGuild[guild] = 0
            pruneError = nil
            return removed ?? 0
        } catch {
            pruneError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Reads the guild's discovery categories and caches them.
    public func discoveryCategories(guild: Snowflake) async {
        guard guild != 0 else {
            discoveryError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            discoveryCategoriesByGuild[guild] = try await service.guildDiscoveryCategories(guild: guild)
            discoveryError = nil
        } catch {
            discoveryError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads the first page of a category's guilds and caches it, replacing any earlier
    /// page. The sheet calls this when the selection changes.
    public func discoveryGuilds(for category: Snowflake) async {
        guard category != 0 else {
            discoveryError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            let page = try await service.discoveryGuilds(category: category, offset: nil,
                                                         limit: Self.discoveryPageSize)
            discoveryGuildsByCategory[category] = page
            discoveryOffsets[category] = page.count
            if page.count < Self.discoveryPageSize { discoveryExhausted.insert(category) }
            else { discoveryExhausted.remove(category) }
            discoveryError = nil
        } catch {
            discoveryError = ServiceErrorMessage.text(error)
        }
    }

    /// Appends the next page of a category's guilds. A page that comes back short ends the
    /// list, so the sheet stops offering Load More.
    public func loadMoreDiscoveryGuilds(for category: Snowflake) async {
        guard category != 0 else {
            discoveryError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        guard discoveryHasMore(category) else { return }
        let offset = discoveryOffsets[category] ?? 0
        do {
            let page = try await service.discoveryGuilds(category: category, offset: offset,
                                                         limit: Self.discoveryPageSize)
            let known = Set((discoveryGuildsByCategory[category] ?? []).map(\.id))
            discoveryGuildsByCategory[category, default: []].append(contentsOf: page.filter { !known.contains($0.id) })
            discoveryOffsets[category] = offset + page.count
            if page.count < Self.discoveryPageSize { discoveryExhausted.insert(category) }
            discoveryError = nil
        } catch {
            discoveryError = ServiceErrorMessage.text(error)
        }
    }

    /// Whether a category has a further page to load. A category that was never read has
    /// no list, so it offers no Load More.
    public func discoveryHasMore(_ category: Snowflake) -> Bool {
        guard discoveryGuildsByCategory[category] != nil else { return false }
        return !discoveryExhausted.contains(category)
    }

    /// Reads one stage channel's live instance and caches it. The panel calls this on every
    /// open, so a stage started elsewhere shows up instead of a stale copy.
    public func loadStageInstance(channel: Snowflake) async {
        guard channel != 0 else {
            stageError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            let instance = try await service.stageInstance(channel: channel)
            stageError = nil
            if let instance { stageInstances[channel] = instance } else { stageInstances.removeValue(forKey: channel) }
        } catch {
            stageError = ServiceErrorMessage.text(error)
        }
    }

    /// Starts a stage. A topic the core would reject is refused here, so an invalid
    /// request never reaches the network.
    public func startStage(_ channel: Snowflake, topic: String, privacyLevel: StageInstance.PrivacyLevel = .guildOnly,
                           notify: Bool = true) async {
        guard channel != 0 else {
            stageError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        if let failure = StageInstance.validationFailure(topic: topic) {
            stageError = failure.message
            return
        }
        do {
            stageInstances[channel] = try await service.startStage(
                channel: channel, topic: topic, privacyLevel: privacyLevel.rawValue,
                sendStartNotification: notify)
            stageError = nil
        } catch {
            stageError = ServiceErrorMessage.text(error)
        }
    }

    /// Changes the topic and/or privacy level of a live stage. At least one field must be set.
    public func modifyStage(_ channel: Snowflake, topic: String?, privacyLevel: StageInstance.PrivacyLevel?) async {
        guard channel != 0, topic != nil || privacyLevel != nil else {
            stageError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        if let topic, let failure = StageInstance.validationFailure(topic: topic) {
            stageError = failure.message
            return
        }
        do {
            stageInstances[channel] = try await service.modifyStage(
                channel: channel, topic: topic, privacyLevel: privacyLevel?.rawValue)
            stageError = nil
        } catch {
            stageError = ServiceErrorMessage.text(error)
        }
    }

    public func endStage(_ channel: Snowflake) async {
        guard channel != 0 else {
            stageError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            try await service.endStage(channel: channel)
            stageInstances.removeValue(forKey: channel)
            stageError = nil
        } catch {
            stageError = ServiceErrorMessage.text(error)
        }
    }

    /// Asks for the microphone on a stage channel. The request carries the current time.
    public func requestToSpeak(_ channel: Snowflake, guild: Snowflake) async {
        await setRequestToSpeak(channel, guild: guild, user: nil, timestamp: Date())
    }

    /// Withdraws the signed-in user's request to speak.
    public func withdrawRequestToSpeak(_ channel: Snowflake, guild: Snowflake) async {
        await setRequestToSpeak(channel, guild: guild, user: nil, timestamp: nil)
    }

    /// Invites one member to speak. Unsuppressing another member is the invite itself:
    /// Discord sets their request timestamp, and they become a speaker only when they
    /// accept it (see `acceptSpeakInvite`). Clearing the timestamp here as well would
    /// skip that acceptance and put them on stage unasked.
    public func inviteToSpeak(_ channel: Snowflake, guild: Snowflake, user: Snowflake) async {
        guard user != 0 else {
            stageError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        _ = channel
        await setSuppressed(guild: guild, user: user, suppressed: false)
    }

    /// Accepts an invitation to speak: clearing the signed-in member's own request
    /// timestamp is what turns an invited (unsuppressed, timestamp set) member into a
    /// speaker.
    public func acceptSpeakInvite(_ channel: Snowflake, guild: Snowflake) async {
        await setRequestToSpeak(channel, guild: guild, user: nil, timestamp: nil)
    }

    /// Declines an invitation to speak by suppressing yourself, which also clears the
    /// request timestamp Discord set for the invite.
    public func declineSpeakInvite(_ channel: Snowflake, guild: Snowflake) async {
        _ = channel
        await setSelfSuppressed(guild: guild, suppressed: true)
    }

    /// Dismisses one member's raised hand. Suppressing them removes the timestamp
    /// Discord keeps for the request, so this is the moderator's "no" for a hand.
    public func dismissSpeakRequest(guild: Snowflake, user: Snowflake) async {
        await moveToAudience(guild: guild, user: user)
    }

    /// Takes the stage as a speaker yourself, for members who may grant the microphone
    /// (`MUTE_MEMBERS`) and do not need an invitation.
    public func becomeSpeaker(guild: Snowflake) async {
        await setSelfSuppressed(guild: guild, suppressed: false)
    }

    /// Moves yourself back into the audience.
    public func leaveStageAsSpeaker(guild: Snowflake) async {
        await setSelfSuppressed(guild: guild, suppressed: true)
    }

    private func setSelfSuppressed(guild: Snowflake, suppressed: Bool) async {
        guard guild != 0 else {
            stageError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            try await service.setSelfVoiceSuppressed(guild: guild, suppressed: suppressed)
            stageError = nil
            voice.refreshParticipants()
        } catch {
            stageError = ServiceErrorMessage.text(error)
        }
    }

    /// Moves one speaker back into the audience, which mutes them for everyone.
    public func moveToAudience(guild: Snowflake, user: Snowflake) async {
        guard user != 0 else {
            stageError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        await setSuppressed(guild: guild, user: user, suppressed: true)
    }

    private func setSuppressed(guild: Snowflake, user: Snowflake, suppressed: Bool) async {
        do {
            try await service.setVoiceSuppressed(guild: guild, user: user, suppressed: suppressed)
            stageError = nil
            voice.refreshParticipants()
        } catch {
            stageError = ServiceErrorMessage.text(error)
        }
    }

    /// Whether the signed-in user may grant the microphone on one stage channel, which is
    /// `MUTE_MEMBERS` with that channel's overwrites applied. An incomplete projection reads
    /// as no, never as yes.
    public func canInviteToSpeak(channel: Snowflake) async -> Bool {
        await service.channelPermission(channel: channel, flag: .muteMembers) == .allowed
    }

    /// The moderation permissions the signed-in member holds in one guild, read from the guild
    /// role bitfield. Channel overwrites are not consulted, for the same reason
    /// `canInviteToSpeak` does not: the app caches no overwrites.
    ///
    /// `@everyone` carries the guild id and is not in a member's role list, so it is read from
    /// the guild's own roles. `ADMINISTRATOR` grants every permission at once, so a member who
    /// holds it is not asked about the individual bits — reading only the bits would hide every
    /// moderation control from an administrator.
    public func moderationPermissions(guild: Snowflake) -> ModerationPermissions {
        guard let me = currentUser?.id,
              let member = membersByGuild[guild]?.first(where: { $0.id == me }) else {
            return ModerationPermissions()
        }
        let everyone = rolesByGuild[guild]?.first { $0.id == guild }
        let held = member.roles + (everyone.map { [$0] } ?? [])
        if held.contains(where: { $0.permissions & PermissionFlag.administrator.bit != 0 }) {
            return ModerationPermissions(canKick: true, canBan: true, canTimeout: true,
                                         canRename: true)
        }
        func holds(_ flag: PermissionFlag) -> Bool {
            held.contains { $0.permissions & flag.bit != 0 }
        }
        return ModerationPermissions(
            canKick: holds(.kickMembers),
            canBan: holds(.banMembers),
            canTimeout: holds(.moderateMembers),
            canRename: holds(.manageNicknames))
    }

    /// Whether the signed-in member may replace one forum channel's tag set, which is
    /// `MANAGE_CHANNELS` with that channel's overwrites applied. An incomplete projection
    /// reads as no, never as yes.
    public func canManageForumTags(channel: Snowflake) async -> Bool {
        await service.channelPermission(channel: channel, flag: .manageChannels) == .allowed
    }

    private func setRequestToSpeak(_ channel: Snowflake, guild: Snowflake, user: Snowflake?,
                                   timestamp: Date?) async {
        guard channel != 0, guild != 0 else {
            stageError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            try await service.requestToSpeak(guild: guild, channel: channel, user: user,
                                             timestamp: timestamp)
            stageError = nil
            voice.refreshParticipants()
        } catch {
            stageError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads Discord's default sounds and one guild's sounds and caches both. The picker and
    /// the sheet call this on every open, so a sound changed elsewhere shows up instead of a
    /// stale copy.
    public func loadSoundboard(guild: Snowflake) async {
        guard guild != 0 else {
            soundboardError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            let defaults = try await service.defaultSoundboardSounds()
            let guildSounds = try await service.guildSoundboardSounds(guild: guild)
            defaultSoundboardSounds = defaults
            soundboardSoundsByGuild[guild] = guildSounds
            soundboardError = nil
        } catch {
            soundboardError = ServiceErrorMessage.text(error)
        }
    }

    /// Uploads one guild sound. A name the core would reject is refused here, so an invalid
    /// request never reaches the network.
    public func createSoundboardSound(_ guild: Snowflake, name: String, sound: String,
                                      volume: Double?, emojiName: String?) async {
        guard guild != 0 else {
            soundboardError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        if let failure = SoundboardSound.validationFailure(name: name) {
            soundboardError = failure.message
            return
        }
        do {
            let created = try await service.createGuildSoundboardSound(
                guild: guild, name: name, sound: sound, volume: volume, emojiName: emojiName)
            soundboardError = nil
            guard var list = soundboardSoundsByGuild[guild] else { return }
            list.append(created)
            soundboardSoundsByGuild[guild] = list
        } catch {
            soundboardError = ServiceErrorMessage.text(error)
        }
    }

    /// Changes the name, volume and/or emoji of one guild sound. At least one field must be set.
    public func modifySoundboardSound(_ guild: Snowflake, sound: Snowflake, name: String?,
                                      volume: Double?, emojiName: String?) async {
        guard guild != 0, sound != 0, name != nil || volume != nil || emojiName != nil else {
            soundboardError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        if let name, let failure = SoundboardSound.validationFailure(name: name) {
            soundboardError = failure.message
            return
        }
        do {
            let updated = try await service.modifyGuildSoundboardSound(
                guild: guild, sound: sound, name: name, volume: volume, emojiName: emojiName)
            soundboardError = nil
            guard var list = soundboardSoundsByGuild[guild] else { return }
            if let index = list.firstIndex(where: { $0.id == updated.id }) { list[index] = updated }
            else { list.append(updated) }
            soundboardSoundsByGuild[guild] = list
        } catch {
            soundboardError = ServiceErrorMessage.text(error)
        }
    }

    public func deleteSoundboardSound(_ guild: Snowflake, sound: Snowflake) async {
        guard guild != 0, sound != 0 else {
            soundboardError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            try await service.deleteGuildSoundboardSound(guild: guild, sound: sound)
            soundboardError = nil
            soundboardSoundsByGuild[guild]?.removeAll { $0.id == sound }
        } catch {
            soundboardError = ServiceErrorMessage.text(error)
        }
    }

    /// Plays one sound in a voice channel. The picker reads the failure from `soundboardError`.
    public func playSoundboardSound(_ channel: Snowflake, sound: Snowflake) async {
        guard channel != 0, sound != 0 else {
            soundboardError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            try await service.sendSoundboardSound(channel: channel, sound: sound)
            soundboardError = nil
        } catch {
            soundboardError = ServiceErrorMessage.text(error)
        }
    }

    /// The cached commands for one guild, or an empty list before the first load.
    public func applicationCommands(guild: Snowflake?) -> [ApplicationCommand] {
        applicationCommandsByGuild[guild ?? 0] ?? []
    }

    /// Reads one guild's commands and caches them. A failure leaves the previous list in
    /// place, so the composer keeps offering what it already had.
    public func loadApplicationCommands(guild: Snowflake?) async {
        do {
            let commands = try await service.applicationCommands(guild: guild)
            applicationCommandsByGuild[guild ?? 0] = commands
            commandError = nil
        } catch {
            commandError = ServiceErrorMessage.text(error)
        }
    }

    /// The cached commands for one channel, or an empty list before the first load.
    public func applicationCommands(channel: Snowflake) -> [ApplicationCommand] {
        applicationCommandsByChannel[channel] ?? []
    }

    /// Reads one channel's command index and caches it. This is the route the composer
    /// prefers: one request instead of one per installed application. A failure leaves the
    /// previous list in place.
    public func loadApplicationCommands(channel: Snowflake, guild: Snowflake?) async {
        guard channel != 0 else { return }
        do {
            let commands = try await service.applicationCommandIndex(channel: channel, guild: guild)
            applicationCommandsByChannel[channel] = commands
            commandError = nil
        } catch {
            commandError = ServiceErrorMessage.text(error)
        }
    }

    /// The activity shelf can differ between a guild and the global catalog.
    public func loadEmbeddedApplications(guild: Snowflake? = nil, force: Bool = false) async {
        if guild != activityShelfGuild {
            activityShelfGuild = guild
            activityShelfLoaded = false
            embeddedApplications = []
            activityError = nil
        } else if !force && (activityShelfLoaded || isLoadingActivities) { return }
        let request = UUID()
        activityShelfRequest = request
        isLoadingActivities = true
        defer {
            if activityShelfRequest == request { isLoadingActivities = false }
        }
        do {
            let applications = try await service.embeddedApplications(guild: guild)
            guard activityShelfRequest == request else { return }
            embeddedApplications = applications
            activityShelfLoaded = true
            activityError = nil
        } catch {
            guard activityShelfRequest == request else { return }
            activityError = ServiceErrorMessage.text(error)
        }
    }

    /// Creates the invite that launches an activity in a channel. Returns the invite, or
    /// nil when the call failed or the limits were rejected before it was made.
    @discardableResult
    public func launchActivity(_ application: Snowflake, channel: Snowflake,
                               maxAge: Int = ActivityInviteLimits.defaultAge,
                               maxUses: Int = ActivityInviteLimits.defaultUses) async -> ActivityInvite? {
        guard channel != 0, application != 0 else {
            activityError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return nil
        }
        if let rejection = ActivityInviteLimits.rejection(maxAge: maxAge, maxUses: maxUses) {
            activityError = rejection
            return nil
        }
        let generation = resetGeneration
        let shelf = activityShelfGuild
        do {
            let invite = try await service.createActivityInvite(channel: channel, application: application,
                                                                maxAge: maxAge, maxUses: maxUses)
            guard resetGeneration == generation, activityShelfGuild == shelf, !Task.isCancelled else { return nil }
            activityError = nil
            return invite
        } catch {
            guard resetGeneration == generation, activityShelfGuild == shelf, !Task.isCancelled else { return nil }
            activityError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Invokes one command and returns the response body, or nil when the call failed.
    public func invokeApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?,
                                         channel: Snowflake, options: [CommandOptionValue]) async -> String? {
        guard channel != 0 else {
            commandError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return nil
        }
        let epoch = resetGeneration, selection = selectionGeneration
        do {
            let body = try await service.invokeApplicationCommand(command, guild: guild, channel: channel,
                                                                  options: options)
            guard epoch == resetGeneration, selection == selectionGeneration else { return nil }
            commandError = nil
            applyInteractionResponse(body, application: command.applicationID ?? 0, channel: channel,
                                     guild: guild)
            return body
        } catch {
            guard epoch == resetGeneration, selection == selectionGeneration else { return nil }
            commandError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Asks an application for autocomplete suggestions for one focused option. A failure
    /// returns an empty list and leaves `commandError` alone, because a suggestion list that
    /// cannot load must not block the form the user is filling in.
    public func autocompleteApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?,
                                               channel: Snowflake, options: [CommandOptionValue],
                                               focused: String, value: String) async -> [CommandChoice] {
        guard channel != 0, !focused.isEmpty else { return [] }
        do {
            return try await service.autocompleteApplicationCommand(command, guild: guild, channel: channel,
                                                                    options: options, focused: focused, value: value)
        } catch {
            return []
        }
    }

    /// Presses a button or picks a select option on a message and folds the answer into the
    /// same notice a slash command produces.
    public func sendComponentInteraction(_ interaction: ComponentInteraction) async {
        guard interaction.channel != 0 else {
            commandError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        let epoch = resetGeneration, selection = selectionGeneration
        var interaction = interaction
        if interaction.guild == nil { interaction.guild = guild(owningChannel: interaction.channel) }
        do {
            let body = try await service.sendComponentInteraction(interaction)
            guard epoch == resetGeneration, selection == selectionGeneration else { return }
            commandError = nil
            applyInteractionResponse(body, application: interaction.applicationID,
                                     channel: interaction.channel, guild: interaction.guild)
        } catch {
            guard epoch == resetGeneration, selection == selectionGeneration else { return }
            commandError = ServiceErrorMessage.text(error)
        }
    }

    /// Submits the open modal form with the text the user typed. A form that fails its own
    /// validation is not sent, and the failure lands on `commandError`.
    public func submitModal(_ values: [String: String]) async {
        guard let form = modalForm, !isSubmittingModal else { return }
        if let failure = form.validationFailure(values) {
            commandError = failure.message
            return
        }
        isSubmittingModal = true
        defer { isSubmittingModal = false }
        let presentation = modalPresentation
        do {
            let body = try await service.submitModal(form, values: form.submission(values))
            guard modalPresentation == presentation, modalForm != nil else { return }
            commandError = nil
            modalForm = nil
            applyInteractionResponse(body, application: form.applicationID, channel: form.channel,
                                     guild: form.guild)
        } catch {
            guard modalPresentation == presentation, modalForm != nil else { return }
            commandError = ServiceErrorMessage.text(error)
        }
    }

    /// Closes the open modal form without submitting it.
    public func dismissModal() { modalForm = nil }

    /// Dismisses the notice the user closed.
    public func dismissInteractionNotice() { interactionNotice = nil }

    /// Renders the part of a callback response the gateway will not deliver. A non-ephemeral
    /// message arrives through the gateway, so only an ephemeral one becomes a notice. A
    /// modal becomes the form sheet, which the client submits itself.
    private func applyInteractionResponse(_ body: String, application: Snowflake, channel: Snowflake,
                                          guild: Snowflake?) {
        switch InteractionResponse.parse(body, application: application, channel: channel, guild: guild) {
        case .message(let content, let embeds, true):
            let text = content.isEmpty ? (embeds > 0 ? LocalizedString.string("chat.commandEmbed") : "") : content
            interactionNotice = text.isEmpty ? nil : InteractionNotice(channel: channel, text: text, ephemeral: true)
        case .modal(let form):
            interactionNotice = nil
            modalForm = form
        case .unknown:
            if let callback = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
               callback["type"] as? Int == 9 {
                let text = LocalizedString.string("chat.modal.invalidForm")
                interactionNotice = InteractionNotice(channel: channel, text: text, ephemeral: true)
            } else {
                interactionNotice = nil
            }
        case .message, .deferred, .autocomplete, nil:
            interactionNotice = nil
        }
    }

    /// Categories in order, each with its visible children. Uncategorized channels use a nil category.
    public func sidebarSections(guild: Snowflake) -> [(category: Channel?, channels: [Channel])] {
        let all = (channelsByGuild[guild] ?? []).sorted(by: Channel.listedBefore)
        var sections: [(Channel?, [Channel])] = [(nil, all.filter { $0.kind != .category && $0.parentID == nil && isListed($0, category: nil) })]
        // Children grouped once (order kept), instead of one full scan per category.
        var childrenByParent: [Snowflake: [Channel]] = [:]
        for channel in all { if let parent = channel.parentID { childrenByParent[parent, default: []].append(channel) } }
        let managesChannels = can(.manageChannels, in: guild)
        // Discord also names the channels the account must not see.
        let holdingAny = managesChannels ? Set((unfilteredChannelsByGuild[guild] ?? []).compactMap(\.parentID)) : []
        for category in all where category.kind == .category {
            // A category the list leaves out takes its channels with it, but one holding the
            // open channel stays so the way back to it is visible.
            let children = childrenByParent[category.id] ?? []
            let listed = children.filter { isListed($0, category: category) }
            guard isListed(category, category: nil) || !listed.isEmpty else { continue }
            // A category without a channel the account sees is private, or empty. Only those who can
            // put a channel in it get the bare heading, and only when there really is none.
            if listed.isEmpty && !(children.isEmpty && !holdingAny.contains(category.id) && isPicked(category) && managesChannels) { continue }
            sections.append((category, listed))
        }
        return sections.filter { $0.0 != nil || !$0.1.isEmpty }
    }

    public func timeline(for channel: Snowflake) -> ChannelTimeline {
        timelineRecency.removeAll { $0 == channel }
        timelineRecency.append(channel)
        if let existing = timelines[channel] { trimTimelines(); return existing }
        var pageSize = 50
        #if DEBUG
        if MockStress.enabled, service is MockDiscordClient, channel == MockStress.channelID { pageSize = 10_000 }
        #endif
        let timeline = ChannelTimeline(channelID: channel, service: service, pageSize: pageSize, messageLimit: pageSize == 10_000 ? 10_000 : 1_500)
        if let cached = recentPages[channel], !cached.isEmpty {
            timeline.seedCachedMessages(cached)
        }
        timelines[channel] = timeline
        timeline.retentionDidChange = { [weak self] in self?.trimTimelines() }
        timeline.emojiUsed = { [weak self] key, reaction in
            Task { await self?.recordEmojiUse(key, reaction: reaction) }
        }
        timeline.prewarm = { [weak self] messages in
            guard let accent = await self?.appearance.accent else { return }
            await Task.detached(priority: .userInitiated) {
                MessageContentRenderer.prewarm(messages, accent: accent)
            }.value
        }
        trimTimelines()
        return timeline
    }

    private func trimTimelines() {
        for id in timelineRecency where timelines.count > 8 {
            guard id != selectedChannelID, let timeline = timelines[id], !timeline.preventsEviction else { continue }
            rememberRecentPage(for: id, from: timeline)
            timeline.retire()
            timelines.removeValue(forKey: id)
        }
        timelineRecency.removeAll { timelines[$0] == nil }
    }

    public func discardUploadPayloads() { for timeline in timelines.values { timeline.discardUploadPayloads() } }

    /// Drops session-bound state after the core reports a new gateway session.
    /// `reconcilingSameAccount` is the cached-startup → live READY (or reconnect) case for
    /// the account already on screen: the projection the window is drawing stays in place
    /// and is refreshed in the background, so the UI never blanks behind the bootstrap
    /// surface. An account switch or fresh session passes false and gets the full reset.
    public func handleSessionReset(reconcilingSameAccount: Bool = false) {
        activeForum?.cancel()
        activeForum = nil
        activityShelfRequest = nil
        activityShelfLoaded = false
        activityShelfGuild = nil
        isLoadingActivities = false
        embeddedApplications = []
        activityError = nil
        scopeReadRequest = nil
        scopeReadAction = .idle
        // Of the same account these are read again. Until then the sidebar keeps following them.
        if !reconcilingSameAccount {
            notificationScopes = [:]
            guildPermissionBits = [:]
        }
        guildStandings = [:]
        // A reconnect must not close a sheet over unsaved changes.
        if !reconcilingSameAccount { menuRequest = nil; composerLocks = [:] }
        projectedRail = nil
        if ownsSessionServices {
            DiscordSound.incomingCall.setRinging(false, for: incomingRingOwner)
            notifiedIncomingCallIDs.removeAll()
            voice.stop(sendLeave: false)
        }
        resetFriends()
        memberSyncRequests.removeAll()
        screeningUnavailable.removeAll()
        liveAuthors.removeAll()
        if !reconcilingSameAccount {
            beginNavigationIntent()
            stopAutoRead()
            readStates.reset()
            resetGeneration += 1
            cancelBulkSeries()
        }
        ringingChannels.removeAll()
        ringError = nil
        dmCalls = []
        if !reconcilingSameAccount {
            if ownsSessionServices { voice.dismissedIncomingRings.removeAll() }
            recentPages.removeAll()
            recentPageOrder.removeAll()
            accountRefreshGeneration += 1
            searchNavigationGeneration += 1
            currentUser = nil
            userSettings = nil
            guildNodes = []
            folderLayout = nil
            privateChannels = []
        }
        relationshipsByUser = [:]
        requestPreviews = [:]
        requestError = nil
        badgesByUser.removeAll()
        editableBadges = nil
        badgeSettings = BadgeSettings()
        badgeSettingsError = nil
        isSavingBadgeSettings = false
        badgeReadGeneration &+= 1
        notesByUser = [:]
        noteError = nil
        widgetSettingsByGuild = [:]
        widgetByGuild = [:]
        widgetError = nil
        invitesByChannel = [:]
        guildInvitesByGuild = [:]
        inviteError = nil
        guildNotificationsByGuild = [:]
        guildNotificationError = nil
        if !reconcilingSameAccount {
            membersByGuild = [:]
            shownMembers = [:]
            memberPresentation = nil
            channelReadGeneration += 1
            selectionGeneration += 1
            channelsByGuild = [:]
            unfilteredChannelsByGuild = [:]
            projectedIDs = [:]
            visibilityByGuild = [:]
            manageableByGuild = [:]
            staleGuildProjections = []
        } else {
            // Kept on screen, but their visibility predates READY: reloaded before reuse.
            let active: Snowflake? = if case .guild(let id) = scope { id } else { nil }
            staleGuildProjections = Set(channelsByGuild.keys).subtracting(active.map { [$0] } ?? [])
        }
        pinnedMessageIDs = [:]
        pinError = nil
        followedChannels = [:]
        channelFollowers = [:]
        channelFollowersError = nil
        isLoadingChannelFollowers = false
        unfollowingWebhooks = []
        profileEffectsBySKU = [:]
        profileFramesBySKU = [:]
        gameInfoByID = [:]
        announcementError = nil
        autoModRulesByGuild = [:]
        autoModError = nil
        scheduledEventsByGuild = [:]
        scheduledEventError = nil
        welcomeScreensByGuild = [:]
        welcomeScreenError = nil
        onboardingByGuild = [:]
        onboardingError = nil
        isLoadingOnboarding = false
        onboardingSubmitError = nil
        isSubmittingOnboarding = false
        integrationsByGuild = [:]
        integrationsError = nil
        isLoadingIntegrations = false
        joinRequestsByGuild = [:]
        joinRequestError = nil
        isLoadingJoinRequests = false
        vanityURLByGuild = [:]
        vanityError = nil
        isSavingVanity = false
        screeningPromptGuild = nil
        screeningSubmitError = nil
        isSubmittingScreening = false
        stageInstances = [:]
        stageError = nil
        defaultSoundboardSounds = []
        soundboardSoundsByGuild = [:]
        soundboardError = nil
        interactionNotice = nil
        modalForm = nil
        if !reconcilingSameAccount { threads = [:] }
        // Every per-account cache not cleared above: roles, server settings, templates,
        // webhooks, application commands, discovery, previews and the rest. A reset must
        // never let one account's cached answer surface under the next account.
        rolesByGuild = [:]
        guildSettingsByGuild = [:]
        guildSettingsError = nil
        isSavingGuildSettings = false
        guildTemplatesByGuild = [:]
        templateError = nil
        webhooksByChannel = [:]
        guildWebhooksByGuild = [:]
        webhookError = nil
        isLoadingWebhooks = false
        applicationCommandsByGuild = [:]
        applicationCommandsByChannel = [:]
        commandError = nil
        discoveryCategoriesByGuild = [:]
        discoveryGuildsByCategory = [:]
        guildDiscoveryByGuild = [:]
        guildDiscoveryEligibility = [:]
        discoveryOffsets = [:]
        discoveryExhausted = []
        discoveryError = nil
        guildPreviews = [:]
        guildPreviewUnavailable = []
        guildPreviewLoading = nil
        screeningByGuild = [:]
        screeningError = nil
        isLoadingScreening = false
        isLoadingMoreJoinRequests = false
        exhaustedJoinRequests = [:]
        pruneCountByGuild = [:]
        pruneError = nil
        isLoadingPrune = false
        connections = []
        connectionError = nil
        isLoadingConnections = false
        isLoadingInvites = false
        isLoadingGuildNotifications = false
        guildProfiles = [:]
        guildProfileError = nil
        activeSessions = []
        authorizedApplications = []
        sessionsError = nil
        isLoadingSessions = false
        voiceRegions = []
        guildVoiceRegionsByGuild = [:]
        voiceRegionError = nil
        voiceStatusError = nil
        folderError = nil
        isSavingFolders = false
        privacySettings = nil
        privacyError = nil
        isSavingPrivacy = false
        voiceSettings = nil
        voiceSettingsError = nil
        isSavingVoiceSettings = false
        emojiFrecency = nil
        folderEditor = nil
        voiceChannelEffects = [:]
        voiceEffectError = nil
        acknowledgedNSFWChannels = []
        spokenMessages = SpokenMessage()
        memberLoadError = nil
        accountSettingsError = nil
        loadError = nil
        deepLinkError = nil
        typingUsers = [:]
        guildReadGenerations = [:]
        if reconcilingSameAccount { rebuildKnownUserIndex() } else { knownUserIndex = [:] }
        invalidateRenderCaches()
        let resetScope = scope
        Task { await self.refreshChannelsAfterReset(scope: resetScope) }

        for (id, timeline) in timelines where id != selectedChannelID && !timeline.preventsEviction {
            if reconcilingSameAccount { rememberRecentPage(for: id, from: timeline) }
            timeline.retire()
            timelines.removeValue(forKey: id)
        }
        timelineRecency.removeAll { timelines[$0] == nil }
        // Always resync, even over a first read already in flight: READY resets the
        // core's message-cache epoch, so a read started before it can come back empty and
        // wipe the cached rows. `resync` drops that read and keeps the rows on screen.
        selectedChannelID.flatMap { timelines[$0] }?.resync()
    }

    private func refreshChannelsAfterReset(scope resetScope: SidebarScope) async {
        guard case .guild(let guild) = resetScope else { return }
        await refreshProjectedChannels(guild: guild, reset: true)
    }

    /// Scoped gateway invalidation: local reads only, including known deletion detection.
    public func refreshProjectedChannels(guild: Snowflake, reset: Bool = false) async {
        guildReadGenerations[guild, default: 0] += 1
        let guildRead = guildReadGenerations[guild]
        let read = channelReadGeneration
        let selection = selectionGeneration
        let policy = await service.channelVisibilities(guild: guild)
        let listing = await service.projectedChannels(guild: guild)
        let manageable = await service.manageableChannels(guild: guild)
        guard channelReadGeneration == read, guildReadGenerations[guild] == guildRead else { return }
        visibilityByGuild[guild] = policy
        staleGuildProjections.remove(guild)
        manageableByGuild[guild] = manageable
        if case .guild(guild) = scope, let selected = selectedChannelID { Task { await refreshComposerLock(selected) } }
        if let known = unfilteredChannelsByGuild[guild] { listChannels(service.visibleChannels(known, policy: policy), guild: guild) }
        else { channelsByGuild[guild] = nil }
        for (id, thread) in threads where thread.guildID == guild && policy[id] == .denied { threads.removeValue(forKey: id) }
        guard let listing else {
            if selectionGeneration == selection, scope == .guild(guild), let selected = selectedChannelID, policy[selected] == .denied { await clearGuildSelection(guild, generation: selection) }
            return
        }
        let oldIDs = projectedIDs[guild] ?? []
        projectedIDs[guild] = listing.knownIDs
        let oldThreads = threads.filter { $0.value.guildID == guild }
        for id in oldThreads.keys where !listing.knownIDs.contains(id) { threads.removeValue(forKey: id) }
        for thread in service.visibleChannels(listing.threads, policy: policy) { threads[thread.id] = thread }
        if !listing.guildExists {
            channelsByGuild.removeValue(forKey: guild)
            unfilteredChannelsByGuild.removeValue(forKey: guild)
        } else if listing.received && listing.usable {
            unfilteredChannelsByGuild[guild] = listing.channels
            listChannels(service.visibleChannels(listing.channels, policy: policy), guild: guild)
        }
        await refreshReadStates(ids: Set((channelsByGuild[guild] ?? []).map(\.id)))
        guard selectionGeneration == selection, scope == .guild(guild) else { return }
        let deleted = selectedChannelID.map { oldIDs.contains($0) && !listing.knownIDs.contains($0) } ?? false
        if !listing.guildExists || deleted || selectedChannelID.map({ policy[$0] == .denied }) == true {
            await clearGuildSelection(guild, generation: selection)
        }
    }

    private func clearGuildSelection(_ guild: Snowflake, generation: UInt64) async {
        guard selectionGeneration == generation, scope == .guild(guild) else { return }
        beginNavigationIntent()
        selectionGeneration += 1
        let clearedGeneration = selectionGeneration
        selectedChannelID = nil
        lastChannelByScope.removeValue(forKey: .guild(guild))
        memberPresentation = nil
        await service.selectMembers(guild: nil, channel: nil)
        guard selectionGeneration == clearedGeneration, scope == .guild(guild), selectedChannelID == nil else { return }
        await service.activate(channel: nil)
    }

    public var selectedTimeline: ChannelTimeline? { selectedChannelID.map { timeline(for: $0) } }

    // MARK: Actions

    public func select(scope newScope: SidebarScope, intent: UUID = UUID()) async {
        await select(scope: newScope, preferredChannel: nil, intent: intent)
    }

    func select(scope newScope: SidebarScope, preferredChannel: Snowflake?, intent: UUID) async {
        navigationIntent = intent
        searchNavigationGeneration += 1
        selectionGeneration += 1
        let generation = selectionGeneration
        // The old channel stays on screen until the destination is known, then scope and
        // channel switch together: ChatView never drops to its empty state (and tears
        // down the message table and composer) on the way to a guild with channels.
        // A guild whose list predates READY, or a jump straight to a channel, reads fresh
        // visibility first so a deleted or denied channel never opens from a stale list.
        if case .guild(let id) = newScope,
           channelsByGuild[id] == nil || staleGuildProjections.contains(id) || preferredChannel != nil {
            do {
                let read = channelReadGeneration
                let guildRead = guildReadGenerations[id]
                let policy = await service.channelVisibilities(guild: id)
                let local = await service.projectedChannels(guild: id)
                let manageable = await service.manageableChannels(guild: id)
                guard selectionGeneration == generation, navigationIntent == intent, channelReadGeneration == read else { return }
                if let local, !local.guildExists {
                    visibilityByGuild[id] = policy
                    manageableByGuild.removeValue(forKey: id)
                    projectedIDs[id] = local.knownIDs
                    channelsByGuild.removeValue(forKey: id)
                    unfilteredChannelsByGuild.removeValue(forKey: id)
                    for (tid, thread) in threads where thread.guildID == id { threads.removeValue(forKey: tid) }
                    staleGuildProjections.remove(id)
                }
                let channels: [Channel]
                if let local, local.guildExists, local.received, local.usable {
                    channels = local.channels
                } else if local?.guildExists != false,
                          !staleGuildProjections.contains(id),
                          !(local == nil && projectedIDs[id] != nil),
                          let known = unfilteredChannelsByGuild[id] {
                    // Revalidating a non-stale list already held: the fresh policy is what matters.
                    channels = known
                } else { channels = try await service.channels(guild: id) }
                guard channelReadGeneration == read, guildReadGenerations[id] == guildRead else { return }
                guard selectionGeneration == generation, navigationIntent == intent else { return }
                for (tid, thread) in threads where thread.guildID == id && policy[tid] == .denied { threads.removeValue(forKey: tid) }
                if let local {
                    projectedIDs[id] = local.knownIDs
                    for (tid, thread) in threads where thread.guildID == id && !local.knownIDs.contains(tid) { threads.removeValue(forKey: tid) }
                    for thread in service.visibleChannels(local.threads, policy: policy) { threads[thread.id] = thread }
                }
                visibilityByGuild[id] = policy
                manageableByGuild[id] = manageable
                unfilteredChannelsByGuild[id] = channels
                listChannels(service.visibleChannels(channels, policy: policy), guild: id)
                staleGuildProjections.remove(id)
                loadError = nil
            } catch {
                guard selectionGeneration == generation, navigationIntent == intent else { return }
                loadError = ServiceErrorMessage.text(error)
                return
            }
        }
        if case .guild(let id) = newScope { await refreshReadStates(ids: Set((channelsByGuild[id] ?? []).map(\.id))) }
        guard selectionGeneration == generation, navigationIntent == intent else { return }
        // Members load in `selectChannel` through `refreshMembers`; reading them here as
        // well only doubled the FFI work on every switch.
        let destination: Snowflake?
        if let preferredChannel,
           case .guild(let id) = newScope,
           visibilityByGuild[id]?[preferredChannel] != .denied,
           channelsByGuild[id]?.contains(where: { $0.id == preferredChannel }) == true {
            destination = preferredChannel
        } else if let remembered = lastChannelByScope[newScope],
           (newScope == .home ? privateChannels.contains { $0.id == remembered } : channelsByGuild.values.joined().contains { $0.id == remembered } || threads[remembered] != nil) {
            destination = remembered
        } else {
            switch newScope {
            case .home:
                destination = privateChannels.first?.id
            case .guild(let id):
                let sections = sidebarSections(guild: id)
                // `-PaneCordInitialChannel <name>` picks another first channel (screenshots, demos).
                let name = UserDefaults.standard.string(forKey: "PaneCordInitialChannel") ?? "general"
                destination = (sections.flatMap(\.channels).first { $0.name == name } ?? sections.flatMap(\.channels).first { $0.kind.isMessageable && $0.kind != .voice })?.id
            }
        }
        showingFriends = false
        showingPulse = false
        scope = newScope
        guard let destination else {
            // Nothing to open: only now does the old channel and its subscriptions go.
            selectedChannelID = nil
            memberPresentation = nil
            await service.selectMembers(guild: nil, channel: nil)
            guard selectionGeneration == generation, navigationIntent == intent else { return }
            await service.activate(channel: nil)
            return
        }
        await select(channel: destination, intent: intent)
    }

    public func select(channel id: Snowflake, loadHistory: Bool = true, intent: UUID = UUID()) async {
        navigationIntent = intent
        searchNavigationGeneration += 1
        await selectChannel(id, loadHistory: loadHistory)
    }

    private func selectChannel(_ id: Snowflake, loadHistory: Bool = true) async {
        flushDrafts()
        showingFriends = false
        showingPulse = false
        deepLinkError = nil
        if selectedChannelID != id { interactionNotice = nil; modalForm = nil }
        if case .guild(let guild) = scope, visibilityByGuild[guild]?[id] == .denied { return }
        selectionGeneration += 1
        let generation = selectionGeneration
        autoReadLoadingSelection = true
        defer {
            if selectionGeneration == generation {
                autoReadLoadingSelection = false
                reevaluateAutoRead()
            }
        }
        if let previous = selectedChannelID, previous != id, let previousTimeline = timelines[previous] {
            rememberRecentPage(for: previous, from: previousTimeline)
        }
        selectedChannelID = id
        Task { await refreshComposerLock(id) }
        channelHistory.record(id)
        if !service.supportsReadStates { inbox.markRead(channel: id) }
        pulse.recordOpen(channel: id)
        await service.activate(channel: id)
        guard selectionGeneration == generation else { return }
        typingSelectionReady = true
        memberLoadError = nil
        memberPresentation = nil
        // History is what the user waits for, so its request starts before the member,
        // role and screening reads instead of after them.
        let isForum = selectedChannel?.kind.holdsPosts == true
        let timeline = isForum ? nil : timeline(for: id)
        let history: Task<Void, Never>? = timeline.flatMap { timeline in
            guard loadHistory else { return nil }
            // Closing the last viewer invalidates the core's pending snapshot.
            if timeline.isLoadingInitial && service.loadsChannelsOnDemand { return timeline.resync() }
            let refresh = timeline.isLoaded && service.loadsChannelsOnDemand
            return Task { if refresh { await timeline.refreshLatest(keepingPosition: true) } else { await timeline.loadInitial() } }
        }
        switch scope {
        case .guild(let guild):
            touchMembers(guild: guild)
            await service.selectMembers(guild: guild, channel: id)
            await requestMemberSync(guild: guild)
            await loadRoles(guild: guild)
            Task { await checkScreeningPrompt(guild: guild) }
        case .home: await service.selectMembers(guild: nil, channel: nil)
        }
        guard selectionGeneration == generation else { return }
        await refreshMembers()
        guard selectionGeneration == generation else { return }
        lastChannelByScope[scope] = id
        if case .guild(let guild) = scope { selectionDidChange?(ChannelSelection(guild: guild, channel: id)) }
        if !service.supportsReadStates { markRead(id) }
        guard let timeline else { return }
        startTypingSimulation(channel: id)
        guard let history else { return }
        await history.value
        guard selectionGeneration == generation, case .guild(let guild) = scope else { return }
        inbox.backfill(timeline.messages, channel: id, guild: guild, isQuiet: isQuiet(channel: id, guild: guild))
    }

    enum ThreadCreationStatus: Equatable { case pending, created(Channel), failed(String) }
    private(set) var threadCreations: [Snowflake: ThreadCreationStatus] = [:]

    /// Whether the current user may delete another member's message in this channel.
    /// An incomplete permission projection never grants it.
    public func canModerateMessages(in channel: Snowflake) -> Bool {
        guard case .guild(let guild) = scope else { return false }
        return manageableByGuild[guild]?.contains(channel) == true
    }
    func canCreateThread(from message: Message) -> Bool {
        guard let parent = selectedChannel, scope == .guild(parent.guildID), parent.threadKind == nil,
              parent.kind == .text || parent.kind == .announcement, message.channelID == parent.id,
              message.id != 0, message.delivery == .sent else { return false }
        return timelines[parent.id]?.messages.contains { $0.id == message.id && $0.delivery == .sent } == true
    }
    @discardableResult func createThread(from message: Message, name: String) async -> Channel? {
        guard canCreateThread(from: message), let parent = selectedChannel,
              (1...100).contains(name.unicodeScalars.count), threadCreations.count < 500 || threadCreations[message.id] != nil else { return nil }
        if let status = threadCreations[message.id] {
            switch status { case .pending, .created: return nil; case .failed: break }
        }
        let epoch = resetGeneration, selection = selectionGeneration
        threadCreations[message.id] = .pending
        do {
            let thread = try await service.createThread(from: message, parent: parent, name: name)
            guard epoch == resetGeneration, selection == selectionGeneration else { return nil }
            try Task.checkCancellation()
            guard canCreateThread(from: message) else { threadCreations[message.id] = nil; return nil }
            guard thread.id != 0, thread.threadKind != nil, thread.parentID == parent.id, thread.guildID == parent.guildID else {
                throw DiscordServiceError.unknownChannel
            }
            threads[thread.id] = thread
            threadCreations[message.id] = .created(thread)
            return thread
        } catch {
            guard epoch == resetGeneration, selection == selectionGeneration else { return nil }
            if Task.isCancelled || !canCreateThread(from: message) { threadCreations[message.id] = nil }
            else { threadCreations[message.id] = .failed(ServiceErrorMessage.text(error)) }
            return nil
        }
    }

    public enum ThreadActionStatus: Equatable { case pending, accepted, failed(String) }
    public private(set) var threadActions: [Snowflake: ThreadActionStatus] = [:]

    func canChangeThreadMembership(_ thread: Channel, parent: Snowflake, guild: Snowflake) -> Bool {
        scope == .guild(guild) && selectedChannelID == parent && (selectedChannel?.kind.isMessageable == true || selectedChannel?.kind.holdsPosts == true)
            && thread.id != 0 && thread.id != parent && thread.threadKind != nil
            && thread.parentID == parent && thread.guildID == guild
            && visibilityByGuild[guild]?[thread.id] != .denied
    }
    enum ThreadAction: Equatable { case membership(Bool), rename(String), archive(Bool), lock(Bool) }
    /// HTTP acceptance never replaces authoritative thread-list state.
    @discardableResult func performThreadAction(_ action: ThreadAction, thread: Channel, parent: Snowflake, guild: Snowflake) async -> Bool {
        guard canChangeThreadMembership(thread, parent: parent, guild: guild), threadActions[thread.id] != .pending,
              threadActions.count < 500 || threadActions[thread.id] != nil else { return false }
        switch action {
        case .rename(let name): guard (1...100).contains(name.unicodeScalars.count) else { return false }
        case .archive(let archived): guard let current = thread.threadArchived, current != archived else { return false }
        case .membership, .lock: break
        }
        let epoch = resetGeneration, selection = selectionGeneration
        threadActions[thread.id] = .pending
        do {
            switch action {
            case .membership(let join): try await service.setThreadMembership(thread, parent: parent, guild: guild, join: join)
            case .rename(let name): _ = try await service.editThread(thread, parent: parent, guild: guild, name: name, archived: nil)
            case .archive(let value): _ = try await service.editThread(thread, parent: parent, guild: guild, name: nil, archived: value)
            case .lock(let value): try await service.setThreadLocked(thread, locked: value)
            }
            guard resetGeneration == epoch, selectionGeneration == selection else { return false }
            try Task.checkCancellation()
            threadActions[thread.id] = .accepted
            return true
        } catch {
            guard resetGeneration == epoch, selectionGeneration == selection else { return false }
            if Task.isCancelled { threadActions[thread.id] = nil }
            else { threadActions[thread.id] = .failed(ServiceErrorMessage.text(error)) }
            return false
        }
    }
    @discardableResult func setThreadMembership(_ thread: Channel, parent: Snowflake, guild: Snowflake, join: Bool) async -> Bool {
        await performThreadAction(.membership(join), thread: thread, parent: parent, guild: guild)
    }

    public func openThread(_ thread: Channel, parent: Snowflake, guild: Snowflake) async {
        guard scope == .guild(guild), selectedChannelID == parent, thread.parentID == parent, thread.guildID == guild, visibilityByGuild[guild]?[thread.id] != .denied else { return }
        threads[thread.id] = thread
        await select(channel: thread.id)
    }

    /// Who is in one thread, or nil when the gateway has not named its roster. Only the
    /// roster event carries other members; the channel object names the account alone.
    public func threadRoster(thread: Snowflake) async -> ThreadRoster? {
        await service.threadRoster(thread: thread)
    }

    /// The member list is showing (the inspector holds it rather than the search results).
    public var isMemberListShown: Bool { isMemberListVisible && !search.isPanelVisible }

    /// View ▸ Member List and the toolbar button: from the search results it switches the
    /// inspector back to members instead of closing it.
    public func toggleMemberList() {
        if search.isPanelVisible {
            search.close()
            isMemberListVisible = true
        } else {
            isMemberListVisible.toggle()
        }
    }

    public var canNavigateBack: Bool {
        channelHistory.canGoBack || (channelHistory.current != nil && selectedChannelID != channelHistory.current)
    }

    public func goBack() async { await navigateHistory(backward: true) }
    public func goForward() async { await navigateHistory(backward: false) }

    private func navigateHistory(backward: Bool) async {
        let original = channelHistory
        let intent = beginNavigationIntent()
        searchNavigationGeneration += 1
        var returnToCurrent = backward && selectedChannelID != channelHistory.current
        while let id = returnToCurrent ? channelHistory.current : (backward ? channelHistory.back() : channelHistory.forward()) {
            returnToCurrent = false
            // Skip missing entries without deleting them. A later refresh may restore access.
            guard privateChannels.contains(where: { $0.id == id }) || guild(owningChannel: id) != nil else { continue }
            await openChannel(id)
            guard navigationIntent == intent else { return }
            if selectedChannelID == id { return }
        }
        channelHistory = original
    }

    /// Jumps to any channel (used by the quick switcher).
    public func open(channel id: Snowflake, loadHistory: Bool = true) async {
        beginNavigationIntent()
        searchNavigationGeneration += 1
        await openChannel(id, loadHistory: loadHistory)
    }

    private func openChannel(_ id: Snowflake, loadHistory: Bool = true) async {
        selectionGeneration += 1
        let generation = selectionGeneration
        if privateChannels.contains(where: { $0.id == id }) {
            scope = .home
        } else if let gid = guild(owningChannel: id) {
            if staleGuildProjections.contains(gid) {
                // Its list predates READY: reload it before opening anything from it.
                await refreshProjectedChannels(guild: gid)
                guard selectionGeneration == generation else { return }
                guard visibilityByGuild[gid]?[id] != .denied,
                      channelsByGuild[gid]?.contains(where: { $0.id == id }) == true || threads[id]?.guildID == gid else { return }
            }
            guard visibilityByGuild[gid]?[id] != .denied else { return }
            // Scope and channel change together in `selectChannel`, which also loads members.
            scope = .guild(gid)
        } else { return }
        guard selectionGeneration == generation else { return }
        await selectChannel(id, loadHistory: loadHistory)
    }

    /// Opens a parsed link against the loaded projection. A target this account cannot see
    /// sets `deepLinkError` instead of leaving the window on the previous channel.
    public func open(link: DeepLink) async {
        switch link {
        case .channel(let guild, let channel, let message):
            guard self.guild(guild) != nil else { deepLinkError = Self.unavailableLink; return }
            let intent = beginNavigationIntent()
            var openedByScope = false
            if scope != .guild(guild) || channelsByGuild[guild] == nil {
                // Go straight to the linked channel instead of opening #general first.
                await select(scope: .guild(guild), preferredChannel: channel, intent: intent)
                guard navigationIntent == intent else { return }
                // Already on the target under this same intent: a second select would fetch
                // history again and could override a newer click.
                openedByScope = selectedChannelID == channel
            }
            guard scope == .guild(guild), channelsByGuild[guild] != nil else { deepLinkError = Self.unavailableLink; return }
            guard channelsByGuild[guild]?.contains(where: { $0.id == channel }) == true || threads[channel]?.guildID == guild else {
                await openUnloadedThread(channel, guild: guild, message: message)
                return
            }
            if !openedByScope {
                await select(channel: channel, intent: intent)
                guard navigationIntent == intent else { return }
            }
            guard selectedChannelID == channel else { deepLinkError = Self.unavailableLink; return }
            if let message { await timeline(for: channel).jump(to: message) }
        case .directMessageChannel(let channel, let message):
            guard privateChannels.contains(where: { $0.id == channel }) else {
                deepLinkError = Self.unavailableLink
                return
            }
            await open(channel: channel)
            guard selectedChannelID == channel else { deepLinkError = Self.unavailableLink; return }
            if let message { await timeline(for: channel).jump(to: message) }
        case .mentionedChannel(let channel):
            if privateChannels.contains(where: { $0.id == channel }) {
                await open(link: .directMessageChannel(channel: channel, message: nil))
            } else if let guild = guild(owningChannel: channel) ?? selectedGuild?.id {
                // One that is not in any list may still be a thread of the server it is mentioned in.
                await open(link: .channel(guild: guild, channel: channel, message: nil))
            } else {
                deepLinkError = Self.unavailableLink
            }
        case .user(let user):
            guard let dm = privateChannels.first(where: { $0.recipients.contains { $0.id == user } }) else {
                deepLinkError = Self.unavailableLink
                return
            }
            await open(channel: dm.id)
            guard selectedChannelID == dm.id else { deepLinkError = Self.unavailableLink; return }
        case .guild(let guild):
            guard self.guild(guild) != nil else { deepLinkError = Self.unavailableLink; return }
            await select(scope: .guild(guild))
            guard scope == .guild(guild) else { deepLinkError = Self.unavailableLink; return }
        case .guildPage(let page):
            guard let guild = selectedGuild?.id else { deepLinkError = Self.unavailableLink; return }
            switch page {
            case .browse: menuRequest = .browseChannels(guild)
            case .customize: menuRequest = .serverAdmin(.memberOnboarding, guild)
            case .guide, .linkedRoles: break
            }
        case .invite(let code):
            // Joining is an explicit step, so the link only opens the sheet with the code.
            presentJoinServer(code: code)
        }
    }

    /// A link to a thread no listing has carried reads it once. Any navigation made while the
    /// read is in flight wins over it.
    private func openUnloadedThread(_ id: Snowflake, guild: Snowflake, message: Snowflake?) async {
        let generation = selectionGeneration, reset = resetGeneration
        let thread = try? await service.fetchThread(guild: guild, thread: id)
        guard generation == selectionGeneration, reset == resetGeneration, scope == .guild(guild) else { return }
        guard let thread, thread.guildID == guild, thread.threadKind != nil, let parent = thread.parentID,
              channelsByGuild[guild]?.contains(where: { $0.id == parent }) == true,
              visibilityByGuild[guild]?[thread.id] != .denied else {
            deepLinkError = Self.unavailableLink
            return
        }
        threads[thread.id] = thread
        await select(channel: thread.id)
        guard selectedChannelID == thread.id else { deepLinkError = Self.unavailableLink; return }
        if let message { await timeline(for: thread.id).jump(to: message) }
    }

    public func dismissDeepLinkError() { deepLinkError = nil }

    /// Opens the join sheet, optionally with a code already filled in. A deep link uses this
    /// so an invite opens the same sheet the rail's own button does.
    public func presentJoinServer(code: String? = nil) {
        pendingInviteCode = code
        isJoinServerPresented = true
    }

    /// Opens the create-server sheet. The join sheet hands over to it, so the rail keeps one
    /// entry point for both.
    public func presentCreateServer() {
        isJoinServerPresented = false
        isCreateServerPresented = true
    }

    private static var unavailableLink: String { LocalizedString.string("deeplink.unavailable") }

    /// Re-selects the channel a previous launch ended on. A guild the account has left falls
    /// through to the default scope; a channel it can no longer see leaves the scope's own
    /// fallback in place.
    private func restoreSelection(_ saved: ChannelSelection) async -> Bool {
        guard guild(saved.guild) != nil else { return false }
        // Pass the saved channel directly so startup does not open and fetch #general first.
        await select(scope: .guild(saved.guild), preferredChannel: saved.channel, intent: UUID())
        return scope == .guild(saved.guild)
    }

    public func retryNavigation() async {
        if currentUser == nil || guildNodes.isEmpty { await bootstrap() }
        else {
            if case .guild(let guild) = scope {
                let generation = selectionGeneration
                let read = channelReadGeneration
                let guildRead = guildReadGenerations[guild]
                do {
                    let policy = await service.channelVisibilities(guild: guild)
                    let channels = try await service.channels(guild: guild)
                    guard generation == selectionGeneration, read == channelReadGeneration, guildReadGenerations[guild] == guildRead else { return }
                    visibilityByGuild[guild] = policy
                    unfilteredChannelsByGuild[guild] = channels
                    listChannels(service.visibleChannels(channels, policy: policy), guild: guild)
                    loadError = nil
                } catch {
                    guard generation == selectionGeneration, read == channelReadGeneration, guildReadGenerations[guild] == guildRead else { return }
                    loadError = ServiceErrorMessage.text(error); return
                }
            }
            await select(scope: scope)
        }
    }

    public func toggleCategory(_ id: Snowflake) {
        if collapsedCategories.contains(id) { collapsedCategories.remove(id) } else { collapsedCategories.insert(id) }
    }

    public func toggleFolder(_ id: Snowflake) {
        if expandedFolders.contains(id) { expandedFolders.remove(id) } else { expandedFolders.insert(id) }
    }

    @discardableResult
    public func send(_ text: String) async -> Bool {
        guard let channel = selectedChannelID else { return false }
        return await send(text, to: channel)
    }

    private func send(_ text: String, to channel: Snowflake) async -> Bool {
        guard !isRetired, selectedChannelID == channel, let me = currentUser,
              slowmodeRemaining(for: channel) == 0,
              await timeline(for: channel).send(text, author: me, ttsAllowed: userSettings?.enableTtsCommand ?? true) else { return false }
        noteSent(to: channel)
        recordPulseOutgoing(channel: channel)
        return true
    }

    /// Per-channel slowmode cooldown deadline, recorded after a successful send.
    /// Discord enforces the cooldown server-side; this only keeps the composer honest.
    public private(set) var slowmodeUntil: [Snowflake: Date] = [:]

    /// Seconds left on a channel's slowmode cooldown, rounded up. Zero means sending is allowed.
    public func slowmodeRemaining(for channel: Snowflake, now: Date = Date()) -> Int {
        guard let until = slowmodeUntil[channel] else { return 0 }
        let remaining = until.timeIntervalSince(now)
        return remaining > 0 ? Int(remaining.rounded(.up)) : 0
    }

    /// Slowmode configured on a channel, or zero when it is off or unknown.
    public func slowmodeSeconds(for channel: Snowflake) -> Int {
        guard let gid = guild(owningChannel: channel) else { return 0 }
        return channelsByGuild[gid]?.first { $0.id == channel }?.slowmode ?? threads[channel]?.slowmode ?? 0
    }

    /// Start the local cooldown after a send. A zero or unknown slowmode records nothing.
    /// The entry clears itself at the deadline so the composer re-enables without a timer.
    public func noteSent(to channel: Snowflake, now: Date = Date()) {
        let seconds = slowmodeSeconds(for: channel)
        guard seconds > 0 else { return }
        if slowmodeUntil.count > 128 { slowmodeUntil.removeAll(keepingCapacity: true) }
        let deadline = now.addingTimeInterval(TimeInterval(seconds))
        slowmodeUntil[channel] = deadline
        let delay = max(0, deadline.timeIntervalSinceNow)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            if slowmodeUntil[channel] == deadline { slowmodeUntil.removeValue(forKey: channel) }
        }
    }

    /// Per-channel composer draft. Bounded to 200 channels and 4000 characters each.
    public func draft(for channel: Snowflake) -> String {
        if let store = currentSharedDraftStore, store.generation != draftsStoreGeneration { return "" }
        if drafts[channel] != nil { touchDraftRecency(channel) }
        return drafts[channel] ?? ""
    }
    func clearDraft(ifMatching original: String, for channel: Snowflake) {
        guard drafts[channel] == original else { return }
        setDraft("", for: channel)
    }

    public func setDraft(_ text: String, for channel: Snowflake) {
        guard !isRetired, channel != 0 else { return }
        // A model whose account was cleared underneath it (sign-out in another window)
        // must not stage new drafts into the cleared store.
        if let store = currentSharedDraftStore, store.generation != draftsStoreGeneration { return }
        if text.isEmpty {
            drafts.removeValue(forKey: channel)
            draftRecency.removeAll { $0 == channel }
        } else {
            drafts[channel] = String(text.prefix(4000))
            touchDraftRecency(channel)
            // Real LRU: evict least-recently-used channels, never an arbitrary key.
            while drafts.count > 200, let oldest = draftRecency.first {
                draftRecency.removeFirst()
                drafts.removeValue(forKey: oldest)
            }
        }
        scheduleDraftSave()
    }

    private func touchDraftRecency(_ channel: Snowflake) {
        draftRecency.removeAll { $0 == channel }
        draftRecency.append(channel)
    }

    /// Persists drafts after a short pause instead of JSON-encoding on every keystroke.
    private func scheduleDraftSave() {
        draftsSaveTask?.cancel()
        draftsSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.saveDrafts()
        }
    }

    /// Writes pending drafts now. Called on account switch, channel change and quit,
    /// so the debounce never loses the last keystrokes.
    public func flushDrafts() {
        draftsSaveTask?.cancel()
        draftsSaveTask = nil
        saveDrafts()
    }
    /// Loads this account's drafts and inbox, or clears them while signed out. Drafts and
    /// mentions are per account. Legacy blobs without an owner stay unassigned.
    func activateAccountLocalState(_ account: Snowflake?) {
        if ownsSessionServices {
            inbox.activate(account: account)
            pulse.activate(account: account)
        }
        activateDrafts(account: account)
    }

    private func activateDrafts(account: Snowflake?) {
        let incoming = account.flatMap { sharedDraftStore(for: $0) }
        if account == draftsAccount {
            // A repeated user projection is not a new sign-in. Only an account
            // transition may reattach an invalidated window to the shared store.
            return
        }
        // Persist the departing account's drafts before its in-memory copy is dropped,
        // unless they were already invalidated by a clear.
        if let departing = currentSharedDraftStore, departing.generation == draftsStoreGeneration {
            flushDrafts()
        } else if currentSharedDraftStore == nil {
            flushDrafts()
        }
        draftsSaveTask?.cancel()
        draftsSaveTask = nil
        draftsAccount = account
        draftsStoreGeneration = incoming?.generation ?? 0
        guard let account, let incoming else {
            localDrafts = [:]
            localDraftRecency = []
            return
        }
        if !incoming.loaded { loadDrafts(into: incoming, account: account) }
    }

    /// Legacy blobs have no account identifier. Preserve them on disk without
    /// exposing their contents to whichever account happens to sign in first.
    private func loadDrafts(into store: SharedDraftStore, account: Snowflake) {
        store.loaded = true
        store.drafts = [:]
        store.recency = []
        guard let defaults = localStateDefaults else { return }
        let key = Self.draftsStorageKey(account)
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            store.drafts = Self.decodeDrafts(decoded)
            store.recency = Array(store.drafts.keys)
            return
        }
    }

    private static func decodeDrafts(_ decoded: [String: String]) -> [Snowflake: String] {
        // Only the canonical decimal spelling of an id is well-formed. Aliases such as
        // "007" or "+7" would collide with "7" in a uniqueness-requiring dictionary and
        // take the valid entries down with them; skip them instead.
        var result: [Snowflake: String] = [:]
        for (key, value) in decoded {
            guard let id = UInt64(key), String(id) == key, id != 0, result[id] == nil else { continue }
            result[id] = value
        }
        return result
    }

    private func saveDrafts() {
        guard persistsDrafts, let account = draftsAccount, let defaults = localStateDefaults else { return }
        // A stale model (its account was cleared by sign-out elsewhere) writes nothing.
        if let store = sharedDraftStore(for: account), store.generation != draftsStoreGeneration { return }
        let key = Self.draftsStorageKey(account)
        if drafts.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        let encoded = Dictionary(uniqueKeysWithValues: drafts.map { (String($0.key), $0.value) })
        if let data = try? JSONEncoder().encode(encoded) {
            defaults.set(data, forKey: key)
        }
    }
    private func clearDrafts() {
        if let store = currentSharedDraftStore, store.generation != draftsStoreGeneration { return }
        draftsSaveTask?.cancel()
        draftsSaveTask = nil
        if let account = draftsAccount, let store = sharedDraftStore(for: account) {
            store.generation &+= 1
            store.drafts = [:]
            store.recency = []
            store.loaded = true
            draftsStoreGeneration = store.generation
        }
        drafts.removeAll()
        saveDrafts()
    }
    /// Explicit sign-out is the only path that discards persisted drafts.
    public func clearLocalDrafts() {
        clearDrafts()
    }
    /// Sign-out also discards the persisted inbox.
    public func clearLocalInbox() { inbox.resetForSignOut() }

    /// At most one typing request per channel every eight seconds; Discord expires
    /// the indicator after ten. Failures are silent because typing is best effort.
    public func sendTyping(channel: Snowflake) async {
        guard channel != 0 else { return }
        let now = Date()
        if let until = typingBackoffUntil, now < until { return }
        if let last = typingSentAt[channel], now.timeIntervalSince(last) < 8 { return }
        if typingSentAt.count > 128 { typingSentAt.removeAll(keepingCapacity: true) }
        typingSentAt[channel] = now
        do { try await service.sendTyping(channel: channel) }
        catch {
            // A denied or rate-limited typing call must not turn every keystroke into
            // another request. Keep the per-channel throttle and pause globally.
            typingBackoffUntil = now.addingTimeInterval(60)
        }
    }

    /// Re-reads one channel's pins and records them in the cache. Returns nil on failure.
    @discardableResult
    public func refreshPins(channel: Snowflake) async -> [Message]? {
        guard channel != 0 else { return nil }
        do {
            let pins = try await service.pins(channel: channel)
            let ids = Set(pins.map(\.id))
            pinnedMessageIDs[channel] = ids
            timelines[channel]?.applyPinState(ids)
            pinError = nil
            return pins
        } catch {
            pinError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    /// Pin or unpin one message, then fold the confirmed state into the cache.
    public func setPinned(_ message: Message, pinned: Bool) async {
        guard message.id != 0, message.channelID != 0 else {
            pinError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        let channel = message.channelID
        let cached = pinnedMessageIDs[channel] != nil
        do {
            try await service.setPin(channel: channel, message: message.id, pinned: pinned)
            pinError = nil
            if cached, let pins = try? await service.pins(channel: channel) {
                let ids = Set(pins.map(\.id))
                pinnedMessageIDs[channel] = ids
                timelines[channel]?.applyPinState(ids)
            } else {
                if pinned { pinnedMessageIDs[channel, default: []].insert(message.id) }
                else { pinnedMessageIDs[channel, default: []].remove(message.id) }
                timelines[channel]?.setPinned(id: message.id, pinned: pinned)
            }
        } catch {
            pinError = ServiceErrorMessage.text(error)
        }
    }

    @discardableResult
    public func forward(_ message: Message, to channel: Snowflake) async -> Bool {
        guard channel != 0, message.id != 0 else { return false }
        do {
            let forwarded = try await service.forwardMessage(message, to: channel)
            timelines[channel]?.receive(forwarded)
            return true
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Publish one announcement message, then fold the confirmed row into its timeline.
    @discardableResult
    public func crosspostMessage(_ message: Message) async -> Bool {
        guard message.id != 0, message.channelID != 0 else {
            announcementError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        do {
            let published = try await service.crosspostMessage(channel: message.channelID, message: message.id)
            announcementError = nil
            timelines[message.channelID]?.receive(published)
            return true
        } catch {
            announcementError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Follow one announcement channel into a target channel.
    @discardableResult
    public func followAnnouncementChannel(_ channel: Snowflake, into webhookChannel: Snowflake) async -> Bool {
        guard channel != 0, webhookChannel != 0, channel != webhookChannel else {
            announcementError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        do {
            let followed = try await service.followAnnouncementChannel(channel: channel, webhookChannel: webhookChannel)
            announcementError = nil
            followedChannels[channel] = followed
            return true
        } catch {
            announcementError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Every channel that follows this announcement channel. A failure keeps the previous list
    /// rather than blanking it, so a transient error does not look like "nobody follows this".
    public func loadChannelFollowers(_ channel: Snowflake) async {
        guard channel != 0, !isLoadingChannelFollowers else { return }
        isLoadingChannelFollowers = true
        channelFollowersError = nil
        do {
            channelFollowers[channel] = try await service.channelFollowers(channel: channel)
        } catch {
            channelFollowersError = ServiceErrorMessage.text(error)
        }
        isLoadingChannelFollowers = false
    }

    /// Stop one channel from following this announcement channel. The row is removed only after
    /// the server accepts, so a refused unfollow leaves the list truthful.
    @discardableResult
    public func unfollowChannel(_ channel: Snowflake, webhook: Snowflake) async -> Bool {
        guard channel != 0, webhook != 0, !unfollowingWebhooks.contains(webhook) else { return false }
        unfollowingWebhooks.insert(webhook)
        defer { unfollowingWebhooks.remove(webhook) }
        do {
            try await service.unfollowChannel(channel: channel, webhook: webhook)
            channelFollowers[channel]?.removeAll { $0.webhookID == webhook }
            channelFollowersError = nil
            return true
        } catch {
            channelFollowersError = ServiceErrorMessage.text(error)
            return false
        }
    }

    // MARK: Moderation and channel management

    @discardableResult
    public func modifyMember(_ member: Member, nick: String?, clearNick: Bool) async -> Bool {
        guard case .guild(let guild) = scope, member.id != 0 else { return false }
        do {
            let updated = try await service.modifyGuildMember(guild: guild, user: member.id,
                                                              nick: nick, clearNick: clearNick, roles: nil)
            if var members = membersByGuild[guild], let index = members.firstIndex(where: { $0.id == updated.id }) {
                members[index] = updated
                membersByGuild[guild] = members
            }
            if var presentation = memberPresentation,
               let index = presentation.members.firstIndex(where: { $0.id == updated.id }) {
                presentation.members[index] = updated
                memberPresentation = presentation
            }
            return true
        } catch {
            memberLoadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Replaces a member's role set. The caller passes the whole set, so adding and
    /// removing a role are the same call.
    @discardableResult
    public func setMemberRoles(_ member: Member, roles: [Snowflake]) async -> Bool {
        guard case .guild(let guild) = scope, member.id != 0, canModerate(member, in: guild) else { return false }
        do {
            let updated = try await service.modifyGuildMember(guild: guild, user: member.id,
                                                              nick: nil, clearNick: false, roles: roles)
            if var members = membersByGuild[guild], let index = members.firstIndex(where: { $0.id == updated.id }) {
                members[index] = updated
                membersByGuild[guild] = members
            }
            if var presentation = memberPresentation,
               let index = presentation.members.firstIndex(where: { $0.id == updated.id }) {
                presentation.members[index] = updated
                memberPresentation = presentation
            }
            return true
        } catch {
            memberLoadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Adds one role to one member through the dedicated route, so the member's other roles
    /// are untouched and a concurrent edit elsewhere cannot be clobbered.
    @discardableResult
    public func addRole(_ role: Role, to member: Member) async -> Bool {
        await applyRoleChange(role, to: member, adding: true)
    }

    /// Removes one role from one member, leaving their other roles alone.
    @discardableResult
    public func removeRole(_ role: Role, from member: Member) async -> Bool {
        await applyRoleChange(role, to: member, adding: false)
    }

    /// Applies one role to several members. Discord has no bulk route, so this issues one
    /// call per member and keeps going after a failure, reporting which members were refused.
    @discardableResult
    public func applyRole(_ role: Role, to members: [Member], adding: Bool, guild confirmedGuild: Snowflake? = nil) async -> BulkRoleResult {
        var result = BulkRoleResult()
        let generation = bulkSeriesGeneration
        let guildAtStart = scopedGuild
        let accountAtStart = currentUser?.id
        guard let guild = guildAtStart, confirmedGuild == nil || confirmedGuild == guild else {
            return BulkRoleResult(notAttempted: members.map(\.id))
        }
        for (index, member) in members.enumerated() {
            guard bulkSeriesAlive(generation: generation, guild: guildAtStart, account: accountAtStart) else {
                result.notAttempted = members[index...].map(\.id)
                break
            }
            var liveRole = role
            if confirmedGuild != nil {
                guard await bulkAllowed(.manageRoles, member: member, guild: guild, generation: generation, account: accountAtStart),
                      let current = assignableRoles(guild: guild).first(where: { $0.id == role.id && $0.position > 0 }) else {
                    result.notAttempted = members[index...].map(\.id)
                    break
                }
                liveRole = current
            }
            if await applyRoleChange(liveRole, to: member, adding: adding) {
                result.succeeded.append(member.id)
            } else {
                result.failed.append(member.id)
            }
        }
        return result
    }

    /// The guild of the current scope, or nil outside one.
    private var scopedGuild: Snowflake? {
        if case .guild(let guild) = scope { return guild }
        return nil
    }

    /// Re-read the gateway projection before each confirmed write. A missing
    /// standing or permission is not enough evidence to continue a series.
    private func bulkAllowed(_ flag: PermissionFlag, member: Member, guild: Snowflake, generation: UInt64,
                             account: Snowflake?) async -> Bool {
        guard account != nil, bulkSeriesAlive(generation: generation, guild: guild, account: account) else { return false }
        guard let roles = try? await service.guildRoles(guild: guild) else { return false }
        let standing = await service.guildStanding()[guild]
        let permissions = await service.guildPermissions()[guild]
        guard bulkSeriesAlive(generation: generation, guild: guild, account: account) else { return false }
        guildStandings[guild] = standing
        guildPermissionBits[guild] = permissions
        guard let standing, can(flag, in: guild) else { return false }
        let sorted = roles.sorted { $0.position > $1.position }
        if rolesByGuild[guild] != sorted { rolesByGuild[guild] = sorted }
        let target = membersByGuild[guild]?.first { $0.id == member.id } ?? member
        if standing.ownerID == account { return target.id != account }
        var highest = 0
        for role in target.roles where role.id != guild {
            guard let position = roles.first(where: { $0.id == role.id })?.position, position > 0 else { return false }
            highest = max(highest, position)
        }
        return RoleHierarchy.canModerate(standing: standing, me: account, target: target.id, targetTop: highest)
    }

    private func stopsBulkSeries(_ error: Error) -> Bool {
        switch error {
        case CoreError.AuthInvalid, CoreError.Cancelled, is CancellationError: true
        case CoreError.Http(let status, _, _) where status == 401: true
        default: false
        }
    }

    private func bulkSeriesAlive(generation: UInt64, guild: Snowflake?, account: Snowflake?) -> Bool {
        generation == bulkSeriesGeneration && !Task.isCancelled
            && scopedGuild == guild && currentUser?.id == account
    }

    private func applyRoleChange(_ role: Role, to member: Member, adding: Bool) async -> Bool {
        guard case .guild(let guild) = scope, member.id != 0, role.id != 0 else { return false }
        let account = currentUser?.id, generation = bulkSeriesGeneration
        do {
            if adding {
                try await service.addGuildMemberRole(guild: guild, user: member.id, role: role.id)
            } else {
                try await service.removeGuildMemberRole(guild: guild, user: member.id, role: role.id)
            }
            guard scopedGuild == guild, currentUser?.id == account else { return true }
            foldRole(role, into: member.id, guild: guild, adding: adding)
            return true
        } catch {
            guard scopedGuild == guild, currentUser?.id == account, generation == bulkSeriesGeneration else { return false }
            if stopsBulkSeries(error) { cancelBulkSeries() }
            memberLoadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// The role routes answer with no body, so the local member cache is updated here rather
    /// than from a response.
    private func foldRole(_ role: Role, into user: Snowflake, guild: Snowflake, adding: Bool) {
        func updated(_ member: Member) -> Member {
            var member = member
            if adding {
                if !member.roles.contains(where: { $0.id == role.id }) { member.roles.append(role) }
            } else {
                member.roles.removeAll { $0.id == role.id }
            }
            member.roles.sort { $0.position > $1.position }
            return member
        }
        if var members = membersByGuild[guild], let index = members.firstIndex(where: { $0.id == user }) {
            members[index] = updated(members[index])
            membersByGuild[guild] = members
        }
        if var presentation = memberPresentation,
           let index = presentation.members.firstIndex(where: { $0.id == user }) {
            presentation.members[index] = updated(presentation.members[index])
            memberPresentation = presentation
        }
    }

    /// Replaces one member in both caches with the record a write returned, so a nickname or a
    /// timeout shows without a second read of the whole directory.
    private func foldMember(_ member: Member, guild: Snowflake) {
        if var members = membersByGuild[guild], let index = members.firstIndex(where: { $0.id == member.id }) {
            members[index] = member
            membersByGuild[guild] = members
        }
        if var presentation = memberPresentation,
           let index = presentation.members.firstIndex(where: { $0.id == member.id }) {
            presentation.members[index] = member
            memberPresentation = presentation
        }
    }

    /// Applies one nickname to several members, or clears it with nil. Discord has no bulk
    /// route, so this issues one call per member and keeps going after a failure. The member
    /// list is refreshed once at the end rather than after every call.
    @discardableResult
    public func applyNickname(_ nickname: String?, to members: [Member], guild confirmedGuild: Snowflake? = nil) async -> BulkModerationResult {
        guard case .guild(let guild) = scope else {
            return BulkModerationResult(notAttempted: members.map(\.id))
        }
        // A series confirmed for another guild applies nowhere.
        guard confirmedGuild == nil || confirmedGuild == guild else {
            return BulkModerationResult(notAttempted: members.map(\.id))
        }
        let trimmed = nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty ?? true) ? nil : trimmed
        var result = BulkModerationResult()
        let generation = bulkSeriesGeneration
        let accountAtStart = currentUser?.id
        for (index, member) in members.enumerated() {
            guard bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) else {
                result.notAttempted = members[index...].map(\.id)
                break
            }
            if confirmedGuild != nil {
                guard await bulkAllowed(.manageNicknames, member: member, guild: guild, generation: generation, account: accountAtStart) else {
                    result.notAttempted = members[index...].map(\.id)
                    break
                }
            }
            guard member.id != 0, confirmedGuild != nil || canModerate(member, in: guild) else {
                result.failed.append(member.id)
                continue
            }
            do {
                let updated = try await service.modifyGuildMember(
                    guild: guild, user: member.id, nick: value, clearNick: value == nil, roles: nil)
                if scopedGuild == guild, currentUser?.id == accountAtStart {
                    foldMember(updated, guild: guild)
                }
                result.succeeded.append(member.id)
            } catch {
                result.failed.append(member.id)
                if bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) {
                    memberLoadError = ServiceErrorMessage.text(error)
                    if stopsBulkSeries(error) { cancelBulkSeries() }
                }
            }
        }
        return result
    }

    /// Times several members out until `until`, or clears their timeout with nil.
    @discardableResult
    public func applyTimeout(_ until: Date?, to members: [Member], guild confirmedGuild: Snowflake? = nil) async -> BulkModerationResult {
        guard case .guild(let guild) = scope else {
            return BulkModerationResult(notAttempted: members.map(\.id))
        }
        guard confirmedGuild == nil || confirmedGuild == guild else {
            return BulkModerationResult(notAttempted: members.map(\.id))
        }
        var result = BulkModerationResult()
        let generation = bulkSeriesGeneration
        let accountAtStart = currentUser?.id
        for (index, member) in members.enumerated() {
            guard bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) else {
                result.notAttempted = members[index...].map(\.id)
                break
            }
            if confirmedGuild != nil {
                guard await bulkAllowed(.moderateMembers, member: member, guild: guild, generation: generation, account: accountAtStart) else {
                    result.notAttempted = members[index...].map(\.id)
                    break
                }
            }
            guard member.id != 0, confirmedGuild != nil || canModerate(member, in: guild) else {
                result.failed.append(member.id)
                continue
            }
            do {
                let updated = try await service.timeoutGuildMember(guild: guild, user: member.id, until: until)
                if scopedGuild == guild, currentUser?.id == accountAtStart {
                    foldMember(updated, guild: guild)
                }
                result.succeeded.append(member.id)
            } catch {
                result.failed.append(member.id)
                if bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) {
                    memberLoadError = ServiceErrorMessage.text(error)
                    if stopsBulkSeries(error) { cancelBulkSeries() }
                }
            }
        }
        return result
    }

    /// Kicks several members. A member the service refuses stays in the list, so the caller
    /// can keep them selected and show the failure.
    @discardableResult
    public func kick(_ members: [Member], guild confirmedGuild: Snowflake? = nil) async -> BulkModerationResult {
        guard case .guild(let guild) = scope else {
            return BulkModerationResult(notAttempted: members.map(\.id))
        }
        guard confirmedGuild == nil || confirmedGuild == guild else {
            return BulkModerationResult(notAttempted: members.map(\.id))
        }
        var result = BulkModerationResult()
        let generation = bulkSeriesGeneration
        let accountAtStart = currentUser?.id
        for (index, member) in members.enumerated() {
            guard bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) else {
                result.notAttempted = members[index...].map(\.id)
                break
            }
            if confirmedGuild != nil {
                guard await bulkAllowed(.kickMembers, member: member, guild: guild, generation: generation, account: accountAtStart) else {
                    result.notAttempted = members[index...].map(\.id)
                    break
                }
            }
            guard member.id != 0, confirmedGuild != nil || canModerate(member, in: guild) else {
                result.failed.append(member.id)
                continue
            }
            do {
                try await service.kickGuildMember(guild: guild, user: member.id)
                result.succeeded.append(member.id)
            } catch {
                result.failed.append(member.id)
                if bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) {
                    memberLoadError = ServiceErrorMessage.text(error)
                    if stopsBulkSeries(error) { cancelBulkSeries() }
                }
            }
        }
        if !result.succeeded.isEmpty, bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) {
            await refreshMembers()
        }
        return result
    }

    /// Bans several members without deleting their messages. Discord's ban route takes one
    /// member at a time, so this is a loop like the others.
    @discardableResult
    public func ban(_ members: [Member], guild confirmedGuild: Snowflake? = nil) async -> BulkModerationResult {
        guard case .guild(let guild) = scope else {
            return BulkModerationResult(notAttempted: members.map(\.id))
        }
        guard confirmedGuild == nil || confirmedGuild == guild else {
            return BulkModerationResult(notAttempted: members.map(\.id))
        }
        var result = BulkModerationResult()
        let generation = bulkSeriesGeneration
        let accountAtStart = currentUser?.id
        for (index, member) in members.enumerated() {
            guard bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) else {
                result.notAttempted = members[index...].map(\.id)
                break
            }
            if confirmedGuild != nil {
                guard await bulkAllowed(.banMembers, member: member, guild: guild, generation: generation, account: accountAtStart) else {
                    result.notAttempted = members[index...].map(\.id)
                    break
                }
            }
            guard member.id != 0, confirmedGuild != nil || canModerate(member, in: guild) else {
                result.failed.append(member.id)
                continue
            }
            do {
                try await service.banGuildMember(guild: guild, user: member.id, deleteMessageSeconds: nil)
                result.succeeded.append(member.id)
            } catch {
                result.failed.append(member.id)
                if bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) {
                    memberLoadError = ServiceErrorMessage.text(error)
                    if stopsBulkSeries(error) { cancelBulkSeries() }
                }
            }
        }
        if !result.succeeded.isEmpty, bulkSeriesAlive(generation: generation, guild: guild, account: accountAtStart) {
            await refreshMembers()
        }
        return result
    }

    @discardableResult
    public func kickMember(_ member: Member) async -> Bool {
        guard case .guild(let guild) = scope, member.id != 0, canModerate(member, in: guild) else { return false }
        do {
            try await service.kickGuildMember(guild: guild, user: member.id)
            await refreshMembers()
            return true
        } catch {
            memberLoadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    @discardableResult
    public func banMember(_ member: Member) async -> Bool {
        guard case .guild(let guild) = scope, member.id != 0, canModerate(member, in: guild) else { return false }
        do {
            try await service.banGuildMember(guild: guild, user: member.id, deleteMessageSeconds: nil)
            await refreshMembers()
            return true
        } catch {
            memberLoadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Time a member out until `until`, or clear the timeout with nil.
    @discardableResult
    public func timeoutMember(_ member: Member, until: Date?) async -> Bool {
        guard case .guild(let guild) = scope, member.id != 0, canModerate(member, in: guild) else { return false }
        do {
            _ = try await service.timeoutGuildMember(guild: guild, user: member.id, until: until)
            await refreshMembers()
            return true
        } catch {
            memberLoadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Server-mute or server-deafen a member. At least one flag must be set.
    @discardableResult
    public func setMemberVoiceState(_ member: Member, mute: Bool?, deaf: Bool?) async -> Bool {
        guard case .guild(let guild) = scope, member.id != 0, member.id != currentUser?.id else { return false }
        do {
            _ = try await service.setMemberVoiceState(guild: guild, user: member.id, mute: mute, deaf: deaf)
            await refreshMembers()
            return true
        } catch {
            memberLoadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Move a member to another voice channel, or disconnect them with nil. The move is a
    /// member patch, so the member list is refreshed rather than the voice panel alone.
    @discardableResult
    public func moveMemberVoice(_ member: Member, to channel: Snowflake?) async -> Bool {
        guard case .guild(let guild) = scope, member.id != 0, member.id != currentUser?.id else { return false }
        do {
            _ = try await service.moveMemberVoice(guild: guild, user: member.id, channel: channel)
            await refreshMembers()
            return true
        } catch {
            memberLoadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// The voice and stage channels of one guild, in rail order, which is what a move
    /// target list offers.
    public func voiceChannels(guild: Snowflake) -> [Channel] {
        (channelsByGuild[guild] ?? [])
            .filter { $0.kind == .voice || $0.kind == .stage }
            .sorted(by: Channel.listedBefore)
    }

    /// The preview image of one live stream, or nil when Discord has none to show.
    public func streamPreview(key: String) async -> URL? {
        try? await service.streamPreview(key: key)
    }

    /// Removes one ban. The caller owns the ban list, so this only reports success.
    @discardableResult
    public func unbanMember(guild: Snowflake, user: Snowflake) async -> Bool {
        guard guild != 0, user != 0 else { return false }
        do {
            try await service.unbanGuildMember(guild: guild, user: user)
            return true
        } catch {
            memberLoadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    @discardableResult
    public func editChannel(_ channel: Channel, name: String?, topic: String?, clearTopic: Bool,
                            slowmode: Int?, nsfw: Bool?) async -> Bool {
        guard channel.id != 0, channel.guildID != 0 else { return false }
        do {
            let updated = try await service.editChannel(channel, name: name, topic: topic, clearTopic: clearTopic,
                                                        slowmode: slowmode, nsfw: nsfw)
            applyChannelEdit(updated)
            await refreshProjectedChannels(guild: channel.guildID)
            return true
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Reads every voice region Discord offers. The picker falls back to this list when the
    /// guild's own subset has not been read.
    public func loadVoiceRegions() async {
        do {
            voiceRegions = try await service.voiceRegions()
            voiceRegionError = nil
        } catch {
            voiceRegionError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads the regions a guild may pick from and caches them.
    public func loadGuildVoiceRegions(for guild: Snowflake) async {
        guard guild != 0 else {
            voiceRegionError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            guildVoiceRegionsByGuild[guild] = try await service.guildVoiceRegions(guild: guild)
            voiceRegionError = nil
        } catch {
            voiceRegionError = ServiceErrorMessage.text(error)
        }
    }

    /// The regions a picker should offer for a guild: the guild's own subset when it was
    /// read, otherwise the global list.
    public func regions(for guild: Snowflake) -> [VoiceRegion] {
        guildVoiceRegionsByGuild[guild] ?? voiceRegions
    }

    /// Pins a voice or stage channel to one region, or clears it so Discord picks the closest
    /// one per call. The PATCH response is folded into the cached channel.
    @discardableResult
    public func setChannelRegion(_ channel: Channel, region: String?) async -> Bool {
        guard channel.id != 0, channel.guildID != 0 else { return false }
        guard channel.kind == .voice || channel.kind == .stage else { return false }
        do {
            let updated = try await service.setChannelRegion(channel.id, region: region)
            applyChannelEdit(updated, includesAgeRestriction: false)
            voiceRegionError = nil
            return true
        } catch {
            voiceRegionError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Sets the line shown under a voice channel, or clears it with nil. The cached channel is
    /// updated first so the sidebar reacts immediately, and reverted if the write fails.
    @discardableResult
    public func setVoiceChannelStatus(_ channel: Channel, status: String?) async -> Bool {
        guard channel.id != 0, channel.guildID != 0 else { return false }
        guard channel.kind == .voice || channel.kind == .stage else { return false }
        let trimmed = status?.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = (trimmed?.isEmpty ?? true) ? nil : trimmed
        // The caller's snapshot may be older than the cache, so the rollback restores what the
        // sidebar is actually showing.
        let previous: String?
        if let cached = cachedChannel(channel.id, guild: channel.guildID) {
            previous = cached.voiceStatus
        } else {
            previous = channel.voiceStatus
        }
        applyVoiceStatus(wanted, to: channel.id, guild: channel.guildID)
        do {
            try await service.setVoiceChannelStatus(channel: channel.id, status: wanted)
            voiceStatusError = nil
            return true
        } catch {
            applyVoiceStatus(previous, to: channel.id, guild: channel.guildID)
            voiceStatusError = ServiceErrorMessage.text(error)
            return false
        }
    }

    private func cachedChannel(_ channel: Snowflake, guild: Snowflake) -> Channel? {
        (channelsByGuild[guild] ?? unfilteredChannelsByGuild[guild] ?? [])
            .first { $0.id == channel }
    }

    private func applyVoiceStatus(_ status: String?, to channel: Snowflake, guild: Snowflake) {
        func merge(_ list: inout [Channel]) {
            guard let index = list.firstIndex(where: { $0.id == channel }) else { return }
            list[index].voiceStatus = status
        }
        if unfilteredChannelsByGuild[guild] != nil { merge(&unfilteredChannelsByGuild[guild]!) }
        if channelsByGuild[guild] != nil { merge(&channelsByGuild[guild]!) }
    }

    /// Apply the fields an edit can change from the PATCH response, so the composer and
    /// sidebar see the new slowmode before the gateway echo arrives. Unread state is kept.
    private func applyChannelEdit(_ updated: Channel, includesAgeRestriction: Bool = true) {
        let guild = updated.guildID
        func merge(_ list: inout [Channel]) {
            guard let index = list.firstIndex(where: { $0.id == updated.id }) else { return }
            list[index].name = updated.name
            list[index].topic = updated.topic
            if includesAgeRestriction { list[index].isNSFW = updated.isNSFW }
            list[index].slowmode = updated.slowmode
            list[index].rtcRegion = updated.rtcRegion
        }
        if unfilteredChannelsByGuild[guild] != nil { merge(&unfilteredChannelsByGuild[guild]!) }
        if channelsByGuild[guild] != nil { merge(&channelsByGuild[guild]!) }
        if threads[updated.id] != nil {
            threads[updated.id]?.name = updated.name
            threads[updated.id]?.topic = updated.topic
            threads[updated.id]?.slowmode = updated.slowmode
        }
    }

    @discardableResult
    public func createChannel(guild: Snowflake, name: String, kind: ChannelKind,
                              parent: Snowflake?, topic: String?,
                              region: String? = nil) async -> Channel? {
        guard guild != 0 else { return nil }
        do {
            let channel = try await service.createGuildChannel(guild: guild, name: name, kind: kind,
                                                               parent: parent, topic: topic,
                                                               region: region)
            await refreshProjectedChannels(guild: guild)
            return channel
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    @discardableResult
    public func deleteChannel(_ channel: Channel) async -> Bool {
        guard channel.id != 0, channel.guildID != 0 else { return false }
        do {
            try await service.deleteChannel(channel.id)
            if selectedChannelID == channel.id { selectedChannelID = nil }
            await refreshProjectedChannels(guild: channel.guildID)
            return true
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    @discardableResult
    public func createGroupDM(recipients: [Snowflake]) async -> PrivateChannel? {
        do {
            let intent = beginNavigationIntent(), selection = selectionGeneration, epoch = resetGeneration
            let channel = try await service.createGroupDM(recipients: recipients)
            guard !isRetired, resetGeneration == epoch else { return nil }
            await refreshAccount()
            guard !isRetired, resetGeneration == epoch else { return nil }
            if !privateChannels.contains(where: { $0.id == channel.id }) { privateChannels.insert(channel, at: 0) }
            if navigationIntent == intent, selectionGeneration == selection, !Task.isCancelled {
                await open(channel: channel.id)
            }
            return channel
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    @discardableResult
    public func editGroupDM(_ channel: Snowflake, name: String? = nil, clearName: Bool = false,
                            icon: String? = nil, clearIcon: Bool = false) async -> Bool {
        guard privateChannels.contains(where: { $0.id == channel && $0.isGroup }) else { return false }
        let epoch = resetGeneration
        do {
            let updated = try await service.editGroupDM(channel: channel, name: name, clearName: clearName,
                                                        icon: icon, clearIcon: clearIcon)
            guard resetGeneration == epoch else { return false }
            guard updated.id == channel, updated.isGroup else { throw DiscordServiceError.unknownChannel }
            if (icon != nil && updated.iconURL == nil) || (clearIcon && updated.iconURL != nil) {
                loadError = LocalizedString.string("chat.header.groupIconFailed")
                return false
            }
            foldPrivateChannel(updated)
            await refreshAccount()
            return resetGeneration == epoch
        } catch {
            guard resetGeneration == epoch else { return false }
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    @discardableResult
    public func addGroupRecipient(_ channel: Snowflake, user: Snowflake) async -> Bool {
        guard canAddGroupRecipient(channel), addableGroupRecipients(channel).contains(where: { $0.id == user }) else {
            loadError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return false
        }
        do {
            try await service.addGroupRecipient(channel: channel, user: user)
            await reloadPrivateChannels()
            await refreshAccount()
            return true
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    @discardableResult
    public func removeGroupRecipient(_ channel: Snowflake, user: Snowflake) async -> Bool {
        do {
            try await service.removeGroupRecipient(channel: channel, user: user)
            await reloadPrivateChannels()
            await refreshAccount()
            return true
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Replaces one cached direct message with the server's copy, so a rename shows up
    /// without waiting for a full account refresh.
    private func foldPrivateChannel(_ channel: PrivateChannel) {
        guard let index = privateChannels.firstIndex(where: { $0.id == channel.id }) else { return }
        privateChannels[index] = channel
    }

    /// Re-reads the direct-message list after a mutation that returns no body. A failed read
    /// leaves the previous list in place rather than emptying it.
    private func reloadPrivateChannels() async {
        guard let channels = try? await service.privateChannels() else { return }
        privateChannels = channels
    }

    /// The recipients of one group DM, in the order the projection reports them.
    public func groupDMRecipients(_ channel: Snowflake) -> [User] {
        privateChannels.first { $0.id == channel }?.recipients ?? []
    }

    /// The friends who could still be added to a group DM: everyone the account is friends
    /// with, minus the people already in it and minus the signed-in user.
    public func addableGroupRecipients(_ channel: Snowflake) -> [User] {
        let existing = Set(groupDMRecipients(channel).map(\.id))
        let me = currentUser?.id
        var seen: Set<Snowflake> = []
        return friends.filter { $0.kind == 1 }.compactMap(\.user).filter { user in
            guard user.id != me, !existing.contains(user.id) else { return false }
            return seen.insert(user.id).inserted
        }
    }

    /// Whether one more recipient can be added. Discord caps a group DM at ten people, and a
    /// channel this client does not know cannot take one at all.
    public func canAddGroupRecipient(_ channel: Snowflake) -> Bool {
        guard let group = privateChannels.first(where: { $0.id == channel }), group.isGroup else { return false }
        let others = group.recipients.filter { $0.id != currentUser?.id }
        return Set(others.map(\.id)).count < Self.maximumGroupRecipients
    }

    @discardableResult
    public func leaveConversation(_ channel: Snowflake) async -> Bool {
        do {
            try await service.leaveGroupDM(channel)
            if selectedChannelID == channel { await selectFriends() }
            // Drop the row locally first: the account projection may not have caught up, and
            // a conversation this account has left must not stay in the list.
            privateChannels.removeAll { $0.id == channel }
            await refreshAccount()
            return true
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    @discardableResult
    public func joinInvite(_ code: String) async -> JoinedGuild? {
        do {
            let guild = try await service.joinInvite(code: code)
            await refreshAccount()
            return guild
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    @discardableResult
    public func leaveGuild(_ guild: Snowflake) async -> Bool {
        do {
            try await service.leaveGuild(guild)
            if case .guild(let selected) = scope, selected == guild { await select(scope: .home) }
            await refreshAccount()
            return true
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Search the guild member index on demand. Empty queries return no remote result.
    public func searchMembers(_ query: String) async -> [Member] {
        guard case .guild(let guild) = scope else { return [] }
        memberSearchGeneration &+= 1
        let generation = memberSearchGeneration
        do {
            let result = try await service.searchGuildMembers(guild: guild, query: query, limit: 100)
            guard generation == memberSearchGeneration,
                  case .guild(let current) = scope, current == guild else { return [] }
            return result
        } catch {
            guard generation == memberSearchGeneration,
                  case .guild(let current) = scope, current == guild else { return [] }
            memberLoadError = ServiceErrorMessage.text(error)
            return []
        }
    }

    /// The badge catalog of one user, or of the signed-in account when `user` is nil. Cached
    /// per user so reopening a profile does not refetch.
    public func loadUserBadges(_ user: Snowflake?) async -> [UserBadge] {
        guard user != 0 else { return [] }
        let target = user == currentUser?.id ? nil : user
        let key = target ?? 0
        if let cached = badgesByUser[key] { return cached }
        let session = resetGeneration
        let revision = badgeReadGeneration
        do {
            let badges = try await service.userBadges(user: target)
            guard session == resetGeneration, key != 0 || revision == badgeReadGeneration else { return [] }
            badgesByUser[key] = badges
            return badges
        } catch {
            return []
        }
    }

    /// The catalog artwork for one profile effect, or nil when the catalog has no usable effect
    /// for that SKU. A failed read is not cached, so a transient error can be retried.
    public func loadProfileEffect(_ sku: Snowflake?) async -> ProfileEffect? {
        guard let sku, sku != 0 else { return nil }
        if let cached = profileEffectsBySKU[sku] { return cached }
        do {
            let effect = try await service.profileEffect(sku: sku)
            profileEffectsBySKU[sku] = effect
            return effect
        } catch {
            return nil
        }
    }

    /// The catalog artwork for one profile frame. A failure is not cached, so a transient error
    /// does not pin the card to "no frame" for the session.
    public func loadProfileFrame(_ sku: Snowflake?) async -> ProfileFrame? {
        guard let sku, sku != 0 else { return nil }
        if let cached = profileFramesBySKU[sku] { return cached }
        do {
            let frame = try await service.profileFrame(sku: sku)
            profileFramesBySKU[sku] = frame
            return frame
        } catch {
            return nil
        }
    }

    enum RingAction {
        case ring(Snowflake?)
        case stop
    }

    // Serialize writes per channel. If a slow ring finishes after a stop, Discord
    // would otherwise start ringing again even if we discarded the local result.
    @ObservationIgnored private var ringWrites: [Snowflake: (id: UInt64, action: RingAction, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var ringRevision: UInt64 = 0

    @discardableResult
    func enqueueRing(_ action: RingAction, channel: Snowflake, forVoice: Bool = false) -> Task<Void, Never>? {
        guard !isRetired, channel != 0, let me = currentUser?.id else { return nil }
        if case .stop = action { ringingChannels.remove(channel) }
        ringRevision &+= 1
        let id = ringRevision, session = resetGeneration, previous = ringWrites[channel]?.task
        let start = voice.channelStartTime
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                if ringWrites[channel]?.id == id { ringWrites[channel] = nil }
            }
            guard !Task.isCancelled, !isRetired, session == resetGeneration, currentUser?.id == me else { return }
            if forVoice, voice.channel != channel || voice.channelStartTime != start { return }
            do {
                switch action {
                case .ring(let recipient): try await service.ringCall(channel: channel, recipient: recipient)
                case .stop: try await service.stopRinging(channel: channel)
                }
                guard !Task.isCancelled, !isRetired, session == resetGeneration,
                      currentUser?.id == me, ringWrites[channel]?.id == id else { return }
                if case .ring = action {
                    if forVoice, voice.channel != channel {
                        enqueueRing(.stop, channel: channel)
                        return
                    }
                    guard !forVoice || voice.channelStartTime == start else { return }
                    ringingChannels.insert(channel)
                }
                if ringRevision == id { ringError = nil }
            } catch {
                guard !Task.isCancelled, !isRetired, session == resetGeneration, currentUser?.id == me, ringRevision == id,
                      !forVoice || (voice.channel == channel && voice.channelStartTime == start) else { return }
                ringError = ServiceErrorMessage.text(error)
            }
        }
        ringWrites[channel] = (id, action, task)
        return task
    }

    /// Ring one member, or everyone in a group conversation when recipient is nil.
    public func ringCall(_ channel: Snowflake, recipient: Snowflake? = nil) async {
        await enqueueRing(.ring(recipient), channel: channel)?.value
    }

    public func stopRinging(_ channel: Snowflake) async {
        await enqueueRing(.stop, channel: channel)?.value
    }

    public func isRinging(_ channel: Snowflake) -> Bool { ringingChannels.contains(channel) }

    /// Whether the caller hears it ring: while the caller waits alone and Discord still rings
    /// somebody. In a group it is quiet as soon as one person has joined, though others still ring.
    private var hearsOutgoingRing: Bool {
        guard !isRetired, let channel = voice.channel, isRinging(channel), !voice.outputBlocked,
              let me = currentUser?.id, let call = dmCall(channel: channel) else { return false }
        return !call.unavailable && call.ringing.contains { $0 != me }
            && !voice.participants.contains { $0.user != me }
    }

    /// Follows the state itself, so the tone also stops with no window open.
    private func followOutgoingRing() {
        let rings = withObservationTracking { hearsOutgoingRing } onChange: { [weak self] in
            Task { @MainActor in self?.followOutgoingRing() }
        }
        DiscordSound.outgoingCall.setRinging(rings, for: outgoingRingOwner)
    }

    private func canCall(_ channel: PrivateChannel) -> Bool {
        channel.isGroup || (!channel.isMessageRequest && relationship(of: channel)?.kind != RelationshipKind.blocked.rawValue)
    }

    private func callConversation(_ id: Snowflake) -> PrivateChannel? {
        guard !isRetired, id != 0 else { return nil }
        return privateChannels.first { $0.id == id && canCall($0) }
    }

    /// An unknown or pending conversation must not mask a later actionable ring.
    public var incomingCall: DiscordCall? {
        dmCalls.first { isIncomingCall($0) && callConversation($0.channelID) != nil }
    }

    public var incomingCallChannel: PrivateChannel? {
        guard let call = incomingCall else { return nil }
        return callConversation(call.channelID)
    }

    public func answerCall(_ channel: Snowflake) async {
        guard let call = dmCall(channel: channel), isIncomingCall(call) else { return }
        joinCall(channel)
    }

    public func declineCall(_ channel: Snowflake) async {
        guard let call = dmCall(channel: channel), isIncomingCall(call), callConversation(channel) != nil else { return }
        if voice.pendingSwitch?.channel == channel { voice.cancelSwitch() }
        await dismissRing(channel)?.value
    }

    private func dismissRing(_ channel: Snowflake) -> Task<Void, Never>? {
        guard let me = currentUser?.id, let index = dmCalls.firstIndex(where: { $0.channelID == channel }),
              dmCalls[index].isRinging(me), !dmCalls[index].unavailable else { return nil }
        voice.dismissedIncomingRings.insert(channel)
        dmCalls[index].ringing.removeAll { $0 == me }
        syncIncomingCallAlert()
        return enqueueRing(.stop, channel: channel)
    }

    /// A switch can be cancelled or fail. Only a connected voice leg may ring
    /// recipients or acknowledge an incoming call.
    func startPrivateCall(_ channel: PrivateChannel) {
        guard !isRetired, let me = currentUser?.id, voice.isAvailable, channel.id != 0,
              voice.channel != channel.id else { return }
        let call = dmCall(channel: channel.id)
        let current = privateChannels.first { $0.id == channel.id }
        guard current != nil || call != nil, call?.unavailable != true else { return }
        let channel = current ?? channel
        guard canCall(channel) else { return }
        let session = resetGeneration
        ringRevision &+= 1
        ringError = nil
        voice.requestJoin(guild: 0, channel: channel.id, name: channel.displayName) { [weak self] in
            guard let self, !self.isRetired, self.resetGeneration == session, self.currentUser?.id == me,
                  self.voice.channel == channel.id else { return }
            let live = self.dmCall(channel: channel.id)
            if live?.isRinging(me) == true {
                _ = self.dismissRing(channel.id)
            } else if call == nil, live?.unavailable != true, let channel = self.callConversation(channel.id) {
                let recipient = channel.isGroup ? nil : channel.recipients.first?.id
                self.enqueueRing(.ring(recipient), channel: channel.id, forVoice: true)
            }
        }
    }

    func leavePrivateCall(_ channel: Snowflake) {
        guard !isRetired, voice.channel == channel else { return }
        voice.stop()
        if isRinging(channel) { enqueueRing(.stop, channel: channel) }
    }

    /// A stale join action must not initiate a new call.
    public func joinCall(_ channel: Snowflake) {
        guard let conversation = callConversation(channel), dmCall(channel: channel) != nil else { return }
        startPrivateCall(conversation)
    }

    /// Record an emoji burst somebody sent into a voice channel. Only the newest burst per
    /// channel is kept, because a burst is drawn once and then forgotten.
    public func receiveVoiceChannelEffect(_ effect: VoiceChannelEffect) {
        guard effect.channelID != 0 else { return }
        voiceChannelEffects[effect.channelID] = effect
    }

    /// Send one emoji burst into the voice channel this account sits in. A unicode emoji
    /// carries its name; a custom one carries its id.
    public func sendVoiceChannelEffect(_ emoji: String, emojiID: Snowflake? = nil,
                                       animationID: UInt32 = 0) async {
        guard let channel = voice.channel, channel != 0 else { return }
        do {
            try await service.sendVoiceChannelEffect(channel: channel, emojiID: emojiID,
                                                     emojiName: emojiID == nil ? emoji : nil,
                                                     animationID: animationID)
            voiceEffectError = nil
        } catch {
            voiceEffectError = ServiceErrorMessage.text(error)
        }
    }

    /// Reconstruct display settings from the server-ordered owned catalog. Opening
    /// the editor is read-only. Staff is pinned and omitted from settings writes.
    public func loadBadgeSettings() async {
        guard currentUser != nil, !isSavingBadgeSettings else { return }
        badgeReadGeneration &+= 1
        let generation = badgeReadGeneration
        editableBadges = nil
        badgeSettingsError = nil
        do {
            let owned = try await service.editableBadges()
            guard generation == badgeReadGeneration, !Task.isCancelled else { return }
            badgeSettings = BadgeSettings(order: owned.filter { !$0.hidden && $0.id != 22 }.map(\.id),
                                         hidden: owned.filter(\.hidden).map(\.id))
            editableBadges = owned
        } catch {
            guard generation == badgeReadGeneration, !Task.isCancelled else { return }
            badgeSettingsError = ServiceErrorMessage.text(error)
        }
    }

    @discardableResult
    public func saveBadgeSettings(_ settings: BadgeSettings) async -> Bool {
        guard !isSavingBadgeSettings, let owned = editableBadges else { return false }
        let ids = settings.order + settings.hidden
        guard ids.count == Set(ids).count, Set(ids) == Set(owned.map(\.id).filter { $0 != 22 }),
              !settings.hidden.contains(where: BadgeSettings.isFixed) else { return false }
        if settings == badgeSettings { return true }
        let session = resetGeneration
        isSavingBadgeSettings = true
        defer { if session == resetGeneration { isSavingBadgeSettings = false } }
        do {
            let saved = try await service.saveBadgeSettings(settings)
            guard session == resetGeneration else { return false }
            badgeSettings = saved
            badgeSettingsError = nil
            badgeReadGeneration &+= 1
            badgesByUser[0] = nil
            let byID = Dictionary(uniqueKeysWithValues: owned.map { ($0.id, $0) })
            editableBadges = ([22] + saved.order + saved.hidden).compactMap { id in
                guard var badge = byID[id] else { return nil }
                badge.hidden = saved.isHidden(id)
                return badge
            }
            return true
        } catch {
            guard session == resetGeneration else { return false }
            badgeSettingsError = ServiceErrorMessage.text(error)
            return false
        }
    }

    /// Hide or show one badge and write the result.
    @discardableResult
    public func setBadgeHidden(_ badge: UInt32, _ hidden: Bool) async -> Bool {
        var settings = badgeSettings
        settings.setHidden(badge, hidden)
        return await saveBadgeSettings(settings)
    }

    /// Move one badge within the visible order and write the result.
    @discardableResult
    public func moveBadge(_ badge: UInt32, to index: Int) async -> Bool {
        var settings = badgeSettings
        settings.move(badge, to: index)
        return await saveBadgeSettings(settings)
    }

    /// The public card of one guild, cached per guild. A failure leaves the previous card in
    /// place so a reopened sheet still shows what it had.
    public func loadGuildProfile(_ guild: Snowflake) async -> GuildProfile? {
        guard guild != 0 else { return nil }
        do {
            let profile = try await service.guildProfile(guild: guild)
            guildProfiles[guild] = profile
            guildProfileError = nil
            return profile
        } catch {
            guildProfileError = ServiceErrorMessage.text(error)
            return guildProfiles[guild]
        }
    }

    /// The cached card for one guild, or nil before the first load.
    public func guildProfile(_ guild: Snowflake) -> GuildProfile? {
        guildProfiles[guild]
    }

    /// Search the guild directory with the full filter set. Unlike `searchMembers(_:)` this
    /// reports the total match count and a cursor, so a caller can page a large guild.
    public func searchMembers(guild: Snowflake, filter: MemberSearchFilter) async -> MemberSearchPage {
        guard guild != 0 else { return .empty }
        do {
            return try await service.searchMembers(guild: guild, filter: filter)
        } catch {
            memberLoadError = ServiceErrorMessage.text(error)
            return .empty
        }
    }

    /// Every member holding one role, walking the cursor until the guild runs out. The
    /// caller gets the whole list, not a page, because a role rarely holds more than a few
    /// hundred members and the sheet shows them all at once.
    public func membersHolding(role: Snowflake, guild: Snowflake, limit: Int = 5) async -> [Member] {
        guard guild != 0, role != 0 else { return [] }
        var collected: [Member] = []
        var filter = MemberSearchFilter.holding(role)
        for _ in 0..<max(1, limit) {
            let page = await searchMembers(guild: guild, filter: filter)
            collected.append(contentsOf: page.members)
            guard let next = page.next else { break }
            filter.after = next
        }
        return collected
    }

    public func loadProfile(user: Snowflake) async -> UserProfile? {
        guard user != 0 else { return nil }
        var guild: Snowflake?
        if case .guild(let id) = scope { guild = id }
        do {
            var profile = try await service.userProfile(user: user, guild: guild)
            let guildNames = Dictionary(allGuilds.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            for index in profile.mutualGuilds.indices {
                let mutual = profile.mutualGuilds[index]
                if mutual.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                    profile.mutualGuilds[index].name = guildNames[mutual.id]
                }
            }
            return profile
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return nil
        }
    }

    var accountProfileScope: AccountProfileScope? {
        currentUser.map { AccountProfileScope(userID: $0.id, generation: resetGeneration) }
    }

    func accountProfile(scope: AccountProfileScope, patch: AccountProfilePatch? = nil) async throws -> AccountProfileDetails {
        guard accountProfileScope == scope else { throw CancellationError() }
        try Task.checkCancellation()
        let profile = try await service.accountProfile(user: scope.userID, patch: patch)
        guard accountProfileScope == scope else { throw CancellationError() }
        try Task.checkCancellation()
        return profile
    }

    /// Update the authenticated user's presence. The gateway keeps the latest value
    /// and re-sends it after reconnect.
    public func setPresence(_ status: PresenceStatus, customStatus: String?) async {
        do {
            try await service.setPresence(status: status, customStatus: customStatus)
            guard var user = currentUser else { return }
            user.status = status
            user.customStatusText = customStatus
            if let customStatus {
                user.activities = customStatus.isEmpty ? [] : [customStatus]
            } else {
                user.activities = []
            }
            currentUser = user
        } catch {
            loadError = ServiceErrorMessage.text(error)
        }
    }

    /// Rename the account and/or replace its avatar. `avatar` is a base64 data URI.
    public func updateProfile(username: String?, globalName: String?, avatar: String?, clearAvatar: Bool) async {
        do {
            currentUser = try await service.modifyCurrentUser(username: username, globalName: globalName,
                                                              avatar: avatar, clearAvatar: clearAvatar)
            accountSettingsError = nil
        } catch {
            accountSettingsError = ServiceErrorMessage.text(error)
        }
    }

    /// Modify only the supplied account settings, then re-read the projection so the
    /// cached user carries the new status.
    public func updateAccountSettings(_ patch: AccountSettingsPatch) async {
        do {
            try await service.modifyUserSettings(patch)
            currentUser = try await service.currentUser()
            accountSettingsError = nil
        } catch {
            accountSettingsError = ServiceErrorMessage.text(error)
        }
    }

    /// Write the supplied preferences, then fold the projection back so the pane shows
    /// what the core stored. A service without a projection keeps the patch locally.
    public func setUserSettings(_ patch: AccountSettingsPatch) async {
        do {
            try await service.modifyUserSettings(patch)
            let projected = await service.userSettings()
            userSettings = projected ?? (userSettings ?? UserSettings()).merging(patch)
            accountSettingsError = nil
        } catch {
            accountSettingsError = ServiceErrorMessage.text(error)
        }
    }

    /// Reads the signed-in sessions and the authorized applications. The pane calls this
    /// on every open, so a change made elsewhere shows up instead of a stale list. A
    /// failure leaves both lists untouched.
    public func loadSessions() async {
        isLoadingSessions = true
        defer { isLoadingSessions = false }
        do {
            let sessions = try await service.activeSessions()
            let applications = try await service.authorizedApplications()
            activeSessions = sessions
            authorizedApplications = applications
            sessionsError = nil
        } catch {
            sessionsError = ServiceErrorMessage.text(error)
        }
    }

    /// Ends one signed-in session. The session this app is using is never revoked, and a
    /// failure surfaces through `sessionsError` and leaves the list untouched.
    public func revokeSession(_ session: String) async {
        guard let entry = activeSessions.first(where: { $0.id == session }) else {
            sessionsError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        guard !entry.isCurrent else {
            sessionsError = ServiceErrorMessage.text(DiscordServiceError.sendFailed("current session"))
            return
        }
        do {
            try await service.revokeSession(session)
            sessionsError = nil
            activeSessions.removeAll { $0.id == session }
        } catch {
            sessionsError = ServiceErrorMessage.text(error)
        }
    }

    /// Revokes one authorized application. A failure surfaces through `sessionsError` and
    /// leaves the list untouched.
    public func revokeAuthorizedApplication(_ application: Snowflake) async {
        guard authorizedApplications.contains(where: { $0.id == application }) else {
            sessionsError = ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        do {
            try await service.revokeAuthorizedApplication(application)
            sessionsError = nil
            authorizedApplications.removeAll { $0.id == application }
        } catch {
            sessionsError = ServiceErrorMessage.text(error)
        }
    }

    /// The rows of the inbox. Those for everyone or a role are left out while their channel is muted.
    var inboxEntries: [MentionInboxEntry] {
        var quiet: [Snowflake: Bool] = [:]
        return inbox.entries.filter { entry in
            guard entry.isForMany, let guild = entry.guild else { return true }
            if let known = quiet[entry.channel] { return !known }
            let isQuiet = isQuiet(channel: entry.channel, guild: guild)
            quiet[entry.channel] = isQuiet
            return !isQuiet
        }
    }
    var unreadMentions: Int { inboxEntries.count(where: \.isUnread) }

    /// Whether the account muted a channel or its category. A muted server still lets everyone be
    /// pinged, as Discord does, unless that is suppressed too; the core decides that for new messages.
    private func isQuiet(channel: Snowflake, guild: Snowflake) -> Bool {
        if notificationChoice(guild: guild, channel: channel).isMuted() { return true }
        let known = (unfilteredChannelsByGuild[guild] ?? channelsByGuild[guild] ?? []).first { $0.id == channel }
        return known?.parentID.map { notificationChoice(guild: guild, channel: $0).isMuted() } ?? false
    }

    /// Records inbox entries independently of the local desktop switches.
    public func handleNotification(_ event: IncomingNotification) {
        handleNotification(event, reading: WindowModelRegistry.shared.readingChannel(for: self))
    }

    func handleNotification(_ event: IncomingNotification, reading channel: Snowflake?) {
        inbox.record(event)
        recordPulse(event, reading: channel)
        var stamped = event
        stamped.account = currentUser?.id
        NotificationDelivery.live.deliver(
            stamped,
            selectedChannel: channel,
            presence: currentUser?.status ?? .offline,
            preferences: NotificationPreferencesStore().load()
        )
    }

    /// Applies one notification response through the existing selection, send and read
    /// paths. A channel this account can no longer see sets `deepLinkError`.
    public func performNotificationAction(_ intent: NotificationIntent) async {
        await performNotificationAction(intent, account: currentUser?.id)
    }

    /// Applies one notification response. An intent stamped for another account is
    /// never opened or answered as the active account: the session router switches
    /// to that account first (or ignores it when the account is gone).
    public func performNotificationAction(_ intent: NotificationIntent, account: Snowflake?) async {
        if let account, account != currentUser?.id {
            if let router = notificationAccountRouter { await router(account, intent) }
            return
        }
        switch intent {
        case .ignore:
            return
        case .open(let channel, let message, let guild):
            if let guild {
                await open(link: .channel(guild: guild, channel: channel, message: message))
                return
            }
            guard await openNotificationChannel(channel) else { return }
            await timeline(for: channel).jump(to: message)
        case .reply(let channel, let text, let guild):
            if let guild {
                await open(link: .channel(guild: guild, channel: channel, message: nil))
                guard scope == .guild(guild), selectedChannelID == channel,
                      notificationChannelIsVisible(channel), currentUser?.id == account else { return }
            } else {
                guard await openNotificationChannel(channel) else { return }
            }
            let remaining = slowmodeRemaining(for: channel)
            guard remaining == 0 else {
                deepLinkError = LocalizedString.string("notification.error.slowmode", remaining)
                return
            }
            // A failed send marks the message and sets the timeline's own banner, which is
            // visible because the channel is now selected.
            _ = await send(text, to: channel)
        case .markRead(let channel, let message, let guild):
            // Acknowledging a banner must not navigate away from the current channel.
            if let guild, !notificationChannelIsVisible(channel), self.guild(guild) != nil {
                let read = channelReadGeneration
                let policy = await service.channelVisibilities(guild: guild)
                guard let channels = try? await service.channels(guild: guild),
                      channelReadGeneration == read, self.guild(guild) != nil,
                      currentUser?.id == account,
                      service.visibleChannels(channels, policy: policy).contains(where: { $0.id == channel }) else {
                    deepLinkError = Self.unavailableLink
                    return
                }
            } else if !notificationChannelIsVisible(channel) {
                deepLinkError = Self.unavailableLink
                return
            }
            await acknowledgeNotification(channel: channel, message: message)
        }
    }

    /// Whether the loaded projection still contains one channel.
    private func notificationChannelIsVisible(_ channel: Snowflake) -> Bool {
        privateChannels.contains { $0.id == channel }
            || channelsByGuild.values.contains { $0.contains { $0.id == channel } }
            || threads[channel] != nil
    }

    /// Selects a notification's channel, or reports it as unavailable.
    private func openNotificationChannel(_ channel: Snowflake) async -> Bool {
        guard notificationChannelIsVisible(channel) else {
            deepLinkError = Self.unavailableLink
            return false
        }
        await open(channel: channel)
        guard selectedChannelID == channel else {
            deepLinkError = Self.unavailableLink
            return false
        }
        return true
    }

    private func acknowledgeAndUpdateInbox(channel: Snowflake, message: Snowflake) async throws {
        let epoch = resetGeneration
        try await service.acknowledge(channel: channel, message: message)
        guard !isRetired, epoch == resetGeneration else { throw CancellationError() }
        inbox.markRead(channel: channel, through: message)
    }

    /// Acknowledges one channel up to the notified message through the read path.
    private func acknowledgeNotification(channel: Snowflake, message: Snowflake) async {
        guard service.supportsReadStates else {
            markRead(channel)
            inbox.markRead(channel: channel, through: message)
            return
        }
        do {
            try await acknowledgeAndUpdateInbox(channel: channel, message: message)
            await refreshReadStates(ids: [channel])
        } catch {
            deepLinkError = ServiceErrorMessage.text(error)
        }
    }

    private func markRead(_ channel: Snowflake) {
        for (gid, list) in channelsByGuild {
            if let index = list.firstIndex(where: { $0.id == channel }) {
                channelsByGuild[gid]?[index].hasUnread = false
                channelsByGuild[gid]?[index].mentionCount = 0
            }
        }
        if let index = privateChannels.firstIndex(where: { $0.id == channel }) {
            privateChannels[index].hasUnread = false
            privateChannels[index].mentionCount = 0
        }
    }

    /// Re-read only cached channels, never infer from message history.
    public func refreshReadStates(ids: Set<Snowflake>, all: Bool = false) async {
        guard service.supportsReadStates else { return }
        let cached = Set(privateChannels.map(\.id) + channelsByGuild.values.flatMap { $0.map(\.id) })
        let requested = all ? cached : cached.intersection(ids)
        readStates.invalidate(requested)
        reevaluateAutoRead()
        await readStates.refresh(ids: requested, service: service)
        guildMentionCounts = await service.guildMentionCounts()
        for id in requested {
            if let marker = readStates.states[id]?.acknowledgedID { autoRead.observeAcknowledged(channel: id, message: marker) }
        }
        if !isRetired {
            // Bulk acknowledgements and reads from other devices arrive via the projection.
            inbox.markRead(through: requested.reduce(into: [:]) { markers, id in
                markers[id] = lastReadID(for: id)
            })
        }
        applyReadStates()
        reevaluateAutoRead()
    }

    /// Replaces one guild's list. A list from the core says nothing about unread state, so what is
    /// shown is carried over until it is read again, or every new message would blink the badges.
    private func listChannels(_ channels: [Channel], guild: Snowflake) {
        guard service.supportsReadStates, let shown = channelsByGuild[guild] else { channelsByGuild[guild] = channels; return }
        let known = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        channelsByGuild[guild] = channels.map { channel in
            guard let old = known[channel.id] else { return channel }
            var channel = channel
            channel.hasUnread = old.hasUnread
            channel.mentionCount = old.mentionCount
            return channel
        }
    }

    /// Projects read state onto the lists. Only what changed is written: every write to
    /// an observed list redraws its sidebar, so an unchanged pass must write nothing.
    func applyReadStates() {
        let reading = channelBeingRead
        channelReadWhenApplied = reading
        func pings(_ id: Snowflake, _ state: ChannelReadState?) -> Int {
            id == reading ? 0 : Int(clamping: state?.projectedMentionCount ?? 0)
        }
        var dms = privateChannels
        var dmsChanged = false
        for index in dms.indices where !readStates.refreshing.contains(dms[index].id) {
            let state = readStates.states[dms[index].id]
            let unread = state?.unread(latest: dms[index].latestMessageID) == true
            let mentions = pings(dms[index].id, state)
            if dms[index].hasUnread != unread || dms[index].mentionCount != mentions {
                dms[index].hasUnread = unread
                dms[index].mentionCount = mentions
                dmsChanged = true
            }
        }
        if dmsChanged { privateChannels = dms }
        var guildsChanged = false
        var channelSnapshot = channelsByGuild
        for guild in Array(channelSnapshot.keys) {
            var list = channelSnapshot[guild]!
            var changed = false
            for index in list.indices where !readStates.refreshing.contains(list[index].id) {
                let state = readStates.states[list[index].id]
                let unread = state?.unread(latest: list[index].latestMessageID) == true
                let mentions = pings(list[index].id, state)
                if list[index].hasUnread != unread || list[index].mentionCount != mentions {
                    list[index].hasUnread = unread
                    list[index].mentionCount = mentions
                    changed = true
                }
            }
            if changed { channelSnapshot[guild] = list; guildsChanged = true }
        }
        if guildsChanged { channelsByGuild = channelSnapshot }
        var nodesChanged = false
        let totals = guildMentionCounts, refreshing = readStates.refreshing
        // A channel the account keeps out of its list must not mark a server it cannot be found in.
        var marked: Set<Snowflake> = []
        for (guild, channels) in channelSnapshot where channels.contains(where: { $0.hasUnread && ($0.mentionCount > 0 || hasRow($0)) }) {
            marked.insert(guild)
        }
        let nodes = guildNodes.map { node -> GuildNode in
            func project(_ value: Guild) -> Guild {
                guard let channels = channelSnapshot[value.id] else {
                    // The core knows an unloaded guild's pings; plain unread messages need its list.
                    let mentions = totals[value.id] ?? 0
                    if value.hasUnread == (mentions > 0) && value.mentionCount == mentions { return value }
                    var value = value
                    value.hasUnread = mentions > 0; value.mentionCount = mentions
                    nodesChanged = true
                    return value
                }
                // A list being read for the first time has no counts yet; keep the guild's own.
                if channels.contains(where: { refreshing.contains($0.id) }) { return value }
                let unread = marked.contains(value.id)
                let mentions = channels.reduce(0) { $0 + $1.mentionCount }
                guard value.hasUnread != unread || value.mentionCount != mentions else { return value }
                var value = value
                value.hasUnread = unread
                value.mentionCount = mentions
                nodesChanged = true
                return value
            }
            switch node {
            case .guild(let guild): return .guild(project(guild))
            case .folder(var folder): folder.guilds = folder.guilds.map(project); return .folder(folder)
            }
        }
        if nodesChanged { guildNodes = nodes }
        refreshDockBadge()
    }

    /// The unread pings the sidebar is showing, as the dock badge counts them.
    public var notificationBadge: NotificationBadge {
        NotificationBadge(count: NotificationBadge.count(guilds: allGuilds, directMessages: privateChannels))
    }

    /// Redraws the dock badge from the current unread state. A user who turned the badge
    /// off gets no label rather than a stale one.
    public func refreshDockBadge() {
        DockBadge.update(count: notificationBadge.count)
    }

    // MARK: Quick switcher

    public struct SwitcherEntry: Identifiable, Hashable, Sendable {
        public let id: Snowflake
        public let title: String
        public let subtitle: String
        public let kind: ChannelKind?
        public let isDM: Bool
        public let hasUnread: Bool
    }

    public func switcherEntries(matching query: String) -> [SwitcherEntry] {
        var entries = privateChannels.map {
            SwitcherEntry(id: $0.id, title: $0.displayName, subtitle: LocalizedString.string("sidebar.title.directMessages"), kind: nil, isDM: true, hasUnread: $0.hasUnread)
        }
        for guild in allGuilds {
            for channel in channelsByGuild[guild.id] ?? [] where channel.kind.isMessageable {
                entries.append(SwitcherEntry(id: channel.id, title: channel.name, subtitle: guild.name, kind: channel.kind, isDM: false, hasUnread: channel.hasUnread))
            }
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Array(entries.filter(\.hasUnread).prefix(8) + entries.filter { !$0.hasUnread }.prefix(12)) }
        return entries
            .compactMap { entry -> (SwitcherEntry, Int)? in
                guard let score = Self.fuzzyScore(q, entry.title.lowercased()) else { return nil }
                return (entry, score)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(30)
            .map(\.0)
    }

    /// Subsequence match; prefix and contiguous matches score higher.
    nonisolated static func fuzzyScore(_ query: String, _ text: String) -> Int? {
        if text.hasPrefix(query) { return 1000 - text.count }
        if text.contains(query) { return 500 - text.count }
        var index = text.startIndex
        for char in query {
            guard let found = text[index...].firstIndex(of: char) else { return nil }
            index = text.index(after: found)
        }
        return 100 - text.count
    }

    /// Marks unread channels in the selected server or DM list through the bulk ACK route.
    public func markScopeRead(in expectedScope: SidebarScope? = nil) async {
        if let expectedScope, expectedScope != scope { return }
        guard canMarkScopeRead else { return }
        let targets = scopeReadTargets
        guard service.supportsReadStates, !targets.isEmpty else {
            clearScopeUnread()
            return
        }
        let request = UUID()
        let session = resetGeneration
        scopeReadRequest = request
        scopeReadAction = .pending
        let result: ChannelReadAction
        do {
            let count = try await service.acknowledgeBulk(targets)
            result = count == targets.count ? .accepted : .failed
        } catch {
            result = .failed
        }
        // A later chunk may fail after earlier ACKs succeeded. Refresh only the
        // original channels, including after navigation within the same account.
        guard resetGeneration == session else { return }
        await refreshReadStates(ids: Set(targets.map(\.channel)))
        guard scopeReadRequest == request else { return }
        scopeReadRequest = nil
        scopeReadAction = result
    }

    private func clearScopeUnread() {
        switch scope {
        case .home:
            for index in privateChannels.indices { privateChannels[index].hasUnread = false; privateChannels[index].mentionCount = 0 }
        case .guild(let id):
            for index in (channelsByGuild[id] ?? []).indices {
                channelsByGuild[id]?[index].hasUnread = false
                channelsByGuild[id]?[index].mentionCount = 0
            }
        }
        refreshDockBadge()
    }

    // MARK: Message search

    /// Search runs over the whole guild in a server, or the open DM / group DM at Home.
    public var messageSearchScope: SearchScope? {
        switch scope {
        case .guild(let id): .guild(id)
        case .home: selectedChannelID.map(SearchScope.channel)
        }
    }

    public var messageSearchPrompt: String {
        if let guild = selectedGuild { return LocalizedString.string("search.prompt", guild.name) }
        if let dm = selectedPrivateChannel { return LocalizedString.string("search.prompt", dm.isGroup ? dm.displayName : "@" + dm.displayName) }
        return LocalizedString.string("common.search")
    }

    /// Guild channel name for a search result (nil for DMs).
    public func channelName(_ id: Snowflake) -> String? {
        for channels in channelsByGuild.values {
            if let channel = channels.first(where: { $0.id == id }) { return channel.name }
        }
        return nil
    }

    /// Opens a known result channel/thread and lands on the message with readable context:
    /// the window keeps its rows when the target is already loaded, and an around page
    /// supplies both sides when it is not.
    public func openSearchResult(_ message: Message) async {
        beginNavigationIntent()
        searchNavigationGeneration += 1
        let request = searchNavigationGeneration
        search.selectedResultID = message.id
        if selectedChannelID != message.channelID { await openChannel(message.channelID, loadHistory: false) }
        guard request == searchNavigationGeneration else { return }
        guard selectedChannelID == message.channelID else {
            loadError = LocalizedString.string("search.error.channelGone")
            return
        }
        await timeline(for: message.channelID).open(target: message.id, focusTable: true)
    }

    func clearTyping() {
        typingSelectionReady = false
        typingRevision += 1
        typingTask?.cancel(); typingTask = nil
        typingLookup?.cancel(); typingLookup = nil
        typingState.reset()
        typingUsers = [:]
    }

    @discardableResult func receiveTypingChanges(channel: Snowflake, started: [Snowflake], stopped: [Snowflake]) -> Task<Void, Never>? {
        guard typingSelectionReady, selectedChannelID == channel, currentUser != nil else { return nil }
        for id in stopped { typingState.remove(id) }
        typingState.pulse(started, excluding: currentUser?.id)
        publishTyping(channel: channel)
        scheduleTypingExpiry(channel: channel)
        return typingLookup
    }

    private func publishTyping(channel: Snowflake) {
        typingRevision += 1
        let revision = typingRevision
        let generation = selectionGeneration
        let ids = typingState.ids
        typingLookup?.cancel(); typingLookup = nil
        typingUsers = [channel: ids.map { User(id: $0, username: LocalizedString.string("members.audit.unknownUser"), displayName: LocalizedString.string("members.audit.unknownUser"), avatarHue: 0, status: .unknown) }]
        guard !ids.isEmpty else { return }
        typingLookup = Task { [weak self] in
            guard let self else { return }
            let users = await self.service.knownUsers(ids: ids)
            guard !Task.isCancelled, self.typingRevision == revision, self.selectionGeneration == generation, self.selectedChannelID == channel else { return }
            let known = Dictionary(users.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.typingUsers = [channel: ids.map { known[$0] ?? User(id: $0, username: LocalizedString.string("members.audit.unknownUser"), displayName: LocalizedString.string("members.audit.unknownUser"), avatarHue: 0, status: .unknown) }]
        }
    }

    private func scheduleTypingExpiry(channel: Snowflake) {
        typingTask?.cancel()
        guard let deadline = typingState.nextDeadline else { return }
        typingTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            guard let self, self.selectedChannelID == channel else { return }
            self.typingState.expire(at: ContinuousClock().now)
            self.publishTyping(channel: channel)
            self.scheduleTypingExpiry(channel: channel)
        }
    }

    // MARK: Typing simulation (mock only; the core will emit TYPING_START)

    private func startTypingSimulation(channel: Snowflake) {
        guard service is MockDiscordClient else { return }
        typingTask?.cancel()
        typingTask = Task { [weak self] in
            var rng = SeededRandom(seed: channel)
            try? await Task.sleep(for: .seconds(1.5))
            while !Task.isCancelled {
                guard let self else { return }
                let candidates = self.currentMembers.map(\.user).filter { $0.id != self.currentUser?.id && $0.status != .offline && !$0.isBot }
                if !candidates.isEmpty {
                    let count = rng.chance(0.25) ? 2 : 1
                    self.typingUsers[channel] = (0..<count).map { _ in rng.pick(candidates) }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
                }
                try? await Task.sleep(for: .seconds(Double(rng.int(4...8))))
                self.typingUsers[channel] = []
                try? await Task.sleep(for: .seconds(Double(rng.int(3...9))))
            }
        }
    }
}

/// Back/forward stack of visited channels. Selecting the current entry again records
/// nothing, so a back or forward step does not rewrite its own history.
public struct ChannelHistory: Equatable, Sendable {
    public static let limit = 50
    private(set) var entries: [Snowflake] = []
    private(set) var index = -1

    public init() {}

    public var current: Snowflake? { entries.indices.contains(index) ? entries[index] : nil }
    public var canGoBack: Bool { index > 0 }
    public var canGoForward: Bool { index + 1 < entries.count }

    /// A new selection drops the forward entries and keeps at most `limit` entries.
    public mutating func record(_ id: Snowflake) {
        guard current != id else { return }
        entries.removeSubrange((index + 1)...)
        entries.append(id)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        index = entries.count - 1
    }

    public mutating func back() -> Snowflake? {
        guard canGoBack else { return nil }
        index -= 1
        return entries[index]
    }

    public mutating func forward() -> Snowflake? {
        guard canGoForward else { return nil }
        index += 1
        return entries[index]
    }
}

// MARK: Context menus

extension AppModel {
    /// Reads the projected mutes and permissions. Neither one sends a request.
    func refreshMenuState() async {
        let reset = resetGeneration
        let scopes = await service.notificationScopes()
        let permissions = await service.guildPermissions()
        let standings = await service.guildStanding()
        guard reset == resetGeneration else { return }
        if scopes != notificationScopes {
            notificationScopes = scopes
            applyReadStates()
        }
        if permissions != guildPermissionBits { guildPermissionBits = permissions }
        if standings != guildStandings { guildStandings = standings }
    }

    /// Whether the account holds `flag` in the server. Unknown reads as no.
    func can(_ flag: PermissionFlag, in guild: Snowflake) -> Bool {
        guard let bits = guildPermissionBits[guild] else { return false }
        return bits & (flag.bit | PermissionFlag.administrator.bit) != 0
    }

    /// The stored choice for a whole server, or for one channel or conversation in it.
    func notificationChoice(guild: Snowflake, channel: Snowflake? = nil) -> NotificationChoice {
        let scope = notificationScopes[guild]
        guard let channel else { return scope?.server ?? NotificationChoice() }
        return scope?.channels[channel] ?? NotificationChoice()
    }

    /// Mutes or unmutes one channel, category or conversation (`guild` 0). A nil duration unmutes.
    func setMuted(channel: Snowflake, guild: Snowflake, for duration: ChannelMuteDuration?,
                  now: Date = Date()) async {
        await saveChannelChoice(channel: channel, guild: guild, level: nil, muted: duration != nil,
                                window: duration?.window(from: now), clearWindow: duration == nil)
    }

    func setNotificationLevel(_ level: UInt64, channel: Snowflake, guild: Snowflake) async {
        await saveChannelChoice(channel: channel, guild: guild, level: level, muted: nil,
                                window: nil, clearWindow: false)
    }

    private func saveChannelChoice(channel: Snowflake, guild: Snowflake, level: UInt64?, muted: Bool?,
                                   window: ChannelMuteWindow?, clearWindow: Bool) async {
        do {
            _ = try await service.updateChannelNotifications(
                guild: guild, channel: channel, messageNotifications: level, muted: muted,
                muteWindow: window, clearMuteWindow: clearWindow, suppressEveryone: nil, suppressRoles: nil)
            await refreshMenuState()
        } catch {
            loadError = ServiceErrorMessage.text(error)
        }
    }

    /// The server-wide counterpart, reporting a failure where the menu user can see it.
    func setServerNotifications(_ guild: Snowflake, level: UInt64? = nil, duration: ChannelMuteDuration? = nil,
                                unmute: Bool = false, suppressEveryone: Bool? = nil,
                                suppressRoles: Bool? = nil, mobilePush: Bool? = nil) async {
        let saved = await saveGuildNotifications(
            guild: guild, level: level, muted: duration != nil ? true : unmute ? false : nil,
            muteWindow: duration?.window(from: Date()), clearMuteWindow: unmute,
            suppressEveryone: suppressEveryone, suppressRoles: suppressRoles, mobilePush: mobilePush)
        if saved == nil { loadError = guildNotificationError }
        await refreshMenuState()
    }

    /// Acknowledges every unread channel of one server, whether or not it is on screen.
    func markGuildRead(_ guild: Snowflake) async {
        var channels = channelsByGuild[guild]
        if channels == nil { channels = try? await service.channels(guild: guild) }
        await markRead((channels ?? []).map { ($0.id, $0.latestMessageID) })
    }

    /// Acknowledges the unread ones among the given channels and conversations.
    func markRead(_ channels: [(id: Snowflake, latest: Snowflake?)]) async {
        let ids = channels.map(\.id)
        guard !ids.isEmpty else { return }
        guard service.supportsReadStates else { ids.forEach { markRead($0) }; return }
        do {
            // Collect every page before acknowledging anything. A failed read must
            // not mark just the first part of the server as read.
            var states: [Snowflake: ChannelReadState] = [:]
            for batch in ReadStateStore.batches(ids) {
                for state in try await service.readStates(ids: batch) {
                    states[state.channelID] = state
                }
            }
            let targets = channels.compactMap { channel -> (channel: Snowflake, message: Snowflake)? in
                guard let latest = channel.latest, let state = states[channel.id],
                      state.unread(latest: latest) == true || (state.projectedMentionCount ?? 0) > 0 else { return nil }
                return (channel.id, latest)
            }
            guard !targets.isEmpty else { return }
            _ = try await service.acknowledgeBulk(targets)
            await refreshReadStates(ids: Set(targets.map(\.channel)))
        } catch {
            loadError = ServiceErrorMessage.text(error)
        }
    }

    /// Hides a one-to-one conversation from the list. Discord keeps its history.
    func closeDirectMessage(_ channel: Snowflake) async {
        do {
            try await service.leaveChannel(channel)
            let wasSelected = selectedChannelID == channel
            privateChannels.removeAll { $0.id == channel }
            if wasSelected { await selectFriends() }
        } catch {
            loadError = ServiceErrorMessage.text(error)
        }
    }

    /// Whether an incoming call may be heard: not from a muted conversation, not on Do Not
    /// Disturb, and not with sounds turned off.
    func ringsAloud(_ channel: Snowflake) -> Bool {
        let preferences = NotificationPreferencesStore().load()
        return preferences.playSound
            && !notificationChoice(guild: 0, channel: channel).isMuted()
            && (preferences.notifyWhileDoNotDisturb || currentUser?.status != .dnd)
    }

    /// Opens the direct conversation with a user and starts a call there.
    func call(user: Snowflake) async {
        guard !isRetired, currentUser != nil else { return }
        let session = resetGeneration
        await messageFriend(user)
        guard !isRetired, session == resetGeneration, let channel = selectedPrivateChannel, !channel.isGroup,
              channel.recipients.contains(where: { $0.id == user }) else { return }
        startPrivateCall(channel)
    }

    /// Creates a one-day invite for the server and sends it to the user.
    func invite(user: Snowflake, to guild: Snowflake) async {
        var channels = channelsByGuild[guild]
        if channels == nil { channels = try? await service.channels(guild: guild) }
        guard let channel = (channels ?? []).first(where: { $0.kind == .text }),
              let invite = await createInvite(channel: channel.id, maxAge: 86_400, maxUses: 0) else {
            loadError = inviteError ?? ServiceErrorMessage.text(DiscordServiceError.unknownChannel)
            return
        }
        await sendDirectMessage(to: user, text: "https://discord.gg/\(invite.code)")
    }

    /// Appends a mention of the user to the open channel's draft.
    func mention(_ user: Snowflake) {
        guard let channel = selectedChannelID else { return }
        let current = draft(for: channel)
        let spacer = current.isEmpty || current.hasSuffix(" ") ? "" : " "
        setDraft(current + spacer + "<@\(user)> ", for: channel)
        draftRevision &+= 1
    }
}
