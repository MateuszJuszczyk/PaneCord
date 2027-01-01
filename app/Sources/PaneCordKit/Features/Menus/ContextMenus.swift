import AppKit
import SwiftUI

// Right-click menus in the order Discord's own client lists them. Every menu takes the model
// explicitly because message rows are hosted outside the SwiftUI environment. Anything that
// needs a sheet or a confirmation sets `model.menuRequest`, which `MenuPresenter` draws.

private func text(_ key: String) -> String { LocalizedString.string(key) }

private func copyToPasteboard(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
}

private struct CopyIDButton: View {
    let model: AppModel
    let titleKey: String
    let id: Snowflake

    var body: some View {
        if model.developerMode {
            Divider()
            Button(text(titleKey), systemImage: "number") { copyToPasteboard(String(id)) }
        }
    }
}

/// "Mute …" with its durations, or "Unmute …" while a mute is running.
struct MuteMenuItems: View {
    let choice: NotificationChoice
    let muteKey: String
    let unmuteKey: String
    let mute: (ChannelMuteDuration) -> Void
    let unmute: () -> Void

    var body: some View {
        if choice.isMuted() {
            Button(text(unmuteKey), systemImage: "bell") { unmute() }
            if let until = choice.mutedUntil {
                Text(LocalizedString.string("menu.mutedUntil", until.localized(date: .abbreviated, time: .shortened)))
            }
        } else {
            Menu(text(muteKey), systemImage: "bell.slash") {
                ForEach(ChannelMuteDuration.all) { duration in
                    Button(duration.title) { mute(duration) }
                }
            }
        }
    }
}

/// A radio group of notification levels, drawn with menu checkmarks.
private struct LevelItems: View {
    let selected: UInt64
    let levels: [(UInt64, String)]
    let choose: (UInt64) -> Void

    var body: some View {
        ForEach(levels, id: \.0) { level, key in
            Toggle(text(key), isOn: Binding(get: { selected == level }, set: { _ in choose(level) }))
        }
    }
}

private let serverLevels: [(UInt64, String)] = [
    (0, "menu.notify.all"), (1, "menu.notify.mentions"), (2, "menu.notify.nothing"),
]
private let channelLevels: [(UInt64, String)] = [(3, "menu.notify.default")] + serverLevels

// MARK: People

struct UserMenuItems: View {
    let model: AppModel
    let user: User
    /// False where the menu already sits on the conversation with this user.
    var showsMessage = true

    private var isSelf: Bool { user.id == model.currentUser?.id }

    private var guild: Snowflake? {
        if case .guild(let id) = model.scope { id } else { nil }
    }

    var body: some View {
        let member = guild.flatMap { _ in model.member(user.id) }
        Button(text("menu.user.profile"), systemImage: "person.crop.circle") {
            model.menuRequest = .profile(user, member)
        }
        if model.selectedChannelID != nil, model.selectedChannel?.kind.isMessageable ?? true {
            Button(text("menu.user.mention"), systemImage: "at") { model.mention(user.id) }
        }
        if !isSelf {
            if showsMessage {
                Button(text("menu.user.message"), systemImage: "bubble.left") {
                    Task { await model.messageFriend(user.id) }
                }
            }
            if !user.isBot {
                Button(text("menu.user.call"), systemImage: "phone") { Task { await model.call(user: user.id) } }
                if !model.allGuilds.isEmpty {
                    Menu(text("menu.user.invite"), systemImage: "person.badge.plus") {
                        ForEach(model.allGuilds) { target in
                            Button(target.name) { Task { await model.invite(user: user.id, to: target.id) } }
                        }
                    }
                }
            }
            Divider()
            relationshipItems
            Button(text("menu.user.report"), systemImage: "flag") {
                model.menuRequest = .report(.user(user.id), preview: user.displayName)
            }
        }
        if let guild, let member {
            ModerationMenuItems(model: model, member: member, guild: guild)
        }
        CopyIDButton(model: model, titleKey: "menu.user.copyID", id: user.id)
    }

