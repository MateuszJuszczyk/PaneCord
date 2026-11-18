import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// The codec the encoder produces. H.264 is the only one a session is built for.
public enum VideoCodec: Equatable, Sendable {
    case h264
}

/// Why a configuration cannot be used. A rejected configuration is reported rather than clamped,
/// so a caller cannot believe it is encoding 720p while the session runs at something else.
public enum VideoEncoderConfigurationRejection: Equatable, Sendable {
    case dimensionOutOfRange(width: Int, height: Int)
    case oddDimension(width: Int, height: Int)
    case frameRateOutOfRange(Int)
    case bitrateOutOfRange(Int)
    case keyframeIntervalOutOfRange(Int)

    /// What the panel would show.
    public var message: String {
        switch self {
        case let .dimensionOutOfRange(width, height):
            return "\(width)×\(height) is not a size the encoder can use."
        case let .oddDimension(width, height):
            return "\(width)×\(height) has an odd side. H.264 needs even dimensions."
        case let .frameRateOutOfRange(rate):
            return "\(rate) frames per second is outside the range the encoder accepts."
        case let .bitrateOutOfRange(bitrate):
            return "\(bitrate) bits per second is outside the range the encoder accepts."
        case let .keyframeIntervalOutOfRange(interval):
            return "A keyframe every \(interval) frames is outside the range the encoder accepts."
        }
    }
}

/// What the encoder is asked to produce. Validated as a whole before a session is created.
public struct VideoEncoderConfiguration: Equatable, Sendable {
    /// The smallest side a session is asked to encode.
    public static let minimumDimension = 16
    /// The largest side a session is asked to encode. A 4K frame is the ceiling.
    public static let maximumDimension = 4096
    public static let frameRateRange = 1...120
    public static let maximumBitrate = 50_000_000
    public static let keyframeIntervalRange = 1...600

    public let width: Int
    public let height: Int
    public let frameRate: Int
    public let bitrate: Int
    public let keyframeInterval: Int
    public let codec: VideoCodec

    public init(width: Int,
                height: Int,
                frameRate: Int,
                bitrate: Int,
                keyframeInterval: Int,
                codec: VideoCodec = .h264) {
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.bitrate = bitrate
        self.keyframeInterval = keyframeInterval
        self.codec = codec
    }

    /// The reason the configuration cannot be used, or nil when it can.
    public var rejection: VideoEncoderConfigurationRejection? {
        guard width >= Self.minimumDimension, height >= Self.minimumDimension,
              width <= Self.maximumDimension, height <= Self.maximumDimension else {
            return .dimensionOutOfRange(width: width, height: height)
        }
        guard width.isMultiple(of: 2), height.isMultiple(of: 2) else {
            return .oddDimension(width: width, height: height)
        }
        guard Self.frameRateRange.contains(frameRate) else { return .frameRateOutOfRange(frameRate) }
        guard bitrate > 0, bitrate <= Self.maximumBitrate else { return .bitrateOutOfRange(bitrate) }
        guard Self.keyframeIntervalRange.contains(keyframeInterval) else {
            return .keyframeIntervalOutOfRange(keyframeInterval)
        }
        return nil
    }

    public var isValid: Bool { rejection == nil }
}

/// Decides which captured frames reach the encoder. A camera running faster than the target frame
/// rate would otherwise queue frames the encoder cannot keep up with. The value holds no clock:
/// the caller supplies the timestamp, so a test can drive it.
public struct VideoFramePacing: Equatable, Sendable {
    public let frameRate: Int
    private var lastEncoded: CMTime?

    public init(frameRate: Int) {
        self.frameRate = frameRate
    }

    /// The shortest gap between two encoded frames. A frame rate below one has no meaning, so the
    /// interval stays valid rather than becoming a zero timescale.
    public var interval: CMTime {
        CMTime(value: 1, timescale: CMTimeScale(max(1, frameRate)))
    }

