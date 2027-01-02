import SwiftUI

/// Spoken form of one voice participant: the name, then every flag the row draws as an icon.
enum VoiceParticipantAnnouncement {
    static func text(name: String, participant: VoiceParticipant, mutedForYou: Bool = false) -> String {
        var parts = [name]
        if participant.speaking { parts.append(LocalizedString.string("a11y.voice.speaking")) }
        if participant.speakingSoundboard { parts.append(LocalizedString.string("a11y.voice.soundboard")) }
        if participant.cameraOn { parts.append(LocalizedString.string("a11y.voice.camera")) }
        if participant.streaming { parts.append(LocalizedString.string("a11y.voice.screen")) }
        if let viewers = participant.streamViewers { parts.append(LocalizedString.string("a11y.voice.watching", Int(viewers))) }
        if participant.streamPaused { parts.append(LocalizedString.string("a11y.voice.paused")) }
        if participant.suppressed { parts.append(LocalizedString.string("a11y.voice.suppressed")) }
        if participant.muted { parts.append(LocalizedString.string("a11y.voice.serverMuted")) }
        if participant.deafened { parts.append(LocalizedString.string("a11y.voice.serverDeafened")) }
        if participant.selfMuted { parts.append(LocalizedString.string("a11y.voice.muted")) }
        if participant.selfDeafened { parts.append(LocalizedString.string("a11y.voice.deafened")) }
        if mutedForYou { parts.append(LocalizedString.string("a11y.voice.mutedForYou")) }
        return parts.joined(separator: ", ")
    }
}

/// What a screen reader should say about the local microphone and deafen
/// toggles: the action as the label, and the state that decides whether
/// audio is actually being sent as the value — never colour alone. A
/// server-side mute and a not-yet-signalled local change (see
/// `VoiceController.controlsSyncError`) are spelled out separately from
/// the local flags.
enum MicrophoneAccessibility {
    struct State: Equatable {
        var label: String
        var value: String
        var isSelected: Bool
        /// Whether this toggle is on its live side (mic sending, or
        /// playback not deafened) right now.
        var isLive: Bool
    }

    static func microphone(muted: Bool, deafened: Bool, serverMuted: Bool,
                           syncError: String?, captureOpen: Bool = true) -> State {
        var parts: [String] = []
        if serverMuted { parts.append(LocalizedString.string("a11y.voice.serverMuted")) }
        if muted || deafened { parts.append(LocalizedString.string("a11y.voice.muted")) }
        if parts.isEmpty {
            parts.append(LocalizedString.string(captureOpen ? "settings.common.on" : "settings.common.off"))
        }
        if let syncError { parts.append(syncError) }
        return State(
            label: LocalizedString.string(muted ? "sidebar.panel.unmute" : "sidebar.panel.mute"),
            value: parts.joined(separator: ", "),
            isSelected: muted || deafened || serverMuted,
            isLive: captureOpen && !muted && !deafened && !serverMuted
        )
    }

    static func deafen(deafened: Bool, serverDeafened: Bool, syncError: String?) -> State {
        var parts: [String] = []
        if serverDeafened { parts.append(LocalizedString.string("a11y.voice.serverDeafened")) }
        if deafened { parts.append(LocalizedString.string("a11y.voice.deafened")) }
        if let syncError { parts.append(syncError) }
        return State(
            label: LocalizedString.string(deafened ? "sidebar.panel.undeafen" : "sidebar.panel.deafen"),
            value: parts.joined(separator: ", "),
            isSelected: deafened || serverDeafened,
            isLive: !deafened && !serverDeafened
        )
    }
}

extension AppModel {
    var callControlAccessibility: (mic: MicrophoneAccessibility.State, headphones: MicrophoneAccessibility.State) {
        let own = currentUser.flatMap { me in voice.participants.first { $0.user == me.id } }
        let syncStatus = voice.controlsInFlight ? LocalizedString.string("members.integrations.syncing") : voice.controlsSyncError
        return (
            MicrophoneAccessibility.microphone(muted: voice.muted, deafened: voice.deafened,
                                                serverMuted: voice.serverInputBlocked || own?.muted == true, syncError: syncStatus,
                                                captureOpen: voice.captureOpen),
            MicrophoneAccessibility.deafen(deafened: voice.deafened, serverDeafened: voice.serverOutputBlocked || own?.deafened == true,
                                            syncError: syncStatus)
        )
    }
}

@MainActor private final class CallPanelLifetime {
    var ticket: UUID?
}

