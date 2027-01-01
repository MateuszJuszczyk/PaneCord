@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Bounded interleaved stereo sample queue. Overflow discards the oldest complete frames.
///
/// With `prebufferFrames` the queue holds the start of each phrase until that much audio is
/// waiting, or that much time has passed for a phrase shorter than it. Ticks that arrive a little
/// late then find audio still queued. A phrase that does run dry fades out instead of clicking.
/// Audio that piles up, after a device change or behind a slow output clock, would delay the rest
/// of the call, so beyond `maximumFrames` the queue drops back to its normal depth.
final class VoiceSampleQueue: @unchecked Sendable {
    /// 5 ms, long enough to hide the step to and from silence.
    static let fadeFrames = 240

    private let lock = NSLock()
    private var storage: [Int16]
    private var head = 0
    private var count = 0
    private let prebufferFrames: Int
    private let maximumFrames: Int?
    private var waited = 0
    private var playing = false
    private var fadeIn = 0
    private var fadeOut = 0
    private var last: (left: Float, right: Float) = (0, 0)

    init(capacity: Int, prebufferFrames: Int = 0, maximumFrames: Int? = nil) {
        precondition(capacity >= 2 && capacity.isMultiple(of: 2))
        precondition(prebufferFrames * 2 <= capacity)
        storage = Array(repeating: 0, count: capacity)
        self.prebufferFrames = prebufferFrames
        self.maximumFrames = maximumFrames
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
        if let maximumFrames, count / 2 > maximumFrames {
            let late = count - prebufferFrames * 2
            head = (head + late) % storage.count
            count -= late
            fadeIn = Self.fadeFrames
        }
    }

    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
              frames: Int, addingToOutput: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        let availableFrames = startPhrase(frames: frames) ? min(frames, count / 2) : 0
        for frame in 0..<availableFrames {
            var leftSample = Float(storage[head]) / 32768
            var rightSample = Float(storage[(head + 1) % storage.count]) / 32768
            if fadeIn > 0 {
                let level = 1 - Float(fadeIn) / Float(Self.fadeFrames)
                leftSample *= level
                rightSample *= level
                fadeIn -= 1
            }
            last = (leftSample, rightSample)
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
        if prebufferFrames > 0, playing, availableFrames < frames {
            playing = false
            waited = 0
            fadeOut = Self.fadeFrames
        }
        if !addingToOutput {
            for frame in availableFrames..<frames {
                let level = Float(fadeOut) / Float(Self.fadeFrames)
                left[frame] = last.left * level
                right[frame] = last.right * level
                fadeOut = max(0, fadeOut - 1)
            }
        }
    }

    /// Whether queued audio may play in this read. Called with the lock held.
    private func startPhrase(frames: Int) -> Bool {
        guard prebufferFrames > 0, !playing else { return true }
        guard count > 0 else { return false }
        guard count / 2 >= prebufferFrames || waited >= prebufferFrames else {
            waited += frames
            return false
        }
        playing = true
        fadeIn = Self.fadeFrames
        fadeOut = 0
        return true
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        head = 0
        count = 0
        waited = 0
        playing = false
        fadeIn = 0
        fadeOut = 0
        last = (0, 0)
    }
}

struct VoicePlayback: Sendable {
    /// 40 ms: two playout ticks, enough for scheduling jitter plus one device buffer.
    static let callPrebufferFrames = 1_920
    /// The core holds at most 240 ms and may hand all of it over at once, on top of the prebuffer.
    static let callMaximumFrames = callPrebufferFrames + 11_520
    let call: VoiceSampleQueue
    let screen = VoiceSampleQueue(capacity: 9_600 * 2) // 200 ms
    /// Output level, 0...200 %. Read on the render thread without locking.
    let gain = VoiceOutputGain()

    init(callPrebufferFrames: Int = Self.callPrebufferFrames) {
        call = VoiceSampleQueue(capacity: 48_000 * 2, prebufferFrames: callPrebufferFrames, // one second
                                maximumFrames: Self.callMaximumFrames)
    }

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

