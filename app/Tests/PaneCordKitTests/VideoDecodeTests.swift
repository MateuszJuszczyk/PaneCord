import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import PaneCordKit

/// A voice service that hands the receive path the frames a test queues.
private actor VideoReceiveService: VoiceClientService {
    var state = VoiceSessionState(generation: 7, guild: nil, channel: nil, phase: "idle",
                                  muted: false, deafened: false)
    private var pending: [VoiceRemoteVideoFrame] = []
    private var screenFrames: [VoiceRemoteVideoFrame] = []

    func queue(_ frames: [VoiceRemoteVideoFrame]) { pending += frames }
    func queueScreen(_ frames: [VoiceRemoteVideoFrame]) { screenFrames += frames }

    func startScreenSession(generation: UInt64, watching: UInt64?) async throws {
        state.watchingScreen = watching
    }
    func stopScreenSession(generation: UInt64, watching: Bool) async {
        if watching { state.watchingScreen = nil }
    }
    func receiveScreenFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] {
        let frames = screenFrames
        screenFrames.removeAll()
        return frames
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
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func receiveVideoFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] {
        let frames = pending
        pending = []
        return frames
    }
}

@MainActor private final class VideoDecodeAudio: VoiceAudioDevice {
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

/// The payloads a test wants the fake decoders to refuse.
private final class BrokenFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var payloads: Set<Data> = []

    func breakPayload(_ data: Data) {
        lock.lock(); payloads.insert(data); lock.unlock()
    }

    func contains(_ data: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return payloads.contains(data)
    }
}

/// A decoder that produces a buffer for every frame except the payloads a test marks as broken.
private final class FakeVideoDecoder: VideoFrameDecoding, @unchecked Sendable {
    private let lock = NSLock()
    private let broken: BrokenFrames
    private let buffer: CVPixelBuffer
    private var running = false
    private var stops = 0
    private var decoded: [Data] = []

    init(broken: BrokenFrames) {
        self.broken = broken
        var created: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32BGRA, nil, &created) == kCVReturnSuccess,
              let created else { preconditionFailure("a 16x16 pixel buffer") }
        buffer = created
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stops }
    var decodedFrames: [Data] { lock.lock(); defer { lock.unlock() }; return decoded }

    func decode(_ data: Data, at timestamp: CMTime) -> CVPixelBuffer? {
        lock.lock()
        running = true
        guard !broken.contains(data) else { lock.unlock(); return nil }
        decoded.append(data)
        lock.unlock()
        return buffer
    }

    func stop() {
        lock.lock()
        running = false
        stops += 1
        lock.unlock()
    }
}

/// Hands out one fake decoder per participant and keeps them, so a test can inspect them.
private final class FakeDecoderFactory: @unchecked Sendable {
    let broken = BrokenFrames()
    private let lock = NSLock()
    private var made: [FakeVideoDecoder] = []

    var decoders: [FakeVideoDecoder] { lock.lock(); defer { lock.unlock() }; return made }

    func make() -> any VideoFrameDecoding {
        let decoder = FakeVideoDecoder(broken: broken)
        lock.lock(); made.append(decoder); lock.unlock()
        return decoder
    }
}

