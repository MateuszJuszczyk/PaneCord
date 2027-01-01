import SwiftUI

/// Inline player for the audio file of an `audio` embed (a direct link to an audio file).
/// Shares `VoiceAttachmentPlayback` with voice messages, so only one clip plays at a time.
struct EmbedAudioPlayer: View {
    let source: VoiceAttachmentPlayback.Source?
    @State private var playback = VoiceAttachmentPlayback()
    @State private var scrubTime: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let duration = playback.duration ?? 0
        let position = scrubTime ?? playback.position
        HStack(spacing: 10) {
            playButton
            VStack(alignment: .leading, spacing: 2) {
                Slider(value: Binding(get: { position }, set: { scrubTime = $0 }),
                       in: 0...max(1, duration)) { editing in
                    if !editing, let time = scrubTime {
                        playback.seek(to: time)
                        scrubTime = nil
                    }
                }
                .controlSize(.small)
                .disabled(duration <= 0)
                .accessibilityLabel(LocalizedString.string("chat.embed.audio.seek"))
                .accessibilityValue(Self.time(position))
                if playback.phase == .failed {
                    Text(LocalizedString.string("chat.embed.audio.failed"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .transition(.opacity)
                }
            }
            Text("\(Self.time(position)) / \(Self.time(duration))")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .accessibilityHidden(true)
        }
        // The row keeps one height whatever the phase, so loading → playing → failed never shifts the card.
        .frame(height: 34)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: playback.phase)
        .onDisappear {
            playback.stop()
            scrubTime = nil
        }
    }

    private var playButton: some View {
        let key = switch playback.phase {
        case .idle, .paused: "chat.embed.audio.play"
        case .loading: "chat.attachment.voiceLoading"
        case .playing: "chat.embed.audio.pause"
        case .failed: "chat.attachment.voiceRetry"
        }
        let label = LocalizedString.string(key)
        let symbol = switch playback.phase {
        case .playing: "pause.fill"
        case .failed: "arrow.clockwise"
        default: "play.fill"
        }
        return Button {
            if let source { playback.toggle(source) }
        } label: {
            ZStack {
                Circle().fill(Color.secondary.opacity(0.6))
                if playback.phase == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .handPointer(source != nil && playback.phase != .loading)
        .disabled(source == nil || playback.phase == .loading)
        .help(source == nil ? LocalizedString.string("chat.embed.audio.unavailable") : label)
        .accessibilityLabel(label)
    }

    private static func time(_ seconds: Double) -> String {
        let total = max(0, Int(exactly: seconds.rounded(.down)) ?? 0)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}
