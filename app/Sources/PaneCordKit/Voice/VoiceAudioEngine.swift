@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Bounded interleaved stereo sample queue. Overflow discards the oldest complete frames.
final class VoiceSampleQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int16]
    private var head = 0
    private var count = 0

    init(capacity: Int) {
        precondition(capacity >= 2 && capacity.isMultiple(of: 2))
        storage = Array(repeating: 0, count: capacity)
    }

    func append(_ samples: [Int16]) {
        lock.lock(); defer { lock.unlock() }
        // Ignore a partial stereo frame, and retain the newest audio on overflow.
        let valid = samples.count - samples.count % 2
        let start = max(0, valid - storage.count)
        let incoming = valid - start
        let discard = max(0, count + incoming - storage.count)
        head = (head + discard) % storage.count
        count -= discard
        for index in start..<valid {
            storage[(head + count) % storage.count] = samples[index]
            count += 1
        }
    }

    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
              frames: Int, addingToOutput: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        let availableFrames = min(frames, count / 2)
        for frame in 0..<availableFrames {
            let leftSample = Float(storage[head]) / 32768
            let rightSample = Float(storage[(head + 1) % storage.count]) / 32768
            if addingToOutput {
                left[frame] = min(1, max(-1, left[frame] + leftSample))
                right[frame] = min(1, max(-1, right[frame] + rightSample))
            } else {
                left[frame] = leftSample
                right[frame] = rightSample
            }
            head = (head + 2) % storage.count
            count -= 2
        }
        if !addingToOutput {
            for frame in availableFrames..<frames {
                left[frame] = 0
                right[frame] = 0
            }
        }
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        head = 0
        count = 0
    }
}

struct VoicePlayback: Sendable {
    let call = VoiceSampleQueue(capacity: 48_000 * 2) // one second
    let screen = VoiceSampleQueue(capacity: 9_600 * 2) // 200 ms
    /// Output level, 0...200 %. Read on the render thread without locking.
    let gain = VoiceOutputGain()

    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        call.read(left: left, right: right, frames: frames)
        screen.read(left: left, right: right, frames: frames, addingToOutput: true)
        let gain = gain.value.load(ordering: .relaxed)
        guard gain != 1 else { return }
        for frame in 0..<frames {
            left[frame] = VoiceLimiter.limit(left[frame] * gain)
            right[frame] = VoiceLimiter.limit(right[frame] * gain)
        }
    }

    func clear() {
        call.clear()
        screen.clear()
    }
}

final class VoiceOutputGain: Sendable {
    let value = Atomic<Float>(1)
}

/// Groups converted samples into 20 ms frames, preserving a partial frame across buffers.
struct VoiceFrameAssembler {
    static let samplesPerFrame = 960 * 2
    private var pending: [Int16] = []

    mutating func append(_ samples: [Int16]) -> [[Int16]] {
        pending.append(contentsOf: samples)
        let complete = pending.count / Self.samplesPerFrame
        guard complete > 0 else { return [] }
        var frames: [[Int16]] = []
        frames.reserveCapacity(complete)
        for index in 0..<complete {
            let start = index * Self.samplesPerFrame
            frames.append(Array(pending[start..<(start + Self.samplesPerFrame)]))
        }
        pending.removeFirst(complete * Self.samplesPerFrame)
        return frames
    }
}

/// Lock-free capture gate shared between the main actor and the input tap.
final class VoiceCaptureGate: @unchecked Sendable {
    private let open = Atomic<Bool>(true)

    func set(_ gate: PushToTalkGate) { open.store(gate.forwards, ordering: .relaxed) }

    var isOpen: Bool { open.load(ordering: .relaxed) }
}

/// Bridges native devices to 48 kHz, interleaved stereo signed 16-bit PCM.
/// The caller is responsible for microphone permission before starting the engine.
public final class VoiceAudioEngine: @unchecked Sendable {
    private var engine = AVAudioEngine()
    /// Separate output engine used when Voice Processing is off (or when input and output
    /// are distinct non-default devices), so half-duplex input/output devices never fight
    /// over a shared AUHAL unit.
    private var playbackEngine: AVAudioEngine?
    private let playback = VoicePlayback()
    private let captureQueue = DispatchQueue(label: "PaneCord.voice.capture")
    private let stateLock = NSLock()
    private let captureGate = VoiceCaptureGate()
    private var generation = 0
    private var pendingBuffers = 0
    private var source: AVAudioSourceNode?
    private var runningCall = false
    private var activeInputUID: String?
    private var activeOutputUID: String?
    /// Voice processing the running engine was started with.
    private var activeProcessing = VoiceProcessingOptions.off
    /// Gain and the voice-activity gate, applied on the capture worker.
    let conditioner = VoiceInputConditioner()
    /// The last device switch failure. A failed switch keeps the previous device.
    public private(set) var deviceError: String?
    private let onCapture: @Sendable ([Int16]) -> Void

