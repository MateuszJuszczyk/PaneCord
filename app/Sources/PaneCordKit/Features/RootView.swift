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
    /// The trailing panel (members or search results) as drawn, which lags `wantsPanel` while it slides out.
    @State private var panelShown = false
    /// Width the chat column leaves free for the panel. It changes in one step, never per frame,
    /// so the message table re-lays out once instead of on every frame of the slide.
    @State private var panelReserve: CGFloat = 0
    @AppStorage("memberPanelWidth") private var panelWidth: Double = 300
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
                connectionBanners
                ChatView()
            }
            .padding(.trailing, panelReserve)
            // One continuous reading surface under both chat and the reserved panel slot,
            // so sliding the trailing panel out never exposes raw behind-window wallpaper.
            .surface(.content)
            .overlay(alignment: .trailing) {
                if panelShown { trailingPanel.transition(.move(edge: .trailing)) }
            }
            .onAppear {
                panelShown = wantsPanel
                panelReserve = wantsPanel ? panelWidth : 0
            }
            .onChange(of: wantsPanel) { _, wants in setPanel(wants) }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if let dm = model.selectedPrivateChannel, !model.isMessageRequest(dm.id) {
                        ConversationCallButton(channel: dm)
                    }
                    ChannelActionsMenu(
                        canShowThreads: model.selectedChannel != nil && model.selectedChannel?.parentID.flatMap { parent in model.channelsByGuild[model.selectedChannel!.guildID]?.first { $0.id == parent && $0.kind != .category } } == nil,
                        onShowThreads: { showingThreads = true },
                        onShowNotifications: { showingNotifications = true }
                    )
                    .popover(isPresented: $showingThreads, arrowEdge: .bottom) {
                        if let channel = model.selectedChannel {
                            ThreadsView(guild: channel.guildID, parent: channel.id, service: model.service, isPresented: $showingThreads).id(channel.id)
                        }
                    }
                    .popover(isPresented: $showingNotifications, arrowEdge: .bottom) {
                        if let channel = model.selectedChannel {
                            ChannelNotificationsView(guild: channel.guildID, channel: channel.id, service: model.service)
                                .id(channel.id)
                        }
                    }
                    Button(LocalizedString.string("chat.pins.title"), systemImage: "pin") { showingPins = true }
                        .help(LocalizedString.string("chat.pins.title"))
                        .disabled(model.selectedChannelID == nil || model.selectedChannel?.kind == .forum)
                        .popover(isPresented: $showingPins, arrowEdge: .bottom) {
                            if let channel = model.selectedChannelID {
                                PinnedMessagesView(channel: channel)
                                    .id(channel)
                            }
                        }
                    Button {
                        showingInbox = true
                    } label: {
                        Image(systemName: "tray")
                            .overlay(alignment: .topTrailing) {
                                if model.inbox.unreadCount > 0 {
                                    MentionBadge(count: model.inbox.unreadCount)
                                        .scaleEffect(0.85, anchor: .topTrailing)
                                        .offset(x: 6, y: -5)
                                        .allowsHitTesting(false)
                                }
                            }
                            .accessibilityLabel(LocalizedString.string("chat.inbox.title"))
                    }
                    .help(model.inbox.unreadCount > 0 ? LocalizedString.string("root.inboxUnread", model.inbox.unreadCount) : LocalizedString.string("chat.inbox.title"))
                    .popover(isPresented: $showingInbox, arrowEdge: .bottom) { MentionInboxView() }
                }
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(LocalizedString.string("root.memberList"), systemImage: "person.2") {
                        withAnimation(panelAnimation) { model.toggleMemberList() }
                    }
                    .disabled(model.showingFriends)
                    .help(LocalizedString.string("root.showMemberList"))
                    channelSearchToolbarItem
                }
            }
        }
        .environment(\.backgroundStylePreference, model.appearance.background)
        .environment(\.windowTransparencyPreference, model.appearance.transparency)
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

    @ViewBuilder private var channelSearchToolbarItem: some View {
        @Bindable var search = model.search
        HStack(spacing: 0) {
            if isSearchExpanded {
                HStack(spacing: 6) {
                    ToolbarSearchField(text: $search.text, focused: $isSearchFocused,
                                       prompt: model.messageSearchPrompt,
                                       submit: runSearch, escape: collapseSearch)
                }
                .frame(width: 200)
                .padding(.horizontal, 8)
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
                Button(LocalizedString.string("common.search"), systemImage: "magnifyingglass") { expandSearch() }
                    .help(LocalizedString.string("root.searchHint"))
                    .accessibilityIdentifier("channel-toolbar-search")
                    .transition(.opacity)
            }
        }
        .animation(searchAnimation, value: isSearchExpanded)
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

    /// The trailing panel shows while either the member list or search results are wanted.
    private var wantsPanel: Bool {
        !model.showingFriends && (model.isMemberListVisible || model.search.isPanelVisible)
    }

    /// Show: the chat narrows in one layout pass, then the panel slides in over the freed space.
    /// Hide: the panel slides out, then the chat widens once. Only the panel moves during the
    /// animation, which the compositor does at the display's full refresh rate.
    private func setPanel(_ wants: Bool) {
        var instant = Transaction()
        instant.disablesAnimations = true
        if wants {
            withTransaction(instant) { panelReserve = panelWidth }
            withAnimation(panelSlide) { panelShown = true }
        } else {
            withAnimation(panelSlide, completionCriteria: .logicallyComplete) { panelShown = false } completion: {
                guard !wantsPanel else { return }
                withTransaction(instant) { panelReserve = 0 }
            }
        }
    }

    private var panelSlide: Animation? { reduceMotion ? nil : .smooth(duration: 0.28) }

    /// One column for both panels: swapping members ↔ search keeps its width,
    /// so the chat column (and the AppKit message list) never re-lays out.
    private var trailingPanel: some View {
        ZStack {
            if model.search.isPanelVisible {
                MessageSearchPanel().transition(.opacity)
            } else {
                MemberListView().transition(.opacity)
            }
        }
        .frame(width: panelWidth)
        .frame(maxHeight: .infinity)
        .surface(.panel)
        .overlay(alignment: .leading) { PanelResizeHandle(width: $panelWidth, reserve: $panelReserve) }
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
        if model.showingFriends { return LocalizedString.string("friends.title") }
        if let channel = model.selectedChannel {
            switch channel.kind {
            case .text, .announcement, .forum: return "# \(channel.name)"
            default: return channel.name
            }
        }
        if let dm = model.selectedPrivateChannel { return dm.displayName }
        return "PaneCord"
    }

    private var subtitle: String {
        if let channel = model.selectedChannel { return channel.topic ?? model.selectedGuild?.name ?? "" }
        if let dm = model.selectedPrivateChannel { return dm.isGroup ? LocalizedString.string("chat.header.memberCount", dm.recipients.count + 1) : dm.recipients.first?.status.label ?? "" }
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


/// The panel's leading edge: a hairline that resizes the panel when dragged, like a split view divider.
private struct PanelResizeHandle: View {
    @Binding var width: Double
    @Binding var reserve: CGFloat
    @State private var dragStart: Double?

    var body: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .ignoresSafeArea()
            .overlay {
                Color.clear
                    .frame(width: 8)
                    .contentShape(.rect)
                    .pointerStyle(.frameResize(position: .leading))
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let start = dragStart ?? width
                            dragStart = start
                            let next = min(440, max(230, start - drag.translation.width))
                            var instant = Transaction()
                            instant.disablesAnimations = true
                            withTransaction(instant) { width = next; reserve = next }
                        }
                        .onEnded { _ in dragStart = nil })
            }
    }
}
