import AVFoundation
import CoreAudio
import Foundation
import Observation
import Synchronization

/// Owns the settings pane's local capture and publishes only a scalar level.
@MainActor @Observable
final class VoiceMicrophoneTest {
    enum State {
        case idle, requestingPermission, running, permissionDenied, unavailable
    }

    private(set) var state: State = .idle
    private(set) var level = 0.0
    var isActive: Bool { state == .requestingPermission || state == .running }

    @ObservationIgnored var gain = 1.0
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

            let meter = MicrophoneTestMeter()
            guard let device = self?.startCapture(inputUID: inputUID, meter: meter) else { return }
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
                level = meter.read(gain: gain)
            }
        }
    }

    func stop() { finish(.idle) }

    private func startCapture(inputUID: String?, meter: MicrophoneTestMeter) -> AudioDeviceID? {
        let capture = VoiceAudioEngine(onCapture: meter.accept)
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
        self.state = state
    }

    isolated deinit {
        task?.cancel()
        capture?.stop()
    }
}

/// Retains the loudest 20 ms RMS level between UI updates. PCM stays on the capture worker.
final class MicrophoneTestMeter: Sendable {
    private let peak = Mutex(0.0)

    func accept(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }
        let squares = samples.reduce(0.0) { sum, sample in
            let amplitude = Double(sample) / 32_768
            return sum + amplitude * amplitude
        }
        let rms = sqrt(squares / Double(samples.count))
        peak.withLock { $0 = max($0, rms) }
    }

    func read(gain: Double) -> Double {
        let rms = peak.withLock { peak in
            defer { peak = 0 }
            return peak
        }
        let amplitude = rms * gain
        // Map -60...0 dBFS onto the gauge so typical speech is visible at ordinary gain.
        return min(1, max(0, 1 + log10(amplitude) / 3))
    }
}