    public init(onCapture: @escaping @Sendable ([Int16]) -> Void) {
        self.onCapture = onCapture
    }

    /// Applies device and volume settings to the audio units. A device that cannot be switched
    /// keeps the previous one and the failure is reported through `deviceError`.
    /// Call from the same control context as start and stop.
    @discardableResult
    public func apply(_ settings: VoiceDeviceSettings) -> String? {
        // Levels are applied in software so 100...200 % can pass the limiter; the tap would not
        // see the input node's mixing volume anyway.
        playback.gain.value.store(Float(settings.outputVolume), ordering: .relaxed)
        conditioner.configure(gain: settings.inputVolume,
                              activity: runningCall ? settings.voiceActivity : .passThrough)
        guard runningCall, engine.isRunning else { return deviceError }

        let devicesChanged = settings.inputUID != activeInputUID || settings.outputUID != activeOutputUID
        let processing = settings.processing
        if !devicesChanged, processing == activeProcessing {
            return deviceError
        }
        if !devicesChanged, processing.enabled == activeProcessing.enabled {
            // Gain control can change while the Voice Processing unit runs.
            if activeProcessing.enabled {
                engine.inputNode.isVoiceProcessingAGCEnabled = processing.automaticGainControl
            }
            activeProcessing = processing
            return deviceError
        }
        // Changing devices or toggling Voice Processing needs fresh audio units and tap format.
        stop()
        do {
            try start(with: settings)
        } catch {
            deviceError = Self.processingFailure
        }
        return deviceError
    }

    static let processingFailure = "Voice processing could not start on this device. Using the microphone without it."

    /// Resolves a saved UID to a CoreAudio device ID, falling back to the system default if
    /// the saved device was unplugged.
    private static func resolveDevice(uid: String?,
                                      defaultSelector: AudioObjectPropertySelector,
                                      missingMessage: String) -> (id: AudioDeviceID?, fallbackError: String?) {
        if let uid {
            if let explicit = CoreAudioDevices.deviceID(forUID: uid) {
                return (explicit, nil)
            }
            return (CoreAudioDevices.defaultDeviceID(defaultSelector), missingMessage)
        }
        return (CoreAudioDevices.defaultDeviceID(defaultSelector), nil)
    }

    private static func deviceID(for uid: String?, defaultSelector: AudioObjectPropertySelector) -> AudioDeviceID? {
        if let uid { return CoreAudioDevices.deviceID(forUID: uid) }
        return CoreAudioDevices.defaultDeviceID(defaultSelector)
    }

    private func setDevice(_ id: AudioDeviceID, on unit: AudioUnit?) throws {
        guard let unit else { throw VoiceAudioError.deviceUnavailable }
        var device = id
        let status = AudioUnitSetProperty(unit,
                                          kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global,
                                          0,
                                          &device,
                                          UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { throw VoiceAudioError.deviceUnavailable }
    }

    /// Opens or closes capture. The tap reads the flag without locking or allocating.
    public func setCaptureGate(_ gate: PushToTalkGate) { captureGate.set(gate) }

    /// Call start and stop from the same control context.
    public func start() throws {
        try start(with: VoiceDeviceSettings.load())
    }

    /// Routes a local test before building its input tap, so its format matches the chosen device.
    func startCapture(inputUID: String?) throws -> AudioDeviceID {
        guard !engine.isRunning,
              let device = Self.deviceID(for: inputUID, defaultSelector: kAudioHardwarePropertyDefaultInputDevice),
              !CoreAudioDevices.streams(device, kAudioObjectPropertyScopeInput).isEmpty else {
            throw VoiceAudioError.deviceUnavailable
        }
        let settings = VoiceDeviceSettings.load()
        playback.gain.value.store(Float(settings.outputVolume), ordering: .relaxed)
        conditioner.configure(gain: settings.inputVolume, activity: .passThrough)
        deviceError = nil
        runningCall = false
        activeProcessing = .off
        engine = AVAudioEngine()
        try startInputOnlyEngine(engine, device: device, tapFormat: .explicit)
        return device
    }

    func isCapturing(on device: AudioDeviceID) -> Bool {
        engine.isRunning && currentInputDevice == device
    }

    private var currentInputDevice: AudioDeviceID? {
        guard let unit = engine.inputNode.audioUnit else { return nil }
        var current = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &current, &size)
        return status == noErr ? current : nil
    }

