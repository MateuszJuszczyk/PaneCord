import AVFoundation
import CoreAudio
import Foundation
import Observation

/// Owns the settings pane's local capture and publishes only a scalar level.
@MainActor @Observable
final class VoiceMicrophoneTest {
    enum State {
        case idle, requestingPermission, running, permissionDenied, unavailable
    }

    private(set) var state: State = .idle
    /// The input level on a 0...1 gauge, after gain.
    private(set) var level = 0.0
    /// The same level in dBFS, for the voice-activity threshold.
    private(set) var decibels = VoiceActivityDetector.floorDecibels
    /// Whether a call would transmit the current input with these settings.
    private(set) var transmitting = false
    /// The level automatic sensitivity currently opens at.
    private(set) var automaticThreshold = VoiceActivityDetector.automaticMinimum
    var isActive: Bool { state == .requestingPermission || state == .running }

    /// Input gain and the voice-activity gate, as a call would apply them.
    @ObservationIgnored var gain = 1.0 { didSet { configure() } }
    @ObservationIgnored var activity = VoiceActivityConfiguration.passThrough { didSet { configure() } }
    @ObservationIgnored private let requestPermission: @MainActor () async -> Bool
    @ObservationIgnored private var capture: VoiceAudioEngine?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(requestPermission: @escaping @MainActor () async -> Bool = {
        await AVCaptureDevice.requestAccess(for: .audio)
    }) {
        self.requestPermission = requestPermission
    }

    func start(inputUID: String?, canCapture: @escaping @MainActor () -> Bool) {
        guard task == nil, canCapture() else { return }
        state = .requestingPermission
        task = Task { [weak self, requestPermission] in
            guard !Task.isCancelled else { return }
            let allowed = await requestPermission()
            guard !Task.isCancelled else { return }
            guard canCapture() else { self?.stop(); return }
            guard allowed else { self?.finish(.permissionDenied); return }

            guard let device = self?.startCapture(inputUID: inputUID) else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                guard canCapture() else { stop(); return }
                guard capture?.isCapturing(on: device) == true else { finish(.unavailable); return }
                // System Default can change without altering the picker or disconnecting the old device.
                if inputUID == nil, CoreAudioDevices.defaultDeviceID(kAudioHardwarePropertyDefaultInputDevice) != device {
                    stop()
                    return
                }
                guard let conditioner = capture?.conditioner else { return }
                let meter = conditioner.readMeter()
                decibels = meter.level
                level = VoiceInputConditioner.gauge(meter.level)
                transmitting = meter.transmitting
                automaticThreshold = conditioner.automaticThreshold
            }
        }
    }

    func stop() { finish(.idle) }

    private func configure() {
        capture?.conditioner.configure(gain: gain, activity: activity)
    }

    private func startCapture(inputUID: String?) -> AudioDeviceID? {
        // The conditioner meters every frame; the frames themselves are not needed.
        let capture = VoiceAudioEngine(onCapture: { _ in })
        capture.conditioner.configure(gain: gain, activity: activity)
        do {
            let device = try capture.startCapture(inputUID: inputUID)
            self.capture = capture
            state = .running
            return device
        } catch {
            finish(.unavailable)
            return nil
        }
    }

    private func finish(_ state: State) {
        task?.cancel()
        task = nil
        capture?.stop()
        capture = nil
        level = 0
        decibels = VoiceActivityDetector.floorDecibels
        transmitting = false
        self.state = state
    }

    isolated deinit {
        task?.cancel()
        capture?.stop()
    }
}
