import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

private actor InCallVoiceService: VoiceClientService {
    var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle", muted: false, deafened: false)
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild; state.channel = channel; state.phase = "connected"; state.region = "rotterdam"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws { state.muted = muted; state.deafened = deafened }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
    func voiceParticipants(guild: UInt64, channel: UInt64) async throws -> [VoiceParticipant] {
        [VoiceParticipant(user: 1), VoiceParticipant(user: 2, selfMuted: true)]
    }
}

@MainActor private final class SilentVoiceAudio: VoiceAudioDevice {
    var deviceError: String?
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { nil }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

@MainActor private final class SizeBox { var size: CGSize = .zero }

/// During a call the sidebar column must still fit the window: the list yields its height, so
/// the rail starts under the traffic lights and the call panel and user panel stay on screen.
@MainActor @Suite struct SidebarCallLayoutTests {
    private func modelInCall() async throws -> AppModel {
        let audio = SilentVoiceAudio()
        // A call with a device warning: the panel shows a wrapping message under the controls.
        audio.deviceError = "Voice processing could not start on this device. Using the microphone without it."
        let voice = VoiceController(service: InCallVoiceService(), permission: { true }, makeAudio: { _ in audio })
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, sharedVoice: voice)
        await model.bootstrap()
        await model.select(scope: .home)
        let dm = try #require(model.privateChannels.first)
        voice.join(guild: 0, channel: dm.id, name: "Direct message")
        for _ in 0..<200 where voice.phase != "connected" || voice.error == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(voice.isActive)
        #expect(voice.error != nil)
        return model
    }

    /// The split view derives the column's minimum height from a zero-size proposal; measured
    /// that way the sidebar used to report over 1,200 pt.
    @Test func zeroProposalReportsAReasonableMinimumHeight() async throws {
        let model = try await modelInCall()
        let host = NSHostingController(rootView: SidebarView().environment(model))
        let minimum = host.sizeThatFits(in: .zero)
        #expect(minimum.height < 400, "sidebar minimum height \(minimum.height) pt")
    }

    @Test func sidebarWithAnActiveCallFitsTheWindow() async throws {
        let model = try await modelInCall()
        let box = SizeBox()
        let height: CGFloat = 600
        let root = NavigationSplitView {
            SidebarView()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { box.size = $0 }
                .navigationSplitViewColumnWidth(min: LayoutMetrics.sidebarMinWidth, ideal: 316, max: 420)
        } detail: {
            Color.clear
        }
        .frame(minWidth: 940, minHeight: height)
        .environment(model)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 940, height: height),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        defer { window.contentView = nil }
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(box.size.height > 0)
        #expect(box.size.height <= host.bounds.height, "sidebar laid out \(box.size.height) pt tall in a \(host.bounds.height) pt window")
        #expect(host.fittingSize.height <= host.bounds.height)
    }
}
