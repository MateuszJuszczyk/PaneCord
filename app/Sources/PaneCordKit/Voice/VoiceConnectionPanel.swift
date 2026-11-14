import SwiftUI

struct VoiceConnectionPanel: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let voice = model.voice
        if voice.isActive || voice.error != nil {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.isActive ? voice.channelName : "Voice disconnected")
                            .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text(status(voice.phase)).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if voice.isActive {
                        Button { voice.stop() } label: { Image(systemName: "phone.down.fill") }
                            .buttonStyle(.borderless).help("Disconnect from voice")
                            .accessibilityLabel("Disconnect from voice")
                    }
                }
                if let error = voice.error {
                    Text(error).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .accessibilityElement(children: .contain)
        }
    }
    private func status(_ phase: String) -> String {
        switch phase {
        case "ready", "connected": "Voice connected"
        case "permission": "Waiting for microphone permission"
        case "idle": "Disconnected"
        default: "Connecting…"
        }
    }
}
