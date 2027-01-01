import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// Every key the settings surfaces use. A key used without a catalog entry, or
/// left in the catalog after its caller is gone, fails here.
private let settingsKeys = [
    "settings.common.save",
    "settings.common.saving",

    "settings.tab.account",
    "settings.sidebar.search",
    "settings.sidebar.clearSearch",
    "settings.sidebar.noResults",
    "settings.sidebar.group.account",
    "settings.sidebar.group.app",
    "settings.tab.privacy",
    "settings.tab.appearance",
    "settings.tab.notifications",
    "settings.tab.voiceVideo",
    "settings.tab.about",

    "settings.notifications.section",
    "settings.notifications.enable",
    "settings.notifications.detail",

    "settings.appearance.section",
    "settings.appearance.mode",
    "settings.appearance.accent",
    "settings.appearance.accentMonochrome",
    "settings.appearance.background",
    "settings.appearance.transparency",
    "settings.appearance.transparencyLess",
    "settings.appearance.transparencyMore",
    "settings.appearance.contrastNote",
    "settings.appearance.layoutSection",
    "settings.appearance.density",
    "settings.appearance.reset",

    "settings.about.version",
    "settings.about.developmentBuild",
    "settings.about.revisionUnknown",
    "settings.about.modified",
    "settings.about.tagline",

    "settings.account.profileSection",
    "settings.account.changeAvatar",
    "settings.account.removeAvatar",
    "settings.account.usernameField",
    "settings.account.displayNameField",
    "settings.account.placeholderDisplayName",
    "settings.account.usernameLengthError",
    "settings.account.usernameCharactersError",
    "settings.account.displayNameLengthError",
    "settings.account.avatarUnsupportedType",
    "settings.account.avatarTooLarge",
    "settings.account.avatarUnreadable",

    "settings.account.statusSection",
    "settings.account.statusField",
    "settings.account.customStatusField",
    "settings.account.customStatusEmojiField",
    "settings.account.customStatusCounter",
    "settings.account.saveStatus",
    "settings.account.clearCustomStatus",

    "settings.account.preferencesSection",
    "settings.account.themeField",
    "settings.account.themeDark",
    "settings.account.themeLight",
    "settings.account.localeField",
    "settings.account.compactMessages",
    "settings.account.inlineAttachmentMedia",
    "settings.account.showEmbeds",
    "settings.account.autoplayGIFs",
    "settings.account.animateEmoji",
    "settings.account.savePreferences",

    "settings.privacy.section",
    "settings.privacy.explicitFilter",
    "settings.privacy.explicitFilterDisabled",
    "settings.privacy.explicitFilterNoRoles",
    "settings.privacy.explicitFilterAll",
    "settings.privacy.allowAccessibilityDetection",
    "settings.privacy.detectPlatformAccounts",
    "settings.privacy.contactSync",
    "settings.privacy.activityJoining",
    "settings.privacy.passwordless",
    "settings.privacy.dmSection",
    "settings.privacy.dmAll",
    "settings.privacy.dmMutualGuilds",
    "settings.privacy.dmMutualFriends",
    "settings.privacy.dmNote",
    "settings.privacy.restrictedSection",
    "settings.privacy.defaultGuildsRestricted",
    "settings.privacy.restrictedEmpty",
    "settings.privacy.restrictedCount",
    "settings.privacy.contentSection",
    "settings.privacy.viewNsfwGuilds",
    "settings.privacy.viewNsfwCommands",
    "settings.privacy.advancedSection",
    "settings.privacy.developerMode",
    "settings.privacy.disableGamesTab",
    "settings.privacy.enableTtsCommand",
    "settings.privacy.streamNotifications",
    "settings.privacy.showCurrentGame",
    "settings.privacy.localGameDetection",
    "settings.privacy.localGameNote",
    "settings.privacy.save",

    "settings.voice.devicesSection",
    "settings.voice.inputDevice",
    "settings.voice.outputDevice",
    "settings.voice.systemDefault",
    "settings.voice.noDevices",
    "settings.voice.missingDevice",
    "settings.voice.switchingNote",
    "settings.voice.volumeSection",
    "settings.voice.inputVolume",
    "settings.voice.micTest.section",
    "settings.voice.micTest.start",
    "settings.voice.micTest.stop",
    "settings.voice.micTest.level",
    "settings.voice.micTest.permission",
    "settings.voice.micTest.unavailable",
    "settings.voice.micTest.inCall",
    "settings.voice.outputVolume",
    "settings.voice.inputModeSection",
    "settings.voice.mode",
    "settings.voice.pushToTalkKey",
    "settings.voice.reset",
]

