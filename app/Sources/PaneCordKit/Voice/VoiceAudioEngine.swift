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
    private let engine = AVAudioEngine()
    private let playback = VoicePlayback()
    private let captureQueue = DispatchQueue(label: "PaneCord.voice.capture")
    private let stateLock = NSLock()
    private let captureGate = VoiceCaptureGate()
    private var generation = 0
    private var pendingBuffers = 0
    private var source: AVAudioSourceNode?
    private var devices = VoiceDeviceApplier()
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
        let message = devices.apply(settings,
            setInput: { uid in
                try self.setDevice(uid, on: self.engine.inputNode.audioUnit,
                                   defaultSelector: kAudioHardwarePropertyDefaultInputDevice)
            },
            setOutput: { uid in
                try self.setDevice(uid, on: self.engine.outputNode.audioUnit,
                                   defaultSelector: kAudioHardwarePropertyDefaultOutputDevice)
            })
        // Levels are applied in software so 100...200 % can pass the limiter; the tap would not
        // see the input node's mixing volume anyway.
        playback.gain.value.store(Float(devices.applied.outputVolume), ordering: .relaxed)
        conditioner.configure(gain: devices.applied.inputVolume,
                              activity: source == nil ? .passThrough : settings.voiceActivity)
        deviceError = message
        let processing = settings.processing
        if engine.isRunning, source != nil, processing != activeProcessing {
            if processing.enabled == activeProcessing.enabled {
                // Gain control can change while the unit runs.
                engine.inputNode.isVoiceProcessingAGCEnabled = processing.automaticGainControl
                activeProcessing = processing
            } else {
                // Turning the unit on or off needs a stopped engine and a new tap format.
                stop()
                do { try start() } catch { deviceError = Self.processingFailure }
                return deviceError
            }
        }
        return message
    }

    static let processingFailure = "Voice processing could not start on this device. Using the microphone without it."

    /// Enables or bypasses Apple voice processing. Requires a stopped engine. Ducking of other
    /// audio is kept at its minimum, so a call does not quieten music or a shared screen.
    private func configureProcessing(_ options: VoiceProcessingOptions) throws {
        let input = engine.inputNode
        if input.isVoiceProcessingEnabled != options.enabled {
            try input.setVoiceProcessingEnabled(options.enabled)
            // The I/O units are rebuilt, so the selected devices must be applied again.
            devices = VoiceDeviceApplier()
        }
        if options.enabled {
            input.isVoiceProcessingAGCEnabled = options.automaticGainControl
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        activeProcessing = options
    }

    private func setDevice(_ uid: String?,
                           on unit: AudioUnit?,
                           defaultSelector: AudioObjectPropertySelector) throws {
        guard let device = Self.deviceID(for: uid, defaultSelector: defaultSelector) else {
            throw VoiceAudioError.deviceUnavailable
        }
        try setDevice(device, on: unit)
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
        try start(captureDevice: nil)
    }

    /// Routes a local test before building its input tap, so its format matches the chosen device.
    func startCapture(inputUID: String?) throws -> AudioDeviceID {
        guard !engine.isRunning,
              let device = Self.deviceID(for: inputUID, defaultSelector: kAudioHardwarePropertyDefaultInputDevice),
              !CoreAudioDevices.streams(device, kAudioObjectPropertyScopeInput).isEmpty else {
            throw VoiceAudioError.deviceUnavailable
        }
        try start(captureDevice: device)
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

    private func start(captureDevice: AudioDeviceID?) throws {
        guard !engine.isRunning else { return }
        let processing = VoiceDeviceSettings.load().processing
        do {
            try configureProcessing(processing)
            try start(captureDevice: captureDevice, processing: processing)
        } catch where processing.enabled {
            // Some devices refuse the processing unit; capture without it rather than not at all.
            stop()
            try configureProcessing(.off)
            try start(captureDevice: captureDevice, processing: .off)
            deviceError = Self.processingFailure
        }
    }

    private func start(captureDevice: AudioDeviceID?, processing: VoiceProcessingOptions) throws {
        if let captureDevice {
            try setDevice(captureDevice, on: engine.inputNode.audioUnit)
        } else {
            // Attach playback and route the chosen devices before reading the input format,
            // so the tap matches the selected microphone rather than the previous/default one.
            try attachPlayback()
            apply(VoiceDeviceSettings.load())
        }
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw VoiceAudioError.unsupportedFormat
        }
        stateLock.lock()
        generation += 1
        let currentGeneration = generation
        stateLock.unlock()
        let conditioner = self.conditioner
        let onCapture = self.onCapture
        let processor = CaptureProcessor(converter: converter, outputFormat: outputFormat) { frame in
            if let admitted = conditioner.process(frame) { onCapture(admitted) }
        }
        let gate = captureGate
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard gate.isOpen else { return }
            self?.accept(buffer, generation: currentGeneration, processor: processor)
        }
        do {
            engine.prepare()
            if let captureDevice {
                guard currentInputDevice == captureDevice else { throw VoiceAudioError.deviceUnavailable }
            }
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    private func attachPlayback() throws {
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
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    public func stop() {
        stateLock.lock()
        generation += 1
        stateLock.unlock()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let source { engine.detach(source); self.source = nil }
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
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private let callback: @Sendable ([Int16]) -> Void
    private var assembler = VoiceFrameAssembler()

    init(converter: AVAudioConverter, outputFormat: AVAudioFormat, callback: @escaping @Sendable ([Int16]) -> Void) {
        self.converter = converter
        self.outputFormat = outputFormat
        self.callback = callback
    }

    func process(_ input: AVAudioPCMBuffer) {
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
