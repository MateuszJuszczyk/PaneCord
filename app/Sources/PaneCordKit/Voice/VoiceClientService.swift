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
    /// The region the voice server named, derived from its endpoint host. Nil until the
    /// handshake arrives, and nil for an endpoint with no usable label.
    var region: String? = nil
}

/// One encoded video frame from a remote speaker. The bytes are the H.264 frame the core
/// reassembled; nothing here decodes them.
struct VoiceRemoteVideoFrame: Equatable, Sendable {
    var generation: UInt64
    var userId: Snowflake
    /// The RTP timestamp every packet of the frame carried.
    var timestamp: UInt32
    var data: Data
}

protocol VoiceClientService: Sendable {
    func joinVoice(guild: UInt64, channel: UInt64) async throws
    func leaveVoice() async
    func setVoiceControls(muted: Bool, deafened: Bool) async throws
    func voiceState() async -> VoiceSessionState
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws
    /// Per-speaker audio for one playout tick. An empty list means the call can no longer deliver
    /// audio, matching the conditions under which the mixed path returned `nil`.
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame]
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant]
    /// Hands one encoded video frame to the core, which packetizes and encrypts it. Returns the
    /// number of packets sent.
    func submitVideoFrame(generation: UInt64, frame: Data) async throws -> UInt32
    /// Tells Discord whether the camera is on, so the roster shows the truth.
    func setSelfVideo(guild: UInt64, selfVideo: Bool) async throws
    /// Tells Discord whether the screen is being shared. The flag rides the same voice state
    /// update as the mute flags, so it names no guild.
    func setSelfStream(selfStream: Bool) async throws
    /// Encoded video frames received since the last call, one per remote speaker. Empty when the
    /// call cannot deliver video.
    func receiveVideoFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame]
}

extension VoiceClientService {
    /// Services without a voice roster simply report nobody.
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant] { [] }
    /// Services without a video transport accept frames and send nothing.
    func submitVideoFrame(generation: UInt64, frame: Data) async throws -> UInt32 { 0 }
    /// Services without video signalling report success without telling Discord.
    func setSelfVideo(guild: UInt64, selfVideo: Bool) async throws {}
    /// Services without screen signalling report success without telling Discord.
    func setSelfStream(selfStream: Bool) async throws {}
    /// Services without a video receiver deliver no frames.
    func receiveVideoFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] { [] }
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
                                 phase: state.phase, muted: state.muted, deafened: state.deafened,
                                 error: state.error, region: state.region)
    }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {
        try client.submitVoicePcm(generation: generation, samples: samples)
    }
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] {
        await client.receiveVoicePcmPerUser(generation: generation).map {
            VoiceUserAudioFrame(generation: $0.generation, userId: $0.userId, samples: $0.samples)
        }
    }
    func submitVideoFrame(generation: UInt64, frame: Data) async throws -> UInt32 {
        try await client.submitVoiceVideoFrame(generation: generation, frame: frame)
    }
    func setSelfVideo(guild: UInt64, selfVideo: Bool) async throws {
        try await client.setSelfVideo(guild: guild, selfVideo: selfVideo)
    }
    func setSelfStream(selfStream: Bool) async throws {
        try client.setSelfStream(selfStream: selfStream)
    }
    func receiveVideoFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] {
        client.receiveVoiceVideoFrames(generation: generation).map {
            VoiceRemoteVideoFrame(generation: $0.generation, userId: $0.userId,
                                  timestamp: $0.timestamp, data: $0.data)
        }
    }
}
