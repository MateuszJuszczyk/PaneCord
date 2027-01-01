import Foundation
import Testing
@testable import PaneCordKit

@MainActor
struct VoiceMessageRecorderTests {
    private final class FakeCaptureSession: VoiceMessageCaptureSession {
        var stopped = false
        var isCapturing = true
        func stop() { stopped = true }
    }

    private struct FakeCaptureError: Error {}

    private static func sineStereoPCM(freq: Double = 440, sampleRate: UInt32 = 48_000, duration: Double = 0.25) -> [Int16] {
        let frames = Int((Double(sampleRate) * duration).rounded())
        var out = [Int16]()
        out.reserveCapacity(frames * 2)
        for i in 0..<frames {
            let sample = Int16(sin(2.0 * .pi * freq * Double(i) / Double(sampleRate)) * 12_000.0)
            out.append(sample)
            out.append(sample)
        }
        return out
    }

    private static func sineMonoPCM(freq: Double = 440, sampleRate: UInt32 = 48_000, duration: Double = 0.25) -> [Int16] {
        let frames = Int((Double(sampleRate) * duration).rounded())
        return (0..<frames).map { i in
            Int16(sin(2.0 * .pi * freq * Double(i) / Double(sampleRate)) * 12_000.0)
        }
    }

    private func waitFor(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    @Test func encodesSyntheticPCMIntoRealOggOpusPreview() async throws {
        var onSamples: (@Sendable ([Int16]) -> Void)?
        let session = FakeCaptureSession()
        let recorder = VoiceMessageRecorder(
            maxDuration: 5.0,
            sampleRate: 48_000,
            requestPermission: { true },
            startCapture: { callback in
                onSamples = callback
                return session
            }
        )

        recorder.start()
        try await waitFor { recorder.state == .recording }

        onSamples?(Self.sineStereoPCM(duration: 0.3))
        try await waitFor { recorder.elapsedSeconds > 0.29 }

        recorder.stopAndPreparePreview()
        try await waitFor {
            if case .preview = recorder.state { return true }
            return false
        }

        #expect(session.stopped)
        guard case .preview(let recording) = recorder.state else {
            Issue.record("Expected preview state, got \(recorder.state)")
            return
        }
        #expect(recording.oggData.starts(with: Data("OggS".utf8)))
        #expect(abs(recording.durationSecs - 0.3) < 0.01)
        #expect(recording.waveform.count == 256)
        #expect(recording.waveform.contains { $0 > 150 })
        #expect(Data(base64Encoded: recording.waveformBase64) == Data(recording.waveform))

        let consumed = recorder.consumeForSend()
        #expect(consumed == recording)
        #expect(recorder.state == .idle)
    }

    @Test func downmixAndWaveformHandleSilenceAndStereo() {
        #expect(VoiceMessageRecorder.downmixStereoToMono([1000, -1000, 4000, 2000, 999]) == [0, 3000])
        #expect(VoiceMessageRecorder.downmixStereoToMono([]) == [])

        let silentWave = VoiceMessageRecorder.computeWaveform(samples: Array(repeating: 0, count: 1024))
        #expect(silentWave.count == 256)
        #expect(silentWave.allSatisfy { $0 == 0 })

        let toneWave = VoiceMessageRecorder.computeWaveform(samples: Self.sineMonoPCM(duration: 0.1), bucketCount: 64)
        #expect(toneWave.count == 64)
        #expect(toneWave.contains { $0 > 200 })
        #expect(!VoiceMessageRecorder.encodeWaveformBase64(samples: Self.sineMonoPCM(duration: 0.05)).isEmpty)
    }

    @Test func maxDurationStopsRecordingAndAutoEncodes() async throws {
        let recorder = VoiceMessageRecorder(
            maxDuration: 0.1,
            sampleRate: 48_000,
            requestPermission: { true },
            startCapture: { _ in FakeCaptureSession() }
        )

        recorder.appendMonoPCM(Self.sineMonoPCM(duration: 0.4))
        #expect(recorder.reachedMaxDuration)
        try await waitFor {
            if case .preview = recorder.state { return true }
            return false
        }
        guard case .preview(let recording) = recorder.state else {
            Issue.record("Expected preview state after max duration")
            return
        }
        #expect(abs(recording.durationSecs - 0.1) < 0.01)
    }

    @Test func permissionDeniedSetsReadableStateAndDismisses() async throws {
        let recorder = VoiceMessageRecorder(
            requestPermission: { false },
            startCapture: { _ in Issue.record("Capture must not start when denied"); throw FakeCaptureError() }
        )

        recorder.start()
        try await waitFor { recorder.state == .permissionDenied }
        recorder.cancel()
        #expect(recorder.state == .idle)
    }

    @Test func cancelDuringRecordingAndPermissionStopsCleanly() async throws {
        let session = FakeCaptureSession()
        let recorder = VoiceMessageRecorder(
            requestPermission: { true },
            startCapture: { _ in session }
        )

        recorder.start()
        try await waitFor { recorder.state == .recording }
        recorder.cancel()
        #expect(session.stopped)
        #expect(recorder.state == .idle)
        #expect(recorder.elapsedSeconds == 0)
        #expect(recorder.liveLevels.isEmpty)

        var finishPermission: CheckedContinuation<Bool, Never>?
        let gated = VoiceMessageRecorder(
            requestPermission: {
                await withCheckedContinuation { finishPermission = $0 }
            },
            startCapture: { _ in Issue.record("Capture must not start after cancel"); throw FakeCaptureError() }
        )
        gated.start()
        try await waitFor { finishPermission != nil }
        gated.cancel()
        finishPermission?.resume(returning: true)
        try await Task.sleep(for: .milliseconds(30))
        #expect(gated.state == .idle)
    }

    @Test func captureAndEncoderFailuresSurfaceErrorStates() async throws {
        let captureFails = VoiceMessageRecorder(
            requestPermission: { true },
            startCapture: { _ in throw FakeCaptureError() }
        )
        captureFails.start()
        try await waitFor {
            if case .failed = captureFails.state { return true }
            return false
        }

        let encodeFails = VoiceMessageRecorder(
            requestPermission: { true },
            startCapture: { _ in FakeCaptureSession() },
            encodePCM: { _, _ in throw FakeCaptureError() }
        )
        encodeFails.appendMonoPCM(Self.sineMonoPCM(duration: 0.1))
        encodeFails.stopAndPreparePreview()
        try await waitFor {
            if case .failed = encodeFails.state { return true }
            return false
        }
    }

    @Test func disconnectDuringRecordingPreservesAudioAsPreview() async throws {
        var onSamples: (@Sendable ([Int16]) -> Void)?
        let session = FakeCaptureSession()
        let recorder = VoiceMessageRecorder(
            requestPermission: { true },
            startCapture: { callback in
                onSamples = callback
                return session
            }
        )

        recorder.start()
        try await waitFor { recorder.state == .recording }
        onSamples?(Self.sineStereoPCM(duration: 0.2))
        try await waitFor { recorder.elapsedSeconds > 0.19 }

        session.isCapturing = false
        try await waitFor {
            if case .preview = recorder.state { return true }
            return false
        }
        #expect(session.stopped)
        guard case .preview(let recording) = recorder.state else {
            Issue.record("Expected preview after disconnect, got \(recorder.state)")
            return
        }
        #expect(abs(recording.durationSecs - 0.2) < 0.01)
    }

    @Test func stopForInterruptionPreservesRecordingCancelsPermissionAndKeepsPreview() async throws {
        // Active recording becomes a preview instead of being discarded.
        var onSamples: (@Sendable ([Int16]) -> Void)?
        let session = FakeCaptureSession()
        let recorder = VoiceMessageRecorder(
            requestPermission: { true },
            startCapture: { callback in
                onSamples = callback
                return session
            }
        )
        recorder.start()
        try await waitFor { recorder.state == .recording }
        onSamples?(Self.sineStereoPCM(duration: 0.15))
        try await waitFor { recorder.elapsedSeconds > 0.14 }

        recorder.stopForInterruption()
        try await waitFor {
            if case .preview = recorder.state { return true }
            return false
        }
        guard case .preview(let saved) = recorder.state else {
            Issue.record("Expected preview after interruption, got \(recorder.state)")
            return
        }

        // A second interruption must keep the unsent preview intact.
        recorder.stopForInterruption()
        #expect(recorder.state == .preview(saved))

        // A pending permission prompt is cancelled so capture cannot start while hidden.
        var finishPermission: CheckedContinuation<Bool, Never>?
        let pending = VoiceMessageRecorder(
            requestPermission: {
                await withCheckedContinuation { finishPermission = $0 }
            },
            startCapture: { _ in Issue.record("Capture must not start after interruption"); throw FakeCaptureError() }
        )
        pending.start()
        try await waitFor { finishPermission != nil }
        pending.stopForInterruption()
        finishPermission?.resume(returning: true)
        try await Task.sleep(for: .milliseconds(30))
        #expect(pending.state == .idle)
    }

    @Test func voiceUploadRoutesThroughStagedPath() {
        let normal = MessageUpload(filename: "note.txt", data: Data("hi".utf8))
        #expect(!normal.isVoiceMessage)
        #expect(MessageDraft(content: "hi", nonce: "1", files: [normal]).uploadPath == .multipart)

        let voice = MessageUpload(
            filename: "voice-message.ogg",
            data: Data("OggS".utf8),
            durationSecs: 2.5,
            waveform: "AAEC"
        )
        #expect(voice.isVoiceMessage)
        #expect(MessageDraft(content: "", nonce: "2", files: [voice]).uploadPath == .staged)
    }

    @Test func allSixteenLocalizationsIncludeVoiceMessageKeys() throws {
        let requiredKeys = [
            "chat.composer.recordVoice",
            "chat.composer.recordVoiceHint",
            "chat.voiceMessage.requestingPermission",
            "chat.voiceMessage.recording",
            "chat.voiceMessage.preparing",
            "chat.voiceMessage.cancel",
            "chat.voiceMessage.stop",
            "chat.voiceMessage.play",
            "chat.voiceMessage.pause",
            "chat.voiceMessage.send",
            "chat.voiceMessage.previewLabel",
            "chat.voiceMessage.permissionDenied",
            "chat.voiceMessage.openSettings",
            "chat.voiceMessage.dismiss",
            "chat.voiceMessage.emptyRecording",
            "chat.voiceMessage.recordFailed",
            "chat.voiceMessage.encodeFailed",
            "chat.voiceMessage.maxDurationReached",
        ]
        let languages = [
            "en", "pl", "de", "fr", "es", "it", "pt-BR", "cs",
            "ru", "tr", "vi", "sl", "ja", "ko", "zh-Hans", "zh-Hant",
        ]
        let bundle = Bundle.module
        for lang in languages {
            let url = try #require(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: "\(lang).lproj"),
                                   "Missing \(lang).lproj/Localizable.strings")
            let dict = try #require(NSDictionary(contentsOf: url) as? [String: String],
                                    "Unreadable \(lang).lproj/Localizable.strings")
            for key in requiredKeys {
                let value = dict[key]
                #expect(value != nil && !value!.isEmpty, "Missing key \(key) in \(lang)")
            }
        }
    }
}
