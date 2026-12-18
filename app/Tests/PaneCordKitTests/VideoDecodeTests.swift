import AppKit
import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import PaneCordKit

/// A voice service that hands the receive path the frames a test queues.
private actor VideoReceiveService: VoiceClientService {
    var state = VoiceSessionState(generation: 7, guild: nil, channel: nil, phase: "idle",
                                  muted: false, deafened: false)
    private var pending: [VoiceRemoteVideoFrame] = []
    private var automaticBatch: [VoiceRemoteVideoFrame] = []
    private var screenFrames: [VoiceRemoteVideoFrame] = []

    func setVoiceControlsForMeasurement() { state.muted = true }
    func queueBatch(_ frames: [VoiceRemoteVideoFrame], screen: VoiceRemoteVideoFrame) {
        automaticBatch += frames
        screenFrames.append(screen)
    }

    func queue(_ frames: [VoiceRemoteVideoFrame]) { pending += frames }
    func queueScreen(_ frames: [VoiceRemoteVideoFrame]) { screenFrames += frames }

    func startScreenSession(generation: UInt64, watching: UInt64?, videoGrant: UInt64?) async throws {
        state.watchingScreen = watching
    }
    func stopScreenSession(generation: UInt64, watching: Bool) async throws {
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
    // An explicit drain owns its fixtures. Only the measurement feeds the
    // running receive loop, so it cannot steal half a test batch at a yield.
    func receiveVideoFrames(generation: UInt64, timeoutMilliseconds: UInt64) async -> [VoiceRemoteVideoFrame] {
        if timeoutMilliseconds == 0 { return await receiveVideoFrames(generation: generation) }
        if automaticBatch.isEmpty { try? await Task.sleep(for: .milliseconds(timeoutMilliseconds)) }
        defer { automaticBatch.removeAll() }
        return automaticBatch
    }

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
    private var codecs: [VideoCodec] = []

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
    var decodedCodecs: [VideoCodec] { lock.lock(); defer { lock.unlock() }; return codecs }

    func decode(_ data: Data, at timestamp: CMTime, codec: VideoCodec) -> CVPixelBuffer? {
        lock.lock()
        running = true
        guard !broken.contains(data) else { lock.unlock(); return nil }
        decoded.append(data)
        codecs.append(codec)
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
        defer { controller.stop() }
        #expect(controller.videoAccess == nil, "A viewer can still receive and report decoder errors")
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

        #expect(controller.videoTiles.first?.user == 11)
        controller.expireStaleVideo(now: .now + .seconds(3))
        #expect(controller.screenTile == nil)
        await service.queueScreen([frame(user: 11, payload: 5)])
        for _ in 0..<120 where controller.screenTile == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.screenTile?.user == 11)
        controller.stopWatchingScreen()
        #expect(controller.screenTile == nil)
        #expect(factory.decoders.map(\.stopCount) == [1, 1])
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

    // MARK: - HEVC reception

    /// A real 320x240 HEVC keyframe (encoded with VideoToolbox): VPS, SPS, PPS, prefix SEI and
    /// the CRA picture, as Annex-B units without start codes.
    private static func hevcFixture(_ hex: String) -> Data {
        Data((0..<hex.count / 2).map { UInt8(hex.dropFirst($0 * 2).prefix(2), radix: 16)! })
    }
    private static let hevcVPS = hevcFixture("40010c01ffff016000000300b0000003000003003c08c090")
    private static let hevcSPS = hevcFixture("420101016000000300b0000003000003003ca00a080f162023b916452ffcb9fc4feb016a04040401")
    private static let hevcPPS = hevcFixture("4401c072f05324")
    private static let hevcSEI = hevcFixture("4e01053247564adc5c4c433f94efc5113cd143a8010000030001030000030001020003f4800b0000030000030000195a0c03913f010dffffffff80")
    private static let hevcPicture = hevcFixture("2801af3082d528398e68ea6b137fff3e441fea843fa7432204a46025b6a161d09107e62c739e528f24ec023648ad3092003f60036901890000296005a68000000c580000030000030222000003000021e000000300000300006a40")

    private static var hevcKeyframe: Data {
        [hevcVPS, hevcSPS, hevcPPS, hevcSEI, hevcPicture].reduce(Data()) { acc, unit in
            acc + Data([0, 0, 0, 1]) + unit
        }
    }

    @Test func hevcParameterSetsBuildAFormatDescription() throws {
        let format = try #require(VideoDecoder.formatDescription(
            from: [Self.hevcVPS, Self.hevcSPS, Self.hevcPPS], codec: .h265))
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        #expect(dimensions.width == 320)
        #expect(dimensions.height == 240)
        // Without the VPS the set is incomplete and no format can be built.
        #expect(VideoDecoder.formatDescription(
            from: [Self.hevcSPS, Self.hevcPPS], codec: .h265) == nil)
        // Read as H.264 the same units name no SPS or PPS.
        #expect(VideoDecoder.formatDescription(
            from: [Self.hevcVPS, Self.hevcSPS, Self.hevcPPS], codec: .h264) == nil)
    }

    @Test func anHevcKeyframeDecodesToAPictureBuffer() throws {
        let decoder = VideoDecoder()
        defer { decoder.stop() }
        let time = CMTime(value: 0, timescale: 90_000)
        let picture = try #require(decoder.decode(Self.hevcKeyframe, at: time, codec: .h265))
        #expect(CVPixelBufferGetWidth(picture) == 320)
        #expect(CVPixelBufferGetHeight(picture) == 240)
    }

    @Test func hevcResizesAndReturnsToTheOriginalFormat() throws {
        // Black 640x360 IDR, libx265 with info=0, Annex B.
        let large = Self.hevcFixture("0000000140010c01ffff01600000030090000003000003003f9598090000000142010101600000030090000003000003003fa00502016965959a4932bc05a02000000300200000030321000000014401c172b462400000012801af1d316ad63170f7015bfff24efec7001fd1329415a2269200000301cba971ca05188127800000030007cc930d9420000003000003000c1887000003000003000003001cf00000030000030000030008680000030000030000030000030000030000030000030000030070c0")
        let decoder = VideoDecoder()
        defer { decoder.stop() }
        for (index, data) in [Self.hevcKeyframe, large, Self.hevcKeyframe].enumerated() {
            let time = CMTime(value: Int64(index), timescale: 30)
            let picture = try #require(decoder.decode(data, at: time, codec: .h265))
            #expect(CVPixelBufferGetWidth(picture) == (index == 1 ? 640 : 320))
            #expect(CVPixelBufferGetHeight(picture) == (index == 1 ? 360 : 240))
        }
    }

    /// Queue a real control and scroll an offscreen chat at camera batch entry.
    /// No hardware input, windows or synthetic AppKit mouse events are needed.
    /// Runs a fast functional pass by default; set `PANECORD_PERF_BASELINE=1` for the full 1/4/8 × 21 p95 benchmark.
    @Test func measureDecodeBatchWithConcurrentScreen() async throws {
        let benchmark = ProcessInfo.processInfo.environment["PANECORD_PERF_BASELINE"] == "1"
        let counts = benchmark ? [1, 4, 8] : [2]
        let ticks = benchmark ? 21 : 3
        let camera = try encodedH264Keyframe(width: 640, height: 360)
        let screen = try encodedH264Keyframe(width: 1280, height: 720)
        for count in counts {
            let service = VideoReceiveService(), audio = VideoDecodeAudio()
            let probe = VideoControlProbe()
            defer { probe.list.dismantle() }
            let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio },
                                             makeDecoder: { ProbedVideoDecoder(probe: probe) })
            defer { controller.stop() }
            probe.controller = controller
            await service.setVoiceControlsForMeasurement()
            controller.join(guild: 1, channel: 2, name: "General")
            for _ in 0..<200 where audio.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }
            try #require(audio.starts == 1)
            await controller.watchScreen(99)
            for tick in 1...ticks {
                let timestamp = UInt32(tick * 3000)
                let batch = (1...count).map {
                    VoiceRemoteVideoFrame(generation: 7, userId: UInt64($0), timestamp: timestamp, data: camera)
                }
                await service.queueBatch(batch, screen: VoiceRemoteVideoFrame(
                    generation: 7, userId: 99, timestamp: timestamp + 1, data: screen))
                for _ in 0..<200 where probe.screenCount < tick || probe.mute.count < tick {
                    try await Task.sleep(for: .milliseconds(2))
                }
                try #require(probe.screenCount == tick && probe.mute.count == tick)
            }
            #expect(controller.videoTiles.count == min(count, VideoTileRule.maximumTiles))
            #expect(controller.screenTile?.user == 99)
            #expect(controller.videoDecodeFailures == 0)
            #expect(probe.scroll.count == ticks)
            #expect(probe.list.scrollView.contentView.bounds.origin.y > 0)
            if benchmark {
                print("Controller \(count) offered cameras + screen, p95 mute \(probe.mute.dropFirst().sorted()[18]), scroll \(probe.scroll.dropFirst().sorted()[18])")
            }
        }
    }

    /// One real H.264 keyframe from VideoToolbox at the given size.
    private func encodedH264Keyframe(width: Int, height: Int, striped: Bool = false) throws -> Data {
        final class FrameBox: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [VideoEncodedFrame] = []
            func append(_ frame: VideoEncodedFrame) {
                lock.lock(); storage.append(frame); lock.unlock()
            }
            var frames: [VideoEncodedFrame] { lock.lock(); defer { lock.unlock() }; return storage }
        }
        let box = FrameBox()
        let encoder = VideoEncoder { box.append($0) }
        let config = VideoEncoderConfiguration(width: width, height: height, frameRate: 30,
                                               bitrate: 1_000_000, keyframeInterval: 60)
        #expect(encoder.start(config) == nil)
        var buffer: CVPixelBuffer?
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
        let pixels = try #require(buffer)
        if striped {
            try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(pixels))
            let stride = CVPixelBufferGetBytesPerRow(pixels)
            for row in 0..<height {
                memset(base.advanced(by: row * stride), row % 12 < 6 ? 32 : 224, stride)
            }
        }
        encoder.encode(pixels, at: CMTime(value: 0, timescale: 90_000))
        encoder.stop()
        return try #require(box.frames.first).data
    }

    @Test func aResolutionChangeUnderTheSameCodecRebuildsTheSession() throws {
        // The offline bridge runs this test first as sender, then as viewer.
        // Without the script, keep the direct VideoToolbox round trip.
        let env = ProcessInfo.processInfo.environment
        let directory = env["PANECORD_TEST_VIDEO_DIR"].map { URL(fileURLWithPath: $0) }
        let receiving = env["PANECORD_TEST_VIDEO_RECEIVE"] == "1"
        func frame(_ width: Int, _ height: Int) throws -> Data {
            let name = "\(width)x\(height).h264"
            if receiving {
                return try Data(contentsOf: #require(directory).appendingPathComponent("received-" + name))
            }
            let data = try encodedH264Keyframe(width: width, height: height, striped: true)
            if let directory {
                try data.write(to: directory.appendingPathComponent("sent-" + name), options: .withoutOverwriting)
            }
            return data
        }
        let small = try frame(320, 240)
        let large = try frame(640, 360)
        let decoder = VideoDecoder()
        defer { decoder.stop() }
        let time = CMTime(value: 0, timescale: 90_000)
        let first = try #require(decoder.decode(small, at: time, codec: .h264))
        #expect(CVPixelBufferGetWidth(first) == 320)
        #expect(CVPixelBufferGetHeight(first) == 240)
        let again = try #require(decoder.decode(small, at: time, codec: .h264))
        #expect(CVPixelBufferGetWidth(again) == 320)
        // Same codec, new parameter sets: the session must be rebuilt, not reused.
        let resized = try #require(decoder.decode(large, at: time, codec: .h264))
        #expect(CVPixelBufferGetWidth(resized) == 640)
        #expect(CVPixelBufferGetHeight(resized) == 360)
        if receiving, let directory {
            try Data("decoded".utf8).write(to: directory.appendingPathComponent("decoded"), options: .withoutOverwriting)
        }
    }

    @Test func parameterFingerprintTracksH265SetsAndIgnoresIncompleteOnes() {
        let sets = [Self.hevcVPS, Self.hevcSPS, Self.hevcPPS]
        let fingerprint = VideoDecoder.parameterFingerprint(from: sets, codec: .h265)
        #expect(fingerprint != nil)
        #expect(VideoDecoder.parameterFingerprint(from: sets, codec: .h265) == fingerprint)
        var changed = Self.hevcSPS
        changed[changed.count - 1] ^= 0xFF
        #expect(VideoDecoder.parameterFingerprint(from: [Self.hevcVPS, changed, Self.hevcPPS], codec: .h265) != fingerprint)
        #expect(VideoDecoder.parameterFingerprint(from: [Self.hevcSPS, Self.hevcPPS], codec: .h265) == nil)
        #expect(VideoDecoder.parameterFingerprint(from: [], codec: .h264) == nil)
    }

    @Test func staleCameraFrameCannotAllocateADecoderOrPublishATile() async throws {
        let service = VideoReceiveService(), factory = FakeDecoderFactory()
        let controller = try await connected(service: service, audio: VideoDecodeAudio(), factory: factory)
        defer { controller.stop() }
        var stale = frame(user: 1, payload: 4)
        stale.generation = 6
        await controller.applyVideoFrames([stale])
        #expect(controller.videoTiles.isEmpty)
        #expect(factory.decoders.isEmpty)
    }

    @Test func aFrozenTileExpiresOnGoodFramesOnlyAndReturns() async throws {
        let service = VideoReceiveService(), audio = VideoDecodeAudio(), factory = FakeDecoderFactory()
        let controller = try await connected(service: service, audio: audio, factory: factory)
        defer { controller.stop() }
        factory.broken.breakPayload(Data([9]))
        let start = ContinuousClock.now
        await controller.applyVideoFrames([frame(user: 11, payload: 1)], now: { start })
        #expect(controller.videoTiles.map(\.user) == [11])

        // Use the same time base for the packet and expiration checks. A busy
        // main actor can otherwise skip the final tick of a wall-clock loop.
        for tick in 1...20 {
            let time = start + .milliseconds(tick * 100)
            await controller.applyVideoFrames([frame(user: 11, payload: 9)], now: { time })
            controller.expireStaleVideo(now: time)
        }
        #expect(controller.videoDecodeFailures == 20)
        #expect(controller.videoTiles.map(\.user) == [11])
        controller.expireStaleVideo(now: start + .milliseconds(2_001))
        #expect(controller.videoTiles.isEmpty, "the frozen tile expired despite arriving packets")

        await service.queue([frame(user: 11, payload: 1)])
        await controller.drainVideoFrames()
        #expect(controller.videoTiles.map(\.user) == [11], "a good frame brings the tile back without rejoining")
    }

    @Test func theDecoderBudgetIsIndependentOfTheTileCeilingAndReleasesOnLeave() async throws {
        let service = VideoReceiveService(), audio = VideoDecodeAudio(), factory = FakeDecoderFactory()
        let controller = try await connected(service: service, audio: audio, factory: factory)
        // One user who only ever fails must not starve the budget forever.
        factory.broken.breakPayload(Data([9]))
        await service.queue([frame(user: 99, payload: 9)])
        await controller.drainVideoFrames()
        // More good users than the ceiling: live decoders stay within budget.
        await service.queue((1...8).map { frame(user: Snowflake($0), payload: 1) })
        await controller.drainVideoFrames()
        #expect(factory.decoders.filter(\.isRunning).count <= VideoTileRule.maximumTiles)
        #expect(controller.videoTiles.count == VideoTileRule.maximumTiles)

        controller.stop()
        #expect(factory.decoders.allSatisfy { !$0.isRunning }, "every decoder is released on leave")
    }

    @Test func hevcAndH264FramesDoNotShareASession() throws {
        let decoder = VideoDecoder()
        defer { decoder.stop() }
        let time = CMTime(value: 0, timescale: 90_000)
        #expect(decoder.decode(Self.hevcKeyframe, at: time, codec: .h265) != nil)
        // The same bytes read as H.264 carry no SPS/PPS, so nothing decodes…
        #expect(decoder.decode(Self.hevcKeyframe, at: time, codec: .h264) == nil)
        // …and switching back rebuilds the HEVC session from the keyframe.
        #expect(decoder.decode(Self.hevcKeyframe, at: time, codec: .h265) != nil)
        // A lone HEVC picture without parameter sets cannot start a session.
        let bare = Data([0, 0, 0, 1]) + Self.hevcPicture
        let fresh = VideoDecoder()
        defer { fresh.stop() }
        #expect(fresh.decode(bare, at: time, codec: .h265) == nil)
    }

    @Test func codecNamesMapFromTheWire() {
        #expect(VideoCodec(wireName: "H265") == .h265)
        #expect(VideoCodec(wireName: "h265") == .h265)
        #expect(VideoCodec(wireName: "H264") == .h264)
        #expect(VideoCodec(wireName: "AV1") == .h264)
        #expect(VideoCodec(wireName: "") == .h264)
        // H.265 is receive-only: an encoder configuration naming it is refused.
        let configuration = VideoEncoderConfiguration(width: 320, height: 240,
                                                      frameRate: 30, bitrate: 1_000_000,
                                                      keyframeInterval: 60, codec: .h265)
        #expect(configuration.rejection == .codecNotEncodable)
        #expect(VideoDecoder.hevcHardwareDecodeSupported == VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC))
    }

    @Test func theDrainDecodesHevcFramesWithTheirCodec() async throws {
        let service = VideoReceiveService(), audio = VideoDecodeAudio(), factory = FakeDecoderFactory()
        let controller = try await connected(service: service, audio: audio, factory: factory)
        var frame = frame(user: 11, payload: 5)
        frame.codec = .h265
        await service.queue([frame])

        await controller.drainVideoFrames()

        #expect(controller.videoTiles.map(\.user) == [11])
        #expect(factory.decoders.first?.decodedCodecs == [.h265])
        controller.stop()
    }
}

