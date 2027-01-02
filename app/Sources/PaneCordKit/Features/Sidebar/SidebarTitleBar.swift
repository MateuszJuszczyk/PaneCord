import AppKit
import SwiftUI

/// Server (or "Direct Messages") header at the top of the channel column, under the
/// titlebar, with the server menu at its trailing edge. It lays out inside the safe area, so
/// the traffic lights, the sidebar toggle and full screen never overlap it.
struct SidebarHeader: View {
    @Environment(AppModel.self) private var model
    @State private var finderHover = false

    var body: some View {
        HStack(spacing: 4) {
            SidebarMoreMenu(title: title)
            Button {
                model.isQuickSwitcherPresented = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(finderHover ? .primary : .secondary)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(finderHover ? 0.08 : 0)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainHand)
            .onHover { finderHover = $0 }
            .help(LocalizedString.string("sidebar.finder.help"))
            .accessibilityLabel(LocalizedString.string("sidebar.finder.placeholder"))
            .accessibilityHint(LocalizedString.string("sidebar.finder.hint"))
        }
    }

    private var title: String {
        switch model.scope {
        case .home: LocalizedString.string("sidebar.title.directMessages")
        case .guild(let id): model.guild(id)?.name ?? ""
        }
    }
}

/// Server actions (or DM actions at Home). Actions the core cannot perform yet are disabled.
private struct SidebarMoreMenu: View {
    var title: String
    @Environment(AppModel.self) private var model
    @State private var hovering = false
    @State private var confirmingLeave = false
    @State private var sheet: SidebarSheet?

    private enum SidebarSheet: Identifiable {
        case group
        case channel(Snowflake)
        case admin(ServerAdminSection, Snowflake)
        case browse(Snowflake)
        case events(Snowflake)
        case invites(Snowflake)
        case notifications(Snowflake)
        case settings(Snowflake)
        case profile(Snowflake)
        var id: String {
            switch self {
            case .group: "group"
            case .channel(let id): "channel-\(id)"
            case .admin(let section, let id): "\(section.rawValue)-\(id)"
            case .browse(let id): "browse-\(id)"
            case .events(let id): "events-\(id)"
            case .invites(let id): "invites-\(id)"
            case .notifications(let id): "notifications-\(id)"
            case .settings(let id): "settings-\(id)"
            case .profile(let id): "profile-\(id)"
            }
        }
    }

    /// Feedback for the scope-wide mark-read action, shown inside the menu the way the
    /// single-channel action reports itself.
    @ViewBuilder private var scopeReadFeedback: some View {
        switch model.scopeReadAction {
        case .pending: Text(LocalizedString.string("sidebar.title.markingRead"))
        case .accepted: Text(LocalizedString.string("sidebar.title.markScopeReadAccepted"))
        case .failed: Text(LocalizedString.string("sidebar.title.markScopeReadFailed"))
        case .idle: EmptyView()
        }
    }

