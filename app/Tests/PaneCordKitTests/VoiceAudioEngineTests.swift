@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import PaneCordKit

@Suite struct VoiceAudioEngineTests {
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
        #expect(unplugged.config.input == 1)
        #expect(unplugged.missing != nil)
        #expect(unplugged.config != plugged.config)

        devices = ["headset": 7]
        #expect(resolve().config != unplugged.config)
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

    @Test func screenPlaybackMixesWithCallAndClearsIndependently() {
        let playback = VoicePlayback()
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
}

private final class CapturedVoiceFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [[Int16]] = []
    func append(_ frame: [Int16]) { lock.lock(); defer { lock.unlock() }; frames.append(frame) }
    func snapshot() -> [[Int16]] { lock.lock(); defer { lock.unlock() }; return frames }
}