struct VoiceConnectionPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var camera = CameraCapture()
    @State private var screen = ScreenCapture()
    @State private var showsActivities = false
    @State private var showsSoundboard = false
    @State private var showsScreen = false
    @State private var showsCall = false
    @State private var lifetime = CallPanelLifetime()

    var body: some View {
        let voice = model.voice
        Group {
            if voice.isActive || voice.error != nil { panel(voice) }
        }
        .voiceMotion(value: voice.isActive || voice.error != nil)
    }

    @ViewBuilder
    private func panel(_ voice: VoiceController) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                header(voice)

                // Constrain the combined media and messages rather than just the
                // roster. Keep the header and media controls outside the scroll.
                ScrollView {
                    panelContent(voice)
                        // Room for the speaking ring, which the scroll view would cut off.
                        .padding(.horizontal, 4)
                        .onGeometryChange(for: CGFloat.self) { min(280, $0.size.height.rounded(.up)) } action: { next in
                            if panelContentHeight != next { panelContentHeight = next }
                        }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: panelContentHeight)
                .padding(.horizontal, -4)

                if voice.isActive { actionBar(voice) }
            }
            .voiceMotion(value: VoiceLayoutState(
                isShown: voice.isActive,
                participants: voice.participants.map(\.user),
                hasVideoTiles: !voice.videoTiles.isEmpty,
                hasScreenTile: !voice.screenTiles.isEmpty,
                watching: voice.watchingScreen,
                hasMessages: voice.accessNotice != nil || voice.error != nil || voice.screenError != nil || model.voiceEffectError != nil,
                screenCount: voice.screenTiles.count))
            .voiceMotion(value: camera.isRunning)
            .voiceMotion(value: screen.isRunning)
            .voiceMotion(value: camera.state.panelNote?.text)
            .voiceMotion(value: screen.state.panelNote(sharing: voice.isSharingScreen)?.text)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.primary.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
            )
            .overlay(alignment: .topTrailing) {
                if let channel = voice.channel {
                    VoiceEffectOverlay(channel: channel)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .accessibilityElement(children: .contain)
            .task { camera.refreshDevices() }
            .sheet(isPresented: $showsActivities) {
                if let channel = voice.channel { ActivitiesView(channel: channel).id(channel) }
            }
            .sheet(isPresented: $showsScreen) {
                if let screenTile = voice.screenTile {
                    VideoTile(name: name(screenTile.user), buffer: screenTile.buffer, fitsContent: true)
                        .frame(minWidth: 480, idealWidth: 880, minHeight: 270, idealHeight: 495)
                        .padding()
                        .toolbar {
                            Button(LocalizedString.string("voice.screen.closeViewer")) { showsScreen = false }
                                .keyboardShortcut(.cancelAction)
                        }
                }
            }
            .sheet(isPresented: $showsCall) {
                CallWorkspace(voice: voice, camera: camera, screen: screen, run: performMediaAction,
                              name: name, user: participantUser)
            }
            .onChange(of: voice.watchingScreen) { _, watching in
                if watching == nil { showsScreen = false }
            }
            .onChange(of: voice.channel) { _, _ in
                showsActivities = false
                showsSoundboard = false
                showsCall = false
            }
            .onAppear {
                if lifetime.ticket == nil { lifetime.ticket = voice.attachCallPanel() }
            }
            .onDisappear {
                guard let ticket = lifetime.ticket else { return }
                lifetime.ticket = nil
                voice.detachCallPanel(ticket, camera: camera, screen: screen)
            }
    }

    @State private var panelContentHeight: CGFloat = 110

    private func panelContent(_ voice: VoiceController) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if voice.isActive {
                if !voice.videoTiles.isEmpty {
                    VideoTileRow(tiles: voice.videoTiles, name: name)
                        .transition(.voiceSection)
                }

                if !voice.screenTiles.isEmpty {
                    ForEach(voice.screenTiles) { tile in
                        let controls = ScreenStreamControls(
                            isPinned: voice.pinnedScreen == tile.user && voice.screenLayoutMode == .focus,
                            isMuted: voice.isScreenMuted(tile.user),
                            volume: voice.screenVolume(for: tile.user),
                            onTogglePin: { voice.pinScreen(tile.user) },
                            onToggleMute: { voice.setScreenMuted(!voice.isScreenMuted(tile.user), for: tile.user) },
                            onVolumeChange: { voice.setScreenVolume($0, for: tile.user) },
                            onClose: { voice.stopWatchingScreen(tile.user) }
                        )
                        ZStack(alignment: .topTrailing) {
                            Button {
                                voice.focusScreen(tile.user)
                                showsScreen = true
                            } label: {
                                VideoTile(
                                    name: name(tile.user),
                                    buffer: tile.buffer,
                                    fitsContent: true,
                                    screenControls: controls,
                                    showsScreenControls: false
                                )
                                .frame(height: 128)
                                .clipShape(RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plainHand)
                            .help(LocalizedString.string("voice.screen.enlarge"))
                            .accessibilityLabel(LocalizedString.string("voice.screen.enlarge"))

                            ScreenStreamControlsView(name: name(tile.user), controls: controls)
                        }
                        .transition(.voiceSection)
                    }
                } else if let user = voice.watchingScreen {
                    Text(LocalizedString.string("voice.screen.watching", name(user)))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }

                participantsList(voice)

                activePreviews(voice)

                if let error = model.voiceEffectError {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
                if let error = voice.screenError {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }

            if let notice = voice.accessNotice {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = voice.error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One row when everything fits. In a narrow sidebar the status line moves under the title,
    /// so the buttons can't squeeze the status and call timer down to a couple of glyphs.
    private func header(_ voice: VoiceController) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    title(voice)
                    statusLine(voice)
                }
                Spacer(minLength: 4)
                headerButtons(voice)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    title(voice)
                    Spacer(minLength: 4)
                    headerButtons(voice)
                }
                statusLine(voice)
            }
        }
    }

    private func title(_ voice: VoiceController) -> some View {
        Text(voice.isActive ? voice.channelName : LocalizedString.string("voice.panel.disconnected"))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
    }

    /// The region shows only where all of it fits; the connection info has it too. The timer never
    /// truncates, so in a very narrow sidebar the status does.
    private func statusLine(_ voice: VoiceController) -> some View {
        ViewThatFits(in: .horizontal) {
            statusLine(voice, region: voice.region)
            statusLine(voice, region: nil)
        }
    }

    private func statusLine(_ voice: VoiceController, region: String?) -> some View {
        HStack(spacing: 4) {
            Text(status(voice.phase))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(phaseColor(voice))
                .lineLimit(1)
                .contentTransition(.opacity)
                .voiceMotion(value: voice.phase, duration: 0.2)
            if voice.isActive, let start = voice.channelStartTime {
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let clock = VoiceCallDuration.clock(since: start, now: context.date)
                    Text(clock)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityLabel(LocalizedString.string("voice.callDuration", clock))
                }
            }
            if voice.isActive, let region {
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Text(region)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(LocalizedString.string("voice.region", region))
            }
            if voice.isActive, voice.phase == "connected" || voice.phase == "ready" {
                VoiceConnectionInfoButton(details: voice.connection, region: voice.region)
            }
        }
    }

    @ViewBuilder
    private func headerButtons(_ voice: VoiceController) -> some View {
        if voice.isActive {
            HStack(spacing: 4) {
                if let channel = voice.channel {
                    VoiceHeaderIconButton(
                        symbol: "bubble.left.fill",
                        label: LocalizedString.string("voice.chat.open"),
                        fill: nil
                    ) {
                        Task { await model.open(channel: channel) }
                    }
                }
                VoiceHeaderIconButton(
                    symbol: "arrow.up.left.and.arrow.down.right",
                    label: LocalizedString.string("voice.call.open"),
                    fill: nil
                ) {
                    showsCall = true
                }
                VoiceHeaderIconButton(
                    symbol: "phone.down.fill",
                    label: LocalizedString.string("voice.panel.disconnect"),
                    fill: .red
                ) {
                    model.disconnectVoice()
                }
                .padding(.leading, 4)
            }
        }
    }

    @ViewBuilder
    private func participantsList(_ voice: VoiceController) -> some View {
        if voice.participants.isEmpty {
            Text(LocalizedString.string("voice.panel.empty"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.vertical, 2)
        } else {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(voice.participants) { participant in
                    VoiceParticipantRow(
                        participant: participant,
                        name: name(participant.user),
                        user: participantUser(participant.user),
                        watchTitle: watchTitle(for: participant),
                        onWatch: { performMediaAction { await voice.watchScreen(participant.user) } },
                        model: model
                    )
                    .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder
    private func actionBar(_ voice: VoiceController) -> some View {
        HStack(spacing: 4) {
            CameraControlGroup(camera: camera, voice: voice, run: performMediaAction)
            ScreenControlGroup(screen: screen, voice: voice, run: performMediaAction)
            VoiceEffectPicker()
            if let channel = voice.channel, let guild = model.guild(owningChannel: channel) {
                VoiceActionSquareButton(
                    symbol: "music.note.list",
                    label: LocalizedString.string("voice.soundboard.title"),
                    active: showsSoundboard
                ) {
                    showsSoundboard.toggle()
                }
                .popover(isPresented: $showsSoundboard, arrowEdge: .top) {
                    SoundboardPicker(guild: guild, channel: channel)
                        .padding(12)
                        .frame(width: 260)
                }

                VoiceActionSquareButton(
                    symbol: "app.badge",
                    label: LocalizedString.string("activities.menuItem"),
                    active: showsActivities
                ) {
                    showsActivities = true
                }
            }
        }
    }

    @ViewBuilder
    private func activePreviews(_ voice: VoiceController) -> some View {
        if camera.isRunning, let session = camera.session {
            ZStack(alignment: .bottomLeading) {
                CameraPreview(session: session)
                    .frame(maxWidth: .infinity)
                    .frame(height: 108)
                    .clipShape(RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous))
                    .accessibilityLabel(LocalizedString.string("voice.panel.cameraPreview"))
                PreviewStatusBadge(
                    text: LocalizedString.string(voice.hasCameraFrames ? "voice.camera.sharing"
                        : voice.isSendingCamera ? "voice.preview.starting" : "voice.preview.local"),
                    isLive: voice.hasCameraFrames
                )
            }
            .transition(.voiceSection)
        } else if let note = camera.state.panelNote {
            Text(note.text)
                .font(.system(size: 11))
                .foregroundStyle(note.isError ? .red : .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
        }

        if screen.isRunning {
            ZStack(alignment: .bottomLeading) {
                ScreenPreview(frames: screen.frames)
                    .frame(maxWidth: .infinity)
                    .frame(height: 108)
                    .clipShape(RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous))
                    .accessibilityLabel(LocalizedString.string("voice.panel.screenPreview"))
                PreviewStatusBadge(
                    text: LocalizedString.string(voice.hasScreenFrames ? "voice.screen.sharing"
                        : voice.isSharingScreen ? "voice.preview.starting" : "voice.preview.local"),
                    isLive: voice.hasScreenFrames
                )
            }
            .transition(.voiceSection)
        } else if let note = screen.state.panelNote(sharing: voice.isSharingScreen) {
            Text(note.text)
                .font(.system(size: 11))
                .foregroundStyle(note.isError ? .red : .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
        }
    }

    /// The bright system colours are too pale for small text on a light card.
    private func phaseColor(_ voice: VoiceController) -> Color {
        let color: Color = if !voice.isActive || voice.error != nil { .red } else {
            switch voice.phase {
            case "ready", "connected": .green
            case "idle": .red
            default: .orange
            }
        }
        return colorScheme == .light ? color.mix(with: .black, by: 0.4) : color
    }

    private func performMediaAction(_ action: @escaping @MainActor () async -> Void) {
        guard let ticket = lifetime.ticket else { return }
        let lifetime = lifetime
        Task {
            guard lifetime.ticket == ticket else { return }
            await action()
        }
    }

    private func watchTitle(for participant: VoiceParticipant) -> String? {
        let voice = model.voice
        if voice.watchedScreens.contains(participant.user) {
            return LocalizedString.string("voice.screen.watch.stop")
        }
        guard voice.canWatchMoreScreens, participant.streaming,
              let me = model.currentUser?.id, participant.user != me else { return nil }
        return LocalizedString.string("voice.screen.watch.start")
    }

    private func name(_ user: Snowflake) -> String {
        if let me = model.currentUser, me.id == user { return me.displayName }
        return model.member(user)?.displayName ?? model.knownUser(user)?.displayName ?? String(user)
    }

    private func participantUser(_ user: Snowflake) -> User? {
        if let me = model.currentUser, me.id == user { return me }
        if let member = model.member(user) { return member.user }
        return model.knownUser(user)
    }

    private func status(_ phase: String) -> String {
        switch phase {
        case "ready", "connected": LocalizedString.string("sidebar.dm.callActive")
        case "permission": LocalizedString.string("voice.panel.microphonePermission")
        case "idle": LocalizedString.string("voice.panel.disconnected")
        default: LocalizedString.string("call.connecting")
        }
    }
}

extension CameraCaptureState {
    var panelNote: (text: String, isError: Bool)? {
        switch self {
        case .idle, .running: nil
        case .requestingPermission: (LocalizedString.string("voice.camera.permission"), false)
        case .starting: (LocalizedString.string("voice.preview.starting"), false)
        case .denied: (LocalizedString.string("voice.camera.denied"), true)
        case .restricted: (LocalizedString.string("voice.camera.restricted"), true)
        case .noCamera: (LocalizedString.string("voice.camera.notFound"), true)
        case .failed(let message): (message, true)
        }
    }
}

extension ScreenCaptureState {
    func panelNote(sharing: Bool) -> (text: String, isError: Bool)? {
        switch self {
        case .idle:
            sharing ? (LocalizedString.string("voice.screen.waiting"), false) : nil
        case .running: nil
        case .requestingPermission: (LocalizedString.string("voice.screen.picker.permission"), false)
        case .starting: (LocalizedString.string("voice.preview.starting"), false)
        case .denied: (LocalizedString.string("voice.screen.picker.denied"), true)
        case .noSource: (LocalizedString.string("voice.screen.picker.empty"), true)
        case .failed(let message): (message, true)
        }
    }
}

private struct PreviewStatusBadge: View {
    let text: String
    let isLive: Bool

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isLive ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule(style: .continuous).fill(.black.opacity(0.65)))
        .padding(6)
    }
}

private struct VoiceHeaderIconButton: View {
    let symbol: String
    let label: String
    let fill: Color?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(fill != nil ? Color.white : Color.primary)
                .frame(width: 26, height: 26)
                .background(
                    Circle()
                        .fill(backgroundColor)
                )
        }
        .buttonStyle(.plainHand)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }

    private var backgroundColor: Color {
        if let fill {
            return hovering ? fill.opacity(0.85) : fill
        }
        return Color.primary.opacity(hovering ? 0.18 : 0.10)
    }
}