    private func start(with settings: VoiceDeviceSettings) throws {
        guard !engine.isRunning else { return }
        playback.gain.value.store(Float(settings.outputVolume), ordering: .relaxed)
        conditioner.configure(gain: settings.inputVolume, activity: settings.voiceActivity)

        let defaultInput = CoreAudioDevices.defaultDeviceID(kAudioHardwarePropertyDefaultInputDevice)
        let defaultOutput = CoreAudioDevices.defaultDeviceID(kAudioHardwarePropertyDefaultOutputDevice)
        let resolvedInput = Self.resolveDevice(
            uid: settings.inputUID,
            defaultSelector: kAudioHardwarePropertyDefaultInputDevice,
            missingMessage: "The selected input device is unavailable. Using the system default."
        )
        let resolvedOutput = Self.resolveDevice(
            uid: settings.outputUID,
            defaultSelector: kAudioHardwarePropertyDefaultOutputDevice,
            missingMessage: "The selected output device is unavailable. Using the system default."
        )
        let missingError = resolvedInput.fallbackError ?? resolvedOutput.fallbackError
        let inputID = resolvedInput.id
        let outputID = resolvedOutput.id
        let usingSystemDefaults = inputID == defaultInput && outputID == defaultOutput
        let singleDuplexDevice = inputID != nil && inputID == outputID

        activeInputUID = settings.inputUID
        activeOutputUID = settings.outputUID
        deviceError = missingError

        if settings.processing.enabled, usingSystemDefaults || singleDuplexDevice {
            do {
                try startVoiceProcessingEngine(
                    options: settings.processing,
                    duplexDevice: usingSystemDefaults ? nil : inputID
                )
                runningCall = true
                activeProcessing = settings.processing
                return
            } catch {
                // Some devices refuse the Voice Processing unit; fall back to separate
                // capture and playback engines on fresh AVAudioEngine instances.
                stop()
                activeInputUID = settings.inputUID
                activeOutputUID = settings.outputUID
                try startSplitEngines(inputID: inputID, outputID: outputID)
                runningCall = true
                activeProcessing = .off
                deviceError = Self.processingFailure
                return
            }
        }

        try startSplitEngines(inputID: inputID, outputID: outputID)
        runningCall = true
        activeProcessing = .off
    }

    /// Starts a single duplex engine with Apple Voice Processing (AEC / noise suppression / AGC).
    /// Playback is attached to `mainMixerNode` *before* enabling Voice Processing so macOS
    /// builds the duplex VPIO graph cleanly instead of failing `outputNode` init with -10875.
    /// For system default devices, `CurrentDevice` is left untouched so AVAudioEngine keeps
    /// its own `CADefaultDeviceAggregate`.
    private func startVoiceProcessingEngine(options: VoiceProcessingOptions,
                                            duplexDevice: AudioDeviceID?) throws {
        let engine = AVAudioEngine()
        self.engine = engine
        do {
            if let duplexDevice {
                try setDevice(duplexDevice, on: engine.inputNode.audioUnit)
            }
            try attachPlayback(to: engine)
            let input = engine.inputNode
            try input.setVoiceProcessingEnabled(true)
            input.isVoiceProcessingAGCEnabled = options.automaticGainControl
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            try installCaptureTap(on: engine, tapFormat: .busNative)
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    /// Runs capture and playback on two separate AVAudioEngines so selecting an input-only
    /// microphone and an output-only speaker can never invalidate the opposite stream.
    private func startSplitEngines(inputID: AudioDeviceID?, outputID: AudioDeviceID?) throws {
        let capture = AVAudioEngine()
        let play = AVAudioEngine()
        engine = capture
        playbackEngine = play
        do {
            try startInputOnlyEngine(capture, device: inputID, tapFormat: .explicit)
            if let outputID {
                try setDevice(outputID, on: play.outputNode.audioUnit)
            }
            try attachPlayback(to: play)
            play.prepare()
            try play.start()
        } catch {
            stop()
            throw error
        }
    }

    private enum TapFormatMode { case explicit, busNative }

    private func startInputOnlyEngine(_ engine: AVAudioEngine,
                                      device: AudioDeviceID?,
                                      tapFormat: TapFormatMode) throws {
        do {
            if let device {
                try setDevice(device, on: engine.inputNode.audioUnit)
            }
            try installCaptureTap(on: engine, tapFormat: tapFormat)
            engine.prepare()
            if let device {
                guard currentInputDevice == device else { throw VoiceAudioError.deviceUnavailable }
            }
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    private func installCaptureTap(on engine: AVAudioEngine, tapFormat: TapFormatMode) throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true),
              let processor = CaptureProcessor(inputFormat: inputFormat, outputFormat: outputFormat, callback: { [conditioner, onCapture] frame in
                  if let admitted = conditioner.process(frame) { onCapture(admitted) }
              }) else {
            throw VoiceAudioError.unsupportedFormat
        }
        stateLock.lock()
        generation += 1
        let currentGeneration = generation
        stateLock.unlock()
        let gate = captureGate
        input.installTap(onBus: 0, bufferSize: 1024, format: tapFormat == .explicit ? inputFormat : nil) { [weak self] buffer, _ in
            guard gate.isOpen else { return }
            self?.accept(buffer, generation: currentGeneration, processor: processor)
        }
    }

    private func attachPlayback(to targetEngine: AVAudioEngine) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw VoiceAudioError.unsupportedFormat
        }
        let playback = self.playback
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard buffers.count >= 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            playback.read(left: left, right: right, frames: Int(frameCount))
            return noErr
        }
        source = node
        targetEngine.attach(node)
        targetEngine.connect(node, to: targetEngine.mainMixerNode, format: format)
    }

    public func stop() {
        stateLock.lock()
        generation += 1
        stateLock.unlock()
        runningCall = false
        activeProcessing = .off
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let playbackEngine {
            playbackEngine.stop()
            if let source { playbackEngine.detach(source); self.source = nil }
            self.playbackEngine = nil
        } else if let source {
            engine.detach(source)
            self.source = nil
        }
        engine = AVAudioEngine()
        clearPlayback()
    }

    public func clearPlayback() { playback.clear() }

    public func enqueuePlayback(_ samples: [Int16]) {
        playback.call.append(samples)
    }

    public func clearScreenPlayback() { playback.screen.clear() }

    public func enqueueScreenPlayback(_ samples: [Int16]) {
        playback.screen.append(samples)
    }

    private func accept(_ buffer: AVAudioPCMBuffer, generation: Int, processor: CaptureProcessor) {
        stateLock.lock()
        guard self.generation == generation, pendingBuffers < 8 else { stateLock.unlock(); return }
        pendingBuffers += 1
        stateLock.unlock()
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            stateLock.lock(); pendingBuffers -= 1; stateLock.unlock(); return
        }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for index in 0..<min(from.count, to.count) {
            if let src = from[index].mData, let dst = to[index].mData {
                memcpy(dst, src, Int(from[index].mDataByteSize))
                to[index].mDataByteSize = from[index].mDataByteSize
            }
        }
        captureQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let active = self.generation == generation
            self.stateLock.unlock()
            if active { processor.process(copy) }
            self.stateLock.lock(); self.pendingBuffers -= 1; self.stateLock.unlock()
        }
    }
}