    /// Drops a partial frame, so samples captured before the gate closed
    /// cannot complete (and prepend) a frame after it reopens.
    mutating func reset() {
        pending.removeAll(keepingCapacity: true)
    }
}

/// Lock-free capture gate shared between the main actor and the input tap.
final class VoiceCaptureGate: @unchecked Sendable {
    // Odd values identify distinct open intervals, even values mean closed.
    // Reapplying the same controls must not discard partial frames.
    private let state = Atomic<UInt64>(1)
    /// Host time at which the current interval opened. Published before `state`.
    private let openedAt = Atomic<UInt64>(0)

    func set(_ gate: PushToTalkGate, now: UInt64 = mach_absolute_time()) {
        var current = state.load(ordering: .relaxed)
        while (current & 1 == 1) != gate.forwards {
            if gate.forwards { openedAt.store(now, ordering: .relaxed) }
            let result = state.compareExchange(expected: current, desired: current &+ 1, ordering: .acquiringAndReleasing)
            if result.exchanged { return }
            current = result.original
        }
    }

    var openInterval: UInt64? {
        let value = state.load(ordering: .acquiring)
        return value & 1 == 1 ? value : nil
    }

    /// How many frames at the start of a buffer were recorded before the gate opened. A tap hands
    /// over up to 100 ms at once, so the first buffer after unmuting starts while still muted.
    func framesBeforeOpening(start: UInt64, frames: Int, sampleRate: Double) -> Int {
        let opened = openedAt.load(ordering: .relaxed)
        guard opened > start, frames > 0, sampleRate > 0 else { return 0 }
        let seconds = AVAudioTime.seconds(forHostTime: opened - start)
        return min(frames, Int((seconds * sampleRate).rounded(.up)))
    }

    var isOpen: Bool { openInterval != nil }
}

/// What a call was asked to run on: the devices the saved selection resolves to right now and
/// whether Voice Processing is wanted. A restart is needed only when this changes, whatever
/// the engine had to fall back to.
struct VoiceEngineConfig: Equatable {
    var input: AudioDeviceID?
    var output: AudioDeviceID?
    /// Only an unpinned microphone may use the system-managed duplex route.
    var followsSystem: Bool
    var voiceProcessing: Bool

    /// Only an explicit System Default selection may follow a different microphone.
    /// A missing input leaves the call in playback-only mode until it returns.
    static func resolve(_ settings: VoiceDeviceSettings,
                        deviceID: (String) -> AudioDeviceID?,
                        defaultInput: AudioDeviceID?,
                        defaultOutput: AudioDeviceID?,
                        captureAllowed: Bool = true,
                        hasInput: (AudioDeviceID) -> Bool = { _ in true }) -> (config: VoiceEngineConfig, missing: String?) {
        let savedInput = settings.inputUID.flatMap(deviceID)
        let savedOutput = settings.outputUID.flatMap(deviceID)
        let selected = settings.inputUID == nil ? defaultInput : savedInput
        let input = captureAllowed ? selected.flatMap { hasInput($0) ? $0 : nil } : nil
        var missing: String?
        if captureAllowed && input == nil {
            missing = LocalizedString.string("settings.voice.micTest.unavailable")
        } else if settings.outputUID != nil, savedOutput == nil {
            missing = LocalizedString.string("settings.voice.missingDevice")
        }
        let output = savedOutput ?? defaultOutput
        let config = VoiceEngineConfig(input: input, output: output,
                                       followsSystem: settings.inputUID == nil && output == defaultOutput,
                                       voiceProcessing: input != nil && settings.processing.enabled)
        return (config, missing)
    }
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
    private let captureQueue: DispatchQueue
    private let stateLock = NSLock()
    private let captureGate = VoiceCaptureGate()
    private var generation = 0
    private var pendingBuffers = 0
    private var source: AVAudioSourceNode?
    private var runningCall = false
    private var activeConfig: VoiceEngineConfig?
    private var hasInputTap = false
    private var captureAllowed = true
    /// Set before start or reconfiguration. Playback-only routes have neither
    /// an input tap nor a duplex voice processing unit, even after hot-plug.
    func setCaptureAllowed(_ allowed: Bool) {
        captureAllowed = allowed
        if !allowed { captureGate.set(.closed) }
    }
    var captureReady: Bool { hasInputTap && engine.isRunning }
    /// Gain and the voice-activity gate, applied on the capture worker.
    let conditioner = VoiceInputConditioner()
    /// The last device or voice processing failure.
    public private(set) var deviceError: String?
    /// Invoked when macOS notifies that an underlying AVAudioEngine's hardware
    /// configuration changed (Bluetooth profile switch, sample-rate change, HAL reset).
    private var _onConfigurationChange: (@Sendable () -> Void)?
    public var onConfigurationChange: (@Sendable () -> Void)? {
        get { stateLock.withLock { _onConfigurationChange } }
        set { stateLock.withLock { _onConfigurationChange = newValue } }
    }
    private var configObservers: [NSObjectProtocol] = []
    private let onCapture: @Sendable ([Int16]) -> Void

