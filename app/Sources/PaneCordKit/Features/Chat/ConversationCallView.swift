import SwiftUI

struct ConversationCallButton: View {
    @Environment(AppModel.self) private var model
    let channel: PrivateChannel

    var body: some View {
        let active = model.voice.channel == channel.id
        let call = model.dmCall(channel: channel.id)
        let key = active ? "voice.panel.disconnect" : call == nil ? "chat.header.startCall" : "sidebar.dm.joinCall"
        let label = LocalizedString.string(key)
        Button(label, systemImage: active ? "phone.down.fill" : "phone.fill") {
            if active {
                model.leavePrivateCall(channel.id)
            } else {
                model.startPrivateCall(channel)
            }
        }
        .labelStyle(.iconOnly)
        .help(label)
        .accessibilityLabel(label)
        .disabled(!active && (!model.voice.isAvailable || call?.unavailable == true))
    }
}

/// A call surface in the conversation. The account-scoped controller owns media and lifetime.
struct ConversationCallView: View {
    @Environment(AppModel.self) private var model
    let channel: PrivateChannel

    var body: some View {
        let voice = model.voice
        let active = voice.channel == channel.id
        let call = model.dmCall(channel: channel.id)
        let failed = voice.failedChannel == channel.id
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusColor(active: active, failed: failed))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)

                HStack(spacing: 6) {
                    Text(channel.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("·")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                    Text(status)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(statusColor(active: active, failed: failed))
                        .lineLimit(1)
                    if active, let start = voice.channelStartTime {
                        Text("·")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let clock = VoiceCallDuration.clock(since: start, now: context.date)
                            Text(clock)
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(LocalizedString.string("voice.callDuration", clock))
                        }
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if active {
                        let controls = model.callControlAccessibility
                        CallBannerIconButton(
                            symbol: voice.muted ? "mic.slash.fill" : "mic.fill",
                            label: controls.mic.label,
                            activeColor: voice.muted ? .red : nil,
                            disabled: !voice.canPreview
                        ) {
                            voice.setControls(muted: !voice.muted, deafened: voice.deafened)
                        }
                        .accessibilityValue(controls.mic.value)
                        .accessibilityAddTraits(controls.mic.isSelected ? .isSelected : [])

                        CallBannerIconButton(
                            symbol: voice.deafened ? "speaker.slash.fill" : "headphones",
                            label: controls.headphones.label,
                            activeColor: voice.deafened ? .red : nil,
                            disabled: !voice.canPreview
                        ) {
                            voice.setControls(muted: voice.muted, deafened: !voice.deafened)
                        }
                        .accessibilityValue(controls.headphones.value)
                        .accessibilityAddTraits(controls.headphones.isSelected ? .isSelected : [])

                        if model.isRinging(channel.id) {
                            CallBannerPillButton(
                                title: LocalizedString.string("chat.header.stopRinging"),
                                tint: nil
                            ) {
                                Task { await model.stopRinging(channel.id) }
                            }
                        }

                        CallBannerActionButton(
                            symbol: "phone.down.fill",
                            label: LocalizedString.string("voice.panel.disconnect"),
                            fill: .red
                        ) {
                            model.leavePrivateCall(channel.id)
                        }
                    } else {
                        let key = call == nil ? "chat.header.startCall" : "sidebar.dm.joinCall"
                        let disabled = !voice.isAvailable || call?.unavailable == true
                        CallBannerPillButton(
                            title: LocalizedString.string(key),
                            symbol: "phone.fill",
                            tint: .green,
                            disabled: disabled
                        ) {
                            model.startPrivateCall(channel)
                        }
                    }
                }
            }

            if active {
                if !voice.participants.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(voice.participants) { participant in
                                CallParticipantChip(
                                    participant: participant,
                                    name: displayName(participant.user),
                                    user: participantUser(participant.user)
                                )
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .frame(height: 30)
                }

                if !voice.videoTiles.isEmpty || voice.screenTile != nil {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            if let tile = voice.screenTile {
                                VideoTile(name: displayName(tile.user), buffer: tile.buffer, fitsContent: true)
                                    .frame(width: 212)
                            }
                            ForEach(voice.videoTiles) { tile in
                                VideoTile(name: displayName(tile.user), buffer: tile.buffer)
                                    .frame(width: 160)
                            }
                        }
                    }
                    .frame(height: 110)
                }
            }

            if active || failed, let error = voice.error ?? (active ? model.ringError : nil) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            ZStack {
                Rectangle().fill(.regularMaterial)
                Rectangle().fill(statusColor(active: active, failed: failed).opacity(0.06))
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.primary.opacity(0.10))
                .frame(height: 0.5)
        }
        .accessibilityElement(children: .contain)
    }

    private func statusColor(active: Bool, failed: Bool) -> Color {
        if failed { return .red }
        if active {
            if !model.voice.canPreview { return .orange }
            if model.isRinging(channel.id), model.dmCall(channel: channel.id)?.ringing.isEmpty != true {
                return .orange
            }
            return .green
        }
        return .green
    }

    private var status: String {
        if model.voice.failedChannel == channel.id { return LocalizedString.string("call.failed") }
        if model.voice.channel == channel.id {
            if model.isRinging(channel.id), model.dmCall(channel: channel.id)?.ringing.isEmpty != true {
                return LocalizedString.string("call.ringing")
            }
            if !model.voice.canPreview { return LocalizedString.string("call.connecting") }
        }
        return LocalizedString.string("sidebar.dm.callActive")
    }

    private func displayName(_ id: Snowflake) -> String {
        if let me = model.currentUser, me.id == id { return me.displayName }
        return model.knownUser(id)?.displayName
            ?? channel.recipients.first { $0.id == id }?.displayName
            ?? String(id)
    }

    private func participantUser(_ id: Snowflake) -> User? {
        if let me = model.currentUser, me.id == id { return me }
        return model.knownUser(id) ?? channel.recipients.first { $0.id == id }
    }
}

