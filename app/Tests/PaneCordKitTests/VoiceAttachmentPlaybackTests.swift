import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite(.serialized) struct VoiceAttachmentPlaybackTests {
    private let original = URL(string: "https://cdn.discordapp.com/attachments/1/2/voice-message.ogg")!
    private let proxy = URL(string: "https://media.discordapp.net/attachments/1/2/voice-message.ogg")!

    @Test func waveformSeeksClampToTheActualDuration() {
        #expect(VoiceMessageView.seekTime(x: 55, width: 100, duration: 20) == 11)
        #expect(VoiceMessageView.seekTime(x: -10, width: 100, duration: 20) == 0)
        #expect(VoiceMessageView.seekTime(x: 105, width: 100, duration: 20) == 20)
        #expect(VoiceMessageView.seekTime(x: 5, width: 0, duration: 20) == nil)
        #expect(VoiceMessageView.seekTime(x: 5, width: 100, duration: .nan) == nil)
    }

    @Test func sourcePrefersOriginalAndKeepsDiscordMediaPolicy() throws {
        var attachment = voiceAttachment()
        #expect(attachment.kind == .voice)
        let source = try #require(VoiceAttachmentPlayback.Source(attachment: attachment))
        #expect(source.url == original)
        #expect(source.mimeType == "audio/ogg")
        attachment.url = URL(string: "https://example.com/voice-message.ogg")
        attachment.contentType = nil
        let fallback = try #require(VoiceAttachmentPlayback.Source(attachment: attachment))
        #expect(fallback.url == proxy)
        #expect(fallback.mimeType == "audio/ogg")
        attachment.proxyURL = nil
        #expect(VoiceAttachmentPlayback.Source(attachment: attachment) == nil)
    }

    @Test func embedAudioSourcePrefersProxyAndRejectsThirdPartyHosts() throws {
        let mp3 = URL(string: "https://media.discordapp.net/attachments/1/2/song.mp3")!
        let source = try #require(VoiceAttachmentPlayback.Source(embedAudio: EmbedMedia(url: URL(string: "https://example.com/song.mp3"), proxyURL: mp3)))
        #expect(source.url == mp3)
        #expect(source.mimeType == "audio/mpeg")
        // A third-party host is never contacted: no Discord-hosted URL means no player source.
        #expect(VoiceAttachmentPlayback.Source(embedAudio: EmbedMedia(url: URL(string: "https://example.com/song.mp3"))) == nil)
    }

    @Test func playsAndSeeksRealOggOpusThroughAnAccountFileLease() async throws {
        let sample = try #require(Data(base64Encoded: Self.oggOpus, options: .ignoreUnknownCharacters))
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in sample })
        pipeline.beginAccount()
        let voice = VoiceAttachmentPlayback(pipeline: pipeline)
        let next = VoiceAttachmentPlayback(pipeline: pipeline)
        defer { voice.stop(); next.stop(); pipeline.endAccount() }
        let source = try #require(VoiceAttachmentPlayback.Source(attachment: voiceAttachment()))

        voice.toggle(source)
        #expect(voice.phase == .loading)
        try await waitFor { Self.hasPlayed(voice) }
        let duration = try #require(voice.duration)
        #expect(abs(duration - 1.2) < 0.1)

        // AVPlayer can finish the entire 1.2 s clip before the main actor
        // samples it. Replay in that case so we still test a manual pause.
        if voice.phase == .paused { voice.toggle(source) }
        try #require(voice.phase == .playing)
        voice.toggle(source)
        #expect(voice.phase == .paused)
        voice.seek(to: 0.7)
        try await waitFor { abs(voice.position - 0.7) < 0.05 }
        #expect(voice.phase == .paused)

        voice.toggle(source)
        try await waitFor { voice.phase == .paused && voice.position < 0.05 }
        voice.toggle(source)
        try await waitFor { Self.hasPlayed(voice) }

        next.toggle(source)
        #expect(voice.phase == .idle)
        try await waitFor { Self.hasPlayed(next) }
        // Finished, the player no longer ticks, so only the pipeline can end its stale lease.
        try await waitFor { next.phase == .paused }
        pipeline.endAccount()
        try await waitFor { next.phase == .idle }
        #expect(next.duration == nil)
    }

    @Test func unreadableAudioCanBeRetried() async throws {
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in Data([1, 2, 3]) })
        pipeline.beginAccount()
        let voice = VoiceAttachmentPlayback(pipeline: pipeline)
        defer { voice.stop(); pipeline.endAccount() }
        let source = try #require(VoiceAttachmentPlayback.Source(attachment: voiceAttachment()))

        voice.toggle(source)
        try await waitFor { voice.phase == .failed }
        #expect(voice.duration == nil)
        voice.toggle(source)
        #expect(voice.phase == .loading)
        try await waitFor { voice.phase == .failed }
    }

    private func voiceAttachment() -> PaneCordKit.Attachment {
        PaneCordKit.Attachment(id: 2, filename: "voice-message.ogg", width: nil, height: nil, placeholderHue: 0,
                               url: original, proxyURL: proxy, contentType: "audio/ogg; codecs=opus",
                               durationSecs: 1.2, waveform: [0, 40, 100, 40])
    }

    /// Playing past the start, or already finished: a busy main actor in a parallel suite can
    /// hide the whole 1.2 s clip between two samples.
    private static func hasPlayed(_ player: VoiceAttachmentPlayback) -> Bool {
        (player.phase == .playing && player.position > 0.05) || (player.phase == .paused && player.duration != nil)
    }

    private func waitFor(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let clock = ContinuousClock()
        // Only a failing test waits this long; a busy machine can take seconds to start a player.
        let deadline = clock.now + .seconds(30)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    // 1.2 seconds of mono, 48 kHz silence encoded by libopus in an Ogg container.
    private static let oggOpus = """
        T2dnUwACAAAAAAAAAABWYH36AAAAAE9lDRMBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAA
        AAAAAFZgffoBAAAA4gyeAQE8T3B1c1RhZ3MMAAAATGF2ZjYzLjEuMTAwAQAAABwAAABlbmNvZGVy
        PUxhdmM2My4xLjEwMCBsaWJvcHVzT2dnUwAAgLsAAAAAAABWYH36AgAAAJpczlIyAwMDAwMDAwMD
        AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwP4//74//74//74//74//74
        //74//74//74//74//74//74//74//74//74//74//74//74//74//74//74//74//74//74//74
        //74//74//74//74//74//74//74//74//74//74//74//74//74//74//74//74//74//74//74
        //74//74//74//74//74//74//5PZ2dTAAQ44gAAAAAAAFZgffoDAAAAZ3OloAsDAwMDAwMDAwMD
        A/j//vj//vj//vj//vj//vj//vj//vj//vj//vj//vj//g==
        """
}
