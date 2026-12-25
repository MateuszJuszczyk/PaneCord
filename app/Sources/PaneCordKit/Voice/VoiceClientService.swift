import Foundation
import OSLog
import PaneCordCore

/// Voice handshake milestones from the core. The lines carry no tokens or session ids.
private let voiceLog = Logger(subsystem: "app.panecord", category: "voice")

struct VoiceScreenWatcher: Sendable, Equatable {
    var userId: UInt64
    var watchSerial: UInt64
}

struct VoiceSessionState: Sendable, Equatable {
    var generation: UInt64
    var guild: UInt64?
    var channel: UInt64?
    var phase: String
    var muted: Bool
    var deafened: Bool
    var access: VoiceAccess = .allowed
    var serverInputBlocked = false
    var serverOutputBlocked = false
    var controlsPending = false
    var error: String?
    /// The region the voice server named, derived from its endpoint host. Nil until the
    /// handshake arrives, and nil for an endpoint with no usable label.
    var region: String? = nil
    /// Identifies one uninterrupted grant to publish video within this voice leg.
    var videoGrant: UInt64?
    /// A connected camera transport capable of sending DAVE-protected frames on this generation.
    var canSendCamera = false
    /// A Go Live stream requires its own RTC session.
    var canShareScreen = false
    var sharingScreen = false
    var screenPublishSerial: UInt64?
    var screenPublishAudioEpoch: UInt64?
    var screenPublishClosing = false
    var watchingScreen: UInt64?
    var screenWatchSerial: UInt64?
    var screenWatchers: [VoiceScreenWatcher] = []
    var screenError: String?
    /// Ping, server and encryption facts for the connection-info popover.
    var connection = VoiceConnectionDetails()

    /// All active watchers, falling back to the legacy single-viewer fields for fakes.
    var effectiveScreenWatchers: [VoiceScreenWatcher] {
        if !screenWatchers.isEmpty { return screenWatchers }
        guard let watchingScreen else { return [] }
        return [VoiceScreenWatcher(userId: watchingScreen, watchSerial: screenWatchSerial ?? 0)]
    }
}

/// What the voice connection reports about itself. Every field is empty until it is known.
struct VoiceConnectionDetails: Sendable, Equatable {
    /// Round trip of the last voice gateway heartbeat, in milliseconds.
    var pingMilliseconds: Int?
    /// The voice server host.
    var endpoint: String?
    /// The transport encryption mode, e.g. `aead_aes256_gcm_rtpsize`.
    var encryptionMode: String?
    /// The DAVE protocol version; zero when the call is not end-to-end encrypted.
    var daveProtocol = 0
    /// The voice privacy code every participant of the DAVE group can compare.
    var privacyCode: String?
}

/// The account facts that decide which Go Live presets Discord accepts.
struct VoiceQualityEntitlement: Sendable, Equatable {
    var premiumType = 0
    var guildBoostTier = 0
}

/// One encoded video frame from a remote speaker. The bytes are the frame the core
/// reassembled, in Annex-B form; nothing here decodes them.
struct VoiceRemoteVideoFrame: Equatable, Sendable {
    var generation: UInt64
    var userId: Snowflake
    /// The RTP timestamp every packet of the frame carried.
    var timestamp: UInt32
    /// The codec the stream carried the frame in. Defaults to H.264 for callers
    /// that only ever feed H.264.
    var codec: VideoCodec = .h264
    var data: Data
}