    deinit {
        removeConfigurationObservers()
    }

    public convenience init(onCapture: @escaping @Sendable ([Int16]) -> Void) {
        self.init(captureQueue: DispatchQueue(label: "PaneCord.voice.capture"), onCapture: onCapture)
    }

    init(captureQueue: DispatchQueue, onCapture: @escaping @Sendable ([Int16]) -> Void) {
        self.captureQueue = captureQueue
        self.onCapture = onCapture
    }

    /// Applies device and volume settings to the audio units, restarting them only when the
    /// devices or the Voice Processing request changed. Failures are reported through `deviceError`.
    /// Call from the same control context as start and stop.
    @discardableResult
    public func apply(_ settings: VoiceDeviceSettings) -> String? {
        // Levels are applied in software so 100...200 % can pass the limiter; the tap would not
        // see the input node's mixing volume anyway.
        playback.gain.value.store(Float(settings.outputVolume), ordering: .relaxed)
        conditioner.configure(gain: settings.inputVolume,
                              activity: runningCall ? settings.voiceActivity : .passThrough)
        guard runningCall else { return deviceError }

        let (config, missing) = resolve(settings)
        let playbackRunning = playbackEngine?.isRunning ?? engine.isRunning
        if config == activeConfig, (config.input == nil || captureReady), playbackRunning {
            // Gain control can change while the Voice Processing unit runs.
            if hasInputTap, engine.inputNode.isVoiceProcessingEnabled {
                engine.inputNode.isVoiceProcessingAGCEnabled = settings.processing.automaticGainControl
            }
            if deviceError != Self.processingFailure { deviceError = missing }
            return deviceError
        }
        // Changing devices or toggling Voice Processing needs fresh audio units and tap format.
        stop()
        do {
            try start(with: settings)
            // The call went on while the new device started; what piled up is late by now.
            playback.call.clear()
        } catch {
            // A later hot-plug/settings event can repair a failed restart.
            runningCall = true
            deviceError = LocalizedString.string("voice.error.deviceRestart")
        }
        return deviceError
    }

    static let processingFailure = "Voice processing could not start on this device. Using the microphone without it."

