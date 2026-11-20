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

struct VoiceConnectionPanel: View {
    @Environment(AppModel.self) private var model
    @State private var camera = CameraCapture()
    @State private var screen = ScreenCapture()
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
                        Button { voice.stop() } label: { Image(systemName: "phone.down.fill") }
                            .buttonStyle(.borderless).help(LocalizedString.string("voice.panel.disconnect"))
                            .accessibilityLabel(LocalizedString.string("voice.panel.disconnect"))
                    }
                }
                if voice.isActive {
                    if !voice.videoTiles.isEmpty {
                        VideoTileRow(tiles: voice.videoTiles, name: name)
                    }
                    if voice.participants.isEmpty {
                        Text(LocalizedString.string("voice.panel.empty")).font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        ForEach(voice.participants) { participant in
                            VoiceParticipantRow(participant: participant, name: name(participant.user))
                        }
                    }
                    if let channel = voice.channel, let guild = model.guild(owningChannel: channel) {
                        SoundboardPicker(guild: guild, channel: channel)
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
                        CameraSection(camera: camera, voice: voice)
                        ScreenSection(screen: screen, voice: voice)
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
            .onChange(of: voice.isActive) { _, active in
                if !active {
                    Task { await voice.setCameraEnabled(false) }
                    Task { await voice.setScreenEnabled(false) }
                }
            }
            .onDisappear {
                Task { await voice.setCameraEnabled(false) }
                Task { await voice.setScreenEnabled(false) }
            }
        }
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

/// Camera toggle and local preview. The toggle drives the call's video send path: frames are
/// encoded and sent while the camera is on, and Discord is told the camera is on. The preview
/// stays local; remote video is drawn above the roster. The section only exists inside a live
/// call.
private struct CameraSection: View {
    let camera: CameraCapture
    let voice: VoiceController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { toggle() } label: {
                    Image(systemName: camera.isRunning ? "video.fill" : "video")
                }
                .buttonStyle(.borderless)
                .help(camera.isRunning ? "Turn the camera off" : "Turn the camera on")
                .accessibilityLabel(camera.isRunning ? "Turn the camera off" : "Turn the camera on")
                .disabled(camera.devices.isEmpty && !camera.isRunning)
                Text(LocalizedString.string("voice.panel.camera")).font(.system(size: 11))
                Spacer(minLength: 0)
                if camera.devices.count > 1 { picker }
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
        case .idle: "Camera is off"
        case .requestingPermission: "Waiting for camera permission"
        case .denied: "Camera access is denied. Allow it in System Settings."
        case .restricted: "Camera access is restricted on this Mac."
        case .noCamera: "No camera found."
        case .running: LocalizedString.string("voice.camera.sent")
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

    private func toggle() {
        if camera.isRunning {
            Task { await voice.setCameraEnabled(false) }
        } else {
            Task { await voice.setCameraEnabled(true, camera: camera) }
        }
    }
}

/// Screen-share toggle and local preview, shaped like the camera row above it so the two read as
/// one group. The toggle drives the call's screen send path: frames are encoded and sent while the
/// screen is shared, and Discord is told the screen is on. Other people's shares are shown as
/// video tiles. The section only exists inside a live call, so "no call" is structural.
private struct ScreenSection: View {
    let screen: ScreenCapture
    let voice: VoiceController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { toggle() } label: {
                    Image(systemName: screen.isRunning ? "rectangle.fill.on.rectangle.fill" : "rectangle.on.rectangle")
                }
                .buttonStyle(.borderless)
                .help(screen.isRunning ? "Stop sharing the screen" : "Share a screen")
                .accessibilityLabel(screen.isRunning ? "Stop sharing the screen" : "Share a screen")
                .disabled(!screen.canStart)
                Text(LocalizedString.string("voice.panel.screen")).font(.system(size: 11))
                Spacer(minLength: 0)
                if screen.sources.count > 1 { picker }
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
        case .idle: "Screen is not shared"
        case .requestingPermission: "Waiting for screen recording permission"
        case .denied: "Screen recording is not allowed. Allow PaneCord in System Settings, then relaunch."
        case .noSource: "No screen or window to share."
        case .running: LocalizedString.string("voice.screen.sent")
        case .failed(let message): message
        }
    }

    private var picker: some View {
        Menu {
            Picker("Screen", selection: Binding(get: { screen.selectedID ?? "" },
                                                set: { screen.select($0.isEmpty ? nil : $0) })) {
                ForEach(screen.sources) { source in Text(source.name).tag(source.id) }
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

    private func toggle() {
        if screen.isRunning {
            Task { await voice.setScreenEnabled(false) }
        } else {
            Task { await voice.setScreenEnabled(true, screen: screen) }
        }
    }
}

/// One participant, with the local volume and mute controls for their audio.
private struct VoiceParticipantRow: View {
    let participant: VoiceParticipant
    let name: String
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
            if participant.streaming { flag("rectangle.dashed.badge.record", "Screen sharing") }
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
        Capsule().strokeBorder(Color.accentColor, lineWidth: 1).padding(-3)
            .accessibilityElement().accessibilityLabel(LocalizedString.string("voice.panel.speaking"))
    }
    private func flag(_ symbol: String, _ label: String, accent: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 10))
            .foregroundStyle(accent ? Color.accentColor : Color.secondary)
            .help(label).accessibilityHidden(true)
    }
}
