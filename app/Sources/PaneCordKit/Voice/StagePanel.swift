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
    private var requesters: [VoiceParticipant] { model.voice.participants.filter(\.requestedToSpeak) }
    /// Everyone the gateway reports as unsuppressed, which on a stage is the speaker row.
    private var speakers: [VoiceParticipant] { model.voice.participants.filter { !$0.suppressed } }
    /// Read once per channel, because the answer needs the core and a view body cannot await.
    @State private var canInvite = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "person.wave.2").font(.system(size: 12))
                Text(LocalizedString.string("voice.stage.title")).font(.system(size: 12, weight: .semibold))
                if let instance { privacyBadge(instance.privacyLevel) }
                Spacer(minLength: 0)
                Button(isHere ? "Leave Stage" : "Join Stage") { toggleJoin() }
                    .controlSize(.small)
                    .disabled(!model.voice.isAvailable)
                    .help(isHere ? "Leave the stage channel" : "Join the stage channel")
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
        .confirmationDialog("End this stage?", isPresented: $confirmingEnd, titleVisibility: .visible) {
            Button("End Stage", role: .destructive) {
                Task { await model.endStage(channel.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(LocalizedString.string("voice.stage.endHint"))
        }
    }

    /// The microphone controls of a stage the user is in: their own request, and the
    /// requests a moderator can grant.
    private var speaking: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if me?.requestedToSpeak == true {
                    Button("Withdraw Request") {
                        Task { await model.withdrawRequestToSpeak(channel.id, guild: channel.guildID) }
                    }
                    .controlSize(.small)
                    .help("Withdraw your request for the microphone")
                } else {
                    Button("Request to Speak") {
                        Task { await model.requestToSpeak(channel.id, guild: channel.guildID) }
                    }
                    .controlSize(.small)
                    .help("Ask the moderators for the microphone")
                }
                Spacer(minLength: 0)
            }
            if !requesters.isEmpty {
                Text(LocalizedString.string("voice.stage.requested"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(requesters) { participant in
                    HStack(spacing: 8) {
                        Text(name(participant.user)).font(.system(size: 12))
                        Spacer(minLength: 0)
                        if canInvite {
                            Button("Invite to Speak") {
                                Task {
                                    await model.inviteToSpeak(channel.id, guild: channel.guildID,
                                                              user: participant.user)
                                }
                            }
                            .controlSize(.small)
                            .help("Clear this member's request and grant the microphone")
                        }
                    }
                }
            }
            if canInvite && !speakers.isEmpty {
                Text(LocalizedString.string("voice.stage.speakers"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(speakers) { participant in
                    HStack(spacing: 8) {
                        Text(name(participant.user)).font(.system(size: 12))
                        Spacer(minLength: 0)
                        Button("Move to Audience") {
                            Task {
                                await model.moveToAudience(guild: channel.guildID,
                                                           user: participant.user)
                            }
                        }
                        .controlSize(.small)
                        .help("Move this member back into the audience")
                    }
                }
            }
        }
    }

    private func name(_ user: Snowflake) -> String {
        model.knownUser(user)?.displayName ?? "Member"
    }

    private func live(_ instance: StageInstance) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(instance.topic).font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Edit Topic") {
                    topic = instance.topic
                    privacy = instance.privacyLevel
                    editing = true
                }
                .controlSize(.small)
                Button("End Stage", role: .destructive) { confirmingEnd = true }
                    .controlSize(.small)
                Spacer(minLength: 0)
            }
        }
    }

    private func form(starting: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Stage topic", text: $topic)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { submit(starting: starting) }
                Text("\(topic.count)/\(StageInstance.Limits.topicLength)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(topic.count > StageInstance.Limits.topicLength ? .red : .secondary)
                    .accessibilityLabel("\(topic.count) of \(StageInstance.Limits.topicLength) characters")
            }
            HStack(spacing: 8) {
                Picker("Privacy", selection: $privacy) {
                    ForEach(StageInstance.PrivacyLevel.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.menu).labelsHidden().controlSize(.small)
                .help("Who may join the stage")
                if starting {
                    Toggle("Notify members", isOn: $notify)
                        .toggleStyle(.checkbox).controlSize(.small)
                }
                Spacer(minLength: 0)
                if !starting {
                    Button("Cancel") { editing = false }.controlSize(.small)
                }
                Button(starting ? "Start Stage" : "Save") { submit(starting: starting) }
                    .controlSize(.small)
                    .disabled(StageInstance.validationFailure(topic: topic) != nil)
            }
        }
    }

    private func privacyBadge(_ level: StageInstance.PrivacyLevel) -> some View {
        Text(level.title)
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
        else { model.voice.join(guild: channel.guildID, channel: channel.id, name: channel.name,
                                     startTime: channel.voiceStartTime) }
    }
}
