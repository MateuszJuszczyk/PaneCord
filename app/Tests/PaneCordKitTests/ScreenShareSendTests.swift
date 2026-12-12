import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Observation
import Testing
@testable import PaneCordKit

private enum ScreenSendFailure: Error {
    case transport
}

private struct ScreenAudioSubmission: Sendable, Equatable {
    let serial: UInt64
    let epoch: UInt64
    let sample: Int16
}

/// A voice service that records what the screen path handed it.
private actor ScreenSendService: VoiceClientService {
    var state = VoiceSessionState(generation: 7, guild: nil, channel: nil, phase: "idle",
                                  muted: false, deafened: false, videoGrant: 0, canShareScreen: true)
    var frames: [Data] = []
    var selfStreamCalls: [Bool] = []
    var audioSubmissions: [ScreenAudioSubmission] = []
    private var failSelfStream = false
    private var failFrames = false
    private var packetCount: UInt32 = 1
    private var nextWatchSerial: UInt64 = 0
    private var nextPublishSerial: UInt64 = 0
    private var requiresPublishStopAcknowledgement = false
    private var holdNextScreenRead = false
    private var heldScreenRead: CheckedContinuation<[Int16], Never>?
    private var screenPCM: [Int16] = []
    var hasHeldScreenRead: Bool { heldScreenRead != nil }
    private var holdNextWatchStop = false
    private var heldWatchStop: CheckedContinuation<Void, Never>?
    var hasHeldWatchStop: Bool { heldWatchStop != nil }
    private var holdNextVoiceState = false
    private var heldVoiceState: CheckedContinuation<Void, Never>?
    var hasHeldVoiceState: Bool { heldVoiceState != nil }
    private var tier = 0
    func setTier(_ value: Int) { tier = value }
    func voiceQualityEntitlement(guild: UInt64) async -> VoiceQualityEntitlement {
        VoiceQualityEntitlement(guildBoostTier: tier)
    }
    private var qualityWaiter: CheckedContinuation<Void, Never>?
    private var pauseQuality = false
    var settingQuality: Bool { qualityWaiter != nil }
    func holdQuality() { pauseQuality = true }
    func releaseQuality() { qualityWaiter?.resume(); qualityWaiter = nil }
    func setScreenQuality(_ configuration: VideoEncoderConfiguration) async throws {
        if pauseQuality { await withCheckedContinuation { qualityWaiter = $0 } }
    }

    func setPacketCount(_ count: UInt32) { packetCount = count }
    func setVideoGrant(_ value: UInt64?) { state.videoGrant = value }
    func setReady(_ ready: Bool) { state.canShareScreen = ready }
    func deferPublishStopAcknowledgement() { requiresPublishStopAcknowledgement = true }
    func acknowledgePublishStop() { state.screenPublishClosing = false }

    func setFailSelfStream(_ value: Bool) { failSelfStream = value }
    func setFailFrames(_ value: Bool) { failFrames = value }
    private var failStop = false
    func setFailStop(_ value: Bool) { failStop = value }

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
    nonisolated func canPublishVideo(generation: UInt64, videoGrant: UInt64) -> Bool { true }
    func voiceState() async -> VoiceSessionState {
        let snapshot = state
        if holdNextVoiceState {
            holdNextVoiceState = false
            await withCheckedContinuation { heldVoiceState = $0 }
        }
        return snapshot
    }
    func holdVoiceStateRead() { holdNextVoiceState = true }
    func releaseVoiceStateRead() {
        heldVoiceState?.resume()
        heldVoiceState = nil
    }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func submitScreenFrame(generation: UInt64, publishSerial: UInt64, frame: Data) async throws -> UInt32 {
        guard publishSerial == state.screenPublishSerial else { throw ScreenSendFailure.transport }
        if failFrames { throw ScreenSendFailure.transport }
        frames.append(frame)
        return packetCount
    }
    func setPublishAudioEpoch(_ epoch: UInt64?) { state.screenPublishAudioEpoch = epoch }
    func submitScreenPCM(generation: UInt64, publishSerial: UInt64, audioEpoch: UInt64, samples: [Int16]) async throws {
        guard generation == state.generation, publishSerial == state.screenPublishSerial,
              audioEpoch == state.screenPublishAudioEpoch, samples.count == VoiceFrameAssembler.samplesPerFrame,
              let sample = samples.first else { throw ScreenSendFailure.transport }
        audioSubmissions.append(ScreenAudioSubmission(serial: publishSerial, epoch: audioEpoch, sample: sample))
    }
    func startScreenSession(generation: UInt64, watching: UInt64?, videoGrant: UInt64?) async throws {
        if failSelfStream { throw ScreenSendFailure.transport }
        if let watching {
            nextWatchSerial += 1
            state.watchingScreen = watching
            state.screenWatchSerial = nextWatchSerial
            return
        }
        guard let videoGrant, videoGrant == state.videoGrant, !state.screenPublishClosing else { throw ScreenSendFailure.transport }
        nextPublishSerial += 1
        state.screenPublishSerial = nextPublishSerial
        state.sharingScreen = true
        selfStreamCalls.append(true)
    }
    func stopScreenSession(generation: UInt64, watching: Bool) async throws {
        if failStop { throw ScreenSendFailure.transport }
        if watching {
            if holdNextWatchStop {
                holdNextWatchStop = false
                await withCheckedContinuation { heldWatchStop = $0 }
            }
            state.watchingScreen = nil
            state.screenWatchSerial = nil
            screenPCM = []
            return
        }
        state.sharingScreen = false
        state.screenPublishSerial = nil
        state.screenPublishAudioEpoch = nil
        state.screenPublishClosing = requiresPublishStopAcknowledgement
        selfStreamCalls.append(false)
    }
    func setScreenPCM(_ samples: [Int16]) { screenPCM = samples }
    func holdWatchStop() { holdNextWatchStop = true }
    func releaseWatchStop() {
        heldWatchStop?.resume()
        heldWatchStop = nil
    }
    func holdScreenRead() { holdNextScreenRead = true }
    func releaseScreenRead(_ samples: [Int16]) {
        heldScreenRead?.resume(returning: samples)
        heldScreenRead = nil
    }
    func receiveScreenPCM(generation: UInt64, watchSerial: UInt64) async -> [Int16] {
        guard generation == state.generation, watchSerial == state.screenWatchSerial, !state.deafened else { return [] }
        if holdNextScreenRead {
            holdNextScreenRead = false
            return await withCheckedContinuation { heldScreenRead = $0 }
        }
        defer { screenPCM = [] }
        return screenPCM
    }
}

