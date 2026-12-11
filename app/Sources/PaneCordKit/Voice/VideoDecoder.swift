import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// The decoder's lifecycle.
public enum VideoDecoderState: Equatable, Sendable {
    case idle
    case running
    case failed(String)
}

/// The transition table behind `VideoDecoderState`. Only the moves below are legal; anything else
/// is refused and the state is left as it was.
struct VideoDecoderStateMachine: Equatable, Sendable {
    private(set) var state: VideoDecoderState

    init(state: VideoDecoderState = .idle) {
        self.state = state
    }

    var isRunning: Bool { state == .running }

    /// idle -> running. Refused while a session is already running, and refused from `failed` so
    /// the reason survives until the caller resets it.
    @discardableResult
    mutating func start() -> Bool {
        guard state == .idle else { return false }
        state = .running
        return true
    }

    /// running -> idle. Refused while idle, and refused from `failed` so the reason survives.
    @discardableResult
    mutating func stop() -> Bool {
        guard state == .running else { return false }
        state = .idle
        return true
    }

    /// running -> failed. A failure while idle is refused: there is no session to fail.
    @discardableResult
    mutating func fail(_ reason: String) -> Bool {
        guard state == .running else { return false }
        state = .failed(reason)
        return true
    }

    /// failed -> idle, so a retry can build a new session.
    @discardableResult
    mutating func reset() -> Bool {
        guard case .failed = state else { return false }
        state = .idle
        return true
    }
}

/// Decides which participants' video is shown. One tile per user, bounded in count: a frame from
/// a user beyond the ceiling drops the tile that has gone longest without one. The value holds no
/// clock, so a test drives it.
public struct VideoTileRule: Equatable, Sendable {
    /// The most tiles shown at once.
    public static let maximumTiles = 6

    /// The users with a tile, oldest first.
    public private(set) var users: [UInt64] = []

    public init() {}

    public var count: Int { users.count }
    public var isEmpty: Bool { users.isEmpty }

    public func contains(_ user: UInt64) -> Bool { users.contains(user) }

    /// Records a frame from `user` and returns the users whose tiles were dropped. A user that
    /// already has a tile moves to the newest position, so the tile that has gone longest without
    /// a frame is the one a new user displaces.
    @discardableResult
    public mutating func admit(_ user: UInt64) -> [UInt64] {
        users.removeAll { $0 == user }
        users.append(user)
        let excess = users.count - Self.maximumTiles
        guard excess > 0 else { return [] }
        let evicted = Array(users.prefix(excess))
        users.removeFirst(excess)
        return evicted
    }

    /// Drops a user's tile, for a participant who left the call.
    @discardableResult
    public mutating func remove(_ user: UInt64) -> Bool {
        let before = users.count
        users.removeAll { $0 == user }
        return users.count != before
    }

    /// Drops every tile, for the end of a call.
    public mutating func removeAll() {
        users.removeAll()
    }
}

/// The NAL units in one encoded frame. VideoToolbox emits length-prefixed units, a stream from
/// another client arrives with Annex-B start codes, and a depacketized frame can be a single bare
/// unit. A frame that parses as none of those is reported as no units, so the caller drops it.
enum VideoNALUnits {
    static func parse(_ data: Data) -> [Data] {
        let prefixed = lengthPrefixed(data)
        if !prefixed.isEmpty { return prefixed }
        let annexBUnits = annexB(data)
        if !annexBUnits.isEmpty { return annexBUnits }
        return data.isEmpty ? [] : [data]
    }

    /// The H.264 NAL unit type, from the first byte's low five bits.
    static func type(_ unit: Data) -> UInt8? {
        unit.first.map { $0 & 0x1F }
    }

    /// The H.265 NAL unit type, from bits 1–6 of the first byte.
    static func hevcType(_ unit: Data) -> UInt8? {
        unit.first.map { ($0 >> 1) & 0x3F }
    }

    /// Units framed by a four-byte big-endian length. Anything that does not consume the whole
    /// buffer is not this framing.
    private static func lengthPrefixed(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var units: [Data] = []
        var offset = 0
        while offset + 4 <= bytes.count {
            let length = Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16
                | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length > 0, offset + 4 + length <= bytes.count else { return [] }
            units.append(Data(bytes[(offset + 4)..<(offset + 4 + length)]))
            offset += 4 + length
        }
        guard offset == bytes.count else { return [] }
        return units
    }

