import AVFoundation
import CoreAudio
import Foundation
import Observation
import PaneCordCore

/// Encoded Ogg Opus voice message ready to preview or send.
public struct VoiceMessageRecording: Equatable, Sendable {
    public let oggData: Data
    public let durationSecs: Double
    public let waveform: [UInt8]
    public let waveformBase64: String

    public init(oggData: Data, durationSecs: Double, waveform: [UInt8], waveformBase64: String) {
        self.oggData = oggData
        self.durationSecs = durationSecs
        self.waveform = waveform
        self.waveformBase64 = waveformBase64
    }
}

/// Abstract audio capture session so offline tests never open a physical microphone.
protocol VoiceMessageCaptureSession: AnyObject {
    var isCapturing: Bool { get }
    func stop()
}

private final class LiveVoiceMessageCaptureSession: VoiceMessageCaptureSession {
    private let engine: VoiceAudioEngine
    private let device: AudioDeviceID
    private let inputUID: String?

    init(onSamples: @escaping @Sendable ([Int16]) -> Void) throws {
        let engine = VoiceAudioEngine(onCapture: onSamples)
        let uid = VoiceDeviceSettings.load().inputUID
        let device = try engine.startCapture(inputUID: uid)
        self.engine = engine
        self.device = device
        self.inputUID = uid
    }

    var isCapturing: Bool {
        guard engine.isCapturing(on: device) else { return false }
        if inputUID == nil, CoreAudioDevices.defaultDeviceID(kAudioHardwarePropertyDefaultInputDevice) != device {
            return false
        }
        return true
    }

    func stop() {
        engine.stop()
    }
}

/// Lock-protected PCM accumulator shared between the audio capture thread and the main actor.
private final class VoicePCMBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Int16] = []
    private let maxSamples: Int

    init(maxSamples: Int) {
        self.maxSamples = max(1, maxSamples)
    }

    struct AppendResult: Sendable {
        let count: Int
        let hitLimit: Bool
        let peakLevel: CGFloat
    }

    func append(_ mono: [Int16]) -> AppendResult {
        lock.lock(); defer { lock.unlock() }
        let remaining = max(0, maxSamples - samples.count)
        let take = min(remaining, mono.count)
        if take > 0 {
            samples.append(contentsOf: mono[..<take])
        }
        var sumSq = 0.0
        for i in 0..<take {
            let v = Double(mono[i]) / 32768.0
            sumSq += v * v
        }
        let rms = take > 0 ? (sumSq / Double(take)).squareRoot() : 0.0
        let level = CGFloat(min(1.0, max(0.0, rms * 2.5)))
        return AppendResult(count: samples.count, hitLimit: samples.count >= maxSamples, peakLevel: level)
    }

    func drain() -> [Int16] {
        lock.lock(); defer { lock.unlock() }
        let out = samples
        samples.removeAll(keepingCapacity: false)
        return out
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        samples.removeAll(keepingCapacity: false)
    }
}

/// Records mono PCM into Ogg Opus (via the bundled libopus in `PaneCordCore`), computes
/// duration and base64 waveform, enforces a maximum duration, and manages local preview.
@MainActor @Observable
final class VoiceMessageRecorder {
    enum State: Equatable {
        case idle
        case requestingPermission
        case recording
        case encoding
        case preview(VoiceMessageRecording)
        case permissionDenied
        case failed(String)
    }

    nonisolated static let defaultSampleRate: UInt32 = 48_000
    nonisolated static let defaultMaxDuration: TimeInterval = 300.0
    nonisolated static let maxLiveBars = 48
    nonisolated static let waveformBucketCount = 256

    private(set) var state: State = .idle
    private(set) var elapsedSeconds: Double = 0
    private(set) var liveLevels: [CGFloat] = []
    private(set) var reachedMaxDuration = false
    private(set) var previewPosition: Double = 0
    private(set) var isPreviewPlaying = false

    let maxDuration: TimeInterval
    let sampleRate: UInt32

    var isIdle: Bool { state == .idle }

