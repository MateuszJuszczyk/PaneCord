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
        case .home: "Direct Messages"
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
            }
        }
    }

    var body: some View {
        Menu {
            Button(model.channelReadAction == .failed ? "Retry Mark Channel as Read" : "Mark Channel as Read", systemImage: "envelope.open") {
                Task { await model.markSelectedChannelRead() }
            }
            .disabled(!model.canMarkSelectedChannelRead)
            switch model.channelReadAction {
            case .pending: Text("Marking channel as read…")
            case .accepted: Text("Request sent. Read status may take a moment to update.")
            case .failed: Text("Couldn’t mark channel as read. Try again.")
            case .idle: EmptyView()
            }
            Divider()
            switch model.scope {
            case .home:
                Button("Mark All as Read", systemImage: "envelope.open") { model.markScopeRead() }
                    .disabled(!model.canMarkScopeRead || !model.privateChannels.contains { $0.hasUnread })
                Divider()
                Button("New Group DM…", systemImage: "person.2.badge.plus") { sheet = .group }
            case .guild(let id):
                if let online = onlineCount(id) {
                    Text("\(online) online")
                }
                Button("Mark as Read", systemImage: "envelope.open") { model.markScopeRead() }
                    .disabled(!model.canMarkScopeRead || !(model.channelsByGuild[id] ?? []).contains { $0.hasUnread })
                Button("Create Channel…", systemImage: "plus") { sheet = .channel(id) }
                Button("Banned Members…", systemImage: "hand.raised") { sheet = .bans(id) }
                Button("Audit Log…", systemImage: "list.bullet.rectangle") { sheet = .audit(id) }
                Button("AutoMod…", systemImage: "shield.checkerboard") { sheet = .automod(id) }
                Button("Events…", systemImage: "calendar") { sheet = .events(id) }
                Button("Welcome Screen…", systemImage: "hand.wave") { sheet = .welcome(id) }
                Button("Roles…", systemImage: "shield.lefthalf.filled") { sheet = .roles(id) }
                Button("Emoji…", systemImage: "face.smiling") { sheet = .emoji(id) }
                Button("Stickers…", systemImage: "seal") { sheet = .stickers(id) }
                Button("Soundboard…", systemImage: "speaker.wave.2") { sheet = .soundboard(id) }
                Button("Discovery…", systemImage: "safari") { sheet = .discovery(id) }
                Button("Templates…", systemImage: "square.grid.2x2") { sheet = .templates(id) }
                // TODO(guild actions): invites, notification settings and leaving need core endpoints.
                Button("Invite People", systemImage: "person.badge.plus") {}
                    .disabled(true).help("Not available yet")
                Button("Notification Settings", systemImage: "bell") {}
                    .disabled(true).help("Not available yet")
                Divider()
                Button("Copy Server ID", systemImage: "number") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(id), forType: .string)
                }
                Divider()
                Button("Leave Server", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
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
        .help(model.scope == .home ? "Direct Message Options" : "Server Options")
        .accessibilityLabel(model.scope == .home ? "Direct Message Options" : "Server Options")
        .confirmationDialog("Leave this server?", isPresented: $confirmingLeave, titleVisibility: .visible) {
            if case .guild(let id) = model.scope {
                Button("Leave Server", role: .destructive) {
                    Task { await model.leaveGuild(id) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will stop receiving its messages. You can rejoin with an invite.")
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