public enum VoiceAudioError: Error { case unsupportedFormat, deviceUnavailable }

final class CaptureProcessor: @unchecked Sendable {
    private var converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private let callback: @Sendable ([Int16]) -> Void
    private var assembler = VoiceFrameAssembler()

    /// Maps mono or multi-channel discrete hardware formats (such as Apple Silicon VPIO's
    /// 7-9 channel bus, whose default AVAudioConverter channelMap is [-1, -1] silence) onto
    /// stereo channel 0; true stereo inputs preserve [0, 1].
    static func stereoChannelMap(forInputChannels channels: AVAudioChannelCount) -> [NSNumber] {
        channels == 2 ? [0, 1] : [0, 0]
    }

    static func makeConverter(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) -> AVAudioConverter? {
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else { return nil }
        converter.channelMap = stereoChannelMap(forInputChannels: inputFormat.channelCount)
        return converter
    }

    init?(inputFormat: AVAudioFormat, outputFormat: AVAudioFormat, callback: @escaping @Sendable ([Int16]) -> Void) {
        guard let converter = Self.makeConverter(from: inputFormat, to: outputFormat) else { return nil }
        self.converter = converter
        self.outputFormat = outputFormat
        self.callback = callback
    }

    init(converter: AVAudioConverter, outputFormat: AVAudioFormat, callback: @escaping @Sendable ([Int16]) -> Void) {
        converter.channelMap = Self.stereoChannelMap(forInputChannels: converter.inputFormat.channelCount)
        self.converter = converter
        self.outputFormat = outputFormat
        self.callback = callback
    }

    func process(_ input: AVAudioPCMBuffer) {
        if input.format != converter.inputFormat,
           let rebuilt = Self.makeConverter(from: input.format, to: outputFormat) {
            converter = rebuilt
        }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * 48_000 / input.format.sampleRate)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
        let source = VoiceConversionInput(input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            source.next(inputStatus)
        }
        guard status != .error, error == nil, output.frameLength > 0,
              let data = output.int16ChannelData?[0] else { return }
        let samples = Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength) * 2))
        for frame in assembler.append(samples) { callback(frame) }
    }
}

/// AVAudioConverter marks its pull callback Sendable; synchronize one-shot input ownership.
private final class VoiceConversionInput: @unchecked Sendable {
    private let lock = NSLock()
    private var input: AVAudioPCMBuffer?
    init(_ input: AVAudioPCMBuffer) { self.input = input }
    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        lock.lock(); defer { lock.unlock() }
        guard let value = input else { status.pointee = .noDataNow; return nil }
        input = nil; status.pointee = .haveData
        return value
    }
}