private struct CallParticipantChip: View {
    let participant: VoiceParticipant
    let name: String
    let user: User?

    var body: some View {
        HStack(spacing: 6) {
            if let user {
                AvatarView(user: user, size: 20, showsStatus: false, animatesDecoration: false)
                    .overlay {
                        if participant.speaking {
                            Circle().strokeBorder(.green, lineWidth: 1.5).padding(-1.5)
                        }
                    }
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "person.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(participant.speaking ? Color.green : Color.secondary)
                    .accessibilityHidden(true)
            }

            Text(name)
                .font(.system(size: 12, weight: participant.speaking ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if participant.selfMuted || participant.muted {
                Image(systemName: "mic.slash.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
            if participant.selfDeafened || participant.deafened {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
            }
            if participant.cameraOn {
                Image(systemName: "video.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
            if participant.streaming {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(participant.speaking ? Color.green.opacity(0.16) : Color.primary.opacity(0.10))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(participant.speaking ? Color.green.opacity(0.65) : Color.primary.opacity(0.08),
                              lineWidth: participant.speaking ? 1 : 0.5)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(VoiceParticipantAnnouncement.text(name: name, participant: participant))
    }
}

private struct CallBannerIconButton: View {
    let symbol: String
    let label: String
    var activeColor: Color?
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(activeColor != nil ? Color.white : Color.primary)
                .frame(width: 30, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(backgroundColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.primary.opacity(activeColor != nil ? 0 : 0.08), lineWidth: 0.5)
                )
                .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
    }

    private var backgroundColor: Color {
        if let activeColor {
            return hovering && !disabled ? activeColor.opacity(0.88) : activeColor
        }
        return Color.primary.opacity(hovering && !disabled ? 0.20 : 0.13)
    }
}

private struct CallBannerActionButton: View {
    let symbol: String
    let label: String
    let fill: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 28)
                .background(
                    Capsule(style: .continuous)
                        .fill(hovering ? fill.opacity(0.86) : fill)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct CallBannerPillButton: View {
    let title: String
    var symbol: String?
    var tint: Color?
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(tint != nil ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                Capsule(style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(.primary.opacity(tint != nil ? 0 : 0.10), lineWidth: 0.5)
            )
            .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(disabled)
        .help(title)
        .accessibilityLabel(title)
    }

    private var backgroundColor: Color {
        if let tint {
            return hovering && !disabled ? tint.opacity(0.86) : tint
        }
        return Color.primary.opacity(hovering && !disabled ? 0.20 : 0.13)
    }
}