    /// Units framed by a three- or four-byte start code. Trailing zero bytes belong to the
    /// framing, not to the unit.
    private static func annexB(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var units: [Data] = []
        var start: Int?
        var index = 0
        while index + 2 < bytes.count {
            guard bytes[index] == 0, bytes[index + 1] == 0 else { index += 1; continue }
            let header: Int
            if bytes[index + 2] == 1 {
                header = 3
            } else if bytes[index + 2] == 0, index + 3 < bytes.count, bytes[index + 3] == 1 {
                header = 4
            } else {
                index += 1
                continue
            }
            if let from = start, index > from {
                units.append(trimmed(bytes[from..<index]))
            }
            start = index + header
            index += header
        }
        if let from = start, from < bytes.count {
            units.append(trimmed(bytes[from...]))
        }
        return units.filter { !$0.isEmpty }
    }

    private static func trimmed(_ bytes: ArraySlice<UInt8>) -> Data {
        var end = bytes.endIndex
        while end > bytes.startIndex, bytes[end - 1] == 0 { end -= 1 }
        return Data(bytes[bytes.startIndex..<end])
    }
}

/// Collects the buffer a decode produces. The session calls the handler before `decode` returns,
/// possibly on another thread, so the result is behind a lock.
private final class VideoDecodeOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var status: OSStatus = noErr

    func receive(status: OSStatus, imageBuffer: CVImageBuffer?) {
        lock.lock(); defer { lock.unlock() }
        self.status = status
        buffer = imageBuffer
    }

    var result: (buffer: CVPixelBuffer?, status: OSStatus) {
        lock.lock(); defer { lock.unlock() }
        return (buffer, status)
    }
}