    @ViewBuilder private var relationshipItems: some View {
        let entry = model.friends.first { $0.id == user.id }
        switch entry?.kind {
        case 1:
            Button(LocalizedString.string(entry?.nickname == nil ? "menu.user.addNickname" : "menu.user.editNickname"),
                   systemImage: "pencil") { model.menuRequest = .friendNickname(user) }
            Button(text("menu.user.removeFriend"), systemImage: "person.badge.minus", role: .destructive) {
                model.menuRequest = .removeFriend(user)
            }
        case 2:
            Button(text("menu.user.unblock"), systemImage: "hand.raised.slash") { act(.remove) }
        case 3:
            Button(text("menu.user.acceptRequest"), systemImage: "person.badge.plus") { act(.accept) }
            Button(text("menu.user.ignoreRequest"), systemImage: "xmark") { act(.remove) }
        case 4:
            Button(text("menu.user.cancelRequest"), systemImage: "xmark") { act(.remove) }
        default:
            if !user.isBot {
                Button(text("menu.user.addFriend"), systemImage: "person.badge.plus") { act(.add) }
            }
        }
        if entry?.ignored == true {
            Button(text("menu.user.unignore"), systemImage: "eye") { act(.unignore) }
        } else {
            Button(text("menu.user.ignore"), systemImage: "eye.slash") { act(.ignore) }
        }
        if entry?.kind != 2 {
            Button(text("menu.user.block"), systemImage: "hand.raised", role: .destructive) {
                model.menuRequest = .block(user)
            }
        }
    }

    private func act(_ action: FriendAction) {
        Task { await model.performFriendAction(action, user: user.id) }
    }
}

/// Server actions on one member, limited to what the account may actually do.
private struct ModerationMenuItems: View {
    let model: AppModel
    let member: Member
    let guild: Snowflake

    var body: some View {
        let isSelf = member.id == model.currentUser?.id
        // Discord only lets an account act on a member ranked below its own highest role.
        let outranks = model.canModerate(member, in: guild)
        let nickname = isSelf || (outranks && model.can(.manageNicknames, in: guild))
        let roles = outranks && model.can(.manageRoles, in: guild)
        let timeout = outranks && model.can(.moderateMembers, in: guild)
        let mute = !isSelf && model.can(.muteMembers, in: guild)
        let deafen = !isSelf && model.can(.deafenMembers, in: guild)
        let move = !isSelf && model.can(.moveMembers, in: guild)
        let kick = outranks && model.can(.kickMembers, in: guild)
        let ban = outranks && model.can(.banMembers, in: guild)
        if nickname || roles || timeout || mute || deafen || move || kick || ban {
            Divider()
        }
        if nickname {
            Button(text("members.list.changeNickname"), systemImage: "pencil") {
                model.menuRequest = .nickname(member)
            }
        }
        if timeout {
            Menu(text("members.list.timeoutMenu")) {
                ForEach(MemberTimeoutOption.all) { option in
                    Button(option.title) {
                        Task { await model.timeoutMember(member, until: option.deadline(from: Date())) }
                    }
                }
                Divider()
                Button(text("members.list.removeTimeout")) { Task { await model.timeoutMember(member, until: nil) } }
            }
        }
        if mute || deafen || move {
            Menu(text("members.list.voiceMenu")) {
                if mute {
                    Toggle(text("members.list.serverMute"), isOn: Binding(get: { member.isServerMuted }, set: { value in
                        Task { await model.setMemberVoiceState(member, mute: value, deaf: nil) }
                    }))
                }
                if deafen {
                    Toggle(text("members.list.serverDeafen"), isOn: Binding(get: { member.isServerDeafened }, set: { value in
                        Task { await model.setMemberVoiceState(member, mute: nil, deaf: value) }
                    }))
                }
                if move {
                    Menu(text("members.list.moveMenu")) {
                        ForEach(model.voiceChannels(guild: guild)) { channel in
                            Button(channel.name) { Task { await model.moveMemberVoice(member, to: channel.id) } }
                        }
                    }
                    Button(text("members.list.disconnectVoice")) { Task { await model.moveMemberVoice(member, to: nil) } }
                }
            }
        }
        if roles {
            Menu(text("members.list.rolesMenu")) {
                let assignable = model.assignableRoles(guild: guild)
                if assignable.isEmpty {
                    Button(text("members.list.noAssignableRoles")) {}.disabled(true)
                } else {
                    ForEach(assignable) { role in
                        let held = member.roles.contains { $0.id == role.id }
                        Toggle(role.name, isOn: Binding(get: { held }, set: { _ in
                            Task { held ? await model.removeRole(role, from: member) : await model.addRole(role, to: member) }
                        }))
                    }
                }
            }
        }
        if kick {
            Button(text("members.list.kick"), systemImage: "person.badge.minus", role: .destructive) {
                model.menuRequest = .kick(member)
            }
        }
        if ban {
            Button(text("members.list.ban"), systemImage: "hand.raised", role: .destructive) {
                model.menuRequest = .ban(member)
            }
        }
    }
}