private struct VoiceActionSquareButton: View {
    let symbol: String
    let label: String
    var active = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(active ? Color.accentColor : Color.primary.opacity(hovering ? 0.16 : 0.10))
                )
        }
        .buttonStyle(.plainHand)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

extension CameraCapture {
    var canChooseDevice: Bool { state != .requestingPermission && state != .starting }

    func broadcastDisabled(for voice: VoiceController) -> Bool {
        guard !voice.isSendingCamera else { return false }
        return !voice.canSendCamera || !canChooseDevice || devices.isEmpty
            || (selectedID != nil && !devices.contains { $0.id == selectedID })
    }
}

private struct CameraControlGroup: View {
    let camera: CameraCapture
    let voice: VoiceController
    let run: (@escaping @MainActor () async -> Void) -> Void
    @State private var hoveringButton = false
    @State private var hoveringMenu = false

    private var broadcastDisabled: Bool {
        camera.broadcastDisabled(for: voice)
    }

    private var previewDisabled: Bool {
        voice.isSendingCamera || !voice.canPreview || !camera.canChooseDevice
            || (camera.devices.isEmpty && !camera.isRunning)
    }

    private var broadcastAction: String {
        LocalizedString.string(voice.isSendingCamera ? "voice.camera.broadcast.stop" : "voice.camera.broadcast.start")
    }