/// Every key the chat surfaces use: the timeline, the composer, the message rows,
/// their attachments and the polls.
private let chatKeys = [
    "chat.header.actions",
    "chat.header.showTopic",
    "root.inboxUnread",
    "root.notificationsHelp",
    "root.notificationsUnavailable",
    "app.menu.back",
    "app.menu.forward",
    "chat.common.cancel",
    "chat.common.save",
    "chat.common.retry",
    "chat.common.deleteMessage",
    "chat.common.thisCannotBeUndone",
    "chat.common.notAvailableInThisView",

    "chat.timeline.deleteOwnMessageTitle",
    "chat.timeline.deleteOtherMessageTitle",
    "chat.timeline.contextBanner",
    "chat.timeline.returnToLatest",
    "chat.timeline.historyLimit",
    "chat.timeline.updatingReactions",
    "chat.timeline.noChannelTitle",
    "chat.start.title",
    "chat.start.channel",
    "chat.start.thread",
    "chat.mention.channelsAndRoles", "chat.mention.serverGuide", "chat.mention.linkedRoles",
    "chat.composer.lockedPermission", "chat.composer.lockedThread", "forum.newPostDenied",
    "chat.start.direct",
    "chat.start.group",
    "chat.timeline.noChannelDetail",
    "chat.timeline.messagesLabelChannel",
    "chat.timeline.messagesLabelDirect",
    "chat.timeline.messagesLabel",

    "chat.composer.placeholderChannel",
    "chat.composer.placeholderDirect",
    "chat.composer.placeholder",
    "chat.composer.editing",
    "chat.composer.replyingTo",
    "chat.composer.attachmentPreview",
    "chat.composer.cancelReply",
    "chat.composer.attachHelp",
    "chat.composer.attachLabel",
    "chat.composer.attachHint",
    "chat.composer.attachPrompt",
    "chat.composer.createPoll",
    "chat.composer.fieldHint",
    "chat.composer.emoji",
    "chat.composer.emojiHint",
    "chat.composer.sendHelp",
    "chat.composer.sendLabel",
    "chat.composer.sendHint",
    "chat.bulkDelete.title",
    "chat.bulkDelete.done",
    "chat.bulkDelete.empty",
    "chat.bulkDelete.explainer",
    "chat.bulkDelete.selectAll",
    "chat.bulkDelete.clear",
    "chat.bulkDelete.count",
    "chat.bulkDelete.delete",
    "chat.bulkDelete.cancel",
    "chat.bulkDelete.deleted",
    "chat.bulkDelete.attachmentOnly",
    "chat.bulkDelete.confirmTitle",
    "chat.bulkDelete.confirmDetail",
    "chat.bulkDelete.tooMany",
    "chat.composer.commandFailed",
    "chat.composer.preparingAttachments",
    "chat.composer.removeAttachment",
    "chat.composer.attachmentTooMany",
    "chat.composer.attachmentTooLarge",
    "chat.composer.attachmentTotalTooLarge",
    "chat.composer.attachmentDuplicate",
    "chat.composer.attachmentUnreadable",
    "chat.composer.ephemeralNotice",
    "chat.composer.dismiss",
    "chat.composer.dismissNotice",
    "chat.composer.slowmode",
    "chat.composer.slowmodeLabel",
    "chat.composer.slowmodeRemaining",
    "chat.composer.commandLabel",
    "chat.composer.mentionSuggestion",
    "chat.composer.roleSuggestion",
    "chat.composer.channelSuggestion",
    "chat.composer.emojiSuggestion",

    "chat.typing.one",
    "chat.typing.two",
    "chat.typing.several",

    "chat.request.prompt",
    "chat.request.accept",
    "chat.request.block",

    "chat.header.renameGroup",
    "chat.header.changeGroupIcon",
    "chat.header.removeGroupIcon",
    "chat.header.groupIconFailed",
    "chat.header.groupIconTooLarge",
    "chat.header.renameGroupTitle",
    "chat.header.groupNameField",
    "chat.header.leaveGroup",
    "chat.header.follow",
    "chat.header.leaveGroupTitle",
    "chat.header.leaveGroupDetail",
    "chat.header.memberCount",

    "chat.row.edited",
    "chat.row.editedSuffix",
    "chat.row.todayAt",
    "chat.row.yesterdayAt",
    "chat.row.today",
    "chat.row.yesterday",
    "chat.row.copyMessageLink",
    "chat.favoriteGIF.trending",
    "shortcuts.deleteSelected",
    "shortcuts.messageActions",
    "voice.controls.pending",
    "voice.error.deviceRestart",
    "chat.row.moreReactions",
    "chat.emoji.server",
    "chat.row.react",
    "chat.row.createThread",
    "chat.row.reply",
    "chat.row.pin",
    "chat.row.unpin",
    "chat.row.forward",
    "chat.row.publish",
    "chat.row.alreadyPublished",
    "chat.row.publishHelp",
    "chat.row.edit",
    "chat.row.deleteOther",
    "chat.row.openMenu",
    "chat.row.botBadge",
    "chat.row.clickToSeeAttachment",
    "chat.row.originalDeleted",
    "chat.row.originalUnavailable",
    "chat.row.uploadingAttachments",
    "chat.row.uploadBytes",
    "chat.row.sendFailed",

    "chat.announcement.replyAttachment",
    "chat.announcement.replyExcerpt",
    "chat.announcement.replyDeleted",
    "chat.announcement.replyUnavailable",
    "chat.announcement.reactions.one",
    "chat.announcement.reactions.other",
    "chat.announcement.attachment",
    "chat.announcement.kind.image",
    "chat.announcement.kind.video",
    "chat.announcement.kind.audio",
    "chat.announcement.kind.voice",
    "chat.announcement.kind.file",

    "chat.attachment.openImage",
    "chat.attachment.download",
    "chat.attachment.playVoice",
    "chat.attachment.voiceUnsupported",
    "chat.attachment.voiceLabel",
    "chat.attachment.sticker",
    "chat.attachment.imageFallback",
    "chat.reaction.label",
    "chat.reaction.labelMine",

    "chat.embed.gif",
    "chat.forward.label",
    "chat.component.interactionsUnsupported",
    "chat.components.selectedCount",
    "chat.components.confirm",

    "chat.modal.untitled",
    "chat.modal.cancel",
    "chat.modal.submit",
    "chat.modal.requiredMark",
    "chat.modal.required",
    "chat.modal.tooLong",
    "chat.modal.tooShort",

    "chat.poll.multipleAnswers",
    "chat.poll.singleAnswer",
    "chat.poll.layout",
    "chat.poll.youVoted",
    "chat.poll.resultsUnavailable",
    "chat.poll.ended",
    "chat.poll.expires",
    "chat.poll.vote",
    "chat.poll.withdraw",
    "chat.poll.end",
]

/// Every key the sidebar surfaces use: the finder field, the channel and DM lists,
/// the user panel and the titlebar menu.
private let sidebarKeys = [
    "sidebar.title.moderation",
    "sidebar.title.community",
    "sidebar.title.serverAssets",
    "sidebar.title.invitesIntegrations",
    "sidebar.common.cancel",
    "sidebar.common.save",
    "sidebar.common.deleteChannel",
    "sidebar.common.thisCannotBeUndone",

    "sidebar.finder.placeholder",
    "sidebar.finder.help",
    "sidebar.finder.hint",

    "sidebar.category.createChannel",
    "sidebar.category.collapsed",
    "sidebar.category.expanded",
    "sidebar.channel.spoken.text",
    "sidebar.channel.spoken.announcement",
    "sidebar.channel.spoken.forum",
    "sidebar.channel.spoken.media",
    "sidebar.channel.spoken.voice",
    "sidebar.channel.spoken.stage",
    "sidebar.channel.spoken.category",
    "sidebar.channel.unread",
    "sidebar.channel.mention.one",
    "sidebar.channel.mention.other",
    "sidebar.channel.edit",
    "sidebar.channel.bulkDelete",
    "sidebar.channel.deleteTitle",

    "sidebar.dm.friends",
    "sidebar.dm.memberCount",
    "sidebar.dm.requestsSection",
    "sidebar.dm.requestsCollapsed",
    "sidebar.dm.requestsExpanded",

    "sidebar.panel.online",
    "sidebar.panel.idle",
    "sidebar.panel.dnd",
    "sidebar.panel.invisible",
    "sidebar.panel.setCustomStatus",
    "sidebar.panel.clearCustomStatus",
    "sidebar.panel.setStatus",
    "sidebar.panel.mute",
    "sidebar.panel.unmute",
    "sidebar.panel.deafen",
    "sidebar.panel.undeafen",
    "sidebar.panel.settings",
    "sidebar.panel.customStatusTitle",
    "sidebar.panel.customStatusField",

    "sidebar.title.directMessages",
    "sidebar.title.markRead",
    "sidebar.title.retryMarkRead",
    "sidebar.title.markingRead",
    "sidebar.title.markReadAccepted",
    "sidebar.title.markReadFailed",
    "sidebar.title.markAllRead",
    "sidebar.title.newMessage",
    "sidebar.title.onlineCount",
    "sidebar.title.markScopeRead",
    "sidebar.title.createChannel",
    "sidebar.title.bannedMembers",
    "sidebar.title.auditLog",
    "sidebar.title.automod",
    "sidebar.title.events",
    "sidebar.title.welcomeScreen",
    "sidebar.title.roles",
    "sidebar.title.emoji",
    "sidebar.title.stickers",
    "sidebar.title.soundboard",
    "sidebar.title.discovery",
    "sidebar.title.templates",
    "sidebar.title.invitePeople",
    "sidebar.title.notificationSettings",
    "sidebar.title.serverSettings",
    "sidebar.title.joinRequests",
    "sidebar.title.copyServerID",
    "sidebar.title.leaveServer",
    "sidebar.title.dmOptions",
    "sidebar.title.serverOptions",
    "sidebar.title.leaveServerTitle",
    "sidebar.title.leaveServerDetail",
]