    /// Whether a frame captured at `timestamp` should be encoded. The first frame always is, and a
    /// frame that arrives at or after the interval is encoded and becomes the new reference.
    /// A timestamp that goes backwards means the capture clock restarted, so the frame is encoded
    /// and the reference follows it rather than stalling until the old clock catches up. A
    /// timestamp that is not numeric cannot be paced and is encoded.
    public mutating func shouldEncode(at timestamp: CMTime) -> Bool {
        guard timestamp.isNumeric else { return true }
        guard let last = lastEncoded else {
            lastEncoded = timestamp
            return true
        }
        if CMTimeCompare(timestamp, last) < 0 {
            lastEncoded = timestamp
            return true
        }
        guard CMTimeCompare(timestamp, CMTimeAdd(last, interval)) >= 0 else { return false }
        lastEncoded = timestamp
        return true
    }
}

/// Paces captured frames before they reach the encoder. The capture queue calls `admits`, so the
/// pacing state lives behind a lock instead of on the main actor.
final class VideoFrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var pacing: VideoFramePacing

    init(frameRate: Int) {
        pacing = VideoFramePacing(frameRate: frameRate)
    }

    /// Whether a frame captured at `timestamp` should be encoded.
    func admits(_ timestamp: CMTime) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return pacing.shouldEncode(at: timestamp)
    }
}

/// The encoder's lifecycle.
public enum VideoEncoderState: Equatable, Sendable {
    case idle
    case configuring
    case running
    case failed(String)
}

/// The transition table behind `VideoEncoderState`. Only the moves below are legal; anything else
/// is refused and the state is left as it was.
struct VideoEncoderStateMachine: Equatable, Sendable {
    private(set) var state: VideoEncoderState

    init(state: VideoEncoderState = .idle) {
        self.state = state
    }

    var isRunning: Bool { state == .running }

    /// idle -> configuring. Refused while a session is already being built or running.
    @discardableResult
    mutating func beginConfiguration() -> Bool {
        guard state == .idle else { return false }
        state = .configuring
        return true
    }

    /// configuring -> running. Refused from any other state, so a session that was never built
    /// cannot be reported as running.
    @discardableResult
    mutating func finishConfiguration() -> Bool {
        guard state == .configuring else { return false }
        state = .running
        return true
    }

    /// configuring or running -> idle. Refused while idle, and refused from `failed` so the reason
    /// survives until the caller clears it.
    @discardableResult
    mutating func stop() -> Bool {
        guard state == .configuring || state == .running else { return false }
        state = .idle
        return true
    }

    /// configuring or running -> failed. A failure while idle is refused: there is no session to
    /// fail.
    @discardableResult
    mutating func fail(_ reason: String) -> Bool {
        guard state == .configuring || state == .running else { return false }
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

/// One encoded frame. The data is the codec's own bitstream for that frame, length-prefixed the
/// way VideoToolbox emits it. The caller hands it to the core, which packetizes and encrypts it.
public struct VideoEncodedFrame: Equatable, Sendable {
    public let data: Data
    public let presentationTime: CMTime
    public let isKeyframe: Bool
}

/// A pixel buffer crossing onto the encode queue. CoreVideo buffers are not marked Sendable.
private struct VideoPixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

/// Receives the session's output on VideoToolbox's own thread and forwards it to the caller. The
/// session holds it unretained through the refcon, so the encoder keeps it alive until the session
/// is invalidated.
private final class VideoEncoderOutput: @unchecked Sendable {
    private let onFrame: @Sendable (VideoEncodedFrame) -> Void

    init(onFrame: @escaping @Sendable (VideoEncodedFrame) -> Void) {
        self.onFrame = onFrame
    }

    func receive(status: OSStatus, flags: VTEncodeInfoFlags, sampleBuffer: CMSampleBuffer?) {
        guard status == noErr, !flags.contains(.frameDropped), let sampleBuffer else { return }
        guard let data = Self.data(from: sampleBuffer) else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer,
                                                                  createIfNecessary: false) as? [[String: Any]]
        let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool ?? false
        onFrame(VideoEncodedFrame(data: data,
                                  presentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                                  isKeyframe: !notSync))
    }

    /// The frame's bytes, copied out of the block buffer the session owns.
    private static func data(from sampleBuffer: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block,
                                          atOffset: 0,
                                          lengthAtOffsetOut: nil,
                                          totalLengthOut: &length,
                                          dataPointerOut: &pointer) == noErr,
              let pointer, length > 0 else { return nil }
        return Data(bytes: pointer, count: length)
    }
}