    private func resolve(_ settings: VoiceDeviceSettings) -> (config: VoiceEngineConfig, missing: String?) {
        VoiceEngineConfig.resolve(
            settings,
            deviceID: CoreAudioDevices.deviceID(forUID:),
            defaultInput: CoreAudioDevices.defaultDeviceID(kAudioHardwarePropertyDefaultInputDevice),
            defaultOutput: CoreAudioDevices.defaultDeviceID(kAudioHardwarePropertyDefaultOutputDevice),
            captureAllowed: captureAllowed,
            hasInput: { !CoreAudioDevices.streams($0, kAudioObjectPropertyScopeInput).isEmpty })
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
        guard !engine.isRunning, playbackEngine?.isRunning != true else { return }
        playback.gain.value.store(Float(settings.outputVolume), ordering: .relaxed)
        conditioner.configure(gain: settings.inputVolume, activity: settings.voiceActivity)

        let (config, missing) = resolve(settings)
        let singleDuplexDevice = config.input != nil && config.input == config.output
        deviceError = missing

        if config.voiceProcessing, config.followsSystem || singleDuplexDevice {
            do {
                try startVoiceProcessingEngine(
                    options: settings.processing,
                    duplexDevice: config.followsSystem ? nil : config.input
                )
                runningCall = true
                activeConfig = config
                return
            } catch {
                // Some devices refuse the Voice Processing unit; fall back to separate
                // capture and playback engines on fresh AVAudioEngine instances.
                stop()
                try startSplitEngines(inputID: config.input, outputID: config.output)
                runningCall = true
                activeConfig = config
                deviceError = Self.processingFailure
                return
            }
        }

        try startSplitEngines(inputID: config.input, outputID: config.output)
        runningCall = true
        activeConfig = config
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
            observeConfigurationChange(on: engine)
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
            if let inputID {
                try startInputOnlyEngine(capture, device: inputID, tapFormat: .explicit)
                observeConfigurationChange(on: capture)
            }
            if let outputID {
                try setDevice(outputID, on: play.outputNode.audioUnit)
            }
            try attachPlayback(to: play)
            play.prepare()
            try play.start()
            observeConfigurationChange(on: play)
        } catch {
            stop()
            throw error
        }
    }

    func observeConfigurationChange(on target: AVAudioEngine) {
        let token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: target,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let handler = self.stateLock.withLock { self._onConfigurationChange }
            handler?()
        }
        stateLock.withLock { configObservers.append(token) }
    }

    private func removeConfigurationObservers() {
        let tokens = stateLock.withLock { () -> [NSObjectProtocol] in
            let current = configObservers
            configObservers.removeAll()
            return current
        }
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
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
              let processor = CaptureProcessor(inputFormat: inputFormat, outputFormat: outputFormat, gate: captureGate, callback: { [conditioner, onCapture] frame in
                  for admitted in conditioner.admit(frame) { onCapture(admitted) }
              }, onInterval: { [conditioner] in conditioner.forgetHeldFrames() }) else {
            throw VoiceAudioError.unsupportedFormat
        }
        stateLock.lock()
        generation += 1
        let currentGeneration = generation
        stateLock.unlock()
        let gate = captureGate
        input.installTap(onBus: 0, bufferSize: 1024, format: tapFormat == .explicit ? inputFormat : nil) { [weak self] buffer, time in
            guard let interval = gate.openInterval else { return }
            let frames = Int(buffer.frameLength), rate = buffer.format.sampleRate
            // Without a time of its own, the buffer is taken to end now.
            let start = time.isHostTimeValid ? time.hostTime
                : mach_absolute_time() &- AVAudioTime.hostTime(forSeconds: rate > 0 ? Double(frames) / rate : 0)
            self?.accept(buffer, skipping: gate.framesBeforeOpening(start: start, frames: frames, sampleRate: rate),
                         interval: interval, generation: currentGeneration, processor: processor)
        }
        hasInputTap = true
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
        removeConfigurationObservers()
        stateLock.lock()
        generation += 1
        stateLock.unlock()
        runningCall = false
        activeConfig = nil
        if hasInputTap {
            engine.inputNode.removeTap(onBus: 0)
            hasInputTap = false
        }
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

    /// Queues call audio from any thread; the queue locks itself.
    var playbackSink: (@Sendable ([Int16]) -> Void)? {
        let playback = self.playback
        return { playback.call.append($0) }
    }

    public func clearScreenPlayback() { playback.screen.clear() }

    public func enqueueScreenPlayback(_ samples: [Int16]) {
        playback.screen.append(samples)
    }

    func accept(_ buffer: AVAudioPCMBuffer, skipping skipped: Int = 0, interval: UInt64, generation: Int, processor: CaptureProcessor) {
        guard buffer.frameLength > 0, skipped < Int(buffer.frameLength) else { return }
        stateLock.lock()
        guard self.generation == generation, pendingBuffers < 8 else { stateLock.unlock(); return }
        pendingBuffers += 1
        stateLock.unlock()
        guard let copy = Self.copyFrames(buffer, skipping: skipped) else {
            stateLock.lock(); pendingBuffers -= 1; stateLock.unlock(); return
        }
        captureQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let active = self.generation == generation
            self.stateLock.unlock()
            if active { processor.process(copy, acceptedDuring: interval) }
            self.stateLock.lock(); self.pendingBuffers -= 1; self.stateLock.unlock()
        }
    }

    /// Copy only the live frames, even if a driver reports spare capacity.
    /// Never queue partially populated channel planes during route changes.
    private static func copyFrames(_ buffer: AVAudioPCMBuffer, skipping skipped: Int) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0, buffer.frameLength <= buffer.frameCapacity,
              skipped >= 0, skipped < Int(buffer.frameLength),
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength - AVAudioFrameCount(skipped)
        let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        let offset = skipped * Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        return copyPlanes(from, into: to, skippingBytes: offset) ? copy : nil
    }

    static func copyPlanes(_ from: UnsafeMutableAudioBufferListPointer,
                           into to: UnsafeMutableAudioBufferListPointer, skippingBytes offset: Int = 0) -> Bool {
        guard from.count == to.count, from.count > 0, offset >= 0 else { return false }
        for index in 0..<to.count {
            let bytes = Int(to[index].mDataByteSize)
            guard bytes > 0, Int(from[index].mDataByteSize) >= bytes + offset,
                  let src = from[index].mData, let dst = to[index].mData else { return false }
            memcpy(dst, src + offset, bytes)
        }
        return true
    }
}

