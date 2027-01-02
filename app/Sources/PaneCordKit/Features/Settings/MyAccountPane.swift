import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Client-side checks for the profile fields, so an invalid name never reaches the service.
enum AccountProfileValidation {
    static let usernameLength = 2...32
    static let displayNameLength = 1...32
    static let customStatusLimit = 128

    /// Discord's username rule: lowercase letters, digits, dot and underscore.
    static func usernameError(_ value: String) -> String? {
        guard usernameLength.contains(value.count) else { return LocalizedString.string("settings.account.usernameLengthError") }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._")
        guard value.allSatisfy({ allowed.contains($0) }) else {
            return LocalizedString.string("settings.account.usernameCharactersError")
        }
        return nil
    }

    static func displayNameError(_ value: String) -> String? {
        displayNameLength.contains(value.count) ? nil : LocalizedString.string("settings.account.displayNameLengthError")
    }
}

/// Validates a picked avatar and turns it into the base64 data URI the core expects.
/// Discord's cap for an avatar image is 8 MB.
enum AvatarUpload {
    static let maxBytes = 8 * 1024 * 1024
    /// Matches the Rust group icon validator, including the MIME header and Base64 padding.
    private static let maxGroupIconURIBytes = 256 * 1024

    enum Failure: Error, Equatable {
        case unsupportedType
        case tooLarge
        case groupIconTooLarge
        case unreadable

        var message: String {
            switch self {
            case .unsupportedType: LocalizedString.string("settings.account.avatarUnsupportedType")
            case .tooLarge: LocalizedString.string("settings.account.avatarTooLarge")
            case .groupIconTooLarge: LocalizedString.string("chat.header.groupIconTooLarge")
            case .unreadable: LocalizedString.string("settings.account.avatarUnreadable")
            }
        }
    }

    /// Checks the type and size before reading, so an oversized file is never loaded.
    static func dataURI(for url: URL) throws -> String {
        guard let mime = EmojiUpload.mimeType(url.pathExtension) else { throw Failure.unsupportedType }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Failure.unreadable }
        guard size <= maxBytes else { throw Failure.tooLarge }
        guard let bytes = try? Data(contentsOf: url) else { throw Failure.unreadable }
        return "data:\(mime);base64,\(bytes.base64EncodedString())"
    }

    static func groupIconDataURI(for url: URL) throws -> String {
        guard let mime = EmojiUpload.mimeType(url.pathExtension), let type = UTType(mimeType: mime) else {
            throw Failure.unsupportedType
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Failure.unreadable }
        guard size <= maxBytes else { throw Failure.groupIconTooLarge }
        guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let detected = CGImageSourceGetType(source), CGImageSourceGetCount(source) > 0 else {
            throw Failure.unreadable
        }
        guard bytes.count <= maxBytes else { throw Failure.groupIconTooLarge }
        guard detected as String == type.identifier else { throw Failure.unsupportedType }

        let prefix = "data:\(mime);base64,"
        let maxPayloadBytes = (maxGroupIconURIBytes - prefix.utf8.count) / 4 * 3
        if bytes.count <= maxPayloadBytes { return prefix + bytes.base64EncodedString() }

        // Resampling a multi-frame asset here would strip its animation.
        guard type != .gif, CGImageSourceGetCount(source) == 1 else { throw Failure.groupIconTooLarge }
        let compression = type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary : nil
        for side in [256, 192, 128] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw Failure.unreadable
            }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
                throw Failure.unreadable
            }
            CGImageDestinationAddImage(destination, thumbnail, compression)
            guard CGImageDestinationFinalize(destination) else { throw Failure.unreadable }
            if output.length <= maxPayloadBytes { return prefix + (output as Data).base64EncodedString() }
        }
        throw Failure.groupIconTooLarge
    }
}

