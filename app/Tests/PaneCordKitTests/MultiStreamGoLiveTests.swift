import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import PaneCordKit

private actor MultiStreamService: VoiceClientService {
    var state = VoiceSessionState(
        generation: 1,
        guild: 1,
        channel: 2,
        phase: "connected",
        muted: false,
        deafened: false,
        videoGrant: 1
    )
    private var nextWatchSerial: UInt64 = 0
    private var queuedFrames: [VoiceRemoteVideoFrame] = []
    private var queuedPCM: [UInt64: [Int16]] = [:]
    private(set) var stoppedUsers: [UInt64] = []

    func joinVoice(guild: UInt64, channel: UInt64) async throws {}
    func leaveVoice() async throws { state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {
        state.muted = muted
        state.deafened = deafened
    }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }

    func startScreenSession(generation: UInt64, watching: UInt64?, videoGrant: UInt64?) async throws {
        guard let watching else { return }
        if state.screenWatchers.contains(where: { $0.userId == watching }) { return }
        nextWatchSerial += 1
        state.screenWatchers.append(VoiceScreenWatcher(userId: watching, watchSerial: nextWatchSerial))
        state.watchingScreen = state.screenWatchers.first?.userId
        state.screenWatchSerial = state.screenWatchers.first?.watchSerial
    }

    func stopScreenSession(generation: UInt64, watching: Bool) async throws {
        if watching {
            state.screenWatchers.removeAll()
            state.watchingScreen = nil
            state.screenWatchSerial = nil
            queuedPCM.removeAll()
        }
    }

    func stopScreenWatch(generation: UInt64, user: UInt64) async throws {
        stoppedUsers.append(user)
        if let removed = state.screenWatchers.first(where: { $0.userId == user }) {
            queuedPCM.removeValue(forKey: removed.watchSerial)
        }
        state.screenWatchers.removeAll { $0.userId == user }
        state.watchingScreen = state.screenWatchers.first?.userId
        state.screenWatchSerial = state.screenWatchers.first?.watchSerial
    }

    func queueFrame(userId: Snowflake, timestamp: UInt32) {
        queuedFrames.append(
            VoiceRemoteVideoFrame(generation: state.generation, userId: userId, timestamp: timestamp, data: Data([0x01]))
        )
    }

    func receiveScreenFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] {
        defer { queuedFrames.removeAll() }
        return queuedFrames
    }

    func setPCM(_ frames: [Snowflake: [Int16]]) {
        for watcher in state.screenWatchers {
            queuedPCM[watcher.watchSerial] = frames[watcher.userId]
        }
    }

    func receiveScreenPCM(generation: UInt64, watchSerial: UInt64) async -> [Int16] {
        guard generation == state.generation, !state.deafened else { return [] }
        return queuedPCM.removeValue(forKey: watchSerial) ?? []
    }
}

@MainActor private final class MultiStreamAudioDevice: VoiceAudioDevice {
    var starts = 0
    var stops = 0
    var callSamples: [Int16] = []
    var screenSamples: [Int16] = []
    var clearScreenCount = 0
    var deviceError: String?
    func start() throws { starts += 1 }
    func stop() { stops += 1 }
    func clearPlayback() { callSamples = []; clearScreenPlayback() }
    func enqueuePlayback(_ samples: [Int16]) { callSamples += samples }
    func clearScreenPlayback() { screenSamples = []; clearScreenCount += 1 }
    func enqueueScreenPlayback(_ samples: [Int16]) { screenSamples += samples }
    func apply(_ settings: VoiceDeviceSettings) -> String? { deviceError }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

private final class StubStreamDecoder: VideoFrameDecoding, @unchecked Sendable {
    var stopped = false
    var isRunning: Bool { !stopped }
    func decode(_ frame: Data, at timestamp: CMTime, codec: VideoCodec) -> CVPixelBuffer? {
        guard !stopped else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 2, 2, kCVPixelFormatType_32BGRA, nil, &buffer)
        return buffer
    }
    func stop() { stopped = true }
}

