import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// A call whose speakers are set by the audio a test delivers. The roster claims that the first
/// user speaks, as the core does forever after Discord announced them once.
private actor TalkingVoiceService: VoiceClientService {
    private let roster: [VoiceParticipant]
    private var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle",
                                          muted: false, deafened: false)
    private var talking: Snowflake?
    init(roster: [VoiceParticipant]) { self.roster = roster }

    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel; state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {}
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant] { roster }
    func talk(_ user: Snowflake?) { talking = user }
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] {
        repeat {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return [] }
        } while talking == nil
        return talking.map { [VoiceUserAudioFrame(generation: generation, userId: $0, samples: speech)] } ?? []
    }
}

@MainActor private final class TalkingAudio: VoiceAudioDevice {
    private(set) var forwards = false
    var deviceError: String?
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { nil }
    func setCaptureGate(_ gate: PushToTalkGate) { forwards = gate.forwards }
}

private let speech = [Int16](repeating: 4_000, count: 1_920)

@MainActor @Suite struct VoiceSpeakingMeterTests {
    private func eventually(_ condition: @MainActor () -> Bool) async throws -> Bool {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        return condition()
    }
    private func speakers(_ controller: VoiceController) -> Set<Snowflake> {
        Set(controller.participants.filter(\.speaking).map(\.user))
    }

    @Test func theRingFollowsTheAudioNotTheAnnouncement() async throws {
        let service = TalkingVoiceService(roster: [VoiceParticipant(user: 11, speaking: true), VoiceParticipant(user: 12)])
        let controller = VoiceController(service: service, permission: { true }, makeAudio: { _ in TalkingAudio() })
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "Lounge")
        try #require(try await eventually { controller.participants.count == 2 })
        #expect(speakers(controller).isEmpty, "announced once, silent now")

        await service.talk(12)
        #expect(try await eventually { speakers(controller) == [12] })
        await service.talk(11)
        #expect(try await eventually { speakers(controller) == [11] })
        await service.talk(nil)
        #expect(try await eventually { speakers(controller).isEmpty })
    }

    @Test func theOwnRingFollowsTheMicrophone() async throws {
        let service = TalkingVoiceService(roster: [VoiceParticipant(user: 11), VoiceParticipant(user: 12)])
        let audio = TalkingAudio()
        var capture: (@Sendable ([Int16]) -> Void)?
        let controller = VoiceController(service: service, permission: { true },
                                         makeAudio: { capture = $0; return audio })
        controller.ownUser = { 11 }
        defer { controller.stop() }
        controller.join(guild: 1, channel: 2, name: "Lounge")
        try #require(try await eventually { controller.participants.count == 2 && audio.forwards })
        let deliver = try #require(capture)

        deliver([Int16](repeating: 0, count: 1_920))
        try await Task.sleep(for: .milliseconds(40))
        #expect(speakers(controller).isEmpty)
        // Keeps talking, so a slow machine cannot miss the ring.
        #expect(try await eventually { deliver(speech); return speakers(controller) == [11] })
        #expect(try await eventually { speakers(controller).isEmpty })
    }

    @Test func theAccountPanelShowsTheOwnRingToo() async throws {
        let client = MockDiscordClient(messagesPerChannel: 1)
        let me = try await client.currentUser().id
        let service = TalkingVoiceService(roster: [VoiceParticipant(user: me), VoiceParticipant(user: 12)])
        let voice = VoiceController(service: service, permission: { true }, makeAudio: { _ in TalkingAudio() })
        let model = AppModel(service: client, persistsAppearance: false, persistsDrafts: false, sharedVoice: voice)
        await model.bootstrap()
        defer { voice.stop() }

        let size = CGSize(width: 300, height: LayoutMetrics.bottomBarHeight)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: UserPanel().environment(model).frame(width: size.width, height: size.height))
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        /// The ring's left edge, one point outside the avatar.
        func ringIsDrawn() -> Bool {
            host.layoutSubtreeIfNeeded()
            guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
            host.cacheDisplay(in: host.bounds, to: image)
            let scale = CGFloat(image.pixelsWide) / size.width
            guard let color = image.colorAt(x: Int(7 * scale), y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB) else { return false }
            return color.alphaComponent > 0.5 && color.greenComponent > color.redComponent + 0.2 && color.greenComponent > color.blueComponent + 0.2
        }

        voice.join(guild: 1, channel: 2, name: "Lounge")
        try #require(try await eventually { voice.participants.count == 2 })
        await service.talk(12)
        try #require(try await eventually { speakers(voice) == [12] })
        #expect(!ringIsDrawn(), "somebody else talks")
        await service.talk(me)
        #expect(try await eventually { ringIsDrawn() })
        await service.talk(nil)
        #expect(try await eventually { !ringIsDrawn() })
    }

    @Test func pausesBetweenWordsKeepTheRingAndSilenceEndsIt() {
        let meter = VoiceSpeakingMeter(), start = ContinuousClock.now
        #expect(!meter.hear(7, [Int16](repeating: 0, count: 1_920), at: start))
        #expect(!meter.hear(7, [], at: start))
        #expect(meter.speakers(at: start).isEmpty)

        #expect(meter.hear(7, speech, at: start), "a first word")
        #expect(meter.speakers(at: start) == [7])
        #expect(!meter.hear(7, speech, at: start + .milliseconds(200)), "already shown")
        #expect(meter.speakers(at: start + .milliseconds(450)) == [7])
        #expect(meter.speakers(at: start + .milliseconds(600)).isEmpty)
        #expect(meter.hear(7, speech, at: start + .milliseconds(620)), "a new sentence")

        meter.reset()
        #expect(meter.speakers(at: start + .milliseconds(620)).isEmpty)
    }
}
