import SwiftUI
import UniformTypeIdentifiers

/// Client-side checks for the profile fields, so an invalid name never reaches the service.
enum AccountProfileValidation {
    static let usernameLength = 2...32
    static let displayNameLength = 1...32
    static let customStatusLimit = 128

    /// Discord's username rule: lowercase letters, digits, dot and underscore.
    static func usernameError(_ value: String) -> String? {
        guard usernameLength.contains(value.count) else { return "A username is 2 to 32 characters." }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._")
        guard value.allSatisfy({ allowed.contains($0) }) else {
            return "Use only a-z, 0-9, dot and underscore."
        }
        return nil
    }

    static func displayNameError(_ value: String) -> String? {
        displayNameLength.contains(value.count) ? nil : "A display name is 1 to 32 characters."
    }
}

/// Validates a picked avatar and turns it into the base64 data URI the core expects.
/// Discord's cap for an avatar image is 8 MB.
enum AvatarUpload {
    static let maxBytes = 8 * 1024 * 1024

    enum Failure: Error, Equatable {
        case unsupportedType
        case tooLarge
        case unreadable

        var message: String {
            switch self {
            case .unsupportedType: "Pick a PNG, JPEG or GIF image."
            case .tooLarge: "That image is larger than 8 MB."
            case .unreadable: "Couldn't read that file."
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
}

/// Profile and account preferences for the signed-in user.
struct MyAccountPane: View {
    @Environment(AppModel.self) private var model
    @State private var username = ""
    @State private var displayName = ""
    @State private var status: AccountStatus = .online
    @State private var customStatusText = ""
    @State private var customStatusEmoji = ""
    @State private var avatarError: String?
    @State private var importingAvatar = false
    @State private var savingProfile = false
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
            Section("Profile") {
                HStack(spacing: 12) {
                    AvatarView(user: previewUser, size: 56)
                    VStack(alignment: .leading, spacing: 6) {
                        Button("Change Avatar…") { importingAvatar = true }
                        Button("Remove Avatar") {
                            Task { await model.updateProfile(username: nil, globalName: nil, avatar: nil, clearAvatar: true) }
                        }
                        .disabled(model.currentUser?.avatarURL == nil)
                    }
                }
                TextField("Username", text: $username)
                if let error = AccountProfileValidation.usernameError(username) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
                TextField("Display name", text: $displayName)
                if let error = AccountProfileValidation.displayNameError(displayName) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
                if let avatarError {
                    Text(avatarError).font(.caption).foregroundStyle(.secondary)
                }
                Button(savingProfile ? "Saving…" : "Save") { Task { await saveProfile() } }
                    .disabled(!canSaveProfile)
            }
            Section("Status") {
                Picker("Status", selection: $status) {
                    ForEach(AccountStatus.allCases) { Text($0.title).tag($0) }
                }
                TextField("Custom status", text: $customStatusText)
                    .onChange(of: customStatusText) { _, value in
                        if value.count > AccountProfileValidation.customStatusLimit {
                            customStatusText = String(value.prefix(AccountProfileValidation.customStatusLimit))
                        }
                    }
                TextField("Emoji", text: $customStatusEmoji)
                Text("\(customStatusText.count)/\(AccountProfileValidation.customStatusLimit) characters.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(savingSettings ? "Saving…" : "Save Status") { Task { await saveStatus() } }
                        .disabled(savingSettings)
                    Button("Clear Custom Status") { Task { await clearCustomStatus() } }
                        .disabled(savingSettings)
                }
            }
            Section("Preferences") {
                Picker("Theme", selection: $theme) {
                    Text("Dark").tag("dark")
                    Text("Light").tag("light")
                }
                TextField("Locale", text: $locale)
                Toggle("Compact messages", isOn: $compactMessages)
                Toggle("Inline attachment media", isOn: $inlineAttachmentMedia)
                Toggle("Show embeds", isOn: $renderEmbeds)
                Toggle("Autoplay GIFs", isOn: $gifAutoPlay)
                Toggle("Animate emoji", isOn: $animateEmoji)
                Button(savingPreferences ? "Saving…" : "Save Preferences") { Task { await savePreferences() } }
                    .disabled(savingPreferences)
            }
            if let error = model.accountSettingsError {
                Section {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 470)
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
    }

    /// The avatar preview follows the typed names until they are saved.
    private var previewUser: User {
        var user = model.currentUser ?? User(id: 0, username: "you", displayName: "You", avatarHue: 0)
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
        status = AccountStatus(rawValue: user.status.rawValue) ?? .online
        customStatusText = user.activities.first ?? ""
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
