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

/// What a video send path needs from a capture source: whether it is running, the frame callback
/// and the start/stop pair. The camera and the screen both provide it.
@MainActor protocol VideoSendSource: AnyObject {
    var isRunning: Bool { get }
    /// Receives every captured frame with its presentation timestamp, on the capture queue.
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? { get set }
    func start() async
    func stop()
}

/// The camera the video send path drives. `CameraCapture` is the real one.
@MainActor protocol VideoFrameSource: VideoSendSource {
    /// The capture size the source delivers. The video path sets it to the encoder's size.
    var preset: AVCaptureSession.Preset { get set }
}
extension CameraCapture: VideoFrameSource {}

/// The screen the screen send path drives. `ScreenCapture` is the real one.
@MainActor protocol ScreenFrameSource: VideoSendSource {
    /// The size the stream delivers. The screen path sets it to the encoder's size.
    var captureSize: (width: Int, height: Int)? { get set }
}
extension ScreenCapture: ScreenFrameSource {}

/// The encoder the video send path drives. `VideoEncoder` is the real one.
protocol VideoFrameEncoding: AnyObject, Sendable {
    var isRunning: Bool { get }
    func start(_ configuration: VideoEncoderConfiguration) -> VideoEncoderConfigurationRejection?
    func stop()
    func encode(_ buffer: CVPixelBuffer, at timestamp: CMTime)
}
extension VideoEncoder: VideoFrameEncoding {}

/// One video send path: the capture source, the encoder, the send loop and the flag Discord shows.
/// The camera and the screen each own one, so a failure in one cannot stop the other. The pacing,
/// the encoder and the send loop are shared; only the profile differs.
@MainActor
final class VideoSendPath {
    /// What the path sends and what it says when a step fails.
    struct Profile {
        let configuration: VideoEncoderConfiguration
        let encoderFailure: String
        let captureFailure: String
        let flagFailure: String
        let sendFailure: String
    }

    /// Called when the path stops itself because a step failed. Set by the owner after init.
    var onFailure: (@MainActor (String) -> Void)?

    private let profile: Profile
    private let makeEncoder: @Sendable (@escaping @Sendable (VideoEncodedFrame) -> Void) -> any VideoFrameEncoding
    private var source: (any VideoSendSource)?
    private var encoder: (any VideoFrameEncoding)?
    private var continuation: AsyncStream<VideoEncodedFrame>.Continuation?
    private var task: Task<Void, Never>?
    private var ticket: UUID?
    private var generation: UInt64?
    private var flag: (@Sendable (Bool) async throws -> Void)?
    /// Whether the flag was set for this run, so a stop never clears a flag it did not set.
    private var flagSet = false

    init(profile: Profile,
         makeEncoder: @escaping @Sendable (@escaping @Sendable (VideoEncodedFrame) -> Void) -> any VideoFrameEncoding) {
        self.profile = profile
        self.makeEncoder = makeEncoder
    }

    /// Whether a path is running for a call.
    var isRunning: Bool { generation != nil }

    /// Starts the path for a live call: the encoder, the source, the flag and the send loop. A
    /// step that fails stops the path and reports the reason once.
    func start(source: any VideoSendSource,
               generation: UInt64,
               ticket: UUID,
               send: @escaping @Sendable (UInt64, Data) async throws -> UInt32,
               flag: @escaping @Sendable (Bool) async throws -> Void) async {
        let configuration = profile.configuration
        let gate = VideoFrameGate(frameRate: configuration.frameRate)
        let (frames, continuation) = AsyncStream<VideoEncodedFrame>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let encoder = makeEncoder { continuation.yield($0) }
        self.source = source
        self.encoder = encoder
        self.continuation = continuation
        self.ticket = ticket
        self.generation = generation
        self.flag = flag
        guard encoder.start(configuration) == nil, encoder.isRunning else {
            stop(clearFlag: false)
            onFailure?(profile.encoderFailure)
            return
        }
        // Runs on the capture queue: pacing and the encode hop must not block it.
        source.onFrame = { buffer, timestamp in
            guard gate.admits(timestamp) else { return }
            encoder.encode(buffer, at: timestamp)
        }
        await source.start()
        guard source.isRunning, self.ticket == ticket else {
            stop(clearFlag: false)
            onFailure?(profile.captureFailure)
            return
        }
        do {
            try await flag(true)
        } catch {
            guard self.ticket == ticket else { return }
            stop(clearFlag: false)
            onFailure?(profile.flagFailure)
            return
        }
        guard self.ticket == ticket else { stop(); return }
        flagSet = true
        task = Task { [weak self] in
            for await frame in frames {
                guard !Task.isCancelled else { return }
                await self?.send(frame, generation: generation, ticket: ticket, send: send)
            }
        }
    }

    /// Stops the path: the send loop, capture, the encoder and the flag Discord shows. Safe to
    /// call when nothing is running. `clearFlag` is false when the flag was never set.
    func stop(clearFlag: Bool = true) {
        task?.cancel(); task = nil
        continuation?.finish(); continuation = nil
        source?.onFrame = nil
        source?.stop()
        source = nil
        encoder?.stop(); encoder = nil
        ticket = nil
        generation = nil
        let flag = self.flag
        let clear = clearFlag && flagSet
        self.flag = nil
        flagSet = false
        guard clear, let flag else { return }
        Task { try? await flag(false) }
    }