    @ObservationIgnored private let requestPermission: @MainActor () async -> Bool
    @ObservationIgnored private let startCapture: (@escaping @Sendable ([Int16]) -> Void) throws -> any VoiceMessageCaptureSession
    @ObservationIgnored private let encodePCM: @Sendable ([Int16], UInt32) throws -> VoiceMessageRecording
    @ObservationIgnored private var session: (any VoiceMessageCaptureSession)?
    @ObservationIgnored private var buffer: VoicePCMBuffer?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var encodeTask: Task<Void, Never>?
    @ObservationIgnored private var permissionTask: Task<Void, Never>?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var previewFileURL: URL?
    @ObservationIgnored private var previewPlayer: AVPlayer?
    @ObservationIgnored private var previewTimeObserver: Any?
    @ObservationIgnored private var previewEndObserver: NSObjectProtocol?

    init(
        maxDuration: TimeInterval = VoiceMessageRecorder.defaultMaxDuration,
        sampleRate: UInt32 = VoiceMessageRecorder.defaultSampleRate,
        requestPermission: @escaping @MainActor () async -> Bool = {
            await AVCaptureDevice.requestAccess(for: .audio)
        },
        startCapture: @escaping (@escaping @Sendable ([Int16]) -> Void) throws -> any VoiceMessageCaptureSession = { onSamples in
            try LiveVoiceMessageCaptureSession(onSamples: onSamples)
        },
        encodePCM: @escaping @Sendable ([Int16], UInt32) throws -> VoiceMessageRecording = { pcm, rate in
            try VoiceMessageRecorder.defaultEncode(pcm: pcm, sampleRate: rate)
        }
    ) {
        self.maxDuration = max(0.05, min(300.0, maxDuration))
        self.sampleRate = sampleRate
        self.requestPermission = requestPermission
        self.startCapture = startCapture
        self.encodePCM = encodePCM
    }

    isolated deinit {
        stopCaptureAndTasks()
        cleanupPreview()
    }

    /// Encode mono `i16` PCM into Ogg Opus using the existing bundled `libopus` via `PaneCordCore`.
    nonisolated static func defaultEncode(pcm: [Int16], sampleRate: UInt32) throws -> VoiceMessageRecording {
        let encoded = try encodeVoiceMessagePcm(pcm: pcm, sampleRate: sampleRate)
        let waveform = Data(base64Encoded: encoded.waveformBase64).map { Array($0) } ?? []
        return VoiceMessageRecording(
            oggData: Data(encoded.oggBytes),
            durationSecs: encoded.durationSecs,
            waveform: waveform,
            waveformBase64: encoded.waveformBase64
        )
    }

    /// Downmix interleaved stereo `Int16` samples to mono.
    nonisolated static func downmixStereoToMono(_ stereo: [Int16]) -> [Int16] {
        let pairs = stereo.count / 2
        guard pairs > 0 else { return [] }
        var mono = [Int16]()
        mono.reserveCapacity(pairs)
        for i in 0..<pairs {
            let sum = Int32(stereo[i * 2]) + Int32(stereo[i * 2 + 1])
            mono.append(Int16(sum / 2))
        }
        return mono
    }

    /// Compute normalized RMS waveform buckets (`0...255`, at most 256).
    nonisolated static func computeWaveform(samples: [Int16], bucketCount: Int = waveformBucketCount) -> [UInt8] {
        guard !samples.isEmpty, bucketCount > 0 else { return [] }
        let buckets = min(waveformBucketCount, min(bucketCount, samples.count))
        var rms = [Double]()
        rms.reserveCapacity(buckets)
        var peak = 0.0
        for i in 0..<buckets {
            let start = i * samples.count / buckets
            let end = min(samples.count, max(start + 1, (i + 1) * samples.count / buckets))
            var sumSq = 0.0
            for j in start..<end {
                let normalized = Double(samples[j]) / 32768.0
                sumSq += normalized * normalized
            }
            let value = (sumSq / Double(end - start)).squareRoot()
            if value > peak { peak = value }
            rms.append(value)
        }
        guard peak > .ulpOfOne else { return Array(repeating: 0, count: buckets) }
        return rms.map { UInt8(min(255.0, max(0.0, ($0 / peak * 255.0).rounded()))) }
    }

