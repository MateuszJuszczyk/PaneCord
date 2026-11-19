import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Client-side checks for the server-settings fields, so an invalid value never reaches
/// the service. The core enforces the same limits.
enum GuildSettingsValidation {
    static let nameLength = 2...100
    static let descriptionLimit = 300
    /// Discord's five AFK timeouts, in seconds.
    static let afkTimeouts: [UInt32] = [60, 300, 900, 1800, 3600]

    static func nameError(_ value: String) -> String? {
        nameLength.contains(value.count) ? nil : LocalizedString.string("members.settings.nameLengthError")
    }

    static func descriptionError(_ value: String) -> String? {
        value.count <= descriptionLimit ? nil : LocalizedString.string("members.settings.descriptionLengthError")
    }

    /// "5 minutes", "1 hour", so the picker reads as a sentence.
    static func timeoutTitle(_ seconds: UInt32) -> String {
        switch seconds {
        case 60: LocalizedString.string("members.settings.timeout.oneMinute")
        case 300: LocalizedString.string("members.settings.timeout.fiveMinutes")
        case 900: LocalizedString.string("members.settings.timeout.fifteenMinutes")
        case 1800: LocalizedString.string("members.settings.timeout.thirtyMinutes")
        case 3600: LocalizedString.string("members.settings.timeout.oneHour")
        default: LocalizedString.string("members.settings.timeout.seconds", Int(seconds))
        }
    }

    /// The nearest preset for a value the core reported, so the picker always has a tag.
    static func nearestTimeout(_ seconds: UInt32?) -> UInt32 {
        guard let seconds else { return 300 }
        return afkTimeouts.min { abs(Int($0) - Int(seconds)) < abs(Int($1) - Int(seconds)) } ?? 300
    }
}

