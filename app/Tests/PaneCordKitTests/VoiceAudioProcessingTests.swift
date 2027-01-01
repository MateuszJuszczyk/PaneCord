@preconcurrency import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import PaneCordKit

@Suite struct VoiceAudioProcessingTests {
    private let manual = VoiceActivityConfiguration(enabled: true, automatic: false, threshold: -40)

    @Test func decibelsOfSilenceAndFullScale() {
        #expect(VoiceActivityDetector.decibels([]) == VoiceActivityDetector.floorDecibels)
        #expect(VoiceActivityDetector.decibels([0, 0]) == VoiceActivityDetector.floorDecibels)
        #expect(abs(VoiceActivityDetector.decibels([-32_768, -32_768])) < 0.01)
        #expect(abs(VoiceActivityDetector.decibels([16_384, -16_384]) + 6.02) < 0.01)
    }

    @Test func manualThresholdOpensAtOnceAndHoldsForTheHangover() {
        var detector = VoiceActivityDetector()
        let admitted1 = detector.admit(level: -60, configuration: manual)
        #expect(!admitted1)
        let admitted2 = detector.admit(level: -30, configuration: manual)
        #expect(admitted2)
        for _ in 0..<VoiceActivityDetector.hangoverFrames {
            let admitted3 = detector.admit(level: -70, configuration: manual)
            #expect(admitted3)
        }
        let admitted4 = detector.admit(level: -70, configuration: manual)
        #expect(!admitted4)
        let admitted5 = detector.admit(level: -40, configuration: manual)
        #expect(admitted5, "the threshold itself transmits")
    }

    @Test func disabledGateForwardsEverything() {
        var detector = VoiceActivityDetector()
        let admitted6 = detector.admit(level: -100, configuration: .passThrough)
        #expect(admitted6)
    }

    @Test func automaticModeFollowsTheNoiseFloor() {
        let automatic = VoiceActivityConfiguration(enabled: true, automatic: true, threshold: 0)
        var detector = VoiceActivityDetector()
        // A steady -55 dB room settles the floor and stays closed.
        for _ in 0..<400 { _ = detector.admit(level: -55, configuration: automatic) }
        #expect(!detector.isOpen)
        #expect(detector.automaticThreshold > -55)
        // Speech well above the room opens it.
        let admitted7 = detector.admit(level: -20, configuration: automatic)
        #expect(admitted7)
        // A quiet room never opens on its own noise.
        var quiet = VoiceActivityDetector()
        for _ in 0..<400 {
            let admitted = quiet.admit(level: -90, configuration: automatic)
            #expect(!admitted)
        }
        #expect(quiet.automaticThreshold == VoiceActivityDetector.automaticMinimum)
    }

    @Test func conditionerDropsQuietFramesAndAppliesGain() {
        let conditioner = VoiceInputConditioner()
        conditioner.configure(gain: 1, activity: manual)
        #expect(conditioner.process([Int16](repeating: 10, count: 1_920)) == nil)
        let loud = conditioner.process([Int16](repeating: 4_000, count: 1_920))
        #expect(loud?.first == 4_000)
        conditioner.configure(gain: 2, activity: .passThrough)
        #expect(conditioner.process([1_000, -1_000])?.first == 2_000)
        #expect(conditioner.readMeter().transmitting)
    }

    /// A word that starts with a soft consonant: 60 ms below the threshold, then the vowel.
    @Test func theSoftStartOfAWordIsSent() {
        let conditioner = VoiceInputConditioner()
        conditioner.configure(gain: 1, activity: manual)
        let level: [Int16] = [1, 2, 3, 101, 102, 103, 8_000, 8_001]
        var sent: [Int16] = []
        for value in level {
            sent += conditioner.admit([Int16](repeating: value, count: 1_920)).map { $0[0] }
        }
        #expect(sent == [101, 102, 103, 8_000, 8_001])
    }

    /// Audio from before a mute stays private after the unmute.
    @Test func framesHeldBeforeAMuteAreNotSentAfterIt() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let output = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                                channels: 2, interleaved: true))
        let conditioner = VoiceInputConditioner()
        conditioner.configure(gain: 1, activity: manual)
        let gate = VoiceCaptureGate()
        let sent = Mutex<[Int16]>([])
        let collect: @Sendable ([Int16]) -> Void = { frame in
            for admitted in conditioner.admit(frame) { sent.withLock { $0.append(admitted[960]) } }
        }
        let forget: @Sendable () -> Void = { conditioner.forgetHeldFrames() }
        let made = CaptureProcessor(inputFormat: format, outputFormat: output, gate: gate,
                                    callback: collect, onInterval: forget)
        let processor = try #require(made)
        func speak(_ value: Float) throws {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
            buffer.frameLength = 960
            try #require(buffer.floatChannelData?[0]).update(repeating: value, count: 960)
            processor.process(buffer, acceptedDuring: gate.openInterval)
        }
        try speak(0.003)
        try speak(0.003)
        gate.set(.closed)
        gate.set(PushToTalkGate())
        try speak(0.5)
        #expect(sent.withLock { $0.count } == 1)
        #expect(sent.withLock { $0.allSatisfy { $0 > 16_000 } })
    }

    @Test func limiterPassesBelowTheKneeAndStaysInsideFullScale() {
        #expect(VoiceLimiter.limit(0.5) == 0.5)
        #expect(VoiceLimiter.limit(-0.79) == -0.79)
        #expect(VoiceLimiter.limit(.nan) == 0)
        for value: Float in [0.9, 1.5, 4, 100] {
            let limited = VoiceLimiter.limit(value)
            #expect(limited > VoiceLimiter.knee && limited <= 1)
            #expect(VoiceLimiter.limit(-value) == -limited)
        }
        var samples: [Int16] = [100, 30_000, -30_000]
        VoiceLimiter.apply(gain: 2, to: &samples)
        #expect(samples[0] == 200)
        #expect(samples[1] > 26_000 && samples[2] < -26_000)
    }

    @Test func settingsCarryProcessingDefaultsAndDecodeTolerantly() throws {
        let defaults = VoiceDeviceSettings()
        #expect(defaults.noiseSuppression == .standard)
        #expect(defaults.echoCancellation && defaults.automaticGainControl)
        #expect(defaults.voiceActivityAutomatic)
        #expect(defaults.processing == VoiceProcessingOptions(enabled: true, automaticGainControl: true))
        let legacy = try JSONDecoder().decode(VoiceDeviceSettings.self, from: Data(#"{"inputVolume":0.5}"#.utf8))
        #expect(legacy.noiseSuppression == .standard && legacy.voiceActivityThreshold == -50)
        let decoded = try JSONDecoder().decode(VoiceDeviceSettings.self, from: Data(
            #"{"inputVolume":1.8,"outputVolume":3,"noiseSuppression":"future","voiceActivityThreshold":20,"echoCancellation":false,"automaticGainControl":false}"#.utf8))
        #expect(decoded.inputVolume == 1.8)
        #expect(decoded.outputVolume == VoiceDeviceSettings.maximumLevel)
        #expect(decoded.noiseSuppression == .standard)
        #expect(decoded.voiceActivityThreshold == 0)
        var off = decoded
        off.noiseSuppression = .off
        #expect(off.processing == .off)
        off.automaticGainControl = true
        #expect(off.processing.enabled)
    }

    @Test func pushToTalkBypassesTheVoiceActivityGate() {
        var settings = VoiceDeviceSettings()
        #expect(settings.voiceActivity.enabled)
        settings.inputMode = .pushToTalk
        #expect(!settings.voiceActivity.enabled)
    }
}
