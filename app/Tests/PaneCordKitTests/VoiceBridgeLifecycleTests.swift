import AVFoundation
import Foundation
import PaneCordCore
import Synchronization
import Testing
@testable import PaneCordKit

@MainActor @Test(arguments: [false, true])
func firstJoinAfterImmediateSwitchKeepsLocalControls(deafen: Bool) async throws {
    let gateway = WindowGateway()
    let core = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: gateway, ws: gateway)
    let controller = VoiceController(service: CoreDiscordClient(client: core), permission: { true },
                                     makeAudio: { _ in preconditionFailure("No voice endpoint in this test") })
    gateway.deliver(#"{"op":10,"d":{"heartbeat_interval":41250}}"#)
    gateway.deliver(#"{"op":0,"s":1,"t":"READY","d":{"session_id":"fixture","user":{"id":"1","username":"u"},"guilds":[{"id":"2","name":"local","owner_id":"9","roles":[{"id":"2","permissions":"36701184"}],"members":[{"user_id":"1","roles":[]}],"channels":[{"id":"3","type":2,"name":"one","permission_overwrites":[]},{"id":"4","type":2,"name":"two","permission_overwrites":[]}]}]}}"#)
    try core.start(token: "fixture")
    let deadline = ContinuousClock.now + .seconds(60)
    let watchdog = Task {
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        await core.shutdown(logout: false)
    }
    defer { watchdog.cancel() }
    do {
        while let batch = await core.nextChanges() {
            if batch.changes.contains(where: { if case .connection(.connected) = $0 { return true }; return false }) { break }
        }
        controller.join(guild: 2, channel: 3, name: "one")
        while gateway.joins.isEmpty && .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(gateway.joins.first?.0 == "3")
        // There is deliberately no actor turn between mute and the channel switch.
        controller.setControls(muted: !deafen, deafened: deafen)
        controller.join(guild: 2, channel: 4, name: "two")
        while !gateway.joins.contains(where: { $0.0 == "4" }) && .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let join = try #require(gateway.joins.first { $0.0 == "4" })
        #expect(join.1 == !deafen)
        #expect(join.2 == deafen)
        #expect(core.voiceSnapshot().muted == !deafen)
        #expect(core.voiceSnapshot().deafened == deafen)
    } catch {
        controller.stop()
        await core.shutdown(logout: false)
        throw error
    }
    controller.stop()
    await core.shutdown(logout: false)
}

/// The real capture converter and UniFFI boundary. The local Gateway never
/// supplies a voice endpoint, so no UDP or microphone access is possible.
@MainActor @Test func convertedAudioAndPendingReceiversAreBoundToOneRustCall() async throws {
    let gateway = WindowGateway()
    let core = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: gateway, ws: gateway)
    gateway.deliver(#"{"op":10,"d":{"heartbeat_interval":41250}}"#)
    gateway.deliver(#"{"op":0,"s":1,"t":"READY","d":{"session_id":"fixture","user":{"id":"1","username":"u"},"guilds":[{"id":"2","name":"local","owner_id":"9","roles":[{"id":"2","permissions":"36701184"}],"members":[{"user_id":"1","roles":[]}],"channels":[{"id":"3","type":2,"name":"one","permission_overwrites":[]},{"id":"4","type":2,"name":"two","permission_overwrites":[]}]}]}}"#)
    try core.start(token: "fixture")
    let deadline = Task {
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
        await core.shutdown(logout: false)
    }
    defer { deadline.cancel() }
    do {
        while let batch = await core.nextChanges() {
            if batch.changes.contains(where: { if case .connection(.connected) = $0 { return true }; return false }) { break }
        }
        try core.joinVoice(guild: 2, channel: 3)
        let old = core.voiceSnapshot().generation
        let reading = Task { await core.receiveVoicePcmPerUser(generation: old) }
        var frames: [[Int16]] = []
        for rate in [44_100, 48_000] {
            for channels in [1, 2] {
                let samples = Mutex<[[Int16]]>([])
                let input = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: UInt32(channels)))
                let output = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true))
                let size = AVAudioFrameCount(rate / 50)
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: size))
                buffer.frameLength = size
                for index in 0..<channels {
                    let channel = try #require(buffer.floatChannelData?[index])
                    channel.update(repeating: 0.125, count: Int(size))
                }
                let gate = VoiceCaptureGate()
                let interval = try #require(gate.openInterval)
                let converter = try #require(CaptureProcessor(inputFormat: input, outputFormat: output, gate: gate) { frame in
                    samples.withLock { $0.append(frame) }
                })
                let queue = DispatchQueue(label: "PaneCord.CaptureBridge")
                let engine = VoiceAudioEngine(captureQueue: queue) { _ in }
                for tick in 0..<51 where tick != 17 {
                    engine.accept(buffer, interval: interval, generation: 0, processor: converter)
                    queue.sync {}
                }
                let converted = samples.withLock { $0 }
                try #require((49...50).contains(converted.count))
                try #require(converted.allSatisfy { $0.count == 1_920 && $0.contains { $0 != 0 } })
                // In local CI the driver's offline test decodes these exact
                // frames, without opening a network connection or an input device.
                if let path = ProcessInfo.processInfo.environment["PANECORD_TEST_PCM_DIR"] {
                    let output = URL(fileURLWithPath: path).appendingPathComponent("\(rate)-\(channels).pcm")
                    let pcm = converted.flatMap { $0 }.map { $0.littleEndian }
                    try pcm.withUnsafeBytes { try Data($0).write(to: output, options: .withoutOverwriting) }
                }
                frames += converted
            }
        }
        func rejection(_ frame: [Int16]) throws -> String {
            do {
                try core.submitVoicePcm(generation: old, samples: frame)
                return "accepted"
            } catch CoreError.InvalidState(let detail) {
                return detail
            }
        }
        for frame in frames {
            #expect(try rejection(frame) == "Voice session is not ready")
        }
        #expect(try rejection(Array(frames[0].dropLast())) == "Expected 1920 interleaved PCM samples")
        // The moderator flags arrive via the actual Gateway reader. No voice
        // endpoint is supplied, so acceptance past the gate means "not ready".
        let adapter = CoreDiscordClient(client: core)
        gateway.deliver(#"{"op":0,"s":2,"t":"VOICE_STATE_UPDATE","d":{"guild_id":"2","channel_id":"3","user_id":"1","session_id":"local","mute":true,"deaf":false,"suppress":false}}"#)
        for _ in 0..<200 where !core.voiceSnapshot().serverInputBlocked {
            try await Task.sleep(for: .milliseconds(5))
        }
        let restricted = await adapter.voiceState()
        try #require(restricted.serverInputBlocked && !restricted.serverOutputBlocked)
        #expect(!restricted.muted && !restricted.deafened)
        #expect(try rejection(frames[0]) == "Voice session is inactive or muted")
        gateway.deliver(#"{"op":0,"s":3,"t":"VOICE_STATE_UPDATE","d":{"guild_id":"2","channel_id":"3","user_id":"1","session_id":"local","mute":false,"deaf":true}}"#)
        for _ in 0..<200 where !core.voiceSnapshot().serverOutputBlocked {
            try await Task.sleep(for: .milliseconds(5))
        }
        let deafened = await adapter.voiceState()
        try #require(deafened.serverInputBlocked && deafened.serverOutputBlocked)
        try core.joinVoice(guild: 2, channel: 4)
        #expect(!core.voiceSnapshot().serverInputBlocked && !core.voiceSnapshot().serverOutputBlocked)
        #expect(core.voiceSnapshot().generation != old)
        #expect(await reading.value.isEmpty)
        #expect(await core.receiveVoiceScreenPcmWait(generation: old, watchSerial: 1, timeoutMs: 25).isEmpty)
        for frame in frames {
            #expect(try rejection(frame) == "Voice session is inactive or muted")
        }
        try await core.leaveVoice()
        #expect(core.voiceSnapshot().channel == nil)
    } catch {
        await core.shutdown(logout: false)
        throw error
    }
    await core.shutdown(logout: false)
}

