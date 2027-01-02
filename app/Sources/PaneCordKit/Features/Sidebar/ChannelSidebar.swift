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
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                switch model.scope {
                case .home: DirectMessageList()
                case .guild(let id): ChannelList(guildID: id)
                }
                VoiceConnectionPanel()
                UserPanel().padding(8)
            }
            // The split view sizes this column's minimum height from a zero-width proposal.
            // Measured that narrow, the call panel's wrapping text stacks one glyph per line
            // and the column grows far past the window. Never measure narrower than the
            // column can actually be, so the list above gives up its height instead.
            .frame(minWidth: LayoutMetrics.sidebarMinWidth - LayoutMetrics.railWidth - 1)
        }
        .coordinateSpace(.named(RailTooltipModel.coordinateSpace))
        .overlay { RailTooltipOverlay(tooltip: tooltip) }
        .environment(tooltip)
        .surface(.sidebar)
    }
}

struct ChannelList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var guildID: Snowflake

    /// Changes when a channel moves, so rows glide to their new slot instead of jumping.
    private func layoutSignature(_ sections: [(category: Channel?, channels: [Channel])]) -> [Snowflake] {
        model.channelList.favourites + sections.flatMap { section in
            [section.category?.id ?? 0] + section.channels.flatMap { [$0.id, $0.parentID ?? 0] }
        }
    }

    var body: some View {
        let metrics = DensityMetrics(model.appearance.density)
        // Built once per body pass; the animation signature derives from the same result.
        let sections = model.sidebarSections(guild: guildID)
        let selectedID = model.selectedChannelID
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    let favourites = model.favouriteChannels(guild: guildID)
                    let favouriteIDs = Set(favourites.map(\.id))
                    if !favourites.isEmpty {
                        SidebarHeading(title: LocalizedString.string("sidebar.favourites"))
                        ForEach(favourites) { channel in
                            ChannelRow(channel: channel, isSelected: channel.id == selectedID, height: metrics.sidebarRow, reorderable: false)
                        }
                    }
                    // A category whose channels are all among the favourites has nothing left to head.
                    ForEach(sections.filter { $0.channels.isEmpty || !$0.channels.allSatisfy { favouriteIDs.contains($0.id) } }, id: \.category?.id) { section in
                        if let category = section.category {
                            CategoryHeader(category: category, collapsed: model.collapsedCategories.contains(category.id))
                        }
                        let collapsed = section.category.map { model.collapsedCategories.contains($0.id) } ?? false
                        ForEach(section.channels.filter { !favouriteIDs.contains($0.id) && (!collapsed || $0.id == selectedID || $0.hasUnread) }) { channel in
                            ChannelRow(channel: channel, isSelected: channel.id == selectedID, height: metrics.sidebarRow)
                            if let status = channel.voiceStatus {
                                VoiceStatusLine(status: status)
                            }
                        }
                        ChannelEndDropZone(guild: guildID, category: section.category?.id)
                    }
                }
                .animation(reduceMotion ? nil : .paneStandard, value: layoutSignature(sections))
                // Another server is another list: switching must not animate the rows across.
                .id(guildID)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
        }
    }
}

/// A sidebar section title that is not a category, so it cannot be collapsed.
private struct SidebarHeading: View {
    var title: String
    var body: some View {
        Text(title.uppercased())
            .font(.subheadline.weight(.semibold))
            .tracking(0.4)
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            .padding(.top, 16)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct CategoryHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var category: Channel
    var collapsed: Bool

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .paneStandard) { model.toggleCategory(category.id) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .imageScale(.small)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                Text(category.name.uppercased())
                    .font(.subheadline.weight(.semibold))
                    .tracking(0.4)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
            .padding(.top, 16)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .channelReorder(category, onChannel: .endOf(category: category.id), onCategory: .before(category.id))
        .contextMenu { CategoryMenuItems(model: model, category: category) }
        .accessibilityLabel(LocalizedString.string(collapsed ? "sidebar.category.collapsed" : "sidebar.category.expanded", category.name))
    }
}

