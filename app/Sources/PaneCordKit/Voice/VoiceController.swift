import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Observation

@MainActor protocol VoiceAudioDevice: AnyObject {
    func start() throws
    func stop()
    func clearPlayback()
    func enqueuePlayback(_ samples: [Int16])
    /// Applies device and volume settings. Returns a message when a device could not be switched.
    func apply(_ settings: VoiceDeviceSettings) -> String?
    /// Opens or closes capture. A closed gate drops buffers before conversion.
    func setCaptureGate(_ gate: PushToTalkGate)
    /// The last device switch failure, cleared by a successful apply.
    var deviceError: String? { get }
}
extension VoiceAudioEngine: VoiceAudioDevice {}

/// The camera the video send path drives. `CameraCapture` is the real one.
@MainActor protocol VideoFrameSource: AnyObject {
    var isRunning: Bool { get }
    /// The capture size the source delivers. The video path sets it to the encoder's size.
    var preset: AVCaptureSession.Preset { get set }
    /// Receives every captured frame with its presentation timestamp, on the capture queue.
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? { get set }
    func start() async
    func stop()
}
extension CameraCapture: VideoFrameSource {}

/// The encoder the video send path drives. `VideoEncoder` is the real one.
protocol VideoFrameEncoding: AnyObject, Sendable {
    var isRunning: Bool { get }
    func start(_ configuration: VideoEncoderConfiguration) -> VideoEncoderConfigurationRejection?
    func stop()
    func encode(_ buffer: CVPixelBuffer, at timestamp: CMTime)
}
extension VideoEncoder: VideoFrameEncoding {}

/// The decoder the receive path drives. `VideoDecoder` is the real one.
protocol VideoFrameDecoding: AnyObject, Sendable {
    var isRunning: Bool { get }
    /// Decodes one encoded frame. Returns nil when the frame cannot be decoded.
    func decode(_ data: Data, at timestamp: CMTime) -> CVPixelBuffer?
    func stop()
}
extension VideoDecoder: VideoFrameDecoding {}

/// Account-scoped call owner. Capture, playback and delayed results die with the call ticket.
@MainActor @Observable final class VoiceController {
    private(set) var channel: UInt64?
    private(set) var channelName = ""
    private(set) var phase = "idle"
    private(set) var error: String?
    private(set) var muted = false
    private(set) var deafened = false
    private(set) var participants: [VoiceParticipant] = []
    /// The participants whose video is arriving, oldest tile first.
    private(set) var videoTiles: [VideoTileFrame] = []
    /// Frames the receive path could not decode since the call started.
    private(set) var videoDecodeFailures = 0
    var isActive: Bool { channel != nil }
    var isAvailable: Bool { service != nil }
    /// Whether the roster timer is running. Exposed so a test can observe the timer lifecycle.
    var isPollingParticipants: Bool { participantsTimer != nil }

    @ObservationIgnored private let service: (any VoiceClientService)?
    @ObservationIgnored private let permission: @Sendable () async -> Bool
    @ObservationIgnored private let makeAudio: @MainActor (@escaping @Sendable ([Int16]) -> Void) -> any VoiceAudioDevice
    @ObservationIgnored private let makeEncoder: @Sendable (@escaping @Sendable (VideoEncodedFrame) -> Void) -> any VideoFrameEncoding
    @ObservationIgnored private let makeDecoder: @Sendable () -> any VideoFrameDecoding
    @ObservationIgnored private let makeDeviceObserver: @MainActor (@escaping @Sendable () -> Void) -> any VoiceDeviceObserving
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyMonitor = PushToTalkKeyMonitor()
    @ObservationIgnored private let mixer = VoiceMixer()
    @ObservationIgnored private var userAudio = VoiceUserAudioSettings()
    @ObservationIgnored private var audio: (any VoiceAudioDevice)?
    @ObservationIgnored private var videoCamera: (any VideoFrameSource)?
    @ObservationIgnored private var videoEncoder: (any VideoFrameEncoding)?
    @ObservationIgnored private var videoContinuation: AsyncStream<VideoEncodedFrame>.Continuation?
    @ObservationIgnored private var videoTask: Task<Void, Never>?
    @ObservationIgnored private var videoTicket: UUID?
    @ObservationIgnored private var videoGeneration: UInt64?
    /// One decoder per remote participant, because parameter sets belong to one stream.
    @ObservationIgnored private var videoDecoders: [Snowflake: any VideoFrameDecoding] = [:]
    @ObservationIgnored private var videoTileRule = VideoTileRule()
    /// The generation of the live voice leg, so the video path can address it.
    @ObservationIgnored private var voiceGeneration: UInt64?
    @ObservationIgnored private var deviceHotPlug: (any VoiceDeviceObserving)?
    @ObservationIgnored private var inputMode: VoiceInputMode = .voiceActivity
    @ObservationIgnored private var monitoredKey: String?
    @ObservationIgnored private var pushToTalkHeld = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var captureContinuation: AsyncStream<[Int16]>.Continuation?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var leaveTask: Task<Void, Never>?
    @ObservationIgnored private var participantsTask: Task<Void, Never>?
    @ObservationIgnored private var participantsTimer: Task<Void, Never>?
    @ObservationIgnored private var guild: UInt64?
    @ObservationIgnored private var ticket = UUID()
    @ObservationIgnored nonisolated(unsafe) private var deviceObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var userAudioObserver: NSObjectProtocol?

