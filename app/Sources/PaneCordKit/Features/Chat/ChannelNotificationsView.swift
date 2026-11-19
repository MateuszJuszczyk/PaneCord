import Observation
import SwiftUI

struct ChannelNotificationsView: View {
    @State private var model: ChannelNotificationsModel

    init(guild: Snowflake, channel: Snowflake, service: any DiscordClientService) {
        _model = State(initialValue: ChannelNotificationsModel(guild: guild, channel: channel, service: service))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Channel Notifications").font(.headline)
            Divider()
            if model.loading {
                ProgressView("Loading settings…")
            } else if let settings = model.settings, settings.known {
                Text("Message notifications").font(.subheadline.weight(.medium))
                ForEach([(UInt64(3), "Use server default"), (0, "All messages"), (1, "Only mentions"), (2, "Nothing")], id: \.0) { level, title in
                    Button { Task { await model.save(level: level) } } label: {
                        HStack { Text(title); Spacer(); if (settings.messageNotifications ?? 3) == level { Image(systemName: "checkmark") } }
                    }.buttonStyle(.plain).disabled(model.saving)
                }
                if let level = settings.messageNotifications, level > 3 {
                    Text("Unknown notification level: \(level)").foregroundStyle(.secondary)
                }
                Divider()
                Toggle("Mute channel", isOn: Binding(get: { isMuted(settings) }, set: { value in Task { await model.save(muted: value) } }))
                    .disabled(model.saving || (settings.muted == nil && settings.guildMuted == nil))
                if settings.muted == nil { Text(settings.guildMuted == nil ? "Mute status is unavailable." : "Using server mute setting.").font(.caption).foregroundStyle(.secondary) }
                if model.saving { ProgressView("Saving…").controlSize(.small) }
                Divider()
                Text("Mute duration").font(.subheadline.weight(.medium))
                ForEach(ChannelMuteDuration.all) { option in
                    Button { Task { await model.mute(for: option) } } label: {
                        HStack { Text(option.title); Spacer(); if isSelected(option, settings) { Image(systemName: "checkmark") } }
                    }.buttonStyle(.plain).disabled(model.saving)
                }
                Button { Task { await model.useServerDefault() } } label: {
                    HStack { Text("Use server default"); Spacer(); if usesServerDefault(settings) { Image(systemName: "checkmark") } }
                }.buttonStyle(.plain).disabled(model.saving)
                if let window = settings.muteWindow, isMuted(settings) {
                    Text(windowDescription(window)).font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                Toggle("Suppress @everyone", isOn: Binding(get: { settings.suppressEveryone ?? false }, set: { value in Task { await model.save(suppressEveryone: value) } }))
                    .disabled(model.saving || !isMuted(settings))
                Toggle("Suppress role mentions", isOn: Binding(get: { settings.suppressRoles ?? false }, set: { value in Task { await model.save(suppressRoles: value) } }))
                    .disabled(model.saving || !isMuted(settings))
            } else if model.settings != nil {
                Text("Notification settings are unknown.").foregroundStyle(.secondary)
                Button("Retry") { model.reload() }
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.secondary)
                Button("Retry") { model.reload() }.disabled(model.saving)
            }
        }
        .padding().frame(width: 260, alignment: .leading)
        .task(id: model.retry) { await model.load() }
    }

    private func isMuted(_ settings: ChannelNotificationSettings) -> Bool {
        settings.muted ?? settings.guildMuted ?? false
    }

    private func isSelected(_ option: ChannelMuteDuration, _ settings: ChannelNotificationSettings) -> Bool {
        isMuted(settings) && (settings.muteWindow?.selectedTimeWindow ?? 0) == option.seconds
    }

    private func usesServerDefault(_ settings: ChannelNotificationSettings) -> Bool {
        !isMuted(settings) && (settings.muteWindow?.selectedTimeWindow ?? 0) == 0
    }

    private func windowDescription(_ window: ChannelMuteWindow) -> String {
        guard window.selectedTimeWindow > 0 else { return "Muted until you turn it back on." }
        let title = ChannelMuteDuration.all.first { $0.seconds == window.selectedTimeWindow }?.title.lowercased()
            ?? "\(window.selectedTimeWindow) seconds"
        guard let end = window.endTime else { return "Muted for \(title)." }
        return "Muted for \(title), until \(end.formatted(date: .abbreviated, time: .shortened))."
    }
}

/// The mute windows Discord offers for a channel; 0 means until the user turns it back on.
struct ChannelMuteDuration: Identifiable, Hashable {
    let id: String
    let title: String
    let seconds: UInt64

    /// The window that lasts until the user turns the mute off.
    static let untilTurnedBackOn = ChannelMuteDuration(id: "0", title: "Until I turn it back on", seconds: 0)

    static let all: [ChannelMuteDuration] = [
        .init(id: "900", title: "15 minutes", seconds: 900),
        .init(id: "3600", title: "1 hour", seconds: 3600),
        .init(id: "28800", title: "8 hours", seconds: 28_800),
        .init(id: "86400", title: "24 hours", seconds: 86_400),
        untilTurnedBackOn,
    ]

    func window(from now: Date) -> ChannelMuteWindow {
        ChannelMuteWindow(selectedTimeWindow: seconds,
                          endTime: seconds == 0 ? nil : now.addingTimeInterval(TimeInterval(seconds)))
    }
}

@MainActor @Observable final class ChannelNotificationsModel {
    let guild: Snowflake
    let channel: Snowflake
    private let service: any DiscordClientService
    private(set) var settings: ChannelNotificationSettings?
    private(set) var loading = true
    private(set) var saving = false
    private(set) var error: String?
    private(set) var retry = 0

    init(guild: Snowflake, channel: Snowflake, service: any DiscordClientService) {
        self.guild = guild; self.channel = channel; self.service = service
    }

    func load() async {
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

    func reload() { retry += 1 }

    func save(level: UInt64? = nil, muted: Bool? = nil, muteWindow: ChannelMuteWindow? = nil,
              clearMuteWindow: Bool = false,
              suppressEveryone: Bool? = nil, suppressRoles: Bool? = nil) async {
        saving = true; error = nil
        defer { saving = false }
        do {
            let result = try await service.updateChannelNotifications(guild: guild, channel: channel, messageNotifications: level, muted: muted,
                                                                      muteWindow: muteWindow, clearMuteWindow: clearMuteWindow,
                                                                      suppressEveryone: suppressEveryone, suppressRoles: suppressRoles)
            guard !Task.isCancelled else { return }
            settings = result
        } catch { self.error = ServiceErrorMessage.text(error) }
    }

    /// Mute the channel for `duration`, ending `duration.seconds` after `now`.
    func mute(for duration: ChannelMuteDuration, now: Date = Date()) async {
        await save(muted: true, muteWindow: duration.window(from: now))
    }

    /// Drop the channel's mute override so the server setting applies again, sending an
    /// explicit null window so a stored mute window is cleared rather than left behind.
    func useServerDefault() async {
        await save(muted: false, clearMuteWindow: true)
    }
}
