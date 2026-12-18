import Foundation
import Testing
@testable import PaneCordKit

private actor IncomingVoiceService: VoiceClientService {
    private var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle",
                                          muted: false, deafened: false)
    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild
        state.channel = channel
        state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func voiceState() async -> VoiceSessionState { state }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws {}
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws {}
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
}

@MainActor private final class IncomingVoiceAudio: VoiceAudioDevice {
    var deviceError: String?
    func start() throws {}
    func stop() {}
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { nil }
    func setCaptureGate(_ gate: PushToTalkGate) {}
}

@MainActor @Suite struct IncomingCallLifecycleTests {
    private func fixture() async throws -> (AppModel, MockDiscordClient, Snowflake, PrivateChannel, PrivateChannel) {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let voice = VoiceController(service: IncomingVoiceService(), permission: { true },
                                    makeAudio: { _ in IncomingVoiceAudio() },
                                    makeDeviceObserver: { _ in VideoTestDeviceObserver() }, defaults: defaults)
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false, sharedVoice: voice)
        await model.bootstrap()
        let me = try #require(model.currentUser?.id)
        let dm = try #require(model.acceptedPrivateChannels.first { !$0.isGroup })
        let group = try #require(model.acceptedPrivateChannels.first { $0.isGroup })
        return (model, service, me, dm, group)
    }

    @Test func anUnknownChannelAndAMessageRequestDoNotHideAGroupRing() async throws {
        let (model, service, me, _, group) = try await fixture()
        defer { model.voice.stop() }
        let request = try #require(model.messageRequests.first)
        for channel in [1, request.id, group.id] {
            await service.mockSetDMCall(DiscordCall(channelID: channel, ringing: [me]))
        }
        await model.refreshDMCalls()
        #expect(model.incomingCallChannel == group)
        await model.answerCall(request.id)
        model.joinCall(request.id)
        await model.answerCall(1)
        #expect(model.voice.channel == nil)
    }

    @Test func declineSurvivesRepeatedSnapshotsUntilThisAccountIsRungAgain() async throws {
        let (model, service, me, dm, group) = try await fixture()
        let other = try #require(group.recipients.first?.id)
        await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: [other, me]))
        await model.refreshDMCalls()
        await model.declineCall(group.id)
        #expect(model.incomingCallChannel == nil)
        #expect(model.dmCall(channel: group.id)?.ringing == [other])
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [me]))
        await model.refreshDMCalls()
        #expect(model.incomingCallChannel == dm)
        await model.declineCall(dm.id)
        #expect(model.incomingCall == nil)
        await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: [other]))
        await model.refreshDMCalls()
        await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: [me, other]))
        await model.refreshDMCalls()
        #expect(model.incomingCallChannel == group)
        #expect(model.voice.channel == nil)
    }

    @Test func switchingOnlyAcknowledgesTheIncomingRingAfterConnecting() async throws {
        let (model, service, me, dm, group) = try await fixture()
        defer { model.voice.stop() }
        model.voice.join(guild: 0, channel: dm.id, name: dm.displayName)
        await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: [me]))
        await model.refreshDMCalls()
        await model.answerCall(group.id)
        #expect(model.voice.pendingSwitch?.channel == group.id)
        model.voice.cancelSwitch()
        #expect(model.voice.channel == dm.id)
        #expect(model.incomingCallChannel == group)
        await model.answerCall(group.id)
        model.voice.confirmSwitch()
        for _ in 0..<200 where model.dmCall(channel: group.id)?.isRinging(me) == true {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.voice.channel == group.id)
        #expect(model.dmCall(channel: group.id)?.isRinging(me) == false)
        model.leavePrivateCall(group.id)
        await model.refreshDMCalls()
        #expect(model.incomingCall == nil)
        #expect(await service.rings.isEmpty)
    }

    @Test func endedCallCancelsItsSwitchAndIgnoresStaleBannerActions() async throws {
        let (model, service, me, dm, group) = try await fixture()
        defer { model.voice.stop() }
        model.voice.join(guild: 0, channel: group.id, name: group.displayName)
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [me]))
        await model.refreshDMCalls()
        await model.answerCall(dm.id)
        try #require(model.voice.pendingSwitch?.channel == dm.id)
        await service.mockClearDMCall(channel: dm.id)
        await model.refreshDMCalls()
        #expect(model.voice.pendingSwitch == nil)
        await model.ringCall(dm.id)
        await model.declineCall(dm.id)
        await model.answerCall(dm.id)
        model.joinCall(dm.id)
        #expect(model.isRinging(dm.id))
        #expect(model.voice.pendingSwitch == nil)
        #expect(model.voice.channel == group.id)
    }

    @Test func startingAndLeavingRingsOnlyTheIntendedRecipients() async throws {
        let (model, service, _, dm, group) = try await fixture()
        defer { model.voice.stop() }
        for channel in [dm, group] {
            model.startPrivateCall(channel)
            for _ in 0..<200 where !model.isRinging(channel.id) {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(model.isRinging(channel.id))
            let rings = await service.rings
            #expect(rings.map(\.channel) == [channel.id])
            #expect(rings.first?.recipient == (channel.isGroup ? nil : channel.recipients.first?.id))
            model.leavePrivateCall(channel.id)
            #expect(!model.isRinging(channel.id))
            for _ in 0..<200 {
                if await service.rings.isEmpty { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(await service.rings.isEmpty)
        }
    }

    @Test func outgoingRingEndsWithTheGatewayRingingListOrTheCall() async throws {
        let (model, service, _, dm, _) = try await fixture()
        let other = try #require(dm.recipients.first?.id)
        for end in [DiscordCall(channelID: dm.id), nil] {
            await model.ringCall(dm.id, recipient: other)
            await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [other]))
            await model.refreshDMCalls()
            #expect(model.isRinging(dm.id))
            if let end { await service.mockSetDMCall(end) }
            else { await service.mockClearDMCall(channel: dm.id) }
            await model.refreshDMCalls()
            #expect(!model.isRinging(dm.id))
        }
    }

    @Test func laterStopWinsAndResetDiscardsPendingWrites() async throws {
        let (model, service, _, dm, _) = try await fixture()
        await service.setLatency(.milliseconds(25))
        let ring = Task.immediate { await model.ringCall(dm.id) }
        await model.stopRinging(dm.id)
        await ring.value
        #expect(!model.isRinging(dm.id))
        #expect(await service.rings.isEmpty)
        let pending = Task.immediate { await model.ringCall(dm.id) }
        model.handleSessionReset()
        await pending.value
        #expect(model.ringingChannels.isEmpty)
        #expect(model.ringError == nil)
    }

    @Test func anEndedGatewayRingCannotBeRestoredByItsLateResponse() async throws {
        let (model, service, _, dm, _) = try await fixture()
        let other = try #require(dm.recipients.first?.id)
        await service.setLatency(.milliseconds(100))
        let pending = Task.immediate { await model.ringCall(dm.id, recipient: other) }
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [other]))
        await model.refreshDMCalls()
        await service.mockSetDMCall(DiscordCall(channelID: dm.id))
        await model.refreshDMCalls()
        await pending.value
        #expect(!model.isRinging(dm.id))
        #expect(model.ringError == nil)
    }

    @Test func aLateSoundDownloadCannotRestartRingingAfterTheLastWindowLeaves() throws {
        let first = UUID(), second = UUID()
        var requests = RingtoneRequests()
        requests.update(first, ringing: true)
        let oldLoad = try #require(requests.ticket)
        requests.update(second, ringing: true)
        requests.update(first, ringing: false)
        #expect(requests.ticket == oldLoad)
        requests.update(second, ringing: false)
        #expect(requests.ticket == nil)
        requests.update(first, ringing: true)
        #expect(requests.ticket != nil && requests.ticket != oldLoad)
    }

    @Test func decliningInAnotherWindowSilencesBothBannersImmediately() async throws {
        let (primary, service, me, _, group) = try await fixture()
        defer { primary.voice.stop() }
        let registry = WindowModelRegistry()
        _ = registry.model(for: UUID(), primary: primary, persistsAppearance: false)
        let secondary = registry.model(for: UUID(), primary: primary, persistsAppearance: false)
        await secondary.bootstrap()
        await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: [me]))
        await primary.refreshDMCalls()
        await secondary.refreshDMCalls()
        try #require(primary.incomingCallChannel == group && secondary.incomingCallChannel == group)
        await secondary.declineCall(group.id)
        #expect(primary.incomingCall == nil && secondary.incomingCall == nil)
        await service.mockClearDMCall(channel: group.id)
        await primary.refreshDMCalls()
        await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: [me]))
        await primary.refreshDMCalls()
        #expect(primary.incomingCallChannel == group)
    }

    @Test func retiredWindowCannotPublishOrControlTheSharedCall() async throws {
        let (primary, service, me, dm, group) = try await fixture()
        defer { primary.voice.stop() }
        let registry = WindowModelRegistry()
        _ = registry.model(for: UUID(), primary: primary, persistsAppearance: false)
        let id = UUID()
        let secondary = registry.model(for: id, primary: primary, persistsAppearance: false)
        await secondary.bootstrap()
        primary.voice.join(guild: 0, channel: dm.id, name: dm.displayName)
        await service.mockSetDMCall(DiscordCall(channelID: group.id, ringing: [me]))
        await secondary.refreshDMCalls()
        try #require(secondary.incomingCallChannel == group)
        let ring = Task.immediate { await secondary.ringCall(dm.id) }
        registry.release(id)
        await ring.value
        await secondary.answerCall(group.id)
        secondary.leavePrivateCall(dm.id)
        secondary.startPrivateCall(group)
        await secondary.ringCall(group.id)
        await service.mockClearDMCall(channel: group.id)
        await secondary.refreshDMCalls()
        #expect(secondary.incomingCall == nil)
        #expect(secondary.dmCall(channel: group.id) != nil)
        #expect(secondary.ringingChannels.isEmpty)
        #expect(primary.voice.channel == dm.id)
        #expect(primary.voice.pendingSwitch == nil)
    }

    @Test func disconnectingViaSidebarOrShortcutStopsActiveOutgoingRing() async throws {
        let (model, service, _, dm, _) = try await fixture()
        defer { model.voice.stop() }
        model.startPrivateCall(dm)
        for _ in 0..<200 where !model.isRinging(dm.id) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.isRinging(dm.id))
        model.disconnectVoice()
        #expect(!model.isRinging(dm.id))
        for _ in 0..<200 {
            if await service.rings.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await service.rings.isEmpty)
    }

    @Test func parallelDiscordSoundLoadsFetchOffMainAndDecodeOnMainActor() async throws {
        // Minimal 1-channel, 8 kHz, 16-bit PCM silent WAV (44-byte header + 16 zero bytes).
        var wav = Data("RIFF".utf8)
        let dataSize: UInt32 = 16
        let chunkSize: UInt32 = 36 + dataSize
        withUnsafeBytes(of: chunkSize.littleEndian) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "WAVEfmt ".utf8)
        withUnsafeBytes(of: UInt32(16).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(8_000).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(16_000).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(2).littleEndian) { wav.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { wav.append(contentsOf: $0) }
        wav.append(contentsOf: "data".utf8)
        withUnsafeBytes(of: dataSize.littleEndian) { wav.append(contentsOf: $0) }
        wav.append(Data(count: Int(dataSize)))
        let payload = wav

        actor FetchRecorder {
            var counts: [String: Int] = [:]
            var ranOnMainThread = false
            func record(_ asset: String, onMain: Bool) {
                counts[asset, default: 0] += 1
                if onMain { ranOnMainThread = true }
            }
        }

        DiscordSound.clearLoadedCacheForTesting()
        defer { DiscordSound.clearLoadedCacheForTesting() }

        let recorder = FetchRecorder()
        let onMainThread: @Sendable () -> Bool = { Thread.isMainThread }
        let fetch: @Sendable (String) async -> Data? = { asset in
            await recorder.record(asset, onMain: onMainThread())
            return payload
        }
        @MainActor func loadSucceeded(_ sound: DiscordSound) async -> Bool {
            await sound.load(fetch: fetch) != nil
        }
        let decodedCount = await withTaskGroup(of: Bool.self) { group in
            // Load every sound twice in parallel (simulating prefetch + play overlap).
            for _ in 0..<2 {
                for sound in DiscordSound.allCases {
                    group.addTask { await loadSucceeded(sound) }
                }
            }
            var ok = 0
            for await success in group where success { ok += 1 }
            return ok
        }

        #expect(decodedCount == DiscordSound.allCases.count * 2)
        #expect(await !recorder.ranOnMainThread)
        let counts = await recorder.counts
        #expect(counts.count == DiscordSound.allCases.count)
        for sound in DiscordSound.allCases {
            #expect(counts[sound.asset] == 1)
        }
    }
}