/// Decodes one remote participant's H.264 or H.265 stream with VideoToolbox. The session is built
/// from the frame's parameter sets the first time they arrive, so a stream that starts mid-call
/// still decodes, and it is invalidated on stop. A frame that cannot be decoded is dropped and
/// counted; only a session VideoToolbox refuses is a failure. A frame in the other codec retires
/// the session, so a source that switches format starts over from its next keyframe.
///
/// One decoder serves one participant: the parameter sets and the session belong to that stream.
public final class VideoDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var machine = VideoDecoderStateMachine()
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    /// Fingerprint of the parameter sets `format` was built from. A keyframe
    /// whose sets fingerprint differently (a resolution or profile change
    /// under the same codec) retires the format and session; frames without
    /// parameter sets never disturb a running stream.
    private var parameterFingerprint: Data?
    private var codec: VideoCodec = .h264

    /// Whether this Mac has a hardware HEVC decoder. The voice core only offers
    /// to receive H.265 when this holds.
    public static var hevcHardwareDecodeSupported: Bool {
        VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    }

    public init() {}

    deinit {
        stop()
    }

    /// The decoder's lifecycle, safe to read from any thread.
    public var state: VideoDecoderState {
        lock.lock(); defer { lock.unlock() }
        return machine.state
    }

    public var isRunning: Bool { state == .running }

    /// Decodes one encoded H.264 frame.
    public func decode(_ data: Data, at timestamp: CMTime) -> CVPixelBuffer? {
        decode(data, at: timestamp, codec: .h264)
    }

    /// Decodes one encoded frame in `codec`. Returns nil when the frame cannot be decoded, which
    /// leaves the decoder running. A codec different from the stream so far retires the session
    /// first, so the frame is read with a fresh format description.
    public func decode(_ data: Data, at timestamp: CMTime, codec: VideoCodec) -> CVPixelBuffer? {
        adopt(codec)
        guard !hasFailed else { return nil }
        let units = VideoNALUnits.parse(data)
        guard !units.isEmpty else { return nil }
        guard let format = format(for: units) else { return nil }
        guard let session = session(for: format) else { return nil }
        guard let sample = Self.sampleBuffer(units, format: format, timestamp: timestamp) else {
            return nil
        }
        let output = VideoDecodeOutput()
        let status = VTDecompressionSessionDecodeFrame(session,
                                                      sampleBuffer: sample,
                                                      flags: [],
                                                      infoFlagsOut: nil) { status, _, imageBuffer, _, _ in
            output.receive(status: status, imageBuffer: imageBuffer)
        }
        guard status == noErr else { return nil }
        let result = output.result
        guard result.status == noErr, let buffer = result.buffer else { return nil }
        return buffer
    }

    /// Ends the session and releases it. The state returns to idle from either running or failed,
    /// so a stopped decoder can be started again.
    public func stop() {
        lock.lock()
        let session = self.session
        self.session = nil
        format = nil
        parameterFingerprint = nil
        if !machine.stop() { _ = machine.reset() }
        lock.unlock()
        guard let session else { return }
        VTDecompressionSessionInvalidate(session)
    }

    private var hasFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    /// Records the stream's codec, ending the session when it changed so the
    /// next keyframe builds a format description for the new codec.
    private func adopt(_ newCodec: VideoCodec) {
        lock.lock()
        let changed = codec != newCodec
        lock.unlock()
        guard changed else { return }
        stop()
        lock.lock()
        codec = newCodec
        lock.unlock()
    }

    private var currentCodec: VideoCodec {
        lock.lock(); defer { lock.unlock() }
        return codec
    }

    /// The format description the frame's parameter sets describe, built once per stream. A frame
    /// without both sets cannot start a session, so it is dropped until a keyframe carrying them
    /// arrives. A keyframe whose parameter sets differ from the ones the live
    /// format was built from (the same codec at a new resolution) retires the
    /// session and is read with a fresh format description instead.
    private func format(for units: [Data]) -> CMVideoFormatDescription? {
        let codec = currentCodec
        let candidateFingerprint = Self.parameterFingerprint(from: units, codec: codec)
        lock.lock()
        let existing = format
        let existingFingerprint = parameterFingerprint
        lock.unlock()
        if let existing {
            guard let candidateFingerprint, candidateFingerprint != existingFingerprint else {
                return existing
            }
            guard let created = Self.formatDescription(from: units, codec: codec) else {
                return existing
            }
            stop()
            lock.lock()
            format = created
            parameterFingerprint = candidateFingerprint
            lock.unlock()
            return created
        }
        guard let created = Self.formatDescription(from: units, codec: codec) else { return nil }
        lock.lock()
        format = created
        parameterFingerprint = candidateFingerprint
        lock.unlock()
        return created
    }

    /// Length-prefixed concatenation of the parameter sets a frame carries,
    /// or nil when it carries none complete enough to build a format from.
    /// Internal so a test can exercise the change detection without a session.
    static func parameterFingerprint(from units: [Data], codec: VideoCodec) -> Data? {
        let sets: [Data]
        switch codec {
        case .h264:
            guard let sps = units.first(where: { VideoNALUnits.type($0) == 7 }),
                  let pps = units.first(where: { VideoNALUnits.type($0) == 8 }) else { return nil }
            sets = [sps, pps]
        case .h265:
            guard let vps = units.first(where: { VideoNALUnits.hevcType($0) == 32 }),
                  let sps = units.first(where: { VideoNALUnits.hevcType($0) == 33 }),
                  let pps = units.first(where: { VideoNALUnits.hevcType($0) == 34 }) else { return nil }
            sets = [vps, sps, pps]
        }
        var fingerprint = Data()
        for set in sets {
            var length = UInt32(set.count).bigEndian
            fingerprint.append(Data(bytes: &length, count: 4))
            fingerprint.append(set)
        }
        return fingerprint
    }

    /// The session for the format description, built once per stream.
    private func session(for format: CMVideoFormatDescription) -> VTDecompressionSession? {
        lock.lock()
        let existing = session
        lock.unlock()
        if let existing { return existing }
        lock.lock()
        _ = machine.start()
        lock.unlock()
        let created = Self.makeSession(format: format)
        guard let createdSession = created.session else {
            fail("VideoToolbox could not create a decompression session (status \(created.status)).")
            return nil
        }
        lock.lock()
        session = createdSession
        lock.unlock()
        return createdSession
    }

    private func fail(_ reason: String) {
        lock.lock()
        _ = machine.fail(reason)
        lock.unlock()
    }

    /// The format description the parameter sets describe. A frame without every set its codec
    /// needs (SPS+PPS for H.264, VPS+SPS+PPS for H.265) cannot start a session. Internal so a
    /// test can build one from a known fixture without decoding.
    static func formatDescription(from units: [Data], codec: VideoCodec) -> CMVideoFormatDescription? {
        switch codec {
        case .h264:
            guard let sps = units.first(where: { VideoNALUnits.type($0) == 7 }),
                  let pps = units.first(where: { VideoNALUnits.type($0) == 8 }) else { return nil }
            return sps.withUnsafeBytes { spsBytes -> CMVideoFormatDescription? in
                pps.withUnsafeBytes { ppsBytes -> CMVideoFormatDescription? in
                    guard let spsPointer = spsBytes.bindMemory(to: UInt8.self).baseAddress,
                          let ppsPointer = ppsBytes.bindMemory(to: UInt8.self).baseAddress else {
                        return nil
                    }
                    var pointers: [UnsafePointer<UInt8>] = [spsPointer, ppsPointer]
                    var sizes: [Int] = [sps.count, pps.count]
                    var format: CMVideoFormatDescription?
                    let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 2,
                        parameterSetPointers: &pointers,
                        parameterSetSizes: &sizes,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &format)
                    guard status == noErr else { return nil }
                    return format
                }
            }
        case .h265:
            guard let vps = units.first(where: { VideoNALUnits.hevcType($0) == 32 }),
                  let sps = units.first(where: { VideoNALUnits.hevcType($0) == 33 }),
                  let pps = units.first(where: { VideoNALUnits.hevcType($0) == 34 }) else { return nil }
            return vps.withUnsafeBytes { vpsBytes -> CMVideoFormatDescription? in
                sps.withUnsafeBytes { spsBytes -> CMVideoFormatDescription? in
                    pps.withUnsafeBytes { ppsBytes -> CMVideoFormatDescription? in
                        guard let vpsPointer = vpsBytes.bindMemory(to: UInt8.self).baseAddress,
                              let spsPointer = spsBytes.bindMemory(to: UInt8.self).baseAddress,
                              let ppsPointer = ppsBytes.bindMemory(to: UInt8.self).baseAddress else {
                            return nil
                        }
                        var pointers: [UnsafePointer<UInt8>] = [vpsPointer, spsPointer, ppsPointer]
                        var sizes: [Int] = [vps.count, sps.count, pps.count]
                        var format: CMVideoFormatDescription?
                        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 3,
                            parameterSetPointers: &pointers,
                            parameterSetSizes: &sizes,
                            nalUnitHeaderLength: 4,
                            extensions: nil,
                            formatDescriptionOut: &format)
                        guard status == noErr else { return nil }
                        return format
                    }
                }
            }
        }
    }

    /// Builds the session for a format description. A machine without a hardware H.264 decoder
    /// still gets a session, in software, so the decoder works everywhere; the status of the last
    /// attempt is what a failure reports.
    private static func makeSession(format: CMVideoFormatDescription) -> (session: VTDecompressionSession?, status: OSStatus) {
        let hardware: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: NSNumber(value: true),
        ]
        var created: VTDecompressionSession?
        var status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault,
                                                  formatDescription: format,
                                                  decoderSpecification: hardware as CFDictionary,
                                                  imageBufferAttributes: nil,
                                                  outputCallback: nil,
                                                  decompressionSessionOut: &created)
        if status != noErr {
            status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault,
                                                  formatDescription: format,
                                                  decoderSpecification: nil,
                                                  imageBufferAttributes: nil,
                                                  outputCallback: nil,
                                                  decompressionSessionOut: &created)
        }
        guard status == noErr, let session = created else { return (nil, status) }
        return (session, noErr)
    }

    /// One sample buffer holding the frame's units, length-prefixed the way the format
    /// description says they are.
    private static func sampleBuffer(_ units: [Data],
                                     format: CMVideoFormatDescription,
                                     timestamp: CMTime) -> CMSampleBuffer? {
        var avcc = Data()
        for unit in units {
            let length = UInt32(unit.count)
            avcc.append(UInt8((length >> 24) & 0xFF))
            avcc.append(UInt8((length >> 16) & 0xFF))
            avcc.append(UInt8((length >> 8) & 0xFF))
            avcc.append(UInt8(length & 0xFF))
            avcc.append(unit)
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
                                                 memoryBlock: nil,
                                                 blockLength: avcc.count,
                                                 blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil,
                                                 offsetToData: 0,
                                                 dataLength: avcc.count,
                                                 flags: 0,
                                                 blockBufferOut: &block) == kCMBlockBufferNoErr,
              let block else { return nil }
        let copied: OSStatus? = avcc.withUnsafeBytes { bytes -> OSStatus? in
            guard let base = bytes.baseAddress else { return nil }
            return CMBlockBufferReplaceDataBytes(with: base,
                                                 blockBuffer: block,
                                                 offsetIntoDestination: 0,
                                                 dataLength: avcc.count)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        var sample: CMSampleBuffer?
        var size = avcc.count
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: timestamp,
                                        decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault,
                                        dataBuffer: block,
                                        formatDescription: format,
                                        sampleCount: 1,
                                        sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size,
                                        sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }
}
