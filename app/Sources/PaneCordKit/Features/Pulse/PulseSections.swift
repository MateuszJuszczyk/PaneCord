import SwiftUI

// MARK: - Waiting for you

struct PulseWaitingSection: View {
    @Environment(AppModel.self) private var model
    var items: [PulseWaitingCandidate]
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PulseSectionHeader(title: LocalizedString.string("pulse.waiting.title"), count: items.count)
                .padding(.horizontal, 10)
            VStack(spacing: 0) {
                ForEach(items, id: \.channel) { item in row(item) }
            }
        }
        .padding(12)
        .pulseGlass()
    }

    @ViewBuilder
    private func row(_ item: PulseWaitingCandidate) -> some View {
        let dm = model.privateChannels.first { $0.id == item.channel }
        PulseRow {
            Task { await model.open(channel: item.channel) }
        } content: {
            if let user = dm?.recipients.first, dm?.isGroup == false {
                AvatarView(user: user, size: 26, animatesDecoration: false)
            } else {
                Image(systemName: "person.2").font(.body).foregroundStyle(.secondary).frame(width: 26, height: 26)
            }
            Text(dm?.displayName ?? "")
                .font(.body.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
            if let preview = model.pulse.dmPreviews[item.channel], !preview.isEmpty {
                Text(preview).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 8)
            PulseTimeLabel(since: item.since, now: now, flagsOverdue: true).fixedSize()
        } actions: {
            Menu {
                snoozeItems(item.channel)
            } label: {
                Image(systemName: "clock").font(.caption.weight(.semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
            .help(LocalizedString.string("pulse.action.remindLater"))
            .accessibilityLabel(LocalizedString.string("pulse.action.remindLater"))
            PulseHoverButton(title: LocalizedString.string("pulse.action.dismiss"), symbol: "xmark") {
                model.pulse.dismissWaiting(channel: item.channel, latestMessage: item.latestMessage)
            }
        } menu: {
            Menu(LocalizedString.string("pulse.action.remindLater")) { snoozeItems(item.channel) }
            Button(LocalizedString.string("pulse.action.dismiss")) {
                model.pulse.dismissWaiting(channel: item.channel, latestMessage: item.latestMessage)
            }
        }
    }

    @ViewBuilder
    private func snoozeItems(_ channel: Snowflake) -> some View {
        Button(LocalizedString.string("pulse.snooze.hour")) { model.pulse.snooze(channel: channel, for: 3_600) }
        Button(LocalizedString.string("pulse.snooze.threeHours")) { model.pulse.snooze(channel: channel, for: 3 * 3_600) }
        Button(LocalizedString.string("pulse.snooze.tomorrow")) {
            let calendar = Calendar.current
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
            model.pulse.snooze(channel: channel, until: calendar.date(byAdding: .hour, value: 9, to: tomorrow) ?? tomorrow)
        }
    }
}

// MARK: - About you

struct PulseAboutYouSection: View {
    @Environment(AppModel.self) private var model
    var items: [PulseMention]
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PulseSectionHeader(title: LocalizedString.string("pulse.about.title"), count: items.count, note: trendNote)
                .padding(.horizontal, 10)
            VStack(spacing: 0) {
                ForEach(items) { row($0) }
            }
        }
        .padding(12)
        .pulseGlass()
    }

    private var trendNote: String? {
        let trend = model.pulse.weeklyTrend()
        guard trend.count > 0 else { return nil }
        let base = LocalizedString.string("pulse.about.week", trend.count)
        guard let delta = trend.delta else { return base }
        return base + " · " + (delta >= 0 ? "+\(delta)%" : "\(delta)%")
    }

    private func row(_ mention: PulseMention) -> some View {
        PulseRow {
            Task { await model.openPulseMention(mention) }
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(mention.authorName).font(.body.weight(.medium)).lineLimit(1)
                    if let channel = model.pulseChannel(mention.channel) {
                        Text("#\(channel.name)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    PulseTimeLabel(since: mention.timestamp, now: now).fixedSize()
                }
                Text(mention.preview)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.vertical, 6)
        } actions: {
            PulseHoverButton(title: LocalizedString.string("pulse.action.markRead"), symbol: "checkmark") { model.markPulseMentionRead(mention) }
            PulseHoverButton(title: LocalizedString.string("pulse.action.dismiss"), symbol: "xmark") { model.pulse.dismissMention(mention.message) }
        } menu: {
            Button(LocalizedString.string("pulse.action.markRead")) { model.markPulseMentionRead(mention) }
            Button(LocalizedString.string("pulse.action.dismiss")) { model.pulse.dismissMention(mention.message) }
        }
    }
}

// MARK: - In voice now

struct PulseVoiceSection: View {
    var rooms: [PulseVoiceRoom]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PulseSectionHeader(title: LocalizedString.string("pulse.voice.title"), count: rooms.count)
                .padding(.horizontal, 10)
            VStack(spacing: 4) {
                ForEach(rooms) { PulseVoiceRow(room: $0) }
            }
        }
        .padding(12)
        .pulseGlass()
    }
}

