import SwiftUI

/// The soundboard grid in the connected-voice panel: Discord's default sounds followed by
/// the guild's own. A sound the guild lost stays visible and is disabled.
struct SoundboardPicker: View {
    @Environment(AppModel.self) private var model
    var guild: Snowflake
    var channel: Snowflake
    @State private var loading = true
    @State private var preview = SoundboardPreviewPlayer()

    private var sounds: [SoundboardSound] {
        model.defaultSoundboardSounds + (model.soundboardSoundsByGuild[guild] ?? [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(LocalizedString.string("voice.soundboard.title")).font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 0)
                if loading { ProgressView().controlSize(.mini) }
            }
            if sounds.isEmpty {
                Text(LocalizedString.string(loading ? "members.soundboard.loading" : "voice.soundboard.empty"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 4)], spacing: 4) {
                    ForEach(sounds) { sound in
                        button(sound)
                    }
                }
            }
            if preview.phase == .failed {
                Text(LocalizedString.string("members.soundboard.previewFailed"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.soundboardError {
                Text(error).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: guild) {
            loading = true
            await model.loadSoundboard(guild: guild)
            loading = false
        }
        .onChange(of: model.voice.outputBlocked) { _, blocked in if blocked { preview.stop() } }
        .onChange(of: model.voice.channel) { preview.stop() }
        .onDisappear { preview.stop() }
    }

    private func button(_ sound: SoundboardSound) -> some View {
        Button {
            preview.play(sound, muted: model.voice.outputBlocked)
            Task { await model.playSoundboardSound(channel, sound: sound.id) }
        } label: {
            VStack(spacing: 1) {
                if let emoji = sound.emojiName {
                    Text(emoji).font(.system(size: 15))
                } else {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Text(sound.name).font(.system(size: 10)).lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topTrailing) {
            if preview.phase(of: sound.id) == .loading { ProgressView().controlSize(.mini) }
        }
        .overlay {
            if preview.phase(of: sound.id) == .failed {
                RoundedRectangle(cornerRadius: 6).strokeBorder(.red)
            }
        }
        .disabled(!sound.available)
        .opacity(sound.available ? 1 : 0.45)
        .help(LocalizedString.string(sound.available ? "voice.soundboard.play" : "common.unavailableNamed", sound.name))
        .accessibilityLabel(LocalizedString.string("voice.soundboard.play", sound.name))
    }
}