    private var previewAction: String {
        LocalizedString.string(camera.isRunning ? "voice.camera.preview.stop" : "voice.camera.preview.start")
    }

    var body: some View {
        HStack(spacing: 1) {
            Button {
                if voice.isSendingCamera {
                    voice.stopCamera()
                } else {
                    if camera.isRunning { voice.togglePreview(camera, for: .camera) }
                    guard let access = voice.videoAccess else { return }
                    run {
                        guard voice.videoAccess == access else { return }
                        await voice.setCameraEnabled(true, camera: camera)
                    }
                }
            } label: {
                Image(systemName: voice.isSendingCamera ? "video.fill" : "video")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(voice.isSendingCamera ? Color.white : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
                    .background(
                        UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8,
                                               bottomTrailingRadius: 2, topTrailingRadius: 2,
                                               style: .continuous)
                            .fill(voice.isSendingCamera
                                  ? Color.green
                                  : Color.primary.opacity(hoveringButton && !broadcastDisabled ? 0.16 : 0.10))
                    )
                    .contentShape(Rectangle())
                    .opacity(broadcastDisabled ? 0.38 : 1)
            }
            .buttonStyle(.plainHand)
            .onHover { hoveringButton = $0 }
            .help(broadcastAction)
            .accessibilityLabel(broadcastAction)
            .disabled(broadcastDisabled)

            Menu {
                Button(previewAction, systemImage: camera.isRunning ? "eye.slash" : "eye") {
                    voice.togglePreview(camera, for: .camera)
                }
                .disabled(previewDisabled)

                if !camera.devices.isEmpty || camera.selectedID != nil {
                    Divider()
                    Picker(LocalizedString.string("voice.panel.chooseCamera"),
                           selection: Binding(get: { camera.selectedID ?? "" },
                                              set: { camera.select($0.isEmpty ? nil : $0) })) {
                        Text(LocalizedString.string("settings.voice.systemDefault")).tag("")
                        if let selected = camera.selectedID, !camera.devices.contains(where: { $0.id == selected }) {
                            Text(LocalizedString.string("voice.camera.notFound")).tag(selected).disabled(true)
                        }
                        ForEach(camera.devices) { device in
                            Text(device.name).tag(device.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .disabled(voice.isSendingCamera || !camera.canChooseDevice)
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(camera.isRunning && !voice.isSendingCamera ? Color.accentColor : Color.secondary)
                    .frame(width: 20, height: 30)
                    .background(
                        UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2,
                                               bottomTrailingRadius: 8, topTrailingRadius: 8,
                                               style: .continuous)
                            .fill(.primary.opacity(hoveringMenu ? 0.16 : 0.10))
                    )
            }
            // A borderless menu draws only the symbol, in the accent, and drops the button around it.
            .menuStyle(.button)
            .buttonStyle(.plain).handPointer()
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { hoveringMenu = $0 }
            .help(LocalizedString.string("voice.panel.chooseCamera"))
            .accessibilityLabel(LocalizedString.string("voice.panel.chooseCamera"))
        }
    }
}

private struct ScreenControlGroup: View {
    let screen: ScreenCapture
    let voice: VoiceController
    let run: (@escaping @MainActor () async -> Void) -> Void
    @State private var hoveringMenu = false
    @State private var showsPreviewOptions = false

    private var previewDisabled: Bool {
        voice.isSharingScreen || !voice.canPreview || !screen.canStart
    }

    private var previewAction: String {
        LocalizedString.string(screen.isRunning ? "voice.screen.preview.stop" : "voice.screen.preview.start")
    }

    var body: some View {
        HStack(spacing: 1) {
            ScreenShareButton(screen: screen, voice: voice, run: run, pillStyle: true)
                .clipShape(
                    UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8,
                                           bottomTrailingRadius: 2, topTrailingRadius: 2,
                                           style: .continuous)
                )

            Button { showsPreviewOptions.toggle() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(screen.isRunning && !voice.isSharingScreen ? Color.accentColor : Color.secondary)
                    .frame(width: 20, height: 30)
                    .background(
                        UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2,
                                               bottomTrailingRadius: 8, topTrailingRadius: 8,
                                               style: .continuous)
                            .fill(.primary.opacity(hoveringMenu ? 0.16 : 0.10))
                    )
            }
            .buttonStyle(.plainHand)
            .popover(isPresented: $showsPreviewOptions) {
                previewOptions
            }
            .fixedSize()
            .onHover { hoveringMenu = $0 }
            .help(LocalizedString.string("voice.panel.chooseScreen"))
            .accessibilityLabel(LocalizedString.string("voice.panel.chooseScreen"))
        }
    }

    // Enumerate window titles only after the user opens the preview options.
    private var previewOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !screen.sources.isEmpty {
                Picker(LocalizedString.string("voice.panel.chooseScreen"),
                       selection: Binding(get: { screen.selectedID ?? "" },
                                          set: { screen.select($0.isEmpty ? nil : $0) })) {
                    Text(LocalizedString.string("voice.screen.primaryDisplay")).tag("")
                    if let selected = screen.selectedID, !screen.sources.contains(where: { $0.selectionKey == selected }) {
                        Text(LocalizedString.string("voice.screen.sourceUnavailable")).tag(selected).disabled(true)
                    }
                    ForEach(screen.sources, id: \.selectionKey) { source in
                        Text(source.name).tag(source.selectionKey)
                    }
                }
                .pickerStyle(.menu)
                .disabled(voice.isSharingScreen || !screen.canStart)
            }
            Button(previewAction, systemImage: screen.isRunning ? "eye.slash" : "eye") {
                showsPreviewOptions = false
                voice.togglePreview(screen, for: .screen)
            }
            .disabled(previewDisabled)
        }
        .padding(14)
        .frame(maxWidth: 340)
        .task { await screen.refreshSources() }
        .onDisappear { screen.dismissSourceList() }
    }
}