@MainActor private final class ScreenSendAudio: VoiceAudioDevice {
    var starts = 0
    var stops = 0
    var callSamples: [Int16] = []
    var screenSamples: [Int16] = []
    var deviceError: String?
    private(set) var gates: [PushToTalkGate] = []
    var lastGate: PushToTalkGate? { gates.last }
    /// Whether playback was cleared, from deafen or a stop.
    private(set) var clearCount = 0
    func start() throws { starts += 1 }
    func stop() { stops += 1 }
    func clearPlayback() { callSamples = []; clearScreenPlayback(); clearCount += 1 }
    func enqueuePlayback(_ samples: [Int16]) { callSamples += samples }
    func clearScreenPlayback() { screenSamples = [] }
    func enqueueScreenPlayback(_ samples: [Int16]) { screenSamples += samples }
    func apply(_ settings: VoiceDeviceSettings) -> String? { deviceError }
    func setCaptureGate(_ gate: PushToTalkGate) { gates.append(gate) }
}

/// A screen that delivers frames on demand, the way the stream's queue would.
@MainActor private final class FakeScreen: ScreenFrameSource {
    var stoppedByUser = false
    var isRunning = false
    var captureSize: (width: Int, height: Int)?
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    var audioOutput: ScreenAudioOutput?
    private(set) var starts = 0
    private(set) var stops = 0
    /// Whether a start leaves the stream running, so a refused stream can be exercised.
    var startsCapture = true
    /// When set, the next prepare suspends until `releasePrepare`, so a
    /// cancel landing mid-preparation can be exercised deterministically.
    var holdPrepare = false
    private var heldPrepare: CheckedContinuation<Bool, Never>?
    var hasHeldPrepare: Bool { heldPrepare != nil }
    func releasePrepare(_ value: Bool) {
        heldPrepare?.resume(returning: value)
        heldPrepare = nil
    }