protocol VoiceClientService: Sendable {
    nonisolated func canPublishVideo(generation: UInt64, videoGrant: UInt64) -> Bool
    func voiceAccess(guild: UInt64, channel: UInt64) async -> VoiceAccess
    func joinVoice(guild: UInt64, channel: UInt64, limit: VoiceAccess) async throws
    func submitVoiceInput(generation: UInt64, samples: [Int16], focusedPushToTalk: Bool) async throws
    func joinVoice(guild: UInt64, channel: UInt64) async throws
    func leaveVoice() async throws
    func setVoiceControls(muted: Bool, deafened: Bool) async throws
    func voiceState() async -> VoiceSessionState
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws
    /// Per-speaker audio for one playout tick. An empty list means the call can no longer deliver
    /// audio, matching the conditions under which the mixed path returned `nil`.
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame]
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant]
    /// Hands one encoded video frame to the core, which packetizes and encrypts it. Returns the
    /// number of packets sent.
    func submitVideoFrame(generation: UInt64, videoGrant: UInt64, frame: Data) async throws -> UInt32
    /// Hands a frame to the separate Go Live transport.
    func submitScreenFrame(generation: UInt64, publishSerial: UInt64, frame: Data) async throws -> UInt32
    /// What the encoder should do, from the server feedback: for the camera, or with
    /// `publishSerial` for that screen publication. Reading clears a pending keyframe request.
    func videoControl(generation: UInt64, publishSerial: UInt64?) async -> VideoSendControl?
    /// Asks a sender for a new keyframe after a frame could not be decoded. Rate-limited.
    func requestVideoKeyframe(generation: UInt64, user: UInt64, screen: Bool) async
    func submitScreenPCM(generation: UInt64, publishSerial: UInt64, audioEpoch: UInt64, samples: [Int16]) async throws
    /// Tells Discord whether the camera is on, so the roster shows the truth.
    func setSelfVideo(generation: UInt64, videoGrant: UInt64, selfVideo: Bool) async throws
    func startScreenSession(generation: UInt64, watching: UInt64?, videoGrant: UInt64?) async throws
    /// Throws when the stop could not be signalled: local capture has
    /// already stopped by then, and the caller reports that distinction
    /// instead of treating the stop as fully confirmed.
    func stopScreenSession(generation: UInt64, watching: Bool) async throws
    /// Stops watching a single Go Live stream without affecting other active viewers.
    func stopScreenWatch(generation: UInt64, user: UInt64) async throws
    func receiveScreenFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame]
    func receiveScreenPCM(generation: UInt64, watchSerial: UInt64) async -> [Int16]
    /// Blocks until screen PCM is available or `timeoutMilliseconds` elapses. Empty on timeout
    /// or when the call cannot deliver audio, matching `receiveScreenPCM`.
    func receiveScreenPCM(generation: UInt64, watchSerial: UInt64, timeoutMilliseconds: UInt64) async -> [Int16]
    /// Encoded video frames received since the last call, one per remote speaker. Empty when the
    /// call cannot deliver video.
    func receiveVideoFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame]
    /// Blocks until video frames are available or `timeoutMilliseconds` elapses. Empty on
    /// timeout or when the call cannot deliver video, matching `receiveVideoFrames`.
    func receiveVideoFrames(generation: UInt64, timeoutMilliseconds: UInt64) async -> [VoiceRemoteVideoFrame]
    /// Sets what the next Go Live stream announces to Discord.
    func setScreenQuality(_ configuration: VideoEncoderConfiguration) async throws
    /// The Nitro type and, for a server call, its boost level. A guild of zero is a private call.
    func voiceQualityEntitlement(guild: UInt64) async -> VoiceQualityEntitlement
}

/// What the video encoder should do, from the server feedback.
struct VideoSendControl: Equatable, Sendable {
    let bitrate: Int
    /// A receiver asked for a new keyframe.
    let keyframe: Bool
}

extension VoiceClientService {
    nonisolated func canPublishVideo(generation: UInt64, videoGrant: UInt64) -> Bool { false }
    func voiceAccess(guild: UInt64, channel: UInt64) async -> VoiceAccess { .allowed }
    func joinVoice(guild: UInt64, channel: UInt64, limit: VoiceAccess) async throws {
        try await joinVoice(guild: guild, channel: channel)
    }
    func submitVoiceInput(generation: UInt64, samples: [Int16], focusedPushToTalk: Bool) async throws {
        try await submitVoicePCM(generation: generation, samples: samples)
    }
    /// Services without a voice roster simply report nobody.
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant] { [] }
    /// Services without a video transport accept frames and send nothing.
    func submitVideoFrame(generation: UInt64, videoGrant: UInt64, frame: Data) async throws -> UInt32 { 0 }
    func submitScreenFrame(generation: UInt64, publishSerial: UInt64, frame: Data) async throws -> UInt32 { 0 }
    func videoControl(generation: UInt64, publishSerial: UInt64?) async -> VideoSendControl? { nil }
    func requestVideoKeyframe(generation: UInt64, user: UInt64, screen: Bool) async {}
    func submitScreenPCM(generation: UInt64, publishSerial: UInt64, audioEpoch: UInt64, samples: [Int16]) async throws {}
    /// Services without video signalling report success without telling Discord.
    func setSelfVideo(generation: UInt64, videoGrant: UInt64, selfVideo: Bool) async throws {}
    func startScreenSession(generation: UInt64, watching: UInt64?, videoGrant: UInt64?) async throws {
        throw DiscordServiceError.sendFailed("Screen sharing is unavailable")
    }
    func stopScreenSession(generation: UInt64, watching: Bool) async throws {}
    func stopScreenWatch(generation: UInt64, user: UInt64) async throws {
        try await stopScreenSession(generation: generation, watching: true)
    }
    func receiveScreenFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] { [] }
    func receiveScreenPCM(generation: UInt64, watchSerial: UInt64) async -> [Int16] { [] }
    /// Services without a blocking receive wait out the timeout, then report whatever the
    /// immediate path delivers, so callers never busy-loop on an empty result.
    func receiveScreenPCM(generation: UInt64, watchSerial: UInt64, timeoutMilliseconds: UInt64) async -> [Int16] {
        let samples = await receiveScreenPCM(generation: generation, watchSerial: watchSerial)
        guard samples.isEmpty, timeoutMilliseconds > 0 else { return samples }
        try? await Task.sleep(for: .milliseconds(timeoutMilliseconds))
        guard !Task.isCancelled else { return samples }
        return await receiveScreenPCM(generation: generation, watchSerial: watchSerial)
    }
    /// Services without a video receiver deliver no frames.
    func receiveVideoFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] { [] }
    /// Services without a blocking video receive wait out the timeout, then report whatever
    /// the immediate path delivers, so callers never busy-loop on an empty result.
    func receiveVideoFrames(generation: UInt64, timeoutMilliseconds: UInt64) async -> [VoiceRemoteVideoFrame] {
        let frames = await receiveVideoFrames(generation: generation)
        guard frames.isEmpty, timeoutMilliseconds > 0 else { return frames }
        try? await Task.sleep(for: .milliseconds(timeoutMilliseconds))
        guard !Task.isCancelled else { return frames }
        return await receiveVideoFrames(generation: generation)
    }
    func setScreenQuality(_ configuration: VideoEncoderConfiguration) async throws {}
    func voiceQualityEntitlement(guild: UInt64) async -> VoiceQualityEntitlement { VoiceQualityEntitlement() }
}

