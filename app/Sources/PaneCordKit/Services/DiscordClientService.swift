import Foundation

/// Discord operations used by the native UI. Signed-in sessions use
/// `CoreDiscordClient`, which calls the Rust `PaneClient` through UniFFI.
public protocol DiscordClientService: NavigationAdminService, ProfileExtrasService, ReportingService {
    var loadsChannelsOnDemand: Bool { get }
    var supportsReadStates: Bool { get }
    /// The newest page kept on disk from an earlier fetch, without a network request.
    /// Shown while the live page loads; empty when nothing is cached.
    func cachedMessages(channel: Snowflake, limit: Int) async -> [Message]
    func historyPage(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> (messages: [Message], nextBefore: Snowflake?)
    func readStates(ids: [Snowflake]) async throws -> [ChannelReadState]
    /// Unread pings of every guild that has any, including guilds whose channels are not loaded.
    func guildMentionCounts() async -> [Snowflake: Int]
    func acknowledge(channel: Snowflake, message: Snowflake) async throws
    /// Moves the channel's read marker back to `cursor` (Discord's manual acknowledge), so the
    /// message after it shows as unread. `mentionCount` is the pings past the cursor.
    func markUnread(channel: Snowflake, cursor: Snowflake, mentionCount: Int) async throws
    /// Acknowledge several channels in one request, so "mark all as read" reaches Discord
    /// instead of only clearing the local badge. Returns how many channels were acknowledged.
    func acknowledgeBulk(_ states: [(channel: Snowflake, message: Snowflake)]) async throws -> Int
    func accountPresentation() async -> AccountPresentation?
    func relationships() async -> [RelationshipEntry]
    func relationshipAction(_ action: FriendAction, user: Snowflake) async throws
    /// Sends a friend request to the account with this username.
    func sendFriendRequest(username: String) async throws
    func acceptMessageRequest(channel: Snowflake) async throws
    func openDM(user: Snowflake) async throws -> PrivateChannel
    /// Set or clear the account's private note about one user. An empty note clears it.
    /// Returns the note the server stored.
    func setUserNote(_ user: Snowflake, note: String) async throws -> String
    /// Private notes the account keeps about other users, keyed by user id.
    func userNotes() async -> [Snowflake: String]
    /// The account's connected accounts.
    func userConnections() async throws -> [AccountConnection]
    /// Removes one connected account.
    func deleteUserConnection(kind: String, id: String) async throws
    /// The browser authorization address for a new connection of this type
    /// (`GET /connections/{type}/authorize`). Opening it in the default browser runs the
    /// provider's OAuth flow, which finishes on a `discord.com` callback page; the caller
    /// refreshes the connection list when the user comes back.
    func connectionAuthorizeURL(kind: String) async throws -> URL
    /// The guild's widget settings. Requires `MANAGE_GUILD`.
    func guildWidgetSettings(guild: Snowflake) async throws -> GuildWidgetSettings
    /// Enables or disables the widget and picks its invite channel.
    func modifyGuildWidget(guild: Snowflake, enabled: Bool, channel: Snowflake?) async throws -> GuildWidgetSettings
    /// The anonymous widget payload, which is what an embedded widget shows.
    func guildWidget(guild: Snowflake) async throws -> GuildWidget
    /// The account's server folders, read from the settings blob rather than from the
    /// gateway, so a folder edited on another device is visible without a reconnect.
    func guildFolders() async throws -> GuildFolderLayout
    /// Replace the folder entries, keeping every other account setting. `base` is the
    /// layout the caller edited; the save is refused when the folders moved since.
    func saveGuildFolders(base: GuildFolderLayout, folders: [GuildFolderEntry]) async throws -> GuildFolderLayout
    /// The account's messaging privacy, read from the settings blob rather than from the
    /// gateway, so a change made on another device is visible without a reconnect.
    func privacySettings() async throws -> PrivacySettings
    /// Replace the messaging privacy, keeping every other account setting. `base` is what
    /// the caller edited; the save is refused when the privacy moved since.
    func savePrivacySettings(base: PrivacySettings, filterRequests: Bool?, unfilteredGuilds: [Snowflake]) async throws -> PrivacySettings
    /// The account's voice idle timeout, read from the settings blob rather than from the
    /// gateway, so a change made on another device is visible without a reconnect.
    func voiceSettings() async throws -> VoiceSettings
    /// Replace the voice idle timeout, keeping every other account setting. `base` is the
    /// timeout the caller read; the save is refused when it moved since.
    func saveVoiceIdleTimeout(base: UInt32?, seconds: UInt32) async throws -> VoiceSettings
    /// The account's frequently used emoji, read from the settings blob rather than from the
    /// gateway, so a ranking built on another device is visible without a reconnect.
    func emojiFrecency() async throws -> EmojiFrecency
    /// Record one use of `key`, as a message emoji or as a reaction, and return the rankings
    /// Discord confirmed.
    func recordEmojiUse(key: String, reaction: Bool) async throws -> EmojiFrecency
    /// Create one invite for a channel. `maxAge` is in seconds and `maxUses` is a count;
    /// zero means never expires and unlimited respectively.
    func createChannelInvite(channel: Snowflake, maxAge: Int, maxUses: Int, temporary: Bool, unique: Bool) async throws -> ChannelInvite
    /// Every invite that points at one channel.
    func channelInvites(channel: Snowflake) async throws -> [ChannelInvite]
    /// Every invite in one guild.
    func guildInvites(guild: Snowflake) async throws -> [ChannelInvite]
    /// Revoke one invite by its code.
    func deleteInvite(code: String) async throws
    func knownUsers(ids: [Snowflake]) async -> [User]
    func activate(channel: Snowflake?) async
    func currentUser() async throws -> User
    /// Rename the account and/or replace its avatar. `avatar` is a base64 data URI.
    func modifyCurrentUser(username: String?, globalName: String?, avatar: String?, clearAvatar: Bool) async throws -> User
    /// Fetch global profile details, or apply and confirm an explicitly supplied patch.
    func accountProfile(user: Snowflake, patch: AccountProfilePatch?) async throws -> AccountProfileDetails
    /// Modify only the supplied account settings.
    func modifyUserSettings(_ patch: AccountSettingsPatch) async throws
    /// The account preferences the core projects, or nil when it reports none.
    func userSettings() async -> UserSettings?
    func guilds() async throws -> [GuildNode]
    func channelVisibilities(guild: Snowflake) async -> [Snowflake: ChannelVisibilityState]
    /// Whether the signed-in account holds one permission bit in one channel, with channel
    /// overwrites applied. `unknown` means the projection is incomplete, so it must not be
    /// read as granted.
    func channelPermission(channel: Snowflake, flag: PermissionFlag) async -> ChannelVisibilityState
    /// The account's Nitro tier (`premium_type`: 0 none, 1 Classic, 2 Nitro, 3 Basic), or
    /// nil before the gateway reports it.
    func accountPremiumType() async -> Int?
    /// Nitro tier and server boost state as last reported. Read-only; `nil` when the client
    /// has no such projection.
    func nitroBoostsStatus() async -> NitroBoostsStatus?
    /// Read-only Shop, Quest and Orbs previews. `nil` means Discord offers no such page here;
    /// a thrown error is worth retrying. Nothing in this app buys, claims or enrolls.
    func shopCollections() async throws -> [ShopCollection]?
    func activeQuests() async throws -> [ShopQuest]?
    func orbsBalance() async throws -> UInt64?
    /// Channels where the current user may delete other members' messages.
    func manageableChannels(guild: Snowflake) async -> Set<Snowflake>
    func projectedChannels(guild: Snowflake) async -> ChannelNavigationListing?
    /// Every guild's messageable channels and threads in one read for the quick switcher,
    /// with denied channels left out. Nil when the service has no such bulk read.
    func quickSwitcherChannels() async -> [Channel]?
    func channels(guild: Snowflake) async throws -> [Channel]
    func privateChannels() async throws -> [PrivateChannel]
    /// Live direct-message calls. A private call has no guild, so its roster arrives only
    /// through the call event.
    func dmCalls() async -> [DiscordCall]
    func dmCall(channel: Snowflake) async -> DiscordCall?
    /// Messages older than `before` (or newest when nil), ascending by id, at most `limit`.
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message]
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message]
    /// Messages newer than `after`, ascending by id, at most `limit`.
    func messages(channel: Snowflake, after: Snowflake, limit: Int) async throws -> [Message]
    /// A window centred on `around`, ascending by id, at most `limit`.
    func messages(channel: Snowflake, around: Snowflake, limit: Int) async throws -> [Message]
    func archivedThreads(guild: Snowflake, parent: Snowflake, kind: ThreadListKind, before: String?, limit: Int) async throws -> ArchivedThreadPage
    func activeThreads(guild: Snowflake, parent: Snowflake) async throws -> [Channel]
    func activeForumPosts(guild: Snowflake, parent: Snowflake, offset: UInt32) async throws -> ActiveForumPostPage
    func setThreadMembership(_ thread: Channel, parent: Snowflake, guild: Snowflake, join: Bool) async throws
    func editThread(_ thread: Channel, parent: Snowflake, guild: Snowflake, name: String?, archived: Bool?) async throws -> Channel
    func createThread(from message: Message, parent: Channel, name: String) async throws -> Channel
    func readChannelNotifications(guild: Snowflake, channel: Snowflake) async throws -> ChannelNotificationSettings
    func updateChannelNotifications(guild: Snowflake, channel: Snowflake, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow?, clearMuteWindow: Bool, suppressEveryone: Bool?, suppressRoles: Bool?) async throws -> ChannelNotificationSettings
    /// The guild-wide notification settings, read fresh from the server.
    func readGuildNotifications(guild: Snowflake) async throws -> GuildNotificationSettings
    /// The mutes and levels already projected, keyed by server; 0 is direct messages.
    func notificationScopes() async -> [Snowflake: NotificationScope]
    /// The signed-in account's server-wide permission bits, for the servers that report them.
    func guildPermissions() async -> [Snowflake: UInt64]
    /// Modify only the supplied guild-wide fields.
    func updateGuildNotifications(guild: Snowflake, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow?, clearMuteWindow: Bool, suppressEveryone: Bool?, suppressRoles: Bool?, mobilePush: Bool?) async throws -> GuildNotificationSettings
    func pins(channel: Snowflake) async throws -> [Message]
    func members(guild: Snowflake) async throws -> [Member]
    /// Every role the guild knows, highest position first. Used by `@` autocomplete.
    func guildRoles(guild: Snowflake) async throws -> [Role]
    /// How many members each role has. A role Discord omits has no entry, so an absent key
    /// is unknown rather than zero.
    func guildRoleMemberCounts(guild: Snowflake) async throws -> [Snowflake: Int]
    func selectMembers(guild: Snowflake?, channel: Snowflake?) async
    func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation
    /// Asks for the next rows of the selected member list; `retry` asks again for rows that
    /// never arrived.
    func requestMoreMembers(retry: Bool) async
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message
    func sendMessage(channel: Snowflake, draft: MessageDraft, progress: UploadProgressHandler?) async throws -> Message
    func editMessage(channel: Snowflake, message: Snowflake, content: String) async throws -> Message
    func deleteMessage(channel: Snowflake, message: Snowflake) async throws
    /// Delete several messages in one request. Discord accepts 2 to 100 distinct ids.
    func bulkDeleteMessages(channel: Snowflake, ids: [Snowflake]) async throws -> Int
    func setReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws
    /// Adds or removes the account's super (burst) reaction, which Discord keeps apart from the
    /// normal reaction with the same emoji. Nitro is required to add one.
    func setBurstReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws
    /// The users behind one reaction, newest first. `after` pages past the last id of the
    /// previous page.
    func reactionUsers(channel: Snowflake, message: Snowflake, reaction: Reaction,
                       after: Snowflake?, limit: Int) async throws -> [User]
    /// Discord message search (`GET /guilds/{id}/messages/search` or `/channels/{id}/messages/search`), newest first.
    func searchMessages(_ query: SearchQuery, scope: SearchScope) async throws -> SearchResultsPage
    func sendTyping(channel: Snowflake) async throws
    func setPin(channel: Snowflake, message: Snowflake, pinned: Bool) async throws
    func forwardMessage(_ message: Message, to channel: Snowflake) async throws -> Message
    /// Publish one announcement message to every channel that follows it.
    func crosspostMessage(channel: Snowflake, message: Snowflake) async throws -> Message
    /// Follow one announcement channel into a target channel.
    func followAnnouncementChannel(channel: Snowflake, webhookChannel: Snowflake) async throws -> FollowedChannel
    /// Every channel that follows this announcement channel.
    func channelFollowers(channel: Snowflake) async throws -> [ChannelFollower]
    /// Stop one channel from following this announcement channel.
    func unfollowChannel(channel: Snowflake, webhook: Snowflake) async throws
    func userProfile(user: Snowflake, guild: Snowflake?) async throws -> UserProfile
    /// The catalog artwork for one profile effect, or nil when the catalog has no usable effect.
    func profileEffect(sku: Snowflake) async throws -> ProfileEffect?
    /// The catalog artwork for one profile frame, or nil when the catalog has no usable frame.
    func profileFrame(sku: Snowflake) async throws -> ProfileFrame?
    func createGroupDM(recipients: [Snowflake]) async throws -> PrivateChannel
    func editGroupDM(channel: Snowflake, name: String?, clearName: Bool, icon: String?, clearIcon: Bool) async throws -> PrivateChannel
    func addGroupRecipient(channel: Snowflake, user: Snowflake) async throws
    func removeGroupRecipient(channel: Snowflake, user: Snowflake) async throws
    func leaveChannel(_ channel: Snowflake) async throws
    /// Leave a group direct message without deleting it for the other recipients. The
    /// channel-delete route above removes it for everyone and only the owner may call it.
    func leaveGroupDM(_ channel: Snowflake) async throws
    func invitePreview(code: String) async throws -> InvitePreview
    func joinInvite(code: String) async throws -> JoinedGuild
    func leaveGuild(_ guild: Snowflake) async throws
    func guildMember(guild: Snowflake, user: Snowflake) async throws -> Member?
    /// The public card of one guild: description, brand colour, badges and counts.
    func guildProfile(guild: Snowflake) async throws -> GuildProfile
    /// The badge catalog of one user, or of the signed-in account when `user` is nil.
    func userBadges(user: Snowflake?) async throws -> [UserBadge]
    /// Complete owned catalog used to edit the account's display settings.
    func editableBadges() async throws -> [UserBadge]
    func searchGIFs(query: String?) async throws -> [GIFSearchResult]
    /// Write the account's own badge display settings.
    func saveBadgeSettings(_ settings: BadgeSettings) async throws -> BadgeSettings
    /// Ring the other side of a direct-message call. Nil rings everyone in a group.
    func ringCall(channel: Snowflake, recipient: Snowflake?) async throws
    /// Stop ringing a direct-message call.
    func stopRinging(channel: Snowflake) async throws
    func searchGuildMembers(guild: Snowflake, query: String, limit: Int) async throws -> [Member]
    /// Search the guild directory with role, join-date and sort filters. Unlike
    /// `searchGuildMembers` this reports the total match count and a cursor, so a caller can
    /// page through a large guild.
    func searchMembers(guild: Snowflake, filter: MemberSearchFilter) async throws -> MemberSearchPage
    func modifyGuildMember(guild: Snowflake, user: Snowflake, nick: String?, clearNick: Bool, roles: [Snowflake]?) async throws -> Member
    /// Add one role to one member without replacing their other roles.
    func addGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws
    /// Remove one role from one member, leaving their other roles alone.
    func removeGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws
    func kickGuildMember(guild: Snowflake, user: Snowflake) async throws
    /// Time a member out until `until`, or clear the timeout with nil.
    func timeoutGuildMember(guild: Snowflake, user: Snowflake, until: Date?) async throws -> Member
    /// Server-mute or server-deafen a member. At least one of `mute`/`deaf` must be set.
    func setMemberVoiceState(guild: Snowflake, user: Snowflake, mute: Bool?, deaf: Bool?) async throws -> Member
    /// Move a member to another voice channel, or disconnect them with nil.
    func moveMemberVoice(guild: Snowflake, user: Snowflake, channel: Snowflake?) async throws -> Member
    /// Members currently connected to one guild voice channel.
    func voiceParticipants(guild: Snowflake, channel: Snowflake) async throws -> [VoiceParticipant]
    /// Send one emoji burst into a voice channel. Exactly one of `emojiID` and `emojiName`
    /// is required: a custom emoji has an id, a unicode one only its name.
    func sendVoiceChannelEffect(channel: Snowflake, emojiID: Snowflake?, emojiName: String?, animationID: UInt32) async throws
    /// Who is in one thread, or nil when the gateway has not named its roster. Only the
    /// roster event carries other members; the channel object names the account alone.
    func threadRoster(thread: Snowflake) async -> ThreadRoster?
    /// The live stage instance of one stage channel, or nil when no stage is running.
    func stageInstance(channel: Snowflake) async throws -> StageInstance?
    /// Start a stage in one stage channel. The topic is 1 to 120 characters.
    func startStage(channel: Snowflake, topic: String, privacyLevel: UInt8?, sendStartNotification: Bool?) async throws -> StageInstance
    /// Modify the topic and/or privacy level of a live stage. At least one field must be set.
    func modifyStage(channel: Snowflake, topic: String?, privacyLevel: UInt8?) async throws -> StageInstance
    func endStage(channel: Snowflake) async throws
    /// Ask for the microphone on a stage channel, or withdraw the request with nil.
    /// `user` defaults to the signed-in account; a moderator passes the requester.
    func requestToSpeak(guild: Snowflake, channel: Snowflake, user: Snowflake?, timestamp: Date?) async throws
    /// Move one member between the audience and the speakers of a stage channel.
    /// `suppressed` true puts them in the audience, false makes them a speaker.
    func setVoiceSuppressed(guild: Snowflake, user: Snowflake, suppressed: Bool) async throws
    /// Move the signed-in member between the audience and the speakers
    /// (`PATCH .../voice-states/@me`). Suppressing yourself always works — it declines
    /// an invite; unsuppressing yourself accepts an open invite, or with `MUTE_MEMBERS`
    /// makes you a speaker.
    func setSelfVoiceSuppressed(guild: Snowflake, suppressed: Bool) async throws
    func banGuildMember(guild: Snowflake, user: Snowflake, deleteMessageSeconds: Int?) async throws
    func unbanGuildMember(guild: Snowflake, user: Snowflake) async throws
    /// One page of guild bans, newest first. `before` is the last user ID of the previous page.
    func guildBans(guild: Snowflake, limit: Int, before: Snowflake?) async throws -> [GuildBan]
    /// One page of the guild audit log, newest first. `before` is the last entry ID of the previous page.
    func guildAuditLog(guild: Snowflake, limit: Int, filter: AuditLogFilter) async throws -> AuditLogPage
    /// Create one guild role. Every field is optional.
    func createGuildRole(guild: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?) async throws -> Role
    /// Modify one guild role. At least one field must be set.
    func modifyGuildRole(guild: Snowflake, role: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?, permissions: UInt64?) async throws -> Role
    func deleteGuildRole(guild: Snowflake, role: Snowflake) async throws
    /// Reorder roles. The response is the guild's full role list.
    func modifyGuildRolePositions(guild: Snowflake, positions: [(role: Snowflake, position: Int)]) async throws -> [Role]
    /// Upload one guild emoji. `image` is a base64 data URI.
    func createGuildEmoji(guild: Snowflake, name: String, image: String, roles: [Snowflake]?) async throws -> CustomEmoji
    /// Rename one guild emoji. At least one field must be set.
    func modifyGuildEmoji(guild: Snowflake, emoji: Snowflake, name: String?, roles: [Snowflake]?) async throws -> CustomEmoji
    func deleteGuildEmoji(guild: Snowflake, emoji: Snowflake) async throws
    /// Upload one guild sticker. `image` is a base64 data URI.
    func createGuildSticker(guild: Snowflake, name: String, description: String, tags: String, image: String) async throws -> Sticker
    /// Modify one guild sticker. At least one field must be set.
    func modifyGuildSticker(guild: Snowflake, sticker: Snowflake, name: String?, description: String?, tags: String?) async throws -> Sticker
    func deleteGuildSticker(guild: Snowflake, sticker: Snowflake) async throws
    func editChannel(_ channel: Channel, name: String?, topic: String?, clearTopic: Bool, slowmode: Int?, nsfw: Bool?) async throws -> Channel
    func createGuildChannel(guild: Snowflake, name: String, kind: ChannelKind, parent: Snowflake?, topic: String?, region: String?) async throws -> Channel
    func deleteChannel(_ channel: Snowflake) async throws
    /// Every voice region Discord offers.
    func voiceRegions() async throws -> [VoiceRegion]
    /// The regions a guild may pick from.
    func guildVoiceRegions(guild: Snowflake) async throws -> [VoiceRegion]
    /// Pin a channel to one RTP region, or pass nil to let Discord pick the closest one.
    func setChannelRegion(_ channel: Snowflake, region: String?) async throws -> Channel
    /// Set the line shown under a voice channel, or clear it with nil.
    func setVoiceChannelStatus(channel: Snowflake, status: String?) async throws
    /// Permission overwrites the core projected for one channel.
    func channelPermissionOverwrites(channel: Snowflake) async throws -> [PermissionOverwrite]
    /// Create or replace one channel permission overwrite.
    func setChannelPermissionOverwrite(channel: Snowflake, target: Snowflake, isRole: Bool, allow: UInt64, deny: UInt64) async throws
    func deleteChannelPermissionOverwrite(channel: Snowflake, target: Snowflake) async throws
    /// The webhooks a channel owns. The token is a credential and is never logged.
    func channelWebhooks(channel: Snowflake) async throws -> [Webhook]
    /// Create one channel webhook. `avatar` is a base64 data URI.
    func createChannelWebhook(channel: Snowflake, name: String, avatar: String?) async throws -> Webhook
    func deleteWebhook(_ webhook: Snowflake) async throws
    /// Every webhook in a guild, across all its channels.
    func guildWebhooks(guild: Snowflake) async throws -> [Webhook]
    /// Rename a webhook, move it to another channel, or replace its avatar. An absent
    /// field is left alone.
    func modifyWebhook(_ webhook: Snowflake, name: String?, channel: Snowflake?, avatar: String?) async throws -> Webhook
    func setPresence(status: PresenceStatus, customStatus: String?) async throws
    /// Starts or stops the local Rich Presence IPC server (the `discord-ipc-N` Unix
    /// sockets games publish to). Returns the socket path while running, or nil when
    /// stopped. Only one instance of the app can own a socket at a time.
    func setRichPresenceIPC(enabled: Bool) async throws -> String?
    func requestMembers(guild: Snowflake) async throws
    /// Guild custom emoji for the picker, including unavailable ones.
    func guildEmojis(guild: Snowflake) async throws -> [CustomEmoji]
    /// Guild stickers that can be sent.
    func guildStickers(guild: Snowflake) async throws -> [Sticker]
    /// Global sticker packs. Not tied to a guild, so they are the only stickers a direct
    /// message can send.
    func stickerPacks() async throws -> [StickerPack]
    /// One sticker by id, from any guild or pack. An unavailable sticker is still returned;
    /// the caller decides whether to offer it.
    func sticker(_ sticker: Snowflake) async throws -> Sticker
    /// Preview image for a live stream key, or nil when the CDN address is not one the core
    /// accepts. The key is `guild:<guild>:<channel>:<user>` or `call:<channel>:<user>`.
    func streamPreview(key: String) async throws -> URL?
    /// Every AutoModeration rule the guild has, in the order the core reports them.
    func automodRules(guild: Snowflake) async throws -> [AutoModRule]
    /// Create one rule. `draft.validationFailure` must be nil.
    func createAutoModRule(_ draft: AutoModRuleDraft, guild: Snowflake) async throws -> AutoModRule
    /// Enable, disable or rename one rule. At least one field must be set.
    func modifyAutomodRule(guild: Snowflake, rule: Snowflake, enabled: Bool?, name: String?) async throws -> AutoModRule
    func deleteAutomodRule(guild: Snowflake, rule: Snowflake) async throws
    /// Every scheduled event the guild has, in the order the core reports them.
    func scheduledEvents(guild: Snowflake) async throws -> [ScheduledEvent]
    /// Create one event. `draft.name`, `draft.start` and `draft.entityType` are required.
    func createScheduledEvent(guild: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent
    /// Modify one event. A nil field is left unchanged.
    func modifyScheduledEvent(guild: Snowflake, event: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent
    func deleteScheduledEvent(guild: Snowflake, event: Snowflake) async throws
    /// Users who marked one event as interested.
    func scheduledEventInterested(guild: Snowflake, event: Snowflake) async throws -> [User]
    /// The occurrences of a recurring event that were cancelled or moved.
    func scheduledEventExceptions(guild: Snowflake, event: Snowflake) async throws -> [ScheduledEventException]
    /// Cancel one occurrence of a recurring event, or move it to a new time. A cancelled
    /// occurrence carries no time; a moved one must carry a start.
    func createScheduledEventException(guild: Snowflake, event: Snowflake, start: Date?, end: Date?, isCanceled: Bool) async throws -> ScheduledEventException
    /// Change one existing exception.
    func modifyScheduledEventException(guild: Snowflake, event: Snowflake, exception: Snowflake, start: Date?, end: Date?, isCanceled: Bool) async throws -> ScheduledEventException
    /// Drop one exception, which puts the occurrence back on its original schedule.
    func deleteScheduledEventException(guild: Snowflake, event: Snowflake, exception: Snowflake) async throws
    /// The guild's welcome screen. A guild without one returns an empty screen.
    func welcomeScreen(guild: Snowflake) async throws -> WelcomeScreen
    /// Replace the guild's welcome screen. An empty description and no channels disables it.
    func modifyWelcomeScreen(guild: Snowflake, description: String?, channels: [WelcomeChannel], enabled: Bool) async throws -> WelcomeScreen
    /// One guild template by its code.
    func guildTemplate(code: String) async throws -> GuildTemplate
    /// Every template the guild has.
    func guildTemplates(guild: Snowflake) async throws -> [GuildTemplate]
    /// Create a guild from a template. Returns the new guild's id.
    func createGuildFromTemplate(code: String, name: String, icon: String?) async throws -> Snowflake
    /// Create a guild from scratch. Returns the new guild's id; the guild itself arrives
    /// through the gateway, so the caller waits for it rather than assuming it is there.
    func createGuild(name: String, icon: String?) async throws -> Snowflake
    /// The server settings the account already knows, or nil for a guild it has never seen.
    func guildSettings(guild: Snowflake) async -> GuildSettings?
    /// Update only the supplied server settings and return the folded result.
    func modifyGuild(guild: Snowflake, patch: GuildSettingsPatch) async throws -> GuildSettings
    /// The guild's vanity invite. A guild that never claimed one reports no code.
    func guildVanityURL(guild: Snowflake) async throws -> GuildVanityURL
    /// Claim or replace the guild's vanity code. An empty code clears it.
    func modifyGuildVanityURL(guild: Snowflake, code: String) async throws -> GuildVanityURL
    /// The guild's discovery metadata, or nil when the guild is not discoverable.
    func guildDiscovery(guild: Snowflake) async throws -> GuildDiscovery?
    /// The discovery categories the guild is listed under.
    func guildDiscoveryCategories(guild: Snowflake) async throws -> [DiscoveryCategory]
    /// One page of the guilds a discovery category lists. `limit` is 1 to 24.
    func discoveryGuilds(category: Snowflake, offset: Int?, limit: Int?) async throws -> [DiscoveryGuild]
    /// Whether the guild satisfies the requirements to be listed.
    func guildDiscoveryValid(guild: Snowflake) async throws -> Bool
    /// The guild's public preview, or nil when the guild is not previewable.
    func guildPreview(guild: Snowflake) async throws -> GuildPreview?
    /// The guild's onboarding configuration, or nil when the guild has none.
    func guildOnboarding(guild: Snowflake) async throws -> GuildOnboarding?
    /// Replace the guild's onboarding configuration. `mode` is 0 default or 1 advanced.
    func modifyGuildOnboarding(guild: Snowflake, enabled: Bool, defaultChannelIDs: [Snowflake],
                               prompts: [OnboardingPrompt], mode: UInt8) async throws -> GuildOnboarding
    /// Answer the guild's onboarding prompts as the current member. The core reads the form
    /// again first, so an unknown prompt or option is refused before anything is sent.
    func submitGuildOnboarding(guild: Snowflake, answers: OnboardingAnswers) async throws
    /// Every integration the guild has. Discord does not let a client add one.
    func guildIntegrations(guild: Snowflake) async throws -> [GuildIntegration]
    /// Remove one integration from the guild. Discord does not let a client add one, so this
    /// is the only write the surface has.
    func deleteGuildIntegration(guild: Snowflake, integration: Snowflake) async throws
    /// One page of join requests in the given status. `after` pages forward by request id.
    func guildJoinRequests(guild: Snowflake, status: JoinRequestStatus, limit: UInt32?, after: String?) async throws -> [GuildJoinRequest]
    /// Read one join request.
    func guildJoinRequest(guild: Snowflake, request: String) async throws -> GuildJoinRequest
    /// Approve or reject one join request and return the updated request.
    func actionGuildJoinRequest(guild: Snowflake, request: String, action: JoinRequestAction) async throws -> GuildJoinRequest
    /// Delete one join request, which withdraws it without an approval or a rejection.
    func deleteGuildJoinRequest(guild: Snowflake, request: String) async throws
    /// The guild's membership screening form. Discord returns an empty form for a guild
    /// that has never configured one, so this never returns nil.
    func membershipScreening(guild: Snowflake) async throws -> MembershipScreening
    /// Replace the whole screening form; Discord has no partial update for this route.
    func modifyMembershipScreening(guild: Snowflake, description: String?,
                                   fields: [ScreeningField]) async throws -> MembershipScreening
    /// Submit this member's answers to the guild's screening form.
    func submitMembershipScreening(guild: Snowflake, submission: ScreeningSubmission) async throws
    /// How many members a prune would remove, without removing anyone.
    func pruneCount(guild: Snowflake, days: Int, roles: [Snowflake]) async throws -> Int
    /// Removes the inactive members. Returns the removed count when Discord computed it.
    func beginPrune(guild: Snowflake, days: Int, computeCount: Bool,
                    roles: [Snowflake]) async throws -> Int?
    /// Discord's default soundboard sounds, available in every guild.
    func defaultSoundboardSounds() async throws -> [SoundboardSound]
    /// Guild soundboard sounds, including unavailable ones.
    func guildSoundboardSounds(guild: Snowflake) async throws -> [SoundboardSound]
    /// Upload one guild sound. `sound` is a base64 data URI.
    func createGuildSoundboardSound(guild: Snowflake, name: String, sound: String, volume: Double?, emojiName: String?) async throws -> SoundboardSound
    /// Modify one guild sound. At least one field must be set.
    func modifyGuildSoundboardSound(guild: Snowflake, sound: Snowflake, name: String?, volume: Double?, emojiName: String?) async throws -> SoundboardSound
    func deleteGuildSoundboardSound(guild: Snowflake, sound: Snowflake) async throws
    /// Play one sound in a voice channel.
    func sendSoundboardSound(channel: Snowflake, sound: Snowflake) async throws
    func sendSticker(channel: Snowflake, sticker: Snowflake, nonce: String) async throws -> Message
    /// Application commands the account can use, guild commands and global commands merged.
    func applicationCommands(guild: Snowflake?) async throws -> [ApplicationCommand]
    /// Every command the composer can offer in one channel, in a single request. Discord
    /// answers with an index that already merges the guild's commands, the user-installed
    /// ones and the built-ins, so this is cheaper than walking every application.
    func applicationCommandIndex(channel: Snowflake, guild: Snowflake?) async throws -> [ApplicationCommand]
    /// Invoke one command in a channel and return the interaction response body.
    func invokeApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake, options: [CommandOptionValue]) async throws -> String
    /// Ask an application for autocomplete suggestions for one focused option.
    func autocompleteApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake, options: [CommandOptionValue], focused: String, value: String) async throws -> [CommandChoice]
    /// Press a button or pick a select option on a message and return the interaction
    /// response body.
    func sendComponentInteraction(_ interaction: ComponentInteraction) async throws -> String
    /// Submit one filled-in modal form and return the interaction response body.
    func submitModal(_ form: ModalForm, values: [ModalInputValue]) async throws -> String
    /// Applications the client can launch as an embedded activity.
    func embeddedApplications(guild: Snowflake?) async throws -> [EmbeddedApplication]
    /// Create an invite that launches an embedded activity in a channel.
    func createActivityInvite(channel: Snowflake, application: Snowflake, maxAge: Int, maxUses: Int) async throws -> ActivityInvite
    /// Every place the account is signed in.
    func activeSessions() async throws -> [ActiveSession]
    /// End one signed-in session. The id is the hash the session list reports.
    func revokeSession(_ session: String) async throws
    /// Every application the account has authorized.
    func authorizedApplications() async throws -> [AuthorizedApplication]
    /// Revoke one authorized application.
    func revokeAuthorizedApplication(_ application: Snowflake) async throws
}

