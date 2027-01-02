import SwiftUI

/// The emoji bursts this client offers. Discord's own picker is a grid of every emoji; a
/// short fixed row keeps the panel one line tall, which is what the connected panel has room
/// for.
enum VoiceEffectPalette {
    static let emoji = ["🎉", "👏", "😂", "❤️", "🔥", "👍"]

    /// Discord picks one of five burst variants; cycling them keeps repeated sends distinct.
    static func animationID(for index: Int) -> UInt32 { UInt32(index % 5) }
}

/// Sends one emoji burst into the voice channel this account sits in.
struct VoiceEffectPicker: View {
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        Menu {
            ForEach(Array(VoiceEffectPalette.emoji.enumerated()), id: \.offset) { index, emoji in
                Button(emoji) {
                    Task {
                        await model.sendVoiceChannelEffect(
                            emoji, animationID: VoiceEffectPalette.animationID(for: index))
                    }
                }
            }
        } label: {
            Image(systemName: "face.smiling")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.primary.opacity(hovering ? 0.16 : 0.10))
                )
        }
        .menuIndicator(.hidden)
        // A borderless menu draws only the symbol, in the accent, and drops the button around it.
        .menuStyle(.button)
        .buttonStyle(.plain).handPointer()
        .fixedSize()
        .onHover { hovering = $0 }
        .help(LocalizedString.string("voice.effect.send"))
        .accessibilityLabel(LocalizedString.string("voice.effect.send"))
    }
}

/// One burst, drawn once and then gone. The view animates itself on appear; the caller
/// removes it after the animation, so nothing here owns a timer.
struct VoiceEffectBurst: View {
    let effect: VoiceChannelEffect
    let sender: String
    @State private var progress: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(effect.display)
            .font(.system(size: 40))
            .scaleEffect(1 + progress * 0.7)
            .opacity(1 - progress)
            .offset(y: -progress * 28)
            .allowsHitTesting(false)
            .onAppear {
                // With Reduce Motion the burst simply appears and fades with the
                // overlay's own removal, instead of flying and scaling.
                if reduceMotion {
                    progress = 1
                } else {
                    withAnimation(.easeOut(duration: 1.4)) { progress = 1 }
                }
            }
            .accessibilityElement()
            .accessibilityLabel(LocalizedString.string("voice.effect.sentBy", sender, effect.display))
    }
}

/// Draws the newest burst for one channel and forgets it once the animation has run. A burst
/// is keyed on its own id, so two bursts in a row restart the animation instead of merging.
struct VoiceEffectOverlay: View {
    let channel: Snowflake
    @Environment(AppModel.self) private var model
    @State private var shown: VoiceChannelEffect?

    var body: some View {
        ZStack {
            if let shown {
                VoiceEffectBurst(effect: shown, sender: sender(shown.userID))
                    .id(shown.id)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.trailing, 12)
        .onChange(of: model.voiceChannelEffects[channel]?.id, initial: true) { _, _ in
            guard let effect = model.voiceChannelEffects[channel] else { return }
            shown = effect
            Task {
                try? await Task.sleep(for: .milliseconds(1_500))
                if shown?.id == effect.id { shown = nil }
            }
        }
    }

    private func sender(_ user: Snowflake) -> String {
        model.member(user)?.displayName ?? model.knownUser(user)?.displayName ?? String(user)
    }
}