/// Server settings: the name, the images, the description and the moderation and
/// notification defaults. Every control is seeded once from the projection, so a later
/// refresh cannot overwrite an edit in progress.
struct GuildSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var name = ""
    @State private var description = ""
    @State private var verificationLevel: UInt8 = 0
    @State private var defaultNotifications: UInt8 = 0
    @State private var explicitFilter: UInt8 = 0
    @State private var afkChannel: Snowflake?
    @State private var afkTimeout: UInt32 = 300
    @State private var systemChannel: Snowflake?
    @State private var suppressJoins = false
    @State private var suppressBoosts = false
    @State private var mfaLevel: UInt8 = 0
    @State private var locale = ""
    @State private var icon: String?
    @State private var clearIcon = false
    @State private var banner: String?
    @State private var clearBanner = false
    @State private var splash: String?
    @State private var clearSplash = false
    @State private var importing: ImageSlot?
    @State private var imageError: String?
    @State private var loaded = false
    @State private var vanityCode = ""
    @State private var vanityLoaded = false

    /// Which image the file importer is filling.
    private enum ImageSlot: String, Identifiable {
        case icon, banner, splash
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.settings.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.settings.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.settings.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        identity
                        Divider()
                        moderation
                        Divider()
                        channels
                        Divider()
                        advanced
                        Divider()
                        vanity
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 340)
                if let error = model.guildSettingsError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                if let imageError {
                    Text(imageError).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(LocalizedString.string("members.settings.save")) { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(loading || model.isSavingGuildSettings || !canSave)
            }
        }
        .padding(16)
        .frame(width: 520)
        .task { await load() }
        .fileImporter(isPresented: Binding(get: { importing != nil },
                                           set: { if !$0 { importing = nil } }),
                      allowedContentTypes: [.png, .jpeg, .gif]) { result in
            guard let slot = importing else { return }
            importing = nil
            switch result {
            case .success(let url):
                do {
                    let data = try AvatarUpload.dataURI(for: url)
                    imageError = nil
                    switch slot {
                    case .icon: icon = data; clearIcon = false
                    case .banner: banner = data; clearBanner = false
                    case .splash: splash = data; clearSplash = false
                    }
                } catch {
                    imageError = (error as? AvatarUpload.Failure)?.message ?? AvatarUpload.Failure.unreadable.message
                }
            case .failure:
                imageError = AvatarUpload.Failure.unreadable.message
            }
        }
    }

    private var settings: GuildSettings? { model.guildSettingsByGuild[guild] }

    private var canSave: Bool {
        GuildSettingsValidation.nameError(name) == nil
            && GuildSettingsValidation.descriptionError(description) == nil
    }

    private var textChannels: [Channel] {
        (model.channelsByGuild[guild] ?? []).filter { $0.kind == .text || $0.kind == .announcement }
    }

    private var voiceChannels: [Channel] {
        (model.channelsByGuild[guild] ?? []).filter { $0.kind == .voice || $0.kind == .stage }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedString.string("members.settings.identitySection")).font(.callout.bold())
            TextField(LocalizedString.string("members.settings.nameField"), text: $name)
            if let error = GuildSettingsValidation.nameError(name) {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            TextField(LocalizedString.string("members.settings.descriptionField"), text: $description)
            if let error = GuildSettingsValidation.descriptionError(description) {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            imageRow(LocalizedString.string("members.settings.icon"), slot: .icon,
                     hasImage: settings?.iconURL != nil, cleared: clearIcon)
            imageRow(LocalizedString.string("members.settings.banner"), slot: .banner,
                     hasImage: settings?.bannerURL != nil, cleared: clearBanner)
            imageRow(LocalizedString.string("members.settings.splash"), slot: .splash,
                     hasImage: settings?.splashURL != nil, cleared: clearSplash)
        }
    }

    private func imageRow(_ title: String, slot: ImageSlot, hasImage: Bool, cleared: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.callout)
            Button(LocalizedString.string("members.settings.chooseImage")) { importing = slot }
                .controlSize(.small)
            Button(LocalizedString.string("members.settings.clearImage")) {
                switch slot {
                case .icon: clearIcon = true; icon = nil
                case .banner: clearBanner = true; banner = nil
                case .splash: clearSplash = true; splash = nil
                }
            }
            .controlSize(.small)
            .disabled(!hasImage || cleared)
            Spacer(minLength: 0)
        }
    }

    private var moderation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedString.string("members.settings.moderationSection")).font(.callout.bold())
            Picker(LocalizedString.string("members.settings.verificationLevel"), selection: $verificationLevel) {
                Text(LocalizedString.string("members.settings.verification.none")).tag(UInt8(0))
                Text(LocalizedString.string("members.settings.verification.low")).tag(UInt8(1))
                Text(LocalizedString.string("members.settings.verification.medium")).tag(UInt8(2))
                Text(LocalizedString.string("members.settings.verification.high")).tag(UInt8(3))
                Text(LocalizedString.string("members.settings.verification.highest")).tag(UInt8(4))
            }
            Picker(LocalizedString.string("members.settings.explicitFilter"), selection: $explicitFilter) {
                Text(LocalizedString.string("members.settings.filter.disabled")).tag(UInt8(0))
                Text(LocalizedString.string("members.settings.filter.noRoles")).tag(UInt8(1))
                Text(LocalizedString.string("members.settings.filter.all")).tag(UInt8(2))
            }
            Picker(LocalizedString.string("members.settings.mfaLevel"), selection: $mfaLevel) {
                Text(LocalizedString.string("members.settings.mfa.none")).tag(UInt8(0))
                Text(LocalizedString.string("members.settings.mfa.elevated")).tag(UInt8(1))
            }
        }
    }

    private var channels: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedString.string("members.settings.channelsSection")).font(.callout.bold())
            Picker(LocalizedString.string("members.settings.defaultNotifications"),
                   selection: $defaultNotifications) {
                Text(LocalizedString.string("members.settings.notifications.all")).tag(UInt8(0))
                Text(LocalizedString.string("members.settings.notifications.mentions")).tag(UInt8(1))
            }
            HStack(spacing: 8) {
                Text(LocalizedString.string("members.settings.systemChannel")).font(.callout)
                Menu(channelName(systemChannel)) {
                    Button(LocalizedString.string("members.settings.noChannel")) { systemChannel = nil }
                    ForEach(textChannels, id: \.id) { channel in
                        Button("#\(channel.name)") { systemChannel = channel.id }
                    }
                }
                .controlSize(.small)
                Spacer(minLength: 0)
            }
            Toggle(LocalizedString.string("members.settings.suppressJoins"), isOn: $suppressJoins)
            Toggle(LocalizedString.string("members.settings.suppressBoosts"), isOn: $suppressBoosts)
            HStack(spacing: 8) {
                Text(LocalizedString.string("members.settings.afkChannel")).font(.callout)
                Menu(channelName(afkChannel)) {
                    Button(LocalizedString.string("members.settings.noChannel")) { afkChannel = nil }
                    ForEach(voiceChannels, id: \.id) { channel in
                        Button(channel.name) { afkChannel = channel.id }
                    }
                }
                .controlSize(.small)
                Spacer(minLength: 0)
            }
            Picker(LocalizedString.string("members.settings.afkTimeout"), selection: $afkTimeout) {
                ForEach(GuildSettingsValidation.afkTimeouts, id: \.self) { seconds in
                    Text(GuildSettingsValidation.timeoutTitle(seconds)).tag(seconds)
                }
            }
        }
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedString.string("members.settings.advancedSection")).font(.callout.bold())
            TextField(LocalizedString.string("members.settings.localeField"), text: $locale)
            Text(LocalizedString.string("members.settings.localeHint"))
                .font(.caption).foregroundStyle(.secondary)
            if let settings, settings.isCommunity {
                Text(LocalizedString.string("members.settings.communityNote"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The vanity invite is a separate endpoint from the rest of the sheet, so it has its own
    /// field and its own button rather than riding on the main Save.
    private var vanity: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedString.string("members.settings.vanitySection")).font(.callout.bold())
            HStack(spacing: 8) {
                TextField(LocalizedString.string("members.settings.vanityField"), text: $vanityCode)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .onChange(of: vanityCode) { _, value in
                        let lowered = value.lowercased()
                        if lowered != value { vanityCode = lowered }
                    }
                Button(LocalizedString.string("members.settings.vanityClaim")) {
                    Task { await saveVanity() }
                }
                .disabled(model.isSavingVanity || GuildVanityValidation.codeError(vanityCode) != nil)
            }
            if let claimed = model.vanityURLByGuild[guild], claimed.isClaimed, let url = claimed.url {
                HStack(spacing: 8) {
                    Text(url.absoluteString).font(.caption).textSelection(.enabled)
                    Button(LocalizedString.string("members.settings.vanityCopy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                    .controlSize(.small)
                    Spacer()
                    Text(LocalizedString.string("members.settings.vanityUses", claimed.uses))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if vanityCode.isEmpty {
                Text(LocalizedString.string("members.settings.vanityHint"))
                    .font(.caption).foregroundStyle(.secondary)
            } else if let error = GuildVanityValidation.codeError(vanityCode) {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.vanityError {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func channelName(_ id: Snowflake?) -> String {
        guard let id else { return LocalizedString.string("members.settings.noChannel") }
        let all = (model.channelsByGuild[guild] ?? [])
        return all.first { $0.id == id }.map { $0.kind == .text || $0.kind == .announcement ? "#\($0.name)" : $0.name }
            ?? LocalizedString.string("members.settings.unknownChannel")
    }

    private func load() async {
        guard !loaded else { return }
        let value = await model.guildSettings(for: guild)
        loading = false
        guard let value else { return }
        name = value.name
        description = value.description ?? ""
        verificationLevel = value.verificationLevel ?? 0
        defaultNotifications = value.defaultMessageNotifications ?? 0
        explicitFilter = value.explicitContentFilter ?? 0
        afkChannel = value.afkChannelID
        afkTimeout = GuildSettingsValidation.nearestTimeout(value.afkTimeout)
        systemChannel = value.systemChannelID
        let flags = value.systemChannelFlags ?? 0
        suppressJoins = flags & 1 != 0
        suppressBoosts = flags & 2 != 0
        mfaLevel = value.mfaLevel ?? 0
        locale = value.preferredLocale ?? ""
        loaded = true
        await loadVanity()
    }

    /// The vanity read is a second round trip, so it runs after the settings are on screen
    /// rather than holding the whole sheet behind it.
    private func loadVanity() async {
        guard !vanityLoaded else { return }
        vanityLoaded = true
        vanityCode = await model.vanityURL(for: guild)?.code ?? ""
    }

    private func saveVanity() async {
        if await model.updateVanityURL(code: vanityCode, guild: guild) {
            vanityCode = model.vanityURLByGuild[guild]?.code ?? ""
        }
    }

    private func save() async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        var flags: UInt8 = 0
        if suppressJoins { flags |= 1 }
        if suppressBoosts { flags |= 2 }
        let patch = GuildSettingsPatch(
            name: trimmedName,
            icon: icon, clearIcon: clearIcon,
            banner: banner, clearBanner: clearBanner,
            splash: splash, clearSplash: clearSplash,
            description: trimmedDescription.isEmpty ? nil : trimmedDescription,
            clearDescription: trimmedDescription.isEmpty && settings?.description != nil,
            verificationLevel: verificationLevel,
            defaultMessageNotifications: defaultNotifications,
            explicitContentFilter: explicitFilter,
            afkChannelID: afkChannel, clearAFKChannel: afkChannel == nil && settings?.afkChannelID != nil,
            afkTimeout: afkTimeout,
            systemChannelID: systemChannel,
            clearSystemChannel: systemChannel == nil && settings?.systemChannelID != nil,
            systemChannelFlags: flags,
            mfaLevel: mfaLevel,
            preferredLocale: trimmedLocale.isEmpty ? nil : trimmedLocale)
        if await model.updateGuildSettings(patch, guild: guild) {
            clearIcon = false; clearBanner = false; clearSplash = false
            icon = nil; banner = nil; splash = nil
            dismiss()
        }
    }
}
