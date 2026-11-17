import Foundation
import PaneCordCore

struct VoiceSessionState: Sendable, Equatable {
    var generation: UInt64
    var guild: UInt64?
    var channel: UInt64?
    var phase: String
    var muted: Bool
    var deafened: Bool
    var error: String?
}

protocol VoiceClientService: Sendable {
    func joinVoice(guild: UInt64, channel: UInt64) async throws
    func leaveVoice() async
    func setVoiceControls(muted: Bool, deafened: Bool) async throws
    func voiceState() async -> VoiceSessionState
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws
    func receiveVoicePCM(generation: UInt64) async -> [Int16]?
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant]
}

extension VoiceClientService {
    /// Services without a voice roster simply report nobody.
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant] { [] }
}

extension CoreDiscordClient: VoiceClientService {
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        try client.joinVoice(guild: guild, channel: channel)
    }
    func leaveVoice() async { try? await client.leaveVoice() }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {
        try client.setVoiceControls(muted: muted, deafened: deafened)
    }
    func voiceState() async -> VoiceSessionState {
        let state = client.voiceSnapshot()
        return VoiceSessionState(generation: state.generation, guild: state.guild, channel: state.channel,
                                 phase: state.phase, muted: state.muted, deafened: state.deafened, error: state.error)
    }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {
        try client.submitVoicePcm(generation: generation, samples: samples)
    }
    func receiveVoicePCM(generation: UInt64) async -> [Int16]? {
        await client.receiveVoicePcm(generation: generation)?.samples
    }
}
