import SwiftUI

/// Stage controls for one stage channel: the live topic and privacy, or the form that
/// starts a stage. Joining reuses the voice call, so there is one audio path.
struct StagePanel: View {
    @Environment(AppModel.self) private var model
    var channel: Channel
    @State private var topic = ""
    @State private var privacy: StageInstance.PrivacyLevel = .guildOnly
    @State private var notify = true
    @State private var editing = false
    @State private var confirmingEnd = false

    private var instance: StageInstance? { model.stageInstances[channel.id] }
    private var isHere: Bool { model.voice.channel == channel.id }
    private var me: VoiceParticipant? {
        guard let id = model.currentUser?.id else { return nil }
        return model.voice.participants.first { $0.user == id }
    }
    /// The roster grouped by stage role: speakers, pending invitations, raised hands,
    /// and the rest of the audience.
    private var groups: StageGroups { StageGroups(model.voice.participants) }
    /// Read once per channel, because the answer needs the core and a view body cannot await.
    @State private var canInvite = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "person.wave.2").font(.system(size: 12))
                Text(LocalizedString.string("voice.stage.title")).font(.system(size: 12, weight: .semibold))
                if let instance { privacyBadge(instance.privacyLevel) }
                Spacer(minLength: 0)
                Button(LocalizedString.string(isHere ? "voice.stage.leave" : "voice.stage.join")) { toggleJoin() }
                    .controlSize(.small)
                    .disabled(!model.voice.isAvailable)
                    .help(LocalizedString.string(isHere ? "voice.stage.leaveHint" : "voice.stage.joinHint"))
            }
            if isHere { speaking }
            if let instance {
                if editing { form(starting: false) } else { live(instance) }
            } else {
                form(starting: true)
            }
            if let error = model.stageError {
                Text(error).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.regularMaterial)
        .task(id: channel.id) {
            editing = false
            topic = ""
            canInvite = await model.canInviteToSpeak(channel: channel.id)
            await model.loadStageInstance(channel: channel.id)
        }
        .confirmationDialog(LocalizedString.string("voice.stage.endTitle"), isPresented: $confirmingEnd, titleVisibility: .visible) {
            Button(LocalizedString.string("voice.stage.end"), role: .destructive) {
                Task { await model.endStage(channel.id) }
            }
            Button(LocalizedString.string("common.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("voice.stage.endHint"))
        }
    }

    /// The microphone controls of a stage the user is in: their own invite, hand and
    /// role, then speakers and audience apart, with a moderator's decisions on the
    /// people waiting for one.
    private var speaking: some View {
        VStack(alignment: .leading, spacing: 6) {
            if me?.stageRole == .invited {
                inviteBanner
            }
            ownControls
            if !groups.speakers.isEmpty {
                sectionTitle("voice.stage.speakers")
                ForEach(groups.speakers) { participant in
                    participantRow(participant) {
                        if canInvite, participant.user != model.currentUser?.id {
                            Button(LocalizedString.string("voice.stage.moveToAudience")) {
                                Task { await model.moveToAudience(guild: channel.guildID, user: participant.user) }
                            }
                            .controlSize(.small)
                            .help(LocalizedString.string("voice.stage.moveToAudienceHint"))
                        }
                    }
                }
            }
            if canInvite && !groups.invited.isEmpty {
                sectionTitle("voice.stage.invited")
                ForEach(groups.invited) { participant in
                    participantRow(participant) {
                        Button(LocalizedString.string("voice.stage.dismiss"), role: .destructive) {
                            Task { await model.dismissSpeakRequest(guild: channel.guildID, user: participant.user) }
                        }
                        .controlSize(.small)
                        .help(LocalizedString.string("voice.stage.dismissInviteHint"))
                    }
                }
            }
            if !groups.audienceAll.isEmpty {
                sectionTitle("voice.stage.audience")
                if !groups.raisedHands.isEmpty {
                    Text(LocalizedString.string("voice.stage.raisedHands"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(groups.raisedHands) { participant in
                        participantRow(participant) {
                            if canInvite {
                                inviteButton(participant)
                                Button(LocalizedString.string("voice.stage.dismiss"), role: .destructive) {
                                    Task { await model.dismissSpeakRequest(guild: channel.guildID, user: participant.user) }
                                }
                                .controlSize(.small)
                                .help(LocalizedString.string("voice.stage.dismissHint"))
                            }
                        }
                    }
                }
                ForEach(groups.audience.prefix(StagePanel.audiencePreviewLimit)) { participant in
                    participantRow(participant) {
                        if canInvite {
                            inviteButton(participant)
                        }
                    }
                }
                if groups.audience.count > StagePanel.audiencePreviewLimit {
                    Text(LocalizedString.string("voice.stage.audienceMore",
                                                groups.audience.count - StagePanel.audiencePreviewLimit))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .paneMotion(value: me?.stageRole)
        .paneMotion(value: groups.speakers.map(\.user))
        .paneMotion(value: groups.invited.map(\.user))
        .paneMotion(value: groups.raisedHands.map(\.user))
    }

    /// How much of a large audience the panel lists before folding the rest away.
    private static let audiencePreviewLimit = 25

    /// The invitation a moderator sent this member, with its accept and decline.
    private var inviteBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill")
            Text(LocalizedString.string("voice.stage.invitedBanner"))
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(LocalizedString.string("voice.stage.decline")) {
                Task { await model.declineSpeakInvite(channel.id, guild: channel.guildID) }
            }
            .controlSize(.small)
            Button(LocalizedString.string("voice.stage.accept")) {
                Task { await model.acceptSpeakInvite(channel.id, guild: channel.guildID) }
            }
            .controlSize(.small)
            .buttonStyle(.mainAction)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .transition(.opacity)
        .help(LocalizedString.string("voice.stage.invitedBannerHint"))
    }

    /// The signed-in member's own hand and role controls.
    @ViewBuilder private var ownControls: some View {
        HStack(spacing: 8) {
            switch me?.stageRole {
            case .audience:
                Button(LocalizedString.string("voice.stage.request")) {
                    Task { await model.requestToSpeak(channel.id, guild: channel.guildID) }
                }
                .controlSize(.small)
                .help(LocalizedString.string("voice.stage.requestHint"))
                if canInvite {
                    Button(LocalizedString.string("voice.stage.becomeSpeaker")) {
                        Task { await model.becomeSpeaker(guild: channel.guildID) }
                    }
                    .controlSize(.small)
                    .help(LocalizedString.string("voice.stage.becomeSpeakerHint"))
                }
            case .raisedHand:
                Button(LocalizedString.string("voice.stage.withdraw")) {
                    Task { await model.withdrawRequestToSpeak(channel.id, guild: channel.guildID) }
                }
                .controlSize(.small)
                .help(LocalizedString.string("voice.stage.withdrawHint"))
            case .speaker:
                Button(LocalizedString.string("voice.stage.moveToAudience")) {
                    Task { await model.leaveStageAsSpeaker(guild: channel.guildID) }
                }
                .controlSize(.small)
                .help(LocalizedString.string("voice.stage.moveToAudienceHint"))
            case .invited, nil:
                EmptyView()
            }
            Spacer(minLength: 0)
        }
    }

    private func sectionTitle(_ key: String) -> some View {
        Text(LocalizedString.string(key))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func participantRow(_ participant: VoiceParticipant,
                                @ViewBuilder actions: () -> some View) -> some View {
        HStack(spacing: 8) {
            if participant.stageRole == .raisedHand || participant.stageRole == .invited {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(name(participant.user)).font(.system(size: 12))
            Spacer(minLength: 0)
            actions()
        }
    }

    private func inviteButton(_ participant: VoiceParticipant) -> some View {
        Button(LocalizedString.string("voice.stage.invite")) {
            Task {
                await model.inviteToSpeak(channel.id, guild: channel.guildID,
                                          user: participant.user)
            }
        }
        .controlSize(.small)
        .help(LocalizedString.string("voice.stage.inviteHint"))
    }

    private func name(_ user: Snowflake) -> String {
        model.knownUser(user)?.displayName ?? LocalizedString.string("voice.stage.member")
    }

    private func live(_ instance: StageInstance) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(instance.topic).font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .paneMotion(value: instance.topic)
            // Only a stage moderator (who may grant the microphone) edits the topic or
            // ends the stage; everyone else just reads it.
            if canInvite {
                HStack(spacing: 8) {
                    Button(LocalizedString.string("voice.stage.editTopic")) {
                        topic = instance.topic
                        privacy = instance.privacyLevel
                        editing = true
                    }
                    .controlSize(.small)
                    Button(LocalizedString.string("voice.stage.end"), role: .destructive) { confirmingEnd = true }
                        .controlSize(.small)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func form(starting: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField(LocalizedString.string("voice.stage.topicField"), text: $topic)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { submit(starting: starting) }
                Text("\(topic.count)/\(StageInstance.Limits.topicLength)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(topic.count > StageInstance.Limits.topicLength ? .red : .secondary)
                    .accessibilityLabel(LocalizedString.string("sidebar.voiceStatus.counter", topic.count, StageInstance.Limits.topicLength))
            }
            HStack(spacing: 8) {
                Picker(LocalizedString.string("voice.stage.privacy"), selection: $privacy) {
                    ForEach(StageInstance.PrivacyLevel.allCases, id: \.self) { level in
                        Text(LocalizedString.string(level == .everyone ? "voice.stage.privacyEveryone" : "voice.stage.privacyGuild"))
                            .tag(level)
                    }
                }
                .pickerStyle(.menu).labelsHidden().controlSize(.small)
                .accessibilityLabel(LocalizedString.string("voice.stage.privacy"))
                .help(LocalizedString.string("voice.stage.whoMayJoin"))
                if starting {
                    Toggle(LocalizedString.string("voice.stage.notify"), isOn: $notify)
                        .toggleStyle(.checkbox).controlSize(.small)
                }
                Spacer(minLength: 0)
                if !starting {
                    Button(LocalizedString.string("common.cancel")) { editing = false }.controlSize(.small)
                }
                Button(LocalizedString.string(starting ? "voice.stage.start" : "voice.stage.save")) { submit(starting: starting) }
                    .controlSize(.small)
                    .disabled(StageInstance.validationFailure(topic: topic) != nil)
            }
        }
    }

    private func privacyBadge(_ level: StageInstance.PrivacyLevel) -> some View {
        Text(LocalizedString.string(level == .everyone ? "voice.stage.privacyEveryone" : "voice.stage.privacyGuild"))
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.primary.opacity(0.08), in: .capsule)
    }

    private func submit(starting: Bool) {
        guard StageInstance.validationFailure(topic: topic) == nil else { return }
        let text = topic
        let level = privacy
        if starting {
            Task { await model.startStage(channel.id, topic: text, privacyLevel: level, notify: notify) }
        } else {
            editing = false
            Task { await model.modifyStage(channel.id, topic: text, privacyLevel: level) }
        }
    }

    private func toggleJoin() {
        if isHere { model.voice.stop() }
        else { model.voice.requestJoin(guild: channel.guildID, channel: channel.id, name: channel.name,
                                     startTime: channel.voiceStartTime) }
    }
}
