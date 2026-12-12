import AppKit
import CoreMedia
import CoreVideo
import SwiftUI
import Testing
@testable import PaneCordKit

private actor WorkspaceService: VoiceClientService {
    var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle", muted: false, deafened: false)
    private var count = 10
    func configureGroup(of size: Int) {
        count = size
        state.videoGrant = 1
        state.canSendCamera = true
    }
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel; state.phase = "connected"; state.region = "rotterdam"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws { state.muted = muted; state.deafened = deafened }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func startScreenSession(generation: UInt64, watching: UInt64?, videoGrant: UInt64?) async throws {
        state.watchingScreen = watching
    }
    private var frames: [VoiceRemoteVideoFrame] = []
    func deliverFrame() {
        frames = [VoiceRemoteVideoFrame(generation: state.generation, userId: 10, timestamp: 1, data: Data([1]))]
    }
    func receiveScreenFrames(generation: UInt64) async -> [VoiceRemoteVideoFrame] {
        defer { frames.removeAll() }
        return frames
    }
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant] {
        (1...count).map { VoiceParticipant(user: UInt64($0), selfMuted: $0 == 2, streaming: $0 == count) }
    }
}

private final class WorkspaceDecoder: VideoFrameDecoding {
    let isRunning = true
    func stop() {}
    func decode(_ data: Data, at timestamp: CMTime, codec: VideoCodec) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 160, 90, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        return buffer
    }
}

@MainActor private final class WorkspaceAudio: VoiceAudioDevice {
    var deviceError: String?
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { nil }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

@MainActor private final class WorkspaceObserver: VoiceDeviceObserving {
    func start() {}
    func stop() {}
}

@MainActor @Suite struct InCallWorkspaceLayoutTests {
    @Test func fourParticipantsFitAboveControlsInACompactCall() async throws {
        let service = WorkspaceService()
        await service.configureGroup(of: 4)
        let voice = VoiceController(service: service, permission: { true },
                                    makeAudio: { _ in WorkspaceAudio() },
                                    makeDeviceObserver: { _ in WorkspaceObserver() },
                                    defaults: UserDefaults(suiteName: UUID().uuidString)!)
        defer { voice.stop() }
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false, sharedVoice: voice)
        await model.bootstrap()
        voice.join(guild: 0, channel: 100, name: "Group")
        for _ in 0..<200 where voice.participants.count != 4 {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(voice.participants.count == 4)
        let view = CallWorkspace(voice: voice,
                                 camera: CameraCapture(requestAccess: { false }, authorization: { .denied }),
                                 screen: ScreenCapture(preflight: { false }, requestAccess: { false }),
                                 run: { _ in }, name: { "User \($0)" }, user: { _ in nil })
            .environment(model)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 540, height: 380),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }
        for size in [CGSize(width: 540, height: 380), CGSize(width: 760, height: 560)] {
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let roster = try #require(subviews(host).compactMap { $0 as? NSScrollView }.first)
            let content = try #require(roster.documentView)
            #expect(roster.bounds.height > 0)
            #expect(content.bounds.height > 0)
            #expect(content.bounds.height <= roster.bounds.height + 1)
        }
    }

    @Test func watchingControlsStayVisibleOutsideTheRoster() async throws {
        let audio = WorkspaceAudio()
        audio.deviceError = "Voice processing could not start on this device. Using the microphone without it."
        let service = WorkspaceService()
        let voice = VoiceController(service: service, permission: { true },
                                    makeAudio: { _ in audio }, makeDecoder: { WorkspaceDecoder() },
                                    makeDeviceObserver: { _ in WorkspaceObserver() },
                                    defaults: UserDefaults(suiteName: UUID().uuidString)!)
        defer { if voice.isActive { voice.stop() } }
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false, sharedVoice: voice)
        await model.bootstrap()
        await model.select(scope: .home)
        let dm = try #require(model.privateChannels.first)
        let longName = String(repeating: "Very long display name ", count: 10)
        voice.join(guild: 0, channel: dm.id, name: longName)
        for _ in 0..<200 where !voice.canRequestScreenShare || voice.participants.count != 10 || voice.error == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(voice.participants.count == 10)
        #expect(voice.error != nil)
        #expect(voice.accessNotice != nil)
        #expect(!voice.canStartScreenShare)
        voice.setControls(muted: true, deafened: false)
        #expect(voice.muted)
        let workspace = CallWorkspace(voice: voice,
                                      camera: CameraCapture(requestAccess: { false }, authorization: { .denied }),
                                      screen: ScreenCapture(preflight: { false }, requestAccess: { false }),
                                      run: { _ in }, name: { "\($0) \(longName)" }, user: { _ in nil })
            .environment(model)
        let cases = [(CGSize(width: 540, height: 380), false), (CGSize(width: 960, height: 600), true)]
        for (size, hasFrame) in cases {
            await voice.watchScreen(10)
            try #require(voice.watchingScreen == 10)
            #expect(voice.screenTile == nil)
            if hasFrame {
                await service.deliverFrame()
                for _ in 0..<200 where voice.screenTile == nil {
                    try await Task.sleep(for: .milliseconds(5))
                }
                try #require(voice.screenTile?.user == 10)
            }
            let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: workspace)
            host.sizingOptions = []
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
            #expect(host.bounds.size == size)
            let native = subviews(host)
            if hasFrame {
                let tile = try #require(native.compactMap { $0 as? VideoTileImageView }.first)
                #expect(tile.bounds.height == 150)
            } else {
                let progress = try #require(native.compactMap { $0 as? NSProgressIndicator }.first)
                #expect(host.bounds.contains(progress.convert(progress.bounds, to: host)))
            }
            let roster = try #require(native.compactMap { $0 as? NSScrollView }.first)
            let watchingHeight = roster.bounds.height
            #expect(watchingHeight > 0)
            #expect((roster.documentView?.bounds.height ?? 0) > watchingHeight)
            // Stopping frees the fixed row below the grid even with the sender offscreen.
            voice.stopWatchingScreen()
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            #expect(roster.bounds.height > watchingHeight + 20)
        }
        await voice.watchScreen(10)
        voice.stop()
        #expect(!voice.isActive)
        #expect(voice.watchingScreen == nil)
    }

    private func subviews(_ view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { subviews($0) }
    }
}

