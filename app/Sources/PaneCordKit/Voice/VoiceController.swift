import AVFoundation
import Foundation
import Observation

@MainActor protocol VoiceAudioDevice: AnyObject {
    func start() throws
    func stop()
    func clearPlayback()
    func enqueuePlayback(_ samples: [Int16])
    /// Applies device and volume settings. Returns a message when a device could not be switched.
    func apply(_ settings: VoiceDeviceSettings) -> String?
    /// Opens or closes capture. A closed gate drops buffers before conversion.
    func setCaptureGate(_ gate: PushToTalkGate)
    /// The last device switch failure, cleared by a successful apply.
    var deviceError: String? { get }
}
extension VoiceAudioEngine: VoiceAudioDevice {}

/// Account-scoped call owner. Capture, playback and delayed results die with the call ticket.
@MainActor @Observable final class VoiceController {
    private(set) var channel: UInt64?
    private(set) var channelName = ""
    private(set) var phase = "idle"
    private(set) var error: String?
    private(set) var muted = false
    private(set) var deafened = false
    private(set) var participants: [VoiceParticipant] = []
    var isActive: Bool { channel != nil }
    var isAvailable: Bool { service != nil }
    /// Whether the roster timer is running. Exposed so a test can observe the timer lifecycle.
    var isPollingParticipants: Bool { participantsTimer != nil }

    @ObservationIgnored private let service: (any VoiceClientService)?
    @ObservationIgnored private let permission: @Sendable () async -> Bool
    @ObservationIgnored private let makeAudio: @MainActor (@escaping @Sendable ([Int16]) -> Void) -> any VoiceAudioDevice
    @ObservationIgnored private let makeDeviceObserver: @MainActor (@escaping @Sendable () -> Void) -> any VoiceDeviceObserving
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyMonitor = PushToTalkKeyMonitor()
    @ObservationIgnored private let mixer = VoiceMixer()
    @ObservationIgnored private var userAudio = VoiceUserAudioSettings()
    @ObservationIgnored private var audio: (any VoiceAudioDevice)?
    @ObservationIgnored private var deviceHotPlug: (any VoiceDeviceObserving)?
    @ObservationIgnored private var inputMode: VoiceInputMode = .voiceActivity
    @ObservationIgnored private var monitoredKey: String?
    @ObservationIgnored private var pushToTalkHeld = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var captureContinuation: AsyncStream<[Int16]>.Continuation?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var leaveTask: Task<Void, Never>?
    @ObservationIgnored private var participantsTask: Task<Void, Never>?
    @ObservationIgnored private var participantsTimer: Task<Void, Never>?
    @ObservationIgnored private var guild: UInt64?
    @ObservationIgnored private var ticket = UUID()
    @ObservationIgnored nonisolated(unsafe) private var deviceObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var userAudioObserver: NSObjectProtocol?

