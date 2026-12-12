import AppKit
import CoreMedia
import CoreVideo
import SwiftUI
import Testing
@testable import PaneCordKit

private actor BannerVoiceService: VoiceClientService {
    private var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle",
                                          muted: false, deafened: false, videoGrant: 1)
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild
        state.channel = channel
        state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {
        state.muted = muted
        state.deafened = deafened
    }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    nonisolated func canPublishVideo(generation: UInt64, videoGrant: UInt64) -> Bool { true }
    func startScreenSession(generation: UInt64, watching: UInt64?, videoGrant: UInt64?) async throws {
        if let watching { state.watchingScreen = watching }
        else { state.sharingScreen = true }
    }
}

@MainActor private final class BannerAudio: VoiceAudioDevice {
    var deviceError: String?
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { nil }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

/// The service never grants a media transport. Stop must work before the first frame.
@MainActor private final class WaitingScreen: ScreenFrameSource {
    let isRunning = false
    var captureSize: (width: Int, height: Int)?
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)?
    var audioOutput: ScreenAudioOutput?
    func start() async { Issue.record("Unexpected screen capture") }
    func start(whileAllowed: @MainActor () -> Bool) async { await start() }
    func stop() {}
}

@MainActor @Suite struct InCallAccessibilityTests {
    private struct Element {
        let role: NSAccessibility.Role?
        let label: String?
        let value: String?
        let enabled: Bool
        let frame: CGRect
    }

    /// Ask SwiftUI to expose only this view's accessibility tree, without running VoiceOver.
    /// SwiftUI nodes implement AppKit's selectors but do not all adopt NSAccessibilityProtocol.
    private func elements(_ view: some View, width: CGFloat, height: CGFloat = 120) -> [Element] {
        let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible)
        let bounds = host.accessibilityFrame()
        func collect(_ node: AnyObject) -> [Element] {
            let value: Any? = node.accessibilityValue?()
            let element = Element(role: node.accessibilityRole?(), label: node.accessibilityLabel?(),
                                  value: value as? String, enabled: node.isAccessibilityEnabled?() == true,
                                  frame: node.accessibilityFrame?() ?? .zero)
            if element.role == .button {
                #expect(bounds.contains(element.frame), "Clipped button \(element.label ?? "")")
                #expect(element.frame.width >= 24 && element.frame.height >= 24)
            }
            return [element] + (node.accessibilityChildren?() ?? []).flatMap { collect($0 as AnyObject) }
        }
        return collect(host)
    }

    private func model(_ service: MockDiscordClient) async throws -> AppModel {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let voice = VoiceController(service: BannerVoiceService(), permission: { true },
                                    makeAudio: { _ in BannerAudio() },
                                    makeDeviceObserver: { _ in VideoTestDeviceObserver() }, defaults: defaults)
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false, sharedVoice: voice)
        await model.bootstrap()
        return model
    }

    @Test func groupRingingIsSpecificToThisAccount() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = try await model(service)
        let group = try #require(model.acceptedPrivateChannels.first { $0.isGroup })
        let me = try #require(model.currentUser?.id)
        let other = try #require(group.recipients.first?.id)
        for (ringing, unavailable, expected) in [([other], false, PrivateCallStatus.active),
                                                ([other, me], false, .incoming), ([me], true, .unavailable)] {
            await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: ringing, unavailable: unavailable))
            await model.refreshDMCalls()
            #expect(model.privateCallStatus(group.id) == expected)
            let banner = elements(ConversationCallView(channel: group).environment(model), width: 320)
            #expect(banner.contains { $0.value?.contains(expected.label) == true })
            let join = try #require(banner.first { $0.label == LocalizedString.string("sidebar.dm.joinCall") })
            #expect(join.enabled == !unavailable)
        }
    }

    @Test func narrowBannerKeepsStopAndDisconnectOutsideTheMediaStrip() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        _ = try await service.modifyCurrentUser(username: nil, globalName: String(repeating: "W", count: 32),
                                                avatar: nil, clearAvatar: true)
        let model = try await model(service)
        let voice = model.voice
        defer { voice.stop() }
        var group = try #require(model.acceptedPrivateChannels.first { $0.isGroup })
        group.name = String(repeating: "Rozmowa zespołowa ", count: 15)
        let sender = try #require(group.recipients.first)
        voice.join(guild: 0, channel: group.id, name: group.displayName, startTime: .distantPast)
        #expect(model.privateCallStatus(group.id) == .connecting)
        for _ in 0..<200 where !voice.canStartScreenShare { try await Task.sleep(for: .milliseconds(5)) }
        try #require(voice.canStartScreenShare)
        #expect(model.privateCallStatus(group.id) == .active)
        await model.ringCall(group.id)
        #expect(model.privateCallStatus(group.id) == .ringing)
        await voice.watchScreen(sender.id)
        await voice.setScreenEnabled(true, screen: WaitingScreen())
        try #require(voice.isSharingScreen && voice.watchingScreen == sender.id)
        #expect(!voice.hasScreenFrames && voice.screenTile == nil)
        model.toggleMute()
        model.toggleDeafen()
        for _ in 0..<200 where voice.controlsInFlight { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!voice.controlsInFlight)

        let banner = ConversationCallView(channel: group).environment(model)
        let stopRing = LocalizedString.string("chat.header.stopRinging")
        let stopWatch = LocalizedString.string("voice.screen.watch.stop")
        let stopShare = LocalizedString.string("voice.screen.broadcast.stop")
        let leave = LocalizedString.string("voice.panel.disconnect")
        for width: CGFloat in [260, 320, 920] {
            let tree = elements(banner, width: width)
            let buttons = tree.filter { $0.role == .button }
            #expect(tree.contains { $0.value?.contains(group.displayName) == true })
            for label in [stopRing, stopWatch, stopShare, leave] {
                #expect(buttons.count { $0.label == label && $0.enabled } == 1)
            }
            #expect(buttons.first { $0.label == stopWatch }?.value == LocalizedString.string("voice.screen.watching", sender.displayName))
            #expect(buttons.first { $0.label == stopShare }?.value == LocalizedString.string("voice.screen.waiting"))
            for (index, button) in buttons.enumerated() {
                #expect(!buttons.dropFirst(index + 1).contains { $0.frame.intersects(button.frame) })
            }
        }

        let panelWidth = LayoutMetrics.sidebarMinWidth - LayoutMetrics.railWidth - 1 - 16
        let panel = elements(UserPanel().environment(model), width: panelWidth)
        #expect(panel.contains { $0.label == LocalizedString.string("sidebar.panel.settings") })
        for tree in [elements(banner, width: 320), panel] {
            let mic = tree.first { $0.label == LocalizedString.string("sidebar.panel.unmute") }
            let headphones = tree.first { $0.label == LocalizedString.string("sidebar.panel.undeafen") }
            #expect(mic?.value == LocalizedString.string("a11y.voice.muted"))
            #expect(headphones?.value == LocalizedString.string("a11y.voice.deafened"))
        }

        await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: []))
        await model.refreshDMCalls()
        #expect(model.privateCallStatus(group.id) == .active)
        voice.stopWatchingScreen()
        voice.stopScreenShare()
        let remaining = elements(banner, width: 320).compactMap(\.label)
        #expect(remaining.contains(leave))
        #expect(!remaining.contains { [stopWatch, stopShare, stopRing].contains($0) })
    }
}
