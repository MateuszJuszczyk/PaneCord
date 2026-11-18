import SwiftUI

/// The action rows a message carries, drawn under its body. A link button opens its url
/// through the app's router; every other control posts a component interaction.
struct MessageComponentsView: View {
    var components: MessageComponents
    var message: Message
    /// Posts one interaction. Nil when the row has no way to send, which leaves the controls
    /// visible but inert.
    var send: (@MainActor (ComponentInteraction) async -> Void)?
    /// Custom ids with a request in flight, so a second press cannot post twice.
    @State private var pending: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(components.rows) { row in
                if let select = row.select {
                    selectControl(select)
                } else {
                    HStack(spacing: 8) {
                        ForEach(Array(row.buttons.enumerated()), id: \.offset) { _, button in
                            buttonControl(button)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func buttonControl(_ button: MessageButton) -> some View {
        if let url = button.url {
            Button { ExternalURLRouter.shared.open(url, labels: [button.title]) } label: { label(button) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(button.disabled)
                .help(button.disabled ? LocalizedString.string("chat.components.disabled") : url.absoluteString)
                .accessibilityLabel(button.title)
        } else {
            Button { press(button) } label: { label(button) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(button.disabled || send == nil || pending.contains(button.customID ?? ""))
                .help(button.disabled ? LocalizedString.string("chat.components.disabled")
                      : (send == nil ? LocalizedString.string("chat.common.notAvailableInThisView") : ""))
                .accessibilityLabel(button.title)
        }
    }

    private func label(_ button: MessageButton) -> some View {
        HStack(spacing: 4) {
            if let emoji = button.emoji { emojiView(emoji) }
            if !button.label.isEmpty { Text(button.label) }
        }
    }

    @ViewBuilder private func emojiView(_ emoji: ComponentEmoji) -> some View {
        if let character = emoji.character {
            Text(character)
        } else if let custom = emoji.custom {
            customEmoji(custom)
        }
    }

    private func customEmoji(_ emoji: CustomEmoji) -> some View {
        let store = EmojiStore.shared
        _ = store.revision
        return Image(nsImage: store.image(emoji, points: 14))
            .resizable()
            .interpolation(.high)
            .frame(width: 14, height: 14)
    }

    @ViewBuilder private func selectControl(_ select: MessageSelect) -> some View {
        if select.options.isEmpty {
            // A user, role, mentionable or channel select resolves its choices from the
            // guild, which this view has no access to.
            Button(select.title) {}
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(true)
                .help(LocalizedString.string("chat.components.selectUnavailable"))
                .accessibilityLabel(select.title)
        } else {
            Menu {
                ForEach(Array(select.options.enumerated()), id: \.offset) { _, option in
                    Button { choose(select, option) } label: { Text(option.label) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(select.title)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                }
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(select.disabled || send == nil || pending.contains(select.customID))
            .help(select.disabled ? LocalizedString.string("chat.components.disabled")
                  : (send == nil ? LocalizedString.string("chat.common.notAvailableInThisView") : select.title))
            .accessibilityLabel(select.title)
        }
    }

    private func press(_ button: MessageButton) {
        guard let interaction = MessageControl.button(button).interaction(message: message) else { return }
        deliver(interaction)
    }

    private func choose(_ select: MessageSelect, _ option: MessageSelectOption) {
        guard let interaction = MessageControl.select(select).interaction(message: message, values: [option.value])
        else { return }
        deliver(interaction)
    }

    private func deliver(_ interaction: ComponentInteraction) {
        guard let send, !pending.contains(interaction.customID) else { return }
        pending.insert(interaction.customID)
        Task {
            await send(interaction)
            pending.remove(interaction.customID)
        }
    }
}