    init(service: (any VoiceClientService)?,
         permission: @escaping @Sendable () async -> Bool = {
             await AVCaptureDevice.requestAccess(for: .audio)
         },
         makeAudio: @escaping @MainActor (@escaping @Sendable ([Int16]) -> Void) -> any VoiceAudioDevice = {
             VoiceAudioEngine(onCapture: $0)
         },
         makeEncoder: @escaping @Sendable (@escaping @Sendable (VideoEncodedFrame) -> Void) -> any VideoFrameEncoding = {
             VideoEncoder(onFrame: $0)
         },
         makeDecoder: @escaping @Sendable () -> any VideoFrameDecoding = {
             VideoDecoder()
         },
         makeDeviceObserver: @escaping @MainActor (@escaping @Sendable () -> Void) -> any VoiceDeviceObserving = {
             CoreAudioDeviceObserver(onChange: $0)
         },
         defaults: UserDefaults = .standard) {
        self.service = service; self.permission = permission; self.makeAudio = makeAudio
        self.makeEncoder = makeEncoder
        self.makeDecoder = makeDecoder
        self.makeDeviceObserver = makeDeviceObserver; self.defaults = defaults
        userAudio = VoiceUserAudioSettings.load(from: defaults)
        // A saved selection re-applies to the running engine; a disconnected call picks it up on start.
        deviceObserver = NotificationCenter.default.addObserver(forName: .voiceDeviceSettingsChanged,
                                                                object: nil,
                                                                queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.reapplyDeviceSettings()
                self?.applyInputMode()
            }
        }
        // A changed per-user level applies to the next mixed tick of a running call.
        userAudioObserver = NotificationCenter.default.addObserver(forName: .voiceUserAudioChanged,
                                                                   object: nil,
                                                                   queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.userAudio = VoiceUserAudioSettings.load(from: self.defaults)
            }
        }
    }

    deinit {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        if let userAudioObserver { NotificationCenter.default.removeObserver(userAudioObserver) }
    }

    func join(guild: UInt64, channel: UInt64, name: String) {
        guard let service, self.channel != channel else { return }
        stop(sendLeave: false)
        let id = UUID(); ticket = id
        self.channel = channel; channelName = name; phase = "permission"; error = nil
        self.guild = guild
        let pendingLeave = leaveTask
        task = Task { [weak self] in
            guard let self else { return }
            await pendingLeave?.value
            guard ticket == id, !Task.isCancelled else { return }
            guard await permission(), ticket == id, !Task.isCancelled else {
                if ticket == id { self.fail("Microphone access is required. Allow it in System Settings.") }
                return
            }
            do {
                try await service.joinVoice(guild: guild, channel: channel)
                guard ticket == id, !Task.isCancelled else { return }
                phase = "connecting"
                refreshParticipants()
                startParticipantsTimer()
                var audioGeneration: UInt64?
                while !Task.isCancelled, ticket == id {
                    let state = await service.voiceState()
                    guard ticket == id, !Task.isCancelled else { return }
                    phase = state.phase; muted = state.muted; deafened = state.deafened
                    if let message = state.error { fail(message); return }
                    if state.channel == nil { stop(sendLeave: false); return }
                    if state.phase == "connected" || state.phase == "ready" {
                        if audioGeneration != state.generation {
                            // A new voice leg cannot carry the old leg's video.
                            stopVideo()
                            stopVideoReception()
                            audio?.stop(); playbackTask?.cancel()
                            captureContinuation?.finish(); captureTask?.cancel()
                            let generation = state.generation
                            voiceGeneration = generation
                            // Audio engine invokes capture on a bounded serial worker, never its render callback.
                            let (frames, continuation) = AsyncStream<[Int16]>.makeStream(bufferingPolicy: .bufferingNewest(4))
                            captureContinuation = continuation
                            captureTask = Task {
                                for await samples in frames {
                                    guard !Task.isCancelled else { return }
                                    try? await service.submitVoicePCM(generation: generation, samples: samples)
                                }
                            }
                            let device = makeAudio { samples in continuation.yield(samples) }
                            try device.start(); audio = device; audioGeneration = generation
                            if let message = device.deviceError { self.error = message }
                            applyInputMode()
                            startDeviceHotPlug()
                            playbackTask = Task { [weak self] in
                                while !Task.isCancelled {
                                    let frames = await service.receiveVoicePCM(generation: generation)
                                    guard let self, self.ticket == id, !Task.isCancelled else { return }
                                    // An empty list means the call can no longer deliver audio.
                                    guard !frames.isEmpty else { return }
                                    guard !self.deafened else { continue }
                                    let mixed = self.mixer.mix(frames, generation: generation,
                                                               settings: self.userAudio)
                                    guard !mixed.isEmpty else { continue }
                                    self.audio?.enqueuePlayback(mixed)
                                }
                            }
                        }
                    } else {
                        stopInputMonitoring()
                        stopVideo()
                        stopVideoReception()
                        voiceGeneration = nil
                        audio?.stop(); audio = nil; audioGeneration = nil
                        captureContinuation?.finish(); captureContinuation = nil
                        captureTask?.cancel(); captureTask = nil
                        playbackTask?.cancel(); playbackTask = nil
                    }
                    try await Task.sleep(for: .milliseconds(200))
                }
            } catch is CancellationError { } catch {
                guard ticket == id else { return }
                fail("Voice connection failed. Disconnect and try again.")
            }
        }
    }

    func setControls(muted: Bool, deafened: Bool) {
        guard let service, isActive else { return }
        let id = ticket
        Task { [weak self] in
            do {
                try await service.setVoiceControls(muted: muted, deafened: deafened)
                guard let self, ticket == id else { return }
                self.muted = muted; self.deafened = deafened
                if deafened { self.audio?.clearPlayback() }
            } catch {
                guard let self, ticket == id else { return }
                self.error = "Could not update voice controls. Try again."
            }
        }
    }

    func stop(sendLeave: Bool = true) {
        ticket = UUID(); task?.cancel(); task = nil
        participantsTimer?.cancel(); participantsTimer = nil
        playbackTask?.cancel(); playbackTask = nil
        captureContinuation?.finish(); captureContinuation = nil
        captureTask?.cancel(); captureTask = nil
        stopInputMonitoring()
        stopVideo()
        stopVideoReception()
        voiceGeneration = nil
        audio?.stop(); audio = nil; channel = nil; guild = nil; phase = "idle"
        refreshParticipants()
        if sendLeave, let service {
            let previous = leaveTask
            leaveTask = Task { await previous?.value; await service.leaveVoice() }
        }
    }
    /// Reloads the channel's participants. A failed refresh keeps the previous list and stays silent.
    func refreshParticipants() {
        participantsTask?.cancel(); participantsTask = nil
        guard let service, let guild, let channel else { participants = []; return }
        let id = ticket
        participantsTask = Task { [weak self] in
            guard let list = try? await service.voiceParticipants(guild: guild, channel: channel) else { return }
            guard let self, self.ticket == id, self.channel == channel else { return }
            self.participants = list
        }
    }
    /// Polls the roster so the speaking indicator follows the gateway, and drains the video the
    /// core has received on the same tick. The timer is cancelled by `stop()`, and a failed
    /// refresh leaves it running on the previous list.
    private func startParticipantsTimer() {
        participantsTimer?.cancel()
        let id = ticket
        participantsTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.ticket == id, self.isActive else { return }
                self.refreshParticipants()
                await self.drainVideoFrames()
            }
        }
    }
    /// Re-applies a changed selection to the running engine. A device that is gone falls back to
    /// the system default and the failure is reported.
    private func reapplyDeviceSettings() {
        guard let audio else { return }
        if let message = audio.apply(VoiceDeviceSettings.load(from: defaults)) { error = message }
    }
    /// Applies the saved input mode to the running engine and starts or stops key monitoring.
    /// A level change alone leaves the monitors in place.
    private func applyInputMode() {
        guard let audio else { return }
        let settings = VoiceDeviceSettings.load(from: defaults)
        inputMode = settings.inputMode
        guard settings.inputMode == .pushToTalk else {
            keyMonitor.stop()
            monitoredKey = nil
            pushToTalkHeld = false
            audio.setCaptureGate(PushToTalkGate(mode: .voiceActivity))
            return
        }
        guard monitoredKey != settings.pushToTalkKey else { return }
        monitoredKey = settings.pushToTalkKey
        pushToTalkHeld = false
        let note = keyMonitor.start(key: settings.pushToTalkKey) { [weak self] held in
            self?.setPushToTalkHeld(held)
        }
        if let note { error = note }
        audio.setCaptureGate(PushToTalkGate(mode: .pushToTalk, held: pushToTalkHeld))
    }
    /// Forwards a key state change to the engine. Ignored once the mode or the call has changed.
    private func setPushToTalkHeld(_ held: Bool) {
        guard inputMode == .pushToTalk, let audio else { return }
        pushToTalkHeld = held
        audio.setCaptureGate(PushToTalkGate(mode: .pushToTalk, held: held))
    }
    /// Ends key monitoring and closes the gate so a held key cannot leak into the next call.
    private func stopInputMonitoring() {
        keyMonitor.stop()
        monitoredKey = nil
        pushToTalkHeld = false
        audio?.setCaptureGate(.closed)
        deviceHotPlug?.stop(); deviceHotPlug = nil
    }
    /// Watches the device list so a reconnected endpoint is picked up mid-call.
    private func startDeviceHotPlug() {
        guard deviceHotPlug == nil else { return }
        let observer = makeDeviceObserver { [weak self] in
            Task { @MainActor in self?.reapplyDeviceSettings() }
        }
        observer.start()
        deviceHotPlug = observer
    }
    /// Turns the camera on or off for the live call. Turning it on starts capture, encodes the
    /// frames and tells Discord the camera is on; turning it off reverses all three. A call that
    /// is not live, or a ticket that changed, refuses to start.
    func setCameraEnabled(_ enabled: Bool, camera: (any VideoFrameSource)? = nil) async {
        guard enabled else { stopVideo(); return }
        guard let service, let guild, isActive, let generation = voiceGeneration,
              videoTicket == nil, let camera else { return }
        let id = ticket
        let configuration = Self.videoConfiguration
        let gate = VideoFrameGate(frameRate: configuration.frameRate)
        let (frames, continuation) = AsyncStream<VideoEncodedFrame>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let encoder = makeEncoder { continuation.yield($0) }
        videoCamera = camera
        videoEncoder = encoder
        videoContinuation = continuation
        videoTicket = id
        videoGeneration = generation
        guard encoder.start(configuration) == nil, encoder.isRunning else {
            stopVideo(clearFlag: false)
            reportVideoFailure("The camera could not start: the encoder did not open.")
            return
        }
        camera.preset = Self.videoPreset
        // Runs on the capture queue: pacing and the encode hop must not block it.
        camera.onFrame = { buffer, timestamp in
            guard gate.admits(timestamp) else { return }
            encoder.encode(buffer, at: timestamp)
        }
        await camera.start()
        guard camera.isRunning, ticket == id else {
            stopVideo(clearFlag: false)
            reportVideoFailure("The camera could not start, so nothing is being sent.")
            return
        }
        do {
            try await service.setSelfVideo(guild: guild, selfVideo: true)
        } catch {
            guard ticket == id else { return }
            stopVideo(clearFlag: false)
            reportVideoFailure("The camera could not be turned on for the call.")
            return
        }
        guard ticket == id else { stopVideo(); return }
        videoTask = Task { [weak self] in
            for await frame in frames {
                guard !Task.isCancelled else { return }
                await self?.sendVideoFrame(frame, generation: generation, ticket: id)
            }
        }
    }

    /// Hands one encoded frame to the core. A failure stops the path and is reported once, so a
    /// broken transport cannot flood the panel.
    private func sendVideoFrame(_ frame: VideoEncodedFrame, generation: UInt64, ticket id: UUID) async {
        guard let service, ticket == id, videoTicket == id, videoGeneration == generation else { return }
        do {
            _ = try await service.submitVideoFrame(generation: generation, frame: frame.data)
        } catch {
            guard ticket == id, videoTicket == id else { return }
            stopVideo()
            reportVideoFailure("The camera stopped: the video frame could not be sent.")
        }
    }

    /// Stops the video path: the send loop, capture, the encoder and the flag Discord shows.
    /// Safe to call when nothing is running. `clearFlag` is false when the flag was never set.
    private func stopVideo(clearFlag: Bool = true) {
        let started = videoGeneration != nil
        videoTask?.cancel(); videoTask = nil
        videoContinuation?.finish(); videoContinuation = nil
        videoCamera?.onFrame = nil
        videoCamera?.stop()
        videoCamera = nil
        videoEncoder?.stop(); videoEncoder = nil
        videoTicket = nil
        videoGeneration = nil
        guard clearFlag, started, let service, let guild else { return }
        Task { try? await service.setSelfVideo(guild: guild, selfVideo: false) }
    }

    /// Drains the core's video frames, decodes them and publishes the latest buffer per user. Runs
    /// on the roster tick. A frame that cannot be decoded is counted and the path keeps running;
    /// the first failure is reported once.
    func drainVideoFrames() async {
        guard let service, let generation = voiceGeneration, isActive else { return }
        let id = ticket
        let frames = await service.receiveVideoFrames(generation: generation)
        guard ticket == id, voiceGeneration == generation else { return }
        applyVideoFrames(frames)
    }

    /// Decodes the frames and publishes the newest buffer for each user. A frame that cannot be
    /// decoded is counted and dropped, so one bad frame cannot stop the others.
    func applyVideoFrames(_ frames: [VoiceRemoteVideoFrame]) {
        for frame in frames {
            let decoder = videoDecoders[frame.userId] ?? makeDecoder()
            videoDecoders[frame.userId] = decoder
            let timestamp = CMTime(value: CMTimeValue(frame.timestamp), timescale: 90_000)
            guard let buffer = decoder.decode(frame.data, at: timestamp) else {
                videoDecodeFailures += 1
                reportVideoFailure(LocalizedString.string("voice.video.decodeFailed"))
                continue
            }
            publishVideoFrame(user: frame.userId, buffer: buffer)
        }
    }

    /// Publishes the newest buffer for a user, dropping the tile that has gone longest without a
    /// frame when the ceiling is reached.
    private func publishVideoFrame(user: Snowflake, buffer: CVPixelBuffer) {
        for evicted in videoTileRule.admit(user) { dropVideoTile(evicted) }
        var tiles = videoTiles.filter { $0.user != user }
        tiles.append(VideoTileFrame(user: user, buffer: buffer))
        videoTiles = videoTileRule.users.compactMap { id in tiles.first { $0.user == id } }
    }

    /// Stops a user's decoder and removes their tile.
    private func dropVideoTile(_ user: Snowflake) {
        videoDecoders[user]?.stop()
        videoDecoders[user] = nil
        videoTiles.removeAll { $0.user == user }
    }

    /// Stops every decoder and clears the tiles. Safe to call when nothing is running.
    private func stopVideoReception() {
        for decoder in videoDecoders.values { decoder.stop() }
        videoDecoders.removeAll()
        videoTileRule.removeAll()
        videoTiles = []
        videoDecodeFailures = 0
    }

    /// Reports a video failure once. The first reason wins, so a later failure cannot overwrite it.
    private func reportVideoFailure(_ message: String) {
        guard error == nil else { return }
        error = message
    }

    private func fail(_ message: String) {
        stop(); error = message
    }

    /// The size and rate the video path encodes at. The camera preset matches it, so a captured
    /// frame is never scaled before it is encoded.
    private static let videoConfiguration = VideoEncoderConfiguration(width: 1280,
                                                                     height: 720,
                                                                     frameRate: 30,
                                                                     bitrate: 2_500_000,
                                                                     keyframeInterval: 60)
    private static let videoPreset = AVCaptureSession.Preset.hd1280x720
}