@MainActor private final class VideoControlProbe {
    weak var controller: VoiceController?
    var mute: [Duration] = []
    var scroll: [Duration] = []
    let list = MessageListController()
    var lastTime: Int64 = -1
    var screenCount = 0

    init() {
        let author = User(id: 1, username: "local", displayName: "Local", avatarHue: 0)
        let rows = (1...200).map {
            Message(id: Snowflake($0), channelID: 108, author: author, content: "Row \($0)",
                    timestamp: Date(timeIntervalSince1970: Double($0 * 60)))
        }
        list.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        list.scrollView.tile()
        list.update(channelID: 108, items: Timeline.build(rows), revision: 1, change: .reload,
                    rowContext: RowContext(density: .cozy, accent: .monochrome, meID: nil,
                                           roleColors: [:], displayNames: [:]), topInset: 0, bottomInset: 0)
    }

    func record(_ time: ContinuousClock.Instant, stamp: Int64) {
        if stamp % 3000 == 1 { screenCount += 1
            return
        }
        guard stamp != lastTime, let controller else { return }
        lastTime = stamp
        controller.setControls(muted: true, deafened: false)
        mute.append(time.duration(to: .now))
        let view = list.scrollView
        view.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(mute.count * 55)))
        view.reflectScrolledClipView(view.contentView)
        view.layoutSubtreeIfNeeded()
        scroll.append(time.duration(to: .now))
    }
}

private final class ProbedVideoDecoder: VideoFrameDecoding {
    let decoder = VideoDecoder()
    let probe: VideoControlProbe
    init(probe: VideoControlProbe) { self.probe = probe }
    var isRunning: Bool { decoder.isRunning }
    func stop() { decoder.stop() }
    func decode(_ data: Data, at timestamp: CMTime, codec: VideoCodec) -> CVPixelBuffer? {
        let started = ContinuousClock.now
        Task { @MainActor in
            probe.record(started, stamp: timestamp.value)
        }
        return decoder.decode(data, at: timestamp, codec: codec)
    }
}