private struct PulseVoiceRow: View {
    @Environment(AppModel.self) private var model
    var room: PulseVoiceRoom
    @State private var people: [User] = []

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Color(nsColor: .systemGreen)).frame(width: 7, height: 7).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(room.title).font(.body.weight(.medium)).lineLimit(1)
                    if !room.liveStreams.isEmpty { PulseLiveBadge() }
                }
                Text(room.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            HStack(spacing: -6) {
                ForEach(people.prefix(4)) { AvatarView(user: $0, size: 20, animatesDecoration: false) }
            }
            .accessibilityLabel(people.map(\.displayName).joined(separator: ", "))
            if people.count > 4 {
                Text("+\(people.count - 4)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if model.voice.channel != room.channel {
                Button(LocalizedString.string("pulse.voice.join")) { model.joinPulseRoom(room) }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .task(id: room) {
            if room.guild == 0 {
                people = model.privateChannels.first(where: { $0.id == room.channel })?.recipients ?? []
                return
            }
            let participants = (try? await model.service.voiceParticipants(guild: room.guild, channel: room.channel)) ?? []
            people = participants.compactMap { model.knownUser($0.user) }
        }
    }
}

// MARK: - Activity strip

struct PulseActivityStrip: View {
    @Environment(AppModel.self) private var model
    var people: [User]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PulseSectionHeader(title: LocalizedString.string("pulse.activity.title"))
                .padding(.horizontal, 6)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(people) { person in
                        Button { Task { await model.openDirectMessage(with: person.id) } } label: {
                            HStack(spacing: 8) {
                                AvatarView(user: person, size: 26, showsStatus: true, animatesDecoration: false)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(person.displayName).font(.callout.weight(.medium)).lineLimit(1)
                                    Text(Self.activity(of: person)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(maxWidth: 160, alignment: .leading)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(LocalizedString.string("pulse.action.message"))
                    }
                }
            }
        }
        .padding(12)
        .pulseGlass()
    }

    static func activity(of user: User) -> String {
        if let rich = user.richActivities.first {
            return [rich.name, rich.details].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return user.activities.first ?? ""
    }
}

// MARK: - Footer disclosure

struct PulseFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var noisy: [PulseNoisyChannel]
    var fading: [Snowflake]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .paneStandard) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                    Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? LocalizedString.string("pulse.a11y.expanded") : LocalizedString.string("pulse.a11y.collapsed"))
            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    if !noisy.isEmpty {
                        PulseSectionHeader(title: LocalizedString.string("pulse.mute.title")).padding(.horizontal, 10)
                        VStack(spacing: 0) { ForEach(noisy, id: \.channel) { noisyRow($0) } }
                    }
                    if !fading.isEmpty {
                        PulseSectionHeader(title: LocalizedString.string("pulse.fading.title")).padding(.horizontal, 10)
                        VStack(spacing: 0) { ForEach(fading, id: \.self) { fadingRow($0) } }
                    }
                }
                .padding([.horizontal, .bottom], 12)
                .transition(.opacity)
            }
        }
        .pulseGlass(radius: 14)
    }

    private var summary: String {
        var parts: [String] = []
        if !noisy.isEmpty { parts.append(LocalizedString.string("pulse.footer.mute", noisy.count)) }
        if !fading.isEmpty {
            let names = fading.prefix(3).compactMap { model.pulseContacts[$0]?.displayName }
            parts.append(LocalizedString.string("pulse.footer.fading", fading.count)
                         + (names.isEmpty ? "" : " (" + names.joined(separator: ", ") + ")"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func noisyRow(_ item: PulseNoisyChannel) -> some View {
        let channel = model.pulseChannel(item.channel)
        let reason = item.daysSinceOpened.map { LocalizedString.string("pulse.mute.reason", item.bursts, $0) }
            ?? LocalizedString.string("pulse.mute.reasonNever", item.bursts)
        PulseRow {
            Task { await model.open(channel: item.channel) }
        } content: {
            VStack(alignment: .leading, spacing: 1) {
                Text("#\(channel?.name ?? "")").font(.body).lineLimit(1)
                Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
        } trailing: {
            Button(LocalizedString.string("pulse.mute.action")) { Task { await model.mutePulseChannel(item.channel) } }
                .controlSize(.small)
                .buttonStyle(.bordered)
        } actions: {
            PulseHoverButton(title: LocalizedString.string("pulse.action.dismiss"), symbol: "xmark") {
                model.pulse.dismissMuteSuggestion(channel: item.channel)
            }
        } menu: {
            Button(LocalizedString.string("pulse.mute.action")) { Task { await model.mutePulseChannel(item.channel) } }
            Button(LocalizedString.string("pulse.action.dismiss")) { model.pulse.dismissMuteSuggestion(channel: item.channel) }
        }
    }

    @ViewBuilder
    private func fadingRow(_ id: Snowflake) -> some View {
        let user = model.pulseContacts[id]
        let last = model.pulse.contactStats[id]?.lastMessage
        PulseRow {
            Task { await model.openDirectMessage(with: id) }
        } content: {
            if let user { AvatarView(user: user, size: 26, animatesDecoration: false) }
            VStack(alignment: .leading, spacing: 1) {
                Text(user?.displayName ?? "").font(.body).lineLimit(1)
                if let last {
                    Text(LocalizedString.string("pulse.fading.last", PulseStore.compactTime(since: last, now: Date())))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
        } trailing: {
            Button(LocalizedString.string("pulse.action.message")) { Task { await model.openDirectMessage(with: id) } }
                .controlSize(.small)
                .buttonStyle(.bordered)
        } actions: {
            PulseHoverButton(title: LocalizedString.string("pulse.fading.hide"), symbol: "eye.slash") { model.pulse.hideFading(user: id) }
        } menu: {
            Button(LocalizedString.string("pulse.action.message")) { Task { await model.openDirectMessage(with: id) } }
            Button(LocalizedString.string("pulse.fading.hide")) { model.pulse.hideFading(user: id) }
        }
    }
}