    func prepareForSharing() async -> Bool {
        if holdPrepare {
            holdPrepare = false
            return await withCheckedContinuation { heldPrepare = $0 }
        }
        return !isRunning
    }

    func start(whileAllowed: @MainActor () -> Bool) async {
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

    @Test func lostVideoPermissionStopsScreenAndItsSoundButKeepsTheViewer() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let controller = try await connected(service: service, audio: audio, encoder: FakeScreenEncoder())
        defer { controller.stop() }
        await controller.watchScreen(3)
        await controller.setScreenEnabled(true, screen: screen, includeAudio: true)
        #expect(screen.isRunning && screen.audioOutput != nil)
        await service.setVideoGrant(nil)
        for _ in 0..<400 where controller.isSharingScreen {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!screen.isRunning && screen.audioOutput == nil)
        #expect(controller.watchingScreen == 3 && controller.canRequestScreenShare)
        #expect(!controller.canStartScreenShare && audio.stops == 0)
        await controller.setScreenEnabled(true, screen: screen)
        #expect(screen.starts == 1)
        await service.setVideoGrant(1)
        for _ in 0..<400 where !controller.canStartScreenShare {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.canStartScreenShare && !controller.isSharingScreen)
        #expect(await service.selfStreamCalls == [true, false])
        #expect(controller.watchingScreen == 3)
    }

    @Test func permissionLossDuringScreenPreparationInvalidatesTheOriginalRequest() async throws {
        let service = ScreenSendService(), screen = FakeScreen()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: FakeScreenEncoder())
        defer { controller.stop() }
        screen.holdPrepare = true
        let task = Task { await controller.setScreenEnabled(true, screen: screen, includeAudio: true) }
        for _ in 0..<400 where !screen.hasHeldPrepare {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(screen.hasHeldPrepare)
        await service.setVideoGrant(1)
        for _ in 0..<400 where controller.videoGrant != 1 {
            try await Task.sleep(for: .milliseconds(5))
        }
        screen.releasePrepare(true)
        await task.value
        #expect(controller.canStartScreenShare && !controller.isSharingScreen)
        #expect(screen.starts == 0 && screen.audioOutput == nil)
        #expect(await service.selfStreamCalls.isEmpty)
    }