// MARK: Servers

struct GuildMenuItems: View {
    let model: AppModel
    let guild: Guild

    var body: some View {
        let scope = model.notificationScopes[guild.id] ?? NotificationScope()
        Button(text("menu.markRead"), systemImage: "envelope.open") { Task { await model.markGuildRead(guild.id) } }
            .disabled(!guild.hasUnread && guild.mentionCount == 0)
        Divider()
        if model.can(.createInvite, in: guild.id) {
            Button(text("sidebar.title.invitePeople"), systemImage: "person.badge.plus") {
                model.menuRequest = .invites(guild: guild.id, channel: nil)
            }
            Divider()
        }
        MuteMenuItems(choice: scope.server, muteKey: "menu.guild.mute", unmuteKey: "menu.guild.unmute") { duration in
            Task { await model.setServerNotifications(guild.id, duration: duration) }
        } unmute: {
            Task { await model.setServerNotifications(guild.id, unmute: true) }
        }
        Menu(text("sidebar.title.notificationSettings"), systemImage: "bell.badge") {
            LevelItems(selected: scope.server.level ?? 0, levels: serverLevels) { level in
                Task { await model.setServerNotifications(guild.id, level: level) }
            }
            Divider()
            Toggle(text("menu.notify.suppressEveryone"), isOn: Binding(get: { scope.suppressEveryone }, set: { value in
                Task { await model.setServerNotifications(guild.id, suppressEveryone: value) }
            }))
            Toggle(text("menu.notify.suppressRoles"), isOn: Binding(get: { scope.suppressRoles }, set: { value in
                Task { await model.setServerNotifications(guild.id, suppressRoles: value) }
            }))
            Toggle(text("menu.notify.mobilePush"), isOn: Binding(get: { scope.mobilePush }, set: { value in
                Task { await model.setServerNotifications(guild.id, mobilePush: value) }
            }))
        }
        Divider()
        if model.can(.manageGuild, in: guild.id) {
            Button(text("sidebar.title.serverSettings"), systemImage: "gearshape") {
                model.menuRequest = .guildSettings(guild.id)
            }
        }
        Button(text("sidebar.title.profile"), systemImage: "info.circle") { model.menuRequest = .guildProfile(guild.id) }
        Button(text("menu.server.editProfile"), systemImage: "person.crop.rectangle") {
            model.menuRequest = .editServerProfile(guild.id)
        }
        if model.can(.manageChannels, in: guild.id) {
            Button(text("sidebar.title.createChannel"), systemImage: "plus") {
                model.menuRequest = .createChannel(guild: guild.id, parent: nil)
            }
        }
        Button(text("sidebar.title.events"), systemImage: "calendar") { model.menuRequest = .events(guild.id) }
        ChannelListMenuItems(model: model, guild: guild.id) { model.menuRequest = .browseChannels(guild.id) }
        ServerAdminMenuItems(model: model, guild: guild.id) { model.menuRequest = .serverAdmin($0, guild.id) }
        Divider()
        Button(text("sidebar.title.leaveServer"), systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
            model.menuRequest = .leaveGuild(guild)
        }
        CopyIDButton(model: model, titleKey: "sidebar.title.copyServerID", id: guild.id)
    }
}

// MARK: Channels and categories

/// Move Up and Move Down, for the keyboard and VoiceOver, which cannot drag.
private struct MoveItems: View {
    let model: AppModel
    let channel: Channel