/// Every key the member-management sheets use: the member list, roles, emoji, stickers,
/// AutoMod, the audit log, scheduled events, the welcome screen, the soundboard, bans,
/// discovery and templates.
private let membersKeys = [
    "members.list.searchPlaceholder",
    "members.list.clearSearch",
    "members.list.retry",
    "members.list.loading",
    "members.list.loadingFullDirectory",
    "members.list.partialDirectory",
    "members.list.empty",
    "members.list.noMatches",
    "members.list.sectionHeader",
    "members.list.sectionOnline",
    "members.list.sectionOffline",
    "members.list.sectionUnknown",
    "members.list.botBadge",
    "members.list.timedOutUntil",
    "members.list.serverMuted",
    "members.list.serverDeafened",
    "members.list.changeNickname",
    "members.list.timeoutMenu",
    "members.list.removeTimeout",
    "members.list.voiceMenu",
    "members.list.serverMute",
    "members.list.serverDeafen",
    "members.list.removeServerMute",
    "members.list.removeServerDeafen",
    "members.list.rolesMenu",
    "members.list.noAssignableRoles",
    "members.list.startSelection",
    "members.list.endSelection",
    "members.list.select",
    "members.list.deselect",
    "members.list.selectedCount",
    "members.list.bulkAddRole",
    "members.list.bulkRemoveRole",
    "members.list.bulkClear",
    "members.list.bulkAllApplied",
    "members.list.bulkPartial",

    "members.list.bulkMore",
    "members.list.bulkNickname",
    "members.list.bulkTimeout",
    "members.list.bulkKick",
    "members.list.bulkBan",
    "members.list.bulkNicknameTitle",
    "members.list.bulkNicknameField",
    "members.list.bulkNicknameHelp",
    "members.list.bulkTimeoutTitle",
    "members.list.bulkTimeoutDuration",
    "members.list.bulkTimeoutClear",
    "members.list.bulkKickTitle",
    "members.list.bulkKickMessage",
    "members.list.bulkBanTitle",
    "members.list.bulkBanMessage",
    "members.list.bulkCancel",
    "members.list.bulkConfirmNickname",
    "members.list.bulkConfirmTimeout",
    "members.list.bulkConfirmKick",
    "members.list.bulkConfirmBan",
    "members.list.bulkAllDone",
    "members.list.bulkPartialDone",
    "members.list.bulkDurationMinutes",
    "members.list.bulkDurationHours",
    "members.list.bulkDurationDays",
    "members.list.kick",
    "members.list.ban",
    "members.list.nicknameTitle",
    "members.list.nicknameField",
    "members.list.nicknameHint",
    "members.list.cancel",
    "members.list.save",
    "members.list.kickTitle",
    "members.list.kickDetail",
    "members.list.banTitle",
    "members.list.banDetail",
    "members.list.serverMuteTitle",
    "members.list.serverMuteDetail",
    "members.list.serverDeafenTitle",
    "members.list.serverDeafenDetail",
    "members.list.rolesFailed",
    "members.list.roleAdded",
    "members.list.roleRemoved",
    "members.list.timeoutFailed",
    "members.list.timeoutApplied",
    "members.list.timeoutRemoved",
    "members.list.voiceFailed",
    "members.list.serverMutedNotice",
    "members.list.serverMuteRemoved",
    "members.list.serverDeafenedNotice",
    "members.list.serverDeafenRemoved",
    "members.list.timeoutOption.60Seconds",
    "members.list.timeoutOption.5Minutes",
    "members.list.timeoutOption.10Minutes",
    "members.list.timeoutOption.1Hour",
    "members.list.timeoutOption.1Day",
    "members.list.timeoutOption.1Week",
    "members.list.timeoutOption.4Weeks",

    "members.roles.title",
    "members.roles.newRole",
    "members.roles.done",
    "members.roles.loading",
    "members.roles.empty",
    "members.roles.tryAgain",
    "members.roles.deleteTitle",
    "members.roles.deleteTitleFallback",
    "members.roles.delete",
    "members.roles.cancel",
    "members.roles.deleteDetail",
    "members.roles.newNameField",
    "members.roles.creating",
    "members.roles.create",
    "members.roles.nameField",
    "members.roles.save",
    "members.roles.badgeHoisted",
    "members.roles.badgeMentionable",
    "members.roles.badgeManaged",
    "members.roles.moveUp",
    "members.roles.moveDown",
    "members.roles.rename",
    "members.roles.colourMenu",
    "members.roles.removeHoist",
    "members.roles.hoist",
    "members.roles.disableMention",
    "members.roles.allowMention",
    "members.roles.permissionsMenu",
    "members.roles.actions",
    "members.roles.color.default",
    "members.roles.color.red",
    "members.roles.color.orange",
    "members.roles.color.yellow",
    "members.roles.color.green",
    "members.roles.color.teal",
    "members.roles.color.blue",
    "members.roles.color.purple",
    "members.roles.color.pink",

    "members.emoji.title",
    "members.emoji.upload",
    "members.emoji.uploading",
    "members.emoji.done",
    "members.emoji.loading",
    "members.emoji.empty",
    "members.emoji.tryAgain",
    "members.emoji.deleteTitle",
    "members.emoji.deleteTitleFallback",
    "members.emoji.delete",
    "members.emoji.cancel",
    "members.emoji.deleteDetail",
    "members.emoji.nameField",
    "members.emoji.save",
    "members.emoji.badgeAnimated",
    "members.emoji.badgeUnavailable",
    "members.emoji.rename",
    "members.emoji.actions",
    "members.emoji.panelPrompt",
    "members.emoji.unsupportedType",
    "members.emoji.tooLarge",
    "members.emoji.unreadable",

    "members.stickers.title",
    "members.stickers.upload",
    "members.stickers.uploading",
    "members.stickers.done",
    "members.stickers.loading",
    "members.stickers.empty",
    "members.stickers.tryAgain",
    "members.stickers.deleteTitle",
    "members.stickers.deleteTitleFallback",
    "members.stickers.delete",
    "members.stickers.cancel",
    "members.stickers.deleteDetail",
    "members.stickers.edit",
    "members.stickers.actions",
    "members.stickers.nameField",
    "members.stickers.descriptionField",
    "members.stickers.tagsField",
    "members.stickers.save",
    "members.stickers.panelPrompt",
    "members.stickers.nameTooShort",
    "members.stickers.nameTooLong",
    "members.stickers.tagsEmpty",
    "members.stickers.tagsTooLong",
    "members.stickers.unsupportedType",
    "members.stickers.tooLarge",
    "members.stickers.unreadable",

    "members.automod.title",
    "members.automod.newRule",
    "members.automod.done",
    "members.automod.loading",
    "members.automod.empty",
    "members.automod.tryAgain",
    "members.automod.deleteTitle",
    "members.automod.deleteTitleFallback",
    "members.automod.delete",
    "members.automod.cancel",
    "members.automod.deleteDetail",
    "members.automod.nameField",
    "members.automod.save",
    "members.automod.enabled",
    "members.automod.disableHelp",
    "members.automod.enableHelp",
    "members.automod.rename",
    "members.automod.actions",
    "members.automod.formTitle",
    "members.automod.eventField",
    "members.automod.eventMessageSend",
    "members.automod.eventMemberUpdate",
    "members.automod.triggerField",
    "members.automod.actionsSection",
    "members.automod.blockMessage",
    "members.automod.sendAlert",
    "members.automod.alertChannel",
    "members.automod.timeoutToggle",
    "members.automod.timeoutMinutes.one",
    "members.automod.timeoutMinutes.other",
    "members.automod.exemptRoles",
    "members.automod.exemptChannels",
    "members.automod.creating",
    "members.automod.create",
    "members.automod.keywords",
    "members.automod.keywordPlaceholder",
    "members.automod.regexPatterns",
    "members.automod.patternPlaceholder",
    "members.automod.presets",
    "members.automod.mentionLimit",
    "members.automod.removeToken",
    "members.automod.addToken",
    "members.automod.noneSelected",
    "members.automod.oneSelected",
    "members.automod.selectedCount",

    "members.audit.title",
    "members.audit.done",
    "members.audit.loading",
    "members.audit.empty",
    "members.audit.loadingMore",
    "members.audit.loadMore",
    "members.audit.reason",
    "members.audit.unknownUser",
    "members.audit.actorTarget",
    "members.audit.missingValue",
    "members.audit.changeArrow",
    "members.audit.change.name",
    "members.audit.change.color",
    "members.audit.change.permissions",
    "members.audit.change.hoist",
    "members.audit.change.mentionable",
    "members.audit.change.topic",
    "members.audit.change.nsfw",
    "members.audit.change.bitrate",
    "members.audit.change.userLimit",
    "members.audit.change.slowmode",
    "members.audit.change.roleAdded",
    "members.audit.change.roleRemoved",
    "members.audit.action.unknown",
    "members.audit.action.serverUpdated",
    "members.audit.action.channelCreated",
    "members.audit.action.channelUpdated",
    "members.audit.action.channelDeleted",
    "members.audit.action.channelOverwriteCreated",
    "members.audit.action.channelOverwriteUpdated",
    "members.audit.action.channelOverwriteDeleted",
    "members.audit.action.memberKicked",
    "members.audit.action.membersPruned",
    "members.audit.action.memberBanned",
    "members.audit.action.memberUnbanned",
    "members.audit.action.memberUpdated",
    "members.audit.action.memberRoleUpdated",
    "members.audit.action.memberMoved",
    "members.audit.action.memberDisconnected",
    "members.audit.action.botAdded",
    "members.audit.action.roleCreated",
    "members.audit.action.roleUpdated",
    "members.audit.action.roleDeleted",
    "members.audit.action.inviteCreated",
    "members.audit.action.inviteDeleted",
    "members.audit.action.webhookCreated",
    "members.audit.action.webhookUpdated",
    "members.audit.action.webhookDeleted",
    "members.audit.action.emojiCreated",
    "members.audit.action.emojiUpdated",
    "members.audit.action.emojiDeleted",
    "members.audit.action.messageDeleted",
    "members.audit.action.messagesBulkDeleted",
    "members.audit.action.messagePinned",
    "members.audit.action.messageUnpinned",
    "members.audit.action.memberTimedOut",
    "members.audit.action.memberTimeoutRemoved",
    "members.audit.action.memberVoiceMoved",
    "members.audit.action.memberVoiceDisconnected",
    "members.audit.action.integrationCreated",
    "members.audit.action.integrationUpdated",
    "members.audit.action.integrationDeleted",
    "members.audit.action.stageInstanceCreated",
    "members.audit.action.stageInstanceUpdated",
    "members.audit.action.stageInstanceDeleted",
    "members.audit.action.stickerCreated",
    "members.audit.action.stickerUpdated",
    "members.audit.action.stickerDeleted",
    "members.audit.action.eventCreated",
    "members.audit.action.eventUpdated",
    "members.audit.action.eventDeleted",
    "members.audit.action.threadCreated",
    "members.audit.action.threadUpdated",
    "members.audit.action.threadDeleted",
    "members.audit.action.membersMoved",
    "members.audit.action.membersDisconnected",
    "members.audit.action.scheduledEventCreated",
    "members.audit.action.scheduledEventUpdated",
    "members.audit.action.scheduledEventDeleted",

    "members.events.title",
    "members.events.newEvent",
    "members.events.done",
    "members.events.loading",
    "members.events.empty",
    "members.events.tryAgain",
    "members.events.deleteTitle",
    "members.events.deleteTitleFallback",
    "members.events.delete",
    "members.events.cancel",
    "members.events.deleteDetail",
    "members.events.edit",
    "members.events.actions",
    "members.events.nameField",
    "members.events.descriptionField",
    "members.events.startsField",
    "members.events.endsToggle",
    "members.events.endsAtField",
    "members.events.placeField",
    "members.events.placeVoice",
    "members.events.placeStage",
    "members.events.placeExternal",
    "members.events.placeUnknown",
    "members.events.locationField",
    "members.events.channelField",
    "members.events.saving",
    "members.events.save",
    "members.events.timeUnknown",
    "members.events.noLocation",
    "members.events.noChannel",
    "members.events.summary",
    "members.events.interested.one",
    "members.events.interested.other",
    "members.events.status.scheduled",
    "members.events.status.active",
    "members.events.status.completed",
    "members.events.status.cancelled",
    "members.events.status.unknown",

    "members.welcome.title",
    "members.welcome.done",
    "members.welcome.loading",
    "members.welcome.enabledToggle",
    "members.welcome.descriptionField",
    "members.welcome.channelsSection",
    "members.welcome.addChannel",
    "members.welcome.channelField",
    "members.welcome.chooseChannel",
    "members.welcome.remove",
    "members.welcome.removeHelp",
    "members.welcome.channelDescriptionField",
    "members.welcome.emojiField",
    "members.welcome.tryAgain",
    "members.welcome.saving",
    "members.welcome.save",
    "members.welcome.counter",

    "members.soundboard.title",
    "members.soundboard.upload",
    "members.soundboard.uploading",
    "members.soundboard.done",
    "members.soundboard.loading",
    "members.soundboard.empty",
    "members.soundboard.tryAgain",
    "members.soundboard.deleteTitle",
    "members.soundboard.deleteTitleFallback",
    "members.soundboard.delete",
    "members.soundboard.cancel",
    "members.soundboard.deleteDetail",
    "members.soundboard.volumeSummary",
    "members.soundboard.edit",
    "members.soundboard.actions",
    "members.soundboard.nameField",
    "members.soundboard.volumeField",
    "members.soundboard.volumeValue",
    "members.soundboard.emojiField",
    "members.soundboard.save",
    "members.soundboard.panelPrompt",
    "members.soundboard.unsupportedType",
    "members.soundboard.tooLarge",
    "members.soundboard.unreadable",

    "members.bans.title",
    "members.bans.done",
    "members.bans.loading",
    "members.bans.empty",
    "members.bans.loadingMore",
    "members.bans.loadMore",
    "members.bans.unbanTitle",
    "members.bans.unbanTitleFallback",
    "members.bans.unban",
    "members.bans.unbanning",
    "members.bans.cancel",
    "members.bans.unbanDetail",
    "members.bans.unbanFailed",

    "members.discovery.title",
    "members.discovery.done",
    "members.discovery.loading",
    "members.discovery.empty",
    "members.discovery.tryAgain",
    "members.discovery.thisServer",
    "members.discovery.listed",
    "members.discovery.notListed",
    "members.discovery.eligible",
    "members.discovery.notEligible",
    "members.discovery.badgePrimary",
    "members.discovery.pickCategory",
    "members.discovery.loadingServers",
    "members.discovery.noServers",
    "members.discovery.loadingMore",
    "members.discovery.loadMore",
    "members.discovery.badgeVerified",
    "members.discovery.badgePartnered",

    "members.templates.title",
    "members.templates.done",
    "members.templates.loading",
    "members.templates.empty",
    "members.templates.tryAgain",
    "members.templates.createSection",
    "members.templates.codeField",
    "members.templates.nameField",
    "members.templates.creating",
    "members.templates.create",
    "members.templates.use",
    "members.templates.useHelp",

    "members.notifications.title",
    "members.notifications.done",
    "members.notifications.loading",
    "members.notifications.unknown",
    "members.notifications.tryAgain",
    "members.notifications.levelSection",
    "members.notifications.level.all",
    "members.notifications.level.mentions",
    "members.notifications.level.nothing",
    "members.notifications.unknownLevel",
    "members.notifications.mute",
    "members.notifications.muteDuration",
    "members.notifications.suppressEveryone",
    "members.notifications.suppressRoles",
    "members.notifications.mobilePush",
    "members.notifications.noOverrides",
    "members.notifications.overrideCount",
    "members.notifications.mutedUntilTurnedBackOn",
    "members.notifications.mutedFor",
    "members.notifications.mutedUntil",
    "members.notifications.seconds",

    "members.screening.prompt.title",
    "members.screening.prompt.loading",
    "members.screening.prompt.choose",
    "members.screening.prompt.missing",
    "members.screening.prompt.submit",
    "members.screening.submit.noVersion",
    "members.screening.submit.noAnswers",
    "members.screening.submit.tooManyAnswers",
    "members.screening.submit.labelRequired",
    "members.screening.submit.labelTooLong",
    "members.screening.submit.duplicateLabel",
    "members.screening.submit.answerTooLong",
    "members.screening.submit.controlCharacter",
]

