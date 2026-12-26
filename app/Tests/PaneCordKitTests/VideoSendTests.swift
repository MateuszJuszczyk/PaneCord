import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import Testing
@testable import PaneCordKit

private enum VideoSendFailure: Error {
    case transport
}

/// A voice service that records what the video path handed it.
private actor VideoSendService: VoiceClientService {
    var state = VoiceSessionState(generation: 7, guild: nil, channel: nil, phase: "idle",
                                  muted: false, deafened: false, videoGrant: 0, canSendCamera: true)
    var frames: [Data] = []
    var selfVideoCalls: [Bool] = []
    private var failSelfVideo = false
    private var failFrames = false
    private var packetCount: UInt32 = 1
    func setPacketCount(_ count: UInt32) { packetCount = count }
    func setVideoGrant(_ value: UInt64?) {
        liveGrant.withLock { $0 = value }
        state.videoGrant = value
    }
    func setReady(_ ready: Bool) { state.canSendCamera = ready }

    func setFailSelfVideo(_ value: Bool) { failSelfVideo = value }
    func setFailFrames(_ value: Bool) { failFrames = value }
    func setGeneration(_ value: UInt64) { state.generation = value }
    /// When set, the next self-video flag suspends until released.
    private var holdNextFlag = false
    private var heldFlag: CheckedContinuation<Void, Never>?
    var hasHeldFlag: Bool { heldFlag != nil }
    func holdNextFlagCall() { holdNextFlag = true }
    func releaseHeldFlag() {
        heldFlag?.resume()
        heldFlag = nil
    }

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
    private let liveGrant = Mutex<UInt64?>(0)
    nonisolated func invalidateBeforeNextPoll() { liveGrant.withLock { $0 = nil } }
    nonisolated func canPublishVideo(generation: UInt64, videoGrant: UInt64) -> Bool {
        liveGrant.withLock { $0 == videoGrant }
    }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func submitVideoFrame(generation: UInt64, videoGrant: UInt64, frame: Data) async throws -> UInt32 {
        guard videoGrant == state.videoGrant else { throw VideoSendFailure.transport }
        if failFrames { throw VideoSendFailure.transport }
        frames.append(frame)
        return packetCount
    }
    func setSelfVideo(generation: UInt64, videoGrant: UInt64, selfVideo: Bool) async throws {
        if failSelfVideo { throw VideoSendFailure.transport }
        if holdNextFlag {
            holdNextFlag = false
            await withCheckedContinuation { (held: CheckedContinuation<Void, Never>) in
                heldFlag = held
            }
        }
        selfVideoCalls.append(selfVideo)
    }
}

@MainActor private final class VideoSendAudio: VoiceAudioDevice {
    var microphoneRevoked = false
    var captureAllowed = false
    func setCaptureAllowed(_ allowed: Bool) { captureAllowed = allowed }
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

/// A camera that delivers frames on demand, the way the capture queue would.
@MainActor private final class FakeCamera: VideoFrameSource {
    var cameraRevoked = false
    var isRunning = false
    var preset: AVCaptureSession.Preset = .high
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    private(set) var starts = 0
    private(set) var stops = 0
    /// Whether a start leaves the camera running, so a refused camera can be exercised.
    var startsCapture = true

    var beforeOpening: (() -> Void)?
    func start(whileAllowed: @MainActor () -> Bool) async {
        beforeOpening?()
        guard whileAllowed() else { return }
        await start()
    }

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

/// An encoder that records the frames it was handed and emits one encoded frame for each.
private final class FakeVideoEncoder: VideoFrameEncoding, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (VideoEncodedFrame) -> Void)?
    private var running = false
    private var encoded: [CMTime] = []
    private var startCount = 0
    private var stopCount = 0

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    var encodedTimestamps: [CMTime] { lock.lock(); defer { lock.unlock() }; return encoded }
    var starts: Int { lock.lock(); defer { lock.unlock() }; return startCount }
    var stops: Int { lock.lock(); defer { lock.unlock() }; return stopCount }

    func attach(_ handler: @escaping @Sendable (VideoEncodedFrame) -> Void) {
        lock.lock(); self.handler = handler; lock.unlock()
    }

