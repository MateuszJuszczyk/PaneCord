import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import PaneCordKit

private enum ScreenSendFailure: Error {
    case transport
}

/// A voice service that records what the screen path handed it.
private actor ScreenSendService: VoiceClientService {
    var state = VoiceSessionState(generation: 7, guild: nil, channel: nil, phase: "idle",
                                  muted: false, deafened: false)
    var frames: [Data] = []
    var selfStreamCalls: [Bool] = []
    private var failSelfStream = false
    private var failFrames = false

    func setFailSelfStream(_ value: Bool) { failSelfStream = value }
    func setFailFrames(_ value: Bool) { failFrames = value }

    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild
        state.channel = channel
        state.phase = "connected"
    }
    func leaveVoice() async {
        state.channel = nil
        state.phase = "idle"
    }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {
        state.muted = muted
        state.deafened = deafened
    }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func submitVideoFrame(generation: UInt64, frame: Data) async throws -> UInt32 {
        if failFrames { throw ScreenSendFailure.transport }
        frames.append(frame)
        return 1
    }
    func setSelfStream(selfStream: Bool) async throws {
        if failSelfStream { throw ScreenSendFailure.transport }
        selfStreamCalls.append(selfStream)
    }
}

@MainActor private final class ScreenSendAudio: VoiceAudioDevice {
    var starts = 0
    var stops = 0
    var deviceError: String?
    func start() throws { starts += 1 }
    func stop() { stops += 1 }
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { deviceError }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

/// A screen that delivers frames on demand, the way the stream's queue would.
@MainActor private final class FakeScreen: ScreenFrameSource {
    var isRunning = false
    var captureSize: (width: Int, height: Int)?
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    private(set) var starts = 0
    private(set) var stops = 0
    /// Whether a start leaves the stream running, so a refused stream can be exercised.
    var startsCapture = true

    func start() async {
        starts += 1
        isRunning = startsCapture
    }

    func stop() {
        stops += 1
        isRunning = false
    }

    func deliver(at timestamp: CMTime) {
        onFrame?(Self.frame, timestamp)
    }

    private static let frame: CVPixelBuffer = {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let buffer else { preconditionFailure("a 16x16 pixel buffer") }
        return buffer
    }()
}

/// An encoder that records the configuration it was started with and emits one encoded frame for
/// each frame it is handed.
private final class FakeScreenEncoder: VideoFrameEncoding, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (VideoEncodedFrame) -> Void)?
    private var running = false
    private var encoded: [CMTime] = []
    private var startCount = 0
    private var stopCount = 0
    private var configuration: VideoEncoderConfiguration?

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    var encodedTimestamps: [CMTime] { lock.lock(); defer { lock.unlock() }; return encoded }
    var startedConfiguration: VideoEncoderConfiguration? {
        lock.lock(); defer { lock.unlock() }; return configuration
    }
    var starts: Int { lock.lock(); defer { lock.unlock() }; return startCount }
    var stops: Int { lock.lock(); defer { lock.unlock() }; return stopCount }

    func attach(_ handler: @escaping @Sendable (VideoEncodedFrame) -> Void) {
        lock.lock(); self.handler = handler; lock.unlock()
    }

    func start(_ configuration: VideoEncoderConfiguration) -> VideoEncoderConfigurationRejection? {
        lock.lock()
        running = true
        startCount += 1
        self.configuration = configuration
        lock.unlock()
        return nil
    }

    func stop() {
        lock.lock(); running = false; stopCount += 1; lock.unlock()
    }

    func encode(_ buffer: CVPixelBuffer, at timestamp: CMTime) {
        lock.lock()
        guard running else { lock.unlock(); return }
        encoded.append(timestamp)
        let handler = self.handler
        lock.unlock()
        handler?(VideoEncodedFrame(data: Data([0x00, 0x00, 0x00, 0x01]),
                                   presentationTime: timestamp,
                                   isKeyframe: true))
    }
}