    /// Hands one encoded frame to the core. A failure stops the path and is reported once, so a
    /// broken transport cannot flood the panel.
    private func send(_ frame: VideoEncodedFrame,
                      generation: UInt64,
                      ticket id: UUID,
                      send: @Sendable (UInt64, Data) async throws -> UInt32) async {
        guard self.ticket == id, self.generation == generation else { return }
        do {
            _ = try await send(generation, frame.data)
        } catch {
            guard self.ticket == id else { return }
            stop()
            onFailure?(profile.sendFailure)
        }
    }
}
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
    /// The region the voice server named for this call, e.g. `croatia`. Nil while the
    /// handshake is still in flight and for an endpoint with no usable label.
    private(set) var region: String?
    /// When the call this client is in started. Taken from the channel's own start time when
    /// the channel was already in use, and from the join instant otherwise.
    private(set) var channelStartTime: Date?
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
    @ObservationIgnored private let cameraPath: VideoSendPath
    @ObservationIgnored private let screenPath: VideoSendPath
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
        cameraPath = VideoSendPath(profile: Self.cameraProfile, makeEncoder: makeEncoder)
        screenPath = VideoSendPath(profile: Self.screenProfile, makeEncoder: makeEncoder)
        userAudio = VoiceUserAudioSettings.load(from: defaults)
        // A failed video step is reported once, whichever path it came from.
        cameraPath.onFailure = { [weak self] in self?.reportVideoFailure($0) }
        screenPath.onFailure = { [weak self] in self?.reportVideoFailure($0) }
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

    func join(guild: UInt64, channel: UInt64, name: String, startTime: Date? = nil) {
        guard let service, self.channel != channel else { return }
        stop(sendLeave: false)
        let id = UUID(); ticket = id
        self.channel = channel; channelName = name; phase = "permission"; error = nil
        // A channel that already has people carries its own start time; joining an empty one
        // makes this instant the start, because we are the first person in it.
        channelStartTime = startTime ?? Date()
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
                    region = state.region
                    if let message = state.error { fail(message); return }
                    if state.channel == nil { stop(sendLeave: false); return }
                    if state.phase == "connected" || state.phase == "ready" {
                        if audioGeneration != state.generation {
                            // A new voice leg cannot carry the old leg's video.
                            cameraPath.stop(); screenPath.stop()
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
                        cameraPath.stop(); screenPath.stop()
                        stopVideoReception()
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
        cameraPath.stop(); screenPath.stop()
        stopVideoReception()
        voiceGeneration = nil
        audio?.stop(); audio = nil; channel = nil; guild = nil; phase = "idle"; region = nil
        channelStartTime = nil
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
        guard enabled else { cameraPath.stop(); return }
        guard let service, let guild, isActive, let generation = voiceGeneration,
              !cameraPath.isRunning, let camera else { return }
        let id = ticket
        camera.preset = Self.videoPreset
        await cameraPath.start(source: camera, generation: generation, ticket: id,
                               send: { generation, data in
                                   try await service.submitVideoFrame(generation: generation, frame: data)
                               },
                               flag: { on in
                                   try await service.setSelfVideo(guild: guild, selfVideo: on)
                               })
        guard ticket == id else { cameraPath.stop(); return }
    }

    /// Turns the screen share on or off for the live call. Turning it on starts capture, encodes
    /// the frames and tells Discord the screen is being shared; turning it off reverses all three.
    /// A call that is not live, or a ticket that changed, refuses to start.
    func setScreenEnabled(_ enabled: Bool, screen: (any ScreenFrameSource)? = nil) async {
        guard enabled else { screenPath.stop(); return }
        guard let service, isActive, let generation = voiceGeneration,
              !screenPath.isRunning, let screen else { return }
        let id = ticket
        let configuration = Self.screenConfiguration
        screen.captureSize = (width: configuration.width, height: configuration.height)
        await screenPath.start(source: screen, generation: generation, ticket: id,
                               send: { generation, data in
                                   try await service.submitVideoFrame(generation: generation, frame: data)
                               },
                               flag: { on in
                                   try await service.setSelfStream(selfStream: on)
                               })
        guard ticket == id else { screenPath.stop(); return }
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

    /// The size and rate the camera path encodes at. The camera preset matches it, so a captured
    /// frame is never scaled before it is encoded.
    static let videoConfiguration = VideoEncoderConfiguration(width: 1280,
                                                              height: 720,
                                                              frameRate: 30,
                                                              bitrate: 2_500_000,
                                                              keyframeInterval: 60)
    private static let videoPreset = AVCaptureSession.Preset.hd1280x720

    /// The size and rate the screen path encodes at. A screen is larger and changes less often
    /// than a camera, so it is encoded bigger, slower and at a higher bitrate.
    static let screenConfiguration = VideoEncoderConfiguration(width: 1920,
                                                               height: 1080,
                                                               frameRate: 15,
                                                               bitrate: 4_000_000,
                                                               keyframeInterval: 30)

    private static let cameraProfile = VideoSendPath.Profile(
        configuration: videoConfiguration,
        encoderFailure: "The camera could not start: the encoder did not open.",
        captureFailure: "The camera could not start, so nothing is being sent.",
        flagFailure: "The camera could not be turned on for the call.",
        sendFailure: "The camera stopped: the video frame could not be sent.")

    private static let screenProfile = VideoSendPath.Profile(
        configuration: screenConfiguration,
        encoderFailure: "The screen could not start: the encoder did not open.",
        captureFailure: "The screen could not start, so nothing is being sent.",
        flagFailure: "The screen could not be shared with the call.",
        sendFailure: "The screen stopped: the video frame could not be sent.")
}
