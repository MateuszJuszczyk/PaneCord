import Foundation

/// A live voice room for Pulse: a guild voice/stage channel with people in it, or a DM call.
struct PulseVoiceRoom: Identifiable, Hashable {
    var id: Snowflake { channel }
    var channel: Snowflake
    var guild: Snowflake
    var title: String
    var subtitle: String
    var startTime: Date?
    var liveStreams: [ChannelLiveStream]
}

/// Everything the Pulse screen derives from `AppModel` plus `PulseStore`. The view reads this
/// once per render, so the screen and its summary line never disagree.
struct PulseSnapshot {
    var waiting: [PulseWaitingCandidate] = []
    var aboutYou: [PulseMention] = []
    var voice: [PulseVoiceRoom] = []
    var active: [User] = []
    var noisy: [PulseNoisyChannel] = []
    var fading: [Snowflake] = []

    var isCalm: Bool { waiting.isEmpty && aboutYou.isEmpty && voice.isEmpty }

    /// The one-line hero summary, built only from counts that are on screen.
    var summary: String {
        let voicePeople = voice.count
        var parts: [String] = []
        if !waiting.isEmpty { parts.append(LocalizedString.string("pulse.summary.waiting", waiting.count)) }
        if voicePeople > 0 { parts.append(LocalizedString.string("pulse.summary.voice", voicePeople)) }
        if !aboutYou.isEmpty { parts.append(LocalizedString.string("pulse.summary.mentions", aboutYou.count)) }
        return parts.isEmpty ? LocalizedString.string("pulse.summary.calm") : parts.joined(separator: " · ")
    }
}

extension AppModel {
    /// Feeds one live message to Pulse. The core already drops the account's own messages.
    func recordPulse(_ event: IncomingNotification, reading channel: Snowflake?) {
        let names = [currentUser?.displayName, currentUser?.username].compactMap { $0 }
        pulse.record(event, names: names, viewing: event.channel == channel)
    }

    /// The user sent a message: a DM's recipients count as an interaction, and the
    /// conversation stops waiting.
    func recordPulseOutgoing(channel: Snowflake) {
        guard let dm = privateChannels.first(where: { $0.id == channel }) else { return }
        pulse.recordOutgoing(channel: channel, recipients: dm.recipients.map(\.id))
    }

    /// Unread, unmuted conversations that are not message requests.
    var pulseWaitingCandidates: [PulseWaitingCandidate] {
        acceptedPrivateChannels.compactMap { dm in
            guard dm.hasUnread, let latest = dm.latestMessageID, latest != 0,
                  !notificationChoice(guild: 0, channel: dm.id).isMuted() else { return nil }
            return PulseWaitingCandidate(channel: dm.id, latestMessage: latest)
        }
    }

    /// Voice channels with a running session across loaded servers, plus live DM calls.
    var pulseVoiceRooms: [PulseVoiceRoom] {
        var rooms: [PulseVoiceRoom] = []
        for (guildID, channels) in channelsByGuild {
            let guildName = guild(guildID)?.name ?? ""
            for channel in channels where (channel.kind == .voice || channel.kind == .stage)
                && (channel.voiceStartTime != nil || !channel.liveStreams.isEmpty)
                && !notificationChoice(guild: guildID, channel: channel.id).isMuted() {
                rooms.append(PulseVoiceRoom(channel: channel.id, guild: guildID, title: channel.name, subtitle: guildName,
                                            startTime: channel.voiceStartTime, liveStreams: channel.liveStreams))
            }
        }
        for call in dmCalls where !call.unavailable {
            guard let dm = privateChannels.first(where: { $0.id == call.channelID }) else { continue }
            rooms.append(PulseVoiceRoom(channel: dm.id, guild: 0, title: dm.displayName,
                                        subtitle: LocalizedString.string("pulse.voice.call"), startTime: nil, liveStreams: []))
        }
        return rooms.sorted { ($0.liveStreams.isEmpty ? 1 : 0, $0.startTime ?? .distantFuture, $0.channel)
            < ($1.liveStreams.isEmpty ? 1 : 0, $1.startTime ?? .distantFuture, $1.channel) }
    }

    /// Friends and one-to-one DM contacts, deduplicated, with live data preferred.
    var pulseContacts: [Snowflake: User] {
        var people: [Snowflake: User] = [:]
        for dm in acceptedPrivateChannels where !dm.isGroup { for user in dm.recipients { people[user.id] = user } }
        for entry in friends where entry.kind == 1 { if let user = entry.user { people[user.id] = knownUser(user.id) ?? user } }
        if let me = currentUser?.id { people[me] = nil }
        return people.filter { !$0.value.isBot }
    }

    var pulseSnapshot: PulseSnapshot {
        let waiting = pulse.waiting(pulseWaitingCandidates)
        let contacts = pulseContacts
        let unmuted = Set(channelsByGuild.flatMap { guild, channels in
            channels.filter { $0.kind.isMessageable && $0.kind != .voice && !notificationChoice(guild: guild, channel: $0.id).isMuted() }
                .map(\.id)
        })
        let active = contacts.values
            .filter { $0.status != .offline && $0.status != .unknown && (!$0.richActivities.isEmpty || !$0.activities.isEmpty) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        return PulseSnapshot(
            waiting: waiting,
            aboutYou: pulse.aboutYou(excluding: Set(waiting.map(\.channel))),
            voice: pulseVoiceRooms,
            active: Array(active.prefix(12)),
            noisy: pulse.noisyChannels(unmuted: unmuted),
            fading: pulse.fading(known: Set(contacts.keys))
        )
    }

    /// The channel object behind a Pulse row, from any loaded server.
    func pulseChannel(_ id: Snowflake) -> Channel? {
        for channels in channelsByGuild.values { if let channel = channels.first(where: { $0.id == id }) { return channel } }
        return threads[id]
    }

    /// Opens a message from About you and scrolls to it.
    func openPulseMention(_ mention: PulseMention) async {
        await open(channel: mention.channel)
        guard selectedChannelID == mention.channel else { return }
        await timeline(for: mention.channel).jump(to: mention.message)
    }

    /// Joins a Pulse voice room through the same path the sidebar uses.
    func joinPulseRoom(_ room: PulseVoiceRoom) {
        if room.guild == 0 { joinCall(room.channel); return }
        voice.requestJoin(guild: room.guild, channel: room.channel, name: room.title, startTime: room.startTime)
    }

    /// Mutes a suggested channel until the user turns it back on.
    func mutePulseChannel(_ channel: Snowflake) async {
        guard let guild = guild(owningChannel: channel) else { return }
        await setMuted(channel: channel, guild: guild, for: .untilTurnedBackOn)
    }

    /// Mark read for an About you row: the Pulse row clears; the channel's read state is
    /// left to Discord, since one name in a busy channel should not ack everything.
    func markPulseMentionRead(_ mention: PulseMention) { pulse.markRead(channel: mention.channel) }
}
