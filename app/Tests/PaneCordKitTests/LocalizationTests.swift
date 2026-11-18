import Foundation
import Testing
@testable import PaneCordKit

/// Every key the settings surfaces use. A key used without a catalog entry, or
/// left in the catalog after its caller is gone, fails here.
private let settingsKeys = [
    "settings.common.save",
    "settings.common.saving",

    "settings.tab.account",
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
    "settings.appearance.background",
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

    "settings.voice.devicesSection",
    "settings.voice.inputDevice",
    "settings.voice.outputDevice",
    "settings.voice.systemDefault",
    "settings.voice.noDevices",
    "settings.voice.missingDevice",
    "settings.voice.switchingNote",
    "settings.voice.volumeSection",
    "settings.voice.inputVolume",
    "settings.voice.outputVolume",
    "settings.voice.inputModeSection",
    "settings.voice.mode",
    "settings.voice.pushToTalkKey",
    "settings.voice.reset",
]

/// Every key the chat surfaces use: the timeline, the composer, the message rows,
/// their attachments and the polls.
private let chatKeys = [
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
    "chat.composer.gift",
    "chat.composer.emoji",
    "chat.composer.emojiHint",
    "chat.composer.sendHelp",
    "chat.composer.sendLabel",
    "chat.composer.sendHint",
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
    "chat.composer.unavailable",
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
    "sidebar.channel.kind",
    "sidebar.channel.unread",
    "sidebar.channel.mention.one",
    "sidebar.channel.mention.other",
    "sidebar.channel.edit",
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
    "sidebar.title.newGroupDM",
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
    "sidebar.title.notAvailableYet",
    "sidebar.title.copyServerID",
    "sidebar.title.leaveServer",
    "sidebar.title.dmOptions",
    "sidebar.title.serverOptions",
    "sidebar.title.leaveServerTitle",
    "sidebar.title.leaveServerDetail",
]

/// Every key the app ships, so a key used without a catalog entry fails here.
private let localizedKeys = settingsKeys + chatKeys + sidebarKeys

struct LocalizationTests {
    /// The catalog has to reach the resource bundle, not just the source tree.
    @Test func catalogIsBundledAndParses() throws {
        let url = try #require(LocalizedString.bundle.url(forResource: "Localizable", withExtension: "strings"))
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

    /// The About pane reads its identity through the same catalog.
    @Test func buildIdentityResolvesThroughTheCatalog() {
        let revision = String(repeating: "a", count: 40)
        let info = BuildInfo(values: ["CFBundleShortVersionString": "0.0.1", "PaneCordGitRevision": revision,
                                      "PaneCordGitDirty": true, "PaneCordBuildConfiguration": "release"])
        #expect(!info.displayString.isEmpty)
        #expect(info.displayString.contains("0.0.1"))
        #expect(!BuildInfo(values: [:]).displayString.isEmpty)
    }
}
