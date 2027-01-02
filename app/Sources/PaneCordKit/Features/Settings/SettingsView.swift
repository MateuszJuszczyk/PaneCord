import PaneCordCore
import SwiftUI

public struct SettingsView: View {
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var selection: Pane = .account
    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    let shortcuts: NavigationShortcuts

    /// The settings of the signed-in account, or the few that need none. Each keeps its own view:
    /// taking the model out from under a pane that needs it would end the process.
    @ViewBuilder public static func root(model: AppModel?, shortcuts: NavigationShortcuts = NavigationShortcuts()) -> some View {
        if let model {
            SettingsView(shortcuts: shortcuts).environment(model).id(ObjectIdentifier(model))
        } else {
            SettingsView(shortcuts: shortcuts)
        }
    }

    public init(shortcuts: NavigationShortcuts = NavigationShortcuts()) {
        self.shortcuts = shortcuts
    }

    public var body: some View {
        // Before signing in there is no model, only what the last one saved.
        let appearance = model?.appearance ?? .load()
        let palette = appearance.communityTheme?.palette(for: scheme, contrast: contrast)
        HStack(spacing: 0) {
            sidebar
                .frame(width: 218)
                .surface(.sidebar)

            Divider()

            detail(for: currentPane)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .surface(.content)
                .scrollContentBackground(.hidden)
        }
        .frame(width: 780, height: 540)
        .background { WindowBackground(style: appearance.background) }
        .environment(\.backgroundStylePreference, appearance.background)
        .environment(\.windowTransparencyPreference, appearance.transparency)
        .environment(\.communityThemePalette, palette)
        .accentTint(appearance.accent, palette: palette, scheme: scheme)
        .onChange(of: availablePanes) { _, panes in
            if !panes.contains(selection) { selection = .account }
        }
    }

