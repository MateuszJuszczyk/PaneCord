import SwiftUI

/// The forum settings of the channel being edited: what was read, and what the form holds now.
@MainActor @Observable final class ForumSettingsDraft {
    var settings = ForumSettings()
    /// A unicode emoji, or a custom emoji's ID. Empty means no default reaction.
    var reaction = ""
    private(set) var loaded: ForumSettings?
    private(set) var error: String?
    private(set) var loading = false

    func load(channel: Snowflake, service: any DiscordClientService) async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let value = try await service.forumSettings(channel: channel)
            try Task.checkCancellation()
            adopt(value)
        } catch {
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
        }
    }

    func adopt(_ value: ForumSettings) {
        loaded = value
        settings = value
        reaction = value.defaultReaction?.fieldText ?? ""
    }

    /// The settings as they would be sent.
    var edited: ForumSettings {
        var value = settings
        value.defaultReaction = Self.emoji(from: reaction)
        return value
    }

    /// Nothing is written until the settings were read, so a failed read cannot blank them.
    var isDirty: Bool { loaded.map { edited != $0 } ?? false }
    var isValid: Bool { edited.guidelines.count <= 4096 }

    nonisolated static func emoji(from text: String) -> ForumTagEmoji? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy(\.isASCII), let id = UInt64(trimmed), id > 0 { return .custom(id) }
        return .unicode(trimmed)
    }
}

struct ForumSettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var draft: ForumSettingsDraft
    let channel: Snowflake

    var body: some View {
        Section(LocalizedString.string("sidebar.forum.title")) {
            if draft.loaded == nil {
                if let error = draft.error {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    Button(LocalizedString.string("common.retry")) { Task { await draft.load(channel: channel, service: model.service) } }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                }
            } else {
                TextField(LocalizedString.string("sidebar.forum.guidelines"), text: $draft.settings.guidelines, axis: .vertical)
                    .lineLimit(2...6)
                TextField(LocalizedString.string("sidebar.forum.reaction"), text: $draft.reaction)
                    .help(LocalizedString.string("sidebar.forum.reactionHelp"))
                Picker(LocalizedString.string("sidebar.forum.sort"), selection: $draft.settings.defaultSortOrder) {
                    Text(LocalizedString.string("sidebar.forum.unset")).tag(Optional<Int>.none)
                    Text(LocalizedString.string("sidebar.forum.sort.activity")).tag(Optional(0))
                    Text(LocalizedString.string("sidebar.forum.sort.created")).tag(Optional(1))
                }
                Picker(LocalizedString.string("sidebar.forum.layout"), selection: $draft.settings.defaultLayout) {
                    Text(LocalizedString.string("sidebar.forum.unset")).tag(0)
                    Text(LocalizedString.string("sidebar.forum.layout.list")).tag(1)
                    Text(LocalizedString.string("sidebar.forum.layout.gallery")).tag(2)
                }
                Toggle(LocalizedString.string("sidebar.forum.requireTag"), isOn: $draft.settings.requireTag)
                Picker(LocalizedString.string("sidebar.forum.threadSlowmode"), selection: $draft.settings.defaultThreadSlowmode) {
                    ForEach(ChannelEditView.slowmodeChoices, id: \.self) { Text(ChannelEditView.slowmodeLabel($0)).tag($0) }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: draft.loaded == nil)
        .task { if draft.loaded == nil { await draft.load(channel: channel, service: model.service) } }
    }
}