/// The Gateway sends role, membership and overwrite updates without sending
/// VOICE_STATE_UPDATE. Observe the actual Swift adapter and outgoing opcode 4.
@MainActor @Test func guildPermissionsFenceAnActiveVoiceLegThroughRust() async throws {
    let gateway = WindowGateway()
    let core = PaneClient(config: ClientConfig(locale: "en", cacheDir: ""), http: gateway, ws: gateway)
    let adapter = CoreDiscordClient(client: core)
    let controller = VoiceController(service: adapter, permission: { true },
                                     makeAudio: { _ in preconditionFailure("No voice endpoint in this test") })
    gateway.deliver(#"{"op":10,"d":{"heartbeat_interval":41250}}"#)
    gateway.deliver(#"{"op":0,"s":1,"t":"READY","d":{"session_id":"fixture","user":{"id":"1","username":"u"},"guilds":[{"id":"2","properties":{"name":"local","owner_id":"8"},"roles":[{"id":"2","permissions":"1049600"},{"id":"9","permissions":"35652096"}],"channels":[{"id":"3","type":2,"name":"one","permission_overwrites":[]}]}],"merged_members":[[{"user_id":"1","roles":["9"]}]]}}"#)
    try core.start(token: "fixture")
    let deadline = ContinuousClock.now + .seconds(20)
    let watchdog = Task {
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        await core.shutdown(logout: false)
    }
    defer { watchdog.cancel() }
    func waitFor(_ predicate: () -> Bool) async throws {
        while !predicate() && .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(predicate())
    }
    do {
        while let batch = await core.nextChanges() {
            if batch.changes.contains(where: { if case .connection(.connected) = $0 { return true }; return false }) { break }
        }
        try #require(await adapter.voiceAccess(guild: 2, channel: 3) == .allowed)
        controller.join(guild: 2, channel: 3, name: "test")
        try await waitFor { gateway.joins.count == 1 }
        let generation = core.voiceSnapshot().generation
        let previous = try #require(core.voiceSnapshot().videoGrant)
        #expect(adapter.canPublishVideo(generation: generation, videoGrant: previous))
        let frame = [Int16](repeating: 1, count: 1920)
        gateway.deliver(#"{"op":0,"s":2,"t":"GUILD_ROLE_UPDATE","d":{"guild_id":"2","role":{"id":"9","permissions":"2097152"}}}"#)
        try await waitFor { controller.channelAccess == .pushToTalk }
        #expect(core.voiceSnapshot().videoGrant == nil)
        #expect(!adapter.canPublishVideo(generation: generation, videoGrant: previous))
        #expect(throws: CoreError.self) {
            try core.setVoiceCamera(generation: generation, videoGrant: previous, enabled: true)
        }
        #expect(throws: CoreError.self) {
            try core.startVoiceScreen(generation: generation, watchUser: nil, videoGrant: previous)
        }
        func rejection(ptt: Bool) async throws -> String {
            do {
                try await adapter.submitVoiceInput(generation: generation, samples: frame, focusedPushToTalk: ptt)
                return "accepted"
            } catch CoreError.InvalidState(let detail) {
                return detail
            }
        }
        #expect(try await rejection(ptt: false) == "Voice session is inactive or muted")
        #expect(try await rejection(ptt: true) == "Voice session is not ready")
        gateway.deliver(#"{"op":0,"s":3,"t":"GUILD_MEMBER_UPDATE","d":{"guild_id":"2","user":{"id":"1"},"roles":[]}}"#)
        try await waitFor { controller.channelAccess == .listenOnly && gateway.joins.last?.1 == true }
        #expect(try await rejection(ptt: true) == "Voice session is inactive or muted")
        #expect(controller.serverInputBlocked && !controller.serverOutputBlocked)
        gateway.deliver(#"{"op":0,"s":4,"t":"CHANNEL_UPDATE","d":{"guild_id":"2","id":"3","permission_overwrites":[{"type":1,"id":"1","allow":"0","deny":"1048576"}]}}"#)
        try await waitFor { !controller.isActive && gateway.leaves == 1 }
        #expect(controller.failedChannel == 3 && controller.error != nil)
        #expect(core.voiceSnapshot().generation != generation)
        let count = gateway.joins.count
        gateway.deliver(#"{"op":0,"s":5,"t":"CHANNEL_UPDATE","d":{"guild_id":"2","id":"3","permission_overwrites":[]}}"#)
        try await waitFor { core.voiceAccess(guild: 2, channel: 3) == .listenOnly }
        #expect(gateway.joins.count == count && !controller.isActive)
        let listener = VoiceController(service: adapter, permission: {
            Issue.record("Playback-only requested microphone access")
            return false
        }, makeAudio: { _ in preconditionFailure("No voice endpoint in this test") })
        defer { listener.stop() }
        listener.join(guild: 2, channel: 3, name: "listener")
        try await waitFor { gateway.joins.count > count }
        #expect(gateway.joins[count].1)
        #expect(core.voiceSnapshot().access == .listenOnly)
    } catch {
        controller.stop()
        await core.shutdown(logout: false)
        throw error
    }
    controller.stop()
    await core.shutdown(logout: false)
}