private final class DecoderCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var decoders: [StubStreamDecoder] = []
    func make() -> StubStreamDecoder {
        let decoder = StubStreamDecoder()
        lock.withLock { decoders.append(decoder) }
        return decoder
    }
    var count: Int { lock.withLock { decoders.count } }
    var stoppedCount: Int { lock.withLock { decoders.filter(\.stopped).count } }
}

@Suite(.serialized) @MainActor struct MultiStreamGoLiveTests {
    private func connectedController(
        service: MultiStreamService,
        audio: MultiStreamAudioDevice,
        decoders: DecoderCounter,
        defaults: UserDefaults
    ) async throws -> VoiceController {
        let controller = VoiceController(
            service: service,
            permission: { true },
            makeAudio: { _ in audio },
            makeDecoder: { decoders.make() },
            defaults: defaults
        )
        controller.join(guild: 1, channel: 2, name: "Multi")
        for _ in 0..<200 where audio.starts == 0 {
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(audio.starts == 1)
        return controller
    }

    @Test func watchesTwoStreamsSimultaneouslyAndStopsOneWithoutInterruptingTheOther() async throws {
        let service = MultiStreamService()
        let audio = MultiStreamAudioDevice()
        let decoders = DecoderCounter()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let controller = try await connectedController(service: service, audio: audio, decoders: decoders, defaults: defaults)
        defer { controller.stop() }

        await controller.watchScreen(11)
        await controller.watchScreen(22)
        #expect(controller.watchedScreens == [11, 22])
        #expect(controller.watchingScreen == 11)

        await service.queueFrame(userId: 11, timestamp: 90_000)
        await service.queueFrame(userId: 22, timestamp: 180_000)
        for _ in 0..<200 where controller.screenTiles.count < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.screenTiles.map(\.user) == [11, 22])
        #expect(decoders.count == 2)

        // Pinning stream 22 switches to focus mode with 22 as the main tile and 11 as secondary.
        controller.pinScreen(22)
        #expect(controller.screenLayoutMode == .focus)
        #expect(controller.focusedScreenTile?.user == 22)
        #expect(controller.secondaryScreenTiles.map(\.user) == [11])

        // Repeatedly focusing stream 22 (as enlarging the viewer does) must not toggle it off.
        controller.focusScreen(22)
        #expect(controller.screenLayoutMode == .focus)
        #expect(controller.pinnedScreen == 22)
        #expect(controller.focusedScreenTile?.user == 22)

        // Closing stream 11 must leave stream 22 live, without clearing screen playback.
        let clearsBefore = audio.clearScreenCount
        controller.stopWatchingScreen(11)
        #expect(controller.watchedScreens == [22])
        #expect(controller.watchingScreen == 22)
        #expect(decoders.stoppedCount == 1)
        #expect(audio.clearScreenCount == clearsBefore)
        for _ in 0..<200 where !(await service.stoppedUsers.contains(11)) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await service.stoppedUsers.contains(11))

        // Stream 22 continues receiving new frames after stream 11 closes.
        await service.queueFrame(userId: 22, timestamp: 270_000)
        for _ in 0..<200 where controller.screenTiles.map(\.user) != [22] {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.screenTiles.map(\.user) == [22])