public enum DiscordServiceError: Error, Equatable, Sendable {
    case unknownChannel
    case sendFailed(String)
}

/// One member connected to a voice channel. A flag the core does not report reads as false.
public struct VoiceParticipant: Identifiable, Equatable, Sendable {
    public var user: Snowflake
    public var muted: Bool
    public var deafened: Bool
    public var selfMuted: Bool
    public var selfDeafened: Bool
    public var suppressed: Bool
    /// Whether the member asked for the microphone on a stage channel.
    public var requestedToSpeak: Bool
    /// Microphone activity. The service only knows Discord's announcement of a first word;
    /// `VoiceController` replaces it with what is heard in the call.
    public var speaking: Bool
    /// Soundboard activity reported by the gateway's speaking opcode.
    public var speakingSoundboard: Bool
    /// Whether the member's camera is on, as reported by Discord.
    public var cameraOn: Bool
    /// Whether Discord reports a screen share that can be watched.
    public var streaming: Bool
    /// How many people are watching the member's stream, as the last stream update reported.
    /// Absent means Discord has not said, which is not the same as nobody watching.
    public var streamViewers: UInt64?
    /// Whether the sharer paused the stream. False also covers "Discord has not said".
    public var streamPaused: Bool
    public var id: Snowflake { user }
    public init(user: Snowflake, muted: Bool = false, deafened: Bool = false,
                selfMuted: Bool = false, selfDeafened: Bool = false, suppressed: Bool = false,
                requestedToSpeak: Bool = false,
                speaking: Bool = false, speakingSoundboard: Bool = false,
                cameraOn: Bool = false, streaming: Bool = false,
                streamViewers: UInt64? = nil, streamPaused: Bool = false) {
        self.user = user; self.muted = muted; self.deafened = deafened
        self.selfMuted = selfMuted; self.selfDeafened = selfDeafened; self.suppressed = suppressed
        self.requestedToSpeak = requestedToSpeak
        self.speaking = speaking; self.speakingSoundboard = speakingSoundboard
        self.cameraOn = cameraOn; self.streaming = streaming
        self.streamViewers = streamViewers; self.streamPaused = streamPaused
    }
}

