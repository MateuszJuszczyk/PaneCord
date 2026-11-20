import SwiftUI

/// Set or clear the line a voice channel shows under its name. Discord caps it at 500
/// characters and allows newlines, so the field grows instead of scrolling sideways.
struct VoiceStatusSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var channel: Channel
    @State private var text = ""
    @State private var saving = false
    @State private var error: String?

    /// Discord's ceiling, counted in characters rather than bytes.
    static let limit = 500

    init(channel: Channel) {
        self.channel = channel
        _text = State(initialValue: channel.voiceStatus ?? "")
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var overLimit: Bool {
        text.count > Self.limit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("sidebar.voiceStatus.title", channel.name))
                .font(.headline)
            Text(LocalizedString.string("sidebar.voiceStatus.help"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(LocalizedString.string("sidebar.voiceStatus.placeholder"), text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .onChange(of: text) { _, value in
                    // Truncating beats refusing the keystroke: the counter explains what happened.
                    if value.count > Self.limit { text = String(value.prefix(Self.limit)) }
                }
            HStack {
                Text(LocalizedString.string("sidebar.voiceStatus.counter", text.count, Self.limit))
                    .font(.caption)
                    .foregroundStyle(overLimit ? .red : .secondary)
                Spacer()
            }
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(LocalizedString.string("sidebar.voiceStatus.clear")) {
                    save(nil)
                }
                .disabled(saving || channel.voiceStatus == nil)
                Spacer()
                Button(LocalizedString.string("sidebar.common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(saving ? LocalizedString.string("sidebar.voiceStatus.saving")
                        : LocalizedString.string("sidebar.voiceStatus.save")) {
                    save(trimmed.isEmpty ? nil : trimmed)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saving || overLimit)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func save(_ status: String?) {
        saving = true
        error = nil
        Task {
            let applied = await model.setVoiceChannelStatus(channel, status: status)
            saving = false
            if applied {
                dismiss()
            } else {
                error = model.voiceStatusError ?? LocalizedString.string("sidebar.voiceStatus.failed")
            }
        }
    }
}