    var body: some View {
        Menu {
            Button(model.channelReadAction == .failed
                   ? LocalizedString.string("sidebar.title.retryMarkRead")
                   : LocalizedString.string("sidebar.title.markRead"), systemImage: "envelope.open") {
                Task { await model.markSelectedChannelRead() }
            }
            .disabled(!model.canMarkSelectedChannelRead)
            switch model.channelReadAction {
            case .pending: Text(LocalizedString.string("sidebar.title.markingRead"))
            case .accepted: Text(LocalizedString.string("sidebar.title.markReadAccepted"))
            case .failed: Text(LocalizedString.string("sidebar.title.markReadFailed"))
            case .idle: EmptyView()
            }
            Divider()
            switch model.scope {
            case .home:
                Button(LocalizedString.string("sidebar.title.markAllRead"), systemImage: "envelope.open") {
                    Task { await model.markScopeRead(in: .home) }
                }
                .disabled(!model.canMarkScopeRead || !model.privateChannels.contains { $0.hasUnread })
                scopeReadFeedback
                Divider()
                Button(LocalizedString.string("sidebar.title.newMessage"), systemImage: "square.and.pencil") { sheet = .group }
            case .guild(let id):
                if let online = onlineCount(id) {
                    Text(LocalizedString.string("sidebar.title.onlineCount", online))
                }
                Button(LocalizedString.string("sidebar.title.markScopeRead"), systemImage: "envelope.open") {
                    Task { await model.markScopeRead(in: .guild(id)) }
                }
                .disabled(!model.canMarkScopeRead || !(model.channelsByGuild[id] ?? []).contains { $0.hasUnread })
                scopeReadFeedback
                Divider()
                if model.can(.createInvite, in: id) {
                    Button(LocalizedString.string("sidebar.title.invitePeople"), systemImage: "person.badge.plus") { sheet = .invites(id) }
                }
                if model.can(.manageChannels, in: id) {
                    Button(LocalizedString.string("sidebar.title.createChannel"), systemImage: "plus") { sheet = .channel(id) }
                }
                Button(LocalizedString.string("sidebar.title.events"), systemImage: "calendar") { sheet = .events(id) }
                Divider()
                ChannelListMenuItems(model: model, guild: id) { sheet = .browse(id) }
                ServerAdminMenuItems(model: model, guild: id) { sheet = .admin($0, id) }
                Divider()
                Button(LocalizedString.string("sidebar.title.notificationSettings"), systemImage: "bell") { sheet = .notifications(id) }
                Button(LocalizedString.string("sidebar.title.profile"), systemImage: "info.circle") { sheet = .profile(id) }
                if model.can(.manageGuild, in: id) {
                    Button(LocalizedString.string("sidebar.title.serverSettings"), systemImage: "gearshape") { sheet = .settings(id) }
                }
                if model.developerMode {
                    Divider()
                    Button(LocalizedString.string("sidebar.title.copyServerID"), systemImage: "number") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(id), forType: .string)
                    }
                }
                Divider()
                Button(LocalizedString.string("sidebar.title.leaveServer"), systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    confirmingLeave = true
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentTransition(.opacity)
                    .paneMotion(value: title, duration: 0.18)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(hovering ? 0.08 : 0)))
            .contentShape(Rectangle())
            .accessibilityAddTraits(.isHeader)
        }
        .menuStyle(.button)
        .buttonStyle(.plain).handPointer()
        .menuIndicator(.hidden)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(LocalizedString.string(model.scope == .home ? "sidebar.title.dmOptions" : "sidebar.title.serverOptions"))
        .confirmationDialog(LocalizedString.string("sidebar.title.leaveServerTitle"), isPresented: $confirmingLeave, titleVisibility: .visible) {
            if case .guild(let id) = model.scope {
                Button(LocalizedString.string("sidebar.title.leaveServer"), role: .destructive) {
                    Task { await model.leaveGuild(id) }
                }
            }
            Button(LocalizedString.string("sidebar.common.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("sidebar.title.leaveServerDetail"))
        }
        .sheet(item: $sheet) { value in
            switch value {
            case .group:
                NewGroupDMView()
            case .channel(let guild):
                ChannelEditView(mode: .create(guild: guild, parent: nil))
            case .admin(let section, let guild):
                ServerAdminSheet(section: section, guild: guild)
            case .browse(let guild):
                BrowseChannelsSheet(guild: guild)
            case .events(let guild):
                ScheduledEventsView(guild: guild)
            case .invites(let guild):
                InvitesView(channel: model.selectedChannelID, guild: guild)
            case .notifications(let guild):
                GuildNotificationsView(guild: guild)
            case .settings(let guild):
                GuildSettingsSheet(guild: guild)
            case .profile(let guild):
                GuildProfileSheet(guild: guild)
            }
        }
    }

    private func onlineCount(_ guild: Snowflake) -> Int? {
        guard !model.service.loadsChannelsOnDemand, let members = model.membersByGuild[guild] else { return nil }
        return members.filter { $0.user.status != .offline && $0.user.status != .unknown }.count
    }
}

extension LayoutMetrics {
    /// Height of the glass server menu button in the sidebar header.
    static let sidebarHeaderControl: CGFloat = 28
}