    init(service: (any VoiceClientService)?,
         permission: @escaping @Sendable () async -> Bool = {
             await AVCaptureDevice.requestAccess(for: .audio)
         },
         makeAudio: @escaping @MainActor (@escaping @Sendable ([Int16]) -> Void) -> any VoiceAudioDevice = {
             VoiceAudioEngine(onCapture: $0)
         },
         makeDeviceObserver: @escaping @MainActor (@escaping @Sendable () -> Void) -> any VoiceDeviceObserving = {
             CoreAudioDeviceObserver(onChange: $0)
         },
         defaults: UserDefaults = .standard) {
        self.service = service; self.permission = permission; self.makeAudio = makeAudio
        self.makeDeviceObserver = makeDeviceObserver; self.defaults = defaults
        userAudio = VoiceUserAudioSettings.load(from: defaults)
        // A saved selection re-applies to the running engine; a disconnected call picks it up on start.
        deviceObserver = NotificationCenter.default.addObserver(forName: .voiceDeviceSettingsChanged,
                                                                object: nil,
                                                                queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.reapplyDeviceSettings()
                self?.applyInputMode()
            }
        }
        // A changed per-user level applies to the next mixed tick of a running call.
        userAudioObserver = NotificationCenter.default.addObserver(forName: .voiceUserAudioChanged,
                                                                   object: nil,
                                                                   queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.userAudio = VoiceUserAudioSettings.load(from: self.defaults)
            }
        }
    }

    deinit {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        if let userAudioObserver { NotificationCenter.default.removeObserver(userAudioObserver) }
    }

    func join(guild: UInt64, channel: UInt64, name: String) {
        guard let service, self.channel != channel else { return }
        stop(sendLeave: false)
        let id = UUID(); ticket = id
        self.channel = channel; channelName = name; phase = "permission"; error = nil
        self.guild = guild
        let pendingLeave = leaveTask
        task = Task { [weak self] in
            guard let self else { return }
            await pendingLeave?.value
            guard ticket == id, !Task.isCancelled else { return }
            guard await permission(), ticket == id, !Task.isCancelled else {
                if ticket == id { self.fail("Microphone access is required. Allow it in System Settings.") }
                return
            }
            do {
                try await service.joinVoice(guild: guild, channel: channel)
                guard ticket == id, !Task.isCancelled else { return }
                phase = "connecting"
                refreshParticipants()
                startParticipantsTimer()
                var audioGeneration: UInt64?
                while !Task.isCancelled, ticket == id {
                    let state = await service.voiceState()
                    guard ticket == id, !Task.isCancelled else { return }
                    phase = state.phase; muted = state.muted; deafened = state.deafened
                    if let message = state.error { fail(message); return }
                    if state.channel == nil { stop(sendLeave: false); return }
                    if state.phase == "connected" || state.phase == "ready" {
                        if audioGeneration != state.generation {
                            audio?.stop(); playbackTask?.cancel()
                            captureContinuation?.finish(); captureTask?.cancel()
                            let generation = state.generation
                            // Audio engine invokes capture on a bounded serial worker, never its render callback.
                            let (frames, continuation) = AsyncStream<[Int16]>.makeStream(bufferingPolicy: .bufferingNewest(4))
                            captureContinuation = continuation
                            captureTask = Task {
                                for await samples in frames {
                                    guard !Task.isCancelled else { return }
                                    try? await service.submitVoicePCM(generation: generation, samples: samples)
                                }
                            }
                            let device = makeAudio { samples in continuation.yield(samples) }
                            try device.start(); audio = device; audioGeneration = generation
                            if let message = device.deviceError { self.error = message }
                            applyInputMode()
                            startDeviceHotPlug()
                            playbackTask = Task { [weak self] in
                                while !Task.isCancelled {
                                    let frames = await service.receiveVoicePCM(generation: generation)
                                    guard let self, self.ticket == id, !Task.isCancelled else { return }
                                    // An empty list means the call can no longer deliver audio.
                                    guard !frames.isEmpty else { return }
                                    guard !self.deafened else { continue }
                                    let mixed = self.mixer.mix(frames, generation: generation,
                                                               settings: self.userAudio)
                                    guard !mixed.isEmpty else { continue }
                                    self.audio?.enqueuePlayback(mixed)
                                }
                            }
                        }
                    } else {
                        stopInputMonitoring()
                        audio?.stop(); audio = nil; audioGeneration = nil
                        captureContinuation?.finish(); captureContinuation = nil
                        captureTask?.cancel(); captureTask = nil
                        playbackTask?.cancel(); playbackTask = nil
                    }
                    try await Task.sleep(for: .milliseconds(200))
                }
            } catch is CancellationError { } catch {
                guard ticket == id else { return }
                fail("Voice connection failed. Disconnect and try again.")
            }
        }
    }

    func setControls(muted: Bool, deafened: Bool) {
        guard let service, isActive else { return }
        let id = ticket
        Task { [weak self] in
            do {
                try await service.setVoiceControls(muted: muted, deafened: deafened)
                guard let self, ticket == id else { return }
                self.muted = muted; self.deafened = deafened
                if deafened { self.audio?.clearPlayback() }
            } catch {
                guard let self, ticket == id else { return }
                self.error = "Could not update voice controls. Try again."
            }
        }
    }

    func stop(sendLeave: Bool = true) {
        ticket = UUID(); task?.cancel(); task = nil
        participantsTimer?.cancel(); participantsTimer = nil
        playbackTask?.cancel(); playbackTask = nil
        captureContinuation?.finish(); captureContinuation = nil
        captureTask?.cancel(); captureTask = nil
        stopInputMonitoring()
        audio?.stop(); audio = nil; channel = nil; guild = nil; phase = "idle"
        refreshParticipants()
        if sendLeave, let service {
            let previous = leaveTask
            leaveTask = Task { await previous?.value; await service.leaveVoice() }
        }
    }
    /// Reloads the channel's participants. A failed refresh keeps the previous list and stays silent.
    func refreshParticipants() {
        participantsTask?.cancel(); participantsTask = nil
        guard let service, let guild, let channel else { participants = []; return }
        let id = ticket
        participantsTask = Task { [weak self] in
            guard let list = try? await service.voiceParticipants(guild: guild, channel: channel) else { return }
            guard let self, self.ticket == id, self.channel == channel else { return }
            self.participants = list
        }
    }
    /// Polls the roster so the speaking indicator follows the gateway. The timer is cancelled by
    /// `stop()`, and a failed refresh leaves it running on the previous list.
    private func startParticipantsTimer() {
        participantsTimer?.cancel()
        let id = ticket
        participantsTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.ticket == id, self.isActive else { return }
                self.refreshParticipants()
            }
        }
    }
    /// Re-applies a changed selection to the running engine. A device that is gone falls back to
    /// the system default and the failure is reported.
    private func reapplyDeviceSettings() {
        guard let audio else { return }
        if let message = audio.apply(VoiceDeviceSettings.load(from: defaults)) { error = message }
    }
    /// Applies the saved input mode to the running engine and starts or stops key monitoring.
    /// A level change alone leaves the monitors in place.
    private func applyInputMode() {
        guard let audio else { return }
        let settings = VoiceDeviceSettings.load(from: defaults)
        inputMode = settings.inputMode
        guard settings.inputMode == .pushToTalk else {
            keyMonitor.stop()
            monitoredKey = nil
            pushToTalkHeld = false
            audio.setCaptureGate(PushToTalkGate(mode: .voiceActivity))
            return
        }
        guard monitoredKey != settings.pushToTalkKey else { return }
        monitoredKey = settings.pushToTalkKey
        pushToTalkHeld = false
        let note = keyMonitor.start(key: settings.pushToTalkKey) { [weak self] held in
            self?.setPushToTalkHeld(held)
        }
        if let note { error = note }
        audio.setCaptureGate(PushToTalkGate(mode: .pushToTalk, held: pushToTalkHeld))
    }
    /// Forwards a key state change to the engine. Ignored once the mode or the call has changed.
    private func setPushToTalkHeld(_ held: Bool) {
        guard inputMode == .pushToTalk, let audio else { return }
        pushToTalkHeld = held
        audio.setCaptureGate(PushToTalkGate(mode: .pushToTalk, held: held))
    }
    /// Ends key monitoring and closes the gate so a held key cannot leak into the next call.
    private func stopInputMonitoring() {
        keyMonitor.stop()
        monitoredKey = nil
        pushToTalkHeld = false
        audio?.setCaptureGate(.closed)
        deviceHotPlug?.stop(); deviceHotPlug = nil
    }
    /// Watches the device list so a reconnected endpoint is picked up mid-call.
    private func startDeviceHotPlug() {
        guard deviceHotPlug == nil else { return }
        let observer = makeDeviceObserver { [weak self] in
            Task { @MainActor in self?.reapplyDeviceSettings() }
        }
        observer.start()
        deviceHotPlug = observer
    }
    private func fail(_ message: String) {
        stop(); error = message
    }
}
