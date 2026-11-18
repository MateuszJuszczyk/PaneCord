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
                if voice.isActive {
                    if voice.participants.isEmpty {
                        Text("No one else is here").font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        ForEach(voice.participants) { participant in
                            HStack(spacing: 4) {
                                Text(name(participant.user)).font(.system(size: 11)).lineLimit(1)
                                    .overlay { if participant.speaking { speakingRing } }
                                Spacer(minLength: 0)
                                if participant.speakingSoundboard {
                                    flag("music.note", "Playing a soundboard sound", accent: true)
                                }
                                if participant.suppressed { flag("speaker.zzz.fill", "Suppressed") }
                                if participant.muted { flag("mic.slash.fill", "Server muted") }
                                if participant.deafened { flag("speaker.slash.fill", "Server deafened") }
                                if participant.selfMuted { flag("mic.slash", "Muted") }
                                if participant.selfDeafened { flag("speaker.slash", "Deafened") }
                            }
                        }
                    }
                    if let channel = voice.channel, let guild = model.guild(owningChannel: channel) {
                        SoundboardPicker(guild: guild, channel: channel)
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
    private func name(_ user: Snowflake) -> String {
        model.member(user)?.displayName ?? model.knownUser(user)?.displayName ?? String(user)
    }
    /// The speaking ring is drawn outside the name's bounds, so a row keeps its height as people
    /// start and stop talking.
    private var speakingRing: some View {
        Capsule().strokeBorder(Color.accentColor, lineWidth: 1).padding(-3)
            .accessibilityElement().accessibilityLabel("Speaking")
    }
    private func flag(_ symbol: String, _ label: String, accent: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 10))
            .foregroundStyle(accent ? Color.accentColor : Color.secondary)
            .help(label).accessibilityLabel(label)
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
