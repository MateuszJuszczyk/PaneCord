import SwiftUI

struct VoiceMessageView: View {
    let attachment: Attachment
    @State private var playback = VoiceAttachmentPlayback()
    @State private var scrubTime: Double?

    private var duration: Double { playback.duration ?? attachment.durationSecs ?? 0 }

    var body: some View {
        let source = VoiceAttachmentPlayback.Source(attachment: attachment)
        let position = scrubTime ?? playback.position

        HStack(spacing: 10) {
            playButton(source)
            VStack(spacing: 2) {
                seekableWaveform(position: position)
                if playback.phase == .failed {
                    Text(LocalizedString.string("chat.attachment.voicePlaybackFailed"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(width: 176)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Self.time(position))
                Text(Self.time(duration))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .accessibilityHidden(true)
        }
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .frame(height: 54)
        .background(Capsule().fill(.primary.opacity(0.06)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LocalizedString.string("chat.attachment.voiceLabel", Self.time(duration)))
        .onDisappear {
            playback.stop()
            scrubTime = nil
        }
    }

    private func playButton(_ source: VoiceAttachmentPlayback.Source?) -> some View {
        let labelKey = switch playback.phase {
        case .idle, .paused: "chat.attachment.playVoice"
        case .loading: "chat.attachment.voiceLoading"
        case .playing: "chat.attachment.voicePause"
        case .failed: "chat.attachment.voiceRetry"
        }
        let label = LocalizedString.string(labelKey)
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
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .handPointer(source != nil && playback.phase != .loading)
        .disabled(source == nil || playback.phase == .loading)
        .help(source == nil ? LocalizedString.string("chat.attachment.voiceUnavailable") : label)
        .accessibilityLabel(label)
    }

    private func seekableWaveform(position: Double) -> some View {
        let duration = playback.duration ?? 0
        return GeometryReader { proxy in
            waveform(progress: duration > 0 ? position / duration : 0)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        scrubTime = Self.seekTime(x: drag.location.x, width: proxy.size.width, duration: duration)
                    }
                    .onEnded { drag in
                        if let time = Self.seekTime(x: drag.location.x, width: proxy.size.width, duration: duration) {
                            playback.seek(to: time)
                        }
                        scrubTime = nil
                    })
        }
        .frame(height: playback.phase == .failed ? 16 : 30)
        .disabled(duration <= 0)
        .focusable(duration > 0)
        .onKeyPress(.leftArrow) {
            guard duration > 0 else { return .ignored }
            playback.seek(to: max(0, playback.position - 5))
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard duration > 0 else { return .ignored }
            playback.seek(to: min(duration, playback.position + 5))
            return .handled
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { position }, set: { playback.seek(to: $0) }),
                   in: 0...max(1, duration)) {
                Text(LocalizedString.string("chat.attachment.voiceSeek"))
            }
            .disabled(duration <= 0)
            .accessibilityValue(Self.time(position))
        }
    }

    static func seekTime(x: CGFloat, width: CGFloat, duration: Double) -> Double? {
        guard width.isFinite, width > 0, x.isFinite, duration.isFinite, duration > 0 else { return nil }
        return max(0, min(1, x / width)) * duration
    }

    private func waveform(progress: Double) -> some View {
        Canvas { context, size in
            let samples = attachment.waveform
            let count = 44
            let step = size.width / CGFloat(count)
            for index in 0..<count {
                let start = index * samples.count / count
                let end = min(samples.count, max(start + 1, (index + 1) * samples.count / count))
                let amplitude = samples[start..<end].max().map { CGFloat($0) / 255 } ?? 0.15
                let height = max(3, size.height * amplitude)
                let rect = CGRect(x: CGFloat(index) * step + 1, y: (size.height - height) / 2,
                                  width: max(1.5, step - 2), height: height)
                let played = Double(index) / Double(count) < progress
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .style(played ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)))
            }
        }
        .accessibilityHidden(true)
    }

    private static func time(_ seconds: Double) -> String {
        let total = max(0, Int(exactly: seconds.rounded(.down)) ?? 0)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}