/// Profile and account preferences for the signed-in user.
struct MyAccountPane: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsWindow.Visibility.self) private var window: SettingsWindow.Visibility?
    @State private var username = ""
    @State private var displayName = ""
    @State private var status: AccountStatus = .online
    @State private var customStatusText = ""
    @State private var customStatusEmoji = ""
    @State private var avatarError: String?
    @State private var importingAvatar = false
    @State private var showsBadgeDirectory = false
    @State private var savingProfile = false
    @State private var profileEditorScope: AccountProfileScope?
    @State private var savingSettings = false
    @State private var loaded = false
    @State private var theme = "dark"
    @State private var locale = ""
    @State private var compactMessages = false
    @State private var inlineAttachmentMedia = true
    @State private var renderEmbeds = true
    @State private var gifAutoPlay = true
    @State private var animateEmoji = true
    @State private var savingPreferences = false
    @State private var preferencesLoaded = false

    var body: some View {
        Form {
            Section(LocalizedString.string("settings.account.profileSection")) {
                HStack(spacing: 12) {
                    AvatarView(user: previewUser, size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(previewUser.displayName).font(.headline).lineLimit(1)
                        Text("@\(previewUser.username)")
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Menu {
                        Button(LocalizedString.string("settings.account.changeAvatar")) { importingAvatar = true }
                        Button(LocalizedString.string("settings.account.removeAvatar"), role: .destructive) {
                            Task { await model.updateProfile(username: nil, globalName: nil, avatar: nil, clearAvatar: true) }
                        }
                        .disabled(model.currentUser?.avatarURL == nil)
                    } label: {
                        Label(LocalizedString.string("settings.account.avatarActions"), systemImage: "camera")
                            .labelStyle(.iconOnly)
                    }
                    .fixedSize()
                    .accessibilityLabel(LocalizedString.string("settings.account.avatarActions"))
                }
                TextField(LocalizedString.string("settings.account.usernameField"), text: $username)
                if let error = AccountProfileValidation.usernameError(username) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
                TextField(LocalizedString.string("settings.account.displayNameField"), text: $displayName)
                if let error = AccountProfileValidation.displayNameError(displayName) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
                if let avatarError {
                    Text(avatarError).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(LocalizedString.string("settings.accountPersonalization.edit")) {
                        profileEditorScope = model.accountProfileScope
                    }
                    .disabled(model.accountProfileScope == nil)
                    Spacer()
                    Button(savingProfile ? LocalizedString.string("settings.common.saving") : LocalizedString.string("settings.common.save")) {
                        Task { await saveProfile() }
                    }
                    .buttonStyle(.mainAction)
                    .disabled(!canSaveProfile)
                }
            }
            AccountSecuritySection()
            Section(LocalizedString.string("settings.account.statusSection")) {
                Picker(LocalizedString.string("settings.account.statusField"), selection: $status) {
                    ForEach(AccountStatus.allCases) { Text($0.title).tag($0) }
                }
                TextField(LocalizedString.string("settings.account.customStatusField"), text: $customStatusText)
                    .onChange(of: customStatusText) { _, value in
                        if value.count > AccountProfileValidation.customStatusLimit {
                            customStatusText = String(value.prefix(AccountProfileValidation.customStatusLimit))
                        }
                    }
                TextField(LocalizedString.string("settings.account.customStatusEmojiField"), text: $customStatusEmoji)
                Text(LocalizedString.string("settings.account.customStatusCounter", customStatusText.count, AccountProfileValidation.customStatusLimit))
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(savingSettings ? LocalizedString.string("settings.common.saving") : LocalizedString.string("settings.account.saveStatus")) { Task { await saveStatus() } }
                        .disabled(savingSettings)
                    Button(LocalizedString.string("settings.account.clearCustomStatus")) { Task { await clearCustomStatus() } }
                        .disabled(savingSettings)
                }
            }
            Section(LocalizedString.string("settings.account.preferencesSection")) {
                Picker(LocalizedString.string("settings.account.themeField"), selection: $theme) {
                    Text(LocalizedString.string("settings.account.themeDark")).tag("dark")
                    Text(LocalizedString.string("settings.account.themeLight")).tag("light")
                }
                TextField(LocalizedString.string("settings.account.localeField"), text: $locale)
                Toggle(LocalizedString.string("settings.account.compactMessages"), isOn: $compactMessages)
                Toggle(LocalizedString.string("settings.account.inlineAttachmentMedia"), isOn: $inlineAttachmentMedia)
                Toggle(LocalizedString.string("settings.account.showEmbeds"), isOn: $renderEmbeds)
                Toggle(LocalizedString.string("settings.account.autoplayGIFs"), isOn: $gifAutoPlay)
                Toggle(LocalizedString.string("settings.account.animateEmoji"), isOn: $animateEmoji)
                Button(savingPreferences ? LocalizedString.string("settings.common.saving") : LocalizedString.string("settings.account.savePreferences")) { Task { await savePreferences() } }
                    .disabled(savingPreferences)
            }
            Section(LocalizedString.string("settings.account.connectionsSection")) {
                if model.connections.isEmpty {
                    Text(model.connectionError ?? LocalizedString.string("settings.account.connectionsEmpty"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(model.connections) { connection in
                        connectionRow(connection)
                    }
                }
                if model.connectionError != nil && !model.connections.isEmpty {
                    Text(model.connectionError ?? "").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Menu {
                        if model.addableConnectionKinds.isEmpty {
                            Text(LocalizedString.string("settings.account.connectionAddAllConnected"))
                        } else {
                            ForEach(model.addableConnectionKinds, id: \.self) { kind in
                                Button {
                                    Task { await addConnection(kind) }
                                } label: {
                                    Label(AccountConnection(id: "", name: "", kind: kind).serviceName,
                                          systemImage: AccountConnection(id: "", name: "", kind: kind).symbolName)
                                }
                                .disabled(model.isLoadingConnections)
                            }
                        }
                    } label: {
                        Label(LocalizedString.string("settings.account.connectionAdd"), systemImage: "plus")
                    }
                    .disabled(model.isLoadingConnections || model.addableConnectionKinds.isEmpty)
                    Button(LocalizedString.string("settings.account.connectionsRefresh")) {
                        Task { await model.loadConnections() }
                    }
                    .disabled(model.isLoadingConnections)
                }
                if model.pendingConnectionKind != nil {
                    Text(LocalizedString.string("settings.account.connectionBrowserNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section(LocalizedString.string("settings.account.badgesSection")) {
                if let badges = model.editableBadges, !badges.isEmpty {
                    ForEach(badges) { badge in badgeRow(badge) }
                        .disabled(model.isSavingBadgeSettings)
                } else if model.editableBadges != nil {
                    Text(LocalizedString.string("settings.account.badgesEmpty"))
                        .font(.caption).foregroundStyle(.secondary)
                } else if model.badgeSettingsError == nil {
                    ProgressView().controlSize(.small)
                }
                Text(LocalizedString.string("settings.account.badgesFixed"))
                    .font(.caption).foregroundStyle(.secondary)
                Button(LocalizedString.string("profile.viewBadges")) { showsBadgeDirectory = true }
                    .disabled(model.currentUser == nil)
                if let error = model.badgeSettingsError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = model.accountSettingsError {
                Section {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showsBadgeDirectory) {
            if let id = model.currentUser?.id { BadgeDirectoryView(user: id) }
        }
        .sheet(item: $profileEditorScope) { scope in
            AccountProfileEditor(scope: scope)
        }
        .onChange(of: model.accountProfileScope) { _, _ in profileEditorScope = nil }
        .fileImporter(isPresented: $importingAvatar, allowedContentTypes: [.png, .jpeg, .gif]) { result in
            switch result {
            case .success(let url):
                do {
                    let image = try AvatarUpload.dataURI(for: url)
                    avatarError = nil
                    Task { await model.updateProfile(username: nil, globalName: nil, avatar: image, clearAvatar: false) }
                } catch {
                    avatarError = (error as? AvatarUpload.Failure)?.message ?? AvatarUpload.Failure.unreadable.message
                }
            case .failure:
                avatarError = AvatarUpload.Failure.unreadable.message
            }
        }
        .task(id: model.currentUser?.id) { load() }
        .task(id: model.userSettings) { loadPreferences() }
        .task(id: isOnScreen) { if isOnScreen { await model.loadConnections() } }
        // The provider flow finishes in the browser on a discord.com callback page, so
        // the connection appears server-side while the user is away. Returning to
        // PaneCord refreshes the list (and clears the pending note once it shows).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard model.pendingConnectionKind != nil else { return }
            Task { await model.refreshConnectionsAfterAuthorization() }
        }
        .task(id: BadgeLoad(user: model.currentUser?.id, isOnScreen: isOnScreen)) {
            if isOnScreen { await model.loadBadgeSettings() }
        }
    }

    /// The settings window is built before it is opened; only an open one asks the server.
    private var isOnScreen: Bool { window?.isVisible ?? true }

    private struct BadgeLoad: Equatable {
        let user: Snowflake?
        let isOnScreen: Bool
    }

    /// One badge in the display settings: its name and rarity, a hide toggle, and the two
    /// reorder buttons. Staff stays pinned. Both staff and Nitro tenure stay visible.
    private func badgeRow(_ badge: UserBadge) -> some View {
        let fixed = BadgeSettings.isFixed(badge.badgeID)
        let hidden = model.badgeSettings.isHidden(badge.badgeID)
        let position = model.badgeSettings.order.firstIndex(of: badge.badgeID)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(badge.title).font(.callout.weight(.medium))
                if let rarity = badge.rarity {
                    Text(rarity.title).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button {
                Task { await model.moveBadge(badge.badgeID, to: (position ?? 0) - 1) }
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless).handPointer()
            .disabled(badge.id == 22 || hidden || (position ?? 0) == 0)
            .accessibilityLabel(LocalizedString.string("settings.account.badgeMoveUp", badge.title))
            Button {
                Task { await model.moveBadge(badge.badgeID, to: (position ?? 0) + 1) }
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless).handPointer()
            .disabled(badge.id == 22 || hidden || position == nil
                      || position == model.badgeSettings.order.count - 1)
            .accessibilityLabel(LocalizedString.string("settings.account.badgeMoveDown", badge.title))
            Toggle(LocalizedString.string("settings.account.badgeShow", badge.title), isOn: Binding(
                get: { !hidden },
                set: { value in Task { await model.setBadgeHidden(badge.badgeID, !value) } }))
                .labelsHidden()
                .disabled(fixed || model.isSavingBadgeSettings)
        }
    }

    /// One connected account: the service's symbol and name, the account name, the flags
    /// Discord reports, and a remove button.
    private func connectionRow(_ connection: AccountConnection) -> some View {
        HStack(spacing: 10) {
            Image(systemName: connection.symbolName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
            VStack(alignment: .leading, spacing: 1) {
                Text(connection.serviceName).font(.callout.weight(.medium))
                Text(connection.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    if connection.isRevoked {
                        connectionBadge(LocalizedString.string("settings.account.connectionRevoked"))
                    } else if connection.verified == true {
                        connectionBadge(LocalizedString.string("settings.account.connectionVerified"))
                    }
                    if connection.isHidden {
                        connectionBadge(LocalizedString.string("settings.account.connectionHidden"))
                    }
                    if connection.showActivity == true {
                        connectionBadge(LocalizedString.string("settings.account.connectionActivity"))
                    }
                }
            }
            Spacer(minLength: 0)
            Button(LocalizedString.string("settings.account.connectionRemove")) {
                Task { await model.removeConnection(connection) }
            }
            .controlSize(.small)
            .disabled(model.isLoadingConnections)
        }
    }

    private func connectionBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }

    /// Opens one provider's authorization page in the default browser. The flow cannot
    /// call back into this app (its redirect is a discord.com page), so completing it
    /// there creates the connection server-side; the list refreshes on return.
    private func addConnection(_ kind: String) async {
        guard let url = await model.beginConnectionAuthorization(kind: kind) else { return }
        NSWorkspace.shared.open(url)
    }

    /// The avatar preview follows the typed names until they are saved.
    private var previewUser: User {
        var user = model.currentUser ?? User(id: 0, username: "you", displayName: LocalizedString.string("settings.account.placeholderDisplayName"), avatarHue: 0)
        if !username.isEmpty { user.username = username }
        if !displayName.isEmpty { user.displayName = displayName }
        return user
    }

    private var canSaveProfile: Bool {
        guard !savingProfile, let user = model.currentUser else { return false }
        guard AccountProfileValidation.usernameError(username) == nil,
              AccountProfileValidation.displayNameError(displayName) == nil else { return false }
        return username != user.username || displayName != user.displayName
    }

    private func load() {
        guard !loaded, let user = model.currentUser else { return }
        username = user.username
        displayName = user.displayName
        status = user.status == .offline ? .invisible : AccountStatus(rawValue: user.status.rawValue) ?? .online
        customStatusText = user.customStatusText ?? ""
        loaded = true
    }

    private func saveProfile() async {
        guard canSaveProfile, let user = model.currentUser else { return }
        savingProfile = true
        defer { savingProfile = false }
        await model.updateProfile(username: username == user.username ? nil : username,
                                  globalName: displayName == user.displayName ? nil : displayName,
                                  avatar: nil, clearAvatar: false)
    }

    private func saveStatus() async {
        savingSettings = true
        defer { savingSettings = false }
        let text = customStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
        let emoji = customStatusEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
        await model.updateAccountSettings(AccountSettingsPatch(
            status: status,
            customStatusText: text.isEmpty ? nil : text,
            customStatusEmoji: emoji.isEmpty ? nil : emoji,
            clearCustomStatus: text.isEmpty && emoji.isEmpty))
    }

    private func clearCustomStatus() async {
        savingSettings = true
        defer { savingSettings = false }
        customStatusText = ""
        customStatusEmoji = ""
        await model.updateAccountSettings(AccountSettingsPatch(clearCustomStatus: true))
    }

    /// Seeds the preference controls once, so a later projection refresh cannot
    /// overwrite an edit in progress.
    private func loadPreferences() {
        guard !preferencesLoaded, let settings = model.userSettings else { return }
        if let value = settings.theme { theme = value }
        if let value = settings.locale { locale = value }
        if let value = settings.messageDisplayCompact { compactMessages = value }
        if let value = settings.inlineAttachmentMedia { inlineAttachmentMedia = value }
        if let value = settings.renderEmbeds { renderEmbeds = value }
        if let value = settings.gifAutoPlay { gifAutoPlay = value }
        if let value = settings.animateEmoji { animateEmoji = value }
        preferencesLoaded = true
    }

    private func savePreferences() async {
        savingPreferences = true
        defer { savingPreferences = false }
        let trimmed = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        await model.setUserSettings(AccountSettingsPatch(
            theme: theme,
            locale: trimmed.isEmpty ? nil : trimmed,
            messageDisplayCompact: compactMessages,
            inlineAttachmentMedia: inlineAttachmentMedia,
            renderEmbeds: renderEmbeds,
            gifAutoPlay: gifAutoPlay,
            animateEmoji: animateEmoji))
    }
}
