import AVFoundation
import Synchronization

/// Terminal-only check of the actual capture paths. The two sources never run
/// together. Only counters leave the callbacks, no PCM or images are retained.
@MainActor package enum LocalMediaCheck {
    package static func run() async -> Bool {
        let audio = await microphone()
        let video = await camera()
        return audio && video
    }

    private static func wait(until ready: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !ready() {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    private static func microphone() async -> Bool {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            print("Microphone access unavailable")
            return false
        }
        let frames = Mutex(0)
        let mic = VoiceAudioEngine { samples in
            if samples.count == 1_920 { frames.withLock { $0 += 1 } }
        }
        do {
            let device = try mic.startCapture(inputUID: VoiceDeviceSettings.load().inputUID)
            defer { mic.setCaptureGate(.closed); mic.stop() }
            guard await wait(until: { frames.withLock { $0 } >= 10 }) else {
                print("Microphone did not deliver complete frames")
                return false
            }
            mic.setCaptureGate(.closed)
            try await Task.sleep(for: .milliseconds(60))
            let before = frames.withLock { $0 }
            try await Task.sleep(for: .milliseconds(200))
            guard frames.withLock({ $0 }) == before else {
                print("Microphone gate failed")
                return false
            }
            mic.setCaptureGate(PushToTalkGate())
            guard await wait(until: { frames.withLock { $0 } >= before + 5 }),
                  mic.isCapturing(on: device) else {
                print("Microphone did not resume")
                return false
            }
            print("Microphone OK, \(before) frames before mute, 0 while muted, \(frames.withLock { $0 } - before) after reopening")
            return true
        } catch {
            print("Microphone could not start or was interrupted")
            return false
        }
    }

    private static func camera() async -> Bool {
        let local = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external],
                                                     mediaType: .video, position: .unspecified)
        guard let device = local.devices.first(where: { $0.isConnected }) else {
            print("No connected local camera")
            return false
        }
        let source = CameraCapture()
        source.select(device.uniqueID)
        source.preset = .hd1280x720
        let frames = Mutex(0)
        source.onFrame = { frame, time in
            if time.isNumeric, CVPixelBufferGetWidth(frame) > 0, CVPixelBufferGetHeight(frame) > 0 {
                frames.withLock { $0 += 1 }
            }
        }
        await source.start()
        let session = source.session
        let received = source.isRunning ? await wait(until: { frames.withLock { $0 } >= 5 }) : false
        source.onFrame = nil
        source.stop()
        let stopped = await wait(until: { session?.isRunning != true })
        guard received, stopped else {
            print("Camera check failed, access granted: \(AVCaptureDevice.authorizationStatus(for: .video) == .authorized), frames: \(frames.withLock { $0 }), stopped: \(stopped)")
            return false
        }
        print("Camera OK, \(frames.withLock { $0 }) frames, session stopped")
        return true
    }
}
