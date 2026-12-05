import AppKit
import SwiftUI

/// Server (or "Direct Messages") title in the sidebar's titlebar row, right after the traffic
/// lights, with a glass "more options" menu just before the system sidebar toggle. Replaces
/// the old in-list header row, so the finder field sits directly under the titlebar.
///
/// SwiftUI places toolbar items declared by the sidebar in the detail section on macOS, so
/// this row is drawn by the sidebar itself inside the (transparent, full-size-content) titlebar
/// band. Its slot is fixed: switching servers only crossfades the text.
struct SidebarTitleBar: ViewModifier {
    @State private var titlebarHeight: CGFloat = 52

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { titlebarHeight = $0 }
            .overlay(alignment: .top) {
                SidebarTitleRow()
                    .frame(height: max(titlebarHeight, 38))
                    // Clear the traffic lights on the left and the system sidebar toggle on the right.
                    .padding(.leading, LayoutMetrics.trafficLightsInset)
                    .padding(.trailing, LayoutMetrics.sidebarToggleInset)
                    .ignoresSafeArea(.container, edges: .top)
            }
    }
}

private struct SidebarTitleRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.opacity)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeInOut(duration: 0.18), value: title)
                .help(title)
                .accessibilityAddTraits(.isHeader)
                // The row sits above the titlebar in hit-testing, so keep the window draggable here.
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)
            SidebarMoreMenu()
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
    @Environment(AppModel.self) private var model
    @State private var hovering = false
    @State private var confirmingLeave = false
    @State private var sheet: SidebarSheet?

    private enum SidebarSheet: Identifiable {
        case group
        case channel(Snowflake)
        case bans(Snowflake)
        case audit(Snowflake)
        case automod(Snowflake)
        case events(Snowflake)
        case welcome(Snowflake)
        case roles(Snowflake)
        case emoji(Snowflake)
        case stickers(Snowflake)
        case soundboard(Snowflake)
        case discovery(Snowflake)
        case templates(Snowflake)
        case webhooks(Snowflake)
        case onboarding(Snowflake)
        case memberOnboarding(Snowflake)
        case integrations(Snowflake)
        case screening(Snowflake)
        case prune(Snowflake)
        case widget(Snowflake)
        case invites(Snowflake)
        case guildInvites(Snowflake)
        case notifications(Snowflake)
        case settings(Snowflake)
        case joinRequests(Snowflake)
        case profile(Snowflake)
        var id: String {
            switch self {
            case .group: "group"
            case .channel(let id): "channel-\(id)"
            case .bans(let id): "bans-\(id)"
            case .audit(let id): "audit-\(id)"
            case .automod(let id): "automod-\(id)"
            case .events(let id): "events-\(id)"
            case .welcome(let id): "welcome-\(id)"
            case .roles(let id): "roles-\(id)"
            case .emoji(let id): "emoji-\(id)"
            case .stickers(let id): "stickers-\(id)"
            case .soundboard(let id): "soundboard-\(id)"
            case .discovery(let id): "discovery-\(id)"
            case .templates(let id): "templates-\(id)"
            case .webhooks(let id): "webhooks-\(id)"
            case .onboarding(let id): "onboarding-\(id)"
            case .memberOnboarding(let id): "member-onboarding-\(id)"
            case .integrations(let id): "integrations-\(id)"
            case .screening(let id): "screening-\(id)"
            case .prune(let id): "prune-\(id)"
            case .widget(let id): "widget-\(id)"
            case .invites(let id): "invites-\(id)"
            case .guildInvites(let id): "guild-invites-\(id)"
            case .notifications(let id): "notifications-\(id)"
            case .settings(let id): "settings-\(id)"
            case .joinRequests(let id): "join-requests-\(id)"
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
                Button(LocalizedString.string("sidebar.title.newGroupDM"), systemImage: "person.2.badge.plus") { sheet = .group }
            case .guild(let id):
                if let online = onlineCount(id) {
                    Text(LocalizedString.string("sidebar.title.onlineCount", online))
                }
                Button(LocalizedString.string("sidebar.title.markScopeRead"), systemImage: "envelope.open") {
                    Task { await model.markScopeRead(in: .guild(id)) }
                }
                .disabled(!model.canMarkScopeRead || !(model.channelsByGuild[id] ?? []).contains { $0.hasUnread })
                scopeReadFeedback
                Button(LocalizedString.string("sidebar.title.createChannel"), systemImage: "plus") { sheet = .channel(id) }
                Button(LocalizedString.string("sidebar.title.bannedMembers"), systemImage: "hand.raised") { sheet = .bans(id) }
                Button(LocalizedString.string("sidebar.title.auditLog"), systemImage: "list.bullet.rectangle") { sheet = .audit(id) }
                Button(LocalizedString.string("sidebar.title.automod"), systemImage: "shield.checkerboard") { sheet = .automod(id) }
                Button(LocalizedString.string("sidebar.title.events"), systemImage: "calendar") { sheet = .events(id) }
                Button(LocalizedString.string("sidebar.title.welcomeScreen"), systemImage: "hand.wave") { sheet = .welcome(id) }
                Button(LocalizedString.string("sidebar.title.roles"), systemImage: "shield.lefthalf.filled") { sheet = .roles(id) }
                Button(LocalizedString.string("sidebar.title.emoji"), systemImage: "face.smiling") { sheet = .emoji(id) }
                Button(LocalizedString.string("sidebar.title.stickers"), systemImage: "seal") { sheet = .stickers(id) }
                Button(LocalizedString.string("sidebar.title.soundboard"), systemImage: "speaker.wave.2") { sheet = .soundboard(id) }
                Button(LocalizedString.string("sidebar.title.discovery"), systemImage: "safari") { sheet = .discovery(id) }
                Button(LocalizedString.string("sidebar.title.templates"), systemImage: "square.grid.2x2") { sheet = .templates(id) }
                Button(LocalizedString.string("sidebar.title.webhooks"), systemImage: "link.badge.plus") { sheet = .webhooks(id) }
                Button(LocalizedString.string("sidebar.title.onboarding"), systemImage: "sparkles") { sheet = .onboarding(id) }
                Button(LocalizedString.string("sidebar.title.memberOnboarding"), systemImage: "hand.raised") { sheet = .memberOnboarding(id) }
                Button(LocalizedString.string("sidebar.title.integrations"), systemImage: "puzzlepiece.extension") { sheet = .integrations(id) }
                Button(LocalizedString.string("sidebar.title.screening"), systemImage: "checkmark.shield") { sheet = .screening(id) }
                Button(LocalizedString.string("sidebar.title.joinRequests"), systemImage: "person.crop.circle.badge.questionmark") { sheet = .joinRequests(id) }
                Button(LocalizedString.string("sidebar.title.prune"), systemImage: "person.badge.minus") { sheet = .prune(id) }
                Button(LocalizedString.string("sidebar.title.widget"), systemImage: "square.on.square") { sheet = .widget(id) }
                Button(LocalizedString.string("sidebar.title.invitePeople"), systemImage: "person.badge.plus") { sheet = .invites(id) }
                Button(LocalizedString.string("sidebar.title.invites"), systemImage: "link") { sheet = .guildInvites(id) }
                Button(LocalizedString.string("sidebar.title.notificationSettings"), systemImage: "bell") { sheet = .notifications(id) }
                Button(LocalizedString.string("sidebar.title.profile"), systemImage: "info.circle") { sheet = .profile(id) }
                Button(LocalizedString.string("sidebar.title.serverSettings"), systemImage: "gearshape") { sheet = .settings(id) }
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
            HStack(spacing: 3) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary.opacity(hovering ? 1 : 0.8))
            .padding(.horizontal, 11)
            .frame(height: LayoutMetrics.titlebarControl)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .glassEffect(.regular.interactive(), in: .capsule)
        .onHover { hovering = $0 }
        .help(LocalizedString.string(model.scope == .home ? "sidebar.title.dmOptions" : "sidebar.title.serverOptions"))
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
            case .bans(let guild):
                BannedMembersView(guild: guild)
            case .audit(let guild):
                AuditLogView(guild: guild)
            case .automod(let guild):
                AutoModerationView(guild: guild)
            case .events(let guild):
                ScheduledEventsView(guild: guild)
            case .welcome(let guild):
                WelcomeScreenView(guild: guild)
            case .roles(let guild):
                RolesView(guild: guild)
            case .emoji(let guild):
                EmojiManagementView(guild: guild)
            case .stickers(let guild):
                StickerManagementView(guild: guild)
            case .soundboard(let guild):
                SoundboardManagementView(guild: guild)
            case .discovery(let guild):
                DiscoveryBrowserView(guild: guild)
            case .templates(let guild):
                GuildTemplatesView(guild: guild)
            case .webhooks(let guild):
                GuildWebhooksView(guild: guild)
            case .onboarding(let guild):
                OnboardingView(guild: guild)
            case .memberOnboarding(let guild):
                MemberOnboardingSheet(guild: guild)
            case .integrations(let guild):
                IntegrationsView(guild: guild)
            case .screening(let guild):
                MembershipScreeningSheet(guild: guild)
            case .prune(let guild):
                GuildPruneSheet(guild: guild)
            case .widget(let guild):
                GuildWidgetSheet(guild: guild)
            case .invites(let guild):
                InvitesView(channel: model.selectedChannelID, guild: guild)
            case .guildInvites(let guild):
                InvitesView(channel: nil, guild: guild)
            case .notifications(let guild):
                GuildNotificationsView(guild: guild)
            case .settings(let guild):
                GuildSettingsSheet(guild: guild)
            case .joinRequests(let guild):
                JoinRequestsView(guild: guild)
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
    /// Window edge → first content after the traffic lights.
    static let trafficLightsInset: CGFloat = 84
    /// Sidebar trailing edge → space kept free for the system sidebar toggle.
    static let sidebarToggleInset: CGFloat = 52
    /// Height of glass controls in the titlebar (matches the system toolbar buttons).
    static let titlebarControl: CGFloat = 34
}