public struct AccountPresentation: Sendable {
    public let user: User?
    public let guilds: [GuildNode]
    public let privateChannels: [PrivateChannel]
    public let userSettings: UserSettings?
    public init(user: User?, guilds: [GuildNode], privateChannels: [PrivateChannel], userSettings: UserSettings? = nil) {
        self.user = user
        self.guilds = guilds
        self.privateChannels = privateChannels
        self.userSettings = userSettings
    }
}
public extension DiscordClientService {
    func sendMessage(channel: Snowflake, draft: MessageDraft, progress: UploadProgressHandler?) async throws -> Message {
        try await sendMessage(channel: channel, draft: draft)
    }
    func setReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws { throw MessageSearchError.notImplemented }
    func setBurstReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws { throw MessageSearchError.notImplemented }
    func reactionUsers(channel: Snowflake, message: Snowflake, reaction: Reaction,
                       after: Snowflake?, limit: Int) async throws -> [User] { throw MessageSearchError.notImplemented }
    func editMessage(channel: Snowflake, message: Snowflake, content: String) async throws -> Message { throw MessageSearchError.notImplemented }
    func deleteMessage(channel: Snowflake, message: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func bulkDeleteMessages(channel: Snowflake, ids: [Snowflake]) async throws -> Int { throw MessageSearchError.notImplemented }
    func archivedThreads(guild: Snowflake, parent: Snowflake, kind: ThreadListKind, before: String?, limit: Int) async throws -> ArchivedThreadPage { throw MessageSearchError.notImplemented }
    func activeThreads(guild: Snowflake, parent: Snowflake) async throws -> [Channel] { [] }
    func activeForumPosts(guild: Snowflake, parent: Snowflake, offset: UInt32) async throws -> ActiveForumPostPage {
        guard offset == 0 else { throw MessageSearchError.notImplemented }
        return ActiveForumPostPage(threads: try await activeThreads(guild: guild, parent: parent), nextOffset: nil)
    }
    func setThreadMembership(_ thread: Channel, parent: Snowflake, guild: Snowflake, join: Bool) async throws { throw MessageSearchError.notImplemented }
    func editThread(_ thread: Channel, parent: Snowflake, guild: Snowflake, name: String?, archived: Bool?) async throws -> Channel { throw MessageSearchError.notImplemented }
    func createThread(from message: Message, parent: Channel, name: String) async throws -> Channel { throw MessageSearchError.notImplemented }
    func pins(channel: Snowflake) async throws -> [Message] { throw MessageSearchError.notImplemented }
    func setMemberVoiceState(guild: Snowflake, user: Snowflake, mute: Bool?, deaf: Bool?) async throws -> Member { throw MessageSearchError.notImplemented }
    func moveMemberVoice(guild: Snowflake, user: Snowflake, channel: Snowflake?) async throws -> Member { throw MessageSearchError.notImplemented }
    func voiceParticipants(guild: Snowflake, channel: Snowflake) async throws -> [VoiceParticipant] { throw MessageSearchError.notImplemented }
    func sendVoiceChannelEffect(channel: Snowflake, emojiID: Snowflake?, emojiName: String?, animationID: UInt32) async throws { throw MessageSearchError.notImplemented }
    func threadRoster(thread: Snowflake) async -> ThreadRoster? { nil }
    func stageInstance(channel: Snowflake) async throws -> StageInstance? { throw MessageSearchError.notImplemented }
    func startStage(channel: Snowflake, topic: String, privacyLevel: UInt8?, sendStartNotification: Bool?) async throws -> StageInstance { throw MessageSearchError.notImplemented }
    func modifyStage(channel: Snowflake, topic: String?, privacyLevel: UInt8?) async throws -> StageInstance { throw MessageSearchError.notImplemented }
    func endStage(channel: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func requestToSpeak(guild: Snowflake, channel: Snowflake, user: Snowflake?, timestamp: Date?) async throws { throw MessageSearchError.notImplemented }
    func setVoiceSuppressed(guild: Snowflake, user: Snowflake, suppressed: Bool) async throws { throw MessageSearchError.notImplemented }
    func setSelfVoiceSuppressed(guild: Snowflake, suppressed: Bool) async throws { throw MessageSearchError.notImplemented }
    func connectionAuthorizeURL(kind: String) async throws -> URL { throw MessageSearchError.notImplemented }
    func setRichPresenceIPC(enabled: Bool) async throws -> String? { nil }
    func createGuildRole(guild: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?) async throws -> Role { throw MessageSearchError.notImplemented }
    func modifyGuildRole(guild: Snowflake, role: Snowflake, name: String?, color: UInt32?, hoist: Bool?, mentionable: Bool?, permissions: UInt64?) async throws -> Role { throw MessageSearchError.notImplemented }
    func deleteGuildRole(guild: Snowflake, role: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func modifyGuildRolePositions(guild: Snowflake, positions: [(role: Snowflake, position: Int)]) async throws -> [Role] { throw MessageSearchError.notImplemented }
    func createGuildEmoji(guild: Snowflake, name: String, image: String, roles: [Snowflake]?) async throws -> CustomEmoji { throw MessageSearchError.notImplemented }
    func modifyGuildEmoji(guild: Snowflake, emoji: Snowflake, name: String?, roles: [Snowflake]?) async throws -> CustomEmoji { throw MessageSearchError.notImplemented }
    func deleteGuildEmoji(guild: Snowflake, emoji: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func createGuildSticker(guild: Snowflake, name: String, description: String, tags: String, image: String) async throws -> Sticker { throw MessageSearchError.notImplemented }
    func modifyGuildSticker(guild: Snowflake, sticker: Snowflake, name: String?, description: String?, tags: String?) async throws -> Sticker { throw MessageSearchError.notImplemented }
    func deleteGuildSticker(guild: Snowflake, sticker: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func channelPermissionOverwrites(channel: Snowflake) async throws -> [PermissionOverwrite] { throw MessageSearchError.notImplemented }
    func setChannelPermissionOverwrite(channel: Snowflake, target: Snowflake, isRole: Bool, allow: UInt64, deny: UInt64) async throws { throw MessageSearchError.notImplemented }
    func deleteChannelPermissionOverwrite(channel: Snowflake, target: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func channelWebhooks(channel: Snowflake) async throws -> [Webhook] { throw MessageSearchError.notImplemented }
    func createChannelWebhook(channel: Snowflake, name: String, avatar: String?) async throws -> Webhook { throw MessageSearchError.notImplemented }
    func deleteWebhook(_ webhook: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func guildWebhooks(guild: Snowflake) async throws -> [Webhook] { throw MessageSearchError.notImplemented }
    func modifyWebhook(_ webhook: Snowflake, name: String?, channel: Snowflake?, avatar: String?) async throws -> Webhook { throw MessageSearchError.notImplemented }
    func accountPresentation() async -> AccountPresentation? { nil }
    func userSettings() async -> UserSettings? { nil }
    func knownUsers(ids: [Snowflake]) async -> [User] { [] }
    var loadsChannelsOnDemand: Bool { false }
    var supportsReadStates: Bool { false }
    func cachedMessages(channel: Snowflake, limit: Int) async -> [Message] { [] }
    func historyPage(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> (messages: [Message], nextBefore: Snowflake?) {
        let page = try await messages(channel: channel, before: before, limit: limit)
        return (page, page.count == limit ? page.map(\.id).min() : nil)
    }
    func readStates(ids: [Snowflake]) async throws -> [ChannelReadState] { [] }
    func guildMentionCounts() async -> [Snowflake: Int] { [:] }
    func acknowledge(channel: Snowflake, message: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func acknowledgeBulk(_ states: [(channel: Snowflake, message: Snowflake)]) async throws -> Int { 0 }
    func markUnread(channel: Snowflake, cursor: Snowflake, mentionCount: Int) async throws { throw MessageSearchError.notImplemented }
    func activate(channel: Snowflake?) async {}
    func sendComponentInteraction(_ interaction: ComponentInteraction) async throws -> String { throw MessageSearchError.notImplemented }
    func submitModal(_ form: ModalForm, values: [ModalInputValue]) async throws -> String { throw MessageSearchError.notImplemented }
    func embeddedApplications(guild: Snowflake?) async throws -> [EmbeddedApplication] { throw MessageSearchError.notImplemented }
    func createActivityInvite(channel: Snowflake, application: Snowflake, maxAge: Int, maxUses: Int) async throws -> ActivityInvite { throw MessageSearchError.notImplemented }
    func dmCalls() async -> [DiscordCall] { [] }
    func dmCall(channel: Snowflake) async -> DiscordCall? { nil }
}

public extension DiscordClientService {
    func searchMessages(_ query: SearchQuery, scope: SearchScope) async throws -> SearchResultsPage {
        throw MessageSearchError.notImplemented
    }
}

/// A channel's mute window: the duration the user picked, in seconds, and when it ends.
/// A window of 0 with no end time means muted until the user turns it back on.
public struct ChannelMuteWindow: Equatable, Sendable {
    public var selectedTimeWindow: UInt64
    public var endTime: Date?
    public init(selectedTimeWindow: UInt64, endTime: Date?) {
        self.selectedTimeWindow = selectedTimeWindow; self.endTime = endTime
    }
}

public struct ChannelNotificationSettings: Equatable, Sendable {
    public var known: Bool
    public var messageNotifications: UInt64?
    public var muted: Bool?
    public var muteWindow: ChannelMuteWindow?
    public var suppressEveryone: Bool?
    public var suppressRoles: Bool?
    public var guildMessageNotifications: UInt64?
    public var guildMuted: Bool?
    public init(known: Bool, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow? = nil,
                suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil,
                guildMessageNotifications: UInt64?, guildMuted: Bool?) {
        self.known = known; self.messageNotifications = messageNotifications; self.muted = muted
        self.muteWindow = muteWindow; self.suppressEveryone = suppressEveryone; self.suppressRoles = suppressRoles
        self.guildMessageNotifications = guildMessageNotifications; self.guildMuted = guildMuted
    }
}

public extension DiscordClientService {
    func readChannelNotifications(guild: Snowflake, channel: Snowflake) async throws -> ChannelNotificationSettings { throw MessageSearchError.notImplemented }
    func updateChannelNotifications(guild: Snowflake, channel: Snowflake, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow? = nil, clearMuteWindow: Bool = false, suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil) async throws -> ChannelNotificationSettings { throw MessageSearchError.notImplemented }
    func readGuildNotifications(guild: Snowflake) async throws -> GuildNotificationSettings { throw MessageSearchError.notImplemented }
    func updateGuildNotifications(guild: Snowflake, messageNotifications: UInt64?, muted: Bool?, muteWindow: ChannelMuteWindow? = nil, clearMuteWindow: Bool = false, suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil, mobilePush: Bool? = nil) async throws -> GuildNotificationSettings { throw MessageSearchError.notImplemented }
}

/// A channel-scoped window, not an assertion that the whole guild is loaded.
public struct MemberPresentation: Sendable {
    public var members: [Member]
    public var isLoading: Bool
    public var isPartial: Bool
    /// The list has rows past the ones asked for so far.
    public var hasMore: Bool
    /// Rows asked for while scrolling have not arrived yet.
    public var isLoadingMore: Bool
    public init(members: [Member], isLoading: Bool = false, isPartial: Bool = false,
                hasMore: Bool = false, isLoadingMore: Bool = false) {
        self.members = members; self.isLoading = isLoading; self.isPartial = isPartial
        self.hasMore = hasMore; self.isLoadingMore = isLoadingMore
    }
}
public extension DiscordClientService {
    func selectMembers(guild: Snowflake?, channel: Snowflake?) async {}
    func requestMoreMembers(retry: Bool) async {}
    func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation {
        MemberPresentation(members: try await members(guild: guild))
    }
    /// Services without a guild role list simply offer no role suggestions.
    func guildRoles(guild: Snowflake) async throws -> [Role] { [] }
    /// Services without the route report no counts rather than inventing zeros.
    func guildRoleMemberCounts(guild: Snowflake) async throws -> [Snowflake: Int] { [:] }
}

public enum ChannelVisibilityState: Sendable, Equatable {
    case allowed, denied, unknown
}

/// Local provenance only; received does not establish visibility or completeness.
public struct ChannelNavigationListing: Sendable {
    public var guildExists: Bool
    public var received: Bool
    public var channels: [Channel]
    public var threads: [Channel]
    public var knownIDs: Set<Snowflake>
    public var usable: Bool
    public init(guildExists: Bool = true, received: Bool, channels: [Channel], threads: [Channel] = [], knownIDs: Set<Snowflake>, usable: Bool = true) {
        self.guildExists = guildExists; self.received = received; self.channels = channels
        self.threads = threads; self.knownIDs = knownIDs; self.usable = usable
    }
}
public extension DiscordClientService {
    func channelVisibilities(guild: Snowflake) async -> [Snowflake: ChannelVisibilityState] { [:] }
    /// A service that cannot answer reports `unknown`, never `allowed`.
    func channelPermission(channel: Snowflake, flag: PermissionFlag) async -> ChannelVisibilityState { .unknown }
    func accountPremiumType() async -> Int? { nil }
    func nitroBoostsStatus() async -> NitroBoostsStatus? { nil }
    func shopCollections() async throws -> [ShopCollection]? { nil }
    func activeQuests() async throws -> [ShopQuest]? { nil }
    func orbsBalance() async throws -> UInt64? { nil }
    func manageableChannels(guild: Snowflake) async -> Set<Snowflake> { [] }
    func visibleChannels(_ channels: [Channel], policy: [Snowflake: ChannelVisibilityState]) -> [Channel] {
        channels.filter { policy[$0.id] != .denied }
    }
    func projectedChannels(guild: Snowflake) async -> ChannelNavigationListing? { nil }
    func quickSwitcherChannels() async -> [Channel]? { nil }
    func navigationChannels(guild: Snowflake) async throws -> [Channel] {
        let policy = await channelVisibilities(guild: guild)
        if let local = await projectedChannels(guild: guild), local.guildExists, local.received, local.usable { return visibleChannels(local.channels, policy: policy) }
        return visibleChannels(try await channels(guild: guild), policy: policy)
    }
}

public extension DiscordClientService {
    func resolveSearchChannels(guild: Snowflake, names: [String]) async throws -> [Channel] {
        let names = names.filter { UInt64($0) == nil }
        guard !names.isEmpty else { return [] }
        let local = await projectedChannels(guild: guild)
        let policy = await channelVisibilities(guild: guild)
        let all = (local?.channels ?? []) + (local?.threads ?? [])
        let available = visibleChannels(all, policy: policy)
        // A known denied match must not trigger a fallback request.
        if names.contains(where: { name in all.contains { $0.name.lowercased() == name.lowercased() && policy[$0.id] == .denied } }) { return available }
        if local?.guildExists == true, local?.received == true, local?.usable == true,
           names.allSatisfy({ name in available.filter { $0.name.lowercased() == name.lowercased() }.count == 1 }) { return available }
        let remote = try await channels(guild: guild)
        return visibleChannels(remote + (local?.threads ?? []).filter { thread in !remote.contains { $0.id == thread.id } }, policy: policy)
    }
}

public extension DiscordClientService {
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] { throw MessageSearchError.notImplemented }
    func messages(channel: Snowflake, after: Snowflake, limit: Int) async throws -> [Message] { throw MessageSearchError.notImplemented }
    func messages(channel: Snowflake, around: Snowflake, limit: Int) async throws -> [Message] { throw MessageSearchError.notImplemented }
}

/// A relationship may precede its user profile or carry a future kind.
public struct RelationshipEntry: Identifiable, Sendable {
    public let id: Snowflake
    public let kind: UInt64?
    public let nickname: String?
    public let user: User?
    /// The account hides this user's messages without blocking them.
    public let ignored: Bool
    public init(id: Snowflake, kind: UInt64?, nickname: String?, user: User?, ignored: Bool = false) {
        self.id = id; self.kind = kind; self.nickname = nickname; self.user = user
        self.ignored = ignored
    }
}
public extension DiscordClientService {
    func relationships() async -> [RelationshipEntry] { [] }
}

public enum FriendAction: Sendable {
    case add, accept, remove, block
    /// Hide this user's messages without blocking them.
    case ignore
    /// Stop hiding this user's messages.
    case unignore
}
public extension DiscordClientService {
    func notificationScopes() async -> [Snowflake: NotificationScope] { [:] }
    func guildPermissions() async -> [Snowflake: UInt64] { [:] }
    func relationshipAction(_ action: FriendAction, user: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func sendFriendRequest(username: String) async throws { throw MessageSearchError.notImplemented }
    func openDM(user: Snowflake) async throws -> PrivateChannel { throw MessageSearchError.notImplemented }
    func acceptMessageRequest(channel: Snowflake) async throws { throw MessageSearchError.notImplemented }
    /// Set or clear the account's private note about one user. An empty note clears it.
    /// Returns the note the server stored.
    func setUserNote(_ user: Snowflake, note: String) async throws -> String { throw MessageSearchError.notImplemented }
    /// Private notes the account keeps about other users, keyed by user id.
    func userNotes() async -> [Snowflake: String] { [:] }
    func userConnections() async throws -> [AccountConnection] { throw MessageSearchError.notImplemented }
    func deleteUserConnection(kind: String, id: String) async throws { throw MessageSearchError.notImplemented }
    func guildWidgetSettings(guild: Snowflake) async throws -> GuildWidgetSettings { throw MessageSearchError.notImplemented }
    func modifyGuildWidget(guild: Snowflake, enabled: Bool, channel: Snowflake?) async throws -> GuildWidgetSettings { throw MessageSearchError.notImplemented }
    func guildWidget(guild: Snowflake) async throws -> GuildWidget { throw MessageSearchError.notImplemented }
    func guildFolders() async throws -> GuildFolderLayout { throw MessageSearchError.notImplemented }
    func saveGuildFolders(base: GuildFolderLayout, folders: [GuildFolderEntry]) async throws -> GuildFolderLayout { throw MessageSearchError.notImplemented }
    func privacySettings() async throws -> PrivacySettings { throw MessageSearchError.notImplemented }
    func savePrivacySettings(base: PrivacySettings, filterRequests: Bool?, unfilteredGuilds: [Snowflake]) async throws -> PrivacySettings { throw MessageSearchError.notImplemented }
    func voiceSettings() async throws -> VoiceSettings { throw MessageSearchError.notImplemented }
    func saveVoiceIdleTimeout(base: UInt32?, seconds: UInt32) async throws -> VoiceSettings { throw MessageSearchError.notImplemented }
    func emojiFrecency() async throws -> EmojiFrecency { throw MessageSearchError.notImplemented }
    func recordEmojiUse(key: String, reaction: Bool) async throws -> EmojiFrecency { throw MessageSearchError.notImplemented }
    func createChannelInvite(channel: Snowflake, maxAge: Int, maxUses: Int, temporary: Bool, unique: Bool) async throws -> ChannelInvite { throw MessageSearchError.notImplemented }
    func channelInvites(channel: Snowflake) async throws -> [ChannelInvite] { throw MessageSearchError.notImplemented }
    func guildInvites(guild: Snowflake) async throws -> [ChannelInvite] { throw MessageSearchError.notImplemented }
    func deleteInvite(code: String) async throws { throw MessageSearchError.notImplemented }
}

public extension DiscordClientService {
    func sendTyping(channel: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func setPin(channel: Snowflake, message: Snowflake, pinned: Bool) async throws { throw MessageSearchError.notImplemented }
    func forwardMessage(_ message: Message, to channel: Snowflake) async throws -> Message { throw MessageSearchError.notImplemented }
    func crosspostMessage(channel: Snowflake, message: Snowflake) async throws -> Message { throw MessageSearchError.notImplemented }
    func followAnnouncementChannel(channel: Snowflake, webhookChannel: Snowflake) async throws -> FollowedChannel { throw MessageSearchError.notImplemented }
    func channelFollowers(channel: Snowflake) async throws -> [ChannelFollower] { [] }
    func unfollowChannel(channel: Snowflake, webhook: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func userProfile(user: Snowflake, guild: Snowflake?) async throws -> UserProfile { throw MessageSearchError.notImplemented }
    func profileEffect(sku: Snowflake) async throws -> ProfileEffect? { nil }
    func profileFrame(sku: Snowflake) async throws -> ProfileFrame? { nil }
    func createGroupDM(recipients: [Snowflake]) async throws -> PrivateChannel { throw MessageSearchError.notImplemented }
    func editGroupDM(channel: Snowflake, name: String?, clearName: Bool, icon: String?, clearIcon: Bool) async throws -> PrivateChannel { throw MessageSearchError.notImplemented }
    func addGroupRecipient(channel: Snowflake, user: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func removeGroupRecipient(channel: Snowflake, user: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func leaveChannel(_ channel: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func leaveGroupDM(_ channel: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func invitePreview(code: String) async throws -> InvitePreview { throw MessageSearchError.notImplemented }
    func joinInvite(code: String) async throws -> JoinedGuild { throw MessageSearchError.notImplemented }
    func leaveGuild(_ guild: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func guildMember(guild: Snowflake, user: Snowflake) async throws -> Member? { throw MessageSearchError.notImplemented }
    func guildProfile(guild: Snowflake) async throws -> GuildProfile { throw MessageSearchError.notImplemented }
    func userBadges(user: Snowflake?) async throws -> [UserBadge] { throw MessageSearchError.notImplemented }
    func searchGIFs(query: String?) async throws -> [GIFSearchResult] { throw MessageSearchError.notImplemented }
    func editableBadges() async throws -> [UserBadge] { throw MessageSearchError.notImplemented }
    func saveBadgeSettings(_ settings: BadgeSettings) async throws -> BadgeSettings { throw MessageSearchError.notImplemented }
    func ringCall(channel: Snowflake, recipient: Snowflake?) async throws { throw MessageSearchError.notImplemented }
    func stopRinging(channel: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func searchGuildMembers(guild: Snowflake, query: String, limit: Int) async throws -> [Member] { throw MessageSearchError.notImplemented }
    func searchMembers(guild: Snowflake, filter: MemberSearchFilter) async throws -> MemberSearchPage { throw MessageSearchError.notImplemented }
    func modifyGuildMember(guild: Snowflake, user: Snowflake, nick: String?, clearNick: Bool, roles: [Snowflake]?) async throws -> Member { throw MessageSearchError.notImplemented }
    func addGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func removeGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func kickGuildMember(guild: Snowflake, user: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func timeoutGuildMember(guild: Snowflake, user: Snowflake, until: Date?) async throws -> Member { throw MessageSearchError.notImplemented }
    func banGuildMember(guild: Snowflake, user: Snowflake, deleteMessageSeconds: Int?) async throws { throw MessageSearchError.notImplemented }
    func unbanGuildMember(guild: Snowflake, user: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func guildBans(guild: Snowflake, limit: Int, before: Snowflake?) async throws -> [GuildBan] { throw MessageSearchError.notImplemented }
    func guildAuditLog(guild: Snowflake, limit: Int, filter: AuditLogFilter) async throws -> AuditLogPage { throw MessageSearchError.notImplemented }
    func editChannel(_ channel: Channel, name: String?, topic: String?, clearTopic: Bool, slowmode: Int?, nsfw: Bool?) async throws -> Channel { throw MessageSearchError.notImplemented }
    func createGuildChannel(guild: Snowflake, name: String, kind: ChannelKind, parent: Snowflake?, topic: String?, region: String?) async throws -> Channel { throw MessageSearchError.notImplemented }
    func deleteChannel(_ channel: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func voiceRegions() async throws -> [VoiceRegion] { throw MessageSearchError.notImplemented }
    func guildVoiceRegions(guild: Snowflake) async throws -> [VoiceRegion] { throw MessageSearchError.notImplemented }
    func setChannelRegion(_ channel: Snowflake, region: String?) async throws -> Channel { throw MessageSearchError.notImplemented }
    func setVoiceChannelStatus(channel: Snowflake, status: String?) async throws { throw MessageSearchError.notImplemented }
    func setPresence(status: PresenceStatus, customStatus: String?) async throws { throw MessageSearchError.notImplemented }
    func modifyCurrentUser(username: String?, globalName: String?, avatar: String?, clearAvatar: Bool) async throws -> User { throw MessageSearchError.notImplemented }
    func accountProfile(user: Snowflake, patch: AccountProfilePatch?) async throws -> AccountProfileDetails { throw MessageSearchError.notImplemented }
    func modifyUserSettings(_ patch: AccountSettingsPatch) async throws { throw MessageSearchError.notImplemented }
    func requestMembers(guild: Snowflake) async throws { }
    func guildEmojis(guild: Snowflake) async throws -> [CustomEmoji] { [] }
    func guildStickers(guild: Snowflake) async throws -> [Sticker] { [] }
    func stickerPacks() async throws -> [StickerPack] { [] }
    func sticker(_ sticker: Snowflake) async throws -> Sticker { throw MessageSearchError.notImplemented }
    func streamPreview(key: String) async throws -> URL? { nil }
    func sendSticker(channel: Snowflake, sticker: Snowflake, nonce: String) async throws -> Message { throw MessageSearchError.notImplemented }
    func automodRules(guild: Snowflake) async throws -> [AutoModRule] { throw MessageSearchError.notImplemented }
    func createAutoModRule(_ draft: AutoModRuleDraft, guild: Snowflake) async throws -> AutoModRule { throw MessageSearchError.notImplemented }
    func modifyAutomodRule(guild: Snowflake, rule: Snowflake, enabled: Bool?, name: String?) async throws -> AutoModRule { throw MessageSearchError.notImplemented }
    func deleteAutomodRule(guild: Snowflake, rule: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func scheduledEvents(guild: Snowflake) async throws -> [ScheduledEvent] { throw MessageSearchError.notImplemented }
    func createScheduledEvent(guild: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent { throw MessageSearchError.notImplemented }
    func modifyScheduledEvent(guild: Snowflake, event: Snowflake, draft: ScheduledEventDraft) async throws -> ScheduledEvent { throw MessageSearchError.notImplemented }
    func deleteScheduledEvent(guild: Snowflake, event: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func scheduledEventInterested(guild: Snowflake, event: Snowflake) async throws -> [User] { throw MessageSearchError.notImplemented }
    func scheduledEventExceptions(guild: Snowflake, event: Snowflake) async throws -> [ScheduledEventException] { throw MessageSearchError.notImplemented }
    func createScheduledEventException(guild: Snowflake, event: Snowflake, start: Date?, end: Date?, isCanceled: Bool) async throws -> ScheduledEventException { throw MessageSearchError.notImplemented }
    func modifyScheduledEventException(guild: Snowflake, event: Snowflake, exception: Snowflake, start: Date?, end: Date?, isCanceled: Bool) async throws -> ScheduledEventException { throw MessageSearchError.notImplemented }
    func deleteScheduledEventException(guild: Snowflake, event: Snowflake, exception: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func welcomeScreen(guild: Snowflake) async throws -> WelcomeScreen { throw MessageSearchError.notImplemented }
    func modifyWelcomeScreen(guild: Snowflake, description: String?, channels: [WelcomeChannel], enabled: Bool) async throws -> WelcomeScreen { throw MessageSearchError.notImplemented }
    func guildDiscovery(guild: Snowflake) async throws -> GuildDiscovery? { throw MessageSearchError.notImplemented }
    func guildTemplate(code: String) async throws -> GuildTemplate { throw MessageSearchError.notImplemented }
    func guildTemplates(guild: Snowflake) async throws -> [GuildTemplate] { throw MessageSearchError.notImplemented }
    func createGuildFromTemplate(code: String, name: String, icon: String?) async throws -> Snowflake { throw MessageSearchError.notImplemented }
    func createGuild(name: String, icon: String?) async throws -> Snowflake { throw MessageSearchError.notImplemented }
    func guildSettings(guild: Snowflake) async -> GuildSettings? { nil }
    func modifyGuild(guild: Snowflake, patch: GuildSettingsPatch) async throws -> GuildSettings { throw MessageSearchError.notImplemented }
    func guildVanityURL(guild: Snowflake) async throws -> GuildVanityURL { throw MessageSearchError.notImplemented }
    func modifyGuildVanityURL(guild: Snowflake, code: String) async throws -> GuildVanityURL { throw MessageSearchError.notImplemented }
    func guildDiscoveryCategories(guild: Snowflake) async throws -> [DiscoveryCategory] { throw MessageSearchError.notImplemented }
    func discoveryGuilds(category: Snowflake, offset: Int?, limit: Int?) async throws -> [DiscoveryGuild] { throw MessageSearchError.notImplemented }
    func guildDiscoveryValid(guild: Snowflake) async throws -> Bool { throw MessageSearchError.notImplemented }
    func guildPreview(guild: Snowflake) async throws -> GuildPreview? { throw MessageSearchError.notImplemented }
    func guildOnboarding(guild: Snowflake) async throws -> GuildOnboarding? { throw MessageSearchError.notImplemented }
    func modifyGuildOnboarding(guild: Snowflake, enabled: Bool, defaultChannelIDs: [Snowflake],
                               prompts: [OnboardingPrompt], mode: UInt8) async throws -> GuildOnboarding { throw MessageSearchError.notImplemented }
    func submitGuildOnboarding(guild: Snowflake, answers: OnboardingAnswers) async throws { throw MessageSearchError.notImplemented }
    func guildIntegrations(guild: Snowflake) async throws -> [GuildIntegration] { throw MessageSearchError.notImplemented }
    func deleteGuildIntegration(guild: Snowflake, integration: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func guildJoinRequests(guild: Snowflake, status: JoinRequestStatus, limit: UInt32?, after: String?) async throws -> [GuildJoinRequest] { throw MessageSearchError.notImplemented }
    func guildJoinRequest(guild: Snowflake, request: String) async throws -> GuildJoinRequest { throw MessageSearchError.notImplemented }
    func actionGuildJoinRequest(guild: Snowflake, request: String, action: JoinRequestAction) async throws -> GuildJoinRequest { throw MessageSearchError.notImplemented }
    func deleteGuildJoinRequest(guild: Snowflake, request: String) async throws { throw MessageSearchError.notImplemented }
    func membershipScreening(guild: Snowflake) async throws -> MembershipScreening { throw MessageSearchError.notImplemented }
    func modifyMembershipScreening(guild: Snowflake, description: String?,
                                   fields: [ScreeningField]) async throws -> MembershipScreening { throw MessageSearchError.notImplemented }
    func submitMembershipScreening(guild: Snowflake, submission: ScreeningSubmission) async throws { throw MessageSearchError.notImplemented }
    func pruneCount(guild: Snowflake, days: Int, roles: [Snowflake]) async throws -> Int { throw MessageSearchError.notImplemented }
    func beginPrune(guild: Snowflake, days: Int, computeCount: Bool,
                    roles: [Snowflake]) async throws -> Int? { throw MessageSearchError.notImplemented }
    func defaultSoundboardSounds() async throws -> [SoundboardSound] { throw MessageSearchError.notImplemented }
    func guildSoundboardSounds(guild: Snowflake) async throws -> [SoundboardSound] { throw MessageSearchError.notImplemented }
    func createGuildSoundboardSound(guild: Snowflake, name: String, sound: String, volume: Double?, emojiName: String?) async throws -> SoundboardSound { throw MessageSearchError.notImplemented }
    func modifyGuildSoundboardSound(guild: Snowflake, sound: Snowflake, name: String?, volume: Double?, emojiName: String?) async throws -> SoundboardSound { throw MessageSearchError.notImplemented }
    func deleteGuildSoundboardSound(guild: Snowflake, sound: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func sendSoundboardSound(channel: Snowflake, sound: Snowflake) async throws { throw MessageSearchError.notImplemented }
    func applicationCommands(guild: Snowflake?) async throws -> [ApplicationCommand] { throw MessageSearchError.notImplemented }
    func applicationCommandIndex(channel: Snowflake, guild: Snowflake?) async throws -> [ApplicationCommand] { throw MessageSearchError.notImplemented }
    func invokeApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake, options: [CommandOptionValue]) async throws -> String { throw MessageSearchError.notImplemented }
    func autocompleteApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake, options: [CommandOptionValue], focused: String, value: String) async throws -> [CommandChoice] { throw MessageSearchError.notImplemented }
    func activeSessions() async throws -> [ActiveSession] { throw MessageSearchError.notImplemented }
    func revokeSession(_ session: String) async throws { throw MessageSearchError.notImplemented }
    func authorizedApplications() async throws -> [AuthorizedApplication] { throw MessageSearchError.notImplemented }
    func revokeAuthorizedApplication(_ application: Snowflake) async throws { throw MessageSearchError.notImplemented }
}

/// One webhook, either as a channel owns it or as the guild-wide list reports it. `token`
/// is a credential: it is carried so the UI can build a webhook URL, and must never be
/// logged or shown unmasked.
public struct Webhook: Identifiable, Hashable, Sendable {
    public var id: Snowflake
    /// Empty when Discord reports no name.
    public var name: String
    /// The channel the webhook posts into.
    public var channelID: Snowflake
    /// Set on the guild-wide list, where a webhook may belong to any channel.
    public var guildID: Snowflake?
    public var token: String?
    public var avatarURL: URL?
    /// The user that created the webhook, when Discord reports one.
    public var owner: User?
    /// Set when an application owns the webhook instead of a user.
    public var applicationID: Snowflake?
    public init(id: Snowflake, name: String, channelID: Snowflake, guildID: Snowflake? = nil,
                token: String? = nil, avatarURL: URL? = nil, owner: User? = nil,
                applicationID: Snowflake? = nil) {
        self.id = id; self.name = name; self.channelID = channelID; self.guildID = guildID
        self.token = token
        self.avatarURL = avatarURL; self.owner = owner; self.applicationID = applicationID
    }

    /// The address that posts through the webhook, as Discord's own client copies it. It holds
    /// the token. Nil when Discord reported none.
    public var url: URL? {
        guard let token, !token.isEmpty else { return nil }
        return URL(string: "https://discord.com/api/webhooks/\(id)")?.appending(component: token)
    }

    /// The token with everything but its last four characters replaced, so a screenshot
    /// or a shared screen does not leak it. Nil when Discord reported no token.
    public var maskedToken: String? {
        guard let token, !token.isEmpty else { return nil }
        return String(repeating: "•", count: max(4, token.count - 4)) + token.suffix(4)
    }
}

/// One place the account is signed in. The id is an opaque hash, not a snowflake.
public struct ActiveSession: Identifiable, Hashable, Sendable {
    public var id: String
    /// The client's own name, such as "Discord Client".
    public var client: String
    public var os: String
    /// "desktop", "mobile" or "web".
    public var platform: String
    /// Discord's approximate location for the client, never an exact address.
    public var location: String
    /// Whether this is the session the app is using. Discord does not report it, so a
    /// service that cannot tell leaves it false.
    public var isCurrent: Bool
    public init(id: String, client: String = "", os: String = "", platform: String = "",
                location: String = "", isCurrent: Bool = false) {
        self.id = id; self.client = client; self.os = os
        self.platform = platform; self.location = location; self.isCurrent = isCurrent
    }

    /// The parts of the client info that are present, joined for one line.
    public var detail: String {
        [os, platform, location].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// One application the account has authorized. No credential is carried here.
public struct AuthorizedApplication: Identifiable, Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    /// The icon hash Discord reports, not a URL.
    public var icon: String?
    public var description: String
    public var scopes: [String]
    /// Whether the application also has a bot user in the account's guilds.
    public var isBot: Bool
    public init(id: Snowflake, name: String, icon: String? = nil, description: String = "",
                scopes: [String] = [], isBot: Bool = false) {
        self.id = id; self.name = name; self.icon = icon
        self.description = description; self.scopes = scopes; self.isBot = isBot
    }

    /// The scopes as one line, or nil when Discord reported none.
    public var scopeSummary: String? {
        scopes.isEmpty ? nil : scopes.joined(separator: ", ")
    }
}

/// One option of an onboarding prompt. Discord requires a title and a description when
/// the configuration is written back, so both are checked before a save leaves the app.
public struct OnboardingPromptOption: Hashable, Sendable {
    /// Nil for an option the sheet has just added; Discord assigns one on the next read.
    public var id: Snowflake?
    public var title: String
    public var description: String
    public var channelIDs: [Snowflake]
    public var roleIDs: [Snowflake]
    public var emojiID: Snowflake?
    public var emojiName: String?
    public init(id: Snowflake? = nil, title: String = "", description: String = "",
                channelIDs: [Snowflake] = [], roleIDs: [Snowflake] = [],
                emojiID: Snowflake? = nil, emojiName: String? = nil) {
        self.id = id; self.title = title; self.description = description
        self.channelIDs = channelIDs; self.roleIDs = roleIDs
        self.emojiID = emojiID; self.emojiName = emojiName
    }
}

/// One onboarding prompt: a question with the options a new member picks from.
public struct OnboardingPrompt: Hashable, Sendable {
    public var id: Snowflake?
    public var title: String
    /// Whether a member may pick only one of the options.
    public var singleSelect: Bool
    /// Whether the prompt has to be answered before onboarding finishes.
    public var required: Bool
    /// Whether the prompt is shown during onboarding rather than only in the channel browser.
    public var inOnboarding: Bool
    public var options: [OnboardingPromptOption]
    public init(id: Snowflake? = nil, title: String = "", singleSelect: Bool = false,
                required: Bool = false, inOnboarding: Bool = true,
                options: [OnboardingPromptOption] = []) {
        self.id = id; self.title = title; self.singleSelect = singleSelect
        self.required = required; self.inOnboarding = inOnboarding; self.options = options
    }
}

/// A guild's onboarding configuration. Discord reports none for a guild without one, so a
/// service that cannot tell returns nil rather than an empty configuration.
public struct GuildOnboarding: Hashable, Sendable {
    public var guildID: Snowflake
    public var enabled: Bool
    public var defaultChannelIDs: [Snowflake]
    public var prompts: [OnboardingPrompt]
    /// The option ids this member already picked, so a reopened form can show them.
    public var responses: [Snowflake]
    /// 0 default, 1 advanced.
    public var mode: UInt8
    public init(guildID: Snowflake, enabled: Bool = false, defaultChannelIDs: [Snowflake] = [],
                prompts: [OnboardingPrompt] = [], responses: [Snowflake] = [],
                mode: UInt8 = 0) {
        self.guildID = guildID; self.enabled = enabled
        self.defaultChannelIDs = defaultChannelIDs; self.prompts = prompts
        self.responses = responses; self.mode = mode
    }

    /// The limits the core enforces, so the sheet refuses an update it would reject.
    public enum Limits {
        public static let promptCount = 5
        public static let optionCount = 15
        public static let defaultChannelCount = 7
        public static let promptTitleLength = 100
        public static let optionTitleLength = 50
        public static let optionDescriptionLength = 100
    }

    public enum ValidationFailure: Equatable, Sendable {
        case promptTitleRequired
        case promptTitleTooLong
        case promptWithoutOptions
        case tooManyPrompts
        case tooManyOptions
        case optionTitleRequired
        case optionTitleTooLong
        case optionDescriptionRequired
        case optionDescriptionTooLong
        case tooManyDefaultChannels
        case controlCharacter

        public var message: String {
            switch self {
            case .promptTitleRequired:
                LocalizedString.string("members.onboarding.validation.promptTitleRequired")
            case .promptTitleTooLong:
                LocalizedString.string("members.onboarding.validation.promptTitleTooLong",
                                       GuildOnboarding.Limits.promptTitleLength)
            case .promptWithoutOptions:
                LocalizedString.string("members.onboarding.validation.promptWithoutOptions")
            case .tooManyPrompts:
                LocalizedString.string("members.onboarding.validation.tooManyPrompts",
                                       GuildOnboarding.Limits.promptCount)
            case .tooManyOptions:
                LocalizedString.string("members.onboarding.validation.tooManyOptions",
                                       GuildOnboarding.Limits.optionCount)
            case .optionTitleRequired:
                LocalizedString.string("members.onboarding.validation.optionTitleRequired")
            case .optionTitleTooLong:
                LocalizedString.string("members.onboarding.validation.optionTitleTooLong",
                                       GuildOnboarding.Limits.optionTitleLength)
            case .optionDescriptionRequired:
                LocalizedString.string("members.onboarding.validation.optionDescriptionRequired")
            case .optionDescriptionTooLong:
                LocalizedString.string("members.onboarding.validation.optionDescriptionTooLong",
                                       GuildOnboarding.Limits.optionDescriptionLength)
            case .tooManyDefaultChannels:
                LocalizedString.string("members.onboarding.validation.tooManyDefaultChannels",
                                       GuildOnboarding.Limits.defaultChannelCount)
            case .controlCharacter:
                LocalizedString.string("members.onboarding.validation.controlCharacter")
            }
        }
    }

    /// The first limit this configuration breaks, or nil when the core would accept it.
    public var validationFailure: ValidationFailure? {
        if defaultChannelIDs.count > Limits.defaultChannelCount { return .tooManyDefaultChannels }
        if prompts.count > Limits.promptCount { return .tooManyPrompts }
        for prompt in prompts {
            let title = prompt.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { return .promptTitleRequired }
            if title.count > Limits.promptTitleLength { return .promptTitleTooLong }
            if Self.hasControlCharacter(prompt.title) { return .controlCharacter }
            if prompt.options.isEmpty { return .promptWithoutOptions }
            if prompt.options.count > Limits.optionCount { return .tooManyOptions }
            for option in prompt.options {
                let optionTitle = option.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if optionTitle.isEmpty { return .optionTitleRequired }
                if optionTitle.count > Limits.optionTitleLength { return .optionTitleTooLong }
                let description = option.description.trimmingCharacters(in: .whitespacesAndNewlines)
                if description.isEmpty { return .optionDescriptionRequired }
                if description.count > Limits.optionDescriptionLength {
                    return .optionDescriptionTooLong
                }
                if Self.hasControlCharacter(option.title)
                    || Self.hasControlCharacter(option.description) {
                    return .controlCharacter
                }
            }
        }
        return nil
    }

    /// Prompt titles and option text are single-line, so a newline counts as a control
    /// character here.
    private static func hasControlCharacter(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

/// The account an integration belongs to.
public struct IntegrationAccount: Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    public init(id: Snowflake, name: String = "") {
        self.id = id; self.name = name
    }
}

/// One guild integration. Discord does not let a client add one, so the sheet is read-only.
public struct GuildIntegration: Identifiable, Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    /// Discord's integration type, such as "twitch" or "youtube".
    public var kind: String
    public var enabled: Bool
    public var account: IntegrationAccount?
    public var syncing: Bool
    public var roleConnections: Bool
    public init(id: Snowflake, name: String = "", kind: String = "", enabled: Bool = false,
                account: IntegrationAccount? = nil, syncing: Bool = false,
                roleConnections: Bool = false) {
        self.id = id; self.name = name; self.kind = kind; self.enabled = enabled
        self.account = account; self.syncing = syncing; self.roleConnections = roleConnections
    }

    /// The type as a readable label. A type this client does not know keeps its raw value.
    public var kindLabel: String {
        switch kind {
        case "discord": LocalizedString.string("members.integrations.type.discord")
        case "twitch": LocalizedString.string("members.integrations.type.twitch")
        case "youtube": LocalizedString.string("members.integrations.type.youtube")
        case "guild_subscription": LocalizedString.string("members.integrations.type.guildSubscription")
        default: kind.isEmpty
            ? LocalizedString.string("members.integrations.type.unknown")
            : kind
        }
    }

    /// The state badges the row shows, in a fixed order.
    public var badges: [String] {
        var badges = [enabled
                      ? LocalizedString.string("members.integrations.enabled")
                      : LocalizedString.string("members.integrations.disabled")]
        if syncing { badges.append(LocalizedString.string("members.integrations.syncing")) }
        if roleConnections {
            badges.append(LocalizedString.string("members.integrations.roleConnections"))
        }
        return badges
    }
}

/// One answer on a join request's application form.
public struct JoinRequestFormResponse: Hashable, Sendable {
    /// `TERMS`, `TEXT_INPUT`, `PARAGRAPH` or `MULTIPLE_CHOICE`.
    public var fieldType: String
    public var label: String
    public var values: [String]
    public init(fieldType: String = "", label: String = "", values: [String] = []) {
        self.fieldType = fieldType; self.label = label; self.values = values
    }

    /// The answer as one line, since a multiple choice can carry several values.
    public var answer: String { values.joined(separator: ", ") }
}

/// The status a join request is filtered by.
public enum JoinRequestStatus: String, CaseIterable, Hashable, Sendable {
    case submitted = "SUBMITTED"
    case approved = "APPROVED"
    case rejected = "REJECTED"

    public var title: String {
        switch self {
        case .submitted: LocalizedString.string("members.requests.status.submitted")
        case .approved: LocalizedString.string("members.requests.status.approved")
        case .rejected: LocalizedString.string("members.requests.status.rejected")
        }
    }
}

/// What a moderator does with one join request.
public enum JoinRequestAction: Hashable, Sendable {
    case approve
    case reject
}

/// One request to join a guild that requires approval. Discord identifies it by an opaque
/// string, so the id is a `String` rather than a snowflake.
public struct GuildJoinRequest: Identifiable, Hashable, Sendable {
    public var id: String
    public var guildID: Snowflake?
    public var userID: Snowflake?
    public var createdAt: Date?
    public var actionedAt: Date?
    public var actionedByUserID: Snowflake?
    public var interviewChannelID: Snowflake?
    /// `SUBMITTED`, `APPROVED` or `REJECTED`.
    public var applicationStatus: String
    public var formResponses: [JoinRequestFormResponse]
    public var user: User?
    public init(id: String, guildID: Snowflake? = nil, userID: Snowflake? = nil,
                createdAt: Date? = nil, actionedAt: Date? = nil,
                actionedByUserID: Snowflake? = nil, interviewChannelID: Snowflake? = nil,
                applicationStatus: String = "", formResponses: [JoinRequestFormResponse] = [],
                user: User? = nil) {
        self.id = id; self.guildID = guildID; self.userID = userID
        self.createdAt = createdAt; self.actionedAt = actionedAt
        self.actionedByUserID = actionedByUserID
        self.interviewChannelID = interviewChannelID
        self.applicationStatus = applicationStatus
        self.formResponses = formResponses; self.user = user
    }

    /// The status as a value, or nil for a word this client does not know.
    public var status: JoinRequestStatus? { JoinRequestStatus(rawValue: applicationStatus) }

    /// The name the row shows: the applicant's display name, then username, then the id.
    public var applicantName: String {
        if let user { return user.displayName.isEmpty ? user.username : user.displayName }
        return userID.map { "#\($0)" } ?? LocalizedString.string("members.requests.unknownApplicant")
    }

    /// Whether the request still waits for a decision, which is what gates the buttons.
    public var isPending: Bool { status == .submitted }
}
