import SwiftUI

/// Edit an existing guild channel or create a new one. The core enforces the
/// actual permissions; this sheet only validates local shape.
struct ChannelEditView: View {
    enum Mode {
        case edit(Channel)
        case create(guild: Snowflake, parent: Snowflake?)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var mode: Mode
    @State private var name = ""
    @State private var topic = ""
    @State private var nsfw = false
    @State private var slowmode = 0
    @State private var kind: ChannelKind = .text
    @State private var parent: Snowflake?
    @State private var saving = false
    @State private var error: String?
    @State private var showingPermissions = false
    @State private var showingWebhooks = false
    @State private var region: String?
    @State private var forum = ForumSettingsDraft()

    /// Discord only accepts these cooldowns, in seconds.
    static let slowmodeChoices = [0, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 21600]

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .edit(let channel):
            _name = State(initialValue: channel.name)
            _topic = State(initialValue: channel.topic ?? "")
            _nsfw = State(initialValue: channel.isNSFW)
            _slowmode = State(initialValue: channel.slowmode)
            _kind = State(initialValue: channel.kind)
            _region = State(initialValue: channel.rtcRegion)
        case .create(_, let parent):
            _parent = State(initialValue: parent)
        }
    }

    private var guildID: Snowflake? {
        switch mode {
        case .edit(let channel): channel.guildID
        case .create(let guild, _): guild
        }
    }

    private var isTextLike: Bool {
        kind == .text || kind == .announcement || kind.holdsPosts
    }

    /// Only a voice or stage channel carries an RTP region.
    private var isVoiceLike: Bool {
        kind == .voice || kind == .stage
    }

    /// The regions the picker offers: the guild's own subset when it was read, otherwise the
    /// global list.
    private var regions: [VoiceRegion] {
        guard let guildID else { return model.voiceRegions }
        return model.regions(for: guildID)
    }

    /// The forum whose own settings the sheet edits; its guidelines replace the topic field.
    private var editedForum: Channel? {
        if case .edit(let channel) = mode, channel.kind.holdsPosts { return channel }
        return nil
    }

    private var categories: [Channel] {
        guard let guildID else { return [] }
        return (model.channelsByGuild[guildID] ?? []).filter { $0.kind == .category }
    }

    private var title: String {
        switch mode {
        case .edit: LocalizedString.string("sidebar.channel.editTitle")
        case .create: LocalizedString.string("sidebar.channel.createTitle")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            Form {
                TextField(LocalizedString.string("sidebar.channel.nameField"), text: $name)
                if isTextLike {
                    if editedForum == nil {
                        TextField(LocalizedString.string("sidebar.channel.topicField"), text: $topic, axis: .vertical)
                            .lineLimit(2...4)
                    }
                    Toggle(LocalizedString.string("sidebar.channel.ageRestricted"), isOn: $nsfw)
                    if case .edit = mode {
                        Picker(LocalizedString.string("chat.composer.slowmodeLabel"), selection: $slowmode) {
                            ForEach(Self.slowmodeChoices, id: \.self) { seconds in
                                Text(Self.slowmodeLabel(seconds)).tag(seconds)
                            }
                        }
                    }
                }
                if isVoiceLike {
                    Picker(LocalizedString.string("sidebar.region.label"), selection: $region) {
                        Text(LocalizedString.string("sidebar.region.automatic"))
                            .tag(Optional<String>.none)
                        ForEach(regions) { region in
                            Text(region.label).tag(Optional(region.id))
                        }
                    }
                    .disabled(saving)
                    .help(LocalizedString.string("sidebar.region.help"))
                    if let voiceRegionError = model.voiceRegionError {
                        Text(voiceRegionError).font(.caption).foregroundStyle(.red)
                    }
                    if case .edit(let channel) = mode, region != channel.rtcRegion {
                        Text(LocalizedString.string("sidebar.region.pending"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if case .create = mode {
                    Picker(LocalizedString.string("sidebar.channel.type"), selection: $kind) {
                        Text(LocalizedString.string("sidebar.channelKind.text")).tag(ChannelKind.text)
                        Text(LocalizedString.string("sidebar.channelKind.announcement")).tag(ChannelKind.announcement)
                        Text(LocalizedString.string("sidebar.channelKind.forum")).tag(ChannelKind.forum)
                        Text(LocalizedString.string("sidebar.channelKind.voice")).tag(ChannelKind.voice)
                        Text(LocalizedString.string("sidebar.channelKind.stage")).tag(ChannelKind.stage)
                        Text(LocalizedString.string("sidebar.channelKind.category")).tag(ChannelKind.category)
                    }
                    if kind != .category {
                        Picker(LocalizedString.string("sidebar.channelKind.category"), selection: $parent) {
                            Text(LocalizedString.string("sidebar.channelKind.none")).tag(Optional<Snowflake>.none)
                            ForEach(categories) { category in
                                Text(category.name).tag(Optional(category.id))
                            }
                        }
                    }
                }
                if let editedForum { ForumSettingsSection(draft: forum, channel: editedForum.id) }
            }
            .formStyle(.grouped)
            // Fixed per channel kind, so reading the forum settings does not resize the sheet.
            .frame(height: editedForum != nil ? 420 : (isTextLike ? 230 : (isVoiceLike ? 200 : 160)))
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                // A new channel has no id yet, so it has no overwrites to edit.
                if case .edit = mode {
                    Button(LocalizedString.string("sidebar.permissions.open")) { showingPermissions = true }
                        .disabled(saving)
                        .help(LocalizedString.string("sidebar.permissions.openHint"))
                    Button(LocalizedString.string("sidebar.webhooks.open")) { showingWebhooks = true }
                        .disabled(saving || !isTextLike)
                        .help(LocalizedString.string("sidebar.webhooks.openHelp"))
                }
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(LocalizedString.string(saving ? "settings.common.saving" : "settings.common.save")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !forum.isValid)
            }
        }
        .padding(18)
        .frame(width: 400)
        .task {
            // The picker needs the region list, which is read once per open.
            guard isVoiceLike else { return }
            await model.loadVoiceRegions()
            if let guildID { await model.loadGuildVoiceRegions(for: guildID) }
        }
        .sheet(isPresented: $showingPermissions) {
            if case .edit(let channel) = mode {
                ChannelPermissionsView(channel: channel)
            }
        }
        .sheet(isPresented: $showingWebhooks) {
            if case .edit(let channel) = mode {
                WebhooksView(channel: channel)
            }
        }
    }

    /// Cooldown labels match the Discord client: seconds under a minute, then minutes and hours.
    static func slowmodeLabel(_ seconds: Int) -> String {
        switch seconds {
        case 0: LocalizedString.string("settings.common.off")
        case 1..<60: Duration.seconds(seconds).localized(in: .seconds)
        case 60..<3600: Duration.seconds(seconds).localized(in: .minutes)
        default: Duration.seconds(seconds).localized(in: .hours)
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 100, !trimmed.contains(where: { $0.isNewline }) else {
            error = LocalizedString.string("sidebar.channel.nameInvalid")
            return
        }
        saving = true
        error = nil
        Task {
            let success: Bool
            switch mode {
            case .edit(let channel):
                // A forum's topic is its guidelines, written with the other forum settings.
                let writesTopic = isTextLike && !channel.kind.holdsPosts
                var accepted = await model.editChannel(
                    channel,
                    name: trimmed,
                    topic: writesTopic ? (topic.isEmpty ? nil : topic) : nil,
                    clearTopic: writesTopic && topic.isEmpty,
                    slowmode: slowmode == channel.slowmode ? nil : slowmode,
                    nsfw: isTextLike ? nsfw : nil)
                if accepted, channel.kind.holdsPosts, forum.isDirty {
                    accepted = await model.saveForumSettings(channel, forum.edited)
                    if accepted { forum.adopt(forum.edited) }
                }
                success = accepted
                // The region is a separate route, so it is written only when it changed.
                if success, isVoiceLike, region != channel.rtcRegion {
                    let applied = await model.setChannelRegion(channel, region: region)
                    if !applied { error = model.voiceRegionError }
                }
            case .create(let guild, _):
                let created = await model.createChannel(
                    guild: guild,
                    name: trimmed,
                    kind: kind,
                    parent: kind == .category ? nil : parent,
                    topic: isTextLike && !topic.isEmpty ? topic : nil,
                    region: isVoiceLike ? region : nil)
                success = created != nil
            }
            saving = false
            if success {
                dismiss()
            } else {
                error = LocalizedString.string("sidebar.channel.saveFailed")
            }
        }
    }
}
