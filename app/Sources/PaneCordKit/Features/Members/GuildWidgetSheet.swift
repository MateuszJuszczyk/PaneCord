import SwiftUI

/// The guild's public widget: an enable switch, the invite channel it points at, and a
/// preview of the card a website would show. The preview is the anonymous payload, so it
/// carries no member ids.
struct GuildWidgetSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var enabled = false
    @State private var channel: Snowflake?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.widget.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.widget.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.widget.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                Toggle(LocalizedString.string("members.widget.enable"), isOn: $enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                HStack(spacing: 8) {
                    Text(LocalizedString.string("members.widget.channel")).font(.callout)
                    Menu(channelName) {
                        Button(LocalizedString.string("members.widget.noChannel")) { channel = nil }
                        ForEach(inviteChannels, id: \.id) { value in
                            Button("#\(value.name)") { channel = value.id }
                        }
                    }
                    .controlSize(.small)
                    .disabled(!enabled)
                    Spacer(minLength: 0)
                }
                Text(LocalizedString.string("members.widget.channelHint"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                preview
                if let error = model.widgetError {
                    HStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button(LocalizedString.string("members.widget.tryAgain")) { retry += 1 }.controlSize(.small)
                    }
                }
            }
            Divider()
            HStack {
                Spacer()
                Button(LocalizedString.string("members.widget.save")) { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(loading || saving)
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
    }

    private var settings: GuildWidgetSettings { model.widgetSettingsByGuild[guild] ?? GuildWidgetSettings() }

    private var inviteChannels: [Channel] {
        (model.channelsByGuild[guild] ?? []).filter { $0.kind == .text || $0.kind == .announcement }
    }

    private var channelName: String {
        guard let channel else { return LocalizedString.string("members.widget.noChannel") }
        return inviteChannels.first { $0.id == channel }.map { "#\($0.name)" }
            ?? LocalizedString.string("members.widget.unknownChannel")
    }

    /// The card a website would render, built from the anonymous payload.
    @ViewBuilder private var preview: some View {
        if let widget = model.widgetByGuild[guild] {
            VStack(alignment: .leading, spacing: 6) {
                Text(LocalizedString.string("members.widget.preview")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(widget.name).font(.callout.weight(.semibold))
                    Text(widget.presenceText).font(.caption).foregroundStyle(.secondary)
                    if !widget.channels.isEmpty {
                        Text(widget.channels.map { "#\($0.name)" }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let invite = widget.instantInvite {
                        Text(invite.absoluteString).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.06)))
            }
        } else {
            Text(LocalizedString.string(enabled ? "members.widget.previewUnavailable" : "members.widget.previewDisabled"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func load() async {
        loading = true
        await model.loadWidget(guild: guild)
        let current = settings
        enabled = current.enabled
        channel = current.channelID
        loading = false
    }

    private func save() async {
        saving = true
        await model.saveWidget(guild: guild, enabled: enabled, channel: channel)
        saving = false
    }
}
