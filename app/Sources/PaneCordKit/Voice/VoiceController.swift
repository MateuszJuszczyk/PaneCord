import AppKit
import AVFoundation
import enum PaneCordCore.VoiceAccess
import CoreMedia
import CoreVideo
import Foundation
import Observation
import OSLog
import Synchronization

private let voiceControllerLog = Logger(subsystem: "app.panecord", category: "voice")

@MainActor protocol VoiceAudioDevice: AnyObject {
    func start() throws
    func stop()
    func clearPlayback()
    func enqueuePlayback(_ samples: [Int16])
    /// Queues call audio from any thread. Without one, audio goes through `enqueuePlayback`.
    var playbackSink: (@Sendable ([Int16]) -> Void)? { get }
    func clearScreenPlayback()
    func enqueueScreenPlayback(_ samples: [Int16])
    /// Applies device and volume settings. Returns a message when a device could not be switched.
    func apply(_ settings: VoiceDeviceSettings) -> String?
    /// Selects whether the device may start an input engine.
    func setCaptureAllowed(_ allowed: Bool)
    /// A closed gate drops buffers before conversion.
    func setCaptureGate(_ gate: PushToTalkGate)
    /// The last device switch failure, cleared by a successful apply.
    var deviceError: String? { get }
    var captureReady: Bool { get }
    var microphoneRevoked: Bool { get }
    /// Called when macOS signals an audio engine configuration change (BT profile switch, sample-rate change, HAL reset).
    var onConfigurationChange: (@Sendable () -> Void)? { get set }
}
extension VoiceAudioEngine: VoiceAudioDevice {
    var microphoneRevoked: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        return status == .denied || status == .restricted
    }
}
extension VoiceAudioDevice {
    var playbackSink: (@Sendable ([Int16]) -> Void)? { nil }
    func setCaptureAllowed(_ allowed: Bool) {}
    var captureReady: Bool { true }
    var microphoneRevoked: Bool { false }
    var onConfigurationChange: (@Sendable () -> Void)? {
        get { nil }
        set {}
    }
    func clearScreenPlayback() {}
    func enqueueScreenPlayback(_ samples: [Int16]) {}
}

/// What the playback loop needs from the controller, readable off the main actor. Deafening
/// closes it under the lock, so nothing is queued after `block` returns.
final class VoicePlaybackControl: Sendable {
    private struct State {
        var blocked = false
        var settings = VoiceUserAudioSettings()
    }
    private let state = Mutex(State())

    func set(blocked: Bool) { state.withLock { $0.blocked = blocked } }
    func set(settings: VoiceUserAudioSettings) { state.withLock { $0.settings = settings } }

    func play(_ frames: [VoiceUserAudioFrame], generation: UInt64, into sink: ([Int16]) -> Void) {
        state.withLock { state in
            guard !state.blocked else { return }
            let mixed = VoiceMixer().mix(frames, generation: generation, settings: state.settings)
            if !mixed.isEmpty { sink(mixed) }
        }
    }
}

final class VoiceCaptureKeyRule: Sendable {
    let value = Atomic<Bool>(false)
}

@MainActor protocol LocalPreviewSource: AnyObject {
    var cameraRevoked: Bool { get }
    var isRunning: Bool { get }
    func start() async
    func stop()
}

extension LocalPreviewSource { var cameraRevoked: Bool { false } }

/// Keeps permission requests and capture within the lifetime of the call and its panel.
@MainActor private final class LocalCallPreview {
    fileprivate private(set) var source: (any LocalPreviewSource)?
    private var startTask: Task<Void, Never>?

    /// A device or Control Center can end a preview without a panel action.
    /// Drop its reference before a broadcast adopts the same capture object.
    func hasLiveSource() -> Bool {
        if startTask == nil, source?.isRunning == false { source = nil }
        return source != nil
    }

    func start(_ source: any LocalPreviewSource) {
        if self.source !== source { stop() }
        guard startTask == nil, !source.isRunning else { return }
        self.source = source
        startTask = Task {
            guard !Task.isCancelled else { return }
            await source.start()
            if !Task.isCancelled {
                startTask = nil
                if !source.isRunning { self.source = nil }
            }
        }
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        source?.stop()
        source = nil
    }
}

/// What a video send path needs from a capture source: whether it is running, the frame callback
/// and the start/stop pair. The camera and the screen both provide it.
@MainActor protocol VideoSendSource: LocalPreviewSource {
    /// Recheck after the system prompt or a refresh of the shareable sources.
    func start(whileAllowed: @MainActor () -> Bool) async
    /// Receives every captured frame with its presentation timestamp, on the capture queue.
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? { get set }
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
    /// System audio from the same source as the video. Nil for previews and silent shares.
    var audioOutput: ScreenAudioOutput? { get set }
    /// The highest frame rate the stream delivers. The screen path sets it to the preset's rate.
    var captureFrameRate: Int { get set }
    func prepareForSharing() async -> Bool
    var stoppedByUser: Bool { get }
}
extension ScreenFrameSource {
    var stoppedByUser: Bool { false }
    func prepareForSharing() async -> Bool { !isRunning }
    var captureFrameRate: Int {
        get { 30 }
        set {}
    }
}
extension ScreenCapture: ScreenFrameSource {}

struct ScreenAudioRoute: Equatable, Sendable {
    let serial: UInt64
    let epoch: UInt64
}

struct ScreenAudioOutput: Sendable {
    let route: @Sendable () -> ScreenAudioRoute?
    let receive: @Sendable (ScreenAudioRoute, [Int16]) -> Void
}

private final class ScreenAudioGate: Sendable {
    let route: Mutex<ScreenAudioRoute?>

    init(_ route: ScreenAudioRoute?) {
        self.route = Mutex(route)
    }
}

/// The encoder the video send path drives. `VideoEncoder` is the real one.
protocol VideoFrameEncoding: AnyObject, Sendable {
    var isRunning: Bool { get }
    func start(_ configuration: VideoEncoderConfiguration) -> VideoEncoderConfigurationRejection?
    func stop()
    func encode(_ buffer: CVPixelBuffer, at timestamp: CMTime)
    func requestKeyframe()
    func updateBitrate(_ bitrate: Int)
}
extension VideoFrameEncoding {
    func requestKeyframe() {}
    func updateBitrate(_ bitrate: Int) {}
}
extension VideoEncoder: VideoFrameEncoding {}

