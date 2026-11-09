import SwiftUI

public struct RootView: View {
    @Environment(AppModel.self) private var model
    public init() {}

    public var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 300, ideal: 316, max: 420)
        } detail: {
            ChatView()
                .inspector(isPresented: $model.isMemberListVisible) {
                    MemberListView()
                        .inspectorColumnWidth(min: 210, ideal: 250, max: 340)
                }
        }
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
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Button("Quick Switcher", systemImage: "magnifyingglass") { model.isQuickSwitcherPresented = true }
                    .help("Quick Switcher (⌘K)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Member List", systemImage: "person.2") {
                    withAnimation { model.isMemberListVisible.toggle() }
                }
                .help("Show Member List")
            }
        }
        // Behind-window material for the whole window (sidebar shows it through its glass).
        .background { WindowBackground(style: model.appearance.background) }
        .sheet(isPresented: $model.isQuickSwitcherPresented) { QuickSwitcher() }
        .tint(model.appearance.accent.color)
        .task { await model.bootstrap() }
        .frame(minWidth: 940, minHeight: 600)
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
