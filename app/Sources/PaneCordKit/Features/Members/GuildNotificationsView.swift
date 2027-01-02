import SwiftUI

/// The guild-wide notification settings: level, mute window, mention suppression and
/// mobile push. Channel overrides are edited from the channel's own sheet.
struct GuildNotificationsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.notifications.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.notifications.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if model.isLoadingGuildNotifications && settings == nil {
                ProgressView(LocalizedString.string("members.notifications.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if let settings, settings.known {
                content(settings)
            } else {
                Text(model.guildNotificationError ?? LocalizedString.string("members.notifications.unknown"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(LocalizedString.string("members.notifications.tryAgain")) { retry += 1 }
                    .controlSize(.small)
            }
            if let error = model.guildNotificationError, settings?.known == true {
                HStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button(LocalizedString.string("members.notifications.tryAgain")) { retry += 1 }
                        .controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 420, alignment: .leading)
        .task(id: retry) { await model.loadGuildNotifications(guild: guild) }
    }

    private var settings: GuildNotificationSettings? {
        model.guildNotificationsByGuild[guild]
    }

    @ViewBuilder
    private func content(_ settings: GuildNotificationSettings) -> some View {
        Text(LocalizedString.string("members.notifications.levelSection"))
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        ForEach(GuildNotificationLevel.allCases) { level in
            Button {
                Task { await model.saveGuildNotifications(guild: guild, level: level.rawValue) }
            } label: {
                HStack {
                    Text(level.title)
                    Spacer()
                    if settings.messageNotifications == level.rawValue {
                        Image(systemName: "checkmark")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainHand)
            .disabled(model.isLoadingGuildNotifications)
        }
        if let raw = settings.messageNotifications, GuildNotificationLevel.named(raw) == nil {
            Text(LocalizedString.string("members.notifications.unknownLevel", raw))
                .font(.caption).foregroundStyle(.secondary)
        }

        Divider()
        Toggle(LocalizedString.string("members.notifications.mute"), isOn: Binding(
            get: { settings.isMuted },
            set: { value in
                Task {
                    if value {
                        await model.muteGuild(guild, for: .untilTurnedBackOn)
                    } else {
                        await model.unmuteGuild(guild)
                    }
                }
            }))
            .disabled(model.isLoadingGuildNotifications)

        if settings.isMuted {
            Text(LocalizedString.string("members.notifications.muteDuration"))
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(ChannelMuteDuration.all) { option in
                Button {
                    Task { await model.muteGuild(guild, for: option) }
                } label: {
                    HStack {
                        Text(option.title)
                        Spacer()
                        if (settings.muteWindow?.selectedTimeWindow ?? 0) == option.seconds {
                            Image(systemName: "checkmark")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plainHand)
                .disabled(model.isLoadingGuildNotifications)
            }
            if let window = settings.muteWindow {
                Text(windowDescription(window)).font(.caption).foregroundStyle(.secondary)
            }
        }

        Divider()
        Toggle(LocalizedString.string("members.notifications.suppressEveryone"), isOn: Binding(
            get: { settings.suppressEveryone ?? false },
            set: { value in
                Task { await model.saveGuildNotifications(guild: guild, suppressEveryone: value) }
            }))
            .disabled(model.isLoadingGuildNotifications || !settings.isMuted)
        Toggle(LocalizedString.string("members.notifications.suppressRoles"), isOn: Binding(
            get: { settings.suppressRoles ?? false },
            set: { value in
                Task { await model.saveGuildNotifications(guild: guild, suppressRoles: value) }
            }))
            .disabled(model.isLoadingGuildNotifications || !settings.isMuted)
        Toggle(LocalizedString.string("members.notifications.mobilePush"), isOn: Binding(
            get: { settings.mobilePush ?? false },
            set: { value in
                Task { await model.saveGuildNotifications(guild: guild, mobilePush: value) }
            }))
            .disabled(model.isLoadingGuildNotifications)

        Divider()
        Text(settings.overrideSummary).font(.caption).foregroundStyle(.secondary)
        if model.isLoadingGuildNotifications {
            ProgressView().controlSize(.small)
        }
    }

    private func windowDescription(_ window: ChannelMuteWindow) -> String {
        guard window.selectedTimeWindow > 0 else {
            return LocalizedString.string("members.notifications.mutedUntilTurnedBackOn")
        }
        let title = ChannelMuteDuration.all.first { $0.seconds == window.selectedTimeWindow }?.title
            ?? LocalizedString.string("members.notifications.seconds", window.selectedTimeWindow)
        guard let end = window.endTime else {
            return LocalizedString.string("members.notifications.mutedFor", title)
        }
        return LocalizedString.string("members.notifications.mutedUntil", title,
                                      end.localized(date: .abbreviated, time: .shortened))
    }
}
