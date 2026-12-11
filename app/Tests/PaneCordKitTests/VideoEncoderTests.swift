import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import PaneCordKit

@Suite struct VideoEncoderTests {
    private let sane = VideoEncoderConfiguration(width: 1280,
                                                 height: 720,
                                                 frameRate: 30,
                                                 bitrate: 2_500_000,
                                                 keyframeInterval: 60)

    private func configuration(width: Int = 1280,
                               height: Int = 720,
                               frameRate: Int = 30,
                               bitrate: Int = 2_500_000,
                               keyframeInterval: Int = 60) -> VideoEncoderConfiguration {
        VideoEncoderConfiguration(width: width,
                                  height: height,
                                  frameRate: frameRate,
                                  bitrate: bitrate,
                                  keyframeInterval: keyframeInterval)
    }

    @Test func stalledEncoderRetainsOnlyThreeNewestFrames() throws {
        final class Times: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Double] = []
            func record(_ time: CMTime) { lock.lock(); values.append(time.seconds); lock.unlock() }
            var snapshot: [Double] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let queue = DispatchQueue(label: "VideoEncoderTests.stalled")
        let times = Times()
        let encoder = VideoEncoder(queue: queue) { times.record($0.presentationTime) }
        #expect(encoder.start(configuration(width: 320, height: 240)) == nil)
        try #require(encoder.isRunning)
        var buffer: CVPixelBuffer?
        _ = CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixel = try #require(buffer)
        queue.suspend()
        for index in 0..<120 {
            encoder.encode(pixel, at: CMTime(value: Int64(index), timescale: 1))
        }
        queue.resume()
        let elapsed = ContinuousClock().measure { encoder.stop() }
        print("VideoEncoder 120 submitted, delivered \(times.snapshot.count), stop \(elapsed)")
        #expect(times.snapshot == [117, 118, 119])
    }

    @Test func aSaneConfigurationIsAccepted() {
        #expect(sane.rejection == nil)
        #expect(sane.isValid)
    }

    @Test func aZeroDimensionIsRejected() {
        let zero = configuration(width: 0)
        #expect(zero.rejection == .dimensionOutOfRange(width: 0, height: 720))
        #expect(!zero.isValid)
        #expect(configuration(height: 0).rejection == .dimensionOutOfRange(width: 1280, height: 0))
    }

    @Test func anAbsurdDimensionIsRejected() {
        #expect(configuration(width: 16_384).rejection == .dimensionOutOfRange(width: 16_384, height: 720))
        #expect(configuration(height: 8).rejection == .dimensionOutOfRange(width: 1280, height: 8))
    }

    @Test func anOddDimensionIsRejected() {
        #expect(configuration(width: 1281).rejection == .oddDimension(width: 1281, height: 720))
        #expect(configuration(height: 721).rejection == .oddDimension(width: 1280, height: 721))
    }

    @Test func aFrameRateOutsideTheRangeIsRejected() {
        #expect(configuration(frameRate: 0).rejection == .frameRateOutOfRange(0))
        #expect(configuration(frameRate: 240).rejection == .frameRateOutOfRange(240))
    }

    @Test func aZeroBitrateIsRejected() {
        #expect(configuration(bitrate: 0).rejection == .bitrateOutOfRange(0))
        #expect(configuration(bitrate: -1).rejection == .bitrateOutOfRange(-1))
        #expect(configuration(bitrate: 100_000_000).rejection == .bitrateOutOfRange(100_000_000))
    }

    @Test func aKeyframeIntervalOutsideTheRangeIsRejected() {
        #expect(configuration(keyframeInterval: 0).rejection == .keyframeIntervalOutOfRange(0))
        #expect(configuration(keyframeInterval: 10_000).rejection == .keyframeIntervalOutOfRange(10_000))
    }

    @Test func everyRejectionExplainsItself() {
        let rejections: [VideoEncoderConfigurationRejection] = [
            .dimensionOutOfRange(width: 0, height: 0),
            .oddDimension(width: 1, height: 1),
            .frameRateOutOfRange(0),
            .bitrateOutOfRange(0),
            .keyframeIntervalOutOfRange(0),
        ]
        for rejection in rejections {
            #expect(!rejection.message.isEmpty)
        }
    }

    @Test func theFirstFrameIsEncoded() {
        var pacing = VideoFramePacing(frameRate: 30)
        let first = pacing.shouldEncode(at: CMTime(value: 0, timescale: 600))
        #expect(first)
    }

    @Test func aFrameThatArrivesTooSoonIsDropped() {
        var pacing = VideoFramePacing(frameRate: 30)
        let first = pacing.shouldEncode(at: CMTime(value: 0, timescale: 600))
        let soon = pacing.shouldEncode(at: CMTime(value: 10, timescale: 600))
        let stillSoon = pacing.shouldEncode(at: CMTime(value: 19, timescale: 600))
        #expect(first)
        #expect(!soon)
        #expect(!stillSoon)
    }

    @Test func aFrameThatArrivesLateEnoughIsEncoded() {
        var pacing = VideoFramePacing(frameRate: 30)
        let first = pacing.shouldEncode(at: CMTime(value: 0, timescale: 600))
        let onTime = pacing.shouldEncode(at: CMTime(value: 20, timescale: 600))
        let tooSoon = pacing.shouldEncode(at: CMTime(value: 30, timescale: 600))
        let next = pacing.shouldEncode(at: CMTime(value: 40, timescale: 600))
        #expect(first)
        #expect(onTime)
        #expect(!tooSoon)
        #expect(next)
    }

    @Test func aSixtyHertzCameraFeedsAThirtyFpsEncoderEveryOtherFrame() {
        var pacing = VideoFramePacing(frameRate: 30)
        var encoded = 0
        for frame in 0..<60 {
            if pacing.shouldEncode(at: CMTime(value: CMTimeValue(frame), timescale: 60)) { encoded += 1 }
        }
        #expect(encoded == 30)
    }

    @Test func aTimestampThatGoesBackwardsIsEncodedAndBecomesTheReference() {
        var pacing = VideoFramePacing(frameRate: 30)
        let first = pacing.shouldEncode(at: CMTime(value: 100, timescale: 600))
        let backwards = pacing.shouldEncode(at: CMTime(value: 0, timescale: 600))
        let tooSoon = pacing.shouldEncode(at: CMTime(value: 10, timescale: 600))
        let next = pacing.shouldEncode(at: CMTime(value: 20, timescale: 600))
        #expect(first)
        #expect(backwards)
        #expect(!tooSoon)
        #expect(next)
    }

    @Test func aTimestampThatIsNotNumericIsEncoded() {
        var pacing = VideoFramePacing(frameRate: 30)
        let invalid = pacing.shouldEncode(at: .invalid)
        let first = pacing.shouldEncode(at: CMTime(value: 0, timescale: 600))
        #expect(invalid)
        #expect(first)
    }

    @Test func aFreshMachineIsIdle() {
        let machine = VideoEncoderStateMachine()
        #expect(machine.state == .idle)
        #expect(!machine.isRunning)
    }

    @Test func configuringThenRunningIsLegal() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        #expect(began)
        #expect(machine.state == .configuring)
        let finished = machine.finishConfiguration()
        #expect(finished)
        #expect(machine.state == .running)
        #expect(machine.isRunning)
    }

    @Test func runningCannotBeReachedWithoutConfiguring() {
        var machine = VideoEncoderStateMachine()
        let finished = machine.finishConfiguration()
        #expect(!finished)
        #expect(machine.state == .idle)
    }

    @Test func aSecondConfigurationIsRefused() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        let again = machine.beginConfiguration()
        #expect(began)
        #expect(!again)
        #expect(machine.state == .configuring)
    }

    @Test func aRunningEncoderCannotBeReconfigured() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        let finished = machine.finishConfiguration()
        let again = machine.beginConfiguration()
        #expect(began)
        #expect(finished)
        #expect(!again)
        #expect(machine.state == .running)
    }

    @Test func stoppingReturnsToIdle() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        let finished = machine.finishConfiguration()
        let stopped = machine.stop()
        #expect(began)
        #expect(finished)
        #expect(stopped)
        #expect(machine.state == .idle)
    }

    @Test func stoppingWhileConfiguringReturnsToIdle() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        let stopped = machine.stop()
        #expect(began)
        #expect(stopped)
        #expect(machine.state == .idle)
    }

    @Test func stoppingAnIdleEncoderIsRefused() {
        var machine = VideoEncoderStateMachine()
        let stopped = machine.stop()
        #expect(!stopped)
        #expect(machine.state == .idle)
    }

    @Test func aFailureCarriesItsReason() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        let failed = machine.fail("VideoToolbox refused the session.")
        #expect(began)
        #expect(failed)
        #expect(machine.state == .failed("VideoToolbox refused the session."))
        #expect(!machine.isRunning)
    }

    @Test func aRunningEncoderCanFail() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        let finished = machine.finishConfiguration()
        let failed = machine.fail("VideoToolbox refused a frame.")
        #expect(began)
        #expect(finished)
        #expect(failed)
        #expect(machine.state == .failed("VideoToolbox refused a frame."))
    }

    @Test func anIdleEncoderCannotFail() {
        var machine = VideoEncoderStateMachine()
        let failed = machine.fail("nothing to fail")
        #expect(!failed)
        #expect(machine.state == .idle)
    }

    @Test func aFailedEncoderCannotRunReconfigureOrStop() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        let failed = machine.fail("boom")
        let reconfigured = machine.beginConfiguration()
        let finished = machine.finishConfiguration()
        let stopped = machine.stop()
        #expect(began)
        #expect(failed)
        #expect(!reconfigured)
        #expect(!finished)
        #expect(!stopped)
        #expect(machine.state == .failed("boom"))
    }

    @Test func resettingAFailureReturnsToIdle() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        let failed = machine.fail("boom")
        let reset = machine.reset()
        #expect(began)
        #expect(failed)
        #expect(reset)
        #expect(machine.state == .idle)
        let reconfigured = machine.beginConfiguration()
        #expect(reconfigured)
    }

    @Test func resettingARunningEncoderIsRefused() {
        var machine = VideoEncoderStateMachine()
        let began = machine.beginConfiguration()
        let finished = machine.finishConfiguration()
        let reset = machine.reset()
        #expect(began)
        #expect(finished)
        #expect(!reset)
        #expect(machine.state == .running)
    }

    @Test func anInvalidConfigurationIsRefusedBeforeASessionIsCreated() {
        let encoder = VideoEncoder { _ in }
        let rejection = encoder.start(configuration(width: 0, height: 0))
        #expect(rejection == .dimensionOutOfRange(width: 0, height: 0))
        #expect(encoder.state == .idle)
        #expect(!encoder.isRunning)
    }

    @Test func annexBConversionPrependsParameterSetsAndReplacesLengthPrefixes() throws {
        let sps = Data([0x67, 0x4D, 0x00, 0x1F])
        let pps = Data([0x68, 0xEE, 0x3C, 0x80])
        let sei = Data([0x06, 0x05, 0x01])
        let idr = Data([0x65, 0x88, 0x84, 0x21])
        var avcc = Data()
        for nal in [sei, idr] {
            var length = UInt32(nal.count).bigEndian
            avcc.append(Data(bytes: &length, count: 4))
            avcc.append(nal)
        }

        let keyframe = try #require(VideoAnnexB.convert(avcc: avcc,
                                                        nalUnitHeaderLength: 4,
                                                        parameterSets: [sps, pps]))
        #expect(keyframe.starts(with: Data([0x00, 0x00, 0x00, 0x01])))
        let units = VideoNALUnits.parse(keyframe)
        #expect(units == [sps, pps, sei, idr])

        // If SPS and PPS are already inline, they are not duplicated.
        var inlineAvcc = Data()
        for nal in [sps, pps, idr] {
            var length = UInt16(nal.count).bigEndian
            inlineAvcc.append(Data(bytes: &length, count: 2))
            inlineAvcc.append(nal)
        }
        let deduped = try #require(VideoAnnexB.convert(avcc: inlineAvcc,
                                                       nalUnitHeaderLength: 2,
                                                       parameterSets: [sps, pps]))
        #expect(VideoNALUnits.parse(deduped) == [sps, pps, idr])

        // Delta frames carry no parameter sets and still get start codes.
        var deltaAvcc = Data([UInt8(idr.count)])
        deltaAvcc.append(Data([0x41, 0x9A, 0x01, 0x02]))
        let delta = try #require(VideoAnnexB.convert(avcc: deltaAvcc,
                                                     nalUnitHeaderLength: 1,
                                                     parameterSets: []))
        #expect(delta == Data([0x00, 0x00, 0x00, 0x01, 0x41, 0x9A, 0x01, 0x02]))

        // Corrupt or truncated length prefixes are rejected.
        #expect(VideoAnnexB.convert(avcc: Data(), nalUnitHeaderLength: 4, parameterSets: []) == nil)
        #expect(VideoAnnexB.convert(avcc: Data([0, 0, 0, 5, 0x65]), nalUnitHeaderLength: 4, parameterSets: []) == nil)
        #expect(VideoAnnexB.convert(avcc: Data([0, 0, 0, 0]), nalUnitHeaderLength: 4, parameterSets: []) == nil)
        #expect(VideoAnnexB.convert(avcc: avcc, nalUnitHeaderLength: 3, parameterSets: []) == nil)
    }

    @Test func encoderEmitsAnnexBWithInlineParameterSetsAndDecodesBack() throws {
        final class FrameBox: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [VideoEncodedFrame] = []
            func append(_ frame: VideoEncodedFrame) {
                lock.lock(); storage.append(frame); lock.unlock()
            }
            var frames: [VideoEncodedFrame] {
                lock.lock(); defer { lock.unlock() }; return storage
            }
        }
        let collected = FrameBox()
        let encoder = VideoEncoder { collected.append($0) }
        let config = configuration(width: 640, height: 360, frameRate: 30, bitrate: 1_000_000, keyframeInterval: 60)
        #expect(encoder.start(config) == nil)
        #expect(encoder.isRunning)

        var buffer: CVPixelBuffer?
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, 640, 360, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
        let pixelBuffer = try #require(buffer)

        encoder.encode(pixelBuffer, at: CMTime(value: 0, timescale: 90_000))
        encoder.encode(pixelBuffer, at: CMTime(value: 3_000, timescale: 90_000))
        // Wait for the first two frames to drain through the encode queue before requesting a keyframe.
        encoder.requestKeyframe()
        encoder.encode(pixelBuffer, at: CMTime(value: 6_000, timescale: 90_000))
        encoder.stop()

        let frames = collected.frames
        #expect(frames.count == 3)

        let first = try #require(frames.first)
        #expect(first.isKeyframe)
        #expect(first.data.starts(with: Data([0x00, 0x00, 0x00, 0x01])))
        let firstTypes = VideoNALUnits.parse(first.data).compactMap(VideoNALUnits.type)
        #expect(firstTypes.contains(7))
        #expect(firstTypes.contains(8))
        #expect(firstTypes.contains(5))

        let second = frames[1]
        #expect(!second.isKeyframe)
        #expect(second.data.starts(with: Data([0x00, 0x00, 0x00, 0x01])))
        let secondTypes = VideoNALUnits.parse(second.data).compactMap(VideoNALUnits.type)
        #expect(!secondTypes.contains(7))
        #expect(!secondTypes.contains(8))
        #expect(secondTypes.contains(1))

        let third = frames[2]
        #expect(third.isKeyframe)
        let thirdTypes = VideoNALUnits.parse(third.data).compactMap(VideoNALUnits.type)
        #expect(thirdTypes.contains(7))
        #expect(thirdTypes.contains(8))
        #expect(thirdTypes.contains(5))

        let decoder = VideoDecoder()
        defer { decoder.stop() }
        for frame in frames {
            let decoded = try #require(decoder.decode(frame.data, at: frame.presentationTime))
            #expect(CVPixelBufferGetWidth(decoded) == 640)
            #expect(CVPixelBufferGetHeight(decoded) == 360)
        }
    }
}