    var body: some View {
        Button(text("menu.channel.moveUp"), systemImage: "arrow.up") {
            model.moveChannel(channel.id, up: true, guild: channel.guildID)
        }
        .disabled(!model.canMoveChannel(channel.id, up: true, guild: channel.guildID))
        Button(text("menu.channel.moveDown"), systemImage: "arrow.down") {
            model.moveChannel(channel.id, up: false, guild: channel.guildID)
        }
        .disabled(!model.canMoveChannel(channel.id, up: false, guild: channel.guildID))
    }
}

struct ChannelMenuItems: View {
    let model: AppModel
    let channel: Channel

    var body: some View {
        let guild = channel.guildID
        let choice = model.notificationChoice(guild: guild, channel: channel.id)
        Button(text("menu.markRead"), systemImage: "envelope.open") {
            Task { await model.markRead([(channel.id, channel.latestMessageID)]) }
        }
        .disabled(!channel.hasUnread && channel.mentionCount == 0)
        Divider()
        if model.can(.createInvite, in: guild) {
            Button(text("menu.channel.invite"), systemImage: "person.badge.plus") {
                model.menuRequest = .invites(guild: guild, channel: channel.id)
            }
        }
        Button(text("menu.channel.copyLink"), systemImage: "link") {
            copyToPasteboard("https://discord.com/channels/\(guild)/\(channel.id)")
        }
        FavouriteMenuItem(model: model, id: channel.id)
        Divider()
        MuteMenuItems(choice: choice, muteKey: "menu.channel.mute", unmuteKey: "menu.channel.unmute") { duration in
            Task { await model.setMuted(channel: channel.id, guild: guild, for: duration) }
        } unmute: {
            Task { await model.setMuted(channel: channel.id, guild: guild, for: nil) }
        }
        if channel.kind != .voice {
            Menu(text("sidebar.title.notificationSettings"), systemImage: "bell.badge") {
                LevelItems(selected: choice.level ?? 3, levels: channelLevels) { level in
                    Task { await model.setNotificationLevel(level, channel: channel.id, guild: guild) }
                }
            }
        }
        if channel.kind == .voice || channel.kind == .stage {
            Button(text("sidebar.voiceStatus.set"), systemImage: "text.bubble") {
                model.menuRequest = .voiceStatus(channel)
            }
        }
        let managesChannels = model.can(.manageChannels, in: guild), managesRoles = model.can(.manageRoles, in: guild)
        if managesChannels || managesRoles { Divider() }
        if managesChannels {
            Button(text("sidebar.channel.edit"), systemImage: "pencil") { model.menuRequest = .editChannel(channel) }
        }
        PermissionsMenuItem(model: model, channel: channel)
        if managesChannels {
            Button(text("sidebar.title.createChannel"), systemImage: "plus") {
                model.menuRequest = .createChannel(guild: guild, parent: channel.parentID)
            }
            MoveItems(model: model, channel: channel)
        }
        if channel.kind.isMessageable, model.can(.manageMessages, in: guild) {
            Button(text("sidebar.channel.bulkDelete"), systemImage: "trash.slash") {
                model.menuRequest = .bulkDelete(channel)
            }
        }
        if model.can(.manageChannels, in: guild) {
            Button(text("sidebar.common.deleteChannel"), systemImage: "trash", role: .destructive) {
                model.menuRequest = .deleteChannel(channel)
            }
        }
        ChannelListItem(model: model, channel: channel)
        CopyIDButton(model: model, titleKey: "sidebar.channel.copyID", id: channel.id)
    }
}

/// Opens the permission editor directly. Discord asks for Manage Roles to change overwrites.
private struct PermissionsMenuItem: View {
    let model: AppModel
    let channel: Channel

    var body: some View {
        if model.can(.manageRoles, in: channel.guildID) {
            Button(text("sidebar.permissions.open"), systemImage: "lock") { model.menuRequest = .channelPermissions(channel) }
        }
    }
}

struct CategoryMenuItems: View {
    let model: AppModel
    let category: Channel

