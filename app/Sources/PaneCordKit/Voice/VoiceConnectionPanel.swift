import SwiftUI

/// Spoken form of one voice participant: the name, then every flag the row draws as an icon.
enum VoiceParticipantAnnouncement {
    static func text(name: String, participant: VoiceParticipant, mutedForYou: Bool = false) -> String {
        var parts = [name]
        if participant.speaking { parts.append("speaking") }
        if participant.speakingSoundboard { parts.append("playing a soundboard sound") }
        if participant.cameraOn { parts.append("camera on") }
        if participant.streaming { parts.append("screen sharing") }
        if let viewers = participant.streamViewers { parts.append("\(viewers) watching") }
        if participant.streamPaused { parts.append("stream paused") }
        if participant.suppressed { parts.append("suppressed") }
        if participant.muted { parts.append("server muted") }
        if participant.deafened { parts.append("server deafened") }
        if participant.selfMuted { parts.append("muted") }
        if participant.selfDeafened { parts.append("deafened") }
        if mutedForYou { parts.append("muted for you") }
        return parts.joined(separator: ", ")
    }
}

@MainActor private final class CallPanelLifetime {
    var ticket: UUID?
}

struct VoiceConnectionPanel: View {
    @Environment(AppModel.self) private var model
    @State private var camera = CameraCapture()
    @State private var screen = ScreenCapture()
    @State private var showsActivities = false
    @State private var showsScreen = false
    @State private var showsCall = false
    @State private var lifetime = CallPanelLifetime()
    var body: some View {
        let voice = model.voice
        if voice.isActive || voice.error != nil {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.isActive ? voice.channelName : "Voice disconnected")
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 4) {
                            Text(status(voice.phase)).font(.system(size: 11)).foregroundStyle(.secondary)
                            if voice.isActive, let start = voice.channelStartTime {
                                Text("·").font(.system(size: 11)).foregroundStyle(.secondary)
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    Text(VoiceCallDuration.clock(since: start, now: context.date))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel(LocalizedString.string("voice.callDuration",
                                                                                   VoiceCallDuration.clock(since: start, now: context.date)))
                                }
                            }
                            if voice.isActive, let region = voice.region {
                                Text("·").font(.system(size: 11)).foregroundStyle(.secondary)
                                Text(LocalizedString.string("voice.region", region))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .help(LocalizedString.string("voice.region", region))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    if voice.isActive {
                        Button { showsCall = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                            .buttonStyle(.borderless)
                            .help(LocalizedString.string("voice.call.open"))
                            .accessibilityLabel(LocalizedString.string("voice.call.open"))
                        Button { voice.stop() } label: { Image(systemName: "phone.down.fill") }
                            .buttonStyle(.borderless).help(LocalizedString.string("voice.panel.disconnect"))
                            .accessibilityLabel(LocalizedString.string("voice.panel.disconnect"))
                    }
                }
                if voice.isActive {
                    if !voice.videoTiles.isEmpty {
                        VideoTileRow(tiles: voice.videoTiles, name: name)
                    }
                    if let screen = voice.screenTile {
                        Button {
                            showsScreen = true
                        } label: {
                            VideoTile(name: name(screen.user), buffer: screen.buffer, fitsContent: true)
                                .frame(height: 140)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(LocalizedString.string("voice.screen.enlarge"))
                        .accessibilityLabel(LocalizedString.string("voice.screen.enlarge"))
                    } else if let user = voice.watchingScreen {
                        Text(LocalizedString.string("voice.screen.watching", name(user)))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if voice.participants.isEmpty {
                        Text(LocalizedString.string("voice.panel.empty")).font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        ForEach(voice.participants) { participant in
                            VoiceParticipantRow(
                                participant: participant,
                                name: name(participant.user),
                                watchTitle: watchTitle(for: participant),
                                onWatch: { performMediaAction { await voice.watchScreen(participant.user) } }
                            )
                        }
                    }
                    if let channel = voice.channel, let guild = model.guild(owningChannel: channel) {
                        SoundboardPicker(guild: guild, channel: channel)
                        Button(LocalizedString.string("activities.menuItem"), systemImage: "app.badge") {
                            showsActivities = true
                        }
                        .controlSize(.small)
                    }
                    if let channel = voice.channel {
                        HStack(spacing: 8) {
                            VoiceEffectPicker()
                            if let error = model.voiceEffectError {
                                Text(error).font(.system(size: 11)).foregroundStyle(.red)
                                    .lineLimit(1)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            VoiceEffectOverlay(channel: channel)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        CameraSection(camera: camera, voice: voice, run: performMediaAction)
                        ScreenSection(screen: screen, voice: voice, run: performMediaAction)
                    }
                    if let error = voice.screenError {
                        Text(error).font(.system(size: 11)).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let error = voice.error {
                    Text(error).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .task {
                camera.refreshDevices()
                await screen.refreshSources()
            }
            .sheet(isPresented: $showsActivities) {
                if let channel = voice.channel { ActivitiesView(channel: channel).id(channel) }
            }
            .sheet(isPresented: $showsScreen) {
                if let screen = voice.screenTile {
                    VideoTile(name: name(screen.user), buffer: screen.buffer, fitsContent: true)
                        .frame(minWidth: 480, idealWidth: 880, minHeight: 270, idealHeight: 495)
                        .padding()
                        .toolbar {
                            Button(LocalizedString.string("voice.screen.closeViewer")) { showsScreen = false }
                                .keyboardShortcut(.cancelAction)
                        }
                }
            }
            .sheet(isPresented: $showsCall) {
                CallWorkspace(voice: voice, camera: camera, screen: screen, run: performMediaAction, name: name)
            }
            .onChange(of: voice.watchingScreen) { _, watching in
                if watching == nil { showsScreen = false }
            }
            .onChange(of: voice.channel) { _, _ in
                showsActivities = false
                showsCall = false
            }
            .onAppear { lifetime.ticket = UUID() }
            .onDisappear {
                lifetime.ticket = nil
                voice.stopPreviews()
                voice.stopCamera()
                voice.stopScreenShare()
                voice.stopWatchingScreen()
            }
        }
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
        if voice.watchingScreen == participant.user {
            return LocalizedString.string("voice.screen.watch.stop")
        }
        guard voice.canRequestScreenShare, voice.watchingScreen == nil, participant.streaming,
              let me = model.currentUser?.id, participant.user != me else { return nil }
        return LocalizedString.string("voice.screen.watch.start")
    }
    private func name(_ user: Snowflake) -> String {
        model.member(user)?.displayName ?? model.knownUser(user)?.displayName ?? String(user)
    }
    private func status(_ phase: String) -> String {
        switch phase {
        case "ready", "connected": "Voice connected"
        case "permission": "Waiting for microphone permission"
        case "idle": "Disconnected"
        default: "Connecting…"
        }
    }
}

/// The participants whose video is arriving, above the roster. Nothing is drawn when nobody has
/// video, so the panel keeps its height.
private struct VideoTileRow: View {
    let tiles: [VideoTileFrame]
    let name: (Snowflake) -> String

    var body: some View {
        HStack(spacing: 6) {
            ForEach(tiles) { tile in
                VideoTile(name: name(tile.user), buffer: tile.buffer)
                    .frame(width: 160, height: 108)
            }
            Spacer(minLength: 0)
        }
    }
}

/// A larger call surface shares the account's media and the sidebar's capture sources.
private struct CallWorkspace: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let voice: VoiceController
    let camera: CameraCapture
    let screen: ScreenCapture
    let run: (@escaping @MainActor () async -> Void) -> Void
    let name: (Snowflake) -> String

    private let columns = [GridItem(.adaptive(minimum: 232), spacing: 12)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(voice.channelName, systemImage: "waveform")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Button(LocalizedString.string("voice.screen.closeViewer"), systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    if let share = voice.screenTile {
                        VideoTile(name: name(share.user), buffer: share.buffer, fitsContent: true)
                            .frame(height: 150)
                    }
                    if screen.isRunning {
                        ScreenPreview(frames: screen.frames)
                            .frame(height: 150)
                            .accessibilityLabel(LocalizedString.string("voice.panel.screen"))
                    }
                    if camera.isRunning, let session = camera.session {
                        CameraPreview(session: session)
                            .frame(height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .accessibilityLabel(LocalizedString.string("voice.panel.camera"))
                    }
                    ForEach(voice.participants) { participant in
                        VStack(spacing: 6) {
                            if let frame = voice.videoTiles.first(where: { $0.user == participant.user }) {
                                VideoTile(name: name(participant.user), buffer: frame.buffer)
                                    .frame(height: 150)
                            } else {
                                participantTile(participant)
                            }
                            screenWatchButton(for: participant)
                        }
                    }
                }
                .padding(16)
            }
            Divider()
            if let error = voice.screenError ?? captureError ?? voice.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding([.top, .horizontal], 16)
            }
            HStack(spacing: 16) {
                Button(LocalizedString.string(voice.muted ? "sidebar.panel.unmute" : "sidebar.panel.mute"),
                       systemImage: voice.muted ? "mic.slash" : "mic") {
                    voice.setControls(muted: !voice.muted, deafened: voice.deafened)
                }
                .labelStyle(.iconOnly)
                .disabled(!voice.canPreview)
                Button(LocalizedString.string(voice.deafened ? "sidebar.panel.undeafen" : "sidebar.panel.deafen"),
                       systemImage: voice.deafened ? "speaker.slash" : "headphones") {
                    voice.setControls(muted: voice.muted, deafened: !voice.deafened)
                }
                .labelStyle(.iconOnly)
                .disabled(!voice.canPreview)
                Button(LocalizedString.string(voice.isSendingCamera ? "voice.camera.broadcast.stop" : "voice.camera.broadcast.start"),
                       systemImage: voice.isSendingCamera ? "video.fill" : "video.slash") {
                    if voice.isSendingCamera { voice.stopCamera() }
                    else { run { await voice.setCameraEnabled(true, camera: camera) } }
                }
                .labelStyle(.iconOnly)
                .disabled(!voice.isSendingCamera && (!voice.canSendCamera || camera.isRunning || camera.devices.isEmpty))
                ScreenShareButton(screen: screen, voice: voice, run: run)
                Button(LocalizedString.string("voice.panel.disconnect"), systemImage: "phone.down.fill") {
                    voice.stop()
                    dismiss()
                }
                .labelStyle(.iconOnly)
                .tint(.red)
            }
            .buttonStyle(.bordered)
            .padding(16)
        }
        .frame(minWidth: 540, idealWidth: 750, minHeight: 380, idealHeight: 520)
    }

    private var captureError: String? {
        if case .failed(let message) = screen.state { return message }
        return nil
    }

    private func participantTile(_ participant: VoiceParticipant) -> some View {
        VStack(spacing: 9) {
            Image(systemName: participant.selfMuted || participant.muted ? "mic.slash.circle.fill" : "person.circle.fill")
                .font(.system(size: 36))
                .foregroundStyle(participant.speaking ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            Text(name(participant.user)).font(.callout).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private func screenWatchButton(for participant: VoiceParticipant) -> some View {
        if voice.watchingScreen == participant.user {
            Button(LocalizedString.string("voice.screen.watch.stop"), systemImage: "stop.rectangle") {
                voice.stopWatchingScreen()
            }
            .controlSize(.small)
        } else if participant.streaming && participant.user != model.currentUser?.id {
            Button(LocalizedString.string("voice.screen.watch.start"), systemImage: "play.rectangle") {
                run { await voice.watchScreen(participant.user) }
            }
            .controlSize(.small)
            .disabled(!voice.canRequestScreenShare || voice.watchingScreen != nil)
        }
    }
}

private struct CameraSection: View {
    let camera: CameraCapture
    let voice: VoiceController
    let run: (@escaping @MainActor () async -> Void) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if voice.isSendingCamera {
                        voice.stopCamera()
                    } else {
                        run { await voice.setCameraEnabled(true, camera: camera) }
                    }
                } label: {
                    Image(systemName: voice.isSendingCamera ? "video.fill" : "video")
                }
                .buttonStyle(.borderless)
                .help(broadcastAction)
                .accessibilityLabel(broadcastAction)
                .disabled(!voice.isSendingCamera && (!voice.canSendCamera || camera.isRunning || camera.devices.isEmpty
                          || camera.state == .requestingPermission || camera.state == .starting))

                Button { voice.togglePreview(camera, for: .camera) } label: {
                    Image(systemName: "eye")
                }
                .buttonStyle(.borderless)
                .help(action)
                .accessibilityLabel(action)
                .disabled(voice.isSendingCamera || !voice.canPreview || camera.state == .requestingPermission
                          || camera.state == .starting || (camera.devices.isEmpty && !camera.isRunning))
                Text(LocalizedString.string("voice.panel.camera")).font(.system(size: 11))
                Spacer(minLength: 0)
                if camera.devices.count > 1 { picker.disabled(voice.isSendingCamera) }
            }
            if camera.isRunning, let session = camera.session {
                CameraPreview(session: session)
                    .frame(maxWidth: .infinity)
                    .frame(height: 108)
                    .accessibilityLabel(LocalizedString.string("voice.panel.cameraPreview"))
            }
            Text(status).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var status: String {
        switch camera.state {
        case .idle: LocalizedString.string("voice.preview.off")
        case .requestingPermission: "Waiting for camera permission"
        case .denied: "Camera access is denied. Allow it in System Settings."
        case .restricted: "Camera access is restricted on this Mac."
        case .noCamera: "No camera found."
        case .starting: LocalizedString.string("voice.preview.starting")
        case .running:
            LocalizedString.string(voice.hasCameraFrames ? "voice.camera.sharing"
                : voice.isSendingCamera ? "voice.preview.starting" : "voice.preview.local")
        case .failed(let message): message
        }
    }

    private var picker: some View {
        Menu {
            Picker("Camera", selection: Binding(get: { camera.selectedID ?? "" },
                                                set: { camera.select($0.isEmpty ? nil : $0) })) {
                ForEach(camera.devices) { device in Text(device.name).tag(device.id) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(LocalizedString.string("voice.panel.chooseCamera"))
        .accessibilityLabel(LocalizedString.string("voice.panel.chooseCamera"))
    }

    private var broadcastAction: String {
        LocalizedString.string(voice.isSendingCamera ? "voice.camera.broadcast.stop" : "voice.camera.broadcast.start")
    }

    private var action: String {
        LocalizedString.string(camera.isRunning ? "voice.camera.preview.stop" : "voice.camera.preview.start")
    }
}

private struct ScreenSection: View {
    let screen: ScreenCapture
    let voice: VoiceController
    let run: (@escaping @MainActor () async -> Void) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ScreenShareButton(screen: screen, voice: voice, run: run)
                    .buttonStyle(.borderless)

                Button { voice.togglePreview(screen, for: .screen) } label: {
                    Image(systemName: "eye")
                }
                .buttonStyle(.borderless)
                .help(action)
                .accessibilityLabel(action)
                .disabled(voice.isSharingScreen || !voice.canPreview || !screen.canStart)
                Text(LocalizedString.string("voice.panel.screen")).font(.system(size: 11))
                Spacer(minLength: 0)
                if screen.sources.count > 1 { picker.disabled(voice.isSharingScreen || !screen.canStart) }
            }
            if screen.isRunning {
                ScreenPreview(frames: screen.frames)
                    .frame(maxWidth: .infinity)
                    .frame(height: 108)
                    .accessibilityLabel(LocalizedString.string("voice.panel.screenPreview"))
            }
            Text(status).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var status: String {
        switch screen.state {
        case .idle: LocalizedString.string(voice.isSharingScreen ? "voice.screen.waiting" : "voice.preview.off")
        case .requestingPermission: LocalizedString.string("voice.screen.picker.permission")
        case .denied: LocalizedString.string("voice.screen.picker.denied")
        case .noSource: "No screen or window to preview."
        case .starting: LocalizedString.string("voice.preview.starting")
        case .running:
            LocalizedString.string(voice.hasScreenFrames ? "voice.screen.sharing"
                : voice.isSharingScreen ? "voice.preview.starting" : "voice.preview.local")
        case .failed(let message): message
        }
    }

    private var picker: some View {
        Menu {
            Picker("Screen", selection: Binding(get: { screen.selectedID ?? "" },
                                                set: { screen.select($0.isEmpty ? nil : $0) })) {
                Text(LocalizedString.string("voice.screen.primaryDisplay")).tag("")
                ForEach(screen.sources, id: \.selectionKey) { source in
                    Text(source.name).tag(source.selectionKey)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(LocalizedString.string("voice.panel.chooseScreen"))
        .accessibilityLabel(LocalizedString.string("voice.panel.chooseScreen"))
    }

    private var action: String {
        LocalizedString.string(screen.isRunning ? "voice.screen.preview.stop" : "voice.screen.preview.start")
    }
}

/// One participant, with the local volume and mute controls for their audio.
private struct VoiceParticipantRow: View {
    let participant: VoiceParticipant
    let name: String
    let watchTitle: String?
    let onWatch: () -> Void
    @State private var settings = VoiceUserAudioSettings.load()
    @State private var showsAudio = false

    var body: some View {
        HStack(spacing: 4) {
            Text(name).font(.system(size: 11)).lineLimit(1)
                .overlay { if participant.speaking { speakingRing } }
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            if participant.speakingSoundboard {
                flag("music.note", "Playing a soundboard sound", accent: true)
            }
            if let watchTitle {
                Button(action: onWatch) {
                    Image(systemName: "play.rectangle")
                }
                .buttonStyle(.borderless)
                .help(watchTitle)
                .accessibilityLabel(watchTitle)
            } else if participant.streaming {
                flag("rectangle.dashed.badge.record", "Screen sharing")
            }
            if let viewers = participant.streamViewers {
                Text(LocalizedString.string("voice.streamViewers", Int(viewers)))
                    .font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            if participant.streamPaused {
                flag("pause.circle", LocalizedString.string("voice.streamPaused"))
            }
            if participant.cameraOn { flag("video.fill", "Camera on") }
            if participant.suppressed { flag("speaker.zzz.fill", "Suppressed") }
            if participant.muted { flag("mic.slash.fill", "Server muted") }
            if participant.deafened { flag("speaker.slash.fill", "Server deafened") }
            if participant.selfMuted { flag("mic.slash", "Muted") }
            if participant.selfDeafened { flag("speaker.slash", "Deafened") }
            if settings.isMuted(participant.user) { flag("speaker.slash.circle.fill", "Muted for you") }
            Button { showsAudio.toggle() } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 10))
            }
            .buttonStyle(.borderless)
            .help(LocalizedString.string("voice.panel.volumeHint", name))
            .accessibilityLabel(LocalizedString.string("voice.panel.audioSettings", name))
            .popover(isPresented: $showsAudio, arrowEdge: .bottom) { audioControls }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(announcement)
    }

    private var announcement: String {
        VoiceParticipantAnnouncement.text(name: name, participant: participant,
                                          mutedForYou: settings.isMuted(participant.user))
    }

    /// Writes through the persisted settings, which a connected call picks up on its next tick.
    private var audioControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Toggle("Mute for me", isOn: Binding(
                get: { settings.isMuted(participant.user) },
                set: { muted in
                    settings.setMuted(muted, for: participant.user)
                    settings.save()
                }))
            .accessibilityLabel(LocalizedString.string("voice.panel.muteForMe", name))
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: Binding(
                    get: { settings.volume(for: participant.user) },
                    set: { volume in
                        settings.setVolume(volume, for: participant.user)
                        settings.save()
                    }), in: 0...1)
                .accessibilityLabel(LocalizedString.string("voice.panel.volumeFor", name))
                Text(settings.volume(for: participant.user), format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().frame(width: 40, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .disabled(settings.isMuted(participant.user))
        }
        .padding(12).frame(width: 220)
    }

    /// The speaking ring is drawn outside the name's bounds, so a row keeps its height as people
    /// start and stop talking.
    private var speakingRing: some View {
        Capsule().strokeBorder(.tint, lineWidth: 1).padding(-3)
            .accessibilityElement().accessibilityLabel(LocalizedString.string("voice.panel.speaking"))
    }
    private func flag(_ symbol: String, _ label: String, accent: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 10))
            .foregroundStyle(accent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .help(label).accessibilityHidden(true)
    }
}