extension CoreDiscordClient: VoiceClientService {
    nonisolated func canPublishVideo(generation: UInt64, videoGrant: UInt64) -> Bool {
        client.canPublishVideo(generation: generation, videoGrant: videoGrant)
    }
    func voiceAccess(guild: UInt64, channel: UInt64) async -> VoiceAccess {
        client.voiceAccess(guild: guild, channel: channel)
    }
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        try await joinVoice(guild: guild, channel: channel, limit: .allowed)
    }
    func joinVoice(guild: UInt64, channel: UInt64, limit: VoiceAccess) async throws {
        try Task.checkCancellation()
        // The core offers receive-only H.265 only when this Mac can hardware-decode HEVC.
        client.setVoiceHevcReceive(enabled: VideoDecoder.hevcHardwareDecodeSupported)
        try client.joinVoiceWithAccess(guild: guild, channel: channel, limit: limit)
    }
    func leaveVoice() async throws { try await client.leaveVoice() }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {
        try Task.checkCancellation()
        try client.setVoiceControls(muted: muted, deafened: deafened)
    }
    func voiceState() async -> VoiceSessionState {
        let state = client.voiceSnapshot()
        // Drained after the snapshot: a failure the snapshot shows has already noted its cause.
        for line in client.takeVoiceDiagnostics() { voiceLog.notice("\(line, privacy: .public)") }
        return VoiceSessionState(generation: state.generation, guild: state.guild, channel: state.channel,
                                 phase: state.phase, muted: state.muted, deafened: state.deafened,
                                 access: state.access, serverInputBlocked: state.serverInputBlocked,
                                 serverOutputBlocked: state.serverOutputBlocked,
                                 controlsPending: state.controlsPending, error: state.error, region: state.region,
                                 videoGrant: state.videoGrant, canSendCamera: state.videoGrant != nil && state.video.ready,
                                 canShareScreen: state.screen.ready, sharingScreen: state.screen.sharing,
                                 screenPublishSerial: state.screen.publishSerial,
                                 screenPublishAudioEpoch: state.screen.publishAudioEpoch,
                                 screenPublishClosing: state.screen.publishClosing,
                                 watchingScreen: state.screen.watching, screenWatchSerial: state.screen.watchSerial,
                                 screenWatchers: state.screen.watchers.map {
                                     VoiceScreenWatcher(userId: $0.userId, watchSerial: $0.watchSerial)
                                 },
                                 screenError: state.screen.error,
                                 connection: VoiceConnectionDetails(
                                     pingMilliseconds: state.connection.pingMs.map(Int.init),
                                     endpoint: state.connection.endpoint,
                                     encryptionMode: state.connection.encryptionMode,
                                     daveProtocol: Int(state.connection.daveProtocol),
                                     privacyCode: state.connection.privacyCode))
    }
    func setScreenQuality(_ configuration: VideoEncoderConfiguration) async throws {
        try client.setVoiceScreenQuality(quality: VoiceScreenQuality(
            width: UInt32(configuration.width), height: UInt32(configuration.height),
            framerate: UInt32(configuration.frameRate), bitrate: UInt32(configuration.bitrate)))
    }
    func voiceQualityEntitlement(guild: UInt64) async -> VoiceQualityEntitlement {
        let value = client.voiceQualityEntitlement(guild: guild == 0 ? nil : guild)
        return VoiceQualityEntitlement(premiumType: Int(value.premiumType),
                                       guildBoostTier: Int(value.guildPremiumTier))
    }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {
        try client.submitVoicePcm(generation: generation, samples: samples)
    }
    func submitVoiceInput(generation: UInt64, samples: [Int16], focusedPushToTalk: Bool) async throws {
        try Task.checkCancellation()
        try client.submitVoiceInput(generation: generation, samples: samples, focusedPushToTalk: focusedPushToTalk)
    }
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] {
        await client.receiveVoicePcmPerUser(generation: generation).map {
            VoiceUserAudioFrame(generation: $0.generation, userId: $0.userId, samples: $0.samples)
        }
    }
    func submitVideoFrame(generation: UInt64, videoGrant: UInt64, frame: Data) async throws -> UInt32 {
        try await client.submitVoiceVideoFrame(generation: generation, videoGrant: videoGrant, frame: frame)
    }
    func videoControl(generation: UInt64, publishSerial: UInt64?) async -> VideoSendControl? {
        client.voiceVideoControl(generation: generation, publishSerial: publishSerial).map {
            VideoSendControl(bitrate: Int($0.bitrate), keyframe: $0.keyframe)
        }
    }
    func requestVideoKeyframe(generation: UInt64, user: UInt64, screen: Bool) async {
        client.requestVoiceVideoKeyframe(generation: generation, userId: user, screen: screen)
    }
    func setSelfVideo(generation: UInt64, videoGrant: UInt64, selfVideo: Bool) async throws {
        try client.setVoiceCamera(generation: generation, videoGrant: videoGrant, enabled: selfVideo)
    }
    func startScreenSession(generation: UInt64, watching: UInt64?, videoGrant: UInt64?) async throws {
        try client.startVoiceScreen(generation: generation, watchUser: watching, videoGrant: videoGrant)
    }
    func stopScreenSession(generation: UInt64, watching: Bool) async throws {
        try client.stopVoiceScreen(generation: generation, watching: watching)
    }
    func stopScreenWatch(generation: UInt64, user: UInt64) async throws {
        try client.stopVoiceScreenWatch(generation: generation, userId: user)
    }
    func submitScreenFrame(generation: UInt64, publishSerial: UInt64, frame: Data) async throws -> UInt32 {
        try client.submitVoiceScreenFrame(generation: generation, publishSerial: publishSerial, frame: frame)
    }
    func submitScreenPCM(generation: UInt64, publishSerial: UInt64, audioEpoch: UInt64, samples: [Int16]) async throws {
        try client.submitVoiceScreenPcm(generation: generation, publishSerial: publishSerial,
                                        audioEpoch: audioEpoch, samples: samples)
    }
    func receiveScreenFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] {
        client.receiveVoiceScreenFrames(generation: generation).map {
            VoiceRemoteVideoFrame(generation: $0.generation, userId: $0.userId,
                                  timestamp: $0.timestamp, codec: VideoCodec(wireName: $0.codec),
                                  data: $0.data)
        }
    }
    func receiveScreenPCM(generation: UInt64, watchSerial: UInt64) async -> [Int16] {
        client.receiveVoiceScreenPcm(generation: generation, watchSerial: watchSerial)
    }
    func receiveScreenPCM(generation: UInt64, watchSerial: UInt64, timeoutMilliseconds: UInt64) async -> [Int16] {
        await client.receiveVoiceScreenPcmWait(generation: generation, watchSerial: watchSerial,
                                               timeoutMs: timeoutMilliseconds)
    }
    func receiveVideoFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] {
        client.receiveVoiceVideoFrames(generation: generation).map {
            VoiceRemoteVideoFrame(generation: $0.generation, userId: $0.userId,
                                  timestamp: $0.timestamp, codec: VideoCodec(wireName: $0.codec),
                                  data: $0.data)
        }
    }
    func receiveVideoFrames(generation: UInt64, timeoutMilliseconds: UInt64) async -> [VoiceRemoteVideoFrame] {
        await client.receiveVoiceVideoFramesWait(generation: generation, timeoutMs: timeoutMilliseconds).map {
            VoiceRemoteVideoFrame(generation: $0.generation, userId: $0.userId,
                                  timestamp: $0.timestamp, codec: VideoCodec(wireName: $0.codec),
                                  data: $0.data)
        }
    }
}