struct SidebarRowChrome: ViewModifier {
    var selected: Bool
    var height: CGFloat
    /// Set while the pointer is over something that covers the row.
    var covered = false
    @State private var hovering = false
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(height: height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous)
                    .fill(selected ? AnyShapeStyle(model.appearance.accent.selectionFill) : AnyShapeStyle(.primary.opacity(hovering || covered ? 0.07 : 0)))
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
            .font(.subheadline)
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
        var parts = [channel.name, LocalizedString.string("sidebar.channel.spoken.\(channel.kind.rawValue)")]
        if channel.isPrivate { parts.append(LocalizedString.string("sidebar.channel.private")) }
        if channel.hasUnread { parts.append(LocalizedString.string("sidebar.channel.unread")) }
        if channel.mentionCount > 0 {
            parts.append(channel.mentionCount == 1
                         ? LocalizedString.string("sidebar.channel.mention.one")
                         : LocalizedString.string("sidebar.channel.mention.other", channel.mentionCount))
        }
        return parts.joined(separator: ", ")
    }
}

/// A channel's symbol, with a small lock cut into its corner when the channel is private.
struct ChannelIcon: View {
    var kind: ChannelKind
    var isPrivate: Bool

    var body: some View {
        if isPrivate {
            Image(systemName: kind.symbol)
                .mask {
                    Rectangle()
                        .padding(-4)
                        .overlay(alignment: .topTrailing) {
                            RoundedRectangle(cornerRadius: 3).frame(width: 9.5, height: 10.5)
                                .offset(x: 4.5, y: -3.5)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "lock.fill").font(.system(size: 7.5, weight: .bold)).offset(x: 3.5, y: -2.5)
                }
        } else {
            Image(systemName: kind.symbol)
        }
    }
}

private struct ChannelRow: View {
    @Environment(AppModel.self) private var model
    var channel: Channel
    /// Passed in so a selection change redraws only the two affected rows.
    var isSelected: Bool
    var height: CGFloat
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// False for the copy under Favourites, where dragging would move the real channel.
    var reorderable = true

