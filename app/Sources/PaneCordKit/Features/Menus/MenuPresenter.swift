import SwiftUI

/// A sheet or confirmation a context menu asked for.
enum MenuRequest: Identifiable {
    case profile(User, Member?)
    case nickname(Member)
    case friendNickname(User)
    case editServerProfile(Snowflake)
    case badgeDirectory(Snowflake)
    case invites(guild: Snowflake, channel: Snowflake?)
    case editChannel(Channel)
    case channelPermissions(Channel)
    case createChannel(guild: Snowflake, parent: Snowflake?)
    case bulkDelete(Channel)
    case voiceStatus(Channel)
    case guildSettings(Snowflake)
    case guildProfile(Snowflake)
    case events(Snowflake)
    case browseChannels(Snowflake)
    case serverAdmin(ServerAdminSection, Snowflake)
    case groupMembers(Snowflake)
    case leaveGuild(Guild)
    case leaveGroup(PrivateChannel)
    case deleteChannel(Channel)
    case removeFriend(User)
    case block(User)
    case kick(Member)
    case ban(Member)
    case report(ReportTarget, preview: String?)

    var id: String {
        switch self {
        case .profile(let user, _): "profile-\(user.id)"
        case .nickname(let member): "nickname-\(member.id)"
        case .friendNickname(let user): "friend-nickname-\(user.id)"
        case .editServerProfile(let guild): "edit-server-profile-\(guild)"
        case .badgeDirectory(let user): "badges-\(user)"
        case .invites(let guild, let channel): "invites-\(guild)-\(channel ?? 0)"
        case .editChannel(let channel): "edit-\(channel.id)"
        case .channelPermissions(let channel): "permissions-\(channel.id)"
        case .createChannel(let guild, let parent): "create-\(guild)-\(parent ?? 0)"
        case .bulkDelete(let channel): "bulk-\(channel.id)"
        case .voiceStatus(let channel): "status-\(channel.id)"
        case .guildSettings(let guild): "settings-\(guild)"
        case .guildProfile(let guild): "server-profile-\(guild)"
        case .events(let guild): "events-\(guild)"
        case .browseChannels(let guild): "browse-\(guild)"
        case .serverAdmin(let section, let guild): "admin-\(section.rawValue)-\(guild)"
        case .groupMembers(let channel): "group-\(channel)"
        case .leaveGuild(let guild): "leave-\(guild.id)"
        case .leaveGroup(let channel): "leave-group-\(channel.id)"
        case .deleteChannel(let channel): "delete-\(channel.id)"
        case .removeFriend(let user): "unfriend-\(user.id)"
        case .block(let user): "block-\(user.id)"
        case .kick(let member): "kick-\(member.id)"
        case .ban(let member): "ban-\(member.id)"
        case .report(let target, _): "report-\(target.id)"
        }
    }

    /// Title, detail and button of a destructive request; nil for a sheet.
    var confirmation: (title: String, detail: String, action: String)? {
        switch self {
        case .leaveGuild(let guild):
            (LocalizedString.string("menu.confirm.leaveGuild", guild.name),
             LocalizedString.string("sidebar.title.leaveServerDetail"),
             LocalizedString.string("sidebar.title.leaveServer"))
        case .leaveGroup(let channel):
            (LocalizedString.string("menu.confirm.leaveGroup", channel.displayName),
             LocalizedString.string("menu.confirm.leaveGroupDetail"),
             LocalizedString.string("menu.group.leave"))
        case .deleteChannel(let channel):
            (LocalizedString.string("sidebar.channel.deleteTitle", channel.name),
             LocalizedString.string("sidebar.common.thisCannotBeUndone"),
             LocalizedString.string("sidebar.common.deleteChannel"))
        case .removeFriend(let user):
            (LocalizedString.string("menu.confirm.removeFriend", user.displayName),
             LocalizedString.string("menu.confirm.removeFriendDetail"),
             LocalizedString.string("menu.user.removeFriend"))
        case .block(let user):
            (LocalizedString.string("menu.confirm.block", user.displayName),
             LocalizedString.string("menu.confirm.blockDetail"),
             LocalizedString.string("menu.user.block"))
        case .kick(let member):
            (LocalizedString.string("members.list.kickTitle", member.displayName),
             LocalizedString.string("members.list.kickDetail"),
             LocalizedString.string("members.list.kick"))
        case .ban(let member):
            (LocalizedString.string("members.list.banTitle", member.displayName),
             LocalizedString.string("members.list.banDetail"),
             LocalizedString.string("members.list.ban"))
        default:
            nil
        }
    }
}

