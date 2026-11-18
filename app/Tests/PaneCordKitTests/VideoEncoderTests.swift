import CoreMedia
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
}