extension MessageListTests {
    @Test func camerasSharedScreenAndDeviceWarningsKeepComposerInsideTheWindow() async throws {
        let audio = WorkspaceAudio()
        audio.deviceError = "Voice processing could not start on this device. Using the microphone without it."
        let service = WorkspaceService()
        let voice = VoiceController(service: service, permission: { true },
                                    makeAudio: { _ in audio }, makeDecoder: { WorkspaceDecoder() },
                                    makeDeviceObserver: { _ in WorkspaceObserver() },
                                    defaults: UserDefaults(suiteName: UUID().uuidString)!)
        defer { voice.stop() }
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false, sharedVoice: voice)
        await model.bootstrap()
        await model.select(scope: .home)
        let dm = try #require(model.acceptedPrivateChannels.first { $0.isGroup })
        await model.select(channel: dm.id)
        voice.join(guild: 0, channel: dm.id, name: dm.displayName)
        for _ in 0..<200 where voice.error == nil || !voice.canRequestScreenShare {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(voice.error != nil && voice.accessNotice != nil)
        await voice.watchScreen(10)
        await service.deliverFrame()
        let root = NavigationSplitView {
            SidebarView().navigationSplitViewColumnWidth(min: LayoutMetrics.sidebarMinWidth, ideal: 316, max: 420)
        } detail: {
            ChatView()
        }.environment(model).frame(width: 940, height: 600)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 940, height: 600),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        defer { window.contentView = nil }
        for tick in 1...8 {
            await service.deliverFrame()
            await voice.applyVideoFrames((1...3).map {
                VoiceRemoteVideoFrame(generation: 1, userId: UInt64($0), timestamp: UInt32(tick), data: Data([1]))
            })
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
        }
        host.layoutSubtreeIfNeeded()
        try #require(voice.screenTile != nil && voice.videoTiles.count == 3)
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap { descendants($0) }
        }
        let views = descendants(host)
        let lists = views.compactMap { ($0 as? NSTableView)?.delegate as? MessageListController }
        let list = try #require(lists.first)
        let scroll = list.scrollView
        let frame = scroll.convert(scroll.bounds, to: host)
        #expect(host.bounds.contains(frame))
        #expect(frame.height > scroll.contentInsets.bottom)
        #expect(list.pinnedToBottom && list.isAtBottom)
        let tiles = views.compactMap { $0 as? VideoTileImageView }
        #expect(tiles.count >= 4)
        #expect(!window.isVisible)
    }
}