public enum VoiceAudioError: Error { case unsupportedFormat, deviceUnavailable }

final class CaptureProcessor: @unchecked Sendable {
    private var converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private let callback: @Sendable ([Int16]) -> Void
    /// The capture gate, rechecked on the worker: a buffer the tap accepted
    /// while the gate was open must not be emitted after it closed.
    private let gate: VoiceCaptureGate?
    /// Runs when the gate reopened, before the first frame of the new interval.
    private let onInterval: @Sendable () -> Void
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

    init?(inputFormat: AVAudioFormat, outputFormat: AVAudioFormat, gate: VoiceCaptureGate? = nil,
          callback: @escaping @Sendable ([Int16]) -> Void, onInterval: @escaping @Sendable () -> Void = {}) {
        guard let converter = Self.makeConverter(from: inputFormat, to: outputFormat) else { return nil }
        self.converter = converter
        self.outputFormat = outputFormat
        self.gate = gate
        self.callback = callback
        self.onInterval = onInterval
    }

    init(converter: AVAudioConverter, outputFormat: AVAudioFormat, gate: VoiceCaptureGate? = nil,
         callback: @escaping @Sendable ([Int16]) -> Void) {
        converter.channelMap = Self.stereoChannelMap(forInputChannels: converter.inputFormat.channelCount)
        self.converter = converter
        self.outputFormat = outputFormat
        self.gate = gate
        self.callback = callback
        onInterval = {}
    }

    private var lastInterval: UInt64?

    func process(_ input: AVAudioPCMBuffer, acceptedDuring interval: UInt64? = nil) {
        let current = gate?.openInterval
        if gate != nil {
            guard let current, interval == nil || interval == current else { return }
            if current != lastInterval {
                if lastInterval != nil { converter.reset() }
                assembler.reset()
                onInterval()
                lastInterval = current
            }
        }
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
        for frame in assembler.append(samples) {
            guard gate?.openInterval == current else { return }
            callback(frame)
        }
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
