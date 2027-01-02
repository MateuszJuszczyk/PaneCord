import SwiftUI

enum PrivateCallStatus: String {
    case failed = "call.failed"
    case ringing = "call.ringing"
    case connecting = "call.connecting"
    case active = "sidebar.dm.callActive"
    case incoming = "sidebar.dm.callIncoming"
    case unavailable = "sidebar.dm.callUnavailable"

    init(call: DiscordCall, incoming: Bool) {
        if call.unavailable { self = .unavailable }
        else if incoming && !call.ringing.isEmpty { self = .incoming }
        else { self = .active }
    }

    var label: String { LocalizedString.string(rawValue) }

    var color: Color {
        switch self {
        case .failed: .red
        case .ringing, .connecting: .orange
        case .active, .incoming: .green
        case .unavailable: .secondary
        }
    }
}

extension AppModel {
    /// The local voice leg can precede Discord's first call event. Once the event arrives,
    /// its empty ringing list ends the outgoing indication even before local cleanup.
    func privateCallStatus(_ id: Snowflake) -> PrivateCallStatus? {
        let call = dmCall(channel: id)
        if voice.channel == id {
            if isRinging(id), call?.ringing.isEmpty != true { return .ringing }
            return voice.canPreview ? .active : .connecting
        }
        if voice.failedChannel == id { return .failed }
        return call.map { PrivateCallStatus(call: $0, incoming: isIncomingCall($0)) }
    }

    func privateCallAction(_ id: Snowflake) -> (label: String, disabled: Bool) {
        if voice.channel == id { return (LocalizedString.string("voice.panel.disconnect"), false) }
        let call = dmCall(channel: id)
        let key = voice.failedChannel == id ? "common.retry" : call == nil ? "chat.header.startCall" : "sidebar.dm.joinCall"
        return (LocalizedString.string(key), !voice.isAvailable || isMessageRequest(id) || call?.unavailable == true)
    }

    func isIncomingCall(_ call: DiscordCall) -> Bool {
        guard let me = currentUser?.id else { return false }
        return !call.unavailable && voice.channel != call.channelID
            && !voice.dismissedIncomingRings.contains(call.channelID) && call.isRinging(me)
    }
}

struct ConversationCallButton: View {
    @Environment(AppModel.self) private var model
    let channel: PrivateChannel

    var body: some View {
        let active = model.voice.channel == channel.id
        let (label, disabled) = model.privateCallAction(channel.id)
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
        .disabled(disabled)
    }
}

/// A call surface in the conversation. The account-scoped controller owns media and lifetime.
struct ConversationCallView: View {
    @Environment(AppModel.self) private var model
    let channel: PrivateChannel