/// Every key the model-level strings use: the AutoMod draft and rule projections, the
/// welcome-screen and soundboard validation messages, and the template usage line.
private let modelKeys = [
    "members.templates.usage.one",
    "members.templates.usage.other",

    "members.automod.validation.nameRequired",
    "members.automod.validation.nameTooLong",
    "members.automod.validation.eventRequired",
    "members.automod.validation.triggerRequired",
    "members.automod.validation.keywordRequired",
    "members.automod.validation.presetRequired",
    "members.automod.validation.keywordTooLong",
    "members.automod.validation.regexTooLong",
    "members.automod.validation.allowListTooLong",
    "members.automod.validation.mentionLimitRange",
    "members.automod.validation.actionRequired",
    "members.automod.validation.timeoutRange",

    "members.automod.action.blockMessage",
    "members.automod.action.sendAlert",
    "members.automod.action.timeout",
    "members.automod.action.unknown",

    "members.automod.summary.keywords.one",
    "members.automod.summary.keywords.other",
    "members.automod.summary.mentionLimit",
    "members.automod.summary.exemptRoles.one",
    "members.automod.summary.exemptRoles.other",
    "members.automod.summary.exemptChannels.one",
    "members.automod.summary.exemptChannels.other",

    "members.automod.trigger.keyword",
    "members.automod.trigger.spam",
    "members.automod.trigger.keywordPreset",
    "members.automod.trigger.mentionSpam",
    "members.automod.trigger.memberProfile",
    "members.automod.trigger.unknown",

    "members.automod.preset.profanity",
    "members.automod.preset.sexualContent",
    "members.automod.preset.slurs",
    "members.automod.eventUnknown",

    "members.welcome.validation.missingChannel",
    "members.welcome.validation.tooManyChannels",
    "members.welcome.validation.duplicateChannel",
    "members.welcome.validation.descriptionTooLong",
    "members.welcome.validation.channelDescriptionTooLong",
    "members.welcome.validation.controlCharacter",

    "members.soundboard.validation.nameTooShort",
    "members.soundboard.validation.nameTooLong",
    "members.soundboard.validation.controlCharacter",
]