    private var sidebar: some View {
        let panesByGroup = Dictionary(grouping: matchingPanes, by: \.group)
        let visibleGroups = PaneGroup.allCases.filter { panesByGroup[$0] != nil }
        return VStack(spacing: 0) {
            searchField.padding(.horizontal, 12).padding(.vertical, 10)

            List(selection: sidebarSelection) {
                ForEach(visibleGroups) { group in
                    Section {
                        ForEach(panesByGroup[group, default: []]) { pane in
                            Label(pane.title, systemImage: pane.symbol)
                                .tag(pane)
                        }
                    } header: {
                        // The system's header grey is too faint over the desktop.
                        Text(group.title).foregroundStyle(.primary.opacity(0.75))
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .accessibilityLabel(LocalizedString.string("sidebar.panel.settings"))
            .overlay(alignment: .top) {
                if visibleGroups.isEmpty {
                    Text(LocalizedString.string("settings.sidebar.noResults"))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(12)
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(LocalizedString.string("settings.sidebar.search"), text: $query)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .onSubmit {
                    let matches = matchingPanes
                    if query.contains(where: { !$0.isWhitespace }), matches.count == 1, let match = matches.first {
                        selection = match
                    }
                }
                .onKeyPress(.escape) {
                    guard !query.isEmpty else { return .ignored }
                    query = ""
                    return .handled
                }
            if !query.isEmpty {
                let clearTitle = LocalizedString.string("settings.sidebar.clearSearch")
                Button {
                    query = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(clearTitle)
                .accessibilityLabel(clearTitle)
            }
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.primary.opacity(0.055), in: .rect(cornerRadius: 7))
        .hairline(cornerRadius: 7)
        .overlay {
            if isSearchFocused {
                RoundedRectangle(cornerRadius: 7).strokeBorder(.tint, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
    }

    private var availablePanes: [Pane] {
        // The proxy has to be reachable before signing in, or a person behind one never can.
        model == nil ? [.account, .general, .shortcuts, .plugins, .advanced] : Pane.allCases
    }

    private var matchingPanes: [Pane] {
        // Localized matching folds accents but leaves letters like Polish ł intact.
        let latinToASCII = StringTransform("Latin-ASCII")
        let normalizedQuery = query.applyingTransform(latinToASCII, reverse: false) ?? query
        let terms = normalizedQuery.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return availablePanes }
        return availablePanes.filter { pane in
            let label = pane.title
            let title = label.applyingTransform(latinToASCII, reverse: false) ?? label
            return terms.allSatisfy { title.localizedStandardContains($0) }
        }
    }

    private var sidebarSelection: Binding<Pane?> {
        Binding {
            matchingPanes.contains(currentPane) ? currentPane : nil
        } set: { pane in
            // Removing a filtered row can temporarily clear List's selection.
            // Keep the detail pane open until the user picks a different row.
            if let pane, matchingPanes.contains(pane) { selection = pane }
        }
    }

    private var currentPane: Pane {
        availablePanes.contains(selection) ? selection : .account
    }

    @ViewBuilder private func detail(for pane: Pane) -> some View {
        switch pane {
        case .account:
            if model != nil { MyAccountPane() }
            else { Text(LocalizedString.string("app.settings.signInRequired")).padding(32).frame(maxWidth: .infinity, maxHeight: .infinity) }
        case .privacy: PrivacyPane()
        case .sessions: SessionsPane()
        case .nitro: NitroBoostsPane()
        case .shop: ShopQuestsView()
        case .general: GeneralPane()
        case .appearance: AppearancePane()
        case .notifications: NotificationsPane()
        case .voiceVideo: VoiceVideoPane()
        case .activity: ActivityPane()
        case .games: RegisteredGamesPane()
        case .shortcuts: NavigationShortcutsPane(shortcuts: shortcuts)
        case .language: LanguagePane()
        case .plugins: PluginsPane()
        case .advanced: AdvancedPane()
        case .about: AboutPane()
        }
    }

    private enum PaneGroup: CaseIterable, Identifiable {
        case account, app

        var id: Self { self }

        var title: String {
            switch self {
            case .account: LocalizedString.string("settings.sidebar.group.account")
            case .app: LocalizedString.string("settings.sidebar.group.app")
            }
        }
    }

    private enum Pane: CaseIterable, Identifiable {
        case account, privacy, sessions, nitro, shop, general, appearance, notifications, voiceVideo, activity, games, shortcuts, language, plugins, advanced, about

        var id: Self { self }

        var group: PaneGroup {
            switch self {
            case .account, .privacy, .sessions, .nitro, .shop: .account
            case .general, .appearance, .notifications, .voiceVideo, .activity, .games, .shortcuts, .language, .plugins, .advanced, .about: .app
            }
        }

        private var label: (key: String, symbol: String) {
            switch self {
            case .account: ("settings.tab.account", "person.crop.circle")
            case .privacy: ("settings.tab.privacy", "hand.raised")
            case .sessions: ("sessions.tab", "laptopcomputer.and.iphone")
            case .nitro: ("settings.tab.nitro", "gift")
            case .shop: ("settings.tab.shop", "bag")
            case .general: ("settings.tab.general", "gearshape")
            case .appearance: ("settings.tab.appearance", "paintpalette")
            case .notifications: ("settings.tab.notifications", "bell")
            case .voiceVideo: ("settings.tab.voiceVideo", "waveform")
            case .activity: ("settings.tab.activity", "dot.radiowaves.left.and.right")
            case .games: ("settings.tab.games", "gamecontroller")
            case .shortcuts: ("settings.tab.shortcuts", "keyboard")
            case .language: ("settings.tab.language", "globe")
            case .plugins: ("settings.tab.plugins", "puzzlepiece.extension")
            case .advanced: ("settings.tab.advanced", "wrench.and.screwdriver")
            case .about: ("settings.tab.about", "info.circle")
            }
        }

        var title: String { LocalizedString.string(label.key) }
        var symbol: String { label.symbol }
    }
}

private struct NotificationsPane: View {
    @AppStorage(NotificationPreferencesStore.desktopNotificationsKey) private var enabled = true
    @AppStorage(NotificationPreferencesStore.mentionKey) private var notifyOnMention = true
    @AppStorage(NotificationPreferencesStore.directMessageKey) private var notifyOnDirectMessage = true
    @AppStorage(NotificationPreferencesStore.guildMessageKey) private var notifyOnGuildMessage = false
    @AppStorage(NotificationPreferencesStore.whileDoNotDisturbKey) private var notifyWhileDoNotDisturb = false
    @AppStorage(NotificationPreferencesStore.soundKey) private var playSound = true
    @AppStorage(NotificationPreferencesStore.badgeKey) private var showBadge = true

    var body: some View {
        Form {
            Section(LocalizedString.string("settings.notifications.section")) {
                Toggle(LocalizedString.string("settings.notifications.enable"), isOn: $enabled)
                Text(LocalizedString.string("settings.notifications.detail"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(LocalizedString.string("settings.notifications.gatesSection")) {
                Toggle(LocalizedString.string("settings.notifications.mentions"), isOn: $notifyOnMention)
                Toggle(LocalizedString.string("settings.notifications.directMessages"), isOn: $notifyOnDirectMessage)
                Toggle(LocalizedString.string("settings.notifications.guildMessages"), isOn: $notifyOnGuildMessage)
                Toggle(LocalizedString.string("settings.notifications.whileDoNotDisturb"), isOn: $notifyWhileDoNotDisturb)
                Toggle(LocalizedString.string("settings.notifications.sound"), isOn: $playSound)
                Toggle(LocalizedString.string("settings.notifications.badge"), isOn: $showBadge)
            }
        }
        .formStyle(.grouped)
        // The badge is drawn by the dock, not by this pane, so the toggle redraws it here
        // rather than waiting for the next unread change.
        .onChange(of: showBadge) { _, _ in DockBadge.refreshPreference() }
    }
}

private struct AppearancePane: View {
    @Environment(AppModel.self) private var model
    @State private var showingThemes = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section(LocalizedString.string("settings.appearance.section")) {
                AppearanceModePicker(selection: $model.appearance.mode)
                AppearanceAccentPicker(selection: $model.appearance.accent, mode: model.appearance.mode,
                                       communityTheme: model.appearance.communityTheme)
                Picker(LocalizedString.string("settings.appearance.background"), selection: $model.appearance.background) {
                    ForEach(BackgroundStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.appearance.background == .system {
                    LabeledContent(LocalizedString.string("settings.appearance.transparency")) {
                        Slider(value: $model.appearance.transparency, in: 0...1) {
                            Text(LocalizedString.string("settings.appearance.transparency"))
                        } minimumValueLabel: {
                            Image(systemName: "circle.fill").accessibilityLabel(LocalizedString.string("settings.appearance.transparencyLess"))
                        } maximumValueLabel: {
                            Image(systemName: "circle.dotted").accessibilityLabel(LocalizedString.string("settings.appearance.transparencyMore"))
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)
                    }
                    .transition(.opacity)
                }
                Text(LocalizedString.string("settings.appearance.contrastNote"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(LocalizedString.string("settings.themes.title")) {
                LabeledContent(LocalizedString.string("settings.themes.current")) {
                    Text(model.appearance.communityTheme?.name ?? LocalizedString.string("settings.themes.builtIn"))
                }
                Button(LocalizedString.string("settings.themes.browse")) { showingThemes = true }
                if model.appearance.communityTheme != nil {
                    Button(LocalizedString.string("settings.themes.restore")) { model.appearance.communityTheme = nil }
                }
            }
            Section(LocalizedString.string("settings.appearance.layoutSection")) {
                Picker(LocalizedString.string("settings.appearance.density"), selection: $model.appearance.density) {
                    ForEach(Density.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            CustomThemeSection()
            FontSettingsSection()
            CosmeticSettingsSection()
            LocalCosmeticsSettingsSection()
            Section {
                Button(LocalizedString.string("settings.appearance.reset")) { model.appearance = AppearanceSettings() }
            }
        }
        .formStyle(.grouped)
        .paneMotion(value: model.appearance.background == .system, duration: 0.18)
        .sheet(isPresented: $showingThemes) {
            CommunityThemeGallery()
        }
    }
}

private struct AboutPane: View {
    var body: some View {
        VStack(spacing: 10) {
            if let icon = AppIcon.image() {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
            } else {
                Image(systemName: "square.stack.3d.up.fill").font(.system(size: 44)).foregroundStyle(.tint)
            }
            Text("PaneCord").font(.title.bold())
            Text(BuildInfo(bundle: .main).displayString)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text(LocalizedString.string("settings.about.tagline")).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Text(LocalizedString.string("settings.about.clientIdentity", ClientIdentity(clientIdentity()).machineString))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
