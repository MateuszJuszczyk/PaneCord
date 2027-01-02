import SwiftUI

/// The guild welcome screen: a welcome message, up to five channel rows and an enable
/// toggle. The sheet checks the same limits the core enforces, so an update it would
/// reject never leaves the app.
struct WelcomeScreenView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var saving = false
    @State private var description = ""
    @State private var enabled = true
    @State private var rows: [Row] = []

    /// One editable channel row. `emojiID` is carried through so a save keeps an emoji the
    /// sheet does not edit.
    private struct Row: Identifiable {
        let id = UUID()
        var channel: Snowflake?
        var description = ""
        var emojiID: Snowflake?
        var emojiName = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.welcome.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.welcome.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.welcome.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else {
                SheetScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        descriptionField
                        channelRows
                        Toggle(LocalizedString.string("members.welcome.enabledToggle"), isOn: $enabled)
                            .toggleStyle(.checkbox)
                    }
                }
                .frame(height: 320)
                footer
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
    }

    private var descriptionField: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField(LocalizedString.string("members.welcome.descriptionField"), text: $description, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
            counter(description.count, limit: WelcomeScreen.Limits.descriptionLength)
        }
    }

    private var channelRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(LocalizedString.string("members.welcome.channelsSection"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(LocalizedString.string("members.welcome.addChannel"), systemImage: "plus") { addRow() }
                    .controlSize(.small)
                    .disabled(rows.count >= WelcomeScreen.Limits.channelCount)
            }
            ForEach($rows) { $row in
                rowEditor($row)
            }
        }
    }

    private func rowEditor(_ row: Binding<Row>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Picker(LocalizedString.string("members.welcome.channelField"), selection: row.channel) {
                    Text(LocalizedString.string("members.welcome.chooseChannel")).tag(Optional<Snowflake>.none)
                    ForEach(welcomeChannels) { channel in
                        Text(channel.name).tag(Optional(channel.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                Button(LocalizedString.string("members.welcome.remove"), systemImage: "minus.circle", role: .destructive) {
                    remove(row.wrappedValue.id)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plainHand)
                .help(LocalizedString.string("members.welcome.removeHelp"))
            }
            HStack(spacing: 6) {
                TextField(LocalizedString.string("members.welcome.channelDescriptionField"), text: row.description)
                    .textFieldStyle(.roundedBorder)
                TextField(LocalizedString.string("members.welcome.emojiField"), text: row.emojiName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
            }
            counter(row.wrappedValue.description.count, limit: WelcomeScreen.Limits.channelDescriptionLength)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let failure = validationFailure {
                Text(failure.message).font(.caption).foregroundStyle(.secondary)
            } else if let error = model.welcomeScreenError {
                Text(error).font(.caption).foregroundStyle(.secondary)
                Button(LocalizedString.string("members.welcome.tryAgain")) { retry += 1 }.controlSize(.small)
            }
            Spacer(minLength: 0)
            Button(saving
                   ? LocalizedString.string("members.welcome.saving")
                   : LocalizedString.string("members.welcome.save")) { save() }
                .controlSize(.small)
                .disabled(saving || validationFailure != nil)
        }
    }

    private func counter(_ count: Int, limit: Int) -> some View {
        Text(LocalizedString.string("members.welcome.counter", count, limit))
            .font(.caption2)
            .foregroundStyle(count > limit ? Color.red : Color.secondary)
    }

    /// Text and announcement channels, in sidebar order.
    private var welcomeChannels: [Channel] {
        (model.channelsByGuild[guild] ?? [])
            .filter(\.kind.isMessageable)
            .sorted { $0.position < $1.position }
    }

    /// The screen the sheet would save, with rows that have no channel left out.
    private var draft: WelcomeScreen {
        WelcomeScreen(
            guildID: guild,
            description: description.isEmpty ? nil : description,
            channels: rows.compactMap { row in
                guard let channel = row.channel else { return nil }
                let emoji = row.emojiName.trimmingCharacters(in: .whitespacesAndNewlines)
                return WelcomeChannel(channelID: channel, description: row.description,
                                      emojiID: emoji.isEmpty ? nil : row.emojiID,
                                      emojiName: emoji.isEmpty ? nil : emoji)
            })
    }

    /// A row with no channel chosen is reported before the core's own checks, because the
    /// draft drops it and the user would otherwise save a screen missing that row.
    private var validationFailure: WelcomeScreen.ValidationFailure? {
        if rows.contains(where: { $0.channel == nil }) { return .missingChannel }
        return draft.validationFailure
    }

    private func load() async {
        loading = true
        await model.loadWelcomeScreen(guild: guild)
        if Task.isCancelled { return }
        apply(model.welcomeScreensByGuild[guild])
        loading = false
    }

    private func apply(_ screen: WelcomeScreen?) {
        guard let screen else { return }
        description = screen.description ?? ""
        enabled = screen.isEnabled
        rows = screen.channels.map {
            Row(channel: $0.channelID, description: $0.description,
                emojiID: $0.emojiID, emojiName: $0.emojiName ?? "")
        }
    }

    private func addRow() {
        guard rows.count < WelcomeScreen.Limits.channelCount else { return }
        let taken = Set(rows.compactMap(\.channel))
        rows.append(Row(channel: welcomeChannels.first { !taken.contains($0.id) }?.id))
    }

    private func remove(_ id: UUID) {
        rows.removeAll { $0.id == id }
    }

    private func save() {
        guard !saving, validationFailure == nil else { return }
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : description
        let channels = draft.channels
        saving = true
        Task {
            await model.saveWelcomeScreen(guild, description: text, channels: channels, enabled: enabled)
            if !Task.isCancelled, model.welcomeScreenError == nil {
                apply(model.welcomeScreensByGuild[guild])
            }
            saving = false
        }
    }
}