/// Every permission flag's title and explanation, shared by the channel overwrite editor
/// and the roles sheet.
private let permissionKeys = [
    "permissions.viewChannel.name",
    "permissions.viewChannel.explanation",
    "permissions.sendMessages.name",
    "permissions.sendMessages.explanation",
    "permissions.readMessageHistory.name",
    "permissions.readMessageHistory.explanation",
    "permissions.attachFiles.name",
    "permissions.attachFiles.explanation",
    "permissions.addReactions.name",
    "permissions.addReactions.explanation",
    "permissions.embedLinks.name",
    "permissions.embedLinks.explanation",
    "permissions.manageMessages.name",
    "permissions.manageMessages.explanation",
    "permissions.manageChannels.name",
    "permissions.manageChannels.explanation",
    "permissions.manageRoles.name",
    "permissions.manageRoles.explanation",
    "permissions.createInvite.name",
    "permissions.createInvite.explanation",
    "permissions.connect.name",
    "permissions.connect.explanation",
    "permissions.speak.name",
    "permissions.speak.explanation",
    "permissions.muteMembers.name",
    "permissions.muteMembers.explanation",
    "permissions.deafenMembers.name",
    "permissions.deafenMembers.explanation",
    "permissions.moveMembers.name",
    "permissions.moveMembers.explanation",
    "permissions.kickMembers.name",
    "permissions.kickMembers.explanation",
    "permissions.banMembers.name",
    "permissions.banMembers.explanation",
    "permissions.manageNicknames.name",
    "permissions.manageNicknames.explanation",
    "permissions.moderateMembers.name",
    "permissions.moderateMembers.explanation",
    "permissions.administrator.name",
    "permissions.administrator.explanation",
]

/// Every key the user profile popover uses.
private let profileKeys = [
    "profile.showFor",
    "profile.showForWithStatus",
    "profile.showHelp",
    "profile.botBadge",
    "profile.loading",
    "profile.rolesSection",
    "profile.mutualsSection",
    "profile.mutualServersSection",
    "profile.mutualFriendFallback",
    "profile.mutualFriends.one",
    "profile.mutualFriends.other",
    "profile.serverFallback",
    "profile.connectionsSection",
    "profile.copyUserID",
    "profile.unavailable",
]

/// Every key the friends list uses, including its filter titles and empty states.
private let friendsKeys = [
    "friends.title",
    "friends.userIDField",
    "friends.add",
    "friends.filterLabel",
    "friends.filter.friends",
    "friends.filter.incoming",
    "friends.filter.outgoing",
    "friends.filter.blocked",
    "friends.filter.other",
    "friends.loading",
    "friends.empty.detail",
    "friends.empty.friends",
    "friends.empty.incoming",
    "friends.empty.outgoing",
    "friends.empty.blocked",
    "friends.empty.other",
    "friends.userFallback",
    "friends.message",
    "friends.accept",
    "friends.remove",
    "friends.unblock",
    "friends.reject",
    "friends.cancelRequest",
    "friends.block",
    "friends.copyID",
    "friends.confirm",
    "friends.confirmDetail",
    "friends.waiting",
]

/// Every key the quick switcher uses.
private let switcherKeys = [
    "switcher.placeholder",
    "switcher.sectionRecent",
    "switcher.sectionResults",
    "switcher.preparing",
    "switcher.empty",
    "switcher.noMatches",
    "switcher.partial",
    "switcher.hint.navigate",
    "switcher.hint.open",
    "switcher.hint.close",
    "switcher.unavailable",
]

/// Every key the sign-in surface uses.
private let loginKeys = [
    "login.subtitle",
    "login.preparingQR",
    "login.instructions",
    "login.retry",
    "login.copyFailureDetails",
    "login.failureDetailsCopied",
    "login.failure.qrExpired",
    "login.failure.qrVerification",
    "login.failure.keychain",
    "login.failure.generic",
    "login.keychainNote",
]

