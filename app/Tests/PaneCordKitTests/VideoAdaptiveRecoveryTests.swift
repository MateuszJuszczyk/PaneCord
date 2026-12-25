import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import PaneCordKit

private actor RecoveryService: VoiceClientService {
    var state = VoiceSessionState(generation: 7, guild: nil, channel: nil, phase: "idle",
                                  muted: false, deafened: false)
    var keyframeRequests: [UInt64] = []

    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild
        state.channel = channel
        state.phase = "connected"
    }
    func leaveVoice() async { state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {}
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func receiveVideoFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] { [] }
    func requestVideoKeyframe(generation: UInt64, user: UInt64, screen: Bool) async {
        keyframeRequests.append(user)
    }
}

@MainActor private final class RecoveryAudio: VoiceAudioDevice {
    var starts = 0
    var deviceError: String?
    func start() throws { starts += 1 }
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { nil }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

private final class UndecodableStream: VideoFrameDecoding, @unchecked Sendable {
    var isRunning: Bool { true }
    func decode(_ data: Data, at timestamp: CMTime, codec: VideoCodec) -> CVPixelBuffer? { nil }
    func stop() {}
}

private func pixelBuffer() -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer)
    return buffer!
}

@MainActor private final class RecoverySource: VideoFrameSource {
    var isRunning = false
    var preset: AVCaptureSession.Preset = .high
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    func start(whileAllowed: @MainActor () -> Bool) async { await start() }
    func start() async { isRunning = true }
    func stop() { isRunning = false }
}

private final class RecordingEncoder: VideoFrameEncoding, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedBitrates: [Int] = []
    private var recordedKeyframes = 0
    var handler: (@Sendable (VideoEncodedFrame) -> Void)?
    var bitrates: [Int] { lock.withLock { recordedBitrates } }
    var keyframes: Int { lock.withLock { recordedKeyframes } }
    var isRunning: Bool { true }
    func start(_ configuration: VideoEncoderConfiguration) -> VideoEncoderConfigurationRejection? { nil }
    func stop() {}
    func encode(_ buffer: CVPixelBuffer, at timestamp: CMTime) {
        handler?(VideoEncodedFrame(data: Data([0, 0, 0, 1]), presentationTime: timestamp, isKeyframe: false))
    }
    func requestKeyframe() { lock.withLock { recordedKeyframes += 1 } }
    func updateBitrate(_ bitrate: Int) { lock.withLock { recordedBitrates.append(bitrate) } }
}

/// Hands out one scripted instruction per sent frame.
private actor ControlScript {
    private var controls: [VideoSendControl]
    private(set) var reads = 0
    init(_ controls: [VideoSendControl]) { self.controls = controls }
    func next() -> VideoSendControl? {
        reads += 1
        return controls.isEmpty ? nil : controls.removeFirst()
    }
}

@Suite @MainActor struct VideoAdaptiveRecoveryTests {
    @Test func theSendPathLowersAndRestoresTheBitrateAndForcesAKeyframe() async throws {
        let encoder = RecordingEncoder()
        let source = RecoverySource()
        let script = ControlScript([
            VideoSendControl(bitrate: 1_000_000, keyframe: false),
            VideoSendControl(bitrate: 1_000_000, keyframe: true),
            VideoSendControl(bitrate: 9_000_000, keyframe: false),
        ])
        let configuration = VideoEncoderConfiguration(width: 640, height: 360, frameRate: 30,
                                                      bitrate: 2_000_000, keyframeInterval: 60)
        let path = VideoSendPath(profile: .init(configuration: configuration, encoderFailure: "",
                                                captureFailure: "", flagFailure: "", sendFailure: ""),
                                 makeEncoder: { handler in
                                     encoder.handler = handler
                                     return encoder
                                 })
        await path.start(source: source, generation: 7, whileAllowed: { true },
                         send: { _, _ in 1 }, flag: { _ in },
                         control: { _ in await script.next() })
        defer { path.stop() }
        for index in 0..<3 {
            source.onFrame?(pixelBuffer(), CMTime(value: CMTimeValue(index), timescale: 10))
            for _ in 0..<500 where await script.reads <= index {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        for _ in 0..<500 where encoder.bitrates.count < 2 {
            try await Task.sleep(for: .milliseconds(2))
        }
        // Down on loss, then back up, but never above the configured bitrate.
        #expect(encoder.bitrates == [1_000_000, 2_000_000])
        // One for the announced stream, one for the receiver that asked.
        #expect(encoder.keyframes == 2)
    }

    @Test func aRunningEncoderTakesANewBitrateWithoutANewSession() {
        let queue = DispatchQueue(label: "VideoAdaptiveRecoveryTests.encode")
        let encoder = VideoEncoder(queue: queue, onFrame: { _ in })
        let rejection = encoder.start(VideoEncoderConfiguration(width: 640, height: 360, frameRate: 30,
                                                                bitrate: 2_000_000, keyframeInterval: 60))
        #expect(rejection == nil)
        defer { encoder.stop() }
        #expect(encoder.currentBitrate == 2_000_000)
        encoder.updateBitrate(500_000)
        queue.sync {}
        #expect(encoder.currentBitrate == 500_000 && encoder.isRunning)
        encoder.updateBitrate(0)
        queue.sync {}
        #expect(encoder.currentBitrate == 500_000)
    }

    @Test func aFrameThatCannotBeDecodedAsksItsSenderForAKeyframe() async throws {
        let service = RecoveryService(), audio = RecoveryAudio()
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio },
                                         makeDecoder: { UndecodableStream() })
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<500 where audio.starts == 0 {
            try await Task.sleep(for: .milliseconds(2))
        }
        defer { controller.stop() }
        await controller.applyVideoFrames([VoiceRemoteVideoFrame(generation: 7, userId: 42, timestamp: 3_000,
                                                                 data: Data([1]))])
        #expect(await service.keyframeRequests == [42])
    }

    @Test func dataInACodecTheDecoderCannotReadLeavesItRunning() {
        let decoder = VideoDecoder()
        // An AV1 temporal unit has no Annex-B start code.
        #expect(decoder.decode(Data([0x12, 0x00, 0x0a, 0x0b]), at: .zero, codec: .h264) == nil)
        if case .failed = decoder.state { Issue.record("an unreadable frame failed the decoder") }
    }
}
