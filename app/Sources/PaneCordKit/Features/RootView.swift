import AppKit
import SwiftUI

public struct RootView: View {
    /// Wraps the guild id so `.sheet(item:)` can key on it.
    private struct ScreeningPromptTarget: Identifiable {
        let id: Snowflake
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var splitVisibility: NavigationSplitViewVisibility = .automatic
    @State private var isSearchFocused = false
    @State private var isSearchExpanded = false
    @State private var showingNotifications = false
    @State private var showingInbox = false
    @State private var showingPins = false
    @State private var showingThreads = false
    private let connectionStatus: String?

    public init(connectionStatus: String? = nil) {
        self.connectionStatus = connectionStatus
    }

    public var body: some View {
        @Bindable var model = model
        @Bindable var search = model.search
        let palette = model.appearance.communityTheme?.palette(for: scheme, contrast: contrast)
        NavigationSplitView(columnVisibility: $splitVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 300, ideal: 316, max: 420)
        } detail: {
            VStack(spacing: 0) {
                channelTitlebar
                    .frame(height: 52)
                    .padding(.leading, channelTitlebarLeadingInset)
                    .padding(.trailing, LayoutMetrics.columnInset)
                    .background { SurfaceVeil(level: .content) }
                Divider()
                connectionBanners
                ChatView()
            }
            // Use the transparent window titlebar. Chat still starts below the header in the stack.
            .ignoresSafeArea(.container, edges: .top)
            .inspector(isPresented: inspectorBinding) {
                // One column for both panels: swapping members ↔ search keeps its width,
                // so the chat column (and the AppKit message list) never re-lays out.
                ZStack {
                    if search.isPanelVisible {
                        MessageSearchPanel().transition(.opacity)
                    } else {
                        MemberListView().transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .surface(.panel)
                .inspectorColumnWidth(min: 230, ideal: 300, max: 440)
            }
        }
        .environment(\.backgroundStylePreference, model.appearance.background)
        .environment(\.openURL, ExternalURLRouter.shared.action())
        .onChange(of: search.text) { _, text in
            if text.isEmpty {
                if search.isPanelVisible { withAnimation(panelAnimation) { search.close() } }
                if isSearchExpanded { collapseSearch() }
            }
        }
        .onChange(of: search.isPanelVisible) { _, visible in
            if !visible && !isSearchFocused { withAnimation(searchAnimation) { isSearchExpanded = false } }
        }
        .onChange(of: model.messageSearchScope) { _, _ in
            if search.isPanelVisible { withAnimation(panelAnimation) { search.close() } }
        }
        .onExitCommand {
            if isSearchExpanded || search.isPanelVisible { collapseSearch() }
        }
        .task {
            NotificationService.shared.onAction = { intent in
                Task { @MainActor in await model.performNotificationAction(intent) }
            }
        }
        .onDisappear { NotificationService.shared.onAction = nil }
        .onChange(of: search.focusRequest) { expandSearch() }
        .onChange(of: isSearchFocused) { _, focused in
            // Keep the query and results when focus moves to the conversation.
            if !focused && !(search.isPanelVisible && !search.text.isEmpty) {
                withAnimation(searchAnimation) { isSearchExpanded = false }
            }
        }
        .overlay(alignment: .topTrailing) {
            IncomingCallOverlay()
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        // Behind-window material for the whole window (sidebar shows it through its glass).
        .background { WindowBackground(style: model.appearance.background) }
        .background {
            // The glass background already configures the native titlebar while attaching.
            if model.appearance.background == .opaque {
                FullSizeTitlebarHost()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .environment(\.communityThemePalette, palette)
        .sheet(isPresented: $model.isQuickSwitcherPresented) { QuickSwitcher() }
        .sheet(item: Binding(
            get: { model.screeningPromptGuild.map(ScreeningPromptTarget.init) },
            set: { if $0 == nil { model.dismissScreeningPrompt() } }
        )) { target in
            MembershipScreeningPrompt(guild: target.id)
        }
        .tint(model.appearance.accent.tint(palette: palette, scheme: scheme))
        .task {
            await model.bootstrap()
            // Screenshot hook: `-PaneCordDebugSearch "query"` runs a message search after launch.
            if MockDebugHooks.enabled, let query = UserDefaults.standard.string(forKey: "PaneCordDebugSearch") {
                try? await Task.sleep(for: .seconds(1))
                model.search.text = query
                runSearch()
            }
        }
        .frame(minWidth: 940, minHeight: 600)
    }

    @ViewBuilder private var connectionBanners: some View {
        if let connectionStatus {
            Text(connectionStatus).font(.callout).frame(maxWidth: .infinity)
                .padding(8).background(.bar)
        }
        if let error = model.loadError {
            GlassStatusBanner(message: error, isRetryDisabled: model.isBootstrapping) {
                Task { await model.retryNavigation() }
            }
        } else if let error = model.deepLinkError {
            GlassStatusBanner(message: error, retryTitle: LocalizedString.string("deeplink.dismiss")) {
                model.dismissDeepLinkError()
            }
        }
    }

    private var channelTitlebarLeadingInset: CGFloat {
        // When the sidebar is hidden, the native titlebar controls sit over the detail column.
        splitVisibility == .detailOnly
            ? LayoutMetrics.trafficLightsInset + LayoutMetrics.sidebarToggleInset
            : LayoutMetrics.columnInset
    }

    private var channelTitlebar: some View {
        GeometryReader { geometry in
            HStack(spacing: 8) {
                ChannelHeader()
                    .layoutPriority(1)
                Spacer(minLength: 0)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                    .allowsWindowActivationEvents(true)
                channelActions(searchWidth: max(94, min(220, geometry.size.width - 350)))
                    .layoutPriority(2)
            }
            .frame(height: geometry.size.height)
        }
    }

    private func channelActions(searchWidth: CGFloat) -> some View {
        @Bindable var search = model.search
        return HStack(spacing: 12) {
            if let dm = model.selectedPrivateChannel, !model.isMessageRequest(dm.id) {
                ConversationCallButton(channel: dm)
                    .buttonStyle(.borderless)
                    .font(.system(size: 16))
            }
            channelToolbarButton("chat.inbox.title", systemImage: "tray") { showingInbox = true }
                .help(model.inbox.unreadCount > 0 ? "Inbox (\(model.inbox.unreadCount) unread mentions)" : "Inbox")
                .overlay(alignment: .topTrailing) {
                    if model.inbox.unreadCount > 0 {
                        MentionBadge(count: model.inbox.unreadCount).offset(x: 8, y: -6)
                    }
                }
                .popover(isPresented: $showingInbox, arrowEdge: .bottom) { MentionInboxView() }
            channelToolbarButton("chat.threads.title", systemImage: "number.square") { showingThreads = true }
                .disabled(model.selectedChannel == nil || model.selectedChannel?.parentID.flatMap { parent in model.channelsByGuild[model.selectedChannel!.guildID]?.first { $0.id == parent && $0.kind != .category } } != nil)
                .popover(isPresented: $showingThreads, arrowEdge: .bottom) {
                    if let channel = model.selectedChannel {
                        ThreadsView(guild: channel.guildID, parent: channel.id, service: model.service, isPresented: $showingThreads).id(channel.id)
                    }
                }
            channelToolbarButton("root.notifications", systemImage: "bell") { showingNotifications = true }
                .disabled(model.selectedChannel == nil)
                .help(model.selectedChannel == nil ? "Notifications are available for server channels only" : "Channel notification settings")
                .popover(isPresented: $showingNotifications, arrowEdge: .bottom) {
                    if let channel = model.selectedChannel {
                        ChannelNotificationsView(guild: channel.guildID, channel: channel.id, service: model.service)
                            .id(channel.id)
                    }
                }
            channelToolbarButton("chat.pins.title", systemImage: "pin") { showingPins = true }
                .disabled(model.selectedChannelID == nil || model.selectedChannel?.kind == .forum)
                .popover(isPresented: $showingPins, arrowEdge: .bottom) {
                    if let channel = model.selectedChannelID {
                        PinnedMessagesView(channel: channel)
                            .id(channel)
                    }
                }
            channelToolbarButton("root.memberList", systemImage: "person.2") {
                withAnimation(panelAnimation) {
                    if search.isPanelVisible {
                        search.close()
                        model.isMemberListVisible = true
                    } else {
                        model.isMemberListVisible.toggle()
                    }
                }
            }
            .disabled(model.showingFriends)
            .help(LocalizedString.string("root.showMemberList"))
            HStack(spacing: 0) {
                if isSearchExpanded {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        ToolbarSearchField(text: $search.text, focused: $isSearchFocused,
                                           prompt: model.messageSearchPrompt,
                                           submit: runSearch, escape: collapseSearch)
                    }
                    .frame(width: searchWidth)
                    .transition(.opacity)
                    .popover(isPresented: Binding(
                        get: { isSearchFocused && !searchSuggestions.isEmpty },
                        set: { _ in }
                    ), arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(searchSuggestions) { suggestion in
                                Button {
                                    search.text = suggestion.completion
                                    isSearchFocused = true
                                } label: {
                                    Label {
                                        Text("\(suggestion.title)  \(Text(suggestion.detail).foregroundStyle(.secondary))")
                                    } icon: { Image(systemName: suggestion.symbol) }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .padding(6)
                            }
                        }
                        .padding(6)
                        .frame(width: 240)
                    }
                } else {
                    channelToolbarButton("common.search", systemImage: "magnifyingglass") { expandSearch() }
                        .help(LocalizedString.string("root.searchHint"))
                        .accessibilityIdentifier("channel-toolbar-search")
                        .transition(.opacity)
                }
            }
            .animation(searchAnimation, value: isSearchExpanded)
        }
        .padding(.horizontal, 10)
        .frame(height: LayoutMetrics.titlebarControl)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("channel-toolbar-actions")
    }

    private func channelToolbarButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(LocalizedString.string(title), systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.system(size: 16))
    }

    private func expandSearch() {
        withAnimation(searchAnimation) { isSearchExpanded = true }
        isSearchFocused = true
    }

    private func collapseSearch() {
        isSearchFocused = false
        withAnimation(searchAnimation) { isSearchExpanded = false }
        model.search.text = ""
        withAnimation(panelAnimation) { model.search.close() }
    }

    private var searchAnimation: Animation? { reduceMotion ? nil : .smooth(duration: 0.22) }

    private var panelAnimation: Animation { .smooth(duration: 0.3) }

    /// The inspector shows while either panel is wanted; closing it (drag) dismisses both.
    private var inspectorBinding: Binding<Bool> {
        Binding {
            !model.showingFriends && (model.isMemberListVisible || model.search.isPanelVisible)
        } set: { visible in
            guard !visible, !model.showingFriends else { return }
            model.isMemberListVisible = false
            model.search.close()
        }
    }

    private var searchSuggestions: [SearchSuggestion] {
        guard isSearchFocused else { return [] }
        let channels: [String] = if case .guild(let id) = model.scope {
            (model.channelsByGuild[id] ?? []).filter(\.kind.isMessageable).map(\.name)
        } else { [] }
        let users = model.currentMembers.map(\.user)
        return SearchQuery.suggestions(for: model.search.text, users: users, channels: channels)
    }

    private func runSearch() {
        guard let scope = model.messageSearchScope else { return }
        var started = false
        withAnimation(panelAnimation) { started = model.search.begin(scope: scope) }
        if started { Task { await model.search.load() } }
    }

    private var title: String {
        if model.showingFriends { return "Friends" }
        if let channel = model.selectedChannel { return channel.name }
        if let dm = model.selectedPrivateChannel { return dm.displayName }
        return "PaneCord"
    }

    private var subtitle: String {
        if let channel = model.selectedChannel { return channel.topic ?? model.selectedGuild?.name ?? "" }
        if let dm = model.selectedPrivateChannel { return dm.isGroup ? "\(dm.recipients.count + 1) members" : dm.recipients.first?.status.label ?? "" }
        return ""
    }
}

private struct FullSizeTitlebarHost: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TitlebarView() }

    func updateNSView(_: NSView, context: Context) {}

    private final class TitlebarView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
        }
    }
}

private struct IncomingCallOverlay: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let call = model.incomingCallChannel
        ZStack {
            if let call {
                IncomingCallBanner(channel: call) {
                    Task { await model.answerCall(call.id) }
                } decline: {
                    Task { await model.declineCall(call.id) }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        // Answering also updates the sidebar and chat. Only the overlay should animate.
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: call?.id)
    }
}