/// Every hint the search filter suggestions show. The filter keys themselves are Discord
/// syntax and stay out of the catalog.
private let searchKeys = [
    "search.suggestion.from",
    "search.suggestion.in",
    "search.suggestion.mention",
    "search.suggestion.has",
    "search.suggestion.link",
    "search.suggestion.embed",
    "search.suggestion.filename",
    "search.suggestion.ext",
    "search.suggestion.pinned",
    "search.suggestion.nsfw",
    "search.suggestion.slop",
    "search.suggestion.date",
    "search.suggestion.sort",
    "search.error.notImplemented",
    "members.settings.title",
    "members.settings.done",
    "members.settings.loading",
    "members.settings.save",
    "members.settings.identitySection",
    "members.settings.nameField",
    "members.settings.nameLengthError",
    "members.settings.descriptionField",
    "members.settings.descriptionLengthError",
    "members.settings.icon",
    "members.settings.banner",
    "members.settings.splash",
    "members.settings.chooseImage",
    "members.settings.clearImage",
    "members.settings.moderationSection",
    "members.settings.verificationLevel",
    "members.settings.verification.none",
    "members.settings.verification.low",
    "members.settings.verification.medium",
    "members.settings.verification.high",
    "members.settings.verification.highest",
    "members.settings.explicitFilter",
    "members.settings.filter.disabled",
    "members.settings.filter.noRoles",
    "members.settings.filter.all",
    "members.settings.mfaLevel",
    "members.settings.mfa.none",
    "members.settings.mfa.elevated",
    "members.settings.channelsSection",
    "members.settings.defaultNotifications",
    "members.settings.notifications.all",
    "members.settings.notifications.mentions",
    "members.settings.systemChannel",
    "members.settings.noChannel",
    "members.settings.unknownChannel",
    "members.settings.suppressJoins",
    "members.settings.suppressBoosts",
    "members.settings.afkChannel",
    "members.settings.afkTimeout",
    "members.settings.timeout.oneMinute",
    "members.settings.timeout.fiveMinutes",
    "members.settings.timeout.fifteenMinutes",
    "members.settings.timeout.thirtyMinutes",
    "members.settings.timeout.oneHour",
    "members.settings.timeout.seconds",
    "members.settings.advancedSection",
    "members.settings.localeField",
    "members.settings.localeHint",
    "members.settings.communityNote",
    "members.settings.vanitySection",
    "members.settings.vanityField",
    "members.settings.vanityHint",
    "members.settings.vanityClaim",
    "members.settings.vanityCopy",
    "members.settings.vanityUses",
    "members.settings.vanityCodeEmpty",
    "members.settings.vanityCodeLength",
    "members.settings.vanityCodeHyphen",
    "members.settings.vanityCodeCharacters",
    "members.requests.title",
    "members.requests.done",
    "members.requests.loading",
    "members.requests.empty",
    "members.requests.tryAgain",
    "members.requests.statusField",
    "members.requests.status.submitted",
    "members.requests.status.approved",
    "members.requests.status.rejected",
    "members.requests.approve",
    "members.requests.reject",
    "members.requests.withdraw",
    "members.requests.showAnswers",
    "members.requests.hideAnswers",
    "members.requests.noAnswer",
    "members.requests.actionedAt",
    "members.requests.unknownApplicant",
    "members.requests.note",
]

/// Presence labels, shown wherever a member's status appears.
private let presenceKeys = [
    "presence.online",
    "presence.idle",
    "presence.dnd",
    "presence.offline",
]

/// The shared service-error mapping.
private let errorKeys = [
    "error.authInvalid",
    "error.captchaRequired",
    "error.forbidden",
    "error.rateLimited",
    "error.cancelled",
    "error.network",
    "error.generic",
    "error.notMessageable",
    "error.openingDmsTooFast",
]


/// The remaining sheets and panels: permissions, invites, channel kinds, threads,
/// forwarding, polls, pins, forum lists, the stage and the voice panel.
private let sheetKeys = [
    "common.loadMore",
    "settings.about.clientIdentity",

    "sidebar.permissions.title",
    "sidebar.permissions.inherit",
    "sidebar.permissions.allow",
    "sidebar.permissions.deny",
    "sidebar.groupDm.title",
    "sidebar.groupDm.noFriends",
    "sidebar.join.title",
    "sidebar.join.hint",
    "sidebar.join.resolving",
    "sidebar.join.invitedBy",
    "sidebar.join.expires",
    "sidebar.channelKind.text",
    "sidebar.channelKind.announcement",
    "sidebar.channelKind.forum",
    "sidebar.channelKind.voice",
    "sidebar.channelKind.stage",
    "sidebar.channelKind.category",
    "sidebar.channelKind.none",

    "chat.notifications.title",
    "chat.notifications.messageSection",
    "chat.inbox.title",
    "chat.inbox.empty",
    "chat.thread.new",
    "chat.thread.newHint",
    "chat.thread.checkList",
    "chat.thread.messageGone",
    "chat.thread.created",
    "chat.thread.refreshList",
    "chat.newMessages",
    "chat.threads.title",
    "chat.threads.requestAccepted",
    "chat.threads.loadFailed",
    "chat.threads.loading",
    "chat.threads.privateHint",
    "chat.forward.title",
    "chat.forward.loading",
    "chat.forward.openServer",
    "chat.poll.create",
    "chat.media.inlineUnavailable",
    "chat.emoji.tabEmoji",
    "chat.emoji.tabStickers",
    "chat.emoji.loading",
    "chat.pins.title",
    "chat.pins.loadFailed",
    "chat.pins.emptyTitle",
    "chat.pins.emptyBody",

    "search.sort.default",

    "forum.tags.heading",
    "forum.tags.hint",
    "forum.list.title",
    "forum.list.active",
    "forum.list.archived",
    "forum.empty.noMatchTitle",
    "forum.empty.noMatchBody",
    "forum.empty.noMatchLoadedBody",
    "forum.pagination.stalled",
    "forum.empty.noPostsTitle",
    "forum.empty.noPostsBody",
    "forum.post.created",
    "forum.post.replyCount",
    "forum.post.pinned",

    "voice.stage.title",
    "voice.stage.endHint",
    "voice.stage.requested",
    "voice.stage.speakers",
    "voice.soundboard.title",
    "voice.panel.empty",
    "voice.panel.camera",
    "voice.panel.screen",

    "common.cancel",
    "common.done",
    "common.retry",
    "common.tryAgain",
    "common.reload",
    "common.refresh",
    "common.clear",
    "common.open",
    "common.dismiss",
    "common.delete",
    "common.back",
    "common.search",
    "common.create",
    "common.send",

    "chat.notifications.loading",
    "chat.newMessagesLabel",
    "chat.emoji.convertLinks",
    "chat.emoji.convertLinksHint",
    "chat.emoji.stickerLabel",
    "chat.emoji.emojiLabel",
    "chat.forward.search",
    "chat.forward.emptyTitle",
    "chat.inbox.markAllRead",
    "chat.inbox.unread",
    "chat.media.revealSpoiler",
    "chat.media.playbackFailed",
    "chat.media.openInBrowser",
    "chat.media.copyImage",
    "chat.media.copyFailed",
    "downloads.saveAttachment",
    "downloads.saveAs",
    "chat.pins.loading",
    "chat.pins.jump",
    "chat.pins.unpin",
    "chat.poll.question",
    "chat.poll.answer",
    "chat.poll.removeAnswer",
    "chat.poll.addAnswer",
    "chat.thread.open",
    "chat.thread.create",
    "chat.thread.creating",
    "chat.threads.new",
    "chat.threads.emptyTitle",
    "chat.threads.emptyActive",
    "chat.threads.emptyArchive",
    "chat.threads.updating",
    "chat.threads.rename",
    "chat.threads.archiveUnavailable",
    "chat.threads.lock",
    "chat.threads.unlock",
    "chat.threads.leave",
    "chat.threads.leaveConfirm",
    "chat.threads.join",
    "chat.threads.actions",
    "chat.threads.nameField",
    "chat.threads.newNameField",
    "chat.threads.saveName",

    "forum.newPost",
    "forum.loading",
    "forum.tags.open",
    "forum.filterByTag",
    "forum.openPost",
    "forum.postTitle",
    "forum.firstMessage",
    "forum.attach",
    "forum.removeAttachment",
    "forum.creating",
    "forum.createPost",

    "root.notifications",
    "root.memberList",
    "root.showMemberList",
    "root.searchHint",

    "search.sort",
    "search.removeFilter",
    "search.close",
    "search.closeLabel",

    "sidebar.channel.nameField",
    "sidebar.channel.topicField",
    "sidebar.permissions.open",
    "sidebar.permissions.openHint",
    "sidebar.permissions.loading",
    "sidebar.permissions.addOverwrite",
    "sidebar.permissions.addOverwriteHint",
    "sidebar.join.lookUp",
    "sidebar.groupDm.searchFriends",
    "sidebar.groupDm.noFriendsTitle",

    "voice.soundboard.play",
    "voice.stage.end",
    "voice.stage.withdraw",
    "voice.stage.withdrawHint",
    "voice.stage.request",
    "voice.stage.requestHint",
    "voice.stage.invite",
    "voice.stage.clearRequest",
    "voice.stage.moveToAudience",
    "voice.stage.moveToAudienceHint",
    "voice.stage.editTopic",
    "voice.stage.topicField",
    "voice.stage.whoMayJoin",
    "voice.panel.disconnect",
    "voice.panel.cameraPreview",
    "voice.panel.chooseCamera",
    "voice.panel.screenPreview",
    "voice.panel.chooseScreen",
    "voice.screen.broadcast.closing",
    "voice.screen.picker.displays",
    "voice.screen.picker.includeAudio",
    "voice.screen.picker.includeWindowAudio",
    "voice.screen.picker.windows",
    "voice.screen.picker.empty",
    "voice.screen.picker.permission",
    "voice.screen.picker.denied",
    "voice.panel.volumeHint",
    "voice.panel.audioSettings",
    "voice.panel.muteForMe",
    "voice.panel.volumeFor",
    "voice.panel.speaking",
]

