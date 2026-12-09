import SwiftUI

/// The guilds whose members cannot send the account a direct message. Discord caps the
/// list at 200, so the pane keeps the selection sorted and refuses to grow past the cap.
enum RestrictedGuilds {
    static let limit = 200

    /// Adds the guild when it is absent and removes it when it is present. A selection
    /// already at the cap is returned unchanged rather than silently dropping an entry.
    static func toggling(_ guild: Snowflake, in selection: [Snowflake]) -> [Snowflake] {
        if let index = selection.firstIndex(of: guild) {
            var result = selection
            result.remove(at: index)
            return result
        }
        guard selection.count < limit else { return selection }
        return (selection + [guild]).sorted()
    }

    /// The guilds the checklist shows, in the order the rail lists them.
    static func candidates(_ nodes: [GuildNode]) -> [Guild] {
        nodes.flatMap(\.allGuilds)
    }
}

/// Privacy, direct-message and advanced account preferences for the signed-in user.
/// Local (not account) switch: strip tracking parameters from links the account sends.
private struct LinkCleaningSection: View {
    @AppStorage(LinkCleaner.defaultsKey) private var cleansLinks = true
    var body: some View {
        Section(LocalizedString.string("settings.privacy.linksSection")) {
            Toggle(LocalizedString.string("settings.privacy.cleanLinks"), isOn: $cleansLinks)
            Text(LocalizedString.string("settings.privacy.cleanLinksNote"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct PrivacyPane: View {
    @Environment(AppModel.self) private var model
    /// 0 disabled, 1 members without roles, 2 all members.
    @State private var explicitFilter: UInt8 = 0
    @State private var dmAll = true
    @State private var dmMutualGuilds = false
    @State private var dmMutualFriends = false
    @State private var defaultGuildsRestricted = false
    @State private var restrictedGuilds: [Snowflake] = []
    /// These two live in the settings-proto payload, so they are saved through their own
    /// route with a version guard rather than through the profile patch.
    @State private var filterRequests = false
    @State private var unfilteredGuilds: [Snowflake] = []
    @State private var allowAccessibilityDetection = true
    @State private var detectPlatformAccounts = true
    @State private var passwordless = false
    @State private var contactSyncEnabled = false
    @State private var activityJoiningRestricted = false
    @State private var viewNsfwGuilds = false
    @State private var viewNsfwCommands = false
    @State private var developerMode = false
    @State private var disableGamesTab = false
    @State private var enableTtsCommand = true
    @State private var streamNotificationsEnabled = true
    @State private var editedShowCurrentGame: Bool?
    @State private var saving = false
    @State private var loaded = false

    var body: some View {
        Form {
            LinkCleaningSection()
            Section(LocalizedString.string("settings.privacy.section")) {
                Picker(LocalizedString.string("settings.privacy.explicitFilter"), selection: $explicitFilter) {
                    Text(LocalizedString.string("settings.privacy.explicitFilterDisabled")).tag(UInt8(0))
                    Text(LocalizedString.string("settings.privacy.explicitFilterNoRoles")).tag(UInt8(1))
                    Text(LocalizedString.string("settings.privacy.explicitFilterAll")).tag(UInt8(2))
                }
                Toggle(LocalizedString.string("settings.privacy.allowAccessibilityDetection"),
                       isOn: $allowAccessibilityDetection)
                Toggle(LocalizedString.string("settings.privacy.detectPlatformAccounts"),
                       isOn: $detectPlatformAccounts)
                Toggle(LocalizedString.string("settings.privacy.contactSync"), isOn: $contactSyncEnabled)
                Toggle(LocalizedString.string("settings.privacy.activityJoining"),
                       isOn: $activityJoiningRestricted)
                Toggle(LocalizedString.string("settings.privacy.passwordless"), isOn: $passwordless)
            }
            Section(LocalizedString.string("settings.privacy.dmSection")) {
                Toggle(LocalizedString.string("settings.privacy.dmAll"), isOn: $dmAll)
                Toggle(LocalizedString.string("settings.privacy.dmMutualGuilds"), isOn: $dmMutualGuilds)
                Toggle(LocalizedString.string("settings.privacy.dmMutualFriends"), isOn: $dmMutualFriends)
                Text(LocalizedString.string("settings.privacy.dmNote"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(LocalizedString.string("settings.privacy.restrictedSection")) {
                Toggle(LocalizedString.string("settings.privacy.defaultGuildsRestricted"),
                       isOn: $defaultGuildsRestricted)
                if guilds.isEmpty {
                    Text(LocalizedString.string("settings.privacy.restrictedEmpty"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(guilds) { guild in
                                Toggle(guild.name, isOn: binding(for: guild.id))
                                    .toggleStyle(.checkbox)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2)
                    }
                    .frame(height: 120)
                    Text(LocalizedString.string("settings.privacy.restrictedCount",
                                                restrictedGuilds.count, RestrictedGuilds.limit))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(LocalizedString.string("settings.privacy.requestsSection")) {
                Toggle(LocalizedString.string("settings.privacy.filterRequests"),
                       isOn: $filterRequests)
                Text(LocalizedString.string("settings.privacy.unfilteredGuilds"))
                    .font(.caption).foregroundStyle(.secondary)
                if guilds.isEmpty {
                    Text(LocalizedString.string("settings.privacy.restrictedEmpty"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(guilds) { guild in
                                Toggle(guild.name, isOn: unfilteredBinding(for: guild.id))
                                    .toggleStyle(.checkbox)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2)
                    }
                    .frame(height: 120)
                }
                Text(LocalizedString.string("settings.privacy.requestsNote"))
                    .font(.caption).foregroundStyle(.secondary)
                Button(model.isSavingPrivacy
                       ? LocalizedString.string("settings.common.saving")
                       : LocalizedString.string("settings.privacy.saveRequests")) {
                    Task { await saveRequests() }
                }
                .disabled(model.isSavingPrivacy || model.privacySettings == nil)
                if let error = model.privacyError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(LocalizedString.string("settings.privacy.contentSection")) {
                Toggle(LocalizedString.string("settings.privacy.viewNsfwGuilds"), isOn: $viewNsfwGuilds)
                Toggle(LocalizedString.string("settings.privacy.viewNsfwCommands"), isOn: $viewNsfwCommands)
            }
            Section(LocalizedString.string("settings.privacy.advancedSection")) {
                Toggle(LocalizedString.string("settings.privacy.developerMode"), isOn: $developerMode)
                Toggle(LocalizedString.string("settings.privacy.disableGamesTab"), isOn: $disableGamesTab)
                Toggle(LocalizedString.string("settings.privacy.enableTtsCommand"), isOn: $enableTtsCommand)
                Toggle(LocalizedString.string("settings.privacy.streamNotifications"),
                       isOn: $streamNotificationsEnabled)
                Toggle(LocalizedString.string("settings.privacy.showCurrentGame"), isOn: Binding(
                    get: { editedShowCurrentGame ?? model.userSettings?.showCurrentGame ?? true },
                    set: { editedShowCurrentGame = $0 }))
            }
            if let games = model.localGames {
                Section {
                    Toggle(LocalizedString.string("settings.privacy.localGameDetection"),
                           isOn: Binding(get: { games.enabled }, set: { games.setEnabled($0) }))
                        .disabled(model.currentUser == nil)
                    Text(LocalizedString.string("settings.privacy.localGameNote"))
                        .font(.caption).foregroundStyle(.secondary)
                    if let error = games.error {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button(saving ? LocalizedString.string("settings.common.saving")
                        : LocalizedString.string("settings.privacy.save")) {
                    Task { await save() }
                }
                .disabled(saving)
            }
            if let error = model.accountSettingsError {
                Section {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: model.userSettings) { load() }
        .task { await model.loadPrivacySettings() }
    }

    private var guilds: [Guild] { RestrictedGuilds.candidates(model.guildNodes) }

    private func binding(for guild: Snowflake) -> Binding<Bool> {
        Binding(get: { restrictedGuilds.contains(guild) },
                set: { _ in restrictedGuilds = RestrictedGuilds.toggling(guild, in: restrictedGuilds) })
    }

    private func unfilteredBinding(for guild: Snowflake) -> Binding<Bool> {
        Binding(get: { unfilteredGuilds.contains(guild) },
                set: { _ in unfilteredGuilds = RestrictedGuilds.toggling(guild, in: unfilteredGuilds) })
    }

    /// Saves only the two settings-proto facts. The profile patch and this route are
    /// separate writes, so a failure here cannot undo the rest of the pane.
    private func saveRequests() async {
        await model.savePrivacySettings(filterRequests: filterRequests,
                                        unfilteredGuilds: unfilteredGuilds)
    }

    /// Seeds the controls once, so a later projection refresh cannot overwrite an edit
    /// in progress.
    private func load() {
        guard !loaded, let settings = model.userSettings else { return }
        if let value = settings.explicitContentFilter { explicitFilter = value }
        if let flags = settings.friendSourceFlags {
            dmAll = flags.all
            dmMutualGuilds = flags.mutualGuilds
            dmMutualFriends = flags.mutualFriends
        }
        if let value = settings.defaultGuildsRestricted { defaultGuildsRestricted = value }
        restrictedGuilds = settings.restrictedGuilds
        if let value = settings.filterRequests { filterRequests = value }
        unfilteredGuilds = settings.unfilteredGuilds
        if let value = settings.allowAccessibilityDetection { allowAccessibilityDetection = value }
        if let value = settings.detectPlatformAccounts { detectPlatformAccounts = value }
        if let value = settings.passwordless { passwordless = value }
        if let value = settings.contactSyncEnabled { contactSyncEnabled = value }
        if let value = settings.activityJoiningRestricted { activityJoiningRestricted = value }
        if let value = settings.viewNsfwGuilds { viewNsfwGuilds = value }
        if let value = settings.viewNsfwCommands { viewNsfwCommands = value }
        if let value = settings.developerMode { developerMode = value }
        if let value = settings.disableGamesTab { disableGamesTab = value }
        if let value = settings.enableTtsCommand { enableTtsCommand = value }
        if let value = settings.streamNotificationsEnabled { streamNotificationsEnabled = value }
        loaded = true
    }

    private func save() async {
        let sharingEdit = editedShowCurrentGame
        saving = true
        defer { saving = false }
        await model.setUserSettings(AccountSettingsPatch(
            explicitContentFilter: explicitFilter,
            friendSourceFlags: FriendSourceFlags(all: dmAll, mutualGuilds: dmMutualGuilds,
                                                 mutualFriends: dmMutualFriends),
            defaultGuildsRestricted: defaultGuildsRestricted,
            restrictedGuilds: restrictedGuilds,
            allowAccessibilityDetection: allowAccessibilityDetection,
            detectPlatformAccounts: detectPlatformAccounts,
            passwordless: passwordless,
            contactSyncEnabled: contactSyncEnabled,
            activityJoiningRestricted: activityJoiningRestricted,
            viewNsfwGuilds: viewNsfwGuilds,
            viewNsfwCommands: viewNsfwCommands,
            developerMode: developerMode,
            disableGamesTab: disableGamesTab,
            enableTtsCommand: enableTtsCommand,
            streamNotificationsEnabled: streamNotificationsEnabled,
            showCurrentGame: sharingEdit))
        if model.accountSettingsError == nil, editedShowCurrentGame == sharingEdit { editedShowCurrentGame = nil }
    }
}
