import SwiftUI

/// Sidebar column: guild rail + channel/DM list + user panel.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var tooltip = RailTooltipModel()

    var body: some View {
        HStack(spacing: 0) {
            GuildRail()
            Rectangle().fill(.primary.opacity(0.08)).frame(width: 1).padding(.vertical, 8)
            VStack(spacing: 0) {
                SidebarHeader()
                    .padding(.leading, 12)
                    .padding(.trailing, 8)
                    .padding(.top, 2)
                // Stays put across Home/server switches, so the column below never shifts it.
                SidebarFinderField()
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                switch model.scope {
                case .home: DirectMessageList()
                case .guild(let id): ChannelList(guildID: id)
                }
                VoiceConnectionPanel()
                UserPanel().padding(8)
            }
        }
        .coordinateSpace(.named(RailTooltipModel.coordinateSpace))
        .overlay { RailTooltipOverlay(tooltip: tooltip) }
        .environment(tooltip)
        .surface(.sidebar)
    }
}

/// "Find or start a conversation": opens the quick switcher (⌘K). A button styled as a glass
/// search capsule rather than a live text field, so focusing it can never shift the sidebar;
/// typing happens in the switcher.
struct SidebarFinderField: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.isQuickSwitcherPresented = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                Text(LocalizedString.string("sidebar.finder.placeholder"))
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                // The shortcut hint yields first when the column is narrow.
                ViewThatFits(in: .horizontal) {
                    Text("⌘K").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary).fixedSize()
                    Color.clear.frame(width: 0)
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .help(LocalizedString.string("sidebar.finder.help"))
        .accessibilityLabel(LocalizedString.string("sidebar.finder.placeholder"))
        .accessibilityHint(LocalizedString.string("sidebar.finder.hint"))
    }
}

struct ChannelList: View {
    @Environment(AppModel.self) private var model
    var guildID: Snowflake

    var body: some View {
        let metrics = DensityMetrics(model.appearance.density)
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(model.sidebarSections(guild: guildID), id: \.category?.id) { section in
                        if let category = section.category {
                            CategoryHeader(category: category, collapsed: model.collapsedCategories.contains(category.id))
                        }
                        let collapsed = section.category.map { model.collapsedCategories.contains($0.id) } ?? false
                        ForEach(section.channels.filter { !collapsed || $0.id == model.selectedChannelID || $0.hasUnread }) { channel in
                            ChannelRow(channel: channel, height: metrics.sidebarRow)
                            if let status = channel.voiceStatus {
                                VoiceStatusLine(status: status)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
        }
    }
}

private struct CategoryHeader: View {
    @Environment(AppModel.self) private var model
    var category: Channel
    var collapsed: Bool
    @State private var creating = false

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { model.toggleCategory(category.id) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .heavy))
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                Text(category.name.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.4)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            .padding(.top, 16)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(LocalizedString.string("sidebar.category.createChannel"), systemImage: "plus") { creating = true }
        }
        .sheet(isPresented: $creating) {
            ChannelEditView(mode: .create(guild: category.guildID, parent: category.id))
        }
        .accessibilityLabel(LocalizedString.string(collapsed ? "sidebar.category.collapsed" : "sidebar.category.expanded", category.name))
    }
}

struct SidebarRowChrome: ViewModifier {
    var selected: Bool
    var height: CGFloat
    @State private var hovering = false
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(height: height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous)
                    .fill(selected ? AnyShapeStyle(model.appearance.accent.selectionFill) : AnyShapeStyle(.primary.opacity(hovering ? 0.07 : 0)))
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// The line a voice channel shows under its name. Discord allows 500 characters and newlines;
/// the sidebar draws one line and truncates the rest.
private struct VoiceStatusLine: View {
    var status: String

    var body: some View {
        Text(status)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.leading, 34)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(LocalizedString.string("sidebar.voiceStatus.announcement", status))
    }
}

/// Spoken form of one channel row: name, kind, then unread and mention state.
enum ChannelAnnouncement {
    static func text(for channel: Channel) -> String {
        var parts = [channel.name, LocalizedString.string("sidebar.channel.kind", channel.kind.rawValue)]
        if channel.hasUnread { parts.append(LocalizedString.string("sidebar.channel.unread")) }
        if channel.mentionCount > 0 {
            parts.append(channel.mentionCount == 1
                         ? LocalizedString.string("sidebar.channel.mention.one")
                         : LocalizedString.string("sidebar.channel.mention.other", channel.mentionCount))
        }
        return parts.joined(separator: ", ")
    }
}