/// Every key the app ships, so a key used without a catalog entry fails here.
private let localizedKeys = settingsKeys + chatKeys + sidebarKeys + membersKeys
    + modelKeys + permissionKeys + profileKeys + friendsKeys + switcherKeys + loginKeys + searchKeys
    + presenceKeys + errorKeys + sheetKeys

struct LocalizationTests {
    /// The catalog has to reach the resource bundle, not just the source tree.
    @Test func catalogIsBundledAndParses() throws {
        let root = try #require(LocalizedString.sourceCatalog.resourceURL)
        let url = root.appendingPathComponent("Localizable.strings")
        let data = try Data(contentsOf: url)
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let entries = try #require(parsed as? [String: String])
        #expect(!entries.isEmpty)
        for key in localizedKeys {
            #expect(entries[key] != nil, "no catalog entry for \(key)")
        }
    }

    /// A missing entry resolves to the key itself, so non-emptiness alone is not enough.
    @Test func everyKeyResolvesThroughTheBundle() {
        for key in localizedKeys {
            let value = LocalizedString.string(key)
            #expect(!value.isEmpty, "empty value for \(key)")
            #expect(value != key, "unresolved key \(key)")
        }
    }

    @Test func formattedValuesKeepTheirArguments() {
        let counter = LocalizedString.string("settings.account.customStatusCounter", 3, 128)
        #expect(!counter.isEmpty)
        #expect(counter.contains("3") && counter.contains("128"))

        let version = LocalizedString.string("settings.about.version", "1.2.3")
        #expect(!version.isEmpty)
        #expect(version.contains("1.2.3"))
    }

    /// The chat and sidebar formats place their arguments rather than concatenating fragments.
    @Test func chatAndSidebarFormatsKeepTheirArguments() {
        let history = LocalizedString.string("chat.timeline.historyLimit", 500)
        #expect(history.contains("500"))

        let reactions = LocalizedString.string("chat.announcement.reactions.other", 3, "👍 2")
        #expect(reactions.contains("3") && reactions.contains("👍 2"))

        let command = LocalizedString.string("chat.composer.commandLabel", "ping", "Check latency")
        #expect(command.contains("ping") && command.contains("Check latency"))

        let reaction = LocalizedString.string("chat.reaction.labelMine", "👍", 4)
        #expect(reaction.contains("👍") && reaction.contains("4"))

        let typing = LocalizedString.string("chat.typing.two", "Ada", "Grace")
        #expect(typing.contains("Ada") && typing.contains("Grace"))

        let online = LocalizedString.string("sidebar.title.onlineCount", 12)
        #expect(online.contains("12"))

        let deleteTitle = LocalizedString.string("sidebar.channel.deleteTitle", "general")
        #expect(deleteTitle.contains("general"))
    }

    /// The modal formats place their label and their bound rather than concatenating fragments.
    @Test func modalFormatsKeepTheirArguments() {
        let required = LocalizedString.string("chat.modal.required", "Reason")
        #expect(required.contains("Reason"))

        let tooLong = LocalizedString.string("chat.modal.tooLong", "Reason", 500)
        #expect(tooLong.contains("Reason") && tooLong.contains("500"))

        let tooShort = LocalizedString.string("chat.modal.tooShort", "Reason", 3)
        #expect(tooShort.contains("Reason") && tooShort.contains("3"))
    }

    /// The member-management formats place their arguments rather than concatenating fragments.
    @Test func memberFormatsKeepTheirArguments() {
        let header = LocalizedString.string("members.list.sectionHeader", "ONLINE", 12)
        #expect(header.contains("ONLINE") && header.contains("12"))

        let kick = LocalizedString.string("members.list.kickTitle", "Ada")
        #expect(kick.contains("Ada"))

        let added = LocalizedString.string("members.list.roleAdded", "Moderator")
        #expect(added.contains("Moderator"))

        let timeout = LocalizedString.string("members.list.timeoutApplied", "5 minutes")
        #expect(timeout.contains("5 minutes"))

        let emoji = LocalizedString.string("members.emoji.deleteTitle", "wave")
        #expect(emoji.contains("wave"))

        let minutes = LocalizedString.string("members.automod.timeoutMinutes.other", 10)
        #expect(minutes.contains("10"))

        let selected = LocalizedString.string("members.automod.selectedCount", 3)
        #expect(selected.contains("3"))

        let action = LocalizedString.string("members.audit.action.unknown", 9_999)
        #expect(action.contains("9999"))

        let actor = LocalizedString.string("members.audit.actorTarget", "Ada", "Grace")
        #expect(actor.contains("Ada") && actor.contains("Grace"))

        let summary = LocalizedString.string("members.events.summary", "Today", "#general")
        #expect(summary.contains("Today") && summary.contains("#general"))

        let interested = LocalizedString.string("members.events.interested.other", 7)
        #expect(interested.contains("7"))

        let counter = LocalizedString.string("members.welcome.counter", 12, 140)
        #expect(counter.contains("12") && counter.contains("140"))

        let volume = LocalizedString.string("members.soundboard.volumeSummary", 50)
        #expect(volume.contains("50"))

        let unban = LocalizedString.string("members.bans.unbanTitle", "Ada")
        #expect(unban.contains("Ada"))
    }

