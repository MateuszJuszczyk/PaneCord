import SwiftUI

/// Discord's dynamic timestamp: `<t:unix:style>`, rendered in each reader's own time zone.
enum DiscordTimestampStyle: String, CaseIterable, Identifiable, Sendable {
    case shortTime = "t", longTime = "T", shortDate = "d", longDate = "D"
    case shortDateTime = "f", longDateTime = "F", relative = "R"

    var id: String { rawValue }

    /// The token that goes into the message.
    func token(for date: Date) -> String { "<t:\(Int(date.timeIntervalSince1970.rounded(.down))):\(rawValue)>" }

    /// How a reader would see it, in the interface language and the current time zone. `now` only matters
    /// to the relative style.
    func preview(for date: Date, now: Date = Date(), locale: Locale = LocalizedString.locale, timeZone: TimeZone = .current) -> String {
        if self == .relative {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.unitsStyle = .full
            return formatter.localizedString(for: date, relativeTo: now)
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        switch self {
        case .shortTime: formatter.timeStyle = .short; formatter.dateStyle = .none
        case .longTime: formatter.timeStyle = .medium; formatter.dateStyle = .none
        case .shortDate: formatter.timeStyle = .none; formatter.dateStyle = .short
        case .longDate: formatter.timeStyle = .none; formatter.dateStyle = .long
        case .shortDateTime: formatter.timeStyle = .short; formatter.dateStyle = .long
        case .longDateTime: formatter.timeStyle = .short; formatter.dateStyle = .full
        case .relative: break
        }
        return formatter.string(from: date)
    }

    var titleKey: String {
        switch self {
        case .shortTime: "timestamp.style.shortTime"
        case .longTime: "timestamp.style.longTime"
        case .shortDate: "timestamp.style.shortDate"
        case .longDate: "timestamp.style.longDate"
        case .shortDateTime: "timestamp.style.shortDateTime"
        case .longDateTime: "timestamp.style.longDateTime"
        case .relative: "timestamp.style.relative"
        }
    }
}

/// A sheet that builds a `<t:…>` token: pick a date and time, choose a style, see how it reads.
struct TimestampPickerView: View {
    var onInsert: (String) -> Void
    var onCancel: () -> Void
    @State private var date = Date()
    @State private var style = DiscordTimestampStyle.shortDateTime

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(LocalizedString.string("timestamp.title")).font(.headline)
            DatePicker(LocalizedString.string("timestamp.dateLabel"), selection: $date, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.field)
            // The preview of every style is live, so choosing one is reading, not guessing.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: 2) {
                    ForEach(DiscordTimestampStyle.allCases) { item in
                        Button { style = item } label: {
                            HStack {
                                Text(item.preview(for: date, now: context.date)).lineLimit(1).monospacedDigit().minimumScaleFactor(0.85).layoutPriority(1)
                                Spacer(minLength: 12)
                                Text(LocalizedString.string(item.titleKey)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(style == item ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plainHand)
                        .accessibilityAddTraits(style == item ? .isSelected : [])
                    }
                }
            }
            HStack {
                Text(style.token(for: date)).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                Button(LocalizedString.string("chat.common.cancel"), action: onCancel).keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("timestamp.insert")) { onInsert(style.token(for: date)) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 430)
    }
}