@Suite @MainActor struct ScreenShareSendTests {
    /// A controller in a connected call, which is the only state the screen path runs in.
    private func connected(service: ScreenSendService,
                           audio: ScreenSendAudio,
                           encoder: FakeScreenEncoder) async throws -> VoiceController {
        let controller = VoiceController(service: service,
                                         permission: { true },
                                         makeAudio: { _ in audio },
                                         makeEncoder: { handler in
                                             encoder.attach(handler)
                                             return encoder
                                         })
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 {
            if audio.starts == 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(audio.starts == 1)
        return controller
    }

    @Test func aCapturedScreenFrameReachesTheServiceOnce() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setScreenEnabled(true, screen: screen)
        #expect(screen.isRunning)
        #expect(encoder.isRunning)
        // The stream is asked for the encoder's size, so a frame is never scaled before encoding.
        #expect(screen.captureSize?.width == VoiceController.screenConfiguration.width)
        #expect(screen.captureSize?.height == VoiceController.screenConfiguration.height)

        screen.deliver(at: CMTime(value: 0, timescale: 600))
        for _ in 0..<200 {
            if await service.frames.count == 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.frames.count == 1)
        #expect(encoder.encodedTimestamps.count == 1)
        controller.stop()
    }

    @Test func aScreenFrameThatArrivesTooSoonIsDropped() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setScreenEnabled(true, screen: screen)

        // Fifteen frames per second is one frame every 40/600 of a second.
        screen.deliver(at: CMTime(value: 0, timescale: 600))
        screen.deliver(at: CMTime(value: 10, timescale: 600))
        for _ in 0..<200 {
            if await service.frames.count == 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(encoder.encodedTimestamps.count == 1)
        #expect(await service.frames.count == 1)
        controller.stop()
    }

    @Test func theScreenConfigurationDiffersFromTheCamera() {
        let screen = VoiceController.screenConfiguration
        let camera = VoiceController.videoConfiguration
        #expect(screen != camera)
        #expect(screen.isValid)
        // A screen is larger, changes less often and is worth more bits than a camera.
        #expect(screen.width > camera.width)
        #expect(screen.height > camera.height)
        #expect(screen.frameRate < camera.frameRate)
        #expect(screen.bitrate > camera.bitrate)
    }

    @Test func thePathEncodesAtTheScreenConfiguration() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setScreenEnabled(true, screen: screen)
        #expect(encoder.startedConfiguration == VoiceController.screenConfiguration)
        controller.stop()
    }

    @Test func thePathRefusesToRunWithoutALiveCall() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        let controller = VoiceController(service: service,
                                         permission: { true },
                                         makeAudio: { _ in audio },
                                         makeEncoder: { handler in
                                             encoder.attach(handler)
                                             return encoder
                                         })

        await controller.setScreenEnabled(true, screen: screen)
        #expect(screen.starts == 0)
        #expect(encoder.starts == 0)
        #expect(await service.selfStreamCalls.isEmpty)
        #expect(controller.error == nil)
    }

    @Test func theFlagIsSetOnStartAndClearedOnStop() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)

        await controller.setScreenEnabled(true, screen: screen)
        #expect(await service.selfStreamCalls == [true])

        controller.stop()
        for _ in 0..<200 {
            if await service.selfStreamCalls.count == 2 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.selfStreamCalls == [true, false])
    }

    @Test func aFailedFlagCallStopsCaptureAndReportsOnce() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        await service.setFailSelfStream(true)
        let controller = try await connected(service: service, audio: audio, encoder: encoder)

        await controller.setScreenEnabled(true, screen: screen)
        #expect(!screen.isRunning)
        #expect(screen.stops == 1)
        #expect(!encoder.isRunning)
        let message = try #require(controller.error)

        // A frame delivered after the failure cannot add a second report.
        screen.deliver(at: CMTime(value: 0, timescale: 600))
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.error == message)
        #expect(await service.frames.isEmpty)
        controller.stop()
    }

    @Test func aFailedSendStopsThePathAndReportsOnce() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        await service.setFailFrames(true)
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setScreenEnabled(true, screen: screen)

        screen.deliver(at: CMTime(value: 0, timescale: 600))
        for _ in 0..<200 {
            if controller.error != nil { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let message = try #require(controller.error)
        #expect(!screen.isRunning)
        #expect(!encoder.isRunning)

        screen.deliver(at: CMTime(value: 40, timescale: 600))
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.error == message)
        controller.stop()
    }

    @Test func thePathStopsWithTheCall() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setScreenEnabled(true, screen: screen)
        #expect(screen.isRunning)

        controller.stop()
        #expect(!controller.isActive)
        #expect(!screen.isRunning)
        #expect(screen.stops == 1)
        #expect(!encoder.isRunning)
        #expect(encoder.stops == 1)
    }

    @Test func theMockRecordsTheStreamFlag() async throws {
        let mock = MockDiscordClient()
        await mock.mockSetSelfStream(true)
        #expect(await mock.mockSelfStream)
        await mock.mockSetSelfStream(false)
        #expect(await mock.mockSelfStream == false)
    }
}