    /// The model-level formats place their arguments rather than concatenating fragments.
    @Test func modelFormatsKeepTheirArguments() {
        let nameTooLong = LocalizedString.string("members.automod.validation.nameTooLong", 100)
        #expect(nameTooLong.contains("100"))

        let mentionRange = LocalizedString.string("members.automod.validation.mentionLimitRange", 1, 100)
        #expect(mentionRange.contains("1") && mentionRange.contains("100"))

        let timeout = LocalizedString.string("members.automod.validation.timeoutRange", 60)
        #expect(timeout.contains("60"))

        let channels = LocalizedString.string("members.welcome.validation.tooManyChannels", 5)
        #expect(channels.contains("5"))

        let description = LocalizedString.string("members.welcome.validation.descriptionTooLong", 140)
        #expect(description.contains("140"))

        let soundName = LocalizedString.string("members.soundboard.validation.nameTooLong", 32)
        #expect(soundName.contains("32"))

        let uses = LocalizedString.string("members.templates.usage.other", "12")
        #expect(uses.contains("12"))

        let keywords = LocalizedString.string("members.automod.summary.keywords.other", 7)
        #expect(keywords.contains("7"))

        let mutuals = LocalizedString.string("profile.mutualFriends.other", 3)
        #expect(mutuals.contains("3"))

        let profileLabel = LocalizedString.string("profile.showForWithStatus", "Ada", "Online")
        #expect(profileLabel.contains("Ada") && profileLabel.contains("Online"))

        let confirm = LocalizedString.string("friends.confirmDetail", "Block", "42")
        #expect(confirm.contains("Block") && confirm.contains("42"))
    }

    /// The model-level strings are computed properties, so they read the catalog on every
    /// access instead of freezing the launch locale into a `static let`.
    @Test func modelStringsResolveThroughTheCatalog() {
        let draft = AutoModRuleDraft(name: "", keywords: ["bad"])
        let failure = draft.validationFailure
        #expect(failure != nil)
        #expect(failure?.isEmpty == false)
        #expect(failure?.contains("members.automod.") == false)

        let welcomeFailures: [WelcomeScreen.ValidationFailure] = [
            .missingChannel, .tooManyChannels, .duplicateChannel(1), .descriptionTooLong,
            .channelDescriptionTooLong(1), .controlCharacter,
        ]
        for failure in welcomeFailures {
            #expect(!failure.message.isEmpty)
            #expect(!failure.message.contains("members.welcome."))
        }

        let soundboardFailures: [SoundboardSound.ValidationFailure] = [
            .nameTooShort, .nameTooLong, .controlCharacter,
        ]
        for failure in soundboardFailures {
            #expect(!failure.message.isEmpty)
            #expect(!failure.message.contains("members.soundboard."))
        }

        for flag in PermissionFlag.all {
            #expect(!flag.name.isEmpty, "no title for bit \(flag.bit)")
            #expect(!flag.explanation.isEmpty, "no explanation for bit \(flag.bit)")
            #expect(!flag.name.contains("permissions."), "unresolved title for bit \(flag.bit)")
        }

        let triggers: [AutoModRule.TriggerType] = [
            .keyword, .spam, .keywordPreset, .mentionSpam, .memberProfile, .unknown,
        ]
        for trigger in triggers {
            #expect(!trigger.title.isEmpty)
            #expect(!trigger.title.contains("members.automod."))
        }

        let events: [AutoModRule.EventType] = [.messageSend, .memberUpdate, .unknown]
        for event in events {
            #expect(!event.title.isEmpty)
            #expect(!event.title.contains("members.automod."))
        }

        for preset in AutoModPreset.allCases {
            #expect(!preset.title.isEmpty)
            #expect(!preset.title.contains("members.automod."))
        }

        let places: [ScheduledEvent.EntityType] = [.stage, .voice, .external, .unknown]
        for place in places {
            #expect(!place.title.isEmpty)
            #expect(!place.title.contains("members.events."))
        }

        let statuses: [ScheduledEvent.Status] = [.scheduled, .active, .completed, .cancelled, .unknown]
        for status in statuses {
            #expect(!status.title.isEmpty)
            #expect(!status.title.contains("members.events."))
        }

        for presence in [PresenceStatus.online, .idle, .dnd, .offline] {
            #expect(!presence.label.isEmpty)
            #expect(!presence.label.contains("presence."))
        }

        let searchFailure = MessageSearchError.notImplemented.errorDescription
        #expect(searchFailure?.isEmpty == false)
        #expect(searchFailure?.contains("search.error.") == false)

        let rule = AutoModRule(id: 1, name: "Rule", enabled: true, eventType: .messageSend,
                               triggerType: .keyword, keywordCount: 3,
                               actionTitles: ["members.automod.action.blockMessage"],
                               exemptRoleCount: 2)
        #expect(rule.actionTitles == [LocalizedString.string("members.automod.action.blockMessage")])
        #expect(rule.summary.contains("3") && rule.summary.contains("2"))
        #expect(!rule.summary.contains("members.automod."))

        #expect(!GuildTemplate(code: "abc", name: "Template", usageCount: 1).usageText.isEmpty)
        #expect(GuildTemplate(code: "abc", name: "Template", usageCount: 12).usageText.contains("12"))
    }

    /// The AutoMod action titles used to be baked into the rule when it was built, which froze
    /// the launch locale. The rule keeps the catalog keys and resolves them on every read, so
    /// the same rule reads differently under each catalog.
    @Test func autoModActionTitlesFollowTheCatalogAtReadTime() {
        let keys = ["members.automod.action.blockMessage", "members.automod.action.timeout"]
        let rule = AutoModRule(id: 1, name: "Rule", enabled: true, eventType: .messageSend,
                               triggerType: .keyword, actionTitles: keys)
        #expect(rule.actionTitles == keys.map(LocalizedString.string))
        #expect(!rule.summary.contains("members.automod."))

        let polish = LocalizedString.catalog(for: ["pl-PL"])
        let english = LocalizedString.catalog(for: ["en-US"])
        for key in keys {
            let translated = polish.localizedString(forKey: key, value: nil, table: nil)
            let source = english.localizedString(forKey: key, value: nil, table: nil)
            #expect(translated != source, "\(key) resolves the same under both catalogs")
        }
    }

    /// The search field offers every filter the parser understands, each with a hint.
    @Test func searchSuggestionsOfferEveryFilter() {
        let offered = SearchQuery.suggestions(for: "", users: [], channels: ["general"])
        let titles = Set(offered.map(\.title))
        for key in ["from:", "in:", "mention:", "has:", "link:", "embed:", "filename:",
                    "ext:", "pinned:", "nsfw:", "slop:", "before:", "after:", "sort:"] {
            #expect(titles.contains(key), "no suggestion for \(key)")
        }
        for suggestion in offered {
            #expect(!suggestion.detail.isEmpty, "no hint for \(suggestion.title)")
        }
    }

    /// The About pane reads its identity through the same catalog.
    @Test func buildIdentityResolvesThroughTheCatalog() {
        let revision = String(repeating: "a", count: 40)
        let info = BuildInfo(values: ["CFBundleShortVersionString": "0.0.1", "PaneCordGitRevision": revision,
                                      "PaneCordGitDirty": true, "PaneCordBuildConfiguration": "release"])
        #expect(!info.displayString.isEmpty)
        #expect(info.displayString.contains("0.0.1"))
        #expect(!BuildInfo(values: [:]).displayString.isEmpty)
    }

    /// A documented account restriction reads as its own sentence, not the generic one.
    @Test func accountRestrictionsReadAsTheirOwnSentences() {
        let generic = LocalizedString.string("error.generic")
        let unreachable = ServiceErrorMessage.text(CoreError.NotMessageable)
        #expect(unreachable == LocalizedString.string("error.notMessageable"))
        #expect(unreachable != generic)

        let held = ServiceErrorMessage.text(CoreError.OpeningDmsTooFast(retryAfterMs: 120_000))
        #expect(held == LocalizedString.string("error.openingDmsTooFast", Int64(2)))
        #expect(held != generic)
        // A hold shorter than a minute still reads as one, never as zero.
        #expect(ServiceErrorMessage.text(CoreError.OpeningDmsTooFast(retryAfterMs: 1_000))
                == LocalizedString.string("error.openingDmsTooFast", Int64(1)))
    }
}
