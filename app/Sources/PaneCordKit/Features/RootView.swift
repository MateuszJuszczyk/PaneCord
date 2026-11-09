import SwiftUI

public struct RootView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isSearchFocused: Bool
    public init() {}

    public var body: some View {
        @Bindable var model = model
        @Bindable var search = model.search
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 300, ideal: 316, max: 420)
        } detail: {
            ChatView()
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
        .searchable(text: $search.text, placement: .toolbar, prompt: Text(model.messageSearchPrompt))
        .searchSuggestions {
            ForEach(searchSuggestions) { suggestion in
                Label {
                    Text("\(suggestion.title)  \(Text(suggestion.detail).foregroundStyle(.secondary))")
                } icon: {
                    Image(systemName: suggestion.symbol)
                }
                .searchCompletion(suggestion.completion)
            }
        }
        .searchFocused($isSearchFocused)
        .onSubmit(of: .search) { runSearch() }
        .onChange(of: search.text) { _, text in
            // Clearing the field (its ⓧ or Esc) closes the results, like Discord.
            if text.isEmpty && search.isPanelVisible { withAnimation(panelAnimation) { search.close() } }
        }
        .onChange(of: model.messageSearchScope) { _, _ in
            if search.isPanelVisible { withAnimation(panelAnimation) { search.close() } }
        }
        .onChange(of: search.focusRequest) { isSearchFocused = true }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error = model.loadError {
                GlassStatusBanner(message: error, isRetryDisabled: model.isBootstrapping) {
                    Task { await model.retryNavigation() }
                }
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Threads", systemImage: "number.square") {}
                    .help("Threads")
                Button("Notifications", systemImage: "bell") {}
                    .help("Notification Settings")
                Button("Pinned Messages", systemImage: "pin") {}
                    .help("Pinned Messages")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Member List", systemImage: "person.2") {
                    withAnimation(panelAnimation) {
                        if search.isPanelVisible {
                            search.close()
                            model.isMemberListVisible = true
                        } else {
                            model.isMemberListVisible.toggle()
                        }
                    }
                }
                .help("Show Member List")
            }
        }
        // Behind-window material for the whole window (sidebar shows it through its glass).
        .background { WindowBackground(style: model.appearance.background) }
        .sheet(isPresented: $model.isQuickSwitcherPresented) { QuickSwitcher() }
        .tint(model.appearance.accent.color)
        .task {
            await model.bootstrap()
            // Screenshot hook: `-PaneCordDebugSearch "query"` runs a message search after launch.
            if let query = UserDefaults.standard.string(forKey: "PaneCordDebugSearch") {
                try? await Task.sleep(for: .seconds(1))
                model.search.text = query
                runSearch()
            }
        }
        .frame(minWidth: 940, minHeight: 600)
    }

    private var panelAnimation: Animation { .smooth(duration: 0.3) }

    /// The inspector shows while either panel is wanted; closing it (drag) dismisses both.
    private var inspectorBinding: Binding<Bool> {
        Binding {
            model.isMemberListVisible || model.search.isPanelVisible
        } set: { visible in
            guard !visible else { return }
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