    var body: some View {
        let selected = isSelected
        let muted = model.notificationChoice(guild: channel.guildID, channel: channel.id).isMuted()
        let unread = channel.hasUnread && !muted
        let emphasized = selected || unread
        Button {
            if channel.kind == .voice {
                model.voice.requestJoin(guild: channel.guildID, channel: channel.id, name: channel.name,
                                     startTime: channel.voiceStartTime)
                return
            }
            guard channel.kind.isMessageable || channel.kind.holdsPosts else { return }
            Task { await model.select(channel: channel.id) }
        } label: {
            HStack(spacing: 8) {
                ChannelIcon(kind: channel.kind, isPrivate: channel.isPrivate)
                    .font(.body.weight(.medium))
                    .frame(width: 18)
                    .foregroundStyle(emphasized ? .primary : .secondary)
                Text(channel.name)
                    .font(Typography.shared.style.label(.body.weight(emphasized ? .semibold : .regular),
                                                        size: 13, weight: emphasized ? .semibold : .regular))
                    .foregroundStyle(emphasized ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let start = channel.voiceStartTime {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(VoiceCallDuration.clock(since: start, now: context.date))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityLabel(LocalizedString.string("sidebar.channel.callDuration",
                                                                       VoiceCallDuration.clock(since: start, now: context.date)))
                    }
                }
                if !channel.liveStreams.isEmpty { LiveStreamBadge(streams: channel.liveStreams).transition(.opacity) }
                if channel.mentionCount > 0 { MentionBadge(count: channel.mentionCount).transition(.paneBadge) }
            }
            .modifier(SidebarRowChrome(selected: selected, height: height, covered: hovering))
            .overlay(alignment: .leading) {
                if unread && !selected {
                    Capsule().fill(.primary).frame(width: 4, height: 8).offset(x: -10)
                }
            }
            .opacity(muted && !selected ? 0.5 : 1)
        }
        .buttonStyle(.plainHand)
        .channelReorder(channel, onChannel: .before(channel.id), onCategory: .before(channel.id), enabled: reorderable)
        .contextMenu { ChannelMenuItems(model: model, channel: channel) }
        .accessibilityLabel(ChannelAnnouncement.text(for: channel))
        .accessibilityHint(channel.kind == .voice ? LocalizedString.string("a11y.channel.joinVoice") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay(alignment: .trailing) {
            // A voice row joins the call; its text chat opens from here without joining.
            if channel.kind == .voice, hovering || selected {
                Button { Task { await model.open(channel: channel.id) } } label: {
                    Image(systemName: "bubble.left.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(.regularMaterial, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plainHand)
                .padding(.trailing, 6)
                .help(LocalizedString.string("voice.chat.open"))
                .accessibilityLabel(LocalizedString.string("voice.chat.open"))
                .transition(.opacity)
            }
        }
        // Around the button too: over it the pointer is no longer over the row it covers, and a
        // button that hides then would come and go under the pointer.
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .animation(reduceMotion ? nil : .paneStandard, value: channel.liveStreams.isEmpty)
        .paneMotion(value: channel.mentionCount, duration: 0.15)
    }
}

struct DirectMessageList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var requestsExpanded = false
    @State private var composing = false

    var body: some View {
        let metrics = DensityMetrics(model.appearance.density)
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    PulseSidebarRow(height: metrics.sidebarRow)
                    Button { Task { await model.selectFriends() } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "person.2")
                                .font(.body.weight(.medium))
                                .frame(width: 18)
                                .foregroundStyle(model.showingFriends ? .primary : .secondary)
                            Text(LocalizedString.string("sidebar.dm.friends"))
                                .font(Typography.shared.style.label(.body.weight(model.showingFriends ? .semibold : .regular),
                                                                    size: 13, weight: model.showingFriends ? .semibold : .regular))
                                .foregroundStyle(model.showingFriends ? .primary : .secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(SidebarRowChrome(selected: model.showingFriends, height: metrics.sidebarRow))
                    }
                    .buttonStyle(.plainHand)
                    .accessibilityAddTraits(model.showingFriends ? .isSelected : [])
                    Button { composing = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "square.and.pencil")
                                .font(.body.weight(.medium))
                                .frame(width: 18)
                                .foregroundStyle(.secondary)
                            Text(LocalizedString.string("sidebar.title.newMessage"))
                                .font(Typography.shared.style.label(.body, size: 13, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(SidebarRowChrome(selected: false, height: metrics.sidebarRow))
                    }
                    .buttonStyle(.plainHand)
                    let conversations = model.favouriteAndOtherConversations
                    if !conversations.favourites.isEmpty {
                        SidebarHeading(title: LocalizedString.string("sidebar.favourites"))
                        ForEach(conversations.favourites) { row($0) }
                        SidebarHeading(title: LocalizedString.string("sidebar.dm.heading"))
                    } else if !conversations.others.isEmpty {
                        Rectangle()
                            .fill(.primary.opacity(0.08))
                            .frame(height: 1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                    }
                    ForEach(conversations.others) { row($0) }
                    if !model.messageRequests.isEmpty {
                        MessageRequestSection(expanded: $requestsExpanded)
                    }
                }
                .animation(reduceMotion ? nil : .paneStandard, value: model.channelList.favourites)
                .padding(.top, 4)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
        }
        .sheet(isPresented: $composing) { NewGroupDMView() }
    }

    @ViewBuilder private func row(_ dm: PrivateChannel) -> some View {
        let selected = model.selectedChannelID == dm.id
        let call = model.privateCallStatus(dm.id)
        let muted = model.notificationChoice(guild: 0, channel: dm.id).isMuted()
        Button { Task { await model.select(channel: dm.id) } } label: {
            HStack(spacing: 8) {
                PrivateChannelAvatar(channel: dm, size: LayoutMetrics.sidebarAvatar, showsStatus: true)
                VStack(alignment: .leading, spacing: 2) {
                    PrivateChannelName(channel: dm)
                        .font(Typography.shared.style.label(
                            .body.weight(dm.hasUnread || selected ? .semibold : .regular),
                            size: 13, weight: dm.hasUnread || selected ? .semibold : .regular))
                        .lineLimit(1)
                    let subtitle = call?.label
                        ?? (dm.isGroup
                            ? LocalizedString.string("sidebar.dm.memberCount", dm.recipients.count + 1)
                            : dm.recipients.first?.activityLine ?? dm.recipients.first?.status.label ?? "")
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if muted {
                    Image(systemName: "bell.slash.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(LocalizedString.string("menu.muted"))
                }
                if let call {
                    Image(systemName: "phone.fill")
                        .font(.subheadline)
                        .foregroundStyle(call.color)
                        .accessibilityHidden(true)
                }
                if dm.mentionCount > 0 { MentionBadge(count: dm.mentionCount).transition(.paneBadge) }
            }
            .modifier(SidebarRowChrome(selected: selected, height: LayoutMetrics.sidebarRow))
            .opacity(muted && !selected ? 0.55 : 1)
        }
        .buttonStyle(.plainHand)
        .paneMotion(value: dm.mentionCount, duration: 0.15)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { ConversationMenuItems(model: model, conversation: dm) }
    }

    /// What the row says instead of a status line while a call is live. An unavailable call
    /// is one Discord cannot describe, so it says so rather than pretending nobody is there.
    static func callSubtitle(_ call: DiscordCall, incoming: Bool = true) -> String {
        PrivateCallStatus(call: call, incoming: incoming).label
    }
}

struct PrivateChannelName: View {
    let channel: PrivateChannel
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        StyledName(text: nickname ?? channel.displayName,
                   style: channel.isGroup ? nil : channel.recipients.first?.shownNameStyle)
    }

    private var nickname: String? {
        channel.isGroup ? nil : channel.recipients.first.flatMap { model?.friendNickname(for: $0.id) }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var expanded: Bool

    var body: some View {
        Group {
            Button {
                withAnimation(reduceMotion ? nil : .paneStandard) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .imageScale(.small)
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                    Text(LocalizedString.string("sidebar.dm.requestsSection"))
                        .font(.subheadline.weight(.semibold))
                        .tracking(0.4)
                    Spacer()
                    Text("\(model.messageRequests.count)")
                        .contentTransition(.numericText())
                        .paneMotion(value: model.messageRequests.count, duration: 0.15)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
                .padding(.top, 16)
                .padding(.bottom, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainHand)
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
                                Text(dm.displayName).font(.body.weight(selected ? .semibold : .regular)).lineLimit(1)
                                if let preview = model.requestPreviews[dm.id], !preview.isEmpty {
                                    Text(preview)
                                        .font(.subheadline).foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                        }
                        .modifier(SidebarRowChrome(selected: selected, height: LayoutMetrics.sidebarRow))
                    }
                    .buttonStyle(.plainHand)
                    .transition(.opacity)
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
    @Environment(\.accountSession) private var accountSession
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
                        OwnAvatar(user: me)
                            .layoutPriority(1)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            StyledName(text: me.displayName, style: me.shownNameStyle)
                                .font(.headline)
                                .lineLimit(1)
                            Text(me.activityLine ?? me.status.label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plainHand)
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
            HStack(spacing: 1) {
                let controls = model.callControlAccessibility
                let micOff = controls.mic.isSelected || (model.isInVoice && !controls.mic.isLive)
                PanelButton(symbol: micOff ? "mic.slash.fill" : "mic.fill",
                            active: controls.mic.isSelected, help: controls.mic.label) { model.toggleMute() }
                    .disabled(!model.canToggleVoiceMute)
                    .accessibilityValue(controls.mic.value)
                PanelButton(symbol: controls.headphones.isSelected ? "headphones.slash" : "headphones", active: controls.headphones.isSelected,
                            help: controls.headphones.label) { model.toggleDeafen() }
                    .disabled(!model.isInVoice)
                    .accessibilityValue(controls.headphones.value)
                PanelButton(symbol: "gearshape.fill", active: false, help: LocalizedString.string("sidebar.panel.settings")) { SettingsWindow.shared.show() }
            }
            .fixedSize()
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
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
            if let accountSession {
                Divider()
                AccountSwitcherSection(session: accountSession) { showingStatusMenu = false }
            }
        }
        .buttonStyle(.borderless).handPointer()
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

/// The own avatar with the same speaking ring as the own row of the call card. A view of its
/// own, so that talking redraws nothing else in the panel.
private struct OwnAvatar: View {
    @Environment(AppModel.self) private var model
    let user: User

    var body: some View {
        let speaking = model.voice.participants.contains { $0.user == user.id && $0.speaking }
        AvatarView(user: user, size: LayoutMetrics.sidebarAvatar, showsStatus: true, statusRing: .clear, isSpeaking: speaking)
            .voiceMotion(value: speaking, duration: 0.12)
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
                .frame(width: 26, height: 26)
                .background(Circle().fill(.primary.opacity(hovering ? 0.1 : 0)))
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plainHand)
        // The 26pt frame is the hit target; without it on the button itself the
        // accessibility frame collapses to the symbol glyph alone.
        .frame(width: 26, height: 26)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
