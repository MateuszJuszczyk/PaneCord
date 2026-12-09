import AVFoundation
import Combine
import Observation

@MainActor @Observable
final class VoiceAttachmentPlayback {
    struct Source: Equatable {
        let url: URL
        let mimeType: String

        /// An audio file an embed carries (a direct audio link). Only Discord-hosted URLs play.
        init?(embedAudio media: EmbedMedia) {
            guard let url = [media.proxyURL, media.url].compactMap({ $0 }).first(where: {
                $0.scheme != MediaPipeline.mockScheme && MediaPipeline.allowed($0)
            }) else { return nil }
            self.url = url
            self.mimeType = Self.audioMimeType(for: url)
        }

        private static func audioMimeType(for url: URL) -> String {
            switch url.pathExtension.lowercased() {
            case "mp3": "audio/mpeg"
            case "wav": "audio/wav"
            case "flac": "audio/flac"
            case "m4a", "aac": "audio/mp4"
            case "opus": "audio/opus"
            default: "audio/ogg"
            }
        }

        init?(attachment: Attachment) {
            guard let url = [attachment.url, attachment.proxyURL].compactMap({ $0 }).first(where: {
                $0.scheme != MediaPipeline.mockScheme && MediaPipeline.allowed($0)
            }) else { return nil }
            self.url = url
            let mime = attachment.contentType?.split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            mimeType = mime.flatMap { $0.hasPrefix("audio/") ? $0 : nil } ?? "audio/ogg"
        }
    }

    enum Phase { case idle, loading, playing, paused, failed }

    private(set) var phase: Phase = .idle
    private(set) var duration: Double?
    private(set) var position = 0.0

    private static weak var active: VoiceAttachmentPlayback?
    private let pipeline: MediaPipeline
    @ObservationIgnored private var owner: UUID?
    @ObservationIgnored private var source: Source?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var playbackNotifications: AnyCancellable?
    @ObservationIgnored private lazy var ownership = makeOwnership()

    @ObservationIgnored private var accountEnded: AnyCancellable?

    init(pipeline: MediaPipeline = .shared) {
        self.pipeline = pipeline
        accountEnded = NotificationCenter.default.publisher(for: MediaPipeline.accountDidEnd, object: pipeline)
            .sink { @Sendable [weak self] _ in
                Task { @MainActor in
                    guard let self, self.owner != nil, !self.pipeline.isCurrent(self.owner) else { return }
                    self.stop()
                }
            }
    }

    isolated deinit { detachPlayer() }

    private func makeOwnership() -> PlayerOwnership {
        PlayerOwnership(loader: { [pipeline] url, owner in
            guard let owner else { return nil }
            return await pipeline.playbackLease(for: url, owner: owner)
        }, current: { [pipeline] in pipeline.isCurrent($0) }, teardown: { [weak self] in
            self?.detachPlayer()
        })
    }

    func toggle(_ source: Source) {
        if source == self.source, pipeline.isCurrent(owner) {
            guard let player else { return }
            if phase == .playing {
                player.pause()
                phase = .paused
            } else if phase == .paused {
                player.play()
                phase = .playing
            }
            return
        }

        stop()
        guard let owner = pipeline.sessionID else { phase = .failed; return }
        Self.active?.stop()
        Self.active = self
        self.owner = owner
        self.source = source
        phase = .loading
        ownership.load(source.url, owner: owner) { [weak self] file in
            guard let self else { return }
            guard let file else { fail(); return }
            install(file, mimeType: source.mimeType)
        }
    }

    func seek(to seconds: Double) {
        guard let player, let duration, seconds.isFinite, pipeline.isCurrent(owner) else { return }
        let time = CMTime(seconds: min(max(0, seconds), duration), preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        if owner != nil { ownership.stop() }
        if Self.active === self { Self.active = nil }
        owner = nil
        source = nil
        phase = .idle
        duration = nil
        position = 0
    }

    private func install(_ file: URL, mimeType: String) {
        // The pipeline's leased path has no extension. AVFoundation needs a type hint
        // to open Ogg Opus at that path.
        let asset = AVURLAsset(url: file, options: [
            AVURLAssetOverrideMIMETypeKey: mimeType,
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ])
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        self.player = player
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.player?.currentItem === item else { return }
                guard self.pipeline.isCurrent(self.owner) else { self.stop(); return }
                if item.status == .failed {
                    self.fail()
                } else if item.status == .readyToPlay, self.phase == .loading {
                    self.sampleTime(item)
                    self.phase = .playing
                }
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.player?.currentItem === item else { return }
                guard self.pipeline.isCurrent(self.owner) else { self.stop(); return }
                self.sampleTime(item)
            }
        }
        let center = NotificationCenter.default
        playbackNotifications = center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .merge(with: center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item))
            .sink { @Sendable [weak self, weak item] notification in
                let failed = notification.name == AVPlayerItem.failedToPlayToEndTimeNotification
                Task { @MainActor in
                    guard let self, let item, self.player?.currentItem === item else { return }
                    guard self.pipeline.isCurrent(self.owner) else { self.stop(); return }
                    if failed {
                        self.fail()
                    } else {
                        self.player?.pause()
                        self.phase = .paused
                        self.seek(to: 0)
                    }
                }
            }
        player.play()
    }

    private func sampleTime(_ item: AVPlayerItem) {
        let seconds = item.duration.seconds
        if seconds.isFinite, seconds > 0 { duration = seconds }
        let elapsed = item.currentTime().seconds
        if elapsed.isFinite { position = max(0, min(elapsed, duration ?? elapsed)) }
    }

    private func fail() {
        stop()
        phase = .failed
    }

    private func detachPlayer() {
        statusObserver = nil
        playbackNotifications = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}
