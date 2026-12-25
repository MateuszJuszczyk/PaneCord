import Foundation
import Testing
@testable import PaneCordKit

@MainActor private final class FakeOutput: SoundboardPreviewOutput {
    private(set) var stopped = false
    func stop() { stopped = true }
}

@MainActor private final class Outputs {
    struct Started {
        let mimeType: String
        let volume: Float
        let output: FakeOutput
        let finished: @MainActor (Bool) -> Void
    }
    private(set) var started: [Started] = []

    func player(_ pipeline: MediaPipeline) -> SoundboardPreviewPlayer {
        SoundboardPreviewPlayer(pipeline: pipeline) { _, mimeType, volume, _, finished in
            let output = FakeOutput()
            self.started.append(Started(mimeType: mimeType, volume: volume, output: output, finished: finished))
            return output
        }
    }
}

@MainActor @Suite(.serialized) struct SoundboardPreviewTests {
    private let sound = SoundboardSound(id: 7, guildID: 5, name: "Horn", volume: 0.5)
    private let other = SoundboardSound(id: 8, guildID: 5, name: "Bell", volume: 1)

    private func pipeline(_ bytes: Data?) -> MediaPipeline {
        let pipeline = MediaPipeline(diskCache: false, downloader: { url, _ in
            url.path.hasPrefix("/soundboard-sounds/") ? bytes : nil
        })
        pipeline.beginAccount()
        return pipeline
    }

    private func settings(_ outputVolume: Double) -> VoiceDeviceSettings {
        var settings = VoiceDeviceSettings()
        settings.outputVolume = outputVolume
        return settings
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    @Test func playsAtTheClipVolumeAndReturnsToIdle() async throws {
        let outputs = Outputs()
        let player = outputs.player(pipeline(Data("OggS-clip".utf8)))
        player.play(sound, muted: false, settings: settings(0.8))
        #expect(player.phase(of: sound.id) == .loading)
        try await waitFor { player.phase == .playing }
        let started = try #require(outputs.started.first)
        #expect(started.mimeType == "audio/ogg")
        #expect(abs(started.volume - 0.4) < 0.001)
        started.finished(false)
        #expect(player.phase(of: sound.id) == .idle)
        #expect(started.output.stopped)
    }

    @Test func mutedPreviewStaysSilent() async throws {
        let outputs = Outputs()
        let player = outputs.player(pipeline(Data("ID3".utf8)))
        player.play(sound, muted: true, settings: settings(1))
        #expect(player.phase(of: sound.id) == .idle)
        try await Task.sleep(for: .milliseconds(50))
        #expect(outputs.started.isEmpty)
    }

    @Test func stopAndAnotherPlayerReleaseTheOutput() async throws {
        let outputs = Outputs()
        let pipeline = pipeline(Data("ID3".utf8))
        let first = outputs.player(pipeline), second = outputs.player(pipeline)
        first.play(sound, muted: false, settings: settings(1))
        try await waitFor { first.phase == .playing }
        #expect(outputs.started[0].mimeType == "audio/mpeg")
        second.play(other, muted: false, settings: settings(1))
        #expect(first.phase == .idle)
        #expect(outputs.started[0].output.stopped)
        try await waitFor { second.phase == .playing }
        second.toggle(other, muted: false)
        #expect(second.phase == .idle)
        #expect(outputs.started[1].output.stopped)
    }

    @Test func failuresAreShownOnTheSoundThatFailed() async throws {
        let outputs = Outputs()
        let missing = outputs.player(pipeline(nil))
        missing.play(sound, muted: false, settings: settings(1))
        try await waitFor { missing.phase(of: sound.id) == .failed }
        #expect(missing.phase(of: other.id) == .idle)

        let broken = outputs.player(pipeline(Data("junk".utf8)))
        broken.play(sound, muted: false, settings: settings(1))
        try await waitFor { broken.phase == .playing }
        outputs.started[0].finished(true)
        #expect(broken.phase(of: sound.id) == .failed)
    }

    @Test func aReplacedClipCannotEndItsReplay() async throws {
        let outputs = Outputs()
        let player = outputs.player(pipeline(Data("ID3".utf8)))
        player.play(sound, muted: false, settings: settings(1))
        try await waitFor { player.phase == .playing }
        player.play(sound, muted: false, settings: settings(1))
        try await waitFor { outputs.started.count == 2 }
        outputs.started[0].finished(true)
        #expect(player.phase(of: sound.id) == .playing)
    }

    @Test func endingTheAccountStopsThePreview() async throws {
        let outputs = Outputs()
        let pipeline = pipeline(Data("ID3".utf8))
        let player = outputs.player(pipeline)
        player.play(sound, muted: false, settings: settings(1))
        try await waitFor { player.phase == .playing }
        pipeline.endAccount()
        try await waitFor { player.phase == .idle }
        #expect(outputs.started[0].output.stopped)
    }
}
