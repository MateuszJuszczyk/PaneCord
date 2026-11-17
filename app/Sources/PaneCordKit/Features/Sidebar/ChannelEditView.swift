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
    @State private var kind: ChannelKind = .text
    @State private var parent: Snowflake?
    @State private var saving = false
    @State private var error: String?

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .edit(let channel):
            _name = State(initialValue: channel.name)
            _topic = State(initialValue: channel.topic ?? "")
            _nsfw = State(initialValue: channel.isNSFW)
            _kind = State(initialValue: channel.kind)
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
        kind == .text || kind == .announcement || kind == .forum
    }

    private var categories: [Channel] {
        guard let guildID else { return [] }
        return (model.channelsByGuild[guildID] ?? []).filter { $0.kind == .category }
    }

    private var title: String {
        switch mode {
        case .edit: "Edit Channel"
        case .create: "Create Channel"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            Form {
                TextField("Channel name", text: $name)
                if isTextLike {
                    TextField("Topic", text: $topic, axis: .vertical)
                        .lineLimit(2...4)
                    Toggle("Age-restricted (NSFW)", isOn: $nsfw)
                }
                if case .create = mode {
                    Picker("Type", selection: $kind) {
                        Text("Text").tag(ChannelKind.text)
                        Text("Announcement").tag(ChannelKind.announcement)
                        Text("Forum").tag(ChannelKind.forum)
                        Text("Voice").tag(ChannelKind.voice)
                        Text("Category").tag(ChannelKind.category)
                    }
                    if kind != .category {
                        Picker("Category", selection: $parent) {
                            Text("None").tag(Optional<Snowflake>.none)
                            ForEach(categories) { category in
                                Text(category.name).tag(Optional(category.id))
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: isTextLike ? 230 : 160)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 400)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 100, !trimmed.contains(where: { $0.isNewline }) else {
            error = "Channel names must be 1–100 characters on one line."
            return
        }
        saving = true
        error = nil
        Task {
            let success: Bool
            switch mode {
            case .edit(let channel):
                success = await model.editChannel(
                    channel,
                    name: trimmed,
                    topic: isTextLike ? (topic.isEmpty ? nil : topic) : nil,
                    clearTopic: isTextLike && topic.isEmpty,
                    slowmode: nil,
                    nsfw: isTextLike ? nsfw : nil)
            case .create(let guild, _):
                let created = await model.createChannel(
                    guild: guild,
                    name: trimmed,
                    kind: kind,
                    parent: kind == .category ? nil : parent,
                    topic: isTextLike && !topic.isEmpty ? topic : nil)
                success = created != nil
            }
            saving = false
            if success {
                dismiss()
            } else {
                error = "Discord rejected the change. Check your permissions and try again."
            }
        }
    }
}
