import SwiftUI

/// The card under a thread's starter message: its name, how many messages it holds and when it
/// last moved. The whole card opens the thread.
struct ThreadCard: View {
    var info: ThreadCardInfo
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: info.archived ? "lock" : "number.square")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: 420, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .handPointer()
        .accessibilityLabel(LocalizedString.string("thread.card.label", info.name))
        .accessibilityHint(LocalizedString.string("thread.card.hint"))
    }

    /// "12 messages · 3 hr. ago". Either part is left out when the service did not say.
    private var detail: String? {
        var parts: [String] = []
        if let count = info.messageCount {
            parts.append(LocalizedString.string(count == 1 ? "thread.card.messageOne" : "thread.card.messages", count.localized))
        }
        if let last = info.lastActivity { parts.append(Self.relative(last)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = LocalizedString.locale
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