    func start(_ configuration: VideoEncoderConfiguration) -> VideoEncoderConfigurationRejection? {
        lock.lock(); running = true; startCount += 1; lock.unlock()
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

@Suite @MainActor struct VideoSendTests {
    /// A controller in a connected call, which is the only state the video path runs in.
    private func connected(service: VideoSendService,
                           audio: VideoSendAudio,
                           encoder: FakeVideoEncoder) async throws -> VoiceController {
        let controller = VoiceController(service: service,
                                         permission: { true },
                                         makeAudio: { _ in audio },
                                         makeEncoder: { handler in
                                             encoder.attach(handler)
                                             return encoder
                                         },
                                         makeDeviceObserver: { _ in VideoTestDeviceObserver() },
                                         defaults: UserDefaults(suiteName: UUID().uuidString)!)
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 {
            if audio.starts == 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(audio.starts == 1)
        return controller
    }

    @Test func sleepStopsBothDevicesAndWakeOnlyRestartsCallAudio() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let controller = try await connected(service: service, audio: audio, encoder: FakeVideoEncoder())
        defer { controller.stop() }
        await controller.setCameraEnabled(true, camera: camera)
        try #require(camera.isRunning && audio.captureAllowed)
        controller.setSleeping(true)
        #expect(!camera.isRunning && audio.stops == 1)
        #expect(!controller.canPreview && controller.videoAccess == nil)
        try await Task.sleep(for: .milliseconds(450))
        #expect(audio.starts == 1)
        controller.setSleeping(false)
        for _ in 0..<400 where audio.starts == 1 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(audio.starts == 2 && controller.isActive)
        #expect(!camera.isRunning && camera.starts == 1)
    }

    @Test(arguments: [true, false])
    func revokedSystemPermissionsStopCaptureAndKeepPlayback(preview: Bool) async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let controller = try await connected(service: service, audio: audio, encoder: FakeVideoEncoder())
        defer { controller.stop() }
        if preview {
            controller.togglePreview(camera, for: .camera)
            for _ in 0..<200 where !camera.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        } else {
            await controller.setCameraEnabled(true, camera: camera)
        }
        try #require(camera.isRunning && audio.captureAllowed)
        camera.cameraRevoked = true
        audio.microphoneRevoked = true
        for _ in 0..<400 where camera.isRunning || audio.captureAllowed {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!camera.isRunning && !controller.isSendingCamera)
        #expect(!audio.captureAllowed && controller.microphonePermissionDenied)
        #expect(controller.isActive && !controller.canToggleMute && audio.stops == 0)
        audio.microphoneRevoked = false
        controller.reapplyDeviceSettings(hotPlug: true)
        #expect(!audio.captureAllowed)
    }

    @Test func cameraStartupFailureReleasesTheSourceAndEncoder() async throws {
        let audio = VideoSendAudio(), camera = FakeCamera(), encoder = FakeVideoEncoder()
        let controller = try await connected(service: VideoSendService(), audio: audio, encoder: encoder)
        defer { controller.stop() }
        camera.startsCapture = false
        await controller.setCameraEnabled(true, camera: camera)
        #expect(camera.starts == 1 && camera.stops == 1 && camera.onFrame == nil)
        #expect(!encoder.isRunning && !controller.isSendingCamera)
        #expect(controller.isActive && audio.stops == 0)
    }

    @Test func remoteDisconnectStopsBothDevices() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let controller = try await connected(service: service, audio: audio, encoder: FakeVideoEncoder())
        defer { controller.stop() }
        await controller.setCameraEnabled(true, camera: camera)
        try #require(camera.isRunning)
        await service.leaveVoice()
        for _ in 0..<400 where controller.isActive { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!controller.isActive && audio.stops == 1 && !camera.isRunning)
    }