        // Closing the last stream clears screen playback and releases the remaining decoder.
        controller.stopWatchingScreen(22)
        #expect(controller.watchedScreens.isEmpty)
        #expect(controller.screenTiles.isEmpty)
        #expect(decoders.stoppedCount == 2)
        #expect(audio.clearScreenCount == clearsBefore + 1)
    }

    @Test func enforcesSafeMaximumWatchedScreens() async throws {
        let service = MultiStreamService()
        let audio = MultiStreamAudioDevice()
        let decoders = DecoderCounter()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let controller = try await connectedController(service: service, audio: audio, decoders: decoders, defaults: defaults)
        defer { controller.stop() }

        for user in UInt64(1)...UInt64(VoiceController.maximumWatchedScreens + 2) {
            await controller.watchScreen(user)
        }
        #expect(controller.watchedScreens.count == VoiceController.maximumWatchedScreens)
        #expect(!controller.canWatchMoreScreens)
    }

    @Test func mixesStreamAudioIndependentlyFromCallerVoiceSettings() async throws {
        let service = MultiStreamService()
        let audio = MultiStreamAudioDevice()
        let decoders = DecoderCounter()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!

        // Mute user 11's voice and set user 22's voice volume to 0.
        var callerVoiceSettings = VoiceUserAudioSettings()
        callerVoiceSettings.setMuted(true, for: 11)
        callerVoiceSettings.setVolume(0, for: 22)
        callerVoiceSettings.save(to: defaults)

        let controller = try await connectedController(service: service, audio: audio, decoders: decoders, defaults: defaults)
        defer { controller.stop() }

        controller.setScreenVolume(0.5, for: 11)
        controller.setScreenVolume(1.0, for: 22)

        // Screen audio ignores caller voice mute/volume settings.
        let mixedBoth = controller.mixScreenFrames([
            VoiceUserAudioFrame(generation: 1, userId: 11, samples: [2000, -2000]),
            VoiceUserAudioFrame(generation: 1, userId: 22, samples: [500, 1000]),
        ], generation: 1)
        #expect(mixedBoth == [1500, 0])

        // Muting stream 11 only silences stream 11, leaving stream 22 audible.
        controller.setScreenMuted(true, for: 11)
        let mixedOnly22 = controller.mixScreenFrames([
            VoiceUserAudioFrame(generation: 1, userId: 11, samples: [2000, -2000]),
            VoiceUserAudioFrame(generation: 1, userId: 22, samples: [500, 1000]),
        ], generation: 1)
        #expect(mixedOnly22 == [500, 1000])

        // Persisted stream audio settings reload cleanly under their own key.
        let reloaded = VoiceUserAudioSettings.load(from: defaults, forKey: VoiceUserAudioSettings.screenDefaultsKey)
        #expect(reloaded.isMuted(11))
        #expect(reloaded.volume(for: 11) == 0.5)
        #expect(!reloaded.isMuted(22))
        let reloadedVoice = VoiceUserAudioSettings.load(from: defaults)
        #expect(reloadedVoice.isMuted(11))
        #expect(reloadedVoice.volume(for: 22) == 0)

        // Live PCM mixing delivers combined audio from both watched streams.
        controller.setScreenMuted(false, for: 11)
        controller.setScreenVolume(1.0, for: 11)
        await controller.watchScreen(11)
        await controller.watchScreen(22)
        let frame11 = Array(repeating: Int16(1000), count: VoiceFrameAssembler.samplesPerFrame)
        let frame22 = Array(repeating: Int16(2000), count: VoiceFrameAssembler.samplesPerFrame)
        // The receive loop reads each stream separately, so one pass can pick up only one of
        // the two frames on a busy machine. Offer the pair again until one pass gets both.
        let mixed = Array(repeating: Int16(3000), count: VoiceFrameAssembler.samplesPerFrame)
        for _ in 0..<20 where audio.screenSamples != mixed {
            audio.screenSamples = []
            await service.setPCM([11: frame11, 22: frame22])
            for _ in 0..<200 where audio.screenSamples.count < mixed.count {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(audio.screenSamples == mixed)
    }

    @Test func allSixteenLocalesContainMultiStreamKeys() throws {
        let keys = [
            "voice.screen.pin",
            "voice.screen.unpin",
            "voice.screen.layout.grid",
            "voice.screen.layout.focus",
            "voice.screen.audio.mute",
            "voice.screen.audio.unmute",
            "voice.screen.audio.volume",
            "voice.screen.stopOne",
        ]
        let locales = ["cs", "de", "en", "es", "fr", "it", "ja", "ko", "pl", "pt-BR", "ru", "sl", "tr", "vi", "zh-Hans", "zh-Hant"]
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/PaneCordKit/Resources")
        for locale in locales {
            let url = resources.appendingPathComponent("\(locale).lproj/Localizable.strings")
            let dict = try #require(NSDictionary(contentsOf: url) as? [String: String], "Could not parse \(locale)")
            for key in keys {
                let value = try #require(dict[key], "Missing \(key) in \(locale)")
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty \(key) in \(locale)")
            }
        }
    }
}
