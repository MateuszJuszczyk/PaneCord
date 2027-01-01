@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import PaneCordKit

@Suite struct VoiceAudioEngineTests {
    @Test func captureCopiesOnlyLiveFramesAndRejectsAnIncompletePlane() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_024))
        let copied = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        copied.frameLength = 480
        input.frameLength = 480
        let samples = try #require(input.floatChannelData)
        samples[0].update(repeating: 0.25, count: 1_024)
        samples[1].update(repeating: -0.5, count: 1_024)
        let planes = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
        let output = UnsafeMutableAudioBufferListPointer(copied.mutableAudioBufferList)
        let original = planes[1].mDataByteSize
        defer { planes[1].mDataByteSize = original }
        planes[1].mDataByteSize = 1_024 * 4
        try #require(VoiceAudioEngine.copyPlanes(planes, into: output))
        #expect(copied.frameLength == 480 && copied.frameCapacity == 480)
        #expect(copied.floatChannelData?[0][479] == 0.25)
        #expect(copied.floatChannelData?[1][479] == -0.5)
        planes[1].mDataByteSize = original - 4
        #expect(!VoiceAudioEngine.copyPlanes(planes, into: output))
    }

    /// A tap delivers up to 100 ms at once, so the first buffer after unmuting holds speech from
    /// while the microphone was still muted.
    @Test func nothingRecordedBeforeUnmutingIsSent() throws {
        let queue = DispatchQueue(label: "VoiceAudioEngineTests.unmute")
        let engine = VoiceAudioEngine(captureQueue: queue) { _ in }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let output = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
        let gate = VoiceCaptureGate()
        let received = CapturedVoiceFrames()
        let processor = try #require(CaptureProcessor(inputFormat: format, outputFormat: output, gate: gate) { received.append($0) })
        let start = mach_absolute_time()
        func host(_ milliseconds: Double) -> UInt64 {
            let offset = AVAudioTime.hostTime(forSeconds: abs(milliseconds) / 1_000)
            return milliseconds < 0 ? start - offset : start + offset
        }
        gate.set(.closed)
        gate.set(PushToTalkGate(mode: .pushToTalk, held: true), now: host(60))
        let interval = try #require(gate.openInterval)
        // 100 ms: loud while muted, then quiet from the moment of unmuting.
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let samples = try #require(buffer.floatChannelData?[0])
        for frame in 0..<4_800 { samples[frame] = frame < 2_880 ? 0.9 : 0.1 }
        let skipped = gate.framesBeforeOpening(start: start, frames: 4_800, sampleRate: 48_000)
        #expect((2_880...2_881).contains(skipped))
        engine.accept(buffer, skipping: skipped, interval: interval, generation: 0, processor: processor)
        queue.sync {}
        let sent = received.snapshot().flatMap(\.self)
        #expect(!sent.isEmpty)
        #expect(sent.allSatisfy { abs(Int($0)) < 8_000 }, "speech from before unmuting")
        // Wholly before, and wholly after.
        #expect(gate.framesBeforeOpening(start: host(-50), frames: 4_800, sampleRate: 48_000) == 4_800)
        #expect(gate.framesBeforeOpening(start: host(60), frames: 4_800, sampleRate: 48_000) == 0)
    }

    /// Audio that piled up while a device restarted must not delay the rest of the call.
    @Test func aBacklogDoesNotStayAsDelay() {
        let queue = VoiceSampleQueue(capacity: 48_000 * 2, prebufferFrames: 1_920, maximumFrames: VoicePlayback.callMaximumFrames)
        var left = [Float](repeating: 0, count: 960), right = left
        for tick in 1...40 { queue.append([Int16](repeating: Int16(tick * 100), count: 1_920)) } // 800 ms at once
        queue.append([Int16](repeating: 20_000, count: 1_920)) // The newest frame.
        var reads = 0
        while reads < 100, (left.max() ?? 0) < 0.5 {
            queue.read(left: &left, right: &right, frames: 960)
            reads += 1
        }
        #expect(reads <= VoicePlayback.callMaximumFrames / 960 + 1, "the newest frame plays within the allowed delay")
        // The core's whole backlog at once is not cut.
        let burst = VoiceSampleQueue(capacity: 48_000 * 2, prebufferFrames: 1_920, maximumFrames: VoicePlayback.callMaximumFrames)
        for _ in 0..<12 { burst.append([Int16](repeating: 10_000, count: 1_920)) }
        var played = 0
        for _ in 0..<20 {
            burst.read(left: &left, right: &right, frames: 960)
            played += left.filter { $0 > 0.2 }.count
        }
        #expect(played > 12 * 960 - 480)
    }

    @Test func stalledCaptureWorkerBoundsCopiesAndRejectsAnOldPress() throws {
        let queue = DispatchQueue(label: "VoiceAudioEngineTests.capture")
        let engine = VoiceAudioEngine(captureQueue: queue) { _ in }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let output = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                                channels: 2, interleaved: true))
        let gate = VoiceCaptureGate()
        let received = CapturedVoiceFrames()
        let processor = try #require(CaptureProcessor(inputFormat: format, outputFormat: output, gate: gate) {
            received.append($0)
        })
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        input.frameLength = 960
        let samples = try #require(input.floatChannelData?[0])
        samples.update(repeating: 0.25, count: 960)
        let open = PushToTalkGate(mode: .pushToTalk, held: true)
        gate.set(open)
        let interval = try #require(gate.openInterval)
        for close in [true, false] {
            let press = try #require(gate.openInterval)
            queue.suspend()
            for _ in 0..<100 {
                engine.accept(input, interval: press, generation: 0, processor: processor)
            }
            if close { gate.set(.closed); gate.set(open) }
            queue.resume()
            queue.sync {}
            #expect(received.snapshot().count == (close ? 0 : 8))
        }
        engine.accept(input, interval: interval, generation: 0, processor: processor)
        engine.accept(input, interval: try #require(gate.openInterval), generation: 1, processor: processor)
        queue.sync {}
        #expect(received.snapshot().count == 8)
    }

    @Test(arguments: [44_100, 48_000], [1, 2])
    func converterMaintainsTwentyMillisecondCadence(rate: Int, channels: Int) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: UInt32(channels)))
        let output = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                                channels: 2, interleaved: true))
        let received = CapturedVoiceFrames()
        let queue = DispatchQueue(label: "VoiceAudioEngineTests.cadence")
        let engine = VoiceAudioEngine(captureQueue: queue) { _ in }
        let gate = VoiceCaptureGate()
        let interval = try #require(gate.openInterval)
        let processor = try #require(CaptureProcessor(inputFormat: format, outputFormat: output, gate: gate) {
            received.append($0)
        })
        let size = AVAudioFrameCount(rate / 50)
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size))
        input.frameLength = size
        for index in 0..<channels {
            let channel = try #require(input.floatChannelData?[index])
            channel.update(repeating: 0.25, count: Int(size))
        }
        for tick in 0..<51 where tick != 17 {
            engine.accept(input, interval: interval, generation: 0, processor: processor)
            queue.sync {}
        }
        let frames = received.snapshot()
        #expect((49...50).contains(frames.count))
        #expect(frames.allSatisfy { $0.count == 1_920 && $0.contains { $0 != 0 } })
    }

    @Test func assemblerPreservesPartialAndMultipleFrames() {
        var assembler = VoiceFrameAssembler()
        #expect(assembler.append(Array(repeating: 1, count: 100)).isEmpty)
        let frames = assembler.append(Array(repeating: 2, count: 3_900))
        #expect(frames.count == 2)
        #expect(frames[0].count == 1_920)
        #expect(frames[0].prefix(100).allSatisfy { $0 == 1 })
        #expect(frames[1].allSatisfy { $0 == 2 })
        let tail = assembler.append(Array(repeating: 3, count: 1_760))
        #expect(tail.count == 1)
        #expect(tail[0].prefix(160).allSatisfy { $0 == 2 })
    }

    @Test func aBufferAcceptedBeforeTheGateClosedNeverEmitsAfterwards() throws {
        let inputFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let outputFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
        let converter = try #require(AVAudioConverter(from: inputFormat, to: outputFormat))
        let gate = VoiceCaptureGate()
        gate.set(.closed)
        let received = CapturedVoiceFrames()
        let processor = CaptureProcessor(converter: converter, outputFormat: outputFormat, gate: gate) { received.append($0) }
        func buffer(_ value: Float, frames: Int) throws -> AVAudioPCMBuffer {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = AVAudioFrameCount(frames)
            let channel = try #require(buffer.floatChannelData?[0])
            for index in 0..<frames { channel[index] = value }
            return buffer
        }

        // Accepted by the tap while open, processed after the gate closed:
        // the worker-side recheck drops it (the release tail stays silent).
        gate.set(PushToTalkGate(mode: .pushToTalk, held: true))
        let accepted = try #require(gate.openInterval)
        processor.process(try buffer(0.5, frames: 480), acceptedDuring: accepted)
        #expect(received.snapshot().isEmpty, "960 samples are only half a frame so far")
        gate.set(.closed)
        processor.process(try buffer(0.5, frames: 480))
        #expect(received.snapshot().isEmpty, "nothing emits after the gate closed")

        // The pre-close partial frame was discarded with the drop: after
        // reopening, a full new frame's worth of samples is needed again.
        gate.set(PushToTalkGate(mode: .pushToTalk, held: true))
        processor.process(try buffer(0.5, frames: 960), acceptedDuring: accepted)
        #expect(received.snapshot().isEmpty, "reopening must not admit queued audio from a previous press")
        processor.process(try buffer(0.25, frames: 480))
        #expect(received.snapshot().isEmpty, "stale partial samples do not complete a frame")
        processor.process(try buffer(0.25, frames: 480))
        let frames = received.snapshot()
        #expect(frames.count == 1)
        #expect(frames.first?.count == 1_920)
        #expect(frames.first?.allSatisfy { $0 > 7_000 && $0 < 9_000 } == true)
    }

    @Test func converterProducesStereoTwentyMillisecondFrames() throws {
        let inputFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let outputFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
        let converter = try #require(AVAudioConverter(from: inputFormat, to: outputFormat))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 4_410))
        input.frameLength = 4_410
        let channel = try #require(input.floatChannelData?[0])
        for index in 0..<4_410 { channel[index] = 0.25 }
        let received = CapturedVoiceFrames()
        let processor = CaptureProcessor(converter: converter, outputFormat: outputFormat) { received.append($0) }
        processor.process(input)
        let frames = received.snapshot()
        #expect(frames.count >= 4)
        #expect(frames.allSatisfy { $0.count == 1_920 })
        #expect(frames.flatMap { $0 }.contains { $0 != 0 })
    }

    @Test func stereoChannelMapCoversMonoStereoAndMultiChannel() {
        #expect(CaptureProcessor.stereoChannelMap(forInputChannels: 1) == [0, 0])
        #expect(CaptureProcessor.stereoChannelMap(forInputChannels: 2) == [0, 1])
        #expect(CaptureProcessor.stereoChannelMap(forInputChannels: 3) == [0, 0])
        #expect(CaptureProcessor.stereoChannelMap(forInputChannels: 9) == [0, 0])
    }

    @Test func converterMapsMultiChannelDiscreteVoiceProcessingInputToNonZeroStereo() throws {
        // Apple Silicon MacBook Pro VPIO exposes a 7-9 channel discrete layout where
        // AVAudioConverter's default channelMap is [-1, -1] (pure silence).
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 9))
        let inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
        let outputFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
        let received = CapturedVoiceFrames()
        let processor = try #require(CaptureProcessor(inputFormat: inputFormat, outputFormat: outputFormat) { received.append($0) })
        let input = try #require(AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 960))
        input.frameLength = 960
        let ch0 = try #require(input.floatChannelData?[0])
        for i in 0..<960 { ch0[i] = 0.5 }
        processor.process(input)
        let frames = received.snapshot()
        #expect(frames.count == 1)
        #expect(frames[0].count == 1_920)
        #expect(frames[0].allSatisfy { $0 > 15_000 })
    }

    @Test func restartIsNeededOnlyWhenTheResolvedDevicesOrProcessingChange() {
        var settings = VoiceDeviceSettings()
        settings.inputUID = "headset"
        var devices: [String: AudioDeviceID] = ["headset": 7]
        func resolve() -> (config: VoiceEngineConfig, missing: String?) {
            VoiceEngineConfig.resolve(settings, deviceID: { devices[$0] }, defaultInput: 1, defaultOutput: 2)
        }

        let plugged = resolve()
        #expect(plugged.config.input == 7)
        #expect(plugged.missing == nil)
        settings.outputVolume = 0.5
        #expect(resolve().config == plugged.config)

        devices = [:]
        let unplugged = resolve()
        #expect(unplugged.config.input == nil)
        #expect(unplugged.config.output == 2)
        #expect(!unplugged.config.voiceProcessing)
        #expect(unplugged.missing != nil)
        #expect(unplugged.config != plugged.config)

        devices = ["headset": 7]
        #expect(resolve().config != unplugged.config)
        #expect(resolve().config == plugged.config)
    }

    @Test func listenOnlyNeverCreatesADuplexRouteOrFallsBackToAnotherInput() {
        for uid in [nil, "present", "missing"] as [String?] {
            var settings = VoiceDeviceSettings()
            settings.inputUID = uid
            settings.echoCancellation = true
            let route = VoiceEngineConfig.resolve(settings, deviceID: { $0 == "present" ? 9 : nil },
                                                   defaultInput: 7, defaultOutput: 7, captureAllowed: false)
            #expect(route.config.input == nil && !route.config.voiceProcessing)
            #expect(route.config.output == 7)
            #expect(route.missing == nil)
        }
    }

    @Test func onlySystemDefaultCanFollowANewMicrophone() {
        var settings = VoiceDeviceSettings()
        func resolve(_ input: AudioDeviceID?) -> VoiceEngineConfig {
            VoiceEngineConfig.resolve(settings, deviceID: { _ in 5 },
                                      defaultInput: input, defaultOutput: 2).config
        }
        #expect(resolve(5).followsSystem)
        #expect(resolve(6).input == 6)
        #expect(!resolve(nil).voiceProcessing)
        settings.inputUID = "selected"
        #expect(!resolve(5).followsSystem)
        #expect(resolve(6).input == 5)
        #expect(resolve(nil).input == 5)
        // A headset can still be enumerated as a speaker with no input stream.
        let outputOnly = VoiceEngineConfig.resolve(settings, deviceID: { _ in 5 },
                                                   defaultInput: 6, defaultOutput: 5, hasInput: { $0 != 5 })
        #expect(outputOnly.config.input == nil && outputOnly.config.output == 5)
        #expect(!outputOnly.config.voiceProcessing)
    }

    @Test func playbackDropsOldestFramesAndPadsSilence() {
        let queue = VoiceSampleQueue(capacity: 4)
        queue.append([1, 2, 3, 4])
        queue.append([5, 6, 7]) // incomplete stereo frame is ignored
        var left = [Float](repeating: -1, count: 3)
        var right = [Float](repeating: -1, count: 3)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                queue.read(left: l.baseAddress!, right: r.baseAddress!, frames: 3)
            }
        }
        let expectedLeft: [Float] = [3.0 / 32768, 5.0 / 32768, 0]
        let expectedRight: [Float] = [4.0 / 32768, 6.0 / 32768, 0]
        #expect(left == expectedLeft)
        #expect(right == expectedRight)
    }

    @Test func oversizedPlaybackKeepsNewestAndClearEmpties() {
        let queue = VoiceSampleQueue(capacity: 4)
        queue.append([1, 2, 3, 4, 5, 6])
        var left = [Float](repeating: 0, count: 2)
        var right = [Float](repeating: 0, count: 2)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                queue.read(left: l.baseAddress!, right: r.baseAddress!, frames: 2)
            }
        }
        let expectedLeft: [Float] = [3.0 / 32768, 5.0 / 32768]
        let expectedRight: [Float] = [4.0 / 32768, 6.0 / 32768]
        #expect(left == expectedLeft)
        #expect(right == expectedRight)
        queue.append([1, 2])
        queue.clear()
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                queue.read(left: l.baseAddress!, right: r.baseAddress!, frames: 2)
            }
        }
        #expect(left == [0, 0])
        #expect(right == [0, 0])
    }

    /// Twenty phrases of 400 ms with pauses between them. Each 20 ms tick reaches the queue up to
    /// 15 ms late and the device pulls 512 frames at a time, so no phrase may have a hole.
    @Test func jitteredPhrasesPlayWithoutHoles() {
        let playback = VoicePlayback()
        var random = RepeatableJitter(state: 7)
        var arrivals: [Double] = []
        for phrase in 0..<20 {
            for tick in 0..<20 {
                let late = Int(random.next() % 16)
                arrivals.append(Double(phrase * 700 + tick * 20 + late))
            }
        }
        var next = 0, heard: [Float] = []
        for block in 0..<1_400 {
            while next < arrivals.count, arrivals[next] <= Double(block) * 512 / 48 {
                playback.call.append([Int16](repeating: 8_192, count: 1_920))
                next += 1
            }
            heard += render(playback, frames: 512).left
        }
        var pieces = 0, silent = true
        for sample in heard {
            if silent, sample != 0 { pieces += 1 }
            silent = sample == 0
        }
        #expect(pieces == 20, "20 phrases were heard as \(pieces) pieces")
    }

    @Test func aPhraseThatRunsDryFadesInsteadOfClicking() {
        let playback = VoicePlayback()
        playback.call.append([Int16](repeating: 16_384, count: 1_920 * 2))
        let heard = (0..<8).flatMap { _ in render(playback, frames: 512).left }
        let steps: [Float] = zip(heard, heard.dropFirst()).map { (a: Float, b: Float) in abs(b - a) }
        #expect((heard.max() ?? 0) == 0.5)
        #expect(heard.last == 0)
        #expect((steps.max() ?? 1) < 0.01)
    }

    @Test func aPhraseShorterThanThePrebufferStillPlays() {
        let playback = VoicePlayback()
        playback.call.append([Int16](repeating: 8_192, count: 1_920))
        let heard = (0..<8).flatMap { _ in render(playback, frames: 512).left }
        #expect(heard.contains(0.25))
    }

    private func render(_ playback: VoicePlayback, frames: Int) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: frames), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                playback.read(left: l.baseAddress!, right: r.baseAddress!, frames: frames)
            }
        }
        return (left, right)
    }

    @Test func screenPlaybackMixesWithCallAndClearsIndependently() {
        let playback = VoicePlayback(callPrebufferFrames: 0)
        var left = [Float](repeating: 0, count: 2)
        var right = [Float](repeating: 0, count: 2)

        func render() {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    playback.read(left: l.baseAddress!, right: r.baseAddress!, frames: l.count)
                }
            }
        }

        playback.call.append([30_000, -30_000, 1_024, -2_048, 4_096, -8_192])
        playback.screen.append([20_000, -20_000, 4_096, 8_192, 16_384, 16_384])
        render()
        #expect(left == [1, 0.15625])
        #expect(right == [-1, 0.1875])

        playback.screen.clear()
        render()
        #expect(left == [0.125, 0])
        #expect(right == [-0.25, 0])

        playback.call.append([4_096, 8_192])
        playback.screen.append([8_192, 4_096])
        playback.clear()
        render()
        #expect(left == [0, 0])
        #expect(right == [0, 0])
    }

    @Test func configurationChangeObserverIsThreadSafeDuringStop() async {
        let engine = VoiceAudioEngine { _ in }
        let target = AVAudioEngine()
        engine.observeConfigurationChange(on: target)
        let invocations = CapturedCount()
        engine.onConfigurationChange = { invocations.increment() }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for _ in 0..<200 {
                    NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: target)
                }
            }
            group.addTask {
                for i in 0..<200 {
                    if i.isMultiple(of: 2) {
                        engine.onConfigurationChange = { invocations.increment() }
                    } else {
                        engine.onConfigurationChange = nil
                    }
                }
            }
            group.addTask {
                for _ in 0..<40 {
                    engine.observeConfigurationChange(on: target)
                    engine.stop()
                }
            }
        }
        engine.stop()
        let afterStop = CapturedCount()
        engine.onConfigurationChange = { afterStop.increment() }
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: target)
        #expect(afterStop.snapshot() == 0)
    }
}

private final class CapturedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.withLock { value += 1 } }
    func snapshot() -> Int { lock.withLock { value } }
}

private final class CapturedVoiceFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [[Int16]] = []
    func append(_ frame: [Int16]) { lock.lock(); defer { lock.unlock() }; frames.append(frame) }
    func snapshot() -> [[Int16]] { lock.lock(); defer { lock.unlock() }; return frames }
}

/// A repeatable generator, so the jitter is the same on every run.
struct RepeatableJitter {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
    }
}