/// One video send path: the capture source, the encoder, the send loop and the flag Discord shows.
/// The camera and the screen each own one, so a failure in one cannot stop the other. The pacing,
/// the encoder and the send loop are shared; only the profile differs.
@MainActor @Observable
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
    fileprivate private(set) var source: (any VideoSendSource)?
    private var encoder: (any VideoFrameEncoding)?
    private var continuation: AsyncStream<VideoEncodedFrame>.Continuation?
    private var task: Task<Void, Never>?
    private var ticket: UUID?
    private var generation: UInt64?
    private var flag: (@Sendable (Bool) async throws -> Void)?
    /// Serialize gateway updates across rapid stop/start and a flag request already in flight.
    private var flagChange: Task<Void, Error>?
    private var flagRequested = false
    private var maximumBitrate = 0
    private var bitrate = 0
    private var captureStarted = false
    private(set) var isAnnounced = false

    init(profile: Profile,
         makeEncoder: @escaping @Sendable (@escaping @Sendable (VideoEncodedFrame) -> Void) -> any VideoFrameEncoding) {
        self.profile = profile
        self.makeEncoder = makeEncoder
    }

    /// Whether a path is running for a call.
    var isRunning: Bool { generation != nil }
    var captureEnded: Bool { captureStarted && source?.isRunning == false }

    /// Starts capture and encoding for a transport the caller has confirmed is ready.
    func start(source: any VideoSendSource,
               generation: UInt64,
               configuration override: VideoEncoderConfiguration? = nil,
               whileAllowed: @MainActor () -> Bool,
               send: @escaping @Sendable (UInt64, Data) async throws -> UInt32,
               flag: @escaping @Sendable (Bool) async throws -> Void,
               control: @escaping @Sendable (UInt64) async -> VideoSendControl? = { _ in nil }) async {
        guard !Task.isCancelled, !source.isRunning else { return }
        let configuration = override ?? profile.configuration
        let gate = VideoFrameGate(frameRate: configuration.frameRate)
        let (frames, continuation) = AsyncStream<VideoEncodedFrame>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let encoder = makeEncoder { continuation.yield($0) }
        self.source = source
        self.encoder = encoder
        self.continuation = continuation
        let ticket = UUID()
        self.ticket = ticket
        self.generation = generation
        self.flag = flag
        maximumBitrate = configuration.bitrate
        bitrate = configuration.bitrate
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
        await source.start(whileAllowed: whileAllowed)
        guard self.ticket == ticket else { return }
        if Task.isCancelled { stop(clearFlag: false); return }
        guard source.isRunning else {
            stop(clearFlag: false)
            onFailure?(profile.captureFailure)
            return
        }
        captureStarted = true
        task = Task { [weak self] in
            for await frame in frames {
                guard !Task.isCancelled else { return }
                await self?.send(frame, generation: generation, ticket: ticket, send: send)
                await self?.adapt(generation: generation, ticket: ticket, control: control)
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
        let clear = clearFlag && flagRequested
        self.flag = nil
        flagRequested = false
        captureStarted = false
        isAnnounced = false
        guard clear, let flag else { return }
        let previous = flagChange
        flagChange = Task {
            _ = await previous?.result
            try await flag(false)
        }
    }

    /// Applies the server feedback to the encoder, never above the configured bitrate.
    private func adapt(generation: UInt64, ticket id: UUID,
                       control: @Sendable (UInt64) async -> VideoSendControl?) async {
        guard self.ticket == id, let wanted = await control(generation), self.ticket == id else { return }
        let target = min(wanted.bitrate, maximumBitrate)
        if target > 0, target != bitrate {
            bitrate = target
            encoder?.updateBitrate(target)
        }
        if wanted.keyframe { encoder?.requestKeyframe() }
    }

    /// Hands one encoded frame to the core. A failure stops the path and is reported once, so a
    /// broken transport cannot flood the panel.
    private func send(_ frame: VideoEncodedFrame,
                      generation: UInt64,
                      ticket id: UUID,
                      send: @Sendable (UInt64, Data) async throws -> UInt32) async {
        guard self.ticket == id, self.generation == generation else { return }
        guard source?.isRunning == true else { stop(); onFailure?(profile.captureFailure); return }
        do {
            guard try await send(generation, frame.data) > 0 else { return }
        } catch {
            guard self.ticket == id else { return }
            voiceControllerLog.error("video send failed: \(String(describing: type(of: error)), privacy: .public)")
            stop()
            onFailure?(profile.sendFailure)
            return
        }
        guard self.ticket == id, !flagRequested, let flag else { return }
        flagRequested = true
        let previous = flagChange
        let change = Task { [weak self] in
            _ = await previous?.result
            guard self?.ticket == id else { return }
            try await flag(true)
        }
        flagChange = change
        do {
            try await change.value
            if self.ticket == id {
                isAnnounced = true
                // Discord drops packets sent before the video SSRC is announced via OP 12;
                // force an immediate keyframe so remote decoders can start right away.
                encoder?.requestKeyframe()
            }
        } catch {
            guard self.ticket == id else { return }
            voiceControllerLog.error("video flag failed: \(String(describing: type(of: error)), privacy: .public)")
            stop(clearFlag: false)
            onFailure?(profile.flagFailure)
        }
    }
}
/// The decoder the receive path drives. `VideoDecoder` is the real one.
protocol VideoFrameDecoding: AnyObject, Sendable {
    var isRunning: Bool { get }
    /// Decodes one encoded frame in `codec`. Returns nil when the frame cannot be decoded.
    func decode(_ data: Data, at timestamp: CMTime, codec: VideoCodec) -> CVPixelBuffer?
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
    /// Ping, server and encryption facts, refreshed with every state poll.
    private(set) var connection = VoiceConnectionDetails()
    /// When the call this client is in started. Taken from the channel's own start time when
    /// the channel was already in use, and from the join instant otherwise.
    private(set) var channelStartTime: Date?
    private(set) var error: String?
    private(set) var failedChannel: Snowflake?
    private(set) var muted = false
    private(set) var deafened = false { didSet { playbackControl.set(blocked: playbackBlocked) } }
    private(set) var channelAccess: VoiceAccess = .allowed {
        didSet { captureNeedsKey.value.store(channelAccess == .pushToTalk, ordering: .relaxed) }
    }
    /// Whether each microphone frame needs a held key and focus, read off the main actor.
    @ObservationIgnored private let captureNeedsKey = VoiceCaptureKeyRule()
    private(set) var microphonePermissionDenied = false
    var canToggleMute: Bool { isActive && channelAccess != .listenOnly }
    var accessNotice: String? {
        let audio: String? = switch channelAccess {
        case .listenOnly:
            microphonePermissionDenied
                ? LocalizedString.string("voice.error.microphoneRequired")
                : LocalizedString.string("voice.access.listenOnly")
        case .pushToTalk: LocalizedString.string("voice.access.ptt")
        default: nil
        }
        guard voiceGeneration != nil, videoGrant == nil else { return audio }
        return [audio, LocalizedString.string("voice.access.video")].compactMap { $0 }.joined(separator: " ")
    }

    private(set) var serverInputBlocked = false
    private(set) var serverOutputBlocked = false { didSet { playbackControl.set(blocked: playbackBlocked) } }
    @ObservationIgnored private let playbackControl = VoicePlaybackControl()
    private var playbackBlocked: Bool { deafened || serverOutputBlocked }
    /// Whether nothing should be audible to the user (self or server deafen).
    var outputBlocked: Bool { playbackBlocked }
    /// The local mute/deafen above is already in effect, but its update has
    /// not reached Discord yet. Shown separately from the flags themselves
    /// so a screen reader can tell "muted, synchronisation pending" from a
    /// plain mute. Cleared by the next successful controls update.
    private(set) var controlsSyncError: String?
    private(set) var participants: [VoiceParticipant] = []
    @ObservationIgnored private let speakingMeter = VoiceSpeakingMeter()
    @ObservationIgnored private var speakingTask: Task<Void, Never>?
    /// The account's own user, whose speaking ring follows the microphone.
    @ObservationIgnored var ownUser: (@MainActor () -> Snowflake?)?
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
    @ObservationIgnored private let makeDecoder: @Sendable () -> any VideoFrameDecoding
    @ObservationIgnored private let makeDeviceObserver: @MainActor (@escaping @Sendable () -> Void) -> any VoiceDeviceObserving
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyMonitor: PushToTalkKeyMonitor
    @ObservationIgnored private let isFocused: @MainActor () -> Bool
    @ObservationIgnored private var selectedInputUID: String?
    @ObservationIgnored private var selectedOutputUID: String?
    @ObservationIgnored private let mixer = VoiceMixer()
    @ObservationIgnored private var userAudio = VoiceUserAudioSettings() {
        didSet { playbackControl.set(settings: userAudio) }
    }
    /// Per-stream Go Live audio levels and mutes, persisted separately from caller voice levels.
    private(set) var screenAudioSettings = VoiceUserAudioSettings()
    @ObservationIgnored private var audio: (any VoiceAudioDevice)?
    @ObservationIgnored private let cameraPath: VideoSendPath
    @ObservationIgnored private let screenPath: VideoSendPath
    struct VideoAccess: Equatable {
        let generation: UInt64
        let grant: UInt64
    }

    enum ScreenLayoutMode: Equatable, Sendable {
        case grid
        case focus
    }

    /// Maximum simultaneous watched Go Live streams, matching the Rust viewer cap.
    static let maximumWatchedScreens = 4

    private struct WatchedScreenSession {
        let user: Snowflake
        let request: UUID
        var signalled = false
        var confirmed = false
        var watchSerial: UInt64?
        var decoder: (any VideoFrameDecoding)?
        var lastFrame: ContinuousClock.Instant?
        var playbackTask: Task<Void, Never>?
        var pendingSamples: [Int16] = []
    }

    private(set) var videoGrant: UInt64?
    var videoAccess: VideoAccess? {
        guard let generation = voiceGeneration, let grant = videoGrant else { return nil }
        return VideoAccess(generation: generation, grant: grant)
    }
    func mayPublish(_ access: VideoAccess) -> Bool {
        access == videoAccess && service?.canPublishVideo(generation: access.generation, videoGrant: access.grant) == true
    }
    private(set) var canSendCamera = false
    var isSendingCamera: Bool { cameraPath.isRunning }
    var canRequestScreenShare: Bool { (phase == "connected" || phase == "ready") && voiceGeneration != nil }
    var canWatchMoreScreens: Bool { canRequestScreenShare && watchedScreens.count < Self.maximumWatchedScreens }
    var canStartScreenShare: Bool { canRequestScreenShare && videoGrant != nil && !isScreenShareClosing }
    private(set) var isSharingScreen = false
    private(set) var isScreenShareClosing = false
    var hasScreenFrames: Bool { screenPath.isAnnounced }
    var hasCameraFrames: Bool { cameraPath.isAnnounced }
    private(set) var watchedScreens: [Snowflake] = []
    private(set) var screenTiles: [VideoTileFrame] = []
    private(set) var pinnedScreen: Snowflake?
    private(set) var screenLayoutMode: ScreenLayoutMode = .grid
    var watchingScreen: Snowflake? { watchedScreens.first }
    var screenTile: VideoTileFrame? { focusedScreenTile }
    var focusedScreenTile: VideoTileFrame? {
        if let pinnedScreen, let tile = screenTiles.first(where: { $0.user == pinnedScreen }) {
            return tile
        }
        return screenTiles.first
    }
    var secondaryScreenTiles: [VideoTileFrame] {
        guard let focused = focusedScreenTile else { return [] }
        return screenTiles.filter { $0.user != focused.user }
    }
    private(set) var screenError: String?
    @ObservationIgnored private var shareRequest: UUID?
    @ObservationIgnored private var shareSignalled = false
    @ObservationIgnored private var confirmedShare = false
    @ObservationIgnored private var pendingScreen: (any ScreenFrameSource)?
    @ObservationIgnored private var screenOperation: Task<Void, Never>?
    @ObservationIgnored private var watchSessions: [Snowflake: WatchedScreenSession] = [:]
    @ObservationIgnored private var watchOperations: [Snowflake: Task<Void, Never>] = [:]
    @ObservationIgnored private var screenCaptureTask: Task<Void, Never>?
    @ObservationIgnored private var screenAudioTask: Task<Void, Never>?
    @ObservationIgnored private var screenAudioGate: ScreenAudioGate?
    @ObservationIgnored private var shareIncludesAudio = false
    /// What the current share encodes at, chosen in the Go Live picker.
    @ObservationIgnored private var shareConfiguration = VoiceController.screenConfiguration
    @ObservationIgnored private var visibleCallPanels: Set<UUID> = []
    @ObservationIgnored private let cameraPreview = LocalCallPreview()
    @ObservationIgnored private let screenPreview = LocalCallPreview()
    /// One decoder per remote participant, because parameter sets belong to one stream.
    @ObservationIgnored private var videoDecoders: [Snowflake: any VideoFrameDecoding] = [:]
    @ObservationIgnored private var videoTileRule = VideoTileRule()
    /// Last *successfully decoded* frame per user. A run of undecodable
    /// packets must not refresh this: the tile it governs expires on
    /// schedule instead of showing a frozen picture as live.
    @ObservationIgnored private var lastVideoFrame: [Snowflake: ContinuousClock.Instant] = [:]
    /// Last packet of any kind per user, success or not. Governs when a
    /// decoder that never produced a picture is released.
    @ObservationIgnored private var lastVideoPacket: [Snowflake: ContinuousClock.Instant] = [:]
    /// Decoder users oldest-first, for budget eviction.
    @ObservationIgnored private var videoDecoderOrder: [Snowflake] = []
    @ObservationIgnored private var videoReception: Task<Void, Never>?
    /// The generation of the live voice leg, so the video path can address it.
    private var voiceGeneration: UInt64?
    @ObservationIgnored private var deviceHotPlug: (any VoiceDeviceObserving)?
    @ObservationIgnored private var hotPlugTask: Task<Void, Never>?
    private var sleeping = false
    @ObservationIgnored private var sleepRevision = 0
    @ObservationIgnored nonisolated(unsafe) private var sleepObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var callActivityToken: (any NSObjectProtocol)?
    @ObservationIgnored private var callActivityPreventsDisplaySleep = false
    /// Invoked whenever a call ends locally (any disconnect button, shortcut, switch, or teardown).
    @ObservationIgnored var onStopChannel: (@MainActor (Snowflake) -> Void)?
    /// Invoked when the server moves this active call to another voice channel in the same guild.
    @ObservationIgnored var resolveChannelName: (@MainActor (UInt64, UInt64) -> String?)?
    /// Invoked when the active voice channel changes (join, move, stop), so session-level alerts can sync.
    @ObservationIgnored var onActiveChannelChange: (@MainActor (Snowflake?) -> Void)?
    @ObservationIgnored private var inputMode: VoiceInputMode = .voiceActivity
    @ObservationIgnored private var monitoredShortcut: PushToTalkShortcut??
    @ObservationIgnored private var pushToTalkHeld = false
    /// Whether Shift, alone or with other keys, is held to talk in this call.
    var talksWithShift: Bool {
        guard inputMode == .pushToTalk, case .some(.some(let shortcut)) = monitoredShortcut else { return false }
        return shortcut.modifiers & NSEvent.ModifierFlags.shift.rawValue != 0
    }
    private(set) var captureOpen = false
    @ObservationIgnored private var pushToTalkReleaseDelay = 0.0
    @ObservationIgnored private var pushToTalkRelease: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private let submissionGate = VoiceCaptureGate()
    @ObservationIgnored private var captureContinuation: AsyncStream<(UInt64, [Int16])>.Continuation?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var screenMixTask: Task<Void, Never>?
    @ObservationIgnored private var screenMixWake: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var leaveTask: Task<Bool, Never>?
    @ObservationIgnored private var participantsTask: Task<Void, Never>?
    @ObservationIgnored private var participantsTimer: Task<Void, Never>?
    /// When this call connected; nil until then, so the cues below stay quiet.
    @ObservationIgnored private var connectedAt: ContinuousClock.Instant?
    @ObservationIgnored private var guild: UInt64?
    @ObservationIgnored private var ticket = UUID()
    @ObservationIgnored private var controlsRevision: UInt64 = 0
    @ObservationIgnored private var controlsTask: Task<Void, Never>?
    /// A controls update is in flight: state polls must not overwrite the
    /// locally applied flags with a snapshot taken before the core saw them.
    private(set) var controlsInFlight = false
    @ObservationIgnored private var screenReadSequence: UInt64 = 0
    @ObservationIgnored private var lastScreenRead: UInt64 = 0
    @ObservationIgnored nonisolated(unsafe) private var deviceObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var userAudioObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var screenAudioObserver: NSObjectProtocol?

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
         keyMonitor: PushToTalkKeyMonitor = PushToTalkKeyMonitor(),
         isFocused: @escaping @MainActor () -> Bool = { NSApp?.isActive == true },
         defaults: UserDefaults = .standard) {
        self.keyMonitor = keyMonitor
        self.isFocused = isFocused
        self.service = service; self.permission = permission; self.makeAudio = makeAudio
        self.makeDecoder = makeDecoder
        self.makeDeviceObserver = makeDeviceObserver; self.defaults = defaults
        cameraPath = VideoSendPath(profile: Self.cameraProfile, makeEncoder: makeEncoder)
        screenPath = VideoSendPath(profile: Self.screenProfile, makeEncoder: makeEncoder)
        userAudio = VoiceUserAudioSettings.load(from: defaults)
        playbackControl.set(settings: userAudio)
        screenAudioSettings = VoiceUserAudioSettings.load(from: defaults, forKey: VoiceUserAudioSettings.screenDefaultsKey)
        // A failed video step is reported once, whichever path it came from.
        cameraPath.onFailure = { [weak self] error in
            guard let self, let access = self.videoAccess, self.mayPublish(access) else { return }
            self.reportVideoFailure(error)
        }
        screenPath.onFailure = { [weak self] error in
            guard let self else { return }
            let byUser = self.pendingScreen?.stoppedByUser == true
            self.stopScreenShare()
            guard !byUser else { return }
            // Permission changes have their own notice on the next state poll.
            guard let access = self.videoAccess, self.mayPublish(access) else { return }
            self.screenError = error
        }
        // A saved selection re-applies to the running engine; a disconnected call picks it up on start.
        deviceObserver = NotificationCenter.default.addObserver(forName: .voiceDeviceSettingsChanged,
                                                                object: nil,
                                                                queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.reapplyDeviceSettings()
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
        // A changed per-stream level applies to the next screen-audio mix tick.
        screenAudioObserver = NotificationCenter.default.addObserver(forName: .voiceScreenAudioChanged,
                                                                     object: nil,
                                                                     queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.screenAudioSettings = VoiceUserAudioSettings.load(
                    from: self.defaults,
                    forKey: VoiceUserAudioSettings.screenDefaultsKey
                )
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        sleepObserver = workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(true) }
        }
        wakeObserver = workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(false) }
        }
    }

    deinit {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        if let userAudioObserver { NotificationCenter.default.removeObserver(userAudioObserver) }
        if let screenAudioObserver { NotificationCenter.default.removeObserver(screenAudioObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let callActivityToken { ProcessInfo.processInfo.endActivity(callActivityToken) }
    }

    /// A join that waits for the user to confirm leaving the current call.
    struct SwitchRequest: Identifiable {
        let id = UUID()
        let guild: UInt64
        let channel: UInt64
        let name: String
        let startTime: Date?
        let onConnected: (@MainActor () -> Void)?
    }

    /// Set while the user is asked whether to leave the current call for another one.
    private(set) var pendingSwitch: SwitchRequest?
    // All windows for this account must silence the same incoming call immediately.
    var dismissedIncomingRings = Set<Snowflake>()

    /// Joins from a user action. While another call is live, the switch is held in
    /// `pendingSwitch` until the user confirms it.
    func requestJoin(guild: UInt64, channel: UInt64, name: String, startTime: Date? = nil,
                     onConnected: (@MainActor () -> Void)? = nil) {
        guard self.channel != channel else { return }
        guard isActive else {
            join(guild: guild, channel: channel, name: name, startTime: startTime, onConnected: onConnected)
            return
        }
        pendingSwitch = SwitchRequest(guild: guild, channel: channel, name: name,
                                      startTime: startTime, onConnected: onConnected)
    }

    /// Leaves the current call, then joins the held one once the leave has gone out.
    func confirmSwitch() {
        guard let request = pendingSwitch else { return }
        pendingSwitch = nil
        join(guild: request.guild, channel: request.channel, name: request.name,
             startTime: request.startTime, onConnected: request.onConnected)
    }

    func cancelSwitch() { pendingSwitch = nil }

    func join(guild: UInt64, channel: UInt64, name: String, startTime: Date? = nil,
              onConnected: (@MainActor () -> Void)? = nil) {
        guard let service, self.channel != channel else { return }
        // Switching sends a leave first; the new join waits for it below.
        stop(sendLeave: isActive)
        let id = UUID(); ticket = id
        self.channel = channel; channelName = name; phase = "permission"; error = nil
        microphonePermissionDenied = false
        // A channel that already has people carries its own start time; joining an empty one
        // makes this instant the start, because we are the first person in it.
        channelStartTime = startTime ?? Date()
        self.guild = guild
        updateSystemActivityAssertion()
        onActiveChannelChange?(channel)
        let pendingLeave = leaveTask
        task = Task { [weak self] in
            guard let self else { return }
            let left = await pendingLeave?.value ?? true
            guard ticket == id, !Task.isCancelled else { return }
            leaveTask = nil
            guard left else {
                stop(sendLeave: false)
                failedChannel = channel
                error = "Discord did not confirm leaving the previous call. Try joining again."
                return
            }
            let access = await service.voiceAccess(guild: guild, channel: channel)
            guard ticket == id, !Task.isCancelled else { return }
            if access == .denied || access == .unknown {
                self.endForLostAccess(channel)
                return
            }
            // Never ask macOS for an input that cannot be used in this call.
            let settings = VoiceDeviceSettings.load(from: defaults)
            var limit: VoiceAccess = Self.allowsCapture(access, settings) ? access : .listenOnly
            if limit != .listenOnly {
                let granted = await permission()
                guard ticket == id, !Task.isCancelled else { return }
                if !granted {
                    // Fall back to listen-only playback instead of blocking the user from hearing
                    // or watching a screen share when microphone access is denied.
                    microphonePermissionDenied = true
                    channelAccess = .listenOnly
                    limit = .listenOnly
                }
            }
            do {
                // A switch can cancel the task that was about to write mute.
                // While there is no target, this only primes the next join's
                // local flags. No separate Gateway command is emitted.
                if controlsRevision != 0 {
                    try await service.setVoiceControls(muted: muted, deafened: deafened)
                    guard ticket == id, !Task.isCancelled else { return }
                }
                // During cached startup or a brief gateway reconnect, wait briefly for READY
                // instead of failing immediately with a generic error.
                var gatewayWaitAttempts = 0
                while true {
                    do {
                        try await service.joinVoice(guild: guild, channel: channel, limit: limit)
                        break
                    } catch {
                        let waitingForGateway = String(describing: error).contains("Gateway is not ready")
                        guard waitingForGateway, gatewayWaitAttempts < 12, ticket == id, !Task.isCancelled else {
                            throw error
                        }
                        gatewayWaitAttempts += 1
                        phase = "connecting"
                        try await Task.sleep(for: .milliseconds(250))
                        guard ticket == id, !Task.isCancelled else { return }
                    }
                }
                guard ticket == id, !Task.isCancelled else { return }
                phase = "connecting"
                refreshParticipants()
                startParticipantsTimer()
                var activeChannel = channel
                var didConnect = false
                while !Task.isCancelled, ticket == id {
                    keyMonitor.refreshAccess()
                    let queriedControls = controlsRevision
                    let screenRead = nextScreenRead()
                    let revision = sleepRevision
                    let state = await service.voiceState()
                    guard ticket == id, !Task.isCancelled else { return }
                    if sleeping || revision != sleepRevision {
                        try await Task.sleep(for: .milliseconds(200))
                        continue
                    }
                    phase = state.phase
                    if cameraPreview.source?.cameraRevoked == true { cameraPreview.stop() }
                    if cameraPath.source?.cameraRevoked == true { stopCamera() }
                    if channelAccess != .listenOnly, audio?.microphoneRevoked == true {
                        reapplyDeviceSettings()
                    }
                    if state.access == .denied || state.access == .unknown {
                        endForLostAccess(activeChannel)
                        return
                    }
                    if let reportedChannel = state.channel, reportedChannel != activeChannel {
                        // Moderator moved this active call to another voice channel in the guild.
                        activeChannel = reportedChannel
                        self.channel = reportedChannel
                        if let movedName = resolveChannelName?(guild, reportedChannel), !movedName.isEmpty {
                            channelName = movedName
                        }
                        stopPreviews()
                        cameraPath.stop()
                        stopScreenShare()
                        stopWatchingScreen()
                        refreshParticipants()
                        onActiveChannelChange?(reportedChannel)
                    }
                    if state.channel == activeChannel { applyServerRestrictions(state) }
                    if queriedControls == controlsRevision, !controlsInFlight {
                        if controlsRevision == 0 {
                            muted = state.muted
                            applyDeafened(state.deafened)
                            refreshCaptureGate()
                        } else if state.channel == activeChannel {
                            // A late service response may describe an older request.
                            // Only the user can reopen a gate they explicitly closed.
                            let synced = !state.controlsPending && muted == state.muted && deafened == state.deafened
                            controlsSyncError = synced ? nil : LocalizedString.string("voice.controls.pending")
                        }
                    }
                    region = state.region
                    if connection != state.connection { connection = state.connection }
                    if videoGrant != nil, videoGrant != state.videoGrant {
                        // A revoke and a new grant can both occur between two polls.
                        stopCamera()
                        if isSharingScreen { stopScreenShare() }
                    }
                    videoGrant = state.videoGrant
                    canSendCamera = state.canSendCamera && videoGrant != nil
                    if cameraPath.captureEnded { stopCamera() }
                    if let message = state.error { fail(message); return }
                    if state.channel == nil {
                        // Disconnected from the other side: a moderator, or another device.
                        if connectedAt != nil { DiscordSound.disconnect.play() }
                        stop(sendLeave: false); return
                    }
                    if state.phase == "connected" || state.phase == "ready" {
                        if !didConnect {
                            didConnect = true
                            connectedAt = .now
                            DiscordSound.userJoin.play()
                            onConnected?()
                        }
                        if voiceGeneration != state.generation {
                            // A new voice leg cannot carry the old leg's video.
                            stopPreviews()
                            cameraPath.stop()
                            stopScreenShare()
                            stopWatchingScreen()
                            stopVideoReception()
                            keyMonitor.forceRelease()
                            audio?.onConfigurationChange = nil
                            audio?.stop(); playbackTask?.cancel()
                            captureContinuation?.finish(); captureTask?.cancel()
                            let generation = state.generation
                            voiceGeneration = generation
                            startVideoReception(generation: generation)
                            // Audio engine invokes capture on a bounded serial worker, never its render callback.
                            let gate = submissionGate
                            stopFollowingSpeakers()
                            let meter = speakingMeter, me = ownUser?()
                            let (frames, continuation) = AsyncStream<(UInt64, [Int16])>.makeStream(bufferingPolicy: .bufferingNewest(Self.captureBacklog))
                            captureContinuation = continuation
                            // Off the main actor: a busy interface must not cost microphone frames.
                            captureTask = Task.detached(priority: .userInitiated) { [weak self, captureNeedsKey] in
                                for await (interval, samples) in frames {
                                    guard !Task.isCancelled else { return }
                                    guard gate.openInterval == interval else { continue }
                                    let ptt = captureNeedsKey.value.load(ordering: .relaxed)
                                    if ptt, await self?.holdsPushToTalk(ticket: id) != true { continue }
                                    // Muting may have come while that waited.
                                    guard gate.openInterval == interval else { continue }
                                    if let me, meter.hear(me, samples) {
                                        // Not awaited: a busy interface must not hold the microphone back.
                                        Task { @MainActor [weak self] in self?.followSpeakers() }
                                    }
                                    try? await service.submitVoiceInput(generation: generation, samples: samples,
                                                                       focusedPushToTalk: ptt)
                                }
                            }
                            let device = makeAudio { samples in
                                guard let interval = gate.openInterval else { return }
                                continuation.yield((interval, samples))
                            }
                            // The input tap can deliver its first buffer as soon as the engine starts.
                            let currentSettings = VoiceDeviceSettings.load(from: defaults)
                            configureCapture(device, settings: currentSettings)
                            let deviceID = ObjectIdentifier(device)
                            device.onConfigurationChange = { [weak self] in
                                Task { @MainActor in
                                    guard let self, self.ticket == id,
                                          self.audio.map(ObjectIdentifier.init) == deviceID else { return }
                                    self.scheduleHotPlugReapply()
                                }
                            }
                            applyInputMode(to: device, settings: currentSettings)
                            let previousDeviceError = audio?.deviceError
                            try device.start(); audio = device
                            refreshCaptureGate()
                            updateDeviceError(device.deviceError, replacing: previousDeviceError)
                            startDeviceHotPlug()
                            let mainSink: @Sendable ([Int16]) -> Void = { [weak self] samples in
                                Task { @MainActor in
                                    guard let self, self.ticket == id, !self.playbackBlocked else { return }
                                    self.audio?.enqueuePlayback(samples)
                                }
                            }
                            let sink = device.playbackSink ?? mainSink
                            // Off the main actor: a busy interface must not starve the speakers.
                            playbackTask = Task.detached(priority: .userInitiated) { [weak self, playbackControl] in
                                while !Task.isCancelled {
                                    let frames = await service.receiveVoicePCM(generation: generation)
                                    // An empty list means the call can no longer deliver audio.
                                    guard self != nil, !Task.isCancelled, !frames.isEmpty else { return }
                                    playbackControl.play(frames, generation: generation, into: sink)
                                    var started = false
                                    for frame in frames where meter.hear(frame.userId, frame.samples) { started = true }
                                    if started { Task { @MainActor [weak self] in self?.followSpeakers() } }
                                }
                            }
                        }
                    } else {
                        stopMedia()
                    }
                    updateScreen(state, read: screenRead)
                    try await Task.sleep(for: .milliseconds(200))
                }
            } catch is CancellationError { } catch {
                voiceControllerLog.error("voice join/audio error: \(String(describing: type(of: error)), privacy: .public)")
                guard ticket == id else { return }
                let message = String(describing: error).contains("Gateway is not ready")
                    ? LocalizedString.string("session.connection.reconnecting")
                    : "Voice connection failed. Try joining again."
                fail(message)
            }
        }
    }

    /// Keep a user's closed gates across a same-account client replacement.
    /// Never restore a call, held key, camera, or screen share.
    func restoreClosedControls(muted: Bool, deafened: Bool) {
        guard !isActive, muted || deafened else { return }
        controlsRevision &+= 1
        self.muted = muted
        applyDeafened(deafened)
    }

    /// Applies mute/deafen locally first — flags, capture gate and (for
    /// deafen) playback — then signals. A failed or slow update therefore
    /// never leaves the microphone live; it only leaves `controlsSyncError`
    /// set until a later update goes through. Unmuting is likewise a local,
    /// explicit user request: it takes effect here and its signalling is
    /// what may lag, never the other way round.
    func setControls(muted: Bool, deafened: Bool) {
        guard let service, isActive else { return }
        let id = ticket
        let cue: DiscordSound? = deafened != self.deafened ? (deafened ? .deafen : .undeafen)
            : muted != self.muted ? (muted ? .mute : .unmute) : nil
        controlsRevision &+= 1
        let revision = controlsRevision
        controlsInFlight = true
        self.muted = muted
        applyDeafened(deafened)
        refreshCaptureGate()
        controlsTask?.cancel()
        controlsTask = Task { [weak self] in
            guard self?.ticket == id, self?.controlsRevision == revision else { return }
            do {
                try await service.setVoiceControls(muted: muted, deafened: deafened)
                guard let self, ticket == id, controlsRevision == revision else { return }
                cue?.play()
                controlsInFlight = false
                controlsSyncError = nil
            } catch {
                guard let self, ticket == id, controlsRevision == revision else { return }
                controlsInFlight = false
                // The local flags above stand; only signalling is pending.
                controlsSyncError = LocalizedString.string("voice.controls.pending")
            }
        }
    }

    /// The capture gate the running engine should see: closed while muted or
    /// deafened whatever the input mode or key state, else the mode's gate.
    private func refreshCaptureGate() {
        guard let audio else { return }
        applyGate(to: audio)
    }

    private func applyGate(to audio: any VoiceAudioDevice) {
        let permitted = channelAccess == .allowed
            || (channelAccess == .pushToTalk && inputMode == .pushToTalk && pushToTalkHeld && isFocused())
        let gate: PushToTalkGate = !permitted || muted || serverInputBlocked || playbackBlocked || !audio.captureReady
            ? .closed : PushToTalkGate(mode: inputMode, held: pushToTalkHeld)
        captureOpen = gate.forwards
        submissionGate.set(gate)
        audio.setCaptureGate(gate)
    }

    private func configureCapture(_ device: any VoiceAudioDevice, settings: VoiceDeviceSettings) {
        if device.microphoneRevoked && channelAccess != .listenOnly {
            microphonePermissionDenied = true
            channelAccess = .listenOnly
        }
        device.setCaptureAllowed(Self.allowsCapture(channelAccess, settings))
    }

    /// Microphone frames waiting to be submitted, 200 ms. An input tap fills every 100 ms, so
    /// five arrive at once.
    private static let captureBacklog = 10

    /// Whether a channel limited to push to talk may take the current frame.
    private func holdsPushToTalk(ticket: UUID) -> Bool {
        self.ticket == ticket && inputMode == .pushToTalk && pushToTalkHeld && isFocused()
    }

    private static func allowsCapture(_ access: VoiceAccess, _ settings: VoiceDeviceSettings) -> Bool {
        access == .allowed || (access == .pushToTalk && settings.inputMode == .pushToTalk && settings.pushToTalkShortcut != nil)
    }

    private func endForLostAccess(_ channel: UInt64) {
        // Either preflight failed or Rust has already closed media and queued leave.
        stop(sendLeave: false)
        failedChannel = channel
        error = LocalizedString.string("voice.access.unavailable")
    }

    /// Server restrictions belong to this voice leg. They never become self_mute
    /// or self_deaf, and lifting them cannot release a local mute or resume held PTT.
    private func applyServerRestrictions(_ state: VoiceSessionState) {
        let access: VoiceAccess = microphonePermissionDenied ? .listenOnly : state.access
        let changed = channelAccess != access
        guard changed || serverInputBlocked != state.serverInputBlocked || serverOutputBlocked != state.serverOutputBlocked else { return }
        channelAccess = access
        serverInputBlocked = state.serverInputBlocked
        serverOutputBlocked = state.serverOutputBlocked
        keyMonitor.forceRelease()
        refreshCaptureGate()
        if changed { reapplyDeviceSettings() }
        if serverOutputBlocked {
            stopAllScreenPlayback()
            audio?.clearPlayback()
        }
    }

    private func applyDeafened(_ value: Bool) {
        guard deafened != value else { return }
        deafened = value
        if value {
            stopAllScreenPlayback()
            audio?.clearPlayback()
        }
    }

    func stop(sendLeave: Bool = true) {
        let departedChannel = self.channel
        cancelSwitch()
        if sendLeave, connectedAt != nil { DiscordSound.disconnect.play() }
        connectedAt = nil
        failedChannel = nil
        error = nil
        controlsSyncError = nil
        controlsInFlight = false
        controlsTask?.cancel(); controlsTask = nil
        ticket = UUID(); task?.cancel(); task = nil
        participantsTimer?.cancel(); participantsTimer = nil
        playbackTask?.cancel(); playbackTask = nil
        captureContinuation?.finish(); captureContinuation = nil
        captureTask?.cancel(); captureTask = nil
        stopFollowingSpeakers()
        stopInputMonitoring()
        channelAccess = .allowed
        microphonePermissionDenied = false
        keyMonitor.requiresFocus = false
        serverInputBlocked = false
        serverOutputBlocked = false
        stopPreviews()
        cameraPath.stop()
        canSendCamera = false
        videoGrant = nil
        stopScreenShare()
        isScreenShareClosing = false
        stopWatchingScreen()
        screenError = nil
        stopVideoReception()
        voiceGeneration = nil
        audio?.onConfigurationChange = nil
        audio?.stop(); audio = nil; channel = nil; guild = nil; phase = "idle"; region = nil
        connection = VoiceConnectionDetails()
        channelStartTime = nil
        updateSystemActivityAssertion()
        refreshParticipants()
        if let departedChannel {
            onStopChannel?(departedChannel)
            onActiveChannelChange?(nil)
        }
        if sendLeave, let service {
            let previous = leaveTask
            leaveTask = Task {
                _ = await previous?.value
                do {
                    try await service.leaveVoice()
                    return true
                } catch {
                    voiceControllerLog.error("voice leave failed: \(String(describing: type(of: error)), privacy: .public)")
                    return false
                }
            }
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
            self.cueRosterChange(to: list)
            self.showParticipants(list, speaking: self.speakingMeter.speakers())
        }
    }
    private func showParticipants(_ list: [VoiceParticipant], speaking: Set<Snowflake>) {
        let next = list.map { participant in
            var participant = participant
            participant.speaking = speaking.contains(participant.user)
            return participant
        }
        if participants != next { participants = next }
    }
    /// Shows a new speaker at once, then looks again until everyone has gone quiet.
    private func followSpeakers() {
        showParticipants(participants, speaking: speakingMeter.speakers())
        guard speakingTask == nil else { return }
        speakingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                let speaking = speakingMeter.speakers()
                showParticipants(participants, speaking: speaking)
                if speaking.isEmpty { speakingTask = nil; return }
            }
        }
    }
    private func stopFollowingSpeakers() {
        speakingTask?.cancel(); speakingTask = nil
        speakingMeter.reset()
        showParticipants(participants, speaking: [])
    }
    /// Someone else coming or going. The first moments after connecting only fill in the
    /// roster that was already there.
    private func cueRosterChange(to list: [VoiceParticipant]) {
        guard let connectedAt, connectedAt.duration(to: .now) > .seconds(1.5) else { return }
        let before = Set(participants.map(\.user)), after = Set(list.map(\.user))
        if !after.subtracting(before).isEmpty {
            DiscordSound.userJoin.play()
        } else if !before.subtracting(after).isEmpty {
            DiscordSound.userLeave.play()
        }
    }
    /// Polls the roster, so mutes, cameras and streams follow the gateway.
    private func startParticipantsTimer() {
        participantsTimer?.cancel()
        let id = ticket
        participantsTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.ticket == id, self.isActive else { return }
                self.refreshParticipants()
            }
        }
    }
    private func updateDeviceError(_ message: String?, replacing previous: String?) {
        if message != nil || error == previous { error = message }
    }

    /// Re-evaluate the selected route. Never reopen the gate on a missing microphone.
    func reapplyDeviceSettings(hotPlug: Bool = false) {
        guard let audio else { return }
        let settings = VoiceDeviceSettings.load(from: defaults)
        if hotPlug || settings.inputMode != inputMode || settings.inputUID != selectedInputUID || settings.outputUID != selectedOutputUID {
            keyMonitor.forceRelease()
            // End the old submission interval even in voice activity mode.
            submissionGate.set(.closed)
            audio.setCaptureGate(.closed)
        }
        let previous = audio.deviceError
        configureCapture(audio, settings: settings)
        updateDeviceError(audio.apply(settings), replacing: previous)
        applyInputMode(to: audio, settings: settings)
    }
    /// Every engine needs the current gate, even when it can keep the existing key monitor.
    private func applyInputMode(to audio: any VoiceAudioDevice, settings: VoiceDeviceSettings) {
        selectedInputUID = settings.inputUID
        selectedOutputUID = settings.outputUID
        inputMode = settings.inputMode
        keyMonitor.requiresFocus = channelAccess == .pushToTalk
        guard settings.inputMode == .pushToTalk else {
            keyMonitor.stop()
            monitoredShortcut = nil
            pushToTalkHeld = false
            pushToTalkRelease?.cancel(); pushToTalkRelease = nil
            applyGate(to: audio)
            return
        }
        pushToTalkReleaseDelay = settings.pushToTalkReleaseDelay
        if monitoredShortcut != .some(settings.pushToTalkShortcut) {
            monitoredShortcut = .some(settings.pushToTalkShortcut)
            // A release timer from the previous shortcut must not reach into
            // this one; both held states restart closed.
            pushToTalkRelease?.cancel(); pushToTalkRelease = nil
            pushToTalkHeld = false
            let note = keyMonitor.start(shortcut: settings.pushToTalkShortcut) { [weak self] held in
                self?.setPushToTalkHeld(held)
            }
            keyMonitor.onForceRelease = { [weak self] in self?.closePushToTalkImmediately() }
            if let note { error = note }
        }
        applyGate(to: audio)
    }
    /// Forwards a key state change to the engine. A release closes the gate after the release
    /// delay, so the end of a word is not cut. Ignored once the mode or the call has changed.
    private func setPushToTalkHeld(_ held: Bool) {
        guard inputMode == .pushToTalk, audio != nil else { return }
        pushToTalkRelease?.cancel(); pushToTalkRelease = nil
        if channelAccess == .pushToTalk {
            // A restricted channel does not permit the normal PTT release tail.
            applyPushToTalk(held && isFocused())
            return
        }
        guard !held, pushToTalkReleaseDelay > 0 else { applyPushToTalk(held); return }
        let delay = pushToTalkReleaseDelay
        pushToTalkRelease = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.applyPushToTalk(false)
        }
    }
    /// A lost keyUp (activation lost in in-app-only mode, system sleep):
    /// both held states close now, and no release timer survives to reopen
    /// or re-close a later session.
    private func closePushToTalkImmediately() {
        pushToTalkRelease?.cancel(); pushToTalkRelease = nil
        pushToTalkHeld = false
        refreshCaptureGate()
    }
    private func applyPushToTalk(_ held: Bool) {
        guard inputMode == .pushToTalk, audio != nil else { return }
        pushToTalkHeld = held
        // A mute/deafen in effect keeps the gate closed whatever the key does.
        refreshCaptureGate()
    }
    func setSleeping(_ sleeping: Bool) {
        sleepRevision &+= 1
        self.sleeping = sleeping
        if sleeping && isActive { stopMedia() }
    }

    private func stopMedia() {
        stopInputMonitoring()
        stopPreviews()
        cameraPath.stop()
        stopScreenShare()
        stopWatchingScreen()
        stopVideoReception()
        voiceGeneration = nil
        audio?.onConfigurationChange = nil
        audio?.stop(); audio = nil
        captureContinuation?.finish(); captureContinuation = nil
        captureTask?.cancel(); captureTask = nil
        playbackTask?.cancel(); playbackTask = nil
        stopFollowingSpeakers()
    }

    /// Ends key monitoring and closes the gate so a held key cannot leak into the next call.
    private func stopInputMonitoring() {
        keyMonitor.stop()
        monitoredShortcut = nil
        pushToTalkRelease?.cancel(); pushToTalkRelease = nil
        pushToTalkHeld = false
        captureOpen = false
        submissionGate.set(.closed)
        audio?.setCaptureGate(.closed)
        hotPlugTask?.cancel(); hotPlugTask = nil
        deviceHotPlug?.stop(); deviceHotPlug = nil
    }
    /// Watches the device list so a reconnected endpoint or Bluetooth
    /// profile switch is picked up mid-call.
    private func startDeviceHotPlug() {
        if deviceHotPlug == nil {
            let observer = makeDeviceObserver { [weak self] in
                Task { @MainActor in
                    self?.scheduleHotPlugReapply()
                }
            }
            observer.start()
            deviceHotPlug = observer
        }
    }

    /// Coalesces bursts of CoreAudio hot-plug / Bluetooth handoff notifications into one
    /// clean engine restart, with one automatic retry if the device is still settling.
    func scheduleHotPlugReapply(debounce: Duration = .milliseconds(180), retryDelay: Duration = .milliseconds(500)) {
        guard audio != nil else { return }
        let id = ticket
        hotPlugTask?.cancel()
        hotPlugTask = Task { [weak self] in
            if debounce > .zero {
                do { try await Task.sleep(for: debounce) } catch { return }
            }
            guard let self, self.ticket == id, !Task.isCancelled else { return }
            self.reapplyDeviceSettings(hotPlug: true)
            let restartError = LocalizedString.string("voice.error.deviceRestart")
            guard self.audio?.deviceError == restartError, retryDelay > .zero else { return }
            do { try await Task.sleep(for: retryDelay) } catch { return }
            guard self.ticket == id, !Task.isCancelled else { return }
            self.reapplyDeviceSettings(hotPlug: true)
        }
    }

    /// Keeps macOS App Nap and idle system sleep from interrupting an active call,
    /// and prevents display sleep while watching a remote camera or screen share.
    private func updateSystemActivityAssertion() {
        guard isActive else {
            if let token = callActivityToken {
                ProcessInfo.processInfo.endActivity(token)
                callActivityToken = nil
                callActivityPreventsDisplaySleep = false
            }
            return
        }
        let wantsDisplay = !videoTiles.isEmpty || !screenTiles.isEmpty
        if callActivityToken != nil && callActivityPreventsDisplaySleep == wantsDisplay { return }
        if let old = callActivityToken {
            ProcessInfo.processInfo.endActivity(old)
        }
        let options: ProcessInfo.ActivityOptions = wantsDisplay
            ? [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled]
            : [.userInitiated, .idleSystemSleepDisabled]
        callActivityToken = ProcessInfo.processInfo.beginActivity(options: options, reason: "Active PaneCord voice call")
        callActivityPreventsDisplaySleep = wantsDisplay
    }
    var canPreview: Bool { !sleeping && (phase == "connected" || phase == "ready") }

    enum Preview { case camera, screen }

    func togglePreview(_ source: any LocalPreviewSource, for kind: Preview) {
        guard kind == .camera ? !cameraPath.isRunning : !isSharingScreen else { return }
        let preview = kind == .camera ? cameraPreview : screenPreview
        if preview.hasLiveSource() { preview.stop() }
        else if canPreview { preview.start(source) }
    }

    func attachCallPanel() -> UUID {
        let ticket = UUID()
        visibleCallPanels.insert(ticket)
        return ticket
    }

    /// The controller is shared by all windows. Local captures belong to the panel
    /// that started them. A remote stream remains visible until the last panel closes.
    func detachCallPanel(_ ticket: UUID, camera: any LocalPreviewSource, screen: any LocalPreviewSource) {
        guard visibleCallPanels.remove(ticket) != nil else { return }
        if cameraPreview.source === camera { cameraPreview.stop() }
        if screenPreview.source === screen { screenPreview.stop() }
        if cameraPath.source === camera { stopCamera() }
        if pendingScreen === screen || screenPath.source === screen { stopScreenShare() }
        if visibleCallPanels.isEmpty { stopWatchingScreen() }
    }

    func stopPreviews() {
        cameraPreview.stop()
        screenPreview.stop()
    }

    func stopCamera() { cameraPath.stop() }

    /// Re-checks a picker choice against the entitlement as it stands at
    /// start time: the account, server or boost may have changed while the
    /// picker was open. A choice that is no longer allowed does not start;
    /// the best allowed variant is named in the error and the user picks
    /// again — the rejected configuration is never retried on its own.
    func resolveScreenQualityForStart(_ chosen: ScreenShareQuality) async -> ScreenShareQuality? {
        let id = ticket
        let allowed = await allowedScreenQualities()
        guard ticket == id, !Task.isCancelled else { return nil }
        if allowed.contains(chosen) { return chosen }
        let fallback = ScreenShareQualityPolicy.resolve(chosen, allowed: allowed)
        screenError = "\(LocalizedString.string("voice.screen.quality.locked")) \(fallback.title)"
        return nil
    }

    /// The Go Live presets Discord accepts from this account in the current call.
    func allowedScreenQualities() async -> [ScreenShareQuality] {
        guard let service else { return [.standard] }
        let entitlement = await service.voiceQualityEntitlement(guild: guild ?? 0)
        return ScreenShareQualityPolicy.allowedPresets(premiumType: entitlement.premiumType,
                                                       guildBoostTier: entitlement.guildBoostTier)
    }

    /// Encodes camera frames when the active voice leg reports its camera transport ready.
    /// The sender announces the camera after the first frame is delivered.
    func setCameraEnabled(_ enabled: Bool, camera: (any VideoFrameSource)? = nil) async {
        guard enabled else { cameraPath.stop(); return }
        guard !Task.isCancelled, canSendCamera, let service, isActive, let access = videoAccess, mayPublish(access),
              !cameraPath.isRunning, !cameraPreview.hasLiveSource(), let camera, !camera.isRunning else { return }
        let generation = access.generation
        camera.preset = Self.videoPreset
        await cameraPath.start(source: camera, generation: generation,
                               whileAllowed: { self.mayPublish(access) },
                               send: { generation, data in
                                   try await service.submitVideoFrame(generation: generation, videoGrant: access.grant, frame: data)
                               },
                               flag: { on in
                                   try await service.setSelfVideo(generation: generation, videoGrant: access.grant, selfVideo: on)
                               },
                               control: { await service.videoControl(generation: $0, publishSerial: nil) })
    }

    /// Starts signalling first, then waits for the separate encrypted media leg before capture.
    func setScreenEnabled(_ enabled: Bool, screen: (any ScreenFrameSource)? = nil, includeAudio: Bool = false,
                          configuration: VideoEncoderConfiguration = VoiceController.screenConfiguration,
                          quality: ScreenShareQuality? = nil) async {
        guard enabled else { stopScreenShare(); return }
        guard !Task.isCancelled, let screen, let service, let access = videoAccess, mayPublish(access),
              canStartScreenShare, !isSharingScreen, !screenPreview.hasLiveSource(), !screen.isRunning else { return }
        let generation = access.generation
        let request = UUID()
        shareConfiguration = configuration
        lastScreenRead = screenReadSequence
        shareRequest = request
        pendingScreen = screen
        shareIncludesAudio = includeAudio
        isSharingScreen = true
        screenError = nil
        let previous = screenOperation
        let operation = Task { [weak self] in
            await previous?.value
            guard let self, shareRequest == request, voiceGeneration == generation else { return }
            guard mayPublish(access) else { stopScreenShare(); return }
            let prepared = await screen.prepareForSharing()
            guard shareRequest == request, voiceGeneration == generation else { return }
            guard mayPublish(access) else { stopScreenShare(); return }
            guard prepared else {
                shareRequest = nil
                isSharingScreen = false
                pendingScreen = nil
                shareIncludesAudio = false
                return
            }
            if let quality {
                let allowed = await resolveScreenQualityForStart(quality)
                guard shareRequest == request, voiceGeneration == generation else { return }
                guard allowed != nil else { stopScreenShare(); return }
            }
            do {
                // The stream announces its quality when its media connection opens.
                try await service.setScreenQuality(configuration)
                guard !Task.isCancelled, shareRequest == request, voiceGeneration == generation else { return }
                guard mayPublish(access) else { stopScreenShare(); return }
                shareSignalled = true
                try await service.startScreenSession(generation: generation, watching: nil, videoGrant: access.grant)
                let screenRead = nextScreenRead()
                let state = await service.voiceState()
                guard shareRequest == request, voiceGeneration == generation else { return }
                updateScreen(state, read: screenRead)
            } catch {
                guard shareRequest == request, voiceGeneration == generation else { return }
                stopScreenShare()
                guard mayPublish(access) else { return }
                screenError = LocalizedString.string("voice.screen.sessionFailed")
            }
        }
        screenOperation = operation
        await withTaskCancellationHandler {
            await operation.value
            guard shareRequest == request else { return }
            await screenCaptureTask?.value
        } onCancel: {
            operation.cancel()
            Task { @MainActor in
                guard self.shareRequest == request else { return }
                self.stopScreenShare()
            }
        }
    }

    private func nextScreenRead() -> UInt64 {
        screenReadSequence &+= 1
        return screenReadSequence
    }

    private func updateScreen(_ state: VoiceSessionState, read: UInt64) {
        guard read > lastScreenRead, state.generation == voiceGeneration else { return }
        lastScreenRead = read
        isScreenShareClosing = state.screenPublishClosing || (isScreenShareClosing && state.sharingScreen)
        if isSharingScreen && state.videoGrant != videoGrant { stopScreenShare() }
        if screenPath.captureEnded {
            let byUser = pendingScreen?.stoppedByUser == true
            stopScreenShare()
            if !byUser { screenError = LocalizedString.string("voice.screen.sourceUnavailable") }
        }
        let watchersByUser = Dictionary(
            uniqueKeysWithValues: state.effectiveScreenWatchers.map { ($0.userId, $0) }
        )
        if let message = state.screenError, screenError == nil {
            if isSharingScreen && !state.sharingScreen { stopScreenShare() }
            for user in watchedScreens where watchersByUser[user] == nil {
                stopWatchingScreen(user)
            }
            screenError = message
        }
        for user in watchedScreens {
            guard var session = watchSessions[user] else { continue }
            if session.signalled, let watcher = watchersByUser[user] {
                session.confirmed = true
                watchSessions[user] = session
                startScreenPlayback(user: user, generation: state.generation, serial: watcher.watchSerial)
            } else if session.confirmed {
                stopWatchingScreen(user)
            }
        }
        if playbackBlocked && screenMixTask != nil {
            stopAllScreenPlayback()
        }

        if isSharingScreen && state.sharingScreen {
            confirmedShare = true
        } else if confirmedShare {
            stopScreenShare()
        }

        let audioRoute: ScreenAudioRoute?
        if isSharingScreen, state.sharingScreen, state.generation == voiceGeneration,
           let serial = state.screenPublishSerial, let epoch = state.screenPublishAudioEpoch {
            audioRoute = ScreenAudioRoute(serial: serial, epoch: epoch)
        } else {
            audioRoute = nil
        }
        screenAudioGate?.route.withLock { $0 = audioRoute }

        guard shareSignalled, state.sharingScreen, state.canShareScreen,
              let access = videoAccess, let serial = state.screenPublishSerial,
              let source = pendingScreen, screenCaptureTask == nil, !screenPath.isRunning,
              let service, let generation = voiceGeneration else { return }
        let configuration = shareConfiguration
        source.captureSize = (width: configuration.width, height: configuration.height)
        source.captureFrameRate = configuration.frameRate
        let request = shareRequest
        screenCaptureTask = Task { [weak self] in
            guard let self, self.shareRequest == request, self.voiceGeneration == generation, self.isSharingScreen else { return }
            guard self.mayPublish(access) else { self.stopScreenShare(); return }
            if self.shareIncludesAudio {
                self.startScreenAudio(source, generation: generation, service: service, route: audioRoute)
            }
            await self.screenPath.start(source: source, generation: generation,
                                        configuration: configuration,
                                        whileAllowed: { self.mayPublish(access) },
                                        send: { generation, bytes in
                                            try await service.submitScreenFrame(generation: generation, publishSerial: serial, frame: bytes)
                                        },
                                        flag: { _ in },
                                        control: { await service.videoControl(generation: $0, publishSerial: serial) })
        }
    }

    private func startScreenAudio(_ source: any ScreenFrameSource, generation: UInt64,
                                  service: any VoiceClientService, route: ScreenAudioRoute?) {
        let gate = ScreenAudioGate(route)
        let (frames, continuation) = AsyncStream<(ScreenAudioRoute, [Int16])>.makeStream(
            bufferingPolicy: .bufferingNewest(4)
        )
        screenAudioGate = gate
        source.audioOutput = ScreenAudioOutput(
            route: { gate.route.withLock { $0 } },
            receive: { route, samples in
                guard gate.route.withLock({ $0 == route }) else { return }
                continuation.yield((route, samples))
            }
        )
        screenAudioTask = Task {
            for await (route, samples) in frames {
                guard !Task.isCancelled else { return }
                guard gate.route.withLock({ $0 == route }) else { continue }
                try? await service.submitScreenPCM(generation: generation, publishSerial: route.serial,
                                                   audioEpoch: route.epoch, samples: samples)
            }
        }
    }

    func stopScreenShare() {
        let signalled = shareSignalled
        if shareRequest != nil { lastScreenRead = screenReadSequence }
        if signalled { isScreenShareClosing = true }
        shareSignalled = false
        shareRequest = nil
        isSharingScreen = false
        confirmedShare = false
        let source = pendingScreen
        pendingScreen = nil
        shareIncludesAudio = false
        screenAudioGate?.route.withLock { $0 = nil }
        screenAudioGate = nil
        screenAudioTask?.cancel(); screenAudioTask = nil
        source?.audioOutput = nil
        screenCaptureTask?.cancel(); screenCaptureTask = nil
        let hadCapture = screenPath.isRunning
        screenPath.stop(clearFlag: false)
        if !hadCapture { source?.stop() }
        source?.captureSize = nil
        source?.captureFrameRate = 30
        if signalled, let service, let generation = voiceGeneration {
            let previous = screenOperation
            screenOperation = Task {
                await previous?.value
                do {
                    try await service.stopScreenSession(generation: generation, watching: false)
                } catch {
                    voiceControllerLog.error("screen stop failed: \(String(describing: type(of: error)), privacy: .public)")
                    guard voiceGeneration == generation, shareRequest == nil else { return }
                    screenError = LocalizedString.string("voice.screen.sessionFailed")
                }
            }
        }
    }

    func setScreenLayoutMode(_ mode: ScreenLayoutMode) {
        screenLayoutMode = mode
    }

    func toggleScreenLayoutMode() {
        screenLayoutMode = screenLayoutMode == .grid ? .focus : .grid
    }

    func focusScreen(_ user: Snowflake) {
        guard watchedScreens.contains(user) else { return }
        pinnedScreen = user
        screenLayoutMode = .focus
    }

    func pinScreen(_ user: Snowflake?) {
        guard let user else {
            pinnedScreen = nil
            screenLayoutMode = .grid
            return
        }
        guard watchedScreens.contains(user) else { return }
        if pinnedScreen == user && screenLayoutMode == .focus {
            pinnedScreen = nil
            screenLayoutMode = .grid
        } else {
            pinnedScreen = user
            screenLayoutMode = .focus
        }
    }

    func screenVolume(for user: Snowflake) -> Double {
        screenAudioSettings.volume(for: user)
    }

    func isScreenMuted(_ user: Snowflake) -> Bool {
        screenAudioSettings.isMuted(user)
    }

    func setScreenVolume(_ volume: Double, for user: Snowflake) {
        screenAudioSettings.setVolume(volume, for: user)
        screenAudioSettings.save(to: defaults,
                                 forKey: VoiceUserAudioSettings.screenDefaultsKey,
                                 notification: .voiceScreenAudioChanged)
    }

    func setScreenMuted(_ muted: Bool, for user: Snowflake) {
        screenAudioSettings.setMuted(muted, for: user)
        screenAudioSettings.save(to: defaults,
                                 forKey: VoiceUserAudioSettings.screenDefaultsKey,
                                 notification: .voiceScreenAudioChanged)
    }

    /// Mixes per-stream Go Live audio separately from caller voices using per-stream volume/mute.
    func mixScreenFrames(_ frames: [VoiceUserAudioFrame], generation: UInt64) -> [Int16] {
        mixer.mix(frames, generation: generation, settings: screenAudioSettings)
    }

    func watchScreen(_ user: Snowflake) async {
        if watchedScreens.contains(user) {
            stopWatchingScreen(user)
            return
        }
        guard canWatchMoreScreens, let service, let generation = voiceGeneration else { return }
        let request = UUID()
        lastScreenRead = screenReadSequence
        watchedScreens.append(user)
        watchSessions[user] = WatchedScreenSession(user: user, request: request)
        screenError = nil
        let previous = watchOperations[user]
        let operation = Task { [weak self] in
            await previous?.value
            guard let self, self.watchSessions[user]?.request == request, self.voiceGeneration == generation else { return }
            do {
                try await service.startScreenSession(generation: generation, watching: user, videoGrant: nil)
                guard var session = self.watchSessions[user],
                      session.request == request,
                      self.voiceGeneration == generation else { return }
                session.signalled = true
                self.watchSessions[user] = session
            } catch {
                guard self.watchSessions[user]?.request == request, self.voiceGeneration == generation else { return }
                self.stopWatchingScreen(user)
                self.screenError = LocalizedString.string("voice.screen.sessionFailed")
            }
        }
        watchOperations[user] = operation
        await operation.value
    }

    func stopWatchingScreen() {
        let users = watchedScreens
        for user in users {
            stopWatchingScreen(user)
        }
        if users.isEmpty {
            stopAllScreenPlayback()
        }
    }

    func stopWatchingScreen(_ user: Snowflake) {
        guard var session = watchSessions.removeValue(forKey: user) else { return }
        lastScreenRead = screenReadSequence
        watchedScreens.removeAll { $0 == user }
        session.playbackTask?.cancel()
        session.playbackTask = nil
        session.decoder?.stop()
        session.decoder = nil
        screenTiles.removeAll { $0.user == user }
        if pinnedScreen == user {
            pinnedScreen = nil
            if screenTiles.count <= 1 { screenLayoutMode = .grid }
        }
        updateSystemActivityAssertion()
        if watchSessions.isEmpty {
            stopAllScreenPlayback()
        }
        if let service, let generation = voiceGeneration {
            let previous = watchOperations[user]
            watchOperations[user] = Task { [weak self] in
                await previous?.value
                do {
                    try await service.stopScreenWatch(generation: generation, user: user)
                } catch {
                    voiceControllerLog.error("screen watch stop failed: \(String(describing: type(of: error)), privacy: .public)")
                    guard let self, self.voiceGeneration == generation, self.watchSessions[user] == nil else { return }
                    self.screenError = LocalizedString.string("voice.screen.sessionFailed")
                }
            }
        }
    }

    private func startScreenPlayback(user: Snowflake, generation: UInt64, serial: UInt64?) {
        guard let serial, !playbackBlocked, generation == voiceGeneration, let service, audio != nil else {
            if playbackBlocked || audio == nil { stopAllScreenPlayback() }
            return
        }
        guard var session = watchSessions[user] else { return }
        if session.watchSerial == serial && session.playbackTask != nil { return }
        session.playbackTask?.cancel()
        session.watchSerial = serial
        session.pendingSamples.removeAll()
        let request = session.request
        session.playbackTask = Task { [weak self] in
            while !Task.isCancelled {
                // The wait rides out the 20 ms cadence inside the core when no PCM is
                // queued; a delivered tick keeps the same spacing as the old poll.
                let samples = await service.receiveScreenPCM(generation: generation, watchSerial: serial,
                                                             timeoutMilliseconds: 20)
                guard !Task.isCancelled,
                      let self,
                      self.voiceGeneration == generation,
                      let active = self.watchSessions[user],
                      active.request == request,
                      active.watchSerial == serial else { return }
                if !samples.isEmpty {
                    self.enqueueScreenStreamSamples(samples, for: user)
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
        watchSessions[user] = session
        ensureScreenMixLoop(generation: generation)
    }

    private func enqueueScreenStreamSamples(_ samples: [Int16], for user: Snowflake) {
        guard var session = watchSessions[user] else { return }
        let valid = samples.count - (samples.count % 2)
        guard valid > 0 else { return }
        session.pendingSamples.append(contentsOf: samples.prefix(valid))
        let maxBuffered = VoiceFrameAssembler.samplesPerFrame * 4
        if session.pendingSamples.count > maxBuffered {
            let drop = session.pendingSamples.count - maxBuffered
            let alignedDrop = drop - (drop % 2)
            session.pendingSamples.removeFirst(alignedDrop)
        }
        watchSessions[user] = session
        wakeScreenMixer()
    }

    private func ensureScreenMixLoop(generation: UInt64) {
        guard screenMixTask == nil else { return }
        screenMixTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.voiceGeneration == generation, !self.watchSessions.isEmpty, !self.playbackBlocked else {
                    break
                }
                let hasAnySamples = self.watchSessions.values.contains { !$0.pendingSamples.isEmpty }
                if !hasAnySamples {
                    await withCheckedContinuation { continuation in
                        self.screenMixWake = continuation
                    }
                    continue
                }
                let audibleUsers = self.watchSessions.keys.filter {
                    !self.screenAudioSettings.isMuted($0) && self.screenAudioSettings.volume(for: $0) > 0
                }
                let allAudibleReady = audibleUsers.allSatisfy {
                    !(self.watchSessions[$0]?.pendingSamples.isEmpty ?? true)
                }
                if audibleUsers.count > 1 && !allAudibleReady {
                    try? await Task.sleep(for: .milliseconds(16))
                    guard !Task.isCancelled, self.voiceGeneration == generation else { break }
                }
                self.mixPendingScreenAudio(generation: generation)
            }
            if let self {
                self.screenMixTask = nil
                self.screenMixWake = nil
            }
        }
    }

    private func wakeScreenMixer() {
        let wake = screenMixWake
        screenMixWake = nil
        wake?.resume()
    }

    private func mixPendingScreenAudio(generation: UInt64) {
        guard !playbackBlocked, generation == voiceGeneration else { return }
        var frames: [VoiceUserAudioFrame] = []
        let frameSize = VoiceFrameAssembler.samplesPerFrame
        for user in watchedScreens {
            guard var session = watchSessions[user], !session.pendingSamples.isEmpty else { continue }
            let count = min(frameSize, session.pendingSamples.count)
            let chunk = Array(session.pendingSamples.prefix(count))
            session.pendingSamples.removeFirst(count)
            watchSessions[user] = session
            frames.append(VoiceUserAudioFrame(generation: generation, userId: user, samples: chunk))
        }
        guard !frames.isEmpty else { return }
        let mixed = mixScreenFrames(frames, generation: generation)
        if !mixed.isEmpty {
            audio?.enqueueScreenPlayback(mixed)
        }
    }

    private func stopAllScreenPlayback() {
        for user in Array(watchSessions.keys) {
            guard var session = watchSessions[user] else { continue }
            session.playbackTask?.cancel()
            session.playbackTask = nil
            session.watchSerial = nil
            session.pendingSamples.removeAll()
            watchSessions[user] = session
        }
        screenMixTask?.cancel()
        screenMixTask = nil
        wakeScreenMixer()
        audio?.clearScreenPlayback()
    }

    private func drainScreenFrames(generation: UInt64) async {
        guard !watchSessions.isEmpty, let service else { return }
        let signalledRequests = Dictionary(
            uniqueKeysWithValues: watchSessions.values.filter(\.signalled).map { ($0.user, $0.request) }
        )
        guard !signalledRequests.isEmpty else { return }
        let frames = await service.receiveScreenFrames(generation: generation)
        guard generation == voiceGeneration, !Task.isCancelled else { return }
        var updatedTiles = false
        for (index, frame) in frames.enumerated() where frame.generation == generation {
            guard let expectedRequest = signalledRequests[frame.userId],
                  let activeSession = watchSessions[frame.userId],
                  activeSession.request == expectedRequest else { continue }
            if index > 0 {
                await Task.yield()
                guard generation == voiceGeneration,
                      watchSessions[frame.userId]?.request == expectedRequest,
                      !Task.isCancelled else { return }
            }
            let decoder = watchSessions[frame.userId]?.decoder ?? makeDecoder()
            if var session = watchSessions[frame.userId], session.request == expectedRequest {
                session.decoder = decoder
                watchSessions[frame.userId] = session
            }
            let time = CMTime(value: CMTimeValue(frame.timestamp), timescale: 90_000)
            if let picture = decoder.decode(frame.data, at: time, codec: frame.codec) {
                if var session = watchSessions[frame.userId], session.request == expectedRequest {
                    session.lastFrame = .now
                    watchSessions[frame.userId] = session
                }
                var tiles = screenTiles.filter { $0.user != frame.userId }
                tiles.append(VideoTileFrame(user: frame.userId, buffer: picture))
                screenTiles = watchedScreens.compactMap { id in tiles.first { $0.user == id } }
                updatedTiles = true
            } else {
                await service.requestVideoKeyframe(generation: generation, user: frame.userId, screen: true)
            }
        }
        if updatedTiles {
            updateSystemActivityAssertion()
        }
    }

    private func startVideoReception(generation: UInt64) {
        videoReception?.cancel()
        let id = ticket
        videoReception = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.ticket == id,
                      self.voiceGeneration == generation else { return }
                // The 33 ms cadence now waits inside the core for frames instead of
                // polling from Swift; an empty result means the wait timed out.
                await self.drainVideoFrames(waitingMilliseconds: 33)
                guard !Task.isCancelled, self.ticket == id,
                      self.voiceGeneration == generation else { return }
                await self.drainScreenFrames(generation: generation)
                self.expireStaleVideo()
            }
        }
    }

    /// Drain encoded frames on a separate tick from the participant roster.
    func drainVideoFrames() async {
        await drainVideoFrames(waitingMilliseconds: 0)
    }

    /// Drain encoded frames, waiting up to `waitingMilliseconds` for some to arrive.
    func drainVideoFrames(waitingMilliseconds: UInt64) async {
        guard let service, let generation = voiceGeneration, isActive else { return }
        let id = ticket
        let frames = await service.receiveVideoFrames(generation: generation,
                                                      timeoutMilliseconds: waitingMilliseconds)
        guard ticket == id, voiceGeneration == generation else { return }
        await applyVideoFrames(frames)
    }

    /// Expires tiles whose last *good* frame is over 2 s old and releases
    /// decoders that have only ever failed packets in that window. Called
    /// from the reception loop; internal so a test can drive it directly.
    func expireStaleVideo(now: ContinuousClock.Instant = .now) {
        var expiredScreens = false
        for user in watchedScreens {
            guard var session = watchSessions[user],
                  let lastFrame = session.lastFrame,
                  lastFrame.duration(to: now) > .seconds(2) else { continue }
            session.lastFrame = nil
            watchSessions[user] = session
            screenTiles.removeAll { $0.user == user }
            expiredScreens = true
        }
        if expiredScreens {
            updateSystemActivityAssertion()
        }
        for (user, arrival) in lastVideoFrame where arrival.duration(to: now) > .seconds(2) {
            _ = videoTileRule.remove(user)
            dropVideoTile(user)
        }
        for (user, packet) in lastVideoPacket
        where packet.duration(to: now) > .seconds(2) && lastVideoFrame[user] == nil {
            videoDecoders[user]?.stop()
            videoDecoders[user] = nil
            lastVideoPacket[user] = nil
            videoDecoderOrder.removeAll { $0 == user }
        }
    }

    /// The decoder for a user, within a budget independent of the tile
    /// ceiling: at most `VideoTileRule.maximumTiles` decoders live at once,
    /// evicting the oldest decoder that owns no tile. A new user arriving
    /// while every decoder owns a tile gets none until one expires.
    private func decoderForVideo(_ user: Snowflake) -> (any VideoFrameDecoding)? {
        if let decoder = videoDecoders[user] {
            videoDecoderOrder.removeAll { $0 == user }
            videoDecoderOrder.append(user)
            return decoder
        }
        if videoDecoders.count >= VideoTileRule.maximumTiles {
            guard let evictable = videoDecoderOrder.first(where: {
                      videoDecoders[$0] != nil && !videoTileRule.contains($0)
                  }),
                  let evicted = videoDecoders[evictable] else { return nil }
            evicted.stop()
            videoDecoders[evictable] = nil
            lastVideoPacket[evictable] = nil
            lastVideoFrame[evictable] = nil
            videoDecoderOrder.removeAll { $0 == evictable }
        }
        let decoder = makeDecoder()
        videoDecoders[user] = decoder
        videoDecoderOrder.removeAll { $0 == user }
        videoDecoderOrder.append(user)
        return decoder
    }

    /// Decodes the frames and publishes the newest buffer for each user. A frame that cannot be
    /// decoded is counted and dropped, so one bad frame cannot stop the others.
    func applyVideoFrames(_ frames: [VoiceRemoteVideoFrame],
                          now: () -> ContinuousClock.Instant = { .now }) async {
        let id = ticket
        let generation = voiceGeneration
        // The receive loop awaits this entire batch. Yield between synchronous
        // decodes so controls can run without dropping or reordering references.
        for (index, frame) in frames.enumerated() where frame.generation == generation {
            if index > 0 { await Task.yield() }
            guard !Task.isCancelled, ticket == id, voiceGeneration == generation else { return }
            guard let decoder = decoderForVideo(frame.userId) else { continue }
            lastVideoPacket[frame.userId] = now()
            let timestamp = CMTime(value: CMTimeValue(frame.timestamp), timescale: 90_000)
            guard let buffer = decoder.decode(frame.data, at: timestamp, codec: frame.codec) else {
                videoDecodeFailures += 1
                reportVideoFailure(LocalizedString.string("voice.video.decodeFailed"))
                if let generation {
                    await service?.requestVideoKeyframe(generation: generation, user: frame.userId, screen: false)
                }
                continue
            }
            // Only a good frame counts as liveness for the tile.
            lastVideoFrame[frame.userId] = now()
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
        updateSystemActivityAssertion()
    }

    /// Stops a user's decoder and removes their tile.
    private func dropVideoTile(_ user: Snowflake) {
        videoDecoders[user]?.stop()
        videoDecoders[user] = nil
        lastVideoFrame[user] = nil
        lastVideoPacket[user] = nil
        videoDecoderOrder.removeAll { $0 == user }
        videoTiles.removeAll { $0.user == user }
        updateSystemActivityAssertion()
    }

    /// Stops every decoder and clears the tiles. Safe to call when nothing is running.
    private func stopVideoReception() {
        videoReception?.cancel(); videoReception = nil
        lastVideoFrame.removeAll()
        lastVideoPacket.removeAll()
        videoDecoderOrder.removeAll()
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
        let channel = self.channel
        stop()
        failedChannel = channel
        error = message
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