    var body: some View {
        let voice = model.voice
        let active = voice.channel == channel.id
        let status = model.privateCallStatus(channel.id) ?? .active
        VStack(alignment: .leading, spacing: 10) {
            header(status: status, active: active)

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

                if !voice.videoTiles.isEmpty || !voice.screenTiles.isEmpty {
                    let isFocus = voice.screenLayoutMode == .focus && voice.screenTiles.count > 1
                    VStack(alignment: .leading, spacing: 6) {
                        if voice.screenTiles.count > 1 {
                            HStack(spacing: 6) {
                                let toggleLabel = LocalizedString.string(
                                    voice.screenLayoutMode == .focus ? "voice.screen.layout.grid" : "voice.screen.layout.focus"
                                )
                                Button {
                                    voice.toggleScreenLayoutMode()
                                } label: {
                                    Label(toggleLabel, systemImage: voice.screenLayoutMode == .focus ? "square.grid.2x2" : "rectangle.inset.filled")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .buttonStyle(.plainHand)
                                .foregroundStyle(.secondary)
                                .help(toggleLabel)
                                .accessibilityLabel(toggleLabel)
                                Spacer()
                            }
                        }
                        if isFocus, let mainTile = voice.focusedScreenTile {
                            streamTile(mainTile, voice: voice)
                                .frame(maxWidth: .infinity)
                                .frame(height: 180)
                            let secondary = voice.secondaryScreenTiles
                            if !secondary.isEmpty || !voice.videoTiles.isEmpty {
                                ScrollView(.horizontal) {
                                    HStack(spacing: 8) {
                                        ForEach(secondary) { tile in
                                            streamTile(tile, voice: voice)
                                                .frame(width: 148)
                                        }
                                        ForEach(voice.videoTiles) { tile in
                                            let name = displayName(tile.user)
                                            VideoTile(name: name, buffer: tile.buffer)
                                                .frame(width: 148)
                                                .accessibilityLabel([name, LocalizedString.string("a11y.voice.camera")].joined(separator: ", "))
                                        }
                                    }
                                }
                                .frame(height: 84)
                            }
                        } else {
                            ScrollView(.horizontal) {
                                HStack(spacing: 8) {
                                    ForEach(voice.screenTiles) { tile in
                                        streamTile(tile, voice: voice)
                                            .frame(width: 212)
                                    }
                                    ForEach(voice.videoTiles) { tile in
                                        let name = displayName(tile.user)
                                        VideoTile(name: name, buffer: tile.buffer)
                                            .frame(width: 160)
                                            .accessibilityLabel([name, LocalizedString.string("a11y.voice.camera")].joined(separator: ", "))
                                    }
                                }
                            }
                            .frame(height: 110)
                        }
                    }
                }
            }

            if active || status == .failed, let error = voice.error ?? (active ? model.ringError : nil) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(error)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background {
            ZStack {
                Rectangle().fill(.regularMaterial)
                Rectangle().fill(status.color.opacity(0.06))
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.primary.opacity(0.10))
                .frame(height: 0.5)
        }
        .accessibilityElement(children: .contain)
    }

    private func header(status: PrivateCallStatus, active: Bool) -> some View {
        let voice = model.voice
        let summary = HStack(spacing: 6) {
            Circle()
                .fill(status.color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(channel.displayName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .help(channel.displayName)
                .lineLimit(1)
            Text("·").accessibilityHidden(true)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
            Text(status.label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(status.color)
                .lineLimit(1)
                .layoutPriority(1)
            if active, let start = voice.channelStartTime {
                Text("·").accessibilityHidden(true)
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let clock = VoiceCallDuration.clock(since: start, now: context.date)
                    Text(clock)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel(LocalizedString.string("voice.callDuration", clock))
                }
            }
        }
        .accessibilityElement(children: .combine)

        let actions = HStack(spacing: 6) {
            if active {
                let controls = model.callControlAccessibility
                CallBannerIconButton(
                    symbol: controls.mic.isLive ? "mic.fill" : "mic.slash.fill",
                    label: controls.mic.label,
                    activeColor: controls.mic.isSelected ? .red : nil,
                    disabled: !voice.canPreview || !model.canToggleVoiceMute
                ) {
                    model.toggleMute()
                }
                .accessibilityValue(controls.mic.value)
                .accessibilityAddTraits(controls.mic.isSelected ? .isSelected : [])

                CallBannerIconButton(
                    symbol: controls.headphones.isSelected ? "speaker.slash.fill" : "headphones",
                    label: controls.headphones.label,
                    activeColor: controls.headphones.isSelected ? .red : nil,
                    disabled: !voice.canPreview
                ) {
                    model.toggleDeafen()
                }
                .accessibilityValue(controls.headphones.value)
                .accessibilityAddTraits(controls.headphones.isSelected ? .isSelected : [])

                if !voice.watchedScreens.isEmpty {
                    let watchedLabel = voice.watchedScreens.count == 1
                        ? LocalizedString.string("voice.screen.watching", displayName(voice.watchedScreens[0]))
                        : voice.watchedScreens.map(displayName).joined(separator: ", ")
                    CallBannerIconButton(symbol: "eye.slash.fill", label: LocalizedString.string("voice.screen.watch.stop")) {
                        voice.stopWatchingScreen()
                    }
                    .accessibilityValue(watchedLabel)
                }
                if voice.isSharingScreen {
                    CallBannerIconButton(symbol: "rectangle.on.rectangle.slash",
                                         label: LocalizedString.string("voice.screen.broadcast.stop"),
                                         activeColor: voice.hasScreenFrames ? .green : .orange) {
                        voice.stopScreenShare()
                    }
                    .accessibilityValue(LocalizedString.string(voice.hasScreenFrames ? "voice.screen.sharing" : "voice.screen.waiting"))
                }
                if status == .ringing {
                    let stop = LocalizedString.string("chat.header.stopRinging")
                    ViewThatFits(in: .horizontal) {
                        CallBannerPillButton(title: stop, action: stopRinging).fixedSize()
                        CallBannerIconButton(symbol: "bell.slash.fill", label: stop, action: stopRinging)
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
                let (label, disabled) = model.privateCallAction(channel.id)
                CallBannerPillButton(
                    title: label,
                    symbol: "phone.fill",
                    tint: .green,
                    disabled: disabled
                ) {
                    model.startPrivateCall(channel)
                }
            }
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                summary
                Spacer(minLength: 8)
                actions
            }
            VStack(alignment: .trailing, spacing: 6) {
                summary.frame(maxWidth: .infinity, alignment: .leading)
                actions
            }
        }
    }

    private func stopRinging() {
        Task { await model.stopRinging(channel.id) }
    }

    private func streamTile(_ tile: VideoTileFrame, voice: VoiceController) -> some View {
        let name = displayName(tile.user)
        return VideoTile(
            name: name,
            buffer: tile.buffer,
            fitsContent: true,
            screenControls: ScreenStreamControls(
                isPinned: voice.pinnedScreen == tile.user && voice.screenLayoutMode == .focus,
                isMuted: voice.isScreenMuted(tile.user),
                volume: voice.screenVolume(for: tile.user),
                onTogglePin: { voice.pinScreen(tile.user) },
                onToggleMute: { voice.setScreenMuted(!voice.isScreenMuted(tile.user), for: tile.user) },
                onVolumeChange: { voice.setScreenVolume($0, for: tile.user) },
                onClose: { voice.stopWatchingScreen(tile.user) }
            )
        )
        .accessibilityLabel(LocalizedString.string("voice.screen.watching", name))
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
                .frame(maxWidth: 180, alignment: .leading)
                .help(name)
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
        .buttonStyle(.plainHand)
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
        .buttonStyle(.plainHand)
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
        .buttonStyle(.plainHand)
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
