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
    @AppStorage("memberPanelWidth") private var savedPanelWidth: Double = 230
    private let connectionStatus: String?
    private let onReconnect: (() -> Void)?

    public init(connectionStatus: String? = nil, onReconnect: (() -> Void)? = nil) {
        self.connectionStatus = connectionStatus
        self.onReconnect = onReconnect
    }

    /// Follows a Discord link in-app: used by every link in messages, embeds and profiles.
    private var followLink: @MainActor (DeepLink) -> Void {
        { [model] link in Task { await model.open(link: link) } }
    }

    // The modifiers are split over several properties because Swift 6.3 and older give up
    // type-checking them as one expression.
    public var body: some View {
        let palette = model.appearance.communityTheme?.palette(for: scheme, contrast: contrast)
        decoratedColumns(palette: palette)
            .overlay(alignment: .bottom) { ToastStack() }
            .themedText(ThemeTextColors(palette))
            .environment(\.font, Typography.shared.style.textFont.map { _ in Typography.shared.style.text(size: 13) })
            .overlay { QuickSwitcherHost() }
            .sheet(item: Binding(
                get: { model.screeningPromptGuild.map(ScreeningPromptTarget.init) },
                set: { if $0 == nil { model.dismissScreeningPrompt() } }
            )) { target in
                MembershipScreeningPrompt(guild: target.id)
            }
            .accentTint(model.appearance.accent, palette: palette, scheme: scheme)
            .task(priority: .utility) {
                // User plugins scan and parse off the main actor once the window is up.
                await PluginHost.shared.loadUserPluginsIfNeeded()
            }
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

    private var columns: some View {
        NavigationSplitView(columnVisibility: $splitVisibility) {
            SidebarView()
                // Keep column min/max heights constant so macOS's SplitViewChildController
                // never enters an updateConstraints/layout oscillation when banners appear.
                .frame(minHeight: 0, maxHeight: .infinity)
                .navigationSplitViewColumnWidth(min: LayoutMetrics.sidebarMinWidth, ideal: 316, max: 420)
        } detail: {
            DetailPanelContainer(
                wantsPanel: wantsPanel,
                savedWidth: $savedPanelWidth,
                reduceMotion: reduceMotion
            ) {
                VStack(spacing: 0) {
                    UpdateBanner()
                    connectionBanners
                        .animation(reduceMotion ? nil : .paneStandard, value: connectionStatus)
                        .paneMotion(value: model.loadError, duration: 0.2)
                        .paneMotion(value: model.deepLinkError, duration: 0.2)
                    ChatView()
                }
            }
            // Window min size (940x600) already bounds the window; clamping the detail column's
            // reported minSize stops SizeConstraints.update <-> ToolbarBridge display-cycle loops.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .toolbar {
                toolbarItems
            }
        }
    }

    @ToolbarContentBuilder private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let dm = model.selectedPrivateChannel, !model.isMessageRequest(dm.id) {
                ConversationCallButton(channel: dm)
            }
            ChannelActionsMenu(
                canShowThreads: model.canShowThreads,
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
                .disabled(!model.canShowPins)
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
                                .transition(.paneBadge)
                        }
                    }
                    .accessibilityLabel(LocalizedString.string("chat.inbox.title"))
            }
            .help(model.inbox.unreadCount > 0 ? LocalizedString.string("root.inboxUnread", model.inbox.unreadCount) : LocalizedString.string("chat.inbox.title"))
            .paneMotion(value: model.inbox.unreadCount, duration: 0.15)
            .popover(isPresented: $showingInbox, arrowEdge: .bottom) { MentionInboxView() }
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItemGroup(placement: .primaryAction) {
            Button(LocalizedString.string("root.memberList"), systemImage: "person.2") {
                model.toggleMemberList()
            }
            .disabled(model.showingFriends || model.showingPulse)
            .help(LocalizedString.string("root.showMemberList"))
            channelSearchToolbarItem
        }
    }

    /// The columns with their environment, search and notification handling.
    private var connectedColumns: some View {
        let search = model.search
        return columns
            .environment(\.backgroundStylePreference, model.appearance.background)
            .environment(\.windowTransparencyPreference, model.appearance.transparency)
            .environment(\.openURL, ExternalURLRouter.shared.action(inApp: followLink))
            .environment(\.openDiscordLink, followLink)
            .voiceSwitchConfirmation(model.voice)
            .onChange(of: search.text) { _, text in
                if text.isEmpty {
                    if search.isPanelVisible { search.close() }
                    if isSearchExpanded { collapseSearch() }
                }
            }
            .onChange(of: search.isPanelVisible) { _, visible in
                if !visible && !isSearchFocused { withAnimation(searchAnimation) { isSearchExpanded = false } }
            }
            .onChange(of: model.messageSearchScope) { _, _ in
                if search.isPanelVisible { search.close() }
            }
            .onExitCommand {
                if isSearchExpanded || search.isPanelVisible { collapseSearch() }
            }
            .task {
                // Per-window registration: closing this window removes only its own handler,
                // and the service falls back to the next live window instead of going deaf.
                NotificationService.shared.registerActionHandler(id: ObjectIdentifier(model)) { intent, account in
                    Task { @MainActor in await model.performNotificationAction(intent, account: account) }
                }
            }
            .onDisappear { NotificationService.shared.unregisterActionHandler(id: ObjectIdentifier(model)) }
            .onChange(of: search.focusRequest) { expandSearch() }
            .onChange(of: isSearchFocused) { _, focused in
                // Keep the query and results when focus moves to the conversation.
                if !focused && !(search.isPanelVisible && !search.text.isEmpty) {
                    withAnimation(searchAnimation) { isSearchExpanded = false }
                }
            }
    }

    /// The connected columns with the window's title, background and covers.
    private func decoratedColumns(palette: ThemePalette?) -> some View {
        connectedColumns
            .overlay(alignment: .topTrailing) {
                IncomingCallOverlay()
            }
            .modifier(MenuPresenter())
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
            .onChange(of: model.requestedPopover) { _, request in
                switch request {
                case .mentionInbox: showingInbox = true
                case .pinnedMessages: showingPins = model.canShowPins
                case .threads: showingThreads = model.canShowThreads
                case nil: return
                }
                model.requestedPopover = nil
            }
            .environment(\.communityThemePalette, palette)
            // Until bootstrap delivers the account there is nothing to show but an empty
            // split; cover it with one neutral surface that fades away instead of flashing
            // empty rail and list columns. A failed bootstrap falls through to the banner.
            .overlay {
                if showsBootstrapSurface {
                    ZStack {
                        Color(nsColor: .windowBackgroundColor)
                        ProgressView().controlSize(.large)
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                }
            }
            .paneMotion(value: showsBootstrapSurface, duration: 0.2)
    }

    @ViewBuilder private var connectionBanners: some View {
        if let connectionStatus {
            HStack(spacing: 10) {
                Text(connectionStatus).font(.callout)
                if let onReconnect {
                    Button(LocalizedString.string("connection.reconnectNow"), action: onReconnect)
                        .buttonStyle(.link).font(.callout)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(8).background(.bar)
            .transition(.paneBanner)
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
        model.search.close()
    }

    private var searchAnimation: Animation? { reduceMotion ? nil : .paneStandard }

    /// True until bootstrap has an account to show (or has failed with a banner to show).
    private var showsBootstrapSurface: Bool { model.currentUser == nil && model.loadError == nil }

    /// The trailing panel shows while either the member list or search results are wanted.
    private var wantsPanel: Bool {
        !model.showingFriends && !model.showingPulse && (model.isMemberListVisible || model.search.isPanelVisible)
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
        let started = model.search.begin(scope: scope)
        if started { Task { await model.search.load() } }
    }

    /// Collapses multi-line Discord channel topics into one line so macOS's unified titlebar
    /// never expands vertically or overlaps the trailing panel header.
    static func singleLineSubtitle(_ raw: String?, mentions: [MentionRef] = []) -> String? {
        guard let raw else { return nil }
        let line = MessageContentRenderer.plain(raw, mentions: mentions, separator: " · ")
        return line.isEmpty ? nil : line
    }

    private var title: String {
        if model.showingPulse { return LocalizedString.string("pulse.title") }
        if model.showingFriends { return LocalizedString.string("friends.title") }
        if let channel = model.selectedChannel {
            switch channel.kind {
            case .text, .announcement, .forum, .media: return "# \(channel.name)"
            default: return channel.name
            }
        }
        if let dm = model.selectedPrivateChannel { return dm.displayName }
        return "PaneCord"
    }

    private var subtitle: String {
        if let channel = model.selectedChannel {
            let mentions = model.mentionRefs(in: channel.topic ?? "", guild: channel.guildID)
            return Self.singleLineSubtitle(channel.topic, mentions: mentions) ?? model.selectedGuild?.name ?? ""
        }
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
        .task {
            // Audio prefetch must not compete with first paint.
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            await DiscordSound.prefetch()
        }
    }
}


/// Owns the detail column and trailing inspector panel state so live divider drags never
/// re-evaluate `RootView`, `NavigationSplitView`, `SidebarView`, or the toolbar, and only
/// persist to `@AppStorage` once the drag ends.
private struct DetailPanelContainer<Content: View>: View {
    @Environment(AppModel.self) private var model
    var wantsPanel: Bool
    @Binding var savedWidth: Double
    var reduceMotion: Bool
    @ViewBuilder var content: () -> Content

    @State private var panelShown = false
    @State private var panelReserve: CGFloat = 0
    @State private var liveWidth: Double?

    private var activeWidth: Double { liveWidth ?? savedWidth }
    private var panelSlide: Animation? { reduceMotion ? nil : .paneEmphasized }

    var body: some View {
        content()
            .padding(.trailing, panelReserve)
            // One continuous reading surface under both chat and the reserved panel slot,
            // so sliding the trailing panel out never exposes raw behind-window wallpaper.
            .surface(.content)
            .overlay(alignment: .trailing) {
                if panelShown {
                    ZStack {
                        if model.search.isPanelVisible {
                            MessageSearchPanel().transition(.opacity)
                        } else {
                            MemberListView().transition(.opacity)
                        }
                    }
                    .animation(reduceMotion ? nil : .paneStandard, value: model.search.isPanelVisible)
                    .frame(width: activeWidth)
                    .frame(maxHeight: .infinity)
                    .surface(.panel)
                    .overlay(alignment: .leading) {
                        PanelResizeHandle(
                            currentWidth: activeWidth,
                            onChange: { next in
                                var instant = Transaction()
                                instant.disablesAnimations = true
                                withTransaction(instant) {
                                    liveWidth = next
                                    panelReserve = next
                                }
                            },
                            onEnd: { finalWidth in
                                savedWidth = finalWidth
                                var instant = Transaction()
                                instant.disablesAnimations = true
                                withTransaction(instant) {
                                    liveWidth = nil
                                    panelReserve = finalWidth
                                }
                            }
                        )
                    }
                    .transition(.move(edge: .trailing))
                }
            }
            .onAppear {
                panelShown = wantsPanel
                panelReserve = wantsPanel ? activeWidth : 0
            }
            .onChange(of: wantsPanel) { _, wants in setPanel(wants) }
    }

    /// Show: the chat narrows in one layout pass, then the panel slides in over the freed space.
    /// Hide: the panel slides out, then the chat widens once. Only the panel moves during the
    /// animation, which the compositor does at the display's full refresh rate.
    private func setPanel(_ wants: Bool) {
        var instant = Transaction()
        instant.disablesAnimations = true
        if wants {
            withTransaction(instant) { panelReserve = activeWidth }
            withAnimation(panelSlide) { panelShown = true }
        } else {
            liveWidth = nil
            withAnimation(panelSlide, completionCriteria: .logicallyComplete) { panelShown = false } completion: {
                guard !wantsPanel else { return }
                withTransaction(instant) { panelReserve = 0 }
            }
        }
    }
}

/// The panel's leading edge: a hairline that resizes the panel when dragged, like a split view divider.
private struct PanelResizeHandle: View {
    var currentWidth: Double
    var onChange: (Double) -> Void
    var onEnd: (Double) -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var dragStart: Double?
    @State private var lastWidth: Double?

    var body: some View {
        Rectangle()
            // The shared hairline token: `.separator` reads as a bright white rule in dark
            // appearance against the panel veil, unlike every other divider in the window.
            .fill(.primary.opacity(contrast == .increased ? 0.45 : 0.08))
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
                            let start = dragStart ?? currentWidth
                            dragStart = start
                            let next = round(min(440, max(230, start - drag.translation.width)))
                            guard next != lastWidth else { return }
                            lastWidth = next
                            onChange(next)
                        }
                        .onEnded { _ in
                            let finalWidth = lastWidth ?? currentWidth
                            dragStart = nil
                            lastWidth = nil
                            onEnd(finalWidth)
                        })
            }
    }
}