    @Test func reopeningTheSameStreamDropsALateReadAndPreservesCallAudio() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio()
        let controller = try await connected(service: service, audio: audio, encoder: FakeScreenEncoder())
        defer { controller.stop() }
        audio.enqueuePlayback([11, 12])
        await service.holdScreenRead()
        await controller.watchScreen(3)
        for _ in 0..<200 {
            if await service.hasHeldScreenRead { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await service.hasHeldScreenRead)

        await service.holdWatchStop()
        controller.stopWatchingScreen()
        #expect(audio.callSamples == [11, 12])

        let cancelled = Task { await controller.watchScreen(3) }
        for _ in 0..<200 {
            if controller.watchingScreen == 3 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.watchingScreen == 3)
        controller.stopWatchingScreen()
        let reopened = Task { await controller.watchScreen(3) }
        for _ in 0..<200 {
            if controller.watchingScreen == 3, await service.hasHeldWatchStop { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.watchingScreen == 3)
        #expect(await service.hasHeldWatchStop)
        #expect(await service.state.screenWatchSerial == 1)
        await service.releaseWatchStop()
        await cancelled.value
        await reopened.value
        #expect(await service.state.screenWatchSerial == 2)
        let fresh = Array(repeating: Int16(21), count: VoiceFrameAssembler.samplesPerFrame)
        await service.setScreenPCM(fresh)
        for _ in 0..<200 {
            if audio.screenSamples == fresh { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        await service.releaseScreenRead(Array(repeating: 31, count: VoiceFrameAssembler.samplesPerFrame))
        try await Task.sleep(for: .milliseconds(30))
        #expect(audio.screenSamples == fresh)
        #expect(audio.callSamples == [11, 12])

        controller.setControls(muted: false, deafened: true)
        for _ in 0..<200 {
            if controller.deafened { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.deafened)
        #expect(audio.screenSamples.isEmpty)
        #expect(audio.callSamples.isEmpty)

        await service.holdVoiceStateRead()
        for _ in 0..<200 {
            if await service.hasHeldVoiceState { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await service.hasHeldVoiceState)
        controller.setControls(muted: false, deafened: false)
        for _ in 0..<200 {
            if !controller.deafened { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!controller.deafened)
        await service.releaseVoiceStateRead()
        try await Task.sleep(for: .milliseconds(30))
        #expect(!controller.deafened)
        let resumed = Array(repeating: Int16(41), count: VoiceFrameAssembler.samplesPerFrame)
        await service.setScreenPCM(resumed)
        for _ in 0..<200 {
            if audio.screenSamples == resumed { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(audio.screenSamples == resumed)
    }

    @Test func aCapturedScreenFrameReachesTheServiceOnce() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setScreenEnabled(true, screen: screen)
        #expect(screen.isRunning)
        #expect(screen.audioOutput == nil)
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

    @Test func screenPublishingAudioRequiresConsentAndAFreshRoute() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let controller = try await connected(service: service, audio: audio, encoder: FakeScreenEncoder())
        defer { controller.stop() }
        let frame = { (value: Int16) in Array(repeating: value, count: VoiceFrameAssembler.samplesPerFrame) }
        await service.holdVoiceStateRead()
        for _ in 0..<200 {
            if await service.hasHeldVoiceState { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await service.hasHeldVoiceState)
        await controller.setScreenEnabled(true, screen: screen, includeAudio: true)
        let first = try #require(screen.audioOutput)
        await service.releaseVoiceStateRead()
        func deliver(_ output: ScreenAudioOutput, value: Int16) {
            if let route = output.route() { output.receive(route, frame(value)) }
        }
        deliver(first, value: 7)
        #expect(await service.audioSubmissions.isEmpty)

        await service.setPublishAudioEpoch(9)
        for _ in 0..<200 {
            if await service.audioSubmissions.contains(.init(serial: 1, epoch: 9, sample: 8)) { break }
            deliver(first, value: 8)
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await service.audioSubmissions.contains(.init(serial: 1, epoch: 9, sample: 8)))
        let oldRoute = try #require(first.route())

        await service.setPublishAudioEpoch(10)
        for _ in 0..<200 {
            if await service.audioSubmissions.contains(.init(serial: 1, epoch: 10, sample: 9)) { break }
            deliver(first, value: 9)
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await service.audioSubmissions.contains(.init(serial: 1, epoch: 10, sample: 9)))
        first.receive(oldRoute, frame(7))

        await service.deferPublishStopAcknowledgement()
        controller.stopScreenShare()
        #expect(screen.audioOutput == nil)
        #expect(controller.isScreenShareClosing)
        for _ in 0..<200 {
            if await service.state.screenPublishClosing { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await service.state.screenPublishClosing)
        await controller.setScreenEnabled(true, screen: screen, includeAudio: true)
        #expect(!controller.isSharingScreen)
        #expect(await service.selfStreamCalls == [true, false])
        await service.acknowledgePublishStop()
        for _ in 0..<200 {
            if controller.canStartScreenShare { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.canStartScreenShare)
        await controller.setScreenEnabled(true, screen: screen, includeAudio: true)
        let reopened = try #require(screen.audioOutput)
        await service.setPublishAudioEpoch(1)
        for _ in 0..<200 {
            if await service.audioSubmissions.contains(.init(serial: 2, epoch: 1, sample: 11)) { break }
            first.receive(oldRoute, frame(10))
            deliver(reopened, value: 11)
            try await Task.sleep(for: .milliseconds(5))
        }
        let submissions = await service.audioSubmissions
        #expect(submissions.contains(.init(serial: 2, epoch: 1, sample: 11)))
        #expect(!submissions.contains { $0.sample == 7 || $0.sample == 10 })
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
                                         },
                                         makeDeviceObserver: { _ in VideoTestDeviceObserver() },
                                         defaults: UserDefaults(suiteName: UUID().uuidString)!)

        await controller.setScreenEnabled(true, screen: screen)
        #expect(screen.starts == 0)
        #expect(encoder.starts == 0)
        #expect(await service.selfStreamCalls.isEmpty)
        #expect(controller.error == nil)
    }

    @Test func connectedCallRequiresItsOwnMediaTransport() async throws {
        let service = ScreenSendService(), screen = FakeScreen()
        await service.setReady(false)
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: encoder)
        defer { controller.stop() }
        await controller.setScreenEnabled(true, screen: screen)
        #expect(screen.starts == 0)
        #expect(!encoder.isRunning)
        #expect(await service.selfStreamCalls == [true])

        await service.setReady(true)
        for _ in 0..<200 where !screen.isRunning {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(screen.isRunning)
    }

    @Test func broadcastStatusFollowsTheFirstDeliveredFrameAndClearsOnStop() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        defer { controller.stop() }
        await controller.setScreenEnabled(true, screen: screen)
        #expect(!controller.hasScreenFrames)
        await service.setPacketCount(0)
        screen.deliver(at: .zero)
        for _ in 0..<200 where await service.frames.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.frames.count == 1)
        #expect(!controller.hasScreenFrames)
        await service.setPacketCount(1)
        screen.deliver(at: CMTime(value: 40, timescale: 600))
        for _ in 0..<200 where !controller.hasScreenFrames {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(controller.hasScreenFrames)

        controller.stopScreenShare()
        for _ in 0..<200 {
            if await service.selfStreamCalls.count == 2 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.selfStreamCalls == [true, false])
        #expect(!controller.hasScreenFrames)
    }

    @Test func aFailedStartLeavesCaptureOffAndReportsTheScreenError() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        await service.setFailSelfStream(true)
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        defer { controller.stop() }

        await controller.setScreenEnabled(true, screen: screen)
        #expect(screen.starts == 0)
        #expect(!encoder.isRunning)
        #expect(controller.screenError != nil)
        #expect(controller.isActive)
        #expect(await service.frames.isEmpty)
    }

    @Test func aFailedSendStopsThePathAndReportsOnce() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        await service.setFailFrames(true)
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        await controller.setScreenEnabled(true, screen: screen)

        screen.deliver(at: CMTime(value: 0, timescale: 600))
        for _ in 0..<200 {
            if controller.screenError != nil { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let message = try #require(controller.screenError)
        #expect(!screen.isRunning)
        #expect(!encoder.isRunning)

        screen.deliver(at: CMTime(value: 40, timescale: 600))
        try await Task.sleep(for: .milliseconds(20))
        #expect(controller.screenError == message)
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

    @Test func denyingScreenPermissionDoesNotOpenAGoLiveSession() async throws {
        let service = ScreenSendService()
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: encoder)
        defer { controller.stop() }
        let screen = ScreenCapture(preflight: { false }, requestAccess: { false })
        await controller.setScreenEnabled(true, screen: screen)
        #expect(screen.state == .denied)
        #expect(!controller.isSharingScreen)
        #expect(await service.selfStreamCalls.isEmpty)
        #expect(encoder.starts == 0, "no capture or encoding starts on a denied picker")
    }

    @Test func aFailedScreenStopSurfacesTheErrorAfterLocalStop() async throws {
        let service = ScreenSendService(), screen = FakeScreen()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: FakeScreenEncoder())
        defer { controller.stop() }
        await controller.setScreenEnabled(true, screen: screen)
        #expect(controller.isSharingScreen)

        await service.setFailStop(true)
        controller.stopScreenShare()
        #expect(!controller.isSharingScreen, "local capture stops first, whatever signalling does")
        #expect(!screen.isRunning)
        for _ in 0..<200 where controller.screenError == nil {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(controller.screenError != nil, "the failed stop is reported to the user, not swallowed")
    }

    @Test func aChoiceTheAccountNoLongerAllowsDoesNotStart() async throws {
        let service = ScreenSendService()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: FakeScreenEncoder())
        defer { controller.stop() }
        // The fake service reports no premium entitlement, so 1080p60 is not
        // allowed any more: the start is refused and the allowed variant named.
        let rejected = await controller.resolveScreenQualityForStart(
            ScreenShareQuality(resolution: .p1080, frameRate: 60))
        #expect(rejected == nil)
        #expect(controller.screenError?.contains("720p") == true)
        #expect(!controller.isSharingScreen)

        let allowed = await controller.resolveScreenQualityForStart(.standard)
        #expect(allowed == .standard)
    }

    @Test func boostLostDuringSourcePreparationRequiresANewChoice() async throws {
        let service = ScreenSendService(), screen = FakeScreen()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: FakeScreenEncoder())
        defer { controller.stop() }
        await service.setTier(2)
        let chosen = ScreenShareQuality(resolution: .p1080, frameRate: 60)
        #expect(await controller.resolveScreenQualityForStart(chosen) == chosen)
        screen.holdPrepare = true
        let operation = Task {
            await controller.setScreenEnabled(true, screen: screen,
                                              configuration: chosen.encoderConfiguration(sourceSize: nil), quality: chosen)
        }
        for _ in 0..<200 where !screen.hasHeldPrepare { try await Task.sleep(for: .milliseconds(2)) }
        #expect(screen.hasHeldPrepare)
        await service.setTier(0)
        screen.releasePrepare(true)
        await operation.value
        #expect(await service.selfStreamCalls.isEmpty)
        #expect(!controller.isSharingScreen)
        #expect(controller.screenError?.contains("720p") == true)
    }

    @Test func cancellingWhileSettingQualityNeverStartsTheStream() async throws {
        let service = ScreenSendService(), screen = FakeScreen()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: FakeScreenEncoder())
        defer { controller.stop() }
        await service.holdQuality()
        let operation = Task { await controller.setScreenEnabled(true, screen: screen) }
        for _ in 0..<200 where await !service.settingQuality { try await Task.sleep(for: .milliseconds(2)) }
        #expect(await service.settingQuality)
        operation.cancel()
        for _ in 0..<200 where controller.isSharingScreen { try await Task.sleep(for: .milliseconds(2)) }
        await service.releaseQuality()
        await operation.value
        #expect(!controller.isSharingScreen)
        #expect(await service.selfStreamCalls.isEmpty)
        #expect(screen.starts == 0)
    }

    @Test func cancellingBeforeSignallingLeavesNoActiveStream() async throws {
        let service = ScreenSendService(), screen = FakeScreen(), encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: encoder)
        defer { controller.stop() }
        screen.holdPrepare = true
        let operation = Task { await controller.setScreenEnabled(true, screen: screen) }
        for _ in 0..<200 where !screen.hasHeldPrepare {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(screen.hasHeldPrepare)
        // The user backs out while preparation is still running.
        controller.stopScreenShare()
        screen.releasePrepare(true)
        await operation.value
        try await Task.sleep(for: .milliseconds(30))
        #expect(!controller.isSharingScreen)
        #expect(await service.selfStreamCalls.isEmpty, "nothing was signalled to Discord")
        #expect(screen.starts == 0)
        #expect(encoder.starts == 0)
    }

    @Test func deafenSilencesMicAndPlaybackButNotThePublication() async throws {
        let service = ScreenSendService(), audio = ScreenSendAudio(), screen = FakeScreen()
        let encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: audio, encoder: encoder)
        defer { controller.stop() }
        await controller.setScreenEnabled(true, screen: screen)
        #expect(controller.isSharingScreen)
        screen.deliver(at: CMTime(value: 0, timescale: 600))
        for _ in 0..<200 where await service.frames.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.frames.count == 1)
        let clearsBefore = audio.clearCount

        controller.setControls(muted: false, deafened: true)
        #expect(controller.deafened)
        #expect(audio.lastGate?.forwards == false, "the microphone gate closes with deafen")
        #expect(audio.clearCount > clearsBefore, "queued playback is dropped")
        #expect(controller.isSharingScreen, "the publication itself is not stopped")

        screen.deliver(at: CMTime(value: 240, timescale: 600))
        for _ in 0..<200 where await service.frames.count < 2 {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await service.frames.count == 2, "published frames keep flowing while deafened")
        #expect(controller.isSharingScreen)
    }

    @Test func aQueuedLocalPreviewCannotTurnIntoAGoLiveShare() async throws {
        let service = ScreenSendService(), screen = FakeScreen(), encoder = FakeScreenEncoder()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: encoder)
        defer { controller.stop() }
        controller.togglePreview(screen, for: .screen)
        await controller.setScreenEnabled(true, screen: screen)
        #expect(!controller.isSharingScreen)
        #expect(await service.selfStreamCalls.isEmpty)
        #expect(encoder.starts == 0)
    }

    @Test func losingTheChosenSourceStopsTheShareAndKeepsTheCall() async throws {
        let service = ScreenSendService(), screen = FakeScreen()
        let controller = try await connected(service: service, audio: ScreenSendAudio(), encoder: FakeScreenEncoder())
        defer { controller.stop() }
        await controller.setScreenEnabled(true, screen: screen)
        #expect(controller.isSharingScreen)
        screen.stop()
        for _ in 0..<200 where controller.isSharingScreen {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!controller.isSharingScreen)
        #expect(controller.isActive)
        #expect(controller.screenError != nil)
    }

    @Test func aSystemStopReleasesPreviewOwnershipBeforeBroadcastAndEndsSound() async throws {
        let service = ScreenSendService(), screen = FakeScreen(), audio = ScreenSendAudio()
        let controller = try await connected(service: service, audio: audio, encoder: FakeScreenEncoder())
        defer { controller.stop() }
        controller.togglePreview(screen, for: .screen)
        for _ in 0..<400 where !screen.isRunning { try await Task.sleep(for: .milliseconds(5)) }
        try #require(screen.starts == 1)
        screen.stop() // Stopped outside the panel, e.g. by Control Center.
        await controller.setScreenEnabled(true, screen: screen, includeAudio: true)
        controller.stopPreviews()
        try #require(controller.isSharingScreen && screen.isRunning && screen.starts == 2)
        #expect(screen.audioOutput != nil)
        screen.stoppedByUser = true
        screen.stop()
        for _ in 0..<400 where controller.isSharingScreen { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!controller.isSharingScreen && screen.audioOutput == nil)
        #expect(controller.screenError == nil && controller.isActive)
        #expect(audio.stops == 0)
        #expect(screen.starts == 2)
    }

    @Test func theMockRecordsTheStreamFlag() async throws {
        let mock = MockDiscordClient()
        await mock.mockSetSelfStream(true)
        #expect(await mock.mockSelfStream)
        await mock.mockSetSelfStream(false)
        #expect(await mock.mockSelfStream == false)
    }

    @Test func canStartScreenShareNotifiesObservationWhenCallConnects() async throws {
        let service = ScreenSendService()
        let controller = VoiceController(service: service, permission: { true },
                                         makeAudio: { _ in ScreenSendAudio() },
                                         makeDeviceObserver: { _ in VideoTestDeviceObserver() },
                                         defaults: UserDefaults(suiteName: UUID().uuidString)!)
        defer { controller.stop() }
        nonisolated(unsafe) var changed = false
        let initial = withObservationTracking {
            controller.canStartScreenShare
        } onChange: {
            changed = true
        }
        #expect(!initial)
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 where !controller.canStartScreenShare {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.canStartScreenShare)
        #expect(changed)
    }
}
