import SwiftUI

// MARK: - Waiting for you

struct PulseWaitingSection: View {
    @Environment(AppModel.self) private var model
    var items: [PulseWaitingCandidate]
    var now: Date
    @State private var answering: Snowflake?
    @State private var sending: Set<Snowflake> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PulseSectionHeader(title: LocalizedString.string("pulse.waiting.title"), count: items.count)
            VStack(spacing: 0) {
                ForEach(items, id: \.channel) { item in
                    row(item)
                    if answering == item.channel {
                        PulseAnswerField(name: name(item.channel), text: Binding { model.draft(for: item.channel) } set: { model.setDraft($0, for: item.channel) }) {
                            send(item)
                        } close: {
                            answering = nil
                        }
                        .disabled(sending.contains(item.channel))
                        .padding(.leading, PulseMetrics.icon + 12)
                        .padding(.bottom, 8)
                    }
                }
            }
        }
        // A field must not come back by itself with the next message.
        .onChange(of: items.map(\.channel)) { _, waiting in
            if let answering, !waiting.contains(answering) { self.answering = nil }
        }
    }

    private func send(_ item: PulseWaitingCandidate) {
        guard sending.insert(item.channel).inserted else { return }
        Task {
            await model.answerFromPulse(item)
            sending.remove(item.channel)
            if answering == item.channel, model.draft(for: item.channel).isEmpty { answering = nil }
        }
    }

    private func name(_ channel: Snowflake) -> String {
        model.privateChannels.first { $0.id == channel }?.displayName ?? ""
    }

    @ViewBuilder
    private func row(_ item: PulseWaitingCandidate) -> some View {
        let dm = model.privateChannels.first { $0.id == item.channel }
        PulseRow {
            Task { await model.open(channel: item.channel) }
        } content: {
            if let user = dm?.recipients.first, dm?.isGroup == false {
                AvatarView(user: user, size: PulseMetrics.icon, animatesDecoration: false)
            } else {
                PulseTile(symbol: "person.2")
            }
            PulseRowText(title: dm?.displayName ?? "", subtitle: model.pulse.dmPreviews[item.channel] ?? "")
            Spacer(minLength: 8)
            PulseTimeLabel(since: item.since, now: now, flagsOverdue: true).fixedSize()
        } trailing: {
            Button(LocalizedString.string("chat.row.reply")) { answering = answering == item.channel ? nil : item.channel }
                .controlSize(.small)
                .readableBordered()
                .disabled(sending.contains(item.channel))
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

/// One line to answer with: Return sends and Escape closes. It edits the conversation's own draft.
struct PulseAnswerField: View {
    var name: String
    @Binding var text: String
    var send: () -> Void
    var close: () -> Void
    @FocusState private var focused: Bool

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 8) {
            TextField(LocalizedString.string("chat.composer.placeholderDirect", name), text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { if !isEmpty { send() } }
                .onExitCommand(perform: close)
            Button(action: send) {
                Image(systemName: "arrow.up").font(.caption.weight(.bold)).frame(width: 24, height: 24).contentShape(Circle())
            }
            .buttonStyle(.plainHand)
            .background(.primary.opacity(isEmpty ? 0 : 0.12), in: Circle())
            .disabled(isEmpty)
            .help(LocalizedString.string("common.send"))
            .accessibilityLabel(LocalizedString.string("common.send"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 36)
        .background(.primary.opacity(0.07), in: Capsule())
        .onAppear { focused = true }
    }
}

// MARK: - Continue

struct PulseContinueSection: View {
    @Environment(AppModel.self) private var model
    var places: [PulsePlace]
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PulseSectionHeader(title: LocalizedString.string("pulse.continue.title"))
            VStack(spacing: 0) {
                ForEach(places) { row($0) }
            }
        }
    }

    private func row(_ place: PulsePlace) -> some View {
        PulseRow {
            Task { await model.open(channel: place.id) }
        } content: {
            switch place.icon {
            case .person(let user): AvatarView(user: user, size: PulseMetrics.icon, animatesDecoration: false)
            case .group: PulseTile(symbol: "person.2")
            case .channel(let kind): PulseTile(symbol: kind.symbol)
            }
            PulseRowText(title: place.title, subtitle: place.subtitle, emphasized: place.unread != nil)
            Spacer(minLength: 8)
            if place.unread != nil {
                Circle().fill(.tint).frame(width: 8, height: 8)
                    .accessibilityLabel(LocalizedString.string("sidebar.channel.unread"))
            }
            PulseTimeLabel(since: place.openedAt, now: now).fixedSize()
        } actions: {
        } menu: {
            if let latest = place.unread {
                Button(LocalizedString.string("pulse.action.markRead")) { Task { await model.markRead([(place.id, latest)]) } }
            }
        }
    }
}

// MARK: - About you

struct PulseAboutYouSection: View {
    @Environment(AppModel.self) private var model
    var items: [PulseMention]
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PulseSectionHeader(title: LocalizedString.string("pulse.about.title"), count: items.count, note: trendNote)
            VStack(spacing: 0) {
                ForEach(items) { row($0) }
            }
        }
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
            if let user = model.knownUser(mention.authorID) {
                AvatarView(user: user, size: PulseMetrics.icon, animatesDecoration: false)
            } else {
                PulseTile(symbol: "person")
            }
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
    @State private var showsAll = false
    private static let limit = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PulseSectionHeader(title: LocalizedString.string("pulse.voice.title"), count: rooms.count)
            VStack(spacing: 0) {
                ForEach(showsAll ? rooms : Array(rooms.prefix(Self.limit))) { PulseVoiceRow(room: $0) }
                if !showsAll, rooms.count > Self.limit {
                    Button { showsAll = true } label: {
                        Text(LocalizedString.string("profile.board.more", rooms.count - Self.limit))
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            .padding(.leading, PulseMetrics.icon + 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plainHand)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct PulseVoiceRow: View {
    @Environment(AppModel.self) private var model
    var room: PulseVoiceRoom
    @State private var people: [User] = []

    var body: some View {
        HStack(spacing: 12) {
            PulseTile(symbol: room.guild == 0 ? "phone" : "speaker.wave.2")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(room.title).font(.body.weight(.medium)).lineLimit(1)
                    if !room.liveStreams.isEmpty { PulseLiveBadge() }
                }
                Text(room.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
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
                    .readableBordered()
            }
        }
        .frame(minHeight: PulseMetrics.rowHeight)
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

// MARK: - Activity

struct PulseActivitySection: View {
    @Environment(AppModel.self) private var model
    var people: [User]
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PulseSectionHeader(title: LocalizedString.string("pulse.activity.title"))
            VStack(spacing: 0) {
                ForEach(people) { row($0) }
            }
        }
    }

    private func row(_ person: User) -> some View {
        let activity = person.richActivities.first
        return PulseRow {
            Task { await model.openDirectMessage(with: person.id) }
        } content: {
            PulseActivityArt(person: person).padding(.vertical, 6)
            VStack(alignment: .leading, spacing: 6) {
                PulseRowText(title: person.displayName, subtitle: Self.line(for: person))
                if let activity, activity.type == .listening, activity.progress(at: now) != nil { PulseTrackBar(activity: activity) }
            }
            Spacer(minLength: 8)
            if let start = activity?.start, activity?.end == nil { PulseTimeLabel(since: start, now: now).fixedSize() }
        } actions: {
        } menu: {
            Button(LocalizedString.string("pulse.action.message")) { Task { await model.openDirectMessage(with: person.id) } }
        }
        .help(LocalizedString.string("pulse.action.message"))
    }

    /// The track and who plays it, or the game and what happens in it.
    nonisolated static func line(for user: User) -> String {
        guard let activity = user.richActivities.first else { return user.activities.first ?? "" }
        let parts = activity.isSpotify && activity.details?.isEmpty == false
            ? [activity.details, SpotifyActivityCard.artists(activity.state)]
            : [activity.name, activity.details]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The game or album with the person's face cut into its corner, or only the face.
private struct PulseActivityArt: View {
    var person: User
    private let side: CGFloat = 44
    private let face: CGFloat = 20

    var body: some View {
        if let art = person.richActivities.first?.largeImage {
            MediaImage(url: art, size: side, initials: "")
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .mask {
                    Rectangle()
                        .overlay(alignment: .bottomTrailing) {
                            Circle().frame(width: face + 4, height: face + 4).offset(x: 6, y: 6).blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
                .overlay(alignment: .bottomTrailing) {
                    AvatarView(user: person, size: face, animatesDecoration: false).offset(x: 4, y: 4)
                }
                .padding(.trailing, 4)
                .accessibilityHidden(true)
        } else {
            AvatarView(user: person, size: side, showsStatus: true, animatesDecoration: false)
                .padding(.trailing, 4)
        }
    }
}

/// How far a track is. A step every few seconds is enough for a screen that stays open.
private struct PulseTrackBar: View {
    var activity: RichActivity

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            Capsule().fill(.primary.opacity(0.12))
                .overlay(alignment: .leading) {
                    GeometryReader { bar in
                        Capsule().fill(.tint).frame(width: bar.size.width * (activity.progress(at: context.date) ?? 0))
                    }
                }
        }
        .frame(maxWidth: 220)
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

// MARK: - Footer

struct PulseFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var noisy: [PulseNoisyChannel]
    var fading: [Snowflake]
    @State private var expanded = false
    @State private var editingNicknames = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 16) {
                if !noisy.isEmpty || !fading.isEmpty { disclosure }
                Spacer(minLength: 0)
                privacy
            }
            if expanded {
                VStack(alignment: .leading, spacing: 16) {
                    if !noisy.isEmpty {
                        PulseSectionHeader(title: LocalizedString.string("pulse.mute.title"))
                        VStack(spacing: 0) { ForEach(noisy, id: \.channel) { noisyRow($0) } }
                    }
                    if !fading.isEmpty {
                        PulseSectionHeader(title: LocalizedString.string("pulse.fading.title"))
                        VStack(spacing: 0) { ForEach(fading, id: \.self) { fadingRow($0) } }
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private var disclosure: some View {
        Button {
            withAnimation(reduceMotion ? nil : .paneStandard) { expanded.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text(summary).font(.callout).lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .accessibilityValue(expanded ? LocalizedString.string("pulse.a11y.expanded") : LocalizedString.string("pulse.a11y.collapsed"))
    }

    private var privacy: some View {
        HStack(spacing: 4) {
            Label(model.pulse.isYoung
                  ? LocalizedString.string("pulse.collecting", model.pulse.startedAt.localized(date: .abbreviated, time: .omitted))
                  : LocalizedString.string("pulse.localOnly"), systemImage: "lock")
                .font(.callout)
                .lineLimit(1)
            Button { editingNicknames = true } label: {
                Image(systemName: "person.text.rectangle").font(.callout).frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plainHand)
            .help(LocalizedString.string("pulse.nicknames.title"))
            .accessibilityLabel(LocalizedString.string("pulse.nicknames.title"))
            .popover(isPresented: $editingNicknames, arrowEdge: .bottom) { PulseNicknamesEditor() }
        }
        .foregroundStyle(.secondary)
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
                .readableBordered()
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
            if let user { AvatarView(user: user, size: PulseMetrics.icon, animatesDecoration: false) }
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
                .readableBordered()
        } actions: {
            PulseHoverButton(title: LocalizedString.string("pulse.fading.hide"), symbol: "eye.slash") { model.pulse.hideFading(user: id) }
        } menu: {
            Button(LocalizedString.string("pulse.action.message")) { Task { await model.openDirectMessage(with: id) } }
            Button(LocalizedString.string("pulse.fading.hide")) { model.pulse.hideFading(user: id) }
        }
    }
}
