import Foundation
import Testing
@testable import PaneCordKit

private actor PreviewVoiceService: VoiceClientService {
    var state = VoiceSessionState(generation: 7, guild: nil, channel: nil, phase: "idle",
                                  muted: false, deafened: false, videoGrant: 0, canSendCamera: true, canShareScreen: true)
    var frames: [Data] = []
    var selfVideoCalls: [Bool] = []
    var selfStreamCalls: [Bool] = []
    func replaceVoiceLeg() { state.generation += 1 }

    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild
        state.channel = channel
        state.phase = "connected"
    }
    func leaveVoice() async {
        state.channel = nil
        state.phase = "idle"
    }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {
        state.muted = muted
        state.deafened = deafened
    }
    nonisolated func canPublishVideo(generation: UInt64, videoGrant: UInt64) -> Bool { true }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func submitVideoFrame(generation: UInt64, videoGrant: UInt64, frame: Data) async throws -> UInt32 {
        frames.append(frame)
        return 0
    }
    func submitScreenFrame(generation: UInt64, publishSerial: UInt64, frame: Data) async throws -> UInt32 {
        frames.append(frame)
        return 0
    }
    func setSelfVideo(generation: UInt64, videoGrant: UInt64, selfVideo: Bool) async throws {
        selfVideoCalls.append(selfVideo)
    }
    func startScreenSession(generation: UInt64, watching: UInt64?, videoGrant: UInt64?) async throws { selfStreamCalls.append(true) }
    func stopScreenSession(generation: UInt64, watching: Bool) async throws { selfStreamCalls.append(false) }
}

@MainActor private final class PreviewAudio: VoiceAudioDevice {
    var deviceError: String?
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { deviceError }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

@MainActor final class VideoTestDeviceObserver: VoiceDeviceObserving {
    func start() {}
    func stop() {}
}

@MainActor private final class PreviewSource: LocalPreviewSource {
    var isRunning = false
    var starts = 0

    func start() async {
        starts += 1
        isRunning = true
    }

    func stop() { isRunning = false }
}

@Suite @MainActor struct LocalCallPreviewTests {
    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 where !predicate() {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate())
    }

    private func controller(_ service: PreviewVoiceService) -> VoiceController {
        VoiceController(service: service, permission: { true },
                        makeAudio: { _ in PreviewAudio() },
                        makeDeviceObserver: { _ in VideoTestDeviceObserver() },
                        defaults: UserDefaults(suiteName: UUID().uuidString)!)
    }

    @Test func cameraAndScreenPreviewIndependentlyWithoutBroadcasting() async throws {
        let service = PreviewVoiceService()
        let call = controller(service)
        let camera = PreviewSource(), screen = PreviewSource()
        call.togglePreview(camera, for: .camera)
        call.togglePreview(screen, for: .screen)
        call.join(guild: 1, channel: 2, name: "General")
        defer { call.stop() }
        try await waitFor { call.canPreview }
        #expect(camera.starts == 0 && screen.starts == 0)

        call.togglePreview(camera, for: .camera)
        call.togglePreview(screen, for: .screen)
        try await waitFor { camera.isRunning && screen.isRunning }
        call.togglePreview(camera, for: .camera)
        #expect(!camera.isRunning && screen.isRunning)
        call.stopPreviews()
        #expect(!screen.isRunning)
        #expect(await service.frames.isEmpty)
        #expect(await service.selfVideoCalls.isEmpty)
        #expect(await service.selfStreamCalls.isEmpty)
    }

    @Test func closingAnotherCallWindowLeavesLocalMediaAlone() async throws {
        let call = controller(PreviewVoiceService())
        let camera = PreviewSource(), screen = PreviewSource()
        let otherCamera = PreviewSource(), otherScreen = PreviewSource()
        call.join(guild: 1, channel: 2, name: "General")
        defer { call.stop() }
        try await waitFor { call.canPreview }
        let first = call.attachCallPanel()
        let second = call.attachCallPanel()
        call.togglePreview(camera, for: .camera)
        call.togglePreview(screen, for: .screen)
        try await waitFor { camera.isRunning && screen.isRunning }
        await call.watchScreen(44)
        try #require(call.watchingScreen == 44)
        call.detachCallPanel(second, camera: otherCamera, screen: otherScreen)
        #expect(camera.isRunning && screen.isRunning)
        call.detachCallPanel(second, camera: camera, screen: screen)
        #expect(camera.isRunning && screen.isRunning)
        #expect(call.watchingScreen == 44)
        call.detachCallPanel(first, camera: camera, screen: screen)
        #expect(call.watchingScreen == nil)
        #expect(!camera.isRunning && !screen.isRunning)
        #expect(call.isActive)
    }

    @Test func replacingTheVoiceLegOrLeavingStopsBothPreviews() async throws {
        let service = PreviewVoiceService()
        let call = controller(service)
        let camera = PreviewSource(), screen = PreviewSource()
        call.join(guild: 1, channel: 2, name: "General")
        defer { call.stop() }
        try await waitFor { call.canPreview }
        call.togglePreview(camera, for: .camera)
        call.togglePreview(screen, for: .screen)
        try await waitFor { camera.isRunning && screen.isRunning }
        await service.replaceVoiceLeg()
        try await waitFor { !camera.isRunning && !screen.isRunning }
        call.togglePreview(camera, for: .camera)
        call.togglePreview(screen, for: .screen)
        try await waitFor { camera.isRunning && screen.isRunning }
        call.stop()
        #expect(!camera.isRunning && !screen.isRunning)
        #expect(await service.selfVideoCalls.isEmpty)
        #expect(await service.selfStreamCalls.isEmpty)
    }

    @Test func closingThePanelCancelsAQueuedPreviewStart() async throws {
        let service = PreviewVoiceService()
        let call = controller(service)
        let camera = PreviewSource()
        call.join(guild: 1, channel: 2, name: "General")
        defer { call.stop() }
        try await waitFor { call.canPreview }

        call.togglePreview(camera, for: .camera)
        call.stopPreviews()
        // Run a fresh start through the same main actor queue after the cancelled one.
        let screen = PreviewSource()
        call.togglePreview(screen, for: .screen)
        try await waitFor { screen.isRunning }
        #expect(camera.starts == 0)
    }

    @Test func deniedScreenPermissionRemainsVisibleWithoutChangingTheCall() async throws {
        let service = PreviewVoiceService()
        let call = controller(service)
        let screen = ScreenCapture(preflight: { false }, requestAccess: { false })
        call.join(guild: 1, channel: 2, name: "General")
        defer { call.stop() }
        try await waitFor { call.canPreview }
        call.togglePreview(screen, for: .screen)
        try await waitFor { screen.state == .denied }
        #expect(!screen.isRunning)
        #expect(call.error == nil)
        #expect(await service.selfStreamCalls.isEmpty)
    }
}
