import SwiftUI

/// The action rows a message carries, drawn under its body. A link button opens its url
/// through the app's router; every other control posts a component interaction.
struct MessageComponentsView: View {
    @Environment(\.openDiscordLink) private var openDiscordLink
    var components: MessageComponents
    var message: Message
    /// The guild-scoped choices a user, role, mentionable or channel select resolves from.
    var options: MessageSelectOptions = .none
    /// Posts one interaction. Nil when the row has no way to send, which leaves the controls
    /// visible but inert.
    var send: (@MainActor (ComponentInteraction) async -> Void)?
    /// Custom ids with a request in flight, so a second press cannot post twice.
    @State private var pending: Set<String> = []
    /// The select whose multi-choice popover is open, by custom id.
    @State private var picking: String?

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
            Button { ExternalURLRouter.shared.open(url, labels: [button.title], inApp: openDiscordLink) } label: { label(button) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(button.disabled)
                .help(button.disabled ? LocalizedString.string("chat.components.disabled") : url.absoluteString)
                .accessibilityLabel(button.title)
        } else {
            Button { press(button) } label: { label(button) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(button.disabled || send == nil || message.interactionApplicationID == nil || pending.contains(button.customID ?? ""))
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
        let choices = select.options.isEmpty ? (options.options(for: select) ?? []) : select.options
        if choices.isEmpty {
            // A guild-resolved kind with nothing loaded yet, or a kind this build cannot
            // offer choices for.
            Button(select.title) {}
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(true)
                .help(LocalizedString.string("chat.components.selectUnavailable"))
                .accessibilityLabel(select.title)
        } else if select.maxValues > 1 {
            multiSelect(select, choices: choices)
        } else {
            Menu {
                ForEach(Array(choices.enumerated()), id: \.offset) { _, option in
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
            .disabled(select.disabled || send == nil || message.interactionApplicationID == nil || pending.contains(select.customID))
            .help(select.disabled ? LocalizedString.string("chat.components.disabled")
                  : (send == nil ? LocalizedString.string("chat.common.notAvailableInThisView") : select.title))
            .accessibilityLabel(select.title)
        }
    }

    /// A select that accepts more than one value needs a checklist, because a menu closes on
    /// the first pick.
    private func multiSelect(_ select: MessageSelect, choices: [MessageSelectOption]) -> some View {
        Button { picking = select.customID } label: {
            HStack(spacing: 4) {
                Text(select.title)
                Image(systemName: "checklist").font(.system(size: 9, weight: .semibold))
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .disabled(select.disabled || send == nil || message.interactionApplicationID == nil || pending.contains(select.customID))
        .help(select.disabled ? LocalizedString.string("chat.components.disabled")
              : (send == nil ? LocalizedString.string("chat.common.notAvailableInThisView") : select.title))
        .accessibilityLabel(select.title)
        .popover(isPresented: Binding(get: { picking == select.customID },
                                      set: { if !$0 { picking = nil } })) {
            MultiSelectPopover(select: select, choices: choices) { values in
                picking = nil
                guard let interaction = MessageControl.select(select).interaction(message: message, values: values)
                else { return }
                deliver(interaction)
            }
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

/// The checklist a multi-value select opens. The user picks up to `maxValues` choices and
/// confirms, because a menu would close on the first pick.
private struct MultiSelectPopover: View {
    var select: MessageSelect
    var choices: [MessageSelectOption]
    var submit: ([String]) -> Void
    @State private var picked: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(select.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(choices.enumerated()), id: \.offset) { _, option in
                        Toggle(isOn: binding(option)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(option.label)
                                if let description = option.description {
                                    Text(description).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(!picked.contains(option.value) && picked.count >= select.maxValues)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            HStack {
                Text(LocalizedString.string("chat.components.selectedCount", picked.count, select.maxValues))
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button(LocalizedString.string("chat.components.confirm")) {
                    submit(choices.map(\.value).filter(picked.contains))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(picked.count < select.minValues)
            }
        }
        .padding(12)
        .frame(width: 260, alignment: .leading)
    }

    private func binding(_ option: MessageSelectOption) -> Binding<Bool> {
        Binding(get: { picked.contains(option.value) },
                set: { on in
                    if on { picked.insert(option.value) } else { picked.remove(option.value) }
                })
    }
}