private struct ChannelRow: View {
    @Environment(AppModel.self) private var model
    var channel: Channel
    var height: CGFloat
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var bulkDeleting = false
    @State private var settingStatus = false

    var body: some View {
        let selected = model.selectedChannelID == channel.id
        let emphasized = selected || channel.hasUnread
        Button {
            if channel.kind == .voice {
                model.voice.join(guild: channel.guildID, channel: channel.id, name: channel.name,
                                     startTime: channel.voiceStartTime)
                return
            }
            guard channel.kind.isMessageable || channel.kind == .forum else { return }
            Task { await model.select(channel: channel.id) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: channel.kind.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(emphasized ? .primary : .secondary)
                Text(channel.name)
                    .font(.system(size: 13.5, weight: emphasized ? .semibold : .regular))
                    .foregroundStyle(emphasized ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let start = channel.voiceStartTime {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(VoiceCallDuration.clock(since: start, now: context.date))
                            .font(.system(size: 11, weight: .regular).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityLabel(LocalizedString.string("sidebar.channel.callDuration",
                                                                       VoiceCallDuration.clock(since: start, now: context.date)))
                    }
                }
                if channel.mentionCount > 0 { MentionBadge(count: channel.mentionCount) }
            }
            .modifier(SidebarRowChrome(selected: selected, height: height))
            .overlay(alignment: .leading) {
                if channel.hasUnread && !selected {
                    Capsule().fill(.primary).frame(width: 4, height: 8).offset(x: -10)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(LocalizedString.string("sidebar.channel.edit"), systemImage: "pencil") { editing = true }
            Button(LocalizedString.string("sidebar.voiceStatus.set"), systemImage: "text.bubble") { settingStatus = true }
                .disabled(channel.kind != .voice && channel.kind != .stage)
            Button(LocalizedString.string("sidebar.channel.bulkDelete"), systemImage: "trash.slash") { bulkDeleting = true }
                .disabled(!channel.kind.isMessageable)
            Button(LocalizedString.string("sidebar.common.deleteChannel"), systemImage: "trash", role: .destructive) {
                confirmingDelete = true
            }
            if model.developerMode {
                Divider()
                Button(LocalizedString.string("sidebar.channel.copyID"), systemImage: "number") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(channel.id), forType: .string)
                }
            }
        }
        .sheet(isPresented: $editing) {
            ChannelEditView(mode: .edit(channel))
        }
        .sheet(isPresented: $bulkDeleting) {
            BulkDeleteView(channel: channel)
        }
        .sheet(isPresented: $settingStatus) {
            VoiceStatusSheet(channel: channel)
        }
        .confirmationDialog(LocalizedString.string("sidebar.channel.deleteTitle", channel.name), isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button(LocalizedString.string("sidebar.common.deleteChannel"), role: .destructive) {
                Task { _ = await model.deleteChannel(channel) }
            }
            Button(LocalizedString.string("sidebar.common.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("sidebar.common.thisCannotBeUndone"))
        }
        .accessibilityLabel(ChannelAnnouncement.text(for: channel))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct DirectMessageList: View {
    @Environment(AppModel.self) private var model
    @State private var requestsExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    Button { Task { await model.selectFriends() } } label: {
                        Label(LocalizedString.string("sidebar.dm.friends"), systemImage: "person.2")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(SidebarRowChrome(selected: model.showingFriends, height: LayoutMetrics.sidebarRow))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.showingFriends ? .isSelected : [])
                    ForEach(model.acceptedPrivateChannels) { dm in
                        let selected = model.selectedChannelID == dm.id
                        let call = model.dmCall(channel: dm.id)
                        Button { Task { await model.select(channel: dm.id) } } label: {
                            HStack(spacing: 8) {
                                PrivateChannelAvatar(channel: dm, size: LayoutMetrics.sidebarAvatar, showsStatus: true)
                                VStack(alignment: .leading, spacing: 2) {
                                    PrivateChannelName(channel: dm)
                                        .font(.system(size: 13.5, weight: dm.hasUnread || selected ? .semibold : .regular))
                                        .lineLimit(1)
                                    let subtitle = call.map(Self.callSubtitle)
                                        ?? (dm.isGroup
                                            ? LocalizedString.string("sidebar.dm.memberCount", dm.recipients.count + 1)
                                            : dm.recipients.first?.activities.first ?? dm.recipients.first?.status.label ?? "")
                                    if !subtitle.isEmpty {
                                        Text(subtitle)
                                            .font(.system(size: 11)).foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                                if call != nil {
                                    Image(systemName: "phone.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.green)
                                        .accessibilityLabel(LocalizedString.string("sidebar.dm.callActive"))
                                }
                                if dm.mentionCount > 0 { MentionBadge(count: dm.mentionCount) }
                            }
                            .modifier(SidebarRowChrome(selected: selected, height: LayoutMetrics.sidebarRow))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .contextMenu {
                            if let call {
                                Button(LocalizedString.string("sidebar.dm.joinCall"), systemImage: "phone.arrow.up.right") {
                                    model.joinCall(dm.id)
                                }
                                .disabled(call.unavailable)
                            } else {
                                Button(LocalizedString.string("chat.header.startCall"), systemImage: "phone") {
                                    model.startPrivateCall(dm)
                                }
                            }
                        }
                    }
                    if !model.messageRequests.isEmpty {
                        MessageRequestSection(expanded: $requestsExpanded)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
    }

    /// What the row says instead of a status line while a call is live. An unavailable call
    /// is one Discord cannot describe, so it says so rather than pretending nobody is there.
    static func callSubtitle(_ call: DiscordCall) -> String {
        if call.unavailable { return LocalizedString.string("sidebar.dm.callUnavailable") }
        if !call.ringing.isEmpty { return LocalizedString.string("sidebar.dm.callIncoming") }
        return LocalizedString.string("sidebar.dm.callActive")
    }
}

struct PrivateChannelName: View {
    let channel: PrivateChannel

    var body: some View {
        StyledName(text: channel.displayName, style: channel.isGroup ? nil : channel.recipients.first?.nameStyle)
    }
}

struct PrivateChannelAvatar: View {
    let channel: PrivateChannel
    let size: CGFloat
    var showsStatus = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if channel.isGroup {
                groupAvatar
            } else if let user = channel.recipients.first {
                AvatarView(user: user, size: size, showsStatus: showsStatus)
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var groupAvatar: some View {
        ZStack {
            if channel.recipients.count >= 2 {
                AvatarView(user: channel.recipients[0], size: size * 0.62)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                AvatarView(user: channel.recipients[1], size: size * 0.62)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            } else {
                placeholder
            }
            if let url = channel.iconURL {
                RemoteImage(request: MediaRequest(url: url, maxPixel: min(512, max(24, Int(size * displayScale))), animated: false),
                            fill: true, placeholder: .clear)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
    }

    private var placeholder: some View {
        Circle().fill(.quaternary)
            .overlay {
                Image(systemName: "person.2.fill")
                    .font(.system(size: size * 0.39))
                    .foregroundStyle(.secondary)
            }
    }
}

/// Requests stay out of the DM list until they are accepted, so the section starts
/// collapsed and only reads their previews once it is opened.
private struct MessageRequestSection: View {
    @Environment(AppModel.self) private var model
    @Binding var expanded: Bool

    var body: some View {
        Group {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .heavy))
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                    Text(LocalizedString.string("sidebar.dm.requestsSection"))
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.4)
                    Spacer()
                    Text("\(model.messageRequests.count)")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
                .padding(.top, 16)
                .padding(.bottom, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LocalizedString.string(expanded ? "sidebar.dm.requestsExpanded" : "sidebar.dm.requestsCollapsed"))
            if expanded {
                ForEach(model.messageRequests) { dm in
                    let selected = model.selectedChannelID == dm.id
                    Button { Task { await model.select(channel: dm.id) } } label: {
                        HStack(spacing: 8) {
                            if let user = dm.recipients.first {
                                AvatarView(user: user, size: LayoutMetrics.sidebarAvatar, showsStatus: false, statusRing: .clear)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dm.displayName).font(.system(size: 13.5, weight: selected ? .semibold : .regular)).lineLimit(1)
                                if let preview = model.requestPreviews[dm.id], !preview.isEmpty {
                                    Text(preview)
                                        .font(.system(size: 11)).foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                        }
                        .modifier(SidebarRowChrome(selected: selected, height: LayoutMetrics.sidebarRow))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .task(id: expanded) {
            guard expanded else { return }
            await model.loadRequestPreviews()
        }
    }
}

/// Current user + voice toggles + settings. Sits inside the glass sidebar, so it uses a
/// subtle fill instead of a second glass layer (HIG: no glass on glass).
struct UserPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var showingStatusEditor = false
    @State private var showingStatusMenu = false
    @State private var customStatus = ""

    private static var statusOptions: [(String, PresenceStatus)] {
        [(LocalizedString.string("sidebar.panel.online"), .online), (LocalizedString.string("sidebar.panel.idle"), .idle),
         (LocalizedString.string("sidebar.panel.dnd"), .dnd), (LocalizedString.string("sidebar.panel.invisible"), .offline)]
    }

    var body: some View {
        HStack(spacing: 8) {
            if let me = model.currentUser {
                Button {
                    showingStatusMenu.toggle()
                } label: {
                    HStack(spacing: 8) {
                        AvatarView(user: me, size: LayoutMetrics.sidebarAvatar, showsStatus: true, statusRing: .clear)
                            .layoutPriority(1)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            StyledName(text: me.displayName, style: me.nameStyle)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Text(me.activities.first ?? me.status.label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(LocalizedString.string("sidebar.panel.setStatus"))
                .layoutPriority(1)
                .accessibilityLabel(me.displayName)
                .accessibilityValue(me.status.label)
                .accessibilityHint(LocalizedString.string("sidebar.panel.setStatus"))
                .popover(isPresented: $showingStatusMenu, arrowEdge: .bottom) {
                    statusMenu(for: me)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                PanelButton(symbol: model.micMuted ? "mic.slash.fill" : "mic.fill", active: model.micMuted,
                            help: LocalizedString.string(model.micMuted ? "sidebar.panel.unmute" : "sidebar.panel.mute")) { model.voice.setControls(muted: !model.micMuted, deafened: model.deafened) }.disabled(!model.voice.isActive)
                PanelButton(symbol: model.deafened ? "headphones.slash" : "headphones", active: model.deafened,
                            help: LocalizedString.string(model.deafened ? "sidebar.panel.undeafen" : "sidebar.panel.deafen")) { model.voice.setControls(muted: model.micMuted, deafened: !model.deafened) }.disabled(!model.voice.isActive)
                PanelButton(symbol: "gearshape.fill", active: false, help: LocalizedString.string("sidebar.panel.settings")) { openSettings() }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        // Same single-line height as the chat composer (LayoutMetrics.bottomBarHeight).
        .frame(height: LayoutMetrics.bottomBarHeight)
        .background(Capsule(style: .continuous).fill(.primary.opacity(0.07)))
        .overlay(Capsule(style: .continuous).strokeBorder(.primary.opacity(0.06), lineWidth: 0.5))
        .sheet(isPresented: $showingStatusEditor) {
            VStack(alignment: .leading, spacing: 12) {
                Text(LocalizedString.string("sidebar.panel.customStatusTitle")).font(.headline)
                TextField(LocalizedString.string("sidebar.panel.customStatusField"), text: $customStatus)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveCustomStatus)
                HStack {
                    Spacer()
                    Button(LocalizedString.string("sidebar.common.cancel")) { showingStatusEditor = false }.keyboardShortcut(.cancelAction)
                    Button(LocalizedString.string("sidebar.common.save")) { saveCustomStatus() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(18)
            .frame(width: 340)
        }
    }

    private func statusMenu(for me: User) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Self.statusOptions, id: \.1) { title, status in
                Button(title) {
                    showingStatusMenu = false
                    Task { await model.setPresence(status, customStatus: nil) }
                }
            }
            Divider()
            Button(LocalizedString.string("sidebar.panel.setCustomStatus")) {
                customStatus = me.customStatusText ?? ""
                showingStatusMenu = false
                showingStatusEditor = true
            }
            Button(LocalizedString.string("sidebar.panel.clearCustomStatus")) {
                showingStatusMenu = false
                Task { await model.setPresence(me.status, customStatus: nil) }
            }
        }
        .buttonStyle(.borderless)
        .padding(12)
    }

    private func saveCustomStatus() {
        let value = customStatus.trimmingCharacters(in: .whitespacesAndNewlines)
        showingStatusEditor = false
        Task {
            await model.setPresence(model.currentUser?.status ?? .online,
                                    customStatus: value.isEmpty ? nil : value)
        }
    }
}

private struct PanelButton: View {
    var symbol: String
    var active: Bool
    var help: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Color.red : Color.primary.opacity(0.8))
                .frame(width: LayoutMetrics.control, height: LayoutMetrics.control)
                .background(Circle().fill(.primary.opacity(hovering ? 0.1 : 0)))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
