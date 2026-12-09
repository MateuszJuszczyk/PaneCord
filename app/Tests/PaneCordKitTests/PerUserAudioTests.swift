import Foundation
import Testing
@testable import PaneCordKit

private func frame(_ user: Snowflake, _ samples: [Int16], generation: UInt64 = 1) -> VoiceUserAudioFrame {
    VoiceUserAudioFrame(generation: generation, userId: user, samples: samples)
}

/// A voice service that hands out one prepared tick of per-speaker audio, then reports the call
/// can no longer deliver audio.
private actor PerUserVoiceService: VoiceClientService {
    private var pending: [VoiceUserAudioFrame]
    private var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle",
                                          muted: false, deafened: false)
    init(frames: [VoiceUserAudioFrame]) { pending = frames }

    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel; state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {
        state.muted = muted; state.deafened = deafened
    }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] {
        defer { pending = [] }
        return pending
    }
}

@MainActor private final class RecordingAudio: VoiceAudioDevice {
    var deviceError: String?
    var enqueued: [[Int16]] = []
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) { enqueued.append(samples) }
    func apply(_ settings: VoiceDeviceSettings) -> String? { deviceError }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

@Suite struct PerUserAudioTests {
    @Test func mixerSumsTwoUsers() {
        var settings = VoiceUserAudioSettings()
        settings.setVolume(0.5, for: 2)
        let mixed = VoiceMixer().mix([frame(1, [1000, -1000]), frame(2, [2000, 2000])],
                                     generation: 1, settings: settings)
        #expect(mixed == [2000, 0])
    }

    @Test func mutedUserContributesNothing() {
        var settings = VoiceUserAudioSettings()
        settings.setMuted(true, for: 2)
        #expect(VoiceMixer().mix([frame(1, [500]), frame(2, [900])], generation: 1, settings: settings) == [500])
        settings.setMuted(true, for: 1)
        #expect(VoiceMixer().mix([frame(1, [500]), frame(2, [900])], generation: 1, settings: settings).isEmpty)
    }

    @Test func zeroVolumeContributesNothing() {
        var settings = VoiceUserAudioSettings()
        settings.setVolume(0, for: 2)
        #expect(VoiceMixer().mix([frame(1, [500]), frame(2, [900])], generation: 1, settings: settings) == [500])
        settings.setVolume(0, for: 1)
        #expect(VoiceMixer().mix([frame(1, [500])], generation: 1, settings: settings).isEmpty)
    }

    @Test func mixerLimitsOverflowingSum() {
        let mixed = VoiceMixer().mix([frame(1, [32767, -32768]), frame(2, [32767, -32768])],
                                     generation: 1, settings: VoiceUserAudioSettings())
        #expect(mixed[0] > 32_000 && mixed[0] <= 32767)
        #expect(mixed[1] < -32_000 && mixed[1] >= -32768)
    }

    @Test func boostedUserIsLimitedNotWrapped() {
        var settings = VoiceUserAudioSettings()
        settings.setVolume(2, for: 1)
        #expect(settings.volume(for: 1) == 2)
        let mixed = VoiceMixer().mix([frame(1, [1000, 30000, -30000])], generation: 1, settings: settings)
        #expect(mixed[0] == 2000)
        #expect(mixed[1] > 26_000 && mixed[1] <= 32767)
        #expect(mixed[2] < -26_000)
        settings.setVolume(5, for: 1)
        #expect(settings.volume(for: 1) == VoiceUserAudioSettings.maximumVolume)
    }

    @Test func staleGenerationIsDropped() {
        let mixed = VoiceMixer().mix([frame(1, [700], generation: 2)], generation: 1,
                                     settings: VoiceUserAudioSettings())
        #expect(mixed.isEmpty)
    }

    @Test func settingsRoundTripThroughDefaults() throws {
        let suite = "PaneCord.PerUserAudioTests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var settings = VoiceUserAudioSettings()
        settings.setVolume(0.25, for: 7)
        settings.setMuted(true, for: 9)
        settings.save(to: store)
        let loaded = VoiceUserAudioSettings.load(from: store)
        #expect(loaded == settings)
        #expect(loaded.volume(for: 7) == 0.25)
        #expect(loaded.isMuted(9))
        #expect(loaded.volume(for: 11) == 1)
        #expect(!loaded.isMuted(11))
    }

    @Test func settingsTolerantDecode() throws {
        let decoded = try JSONDecoder().decode(VoiceUserAudioSettings.self, from: Data(#"""
        {"1":{"volume":4.5,"muted":true},"2":{"volume":"loud"},"bad":{"volume":0.5}}
        """#.utf8))
        #expect(decoded.volume(for: 1) == VoiceUserAudioSettings.maximumVolume)
        #expect(decoded.isMuted(1))
        #expect(decoded.volume(for: 2) == 1)
        #expect(!decoded.isMuted(2))
        #expect(decoded.volume(for: 3) == 1)
        let wrongShape = try JSONDecoder().decode(VoiceUserAudioSettings.self, from: Data("[]".utf8))
        #expect(wrongShape == VoiceUserAudioSettings())
        #expect(wrongShape.volume(for: 1) == 1)
    }

    @Test @MainActor func emptyFrameListEnqueuesNothing() async throws {
        let audio = RecordingAudio()
        let controller = VoiceController(service: PerUserVoiceService(frames: []),
                                         permission: { true }, makeAudio: { _ in audio },
                                         defaults: scratchDefaults())
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.enqueued.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(audio.enqueued.isEmpty)
        controller.stop()
    }

    @Test @MainActor func playbackTaskMixesPerUserFrames() async throws {
        let audio = RecordingAudio()
        let service = PerUserVoiceService(frames: [frame(1, [1000, 1000]), frame(2, [1000, 1000])])
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in audio },
                                         defaults: scratchDefaults())
        controller.join(guild: 1, channel: 2, name: "General")
        for _ in 0..<100 where audio.enqueued.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(audio.enqueued == [[2000, 2000]])
        controller.stop()
    }
}

/// An empty store, so a level saved on this machine cannot change what the mixer produces.
private func scratchDefaults() -> UserDefaults {
    UserDefaults(suiteName: "PaneCord.PerUserAudioTests.\(UUID().uuidString)") ?? .standard
}
