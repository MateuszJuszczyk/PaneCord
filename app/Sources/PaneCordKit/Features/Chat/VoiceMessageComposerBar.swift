import AppKit
import SwiftUI

/// Inline composer bar shown while recording, encoding, previewing, or recovering from
/// a voice-message microphone error.
struct VoiceMessageComposerBar: View {
    var recorder: VoiceMessageRecorder
    var accent: Color
    var accentForeground: Color
    var canSend: Bool
    var onSend: (VoiceMessageRecording) -> Void

    var body: some View {
        HStack(spacing: 10) {
            switch recorder.state {
            case .idle:
                EmptyView()
            case .requestingPermission:
                ProgressView().controlSize(.small)
                Text(LocalizedString.string("chat.voiceMessage.requestingPermission"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                cancelButton
            case .recording:
                recordingContent
            case .encoding:
                ProgressView().controlSize(.small)
                Text(LocalizedString.string("chat.voiceMessage.preparing"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                cancelButton
            case .preview(let recording):
                previewContent(recording)
            case .permissionDenied:
                Image(systemName: "mic.slash.fill")
                    .foregroundStyle(.red)
                Text(LocalizedString.string("chat.voiceMessage.permissionDenied"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button(LocalizedString.string("chat.voiceMessage.openSettings")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
                dismissButton
            case .failed(let message):
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                dismissButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: LayoutMetrics.bottomBarHeight)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: LayoutMetrics.bottomBarHeight / 2))
    }

    private var recordingContent: some View {
        Group {
            Circle()
                .fill(Color.red)
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            liveWaveform
                .frame(maxWidth: .infinity, maxHeight: 26)
            Text("\(VoiceMessageRecorder.formatTime(recorder.elapsedSeconds)) / \(VoiceMessageRecorder.formatTime(recorder.maxDuration))")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            cancelButton
            Button {
                recorder.stopAndPreparePreview()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.red))
            }
            .buttonStyle(.plainHand)
            .help(LocalizedString.string("chat.voiceMessage.stop"))
            .accessibilityLabel(LocalizedString.string("chat.voiceMessage.stop"))
        }
    }

    private func previewContent(_ recording: VoiceMessageRecording) -> some View {
        let progress = recording.durationSecs > 0 ? recorder.previewPosition / recording.durationSecs : 0
        return Group {
            Button {
                recorder.togglePreviewPlayback()
            } label: {
                Image(systemName: recorder.isPreviewPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.secondary.opacity(0.65)))
            }
            .buttonStyle(.plainHand)
            .help(LocalizedString.string(recorder.isPreviewPlaying ? "chat.voiceMessage.pause" : "chat.voiceMessage.play"))
            .accessibilityLabel(LocalizedString.string(recorder.isPreviewPlaying ? "chat.voiceMessage.pause" : "chat.voiceMessage.play"))

            staticWaveform(samples: recording.waveform, progress: progress)
                .frame(maxWidth: .infinity, maxHeight: 26)
                .accessibilityLabel(LocalizedString.string("chat.voiceMessage.previewLabel", VoiceMessageRecorder.formatTime(recording.durationSecs)))

            VStack(alignment: .trailing, spacing: 1) {
                Text(VoiceMessageRecorder.formatTime(recorder.isPreviewPlaying ? recorder.previewPosition : recording.durationSecs))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                if recorder.reachedMaxDuration {
                    Text(LocalizedString.string("chat.voiceMessage.maxDurationReached"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .fixedSize()

            cancelButton

            Button {
                if let consumed = recorder.consumeForSend() {
                    onSend(consumed)
                }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(accentForeground)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(accent))
            }
            .buttonStyle(.plainHand)
            .disabled(!canSend)
            .help(LocalizedString.string("chat.voiceMessage.send"))
            .accessibilityLabel(LocalizedString.string("chat.voiceMessage.send"))
        }
    }

    private var cancelButton: some View {
        Button {
            recorder.cancel()
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plainHand)
        .help(LocalizedString.string("chat.voiceMessage.cancel"))
        .accessibilityLabel(LocalizedString.string("chat.voiceMessage.cancel"))
    }

    private var dismissButton: some View {
        Button(LocalizedString.string("chat.voiceMessage.dismiss")) {
            recorder.cancel()
        }
        .controlSize(.small)
    }

    private var liveWaveform: some View {
        Canvas { context, size in
            let levels = recorder.liveLevels
            let barCount = VoiceMessageRecorder.maxLiveBars
            let step = size.width / CGFloat(barCount)
            let offset = max(0, barCount - levels.count)
            for index in 0..<barCount {
                let amplitude: CGFloat = index >= offset ? levels[index - offset] : 0.08
                let height = max(3, size.height * amplitude)
                let rect = CGRect(
                    x: CGFloat(index) * step + 1,
                    y: (size.height - height) / 2,
                    width: max(1.5, step - 2),
                    height: height
                )
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 1.5),
                    with: .color(index >= offset ? Color.red.opacity(0.85) : Color.secondary.opacity(0.25))
                )
            }
        }
        .accessibilityLabel(LocalizedString.string("chat.voiceMessage.recording"))
    }

    private func staticWaveform(samples: [UInt8], progress: Double) -> some View {
        Canvas { context, size in
            let count = 44
            let step = size.width / CGFloat(count)
            for index in 0..<count {
                let start = index * samples.count / count
                let end = min(samples.count, max(start + 1, (index + 1) * samples.count / count))
                let amplitude = samples.isEmpty
                    ? 0.15
                    : (samples[start..<end].max().map { CGFloat($0) / 255.0 } ?? 0.15)
                let height = max(3, size.height * amplitude)
                let rect = CGRect(
                    x: CGFloat(index) * step + 1,
                    y: (size.height - height) / 2,
                    width: max(1.5, step - 2),
                    height: height
                )
                let played = Double(index) / Double(count) < progress
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 1.5),
                    with: .style(played ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary))
                )
            }
        }
        .accessibilityHidden(true)
    }
}
