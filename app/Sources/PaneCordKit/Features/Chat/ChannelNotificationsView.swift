import SwiftUI

struct ChannelNotificationsView: View {
    let guild: Snowflake
    let channel: Snowflake
    let service: any DiscordClientService
    @State private var settings: ChannelNotificationSettings?
    @State private var loading = true
    @State private var saving = false
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Channel Notifications").font(.headline)
            Divider()
            if loading {
                ProgressView("Loading settings…")
            } else if let settings, settings.known {
                Text("Message notifications").font(.subheadline.weight(.medium))
                ForEach([(UInt64(3), "Use server default"), (0, "All messages"), (1, "Only mentions"), (2, "Nothing")], id: \.0) { level, title in
                    Button { save(level: level) } label: {
                        HStack { Text(title); Spacer(); if (settings.messageNotifications ?? 3) == level { Image(systemName: "checkmark") } }
                    }.buttonStyle(.plain).disabled(saving)
                }
                if let level = settings.messageNotifications, level > 3 {
                    Text("Unknown notification level: \(level)").foregroundStyle(.secondary)
                }
                Divider()
                Toggle("Mute channel", isOn: Binding(get: { settings.muted ?? settings.guildMuted ?? false }, set: { save(muted: $0) }))
                    .disabled(saving || (settings.muted == nil && settings.guildMuted == nil))
                if settings.muted == nil { Text(settings.guildMuted == nil ? "Mute status is unavailable." : "Using server mute setting.").font(.caption).foregroundStyle(.secondary) }
                if saving { ProgressView("Saving…").controlSize(.small) }
            } else if settings != nil {
                Text("Notification settings are unknown.").foregroundStyle(.secondary)
                Button("Retry") { retry += 1 }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary)
                Button("Retry") { retry += 1 }.disabled(saving)
            }
        }
        .padding().frame(width: 260, alignment: .leading)
        .task(id: retry) { await load() }
    }

    private func load() async {
        loading = true; error = nil
        do {
            let result = try await service.readChannelNotifications(guild: guild, channel: channel)
            try Task.checkCancellation()
            settings = result
        } catch {
            if Task.isCancelled { return }
            self.error = ServiceErrorMessage.text(error)
        }
        loading = false
    }
    private func save(level: UInt64? = nil, muted: Bool? = nil) {
        saving = true; error = nil
        Task {
            do {
                let result = try await service.updateChannelNotifications(guild: guild, channel: channel, messageNotifications: level, muted: muted)
                guard !Task.isCancelled else { return }
                settings = result
            } catch { self.error = ServiceErrorMessage.text(error) }
            saving = false
        }
    }
}
