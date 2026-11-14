import COpus

public enum OpusError: Error, Equatable {
    case invalidPCMCount(Int)
    case invalidPLCFrameCount(Int)
    case nonFinitePCM
    case invalidPacketSize(Int)
    case codec(Int32)
}

/// Owned, stateful 48 kHz stereo codec. Instances must not be used concurrently.
public final class OpusEncoder {
    public static let framesPerPacket = 960
    public static let samplesPerPacket = 1920
    /// RFC 6716 bounds each coded frame to 1275 bytes; 20 ms encoder output fits here.
    public static let maxPacketBytes = 1275
    private let state: OpaquePointer

    public init() throws {
        var error: Int32 = 0
        guard let state = opus_encoder_create(48_000, 2, OPUS_APPLICATION_VOIP, &error) else {
            throw OpusError.codec(error)
        }
        self.state = state
    }
    deinit { opus_encoder_destroy(state) }

    public func encode(_ pcm: [Float]) throws -> [UInt8] {
        guard pcm.count == Self.samplesPerPacket else { throw OpusError.invalidPCMCount(pcm.count) }
        guard pcm.allSatisfy(\.isFinite) else { throw OpusError.nonFinitePCM }
        var packet = [UInt8](repeating: 0, count: Self.maxPacketBytes)
        let count = pcm.withUnsafeBufferPointer { input in
            packet.withUnsafeMutableBufferPointer { output in
                opus_encode_float(state, input.baseAddress!, Int32(Self.framesPerPacket), output.baseAddress!, Int32(output.count))
            }
        }
        guard count > 0 else { throw OpusError.codec(count) }
        return Array(packet.prefix(Int(count)))
    }
    public func reset() throws {
        let result = pc_opus_encoder_reset(state)
        guard result == OPUS_OK else { throw OpusError.codec(result) }
    }
}

public final class OpusDecoder {
    public static let maxFramesPerPacket = 5760
    /// An Opus packet can contain multiple frames and is bounded to 120 ms.
    public static let maxPacketBytes = 1275 * 48 + 2
    private let state: OpaquePointer
    public init() throws {
        var error: Int32 = 0
        guard let state = opus_decoder_create(48_000, 2, &error) else { throw OpusError.codec(error) }
        self.state = state
    }
    deinit { opus_decoder_destroy(state) }
    /// Returns interleaved stereo samples; duration is determined by the packet.
    public func decode(_ packet: [UInt8]) throws -> [Float] {
        guard !packet.isEmpty && packet.count <= Self.maxPacketBytes else { throw OpusError.invalidPacketSize(packet.count) }
        var pcm = [Float](repeating: 0, count: Self.maxFramesPerPacket * 2)
        let frames = packet.withUnsafeBufferPointer { input in
            pcm.withUnsafeMutableBufferPointer { output in
                opus_decode_float(state, input.baseAddress, Int32(input.count), output.baseAddress!, Int32(Self.maxFramesPerPacket), 0)
            }
        }
        guard frames >= 0 else { throw OpusError.codec(frames) }
        return Array(pcm.prefix(Int(frames) * 2))
    }
    /// Conceal one 20 ms loss. The session owner must enforce readiness and reset.
    public func concealLoss(frames: Int = 960) throws -> [Float] {
        guard frames == 960 else { throw OpusError.invalidPLCFrameCount(frames) }
        var pcm = [Float](repeating: 0, count: frames * 2)
        let decoded = pcm.withUnsafeMutableBufferPointer { output in
            opus_decode_float(state, nil, 0, output.baseAddress!, Int32(frames), 0)
        }
        guard decoded == frames else { throw OpusError.codec(decoded) }
        return pcm
    }
    public func reset() throws {
        let result = pc_opus_decoder_reset(state)
        guard result == OPUS_OK else { throw OpusError.codec(result) }
    }
}