@Suite @MainActor struct VideoDecodeTests {
    /// A controller in a connected call, which is the only state the receive path runs in.
    private func connected(service: VideoReceiveService,
                           audio: VideoDecodeAudio,
                           factory: FakeDecoderFactory) async throws -> VoiceController {
        let controller = VoiceController(service: service,
                                         permission: { true },
                                         makeAudio: { _ in audio },
                                         makeDecoder: { factory.make() })
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<200 {
            if audio.starts == 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(audio.starts == 1)
        return controller
    }

    private func frame(user: Snowflake, payload: UInt8) -> VoiceRemoteVideoFrame {
        VoiceRemoteVideoFrame(generation: 7, userId: user, timestamp: 3_000, data: Data([payload]))
    }

    @Test func theStateMachineRefusesIllegalTransitions() {
        var machine = VideoDecoderStateMachine()
        #expect(machine.state == .idle)

        let stoppedWhileIdle = machine.stop()
        #expect(!stoppedWhileIdle)
        let failedWhileIdle = machine.fail("nothing to fail")
        #expect(!failedWhileIdle)
        let resetWhileIdle = machine.reset()
        #expect(!resetWhileIdle)

        let started = machine.start()
        #expect(started)
        #expect(machine.state == .running)
        let startedTwice = machine.start()
        #expect(!startedTwice)
        let resetWhileRunning = machine.reset()
        #expect(!resetWhileRunning)

        let failed = machine.fail("the session was refused")
        #expect(failed)
        #expect(machine.state == .failed("the session was refused"))
        let startedAfterFailure = machine.start()
        #expect(!startedAfterFailure)
        let stoppedAfterFailure = machine.stop()
        #expect(!stoppedAfterFailure)

        let reset = machine.reset()
        #expect(reset)
        #expect(machine.state == .idle)
        let restarted = machine.start()
        #expect(restarted)
        let stopped = machine.stop()
        #expect(stopped)
        #expect(machine.state == .idle)
    }

    @Test func theTileRuleKeepsOneEntryPerUser() {
        var rule = VideoTileRule()
        let first = rule.admit(1)
        #expect(first.isEmpty)
        let second = rule.admit(2)
        #expect(second.isEmpty)
        let repeated = rule.admit(1)
        #expect(repeated.isEmpty)
        #expect(rule.users == [2, 1])
        #expect(rule.count == 2)
        #expect(rule.contains(1))

        let removed = rule.remove(1)
        #expect(removed)
        let removedAgain = rule.remove(1)
        #expect(!removedAgain)
        #expect(rule.users == [2])
    }

    @Test func theTileRuleDropsTheOldestBeyondTheCeiling() {
        var rule = VideoTileRule()
        for user in 1...VideoTileRule.maximumTiles {
            let evicted = rule.admit(UInt64(user))
            #expect(evicted.isEmpty)
        }
        #expect(rule.count == VideoTileRule.maximumTiles)

        let beyondCeiling = rule.admit(99)
        #expect(beyondCeiling == [1])
        #expect(rule.users == [2, 3, 4, 5, 6, 99])

        // A user that already has a tile moves to the newest position, so the next new user
        // displaces the one that has gone longest without a frame.
        let repeated = rule.admit(2)
        #expect(repeated.isEmpty)
        let nextBeyondCeiling = rule.admit(100)
        #expect(nextBeyondCeiling == [3])
        #expect(rule.users == [4, 5, 6, 99, 2, 100])
    }

    @Test func theDrainPublishesABufferPerUser() async throws {
        let service = VideoReceiveService(), audio = VideoDecodeAudio(), factory = FakeDecoderFactory()
        let controller = try await connected(service: service, audio: audio, factory: factory)
        await service.queue([frame(user: 11, payload: 1), frame(user: 22, payload: 2)])

        await controller.drainVideoFrames()

        #expect(controller.videoTiles.map(\.user) == [11, 22])
        #expect(controller.videoDecodeFailures == 0)
        #expect(factory.decoders.count == 2)
        #expect(controller.error == nil)
        controller.stop()
    }

    @Test func aDecodeFailureIsCountedAndThePathKeepsGoing() async throws {
        let service = VideoReceiveService(), audio = VideoDecodeAudio(), factory = FakeDecoderFactory()
        let controller = try await connected(service: service, audio: audio, factory: factory)
        factory.broken.breakPayload(Data([9]))
        await service.queue([frame(user: 11, payload: 9), frame(user: 11, payload: 1)])

        await controller.drainVideoFrames()

        #expect(controller.videoDecodeFailures == 1)
        #expect(controller.videoTiles.map(\.user) == [11])
        let message = try #require(controller.error)

        // A second failure cannot add a second report.
        await service.queue([frame(user: 11, payload: 9)])
        await controller.drainVideoFrames()
        #expect(controller.videoDecodeFailures == 2)
        #expect(controller.error == message)
        controller.stop()
    }

    @Test func thePathClearsOnCallEnd() async throws {
        let service = VideoReceiveService(), audio = VideoDecodeAudio(), factory = FakeDecoderFactory()
        let controller = try await connected(service: service, audio: audio, factory: factory)
        await service.queue([frame(user: 11, payload: 1)])
        await controller.drainVideoFrames()
        #expect(!controller.videoTiles.isEmpty)

        controller.stop()

        #expect(controller.videoTiles.isEmpty)
        #expect(controller.videoDecodeFailures == 0)
        #expect(factory.decoders.allSatisfy { !$0.isRunning })
        #expect(factory.decoders.allSatisfy { $0.stopCount == 1 })
    }

    @Test func screenPlaybackUsesItsOwnDecoderAndIgnoresOtherStreams() async throws {
        let service = VideoReceiveService(), factory = FakeDecoderFactory()
        let controller = try await connected(service: service, audio: VideoDecodeAudio(), factory: factory)
        defer { controller.stop() }
        await service.queue([frame(user: 11, payload: 1)])
        await controller.drainVideoFrames()
        await controller.watchScreen(11)

        var stale = frame(user: 11, payload: 2)
        stale.generation = 6
        await service.queueScreen([stale, frame(user: 12, payload: 3), frame(user: 11, payload: 4)])
        for _ in 0..<120 where controller.screenTile == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.screenTile?.user == 11)
        #expect(factory.decoders.map(\.decodedFrames) == [[Data([1])], [Data([4])]])

        controller.stopWatchingScreen()
        #expect(controller.screenTile == nil)
        #expect(controller.videoTiles.first?.user == 11)
        #expect(factory.decoders.map(\.stopCount) == [0, 1])
    }

    @Test func theDrainDoesNothingWithoutALiveCall() async throws {
        let service = VideoReceiveService(), audio = VideoDecodeAudio(), factory = FakeDecoderFactory()
        let controller = VoiceController(service: service,
                                         permission: { true },
                                         makeAudio: { _ in audio },
                                         makeDecoder: { factory.make() })
        await service.queue([frame(user: 11, payload: 1)])

        await controller.drainVideoFrames()

        #expect(controller.videoTiles.isEmpty)
        #expect(factory.decoders.isEmpty)
    }
}
