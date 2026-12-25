import AVFoundation
import Combine
import Observation

/// One audible clip. Tests substitute it, so they need no audio device.
@MainActor protocol SoundboardPreviewOutput: AnyObject {
    func stop()
}

/// Plays one soundboard clip on this Mac only. Nothing is sent to the voice channel.
@MainActor @Observable
final class SoundboardPreviewPlayer {
    enum Phase { case idle, loading, playing, failed }

    typealias MakeOutput = @MainActor (_ file: URL, _ mimeType: String, _ volume: Float, _ deviceUID: String?,
                                       _ finished: @escaping @MainActor (_ failed: Bool) -> Void) -> any SoundboardPreviewOutput

    private(set) var soundID: Snowflake?
    private(set) var phase: Phase = .idle

    private static weak var active: SoundboardPreviewPlayer?
    private let pipeline: MediaPipeline
    private let makeOutput: MakeOutput
    @ObservationIgnored private var output: (any SoundboardPreviewOutput)?
    @ObservationIgnored private var owner: UUID?
    /// Identifies one start, so a replaced clip's late callback cannot end its replay.
    @ObservationIgnored private var run = UUID()
    @ObservationIgnored private lazy var ownership = makeOwnership()
    @ObservationIgnored private var accountEnded: AnyCancellable?

    init(pipeline: MediaPipeline = .shared,
         makeOutput: @escaping MakeOutput = { SoundboardAVOutput(file: $0, mimeType: $1, volume: $2, deviceUID: $3, finished: $4) }) {
        self.pipeline = pipeline
        self.makeOutput = makeOutput
        accountEnded = NotificationCenter.default.publisher(for: MediaPipeline.accountDidEnd, object: pipeline)
            .sink { @Sendable [weak self] _ in
                Task { @MainActor in
                    guard let self, self.owner != nil, !self.pipeline.isCurrent(self.owner) else { return }
                    self.stop()
                }
            }
    }

    isolated deinit { output?.stop() }

    private func makeOwnership() -> PlayerOwnership {
        PlayerOwnership(loader: { [pipeline] url, owner in
            guard let owner else { return nil }
            return await pipeline.playbackLease(for: url, owner: owner)
        }, current: { [pipeline] in pipeline.isCurrent($0) }, teardown: { [weak self] in
            self?.output?.stop()
            self?.output = nil
        })
    }

    static func url(for sound: Snowflake) -> URL {
        URL(string: "https://cdn.discordapp.com/soundboard-sounds/\(sound)")!
    }

    /// The clip's own volume, scaled by the app's output volume.
    static func volume(clip: Double, output: Double) -> Float {
        Float(min(max(clip * output, 0), 1))
    }

    func phase(of sound: Snowflake) -> Phase { soundID == sound ? phase : .idle }

    /// Starts the clip from the beginning, replacing whatever was playing. While `muted`
    /// (the user is deafened) nothing is loaded or played.
    func play(_ sound: SoundboardSound, muted: Bool, settings: VoiceDeviceSettings = .load()) {
        stop()
        guard !muted else { return }
        Self.active?.stop()
        Self.active = self
        soundID = sound.id
        guard let owner = pipeline.sessionID else { phase = .failed; return }
        self.owner = owner
        phase = .loading
        let run = UUID()
        self.run = run
        let volume = Self.volume(clip: sound.volume, output: settings.outputVolume)
        let deviceUID = settings.outputUID
        ownership.load(Self.url(for: sound.id), owner: owner) { [weak self] file in
            guard let self else { return }
            guard let file else { fail(); return }
            phase = .playing
            output = makeOutput(file, Self.mimeType(of: file), volume, deviceUID) { [weak self] failed in
                guard let self, self.run == run, self.output != nil else { return }
                if failed { self.fail() } else { self.stop() }
            }
        }
    }

    /// Stops the clip if it is loading or playing, otherwise starts it.
    func toggle(_ sound: SoundboardSound, muted: Bool) {
        switch phase(of: sound.id) {
        case .loading, .playing: stop()
        case .idle, .failed: play(sound, muted: muted)
        }
    }

    func stop() {
        if owner != nil { ownership.stop() }
        if Self.active === self { Self.active = nil }
        owner = nil
        soundID = nil
        phase = .idle
    }

    private func fail() {
        let failed = soundID
        stop()
        soundID = failed
        phase = .failed
    }

    /// The CDN path has no extension; a clip is either Ogg or MP3.
    private static func mimeType(of file: URL) -> String {
        let handle = try? FileHandle(forReadingFrom: file)
        defer { try? handle?.close() }
        return (try? handle?.read(upToCount: 4)) == Data("OggS".utf8) ? "audio/ogg" : "audio/mpeg"
    }
}

@MainActor
private final class SoundboardAVOutput: SoundboardPreviewOutput {
    private let player: AVPlayer
    private var statusObserver: NSKeyValueObservation?
    private var notifications: AnyCancellable?

    init(file: URL, mimeType: String, volume: Float, deviceUID: String?,
         finished: @escaping @MainActor (Bool) -> Void) {
        let item = AVPlayerItem(asset: AVURLAsset(url: file, options: [
            AVURLAssetOverrideMIMETypeKey: mimeType,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ]))
        player = AVPlayer(playerItem: item)
        player.volume = volume
        // The call's chosen output device; an unplugged one falls back to the system default.
        if let deviceUID, CoreAudioDevices.deviceID(forUID: deviceUID) != nil {
            player.audioOutputDeviceUniqueID = deviceUID
        }
        statusObserver = item.observe(\.status, options: [.initial, .new]) { item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in finished(true) }
        }
        let center = NotificationCenter.default
        notifications = center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .merge(with: center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item))
            .sink { @Sendable notification in
                let failed = notification.name == AVPlayerItem.failedToPlayToEndTimeNotification
                Task { @MainActor in finished(failed) }
            }
        player.play()
    }

    func stop() {
        statusObserver = nil
        notifications = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}
