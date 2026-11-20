import Foundation
import Testing
@testable import PaneCordKit

@Suite struct VoiceCallDurationTests {
    @Test func theClockIsMinutesAndSecondsUnderAnHour() {
        #expect(VoiceCallDuration.clock(0) == "0:00")
        #expect(VoiceCallDuration.clock(5) == "0:05")
        #expect(VoiceCallDuration.clock(59) == "0:59")
        #expect(VoiceCallDuration.clock(60) == "1:00")
        #expect(VoiceCallDuration.clock(754) == "12:34")
        #expect(VoiceCallDuration.clock(3599) == "59:59")
    }

    @Test func theClockGrowsAnHoursFieldAtAnHour() {
        #expect(VoiceCallDuration.clock(3600) == "1:00:00")
        #expect(VoiceCallDuration.clock(3661) == "1:01:01")
        #expect(VoiceCallDuration.clock(36_000) == "10:00:00")
    }

    @Test func fractionsAreDroppedRatherThanRounded() {
        // A clock that rounded would show a second that has not finished.
        #expect(VoiceCallDuration.clock(59.9) == "0:59")
        #expect(VoiceCallDuration.clock(0.5) == "0:00")
    }

    @Test func aNegativeOrOversizedSpanIsClamped() {
        #expect(VoiceCallDuration.clock(-10) == "0:00")
        #expect(VoiceCallDuration.clock(VoiceCallDuration.maximum) == "99:59:59")
        #expect(VoiceCallDuration.clock(VoiceCallDuration.maximum + 10_000) == "99:59:59")
    }

    @Test func elapsedReadsZeroForAStartTimeInTheFuture() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(VoiceCallDuration.elapsed(since: now.addingTimeInterval(60), now: now) == 0)
        #expect(VoiceCallDuration.elapsed(since: now.addingTimeInterval(-90), now: now) == 90)
        #expect(VoiceCallDuration.clock(since: now.addingTimeInterval(-90), now: now) == "1:30")
    }
}

private actor StartTimeVoiceService: VoiceClientService {
    var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle", muted: false, deafened: false)
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel; state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws { state.muted = muted; state.deafened = deafened }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
}

@MainActor @Suite struct VoiceStartTimeTests {
    @Test func aChannelCarriesTheStartTimeTheCoreProjected() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(model.guildNodes.first?.allGuilds.first)
        let channels = try #require(model.channelsByGuild[guild.id])
        let lounge = try #require(channels.first { $0.name == "Lounge" })
        let start = try #require(lounge.voiceStartTime)
        // The seeded call has been running for a while, so the clock is not at zero.
        #expect(start < Date())
        #expect(VoiceCallDuration.clock(since: start, now: Date()) != "0:00")
        // The other voice channel is empty, so it has no call to time.
        let empty = try #require(channels.first { $0.name == "Pairing Room" })
        #expect(empty.voiceStartTime == nil)
    }

    @Test func joiningAnEmptyChannelStartsTheClockAtTheJoinInstant() async throws {
        let controller = VoiceController(service: StartTimeVoiceService(), permission: { true })
        controller.join(guild: 1, channel: 2, name: "Pairing Room")
        let start = try #require(controller.channelStartTime)
        #expect(abs(start.timeIntervalSinceNow) < 5)
        controller.stop()
        #expect(controller.channelStartTime == nil)
    }

    @Test func joiningAChannelInUseKeepsTheChannelsOwnStartTime() async throws {
        let controller = VoiceController(service: StartTimeVoiceService(), permission: { true })
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        controller.join(guild: 1, channel: 2, name: "Lounge", startTime: start)
        #expect(controller.channelStartTime == start)
        controller.stop()
    }
}