    nonisolated static func encodeWaveformBase64(samples: [Int16], bucketCount: Int = waveformBucketCount) -> String {
        Data(computeWaveform(samples: samples, bucketCount: bucketCount)).base64EncodedString()
    }

    /// Request microphone access and begin recording.
    func start() {
        switch state {
        case .idle, .permissionDenied, .failed:
            break
        case .requestingPermission, .recording, .encoding, .preview:
            return
        }
        cleanupPreview()
        resetMetrics()
        generation &+= 1
        let token = generation
        state = .requestingPermission

        permissionTask = Task { [weak self, requestPermission] in
            let granted = await requestPermission()
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.permissionTask = nil
            guard granted else {
                self.state = .permissionDenied
                return
            }
            self.beginCapture(token: token)
        }
    }

    private func beginCapture(token: UInt64) {
        let maxSamples = max(1, Int((maxDuration * Double(sampleRate)).rounded()))
        let buffer = VoicePCMBuffer(maxSamples: maxSamples)
        self.buffer = buffer
        do {
            let capture = try startCapture { [weak self, weak buffer] stereo in
                guard let buffer else { return }
                let mono = VoiceMessageRecorder.downmixStereoToMono(stereo)
                guard !mono.isEmpty else { return }
                let result = buffer.append(mono)
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token, self.state == .recording else { return }
                    self.recordProgress(sampleCount: result.count, level: result.peakLevel, hitLimit: result.hitLimit)
                }
            }
            self.session = capture
            self.state = .recording
            self.monitorTask?.cancel()
            self.monitorTask = Task { [weak self, weak capture] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, let self, let capture,
                          self.generation == token, self.state == .recording else { return }
                    if !capture.isCapturing {
                        self.stopAndPreparePreview()
                        return
                    }
                }
            }
        } catch {
            buffer.clear()
            self.buffer = nil
            self.state = .failed(LocalizedString.string("chat.voiceMessage.recordFailed"))
        }
    }

    /// Inject mono PCM directly (used by offline tests without opening a microphone).
    func appendMonoPCM(_ samples: [Int16]) {
        if case .idle = state {
            let maxSamples = max(1, Int((maxDuration * Double(sampleRate)).rounded()))
            buffer = VoicePCMBuffer(maxSamples: maxSamples)
            resetMetrics()
            generation &+= 1
            state = .recording
        }
        guard state == .recording, let buffer, !samples.isEmpty else { return }
        let result = buffer.append(samples)
        recordProgress(sampleCount: result.count, level: result.peakLevel, hitLimit: result.hitLimit)
    }

    private func recordProgress(sampleCount: Int, level: CGFloat, hitLimit: Bool) {
        elapsedSeconds = Double(sampleCount) / Double(sampleRate)
        liveLevels.append(max(0.08, level))
        if liveLevels.count > Self.maxLiveBars {
            liveLevels.removeFirst(liveLevels.count - Self.maxLiveBars)
        }
        if hitLimit {
            reachedMaxDuration = true
            stopAndPreparePreview()
        }
    }

    /// Stop recording and encode the captured PCM into an Ogg Opus preview.
    func stopAndPreparePreview() {
        guard state == .recording else { return }
        monitorTask?.cancel()
        monitorTask = nil
        session?.stop()
        session = nil
        let samples = buffer?.drain() ?? []
        buffer = nil

        guard !samples.isEmpty else {
            resetMetrics()
            state = .failed(LocalizedString.string("chat.voiceMessage.emptyRecording"))
            return
        }

        generation &+= 1
        let token = generation
        let rate = sampleRate
        let encoder = encodePCM
        state = .encoding

        encodeTask = Task { [weak self] in
            let outcome: Result<VoiceMessageRecording, Error> = await Task.detached(priority: .userInitiated) {
                Result { try encoder(samples, rate) }
            }.value
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.encodeTask = nil
            switch outcome {
            case .success(let recording):
                self.elapsedSeconds = recording.durationSecs
                self.previewPosition = 0
                self.isPreviewPlaying = false
                self.state = .preview(recording)
            case .failure:
                self.state = .failed(LocalizedString.string("chat.voiceMessage.encodeFailed"))
            }
        }
    }

    /// Preserve an active recording as a preview and cancel a pending permission prompt
    /// when the composer is temporarily hidden or disabled (editing or viewing older context).
    func stopForInterruption() {
        switch state {
        case .recording:
            stopAndPreparePreview()
        case .requestingPermission:
            cancel()
        default:
            break
        }
    }

    /// Cancel recording, encoding, preview, or error state and release all resources.
    func cancel() {
        generation &+= 1
        stopCaptureAndTasks()
        cleanupPreview()
        resetMetrics()
        state = .idle
    }

    /// Return the encoded recording for upload and reset the recorder to `.idle`.
    func consumeForSend() -> VoiceMessageRecording? {
        guard case .preview(let recording) = state else { return nil }
        generation &+= 1
        stopCaptureAndTasks()
        cleanupPreview()
        resetMetrics()
        state = .idle
        return recording
    }

    /// Toggle local playback of the recorded Ogg Opus preview.
    func togglePreviewPlayback() {
        guard case .preview(let recording) = state else { return }
        if isPreviewPlaying {
            previewPlayer?.pause()
            isPreviewPlaying = false
            return
        }
        if let player = previewPlayer {
            if previewPosition >= max(0, recording.durationSecs - 0.05) {
                player.seek(to: .zero)
                previewPosition = 0
            }
            player.play()
            isPreviewPlaying = true
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("panecord-voice-\(UUID().uuidString).ogg")
        do {
            try recording.oggData.write(to: url, options: .atomic)
            previewFileURL = url
            let asset = AVURLAsset(url: url, options: [
                AVURLAssetOverrideMIMETypeKey: "audio/ogg; codecs=opus",
                AVURLAssetPreferPreciseDurationAndTimingKey: true,
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
            let item = AVPlayerItem(asset: asset)
            let player = AVPlayer(playerItem: item)
            previewPlayer = player
            previewTimeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(value: 1, timescale: 20),
                queue: .main
            ) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.previewPlayer?.currentItem === item else { return }
                    let secs = item.currentTime().seconds
                    if secs.isFinite {
                        self.previewPosition = max(0, min(secs, recording.durationSecs))
                    }
                }
            }
            previewEndObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.previewPlayer?.currentItem === item else { return }
                    self.isPreviewPlaying = false
                    self.previewPosition = 0
                    self.previewPlayer?.seek(to: .zero)
                }
            }
            player.play()
            isPreviewPlaying = true
        } catch {
            cleanupPreview()
        }
    }

    private func stopCaptureAndTasks() {
        permissionTask?.cancel()
        permissionTask = nil
        monitorTask?.cancel()
        monitorTask = nil
        encodeTask?.cancel()
        encodeTask = nil
        session?.stop()
        session = nil
        buffer?.clear()
        buffer = nil
    }

    private func cleanupPreview() {
        if let previewTimeObserver {
            previewPlayer?.removeTimeObserver(previewTimeObserver)
        }
        previewTimeObserver = nil
        if let previewEndObserver {
            NotificationCenter.default.removeObserver(previewEndObserver)
        }
        previewEndObserver = nil
        previewPlayer?.pause()
        previewPlayer?.replaceCurrentItem(with: nil)
        previewPlayer = nil
        if let previewFileURL {
            try? FileManager.default.removeItem(at: previewFileURL)
        }
        previewFileURL = nil
        previewPosition = 0
        isPreviewPlaying = false
    }

    private func resetMetrics() {
        elapsedSeconds = 0
        liveLevels = []
        reachedMaxDuration = false
    }

    static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(exactly: seconds.rounded(.down)) ?? 0)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}