    var body: some View {
        let guild = category.guildID
        let choice = model.notificationChoice(guild: guild, channel: category.id)
        let sections = model.sidebarSections(guild: guild)
        let children = sections.first { $0.category?.id == category.id }?.channels ?? []
        let collapsed = model.collapsedCategories.contains(category.id)
        Button(text("menu.markRead"), systemImage: "envelope.open") {
            Task { await model.markRead(children.map { ($0.id, $0.latestMessageID) }) }
        }
        .disabled(!children.contains { $0.hasUnread || $0.mentionCount > 0 })
        Divider()
        Button(text(collapsed ? "menu.category.expand" : "menu.category.collapse")) { model.toggleCategory(category.id) }
        Button(text("menu.category.collapseAll")) {
            model.collapsedCategories.formUnion(sections.compactMap { $0.category?.id })
        }
        Divider()
        MuteMenuItems(choice: choice, muteKey: "menu.category.mute", unmuteKey: "menu.category.unmute") { duration in
            Task { await model.setMuted(channel: category.id, guild: guild, for: duration) }
        } unmute: {
            Task { await model.setMuted(channel: category.id, guild: guild, for: nil) }
        }
        Menu(text("sidebar.title.notificationSettings"), systemImage: "bell.badge") {
            LevelItems(selected: choice.level ?? 3, levels: channelLevels) { level in
                Task { await model.setNotificationLevel(level, channel: category.id, guild: guild) }
            }
        }
        let managesChannels = model.can(.manageChannels, in: guild)
        if managesChannels || model.can(.manageRoles, in: guild) { Divider() }
        if managesChannels {
            Button(text("sidebar.category.createChannel"), systemImage: "plus") {
                model.menuRequest = .createChannel(guild: guild, parent: category.id)
            }
            Button(text("menu.category.edit"), systemImage: "pencil") { model.menuRequest = .editChannel(category) }
        }
        PermissionsMenuItem(model: model, channel: category)
        if managesChannels {
            MoveItems(model: model, channel: category)
            Button(text("menu.category.delete"), systemImage: "trash", role: .destructive) {
                model.menuRequest = .deleteChannel(category)
            }
        }
        ChannelListItem(model: model, channel: category)
        CopyIDButton(model: model, titleKey: "sidebar.channel.copyID", id: category.id)
    }
}

// MARK: Direct and group messages

struct ConversationMenuItems: View {
    let model: AppModel
    let conversation: PrivateChannel

    var body: some View {
        let id = conversation.id
        let choice = model.notificationChoice(guild: 0, channel: id)
        let call = model.dmCall(channel: id)
        Button(text("menu.markRead"), systemImage: "envelope.open") {
            Task { await model.markRead([(id, conversation.latestMessageID)]) }
        }
        .disabled(!conversation.hasUnread && conversation.mentionCount == 0)
        FavouriteMenuItem(model: model, id: id)
        Divider()
        if let call {
            Button(text("sidebar.dm.joinCall"), systemImage: "phone.arrow.up.right") { model.joinCall(id) }
                .disabled(call.unavailable)
        }
        if !conversation.isGroup, let user = conversation.recipients.first {
            UserMenuItems(model: model, user: user, showsMessage: false)
        } else {
            if call == nil {
                Button(text("chat.header.startCall"), systemImage: "phone") { model.startPrivateCall(conversation) }
            }
            Button(text("menu.group.members"), systemImage: "person.2.badge.gearshape") {
                model.menuRequest = .groupMembers(id)
            }
        }
        Divider()
        MuteMenuItems(choice: choice, muteKey: "menu.conversation.mute", unmuteKey: "menu.conversation.unmute") { duration in
            Task { await model.setMuted(channel: id, guild: 0, for: duration) }
        } unmute: {
            Task { await model.setMuted(channel: id, guild: 0, for: nil) }
        }
        if conversation.isGroup {
            Button(text("menu.group.leave"), systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                model.menuRequest = .leaveGroup(conversation)
            }
        } else {
            Button(text("menu.conversation.close"), systemImage: "xmark") {
                Task { await model.closeDirectMessage(id) }
            }
        }
        CopyIDButton(model: model, titleKey: "sidebar.channel.copyID", id: id)
    }
}

/// Keeps a channel or conversation on top of its list, on this Mac.
struct FavouriteMenuItem: View {
    let model: AppModel
    let id: Snowflake

    var body: some View {
        let on = model.channelList.isFavourite(id)
        Button(LocalizedString.string(on ? "menu.favourite.remove" : "menu.favourite.add"), systemImage: on ? "star.slash" : "star") {
            model.channelList.setFavourite(id, !on)
        }
    }
}