/// Draws whatever `model.menuRequest` holds, once for the whole window.
struct MenuPresenter: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(
                get: { model.menuRequest.flatMap { $0.confirmation == nil ? $0 : nil } },
                set: { if $0 == nil, model.menuRequest?.confirmation == nil { model.menuRequest = nil } }
            )) { request in
                sheet(request)
            }
            .confirmationDialog(
                model.menuRequest?.confirmation?.title ?? "",
                isPresented: Binding(
                    get: { model.menuRequest?.confirmation != nil },
                    set: { if !$0, model.menuRequest?.confirmation != nil { model.menuRequest = nil } }
                ),
                titleVisibility: .visible,
                presenting: model.menuRequest
            ) { request in
                if let confirmation = request.confirmation {
                    Button(confirmation.action, role: .destructive) { perform(request) }
                    Button(LocalizedString.string("sidebar.common.cancel"), role: .cancel) {}
                }
            } message: { request in
                Text(request.confirmation?.detail ?? "")
            }
    }

    private func perform(_ request: MenuRequest) {
        Task {
            switch request {
            case .leaveGuild(let guild): await model.leaveGuild(guild.id)
            case .leaveGroup(let channel): await model.leaveConversation(channel.id)
            case .deleteChannel(let channel): await model.deleteChannel(channel)
            case .removeFriend(let user): await model.performFriendAction(.remove, user: user.id)
            case .block(let user): await model.performFriendAction(.block, user: user.id)
            case .kick(let member): await model.kickMember(member)
            case .ban(let member): await model.banMember(member)
            default: break
            }
        }
    }

    private func sheet(_ request: MenuRequest) -> some View {
        sheetContent(request).captchaSheet()
    }

    @ViewBuilder private func sheetContent(_ request: MenuRequest) -> some View {
        switch request {
        case .profile(let user, let member):
            VStack(spacing: 0) {
                UserProfileView(user: user, member: member, developerMode: model.developerMode,
                                loadProfile: { await model.loadProfile(user: user.id) },
                                note: model.note(for: user.id),
                                saveNote: { await model.setUserNote(user.id, note: $0) },
                                loadBadges: { await model.loadUserBadges(user.id) },
                                loadProfileEffect: { await model.loadProfileEffect($0) },
                                sendMessage: user.id == model.currentUser?.id ? nil : { text in
                                    model.menuRequest = nil
                                    return await model.sendDirectMessage(to: user.id, text: text)
                                },
                                extras: ProfileCardLoaders(model, user: user.id))
                Button(LocalizedString.string("menu.done")) { model.menuRequest = nil }
                    .keyboardShortcut(.cancelAction)
                    .padding(10)
            }
        case .nickname(let member):
            NicknameSheet(member: member)
        case .friendNickname(let user):
            FriendNicknameSheet(user: user)
        case .editServerProfile(let guild):
            ServerProfileEditor(guild: guild)
        case .badgeDirectory(let user):
            BadgeDirectoryView(user: user)
        case .invites(let guild, let channel):
            InvitesView(channel: channel ?? (model.channelsByGuild[guild] ?? []).first { $0.kind == .text }?.id,
                        guild: guild)
        case .editChannel(let channel): ChannelEditView(mode: .edit(channel))
        case .channelPermissions(let channel): ChannelPermissionsView(channel: channel)
        case .createChannel(let guild, let parent): ChannelEditView(mode: .create(guild: guild, parent: parent))
        case .bulkDelete(let channel): BulkDeleteView(channel: channel)
        case .voiceStatus(let channel): VoiceStatusSheet(channel: channel)
        case .guildSettings(let guild): GuildSettingsSheet(guild: guild)
        case .guildProfile(let guild): GuildProfileSheet(guild: guild)
        case .events(let guild): ScheduledEventsView(guild: guild)
        case .browseChannels(let guild): BrowseChannelsSheet(guild: guild)
        case .serverAdmin(let section, let guild): ServerAdminSheet(section: section, guild: guild)
        case .groupMembers(let channel): GroupDMRecipientsView(channel: channel)
        case .report(let target, let preview): ReportSheet(target: target, preview: preview)
        default: EmptyView()
        }
    }
}

private struct NicknameSheet: View {
    @Environment(AppModel.self) private var model
    let member: Member
    @State private var nickname: String

    init(member: Member) {
        self.member = member
        _nickname = State(initialValue: member.nickname ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("members.list.nicknameTitle")).font(.headline)
            TextField(LocalizedString.string("members.list.nicknameField"), text: $nickname)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Text(LocalizedString.string("members.list.nicknameHint")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(LocalizedString.string("members.list.cancel")) { model.menuRequest = nil }
                    .keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("members.list.save"), action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 340)
    }

    private func save() {
        let value = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        model.menuRequest = nil
        Task { await model.modifyMember(member, nick: value.isEmpty ? nil : value, clearNick: value.isEmpty) }
    }
}

/// A private nickname for a friend. Only this account sees it, and it never changes a server nickname.
private struct FriendNicknameSheet: View {
    @Environment(AppModel.self) private var model
    let user: User
    @State private var nickname = ""
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("friends.nickname.title", user.displayName)).font(.headline)
            TextField(LocalizedString.string("friends.nickname.field"), text: $nickname)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Text(LocalizedString.string("friends.nickname.hint")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(LocalizedString.string("members.list.cancel")) { model.menuRequest = nil }
                    .keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("members.list.save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || nickname.count > 32)
            }
        }
        .padding(18)
        .frame(width: 340)
        .onAppear { nickname = model.friendNickname(for: user.id) ?? "" }
    }

    private func save() {
        guard !saving, nickname.count <= 32 else { return }
        saving = true
        Task {
            if await model.setFriendNickname(user.id, nickname: nickname) { model.menuRequest = nil }
            saving = false
        }
    }
}
