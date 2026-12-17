import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

private actor InCallVoiceService: VoiceClientService {
    private var failNext = false
    func rejectNextJoin() { failNext = true }
    var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle", muted: false, deafened: false)
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        if failNext { failNext = false; throw CocoaError(.fileReadUnknown) }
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

@MainActor private final class SilentDeviceObserver: VoiceDeviceObserving {
    func start() {}
    func stop() {}
}

@MainActor private final class SizeBox { var size: CGSize = .zero }

/// During a call the sidebar column must still fit the window: the list yields its height, so
/// the rail starts under the traffic lights and the call panel and user panel stay on screen.
@MainActor @Suite struct SidebarCallLayoutTests {
    fileprivate func modelInCall(service: MockDiscordClient = MockDiscordClient(messagesPerChannel: 1),
                             media: InCallVoiceService = InCallVoiceService()) async throws -> AppModel {
        let audio = SilentVoiceAudio()
        // A call with a device warning: the panel shows a wrapping message under the controls.
        audio.deviceError = "Voice processing could not start on this device. Using the microphone without it."
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let voice = VoiceController(service: media, permission: { true }, makeAudio: { _ in audio },
                                    makeDeviceObserver: { _ in SilentDeviceObserver() }, defaults: defaults)
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false, sharedVoice: voice)
        await model.bootstrap()
        await model.select(scope: .home)
        let dm = try #require(model.acceptedPrivateChannels.first { !$0.isGroup })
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
        defer { model.voice.stop() }
        let host = NSHostingController(rootView: SidebarView().environment(model))
        let minimum = host.sizeThatFits(in: .zero)
        #expect(minimum.height < 400, "sidebar minimum height \(minimum.height) pt")
    }

    @Test func sidebarWithAnActiveCallFitsTheWindow() async throws {
        let model = try await modelInCall()
        defer { model.voice.stop() }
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

    private func measureBanner(_ dm: PrivateChannel, model: AppModel) {
        let host = NSHostingController(rootView: ConversationCallView(channel: dm).environment(model))
        for width: CGFloat in [320, 920] {
            let size = host.sizeThatFits(in: CGSize(width: width, height: 600))
            #expect(size.width <= width)
            #expect(size.height >= 48 && size.height < 300)
        }
    }

    @Test func conversationCallStatesAndSwitch() async throws {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let media = InCallVoiceService()
        let model = try await modelInCall(service: service, media: media)
        defer { model.voice.stop() }
        let me = try #require(model.currentUser?.id)
        let dm = try #require(model.acceptedPrivateChannels.first { $0.id == model.voice.channel })
        let group = PrivateChannel(id: 999999, recipients: dm.recipients,
                                   name: String(repeating: "Rozmowa zespołowa ", count: 15), isGroup: true)
        measureBanner(dm, model: model)
        #expect(!model.privateCallAction(dm.id).disabled)
        #expect(model.privateCallAction(dm.id).label == LocalizedString.string("voice.panel.disconnect"))
        model.toggleMute()
        #expect(model.callControlAccessibility.mic.isSelected)
        #expect(!model.callControlAccessibility.mic.isLive)
        model.toggleMute()

        for (recipient, unavailable, key) in [(me + 1, false, "sidebar.dm.callActive"),
                                             (me, true, "sidebar.dm.callUnavailable"),
                                             (me, false, "sidebar.dm.callIncoming")] {
            await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: [recipient], unavailable: unavailable))
            await model.refreshDMCalls()
            let call = try #require(model.dmCall(channel: group.id))
            #expect(DirectMessageList.callSubtitle(call, incoming: model.isIncomingCall(call)) == LocalizedString.string(key))
            #expect(model.privateCallAction(group.id).disabled == unavailable)
            measureBanner(group, model: model)
        }

        await media.rejectNextJoin()
        model.startPrivateCall(group)
        #expect(model.voice.channel == dm.id)
        #expect(model.voice.pendingSwitch?.channel == group.id)
        model.voice.confirmSwitch()
        for _ in 0..<200 where model.voice.failedChannel == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(model.voice.failedChannel == group.id)
        #expect(model.privateCallAction(group.id).label == LocalizedString.string("common.retry"))
        measureBanner(group, model: model)
        model.startPrivateCall(group)
        for _ in 0..<200 where !model.voice.canPreview { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.voice.canPreview)
        #expect(model.voice.failedChannel == nil)
        #expect(!model.isIncomingCall(DiscordCall(channelID: group.id, ringing: [me])))
        measureBanner(group, model: model)
        model.leavePrivateCall(group.id)
        #expect(!model.voice.isActive)
    }

    @Test func rootViewSurvivesSwitchingIntoAnActiveDMCallDisplayCycle() async throws {
        let service = MockDiscordClient(messagesPerChannel: 20)
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false)

        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 1371, height: 935),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        let host = NSHostingView(rootView: RootView().environment(model))
        window.contentView = host
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        for _ in 0..<200 where model.currentUser == nil || model.isBootstrapping {
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let dm = try #require(model.acceptedPrivateChannels.first { !$0.isGroup })
        let other = try #require(dm.recipients.first?.id)
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [other]))
        await model.refreshDMCalls()

        await model.select(scope: .home)
        await model.select(channel: dm.id)
        for _ in 0..<10 {
            window.updateConstraintsIfNeeded()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(model.selectedChannelID == dm.id)
        #expect(model.dmCall(channel: dm.id) != nil)
    }
}

// Run live ChatViews sequentially with the composer focus checks.
extension MessageListTests {
    @Test func openingChatDuringCallKeepsLastRowAboveComposerAndPreservesHistory() async throws {
        let model = try await SidebarCallLayoutTests().modelInCall(service: MockDiscordClient(messagesPerChannel: 90))
        defer { model.voice.stop() }
        let channel = try #require(model.voice.channel)
        await model.select(channel: channel)

        let root = NavigationSplitView {
            SidebarView().navigationSplitViewColumnWidth(min: LayoutMetrics.sidebarMinWidth, ideal: 316, max: 420)
        } detail: {
            ChatView()
        }.environment(model)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 940, height: 600),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        defer { window.contentView = nil }

        func settle() async throws {
            for _ in 0..<8 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        func list(in view: NSView) -> MessageListController? {
            if let table = view as? NSTableView, let controller = table.delegate as? MessageListController {
                return controller
            }
            for child in view.subviews {
                if let controller = list(in: child) { return controller }
            }
            return nil
        }

        try await settle()
        let controller = try #require(list(in: host))
        let table = controller.tableView
        let scroll = controller.scrollView
        let clip = scroll.contentView
        try #require(table.numberOfRows > 10 && scroll.contentInsets.bottom > 32)
        func checkLastRow() {
            #expect(controller.pinnedToBottom)
            let last = table.rect(ofRow: table.numberOfRows - 1)
            #expect(abs(clip.bounds.maxY - last.maxY - scroll.contentInsets.bottom) <= 1)
        }
        checkLastRow()
        window.setContentSize(NSSize(width: 1280, height: 790))
        try await settle()
        checkLastRow()
        clip.scroll(to: NSPoint(x: 0, y: 400))
        try await settle()
        let before = try #require(controller.captureAnchor())
        #expect(!controller.pinnedToBottom)
        window.setContentSize(NSSize(width: 1280, height: 600))
        try await settle()
        #expect(!controller.pinnedToBottom)
        #expect(controller.captureAnchor()?.itemID == before.itemID)
        #expect(!window.isVisible)
    }
}