    @Test func disconnectedPublishingCameraNeverFallsBackDuringStartupOrAfterFirstFrame() {
        for phase in [CameraCaptureState.starting, .running] {
            #expect(CameraCapture.disconnectAction(state: phase, publishing: true,
                                                   currentID: "A", disconnectedID: "A") == .stop)
            #expect(CameraCapture.disconnectAction(state: phase, publishing: true,
                                                   currentID: "B", disconnectedID: "A") == .ignore)
        }
        #expect(CameraCapture.disconnectAction(state: .idle, publishing: true,
                                               currentID: "A", disconnectedID: "A") == .ignore)
        #expect(CameraCapture.disconnectAction(state: .running, publishing: false,
                                               currentID: "A", disconnectedID: "A") == .switchPreview)
    }

    @Test func losingVideoPermissionWhileAwaitingTheCameraPromptPreventsOpening() async throws {
        let service = VideoSendService(), camera = FakeCamera()
        let controller = try await connected(service: service, audio: VideoSendAudio(), encoder: FakeVideoEncoder())
        defer { controller.stop() }
        camera.beforeOpening = { service.invalidateBeforeNextPoll() }
        await controller.setCameraEnabled(true, camera: camera)
        #expect(controller.canSendCamera) // Swift still has the previous poll.
        #expect(camera.starts == 0 && !controller.isSendingCamera)
        #expect(controller.error == nil)
        #expect(await service.selfVideoCalls.isEmpty)
    }

    @Test func renewedVideoGrantRetiresTheOldCameraWithoutRestartingIt() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let controller = try await connected(service: service, audio: audio, encoder: FakeVideoEncoder())
        defer { controller.stop() }
        let old = try #require(controller.videoAccess)
        await controller.setCameraEnabled(true, camera: camera)
        #expect(camera.isRunning)
        await service.setVideoGrant(1) // Revocation and renewal both happened between polls.
        for _ in 0..<400 where controller.videoAccess == old {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!controller.mayPublish(old))
        #expect(!camera.isRunning && camera.starts == 1)
        #expect(controller.canSendCamera && audio.stops == 0)
        camera.deliver(at: .zero)
        #expect(await service.frames.isEmpty)
        await controller.setCameraEnabled(true, camera: camera)
        #expect(camera.isRunning && camera.starts == 2)
        camera.deliver(at: .zero)
        for _ in 0..<200 where await service.frames.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await service.frames.count == 1)
        await service.setVideoGrant(nil)
        for _ in 0..<400 where controller.canSendCamera {
            try await Task.sleep(for: .milliseconds(5))
        }
        await controller.setCameraEnabled(true, camera: camera)
        #expect(!camera.isRunning && camera.starts == 2)
        #expect(controller.accessNotice != nil && controller.isActive)
    }

    @Test func aCapturedFrameReachesTheServiceOnce() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setCameraEnabled(true, camera: camera)
        #expect(camera.isRunning)
        #expect(encoder.isRunning)

        camera.deliver(at: CMTime(value: 0, timescale: 600))
        for _ in 0..<200 {
            if await service.frames.count == 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.frames.count == 1)
        #expect(encoder.encodedTimestamps.count == 1)
        controller.stop()
    }

    @Test func aFrameThatArrivesTooSoonIsDropped() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setCameraEnabled(true, camera: camera)

        // Thirty frames per second is one frame every 20/600 of a second.
        camera.deliver(at: CMTime(value: 0, timescale: 600))
        camera.deliver(at: CMTime(value: 10, timescale: 600))
        for _ in 0..<200 {
            if await service.frames.count == 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(encoder.encodedTimestamps.count == 1)
        #expect(await service.frames.count == 1)
        controller.stop()
    }

    @Test func thePathRefusesToRunWithoutALiveCall() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        let controller = VoiceController(service: service,
                                         permission: { true },
                                         makeAudio: { _ in audio },
                                         makeEncoder: { handler in
                                             encoder.attach(handler)
                                             return encoder
                                         },
                                         makeDeviceObserver: { _ in VideoTestDeviceObserver() },
                                         defaults: UserDefaults(suiteName: UUID().uuidString)!)

        await controller.setCameraEnabled(true, camera: camera)
        #expect(camera.starts == 0)
        #expect(encoder.starts == 0)
        #expect(await service.selfVideoCalls.isEmpty)
        #expect(controller.error == nil)
    }

    @Test func connectedCallRequiresItsOwnMediaTransport() async throws {
        let service = VideoSendService(), camera = FakeCamera()
        await service.setReady(false)
        let encoder = FakeVideoEncoder()
        let controller = try await connected(service: service, audio: VideoSendAudio(), encoder: encoder)
        defer { controller.stop() }
        await controller.setCameraEnabled(true, camera: camera)
        #expect(camera.starts == 0)
        #expect(!encoder.isRunning)
        #expect(await service.selfVideoCalls.isEmpty)
    }

    @Test func theFlagFollowsTheFirstDeliveredFrameAndClearsOnStop() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)

        await controller.setCameraEnabled(true, camera: camera)
        #expect(await service.selfVideoCalls.isEmpty)
        await service.setPacketCount(0)
        camera.deliver(at: .zero)
        for _ in 0..<200 where await service.frames.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.frames.count == 1)
        #expect(await service.selfVideoCalls.isEmpty)
        await service.setPacketCount(1)
        camera.deliver(at: CMTime(value: 40, timescale: 600))
        for _ in 0..<200 where await service.selfVideoCalls.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.selfVideoCalls == [true])

        controller.stop()
        for _ in 0..<200 {
            if await service.selfVideoCalls.count == 2 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.selfVideoCalls == [true, false])
    }

    @Test func aFailedFlagCallStopsCaptureAndReportsOnce() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        await service.setFailSelfVideo(true)
        let controller = try await connected(service: service, audio: audio, encoder: encoder)

        await controller.setCameraEnabled(true, camera: camera)
        camera.deliver(at: .zero)
        for _ in 0..<200 where controller.error == nil {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(!camera.isRunning)
        #expect(camera.stops == 1)
        #expect(!encoder.isRunning)
        let message = try #require(controller.error)

        // A frame delivered after the failure cannot add a second report.
        camera.deliver(at: CMTime(value: 0, timescale: 600))
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.error == message)
        #expect(await service.frames.count == 1)
        controller.stop()
    }

    @Test func aFailedSendStopsThePathAndReportsOnce() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        await service.setFailFrames(true)
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setCameraEnabled(true, camera: camera)

        camera.deliver(at: CMTime(value: 0, timescale: 600))
        for _ in 0..<200 {
            if controller.error != nil { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let message = try #require(controller.error)
        #expect(!camera.isRunning)
        #expect(!encoder.isRunning)

        camera.deliver(at: CMTime(value: 40, timescale: 600))
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.error == message)
        controller.stop()
    }

    @Test func thePathStopsWithTheCall() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setCameraEnabled(true, camera: camera)
        #expect(camera.isRunning)

        controller.stop()
        #expect(!controller.isActive)
        #expect(!camera.isRunning)
        #expect(camera.stops == 1)
        #expect(!encoder.isRunning)
        #expect(encoder.stops == 1)
    }

    @Test func aLateFirstFrameAfterStopNeverReachesTheEncoderOrTheService() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        defer { controller.stop() }
        await controller.setCameraEnabled(true, camera: camera)
        #expect(camera.isRunning)

        controller.stopCamera()
        #expect(!camera.isRunning)
        // A frame the still-draining capture queue hands over after the stop.
        camera.deliver(at: CMTime(value: 0, timescale: 600))
        try await Task.sleep(for: .milliseconds(30))
        #expect(encoder.encodedTimestamps.isEmpty)
        #expect(await service.frames.isEmpty)
        #expect(await service.selfVideoCalls.isEmpty, "the camera was never announced")
    }

    @Test func aGenerationChangeRetiresTheCameraPathAndDropsLateFrames() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        defer { controller.stop() }
        await controller.setCameraEnabled(true, camera: camera)
        camera.deliver(at: CMTime(value: 0, timescale: 600))
        for _ in 0..<200 where await service.frames.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.frames.count == 1)

        // The voice leg is replaced (new generation): the poll retires the
        // old camera path before any further frame can be sent.
        await service.setGeneration(8)
        for _ in 0..<200 where controller.isSendingCamera {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(!controller.isSendingCamera)
        camera.deliver(at: CMTime(value: 240, timescale: 600))
        try await Task.sleep(for: .milliseconds(30))
        #expect(await service.frames.count == 1, "no frame from the old generation is sent")
    }

    @Test func rapidOnOffOnConvergesOnTheLastFlagWithoutAStaleError() async throws {
        let service = VideoSendService(), audio = VideoSendAudio(), camera = FakeCamera()
        let encoder = FakeVideoEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        defer { controller.stop() }

        // The first flag(true) hangs in the service.
        await service.holdNextFlagCall()
        await controller.setCameraEnabled(true, camera: camera)
        camera.deliver(at: CMTime(value: 0, timescale: 600))
        for _ in 0..<200 where await !service.hasHeldFlag {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.hasHeldFlag)

        controller.stopCamera()
        await controller.setCameraEnabled(true, camera: camera)
        #expect(controller.isSendingCamera)
        await service.releaseHeldFlag()

        camera.deliver(at: CMTime(value: 240, timescale: 600))
        for _ in 0..<200 where await service.selfVideoCalls != [true, false, true] {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.selfVideoCalls == [true, false, true],
                "flags land in order and the last one matches the live camera")
        #expect(controller.isSendingCamera)
        #expect(controller.error == nil, "no error from the superseded attempt surfaces")
    }

    @Test func theMockRecordsVideoFramesAndTheFlag() async throws {
        let mock = MockDiscordClient()
        await mock.mockSubmitVideoFrame(Data([0x01, 0x02]))
        await mock.mockSetSelfVideo(true)
        #expect(await mock.mockSentVideoFrames == [Data([0x01, 0x02])])
        #expect(await mock.mockSelfVideo)
    }
}