/// VideoToolbox's output callback. The refcon is the `VideoEncoderOutput` the session was created
/// with.
private let videoEncoderOutputCallback: VTCompressionOutputCallback = { refcon, _, status, flags, sampleBuffer in
    guard let refcon else { return }
    Unmanaged<VideoEncoderOutput>.fromOpaque(refcon).takeUnretainedValue()
        .receive(status: status, flags: flags, sampleBuffer: sampleBuffer)
}

/// Encodes captured pixel buffers with VideoToolbox. The session is H.264, hardware accelerated
/// where the machine offers it, and real-time: no frame reordering and no lookahead. A keyframe is
/// forced every `keyframeInterval` frames and on request. Encoded frames are handed to `onFrame`
/// on the encode queue; the caller decides where they go.
///
/// Call start and stop from the same control context.
public final class VideoEncoder: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "PaneCord.video.encode")
    private let onFrame: @Sendable (VideoEncodedFrame) -> Void
    private var machine = VideoEncoderStateMachine()
    private var session: VTCompressionSession?
    private var output: VideoEncoderOutput?
    private var pacing: VideoFramePacing?
    private var forceKeyframe = false

    public init(onFrame: @escaping @Sendable (VideoEncodedFrame) -> Void) {
        self.onFrame = onFrame
    }

    deinit {
        stop()
    }

    /// The encoder's lifecycle, safe to read from any thread.
    public var state: VideoEncoderState {
        lock.lock(); defer { lock.unlock() }
        return machine.state
    }

    public var isRunning: Bool { state == .running }

    /// Starts a session for the configuration. Returns the reason the configuration was refused,
    /// or nil when the session was created. A configuration is checked before anything is built,
    /// so an unusable one never reaches VideoToolbox. A session VideoToolbox refuses leaves the
    /// encoder `failed` with the OS status, and a start while a session is already running is
    /// ignored.
    public func start(_ configuration: VideoEncoderConfiguration) -> VideoEncoderConfigurationRejection? {
        if let rejection = configuration.rejection { return rejection }
        queue.sync {}
        lock.lock()
        _ = machine.reset()
        guard machine.beginConfiguration() else { lock.unlock(); return nil }
        lock.unlock()

        let output = VideoEncoderOutput(onFrame: onFrame)
        let created = Self.makeSession(configuration, output: output)
        guard let session = created.session else {
            fail("VideoToolbox could not create a compression session (status \(created.status)).")
            return nil
        }
        let prepared = VTCompressionSessionPrepareToEncodeFrames(session)
        guard prepared == noErr else {
            VTCompressionSessionInvalidate(session)
            fail("VideoToolbox could not prepare the compression session (status \(prepared)).")
            return nil
        }
        lock.lock()
        self.session = session
        self.output = output
        self.pacing = VideoFramePacing(frameRate: configuration.frameRate)
        self.forceKeyframe = false
        _ = machine.finishConfiguration()
        lock.unlock()
        return nil
    }

    /// Ends the session and releases it. Frames already queued are encoded first, then the session
    /// is invalidated so nothing outlives the encoder. A failure reason is kept, so the caller
    /// still knows why the encoder stopped.
    public func stop() {
        queue.sync {}
        lock.lock()
        let session = self.session
        let output = self.output
        self.session = nil
        self.output = nil
        self.pacing = nil
        self.forceKeyframe = false
        _ = machine.stop()
        lock.unlock()
        withExtendedLifetime(output) {
            guard let session else { return }
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
    }

    /// Forces the next encoded frame to be a keyframe, so a receiver that joins mid-stream can
    /// start decoding. Ignored unless the encoder is running.
    public func requestKeyframe() {
        lock.lock()
        if machine.state == .running { forceKeyframe = true }
        lock.unlock()
    }

    /// Encodes one captured frame. A frame that arrives before the pacing interval has passed is
    /// dropped, so a camera running faster than the target frame rate cannot flood the session.
    /// The frame is encoded on the encode queue, so the capture callback returns without waiting
    /// for VideoToolbox.
    public func encode(_ buffer: CVPixelBuffer, at timestamp: CMTime) {
        let box = VideoPixelBufferBox(buffer: buffer)
        queue.async { self.encodeNow(box.buffer, at: timestamp) }
    }

    private func encodeNow(_ buffer: CVPixelBuffer, at timestamp: CMTime) {
        lock.lock()
        guard machine.state == .running, let session, var pacing else { lock.unlock(); return }
        guard pacing.shouldEncode(at: timestamp) else { lock.unlock(); return }
        self.pacing = pacing
        let keyframe = forceKeyframe
        forceKeyframe = false
        lock.unlock()
        let properties = keyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: NSNumber(value: true)] as CFDictionary
            : nil
        let status = VTCompressionSessionEncodeFrame(session,
                                                     imageBuffer: buffer,
                                                     presentationTimeStamp: timestamp,
                                                     duration: .invalid,
                                                     frameProperties: properties,
                                                     sourceFrameRefcon: nil,
                                                     infoFlagsOut: nil)
        guard status != noErr else { return }
        fail("VideoToolbox refused a frame (status \(status)).")
    }

    private func fail(_ reason: String) {
        lock.lock()
        _ = machine.fail(reason)
        lock.unlock()
    }

    /// Builds the session and applies the configuration to it. A machine without a hardware H.264
    /// encoder still gets a session, in software, so the encoder works everywhere; the status of
    /// the last attempt is what a failure reports.
    private static func makeSession(_ configuration: VideoEncoderConfiguration,
                                    output: VideoEncoderOutput) -> (session: VTCompressionSession?, status: OSStatus) {
        let refcon = Unmanaged.passUnretained(output).toOpaque()
        let hardware: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: NSNumber(value: true),
        ]
        var created: VTCompressionSession?
        var status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
                                                width: Int32(configuration.width),
                                                height: Int32(configuration.height),
                                                codecType: kCMVideoCodecType_H264,
                                                encoderSpecification: hardware as CFDictionary,
                                                imageBufferAttributes: nil,
                                                compressedDataAllocator: nil,
                                                outputCallback: videoEncoderOutputCallback,
                                                refcon: refcon,
                                                compressionSessionOut: &created)
        if status != noErr {
            status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
                                                width: Int32(configuration.width),
                                                height: Int32(configuration.height),
                                                codecType: kCMVideoCodecType_H264,
                                                encoderSpecification: nil,
                                                imageBufferAttributes: nil,
                                                compressedDataAllocator: nil,
                                                outputCallback: videoEncoderOutputCallback,
                                                refcon: refcon,
                                                compressionSessionOut: &created)
        }
        guard status == noErr, let session = created else { return (nil, status) }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: NSNumber(value: true),
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Main_AutoLevel,
            kVTCompressionPropertyKey_AllowFrameReordering: NSNumber(value: false),
            kVTCompressionPropertyKey_AverageBitRate: NSNumber(value: configuration.bitrate),
            kVTCompressionPropertyKey_ExpectedFrameRate: NSNumber(value: configuration.frameRate),
            kVTCompressionPropertyKey_MaxKeyFrameInterval: NSNumber(value: configuration.keyframeInterval),
        ]
        let applied = VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary)
        guard applied == noErr else {
            VTCompressionSessionInvalidate(session)
            return (nil, applied)
        }
        return (session, noErr)
    }
}