/// The participants whose video is arriving, above the roster. Nothing is drawn when nobody has
/// video, so the panel keeps its height.
private struct VideoTileRow: View {
    let tiles: [VideoTileFrame]
    let name: (Snowflake) -> String

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(tiles) { tile in
                    VideoTile(name: name(tile.user), buffer: tile.buffer)
                        .frame(width: 152, height: 100)
                        .clipShape(RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous))
                        .transition(.opacity)
                }
            }
            .voiceMotion(value: tiles.map(\.user))
        }
        .scrollIndicators(.hidden)
    }
}

/// A larger call surface shares the account's media and the sidebar's capture sources.
struct CallWorkspace: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let voice: VoiceController
    let camera: CameraCapture
    let screen: ScreenCapture
    let run: (@escaping @MainActor () async -> Void) -> Void
    let name: (Snowflake) -> String
    let user: (Snowflake) -> User?

    /// Small calls fit above the controls. For larger groups prefer scrolling
    /// to shrinking faces and buttons below a usable size.
    private func grid(in area: CGSize) -> (columns: [GridItem], height: CGFloat) {
        let count = max(1, voice.participants.count + voice.screenTiles.count
                        + (screen.isRunning ? 1 : 0) + (camera.isRunning ? 1 : 0))
        let capacity = max(1, Int((area.width - 32 + 12) / (232 + 12)))
        let rows = (count + capacity - 1) / capacity
        let columns = (count + rows - 1) / rows
        let tracks = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columns)
        guard rows <= 2 else { return (tracks, 150) }

        let watchButtons = voice.participants.filter { canOfferWatch($0) }.count
        let reserved = 32 + (rows - 1) * 12 + min(watchButtons, rows) * 30
        let height = ((area.height - CGFloat(reserved)) / CGFloat(rows)).rounded(.down)
        return (tracks, min(300, max(90, height)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Circle()
                    .fill(voice.canPreview ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(voice.channelName)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Button(LocalizedString.string("voice.screen.closeViewer"), systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            GeometryReader { area in
                roster(in: area.size)
            }
            Divider()
            // Keep Stop reachable even when the sender scrolls away or leaves the roster.
            if !voice.watchedScreens.isEmpty {
                HStack {
                    if voice.screenTiles.isEmpty {
                        ProgressView().controlSize(.small)
                    }
                    Text(voice.watchedScreens.count == 1
                         ? LocalizedString.string("voice.screen.watching", name(voice.watchedScreens[0]))
                         : voice.watchedScreens.map(name).joined(separator: ", "))
                        .lineLimit(1)
                    Spacer()
                    if voice.screenTiles.count > 1 {
                        let toggleLabel = LocalizedString.string(
                            voice.screenLayoutMode == .focus ? "voice.screen.layout.grid" : "voice.screen.layout.focus"
                        )
                        Button(toggleLabel, systemImage: voice.screenLayoutMode == .focus ? "square.grid.2x2" : "rectangle.inset.filled") {
                            voice.toggleScreenLayoutMode()
                        }
                        .fixedSize()
                    }
                    Button(LocalizedString.string("voice.screen.watch.stop"), systemImage: "stop.circle") {
                        voice.stopWatchingScreen()
                    }
                    .fixedSize()
                }
                .padding([.top, .horizontal], 16)
            }
            if let error = voice.screenError ?? captureError ?? voice.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding([.top, .horizontal], 16)
            }
            if let notice = voice.accessNotice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding([.top, .horizontal], 16)
            }
            if let syncError = voice.controlsSyncError {
                Text(syncError)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding([.top, .horizontal], 16)
            }
            HStack(spacing: 12) {
                let controls = model.callControlAccessibility
                CallWorkspaceButton(
                    symbol: controls.mic.isLive ? "mic.fill" : "mic.slash.fill",
                    label: controls.mic.label,
                    tint: controls.mic.isSelected ? .red : nil,
                    disabled: !voice.canPreview || !model.canToggleVoiceMute,
                    accessibilityValue: controls.mic.value,
                    isSelected: controls.mic.isSelected
                ) {
                    model.toggleMute()
                }

                CallWorkspaceButton(
                    symbol: controls.headphones.isSelected ? "speaker.slash.fill" : "headphones",
                    label: controls.headphones.label,
                    tint: controls.headphones.isSelected ? .red : nil,
                    disabled: !voice.canPreview,
                    accessibilityValue: controls.headphones.value,
                    isSelected: controls.headphones.isSelected
                ) {
                    voice.setControls(muted: voice.muted, deafened: !voice.deafened)
                }

                CallWorkspaceButton(
                    symbol: voice.isSendingCamera ? "video.fill" : "video",
                    label: LocalizedString.string(voice.isSendingCamera ? "voice.camera.broadcast.stop" : "voice.camera.broadcast.start"),
                    tint: voice.isSendingCamera ? .green : nil,
                    disabled: camera.broadcastDisabled(for: voice)
                ) {
                    if voice.isSendingCamera {
                        voice.stopCamera()
                    } else {
                        if camera.isRunning { voice.togglePreview(camera, for: .camera) }
                        guard let access = voice.videoAccess else { return }
                        run {
                            guard voice.videoAccess == access else { return }
                            await voice.setCameraEnabled(true, camera: camera)
                        }
                    }
                }

                ScreenShareButton(screen: screen, voice: voice, run: run, pillStyle: true)
                    .frame(width: 44)

                CallWorkspaceButton(
                    symbol: "phone.down.fill",
                    label: LocalizedString.string("voice.panel.disconnect"),
                    tint: .red,
                    isSelected: false
                ) {
                    model.disconnectVoice()
                    dismiss()
                }
            }
            .padding(16)
        }
        .frame(minWidth: 540, idealWidth: 750, minHeight: 380, idealHeight: 520)
    }

    private func screenShareTile(_ share: VideoTileFrame) -> some View {
        VideoTile(
            name: name(share.user),
            buffer: share.buffer,
            fitsContent: true,
            screenControls: ScreenStreamControls(
                isPinned: voice.pinnedScreen == share.user && voice.screenLayoutMode == .focus,
                isMuted: voice.isScreenMuted(share.user),
                volume: voice.screenVolume(for: share.user),
                onTogglePin: { voice.pinScreen(share.user) },
                onToggleMute: { voice.setScreenMuted(!voice.isScreenMuted(share.user), for: share.user) },
                onVolumeChange: { voice.setScreenVolume($0, for: share.user) },
                onClose: { voice.stopWatchingScreen(share.user) }
            )
        )
    }

    private func roster(in area: CGSize) -> some View {
        let layout = grid(in: area)
        let focusedShare: VideoTileFrame? = (voice.screenLayoutMode == .focus && voice.screenTiles.count > 1)
            ? voice.focusedScreenTile
            : nil
        let gridShares = focusedShare.map { focused in
            voice.screenTiles.filter { $0.user != focused.user }
        } ?? voice.screenTiles
        return ScrollView {
            VStack(spacing: 12) {
                if let focusedShare {
                    screenShareTile(focusedShare)
                        .frame(maxWidth: .infinity)
                        .frame(height: max(area.height * 0.58, 220))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .transition(.opacity)
                }
                LazyVGrid(columns: layout.columns, spacing: 12) {
                    ForEach(gridShares) { share in
                        screenShareTile(share)
                            .frame(height: layout.height)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .transition(.opacity)
                    }
                if screen.isRunning {
                    ScreenPreview(frames: screen.frames)
                        .frame(height: layout.height)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityLabel(LocalizedString.string("voice.panel.screen"))
                        .overlay(alignment: .bottomLeading) {
                            PreviewStatusBadge(
                                text: LocalizedString.string(voice.hasScreenFrames ? "voice.screen.sharing"
                                    : voice.isSharingScreen ? "voice.preview.starting" : "voice.preview.local"),
                                isLive: voice.hasScreenFrames
                            )
                        }
                        .transition(.opacity)
                }
                if camera.isRunning, let session = camera.session {
                    CameraPreview(session: session)
                        .frame(height: layout.height)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityLabel(LocalizedString.string("voice.panel.camera"))
                        .overlay(alignment: .bottomLeading) {
                            PreviewStatusBadge(
                                text: LocalizedString.string(voice.hasCameraFrames ? "voice.camera.sharing"
                                    : voice.isSendingCamera ? "voice.preview.starting" : "voice.preview.local"),
                                isLive: voice.hasCameraFrames
                            )
                        }
                        .transition(.opacity)
                }
                ForEach(voice.participants) { participant in
                    VStack(spacing: 6) {
                        if let frame = voice.videoTiles.first(where: { $0.user == participant.user }) {
                            VideoTile(name: name(participant.user), buffer: frame.buffer)
                                .frame(height: layout.height)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .transition(.opacity)
                        } else {
                            participantTile(participant, height: layout.height)
                                .transition(.opacity)
                        }
                        screenWatchButton(for: participant)
                    }
                    .transition(.opacity)
                }
                }
            }
            .voiceMotion(value: VoiceLayoutState(
                isShown: voice.isActive,
                participants: voice.participants.map(\.user),
                hasVideoTiles: !voice.videoTiles.isEmpty,
                hasScreenTile: !voice.screenTiles.isEmpty,
                watching: voice.watchingScreen,
                hasMessages: false,
                screenCount: voice.screenTiles.count))
            .voiceMotion(value: Set(voice.videoTiles.map(\.user)))
            .voiceMotion(value: camera.isRunning)
            .voiceMotion(value: screen.isRunning)
            .padding(16)
        }
    }

    private var captureError: String? {
        let screenNote = screen.state.panelNote(sharing: voice.isSharingScreen)
        if let screenNote, screenNote.isError { return screenNote.text }
        if let cameraNote = camera.state.panelNote, cameraNote.isError { return cameraNote.text }
        return nil
    }

    private func participantTile(_ participant: VoiceParticipant, height: CGFloat) -> some View {
        VStack(spacing: 10) {
            if let resolved = user(participant.user) {
                AvatarView(user: resolved, size: 52, showsStatus: false, animatesDecoration: false)
                    .overlay {
                        if participant.speaking {
                            Circle().strokeBorder(.green, lineWidth: 2.5).padding(-3)
                        }
                    }
            } else {
                Image(systemName: participant.selfMuted || participant.muted ? "mic.slash.circle.fill" : "person.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(participant.speaking ? Color.green : Color.secondary)
            }
            HStack(spacing: 4) {
                Text(name(participant.user))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if participant.selfMuted || participant.muted {
                    Image(systemName: "mic.slash.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(VoiceParticipantAnnouncement.text(name: name(participant.user), participant: participant))
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .voiceMotion(value: participant.speaking, duration: 0.12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.primary.opacity(participant.speaking ? 0.11 : 0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(participant.speaking ? Color.green.opacity(0.6) : Color.primary.opacity(0.08),
                              lineWidth: participant.speaking ? 1.5 : 0.5)
        )
    }

    private func canOfferWatch(_ participant: VoiceParticipant) -> Bool {
        voice.canWatchMoreScreens && !voice.watchedScreens.contains(participant.user)
            && participant.streaming && participant.user != model.currentUser?.id
    }

    @ViewBuilder private func screenWatchButton(for participant: VoiceParticipant) -> some View {
        if canOfferWatch(participant) {
            Button(LocalizedString.string("voice.screen.watch.start"), systemImage: "play.rectangle") {
                run { await voice.watchScreen(participant.user) }
            }
            .controlSize(.small)
            .disabled(!voice.canRequestScreenShare)
        }
    }
}

private struct CallWorkspaceButton: View {
    let symbol: String
    let label: String
    var tint: Color?
    var disabled = false
    /// Spoken state beside the action label (e.g. "muted, server muted");
    /// empty when the tint/label already carry the whole state.
    var accessibilityValue = ""
    /// Overrides the tint-derived selected trait when the caller knows the
    /// state better than the colour does.
    var isSelected: Bool?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint != nil ? Color.white : Color.primary)
                .frame(width: 44, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous)
                        .fill(backgroundColor)
                )
                .opacity(disabled ? 0.38 : 1)
        }
        .buttonStyle(.plainHand)
        .onHover { hovering = $0 }
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits((isSelected ?? (tint != nil)) ? .isSelected : [])
    }

    private var backgroundColor: Color {
        if let tint {
            return hovering && !disabled ? tint.opacity(0.86) : tint
        }
        return Color.primary.opacity(hovering && !disabled ? 0.18 : 0.10)
    }
}

/// One participant, with the local volume and mute controls for their audio.
private struct VoiceParticipantRow: View {
    let participant: VoiceParticipant
    let name: String
    let user: User?
    let watchTitle: String?
    let onWatch: () -> Void
    let model: AppModel
    @State private var settings = VoiceUserAudioSettings.load()
    @State private var showsAudio = false
    @State private var hovering = false

    /// Nobody hears themselves in a call, so the own row sets the microphone instead.
    private var isMe: Bool { participant.user == model.currentUser?.id }
    private var mutedForYou: Bool { !isMe && settings.isMuted(participant.user) }

    var body: some View {
        HStack(spacing: 8) {
            avatar
                .accessibilityHidden(true)

            Text(name)
                .font(.system(size: 13, weight: participant.speaking ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .accessibilityHidden(true)

            Spacer(minLength: 4)

            if participant.speakingSoundboard {
                flag("music.note", LocalizedString.string("a11y.voice.soundboard"), color: .accentColor)
            }
            if let watchTitle {
                Button(action: onWatch) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(Color.green))
                }
                .buttonStyle(.plainHand)
                .help(watchTitle)
                .accessibilityLabel(watchTitle)
            } else if participant.streaming {
                flag("rectangle.dashed.badge.record", LocalizedString.string("a11y.voice.screen"), color: .green)
            }
            if let viewers = participant.streamViewers {
                Text(LocalizedString.string("voice.streamViewers", Int(viewers)))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            if participant.streamPaused {
                flag("pause.circle", LocalizedString.string("voice.streamPaused"), color: .orange)
            }
            if participant.cameraOn { flag("video.fill", LocalizedString.string("a11y.voice.camera"), color: .green) }
            if participant.suppressed { flag("speaker.zzz.fill", LocalizedString.string("a11y.voice.suppressed"), color: .secondary) }
            if participant.muted { flag("mic.slash.fill", LocalizedString.string("a11y.voice.serverMuted"), color: .red) }
            if participant.deafened { flag("speaker.slash.fill", LocalizedString.string("a11y.voice.serverDeafened"), color: .red) }
            if participant.selfMuted { flag("mic.slash.fill", LocalizedString.string("a11y.voice.muted"), color: .red) }
            if participant.selfDeafened { flag("speaker.slash.fill", LocalizedString.string("a11y.voice.deafened"), color: .red) }
            if mutedForYou { flag("speaker.slash.circle.fill", LocalizedString.string("a11y.voice.mutedForYou"), color: .orange) }

            Button { showsAudio.toggle() } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(showsAudio || hovering ? Color.primary : Color.secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(.primary.opacity(showsAudio ? 0.14 : (hovering ? 0.10 : 0)))
                    )
            }
            .buttonStyle(.plainHand)
            .help(isMe ? LocalizedString.string("settings.voice.inputVolume") : LocalizedString.string("voice.panel.volumeHint", name))
            .accessibilityLabel(isMe ? LocalizedString.string("settings.voice.inputVolume") : LocalizedString.string("voice.panel.audioSettings", name))
            .popover(isPresented: $showsAudio, arrowEdge: .bottom) {
                if isMe { VoiceInputVolumeControl() } else { audioControls }
            }
        }
        .padding(.vertical, 2)
        .background(
            // Reaches past the row, so the row itself stays in line with the rest of the card.
            RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous)
                .fill(.primary.opacity(hovering ? 0.06 : 0))
                .padding(.horizontal, -4)
        )
        .onHover { hovering = $0 }
        .onReceive(NotificationCenter.default.publisher(for: .voiceUserAudioChanged)) { _ in settings = .load() }
        .contextMenu {
            if isMe {
                Button(LocalizedString.string("settings.voice.inputVolume"), systemImage: "slider.horizontal.3") { showsAudio = true }
                Divider()
            } else if user != nil {
                Toggle(LocalizedString.string("menu.voice.muteForMe"), isOn: Binding(
                    get: { settings.isMuted(participant.user) },
                    set: { muted in settings = .change { $0.setMuted(muted, for: participant.user) } }))
                Button(LocalizedString.string("menu.voice.volume"), systemImage: "slider.horizontal.3") { showsAudio = true }
                Divider()
            }
            if let user { UserMenuItems(model: model, user: user) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(announcement)
    }

    @ViewBuilder
    private var avatar: some View {
        if let user {
            AvatarView(user: user, size: 22, showsStatus: false, animatesDecoration: false)
                .overlay {
                    if participant.speaking { speakingRing }
                }
                .voiceMotion(value: participant.speaking, duration: 0.12)
        } else {
            Image(systemName: "person.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .overlay {
                    if participant.speaking { speakingRing }
                }
                .voiceMotion(value: participant.speaking, duration: 0.12)
        }
    }

    private var announcement: String {
        VoiceParticipantAnnouncement.text(name: name, participant: participant,
                                          mutedForYou: mutedForYou)
    }

    /// Writes through the persisted settings, which a connected call picks up on its next tick.
    private var audioControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Toggle(LocalizedString.string("menu.voice.muteForMe"), isOn: Binding(
                get: { settings.isMuted(participant.user) },
                set: { muted in settings = .change { $0.setMuted(muted, for: participant.user) } }))
            .accessibilityLabel(LocalizedString.string("voice.panel.muteForMe", name))
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: Binding(
                    get: { settings.volume(for: participant.user) },
                    set: { volume in settings = .change { $0.setVolume(volume, for: participant.user) } }), in: 0...VoiceUserAudioSettings.maximumVolume)
                .accessibilityLabel(LocalizedString.string("voice.panel.volumeFor", name))
                Text(settings.volume(for: participant.user), format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 40, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .disabled(settings.isMuted(participant.user))
        }
        .padding(12).frame(width: 220)
    }

    /// The speaking ring is drawn outside the avatar's bounds, so a row keeps its height as people
    /// start and stop talking.
    private var speakingRing: some View {
        Circle().strokeBorder(.green, lineWidth: 2).padding(-2)
            .transition(.opacity)
            .accessibilityElement().accessibilityLabel(LocalizedString.string("voice.panel.speaking"))
    }

    private func flag(_ symbol: String, _ label: String, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 10.5))
            .foregroundStyle(color)
            .help(label)
            .accessibilityHidden(true)
    }
}

/// The volume of the own microphone, the same setting as in Voice & Video. A running call follows it.
struct VoiceInputVolumeControl: View {
    var defaults = UserDefaults.standard
    @State private var volume = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedString.string("settings.voice.inputVolume")).font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) {
                Image(systemName: "mic.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: Binding(get: { volume }, set: { volume = $0; Self.set($0, in: defaults) }),
                       in: 0...VoiceDeviceSettings.maximumLevel)
                    .accessibilityLabel(LocalizedString.string("settings.voice.inputVolume"))
                Text(volume, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 40, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
        .padding(12).frame(width: 220)
        .onAppear { load() }
        // Follows the slider in Voice & Video while both are open.
        .onReceive(NotificationCenter.default.publisher(for: .voiceDeviceSettingsChanged)) { _ in load() }
    }

    private func load() { volume = VoiceDeviceSettings.load(from: defaults).inputVolume }

    /// Changes only the volume, whatever else was set since the call began.
    static func set(_ volume: Double, in defaults: UserDefaults) {
        var settings = VoiceDeviceSettings.load(from: defaults)
        settings.inputVolume = volume
        settings.save(to: defaults)
    }
}
