import SwiftUI

/// Everything a row needs besides the item itself. Passed by value into NSHostingView rows.
struct RowContext: Equatable {
    var density: Density
    var accent: AccentChoice
    var meID: Snowflake?
    var roleColors: [Snowflake: UInt32]
    var displayNames: [Snowflake: String]

    /// Only these fields change row height.
    var layoutKey: Density { density }
}

@MainActor
final class RowActions {
    var retry: (String) -> Void = { _ in }
    var reply: (Message) -> Void = { _ in }
}

struct MessageRowView: View {
    var item: TimelineItem
    var context: RowContext
    var actions: RowActions?

    var body: some View {
        switch item {
        case .day(let date): DaySeparator(date: date)
        case .message(let message, let groupStart):
            MessageRow(message: message, groupStart: groupStart, context: context, actions: actions)
        }
    }
}

private struct DaySeparator: View {
    var date: Date
    var body: some View {
        HStack(spacing: 10) {
            line
            Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary).fixedSize()
            line
        }
        .padding(.horizontal, LayoutMetrics.columnInset)
        .padding(.top, 24)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
    }
    private var line: some View { Rectangle().fill(.primary.opacity(0.1)).frame(height: 1) }
    private var label: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }
}

private struct MessageRow: View {
    var message: Message
    var groupStart: Bool
    var context: RowContext
    var actions: RowActions?
    @State private var hovering = false

    private var metrics: DensityMetrics { DensityMetrics(context.density) }
    private var nameColor: Color {
        context.roleColors[message.author.id].map { Color(rgb: $0) } ?? .primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if groupStart, let reply = message.reply { ReplyLine(reply: reply, context: context, avatar: metrics.avatar) }
            HStack(alignment: .top, spacing: 12) {
                gutter
                VStack(alignment: .leading, spacing: 4) {
                    if groupStart { header }
                    MessageBody(message: message, context: context, actions: actions)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, LayoutMetrics.columnInset)
        .padding(.trailing, 24)
        .padding(.top, groupStart ? metrics.groupSpacing / 2 : metrics.rowVertical)
        .padding(.bottom, metrics.rowVertical)
        .background {
            if message.mentionsMe {
                Rectangle().fill(Color.yellow.opacity(0.1))
                    .overlay(alignment: .leading) { Rectangle().fill(Color.yellow.opacity(0.8)).frame(width: 2) }
            } else if hovering {
                Rectangle().fill(.primary.opacity(0.035))
            }
        }
        .padding(.top, groupStart ? metrics.groupSpacing / 2 : 0)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var gutter: some View {
        if groupStart {
            AvatarView(user: message.author, size: metrics.avatar)
        } else {
            Text(message.timestamp.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: metrics.avatar, alignment: .trailing)
                .padding(.top, 3)
                .opacity(hovering ? 1 : 0)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(context.displayNames[message.author.id] ?? message.author.displayName)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(nameColor)
            if message.author.isBot {
                Text("APP").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(context.accent.color))
            }
            Text(timestampLabel)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var timestampLabel: String {
        let calendar = Calendar.current
        let time = message.timestamp.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(message.timestamp) { return "Today at \(time)" }
        if calendar.isDateInYesterday(message.timestamp) { return "Yesterday at \(time)" }
        return message.timestamp.formatted(date: .numeric, time: .shortened)
    }
}

private struct ReplyLine: View {
    var reply: ReplyPreview
    var context: RowContext
    var avatar: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            // Curved connector from the avatar column to the replied message.
            ReplySpine()
                .stroke(.primary.opacity(0.25), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: avatar / 2 + 4, height: 12)
                .padding(.leading, avatar / 2)
                .offset(y: 4)
            AvatarView(user: reply.author, size: 16)
            Text("@" + (context.displayNames[reply.author.id] ?? reply.author.displayName))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(context.roleColors[reply.author.id].map { Color(rgb: $0) } ?? .primary)
            Text(reply.excerpt.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.top, 2)
    }
}

private struct ReplySpine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 6))
        path.addQuadCurve(to: CGPoint(x: rect.minX + 6, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

private struct MessageBody: View {
    var message: Message
    var context: RowContext
    var actions: RowActions?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(MessageContentRenderer.segments(for: message, accent: context.accent).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let text):
                    Text("\(Text(text))\(editedSuffix)")
                        .font(.system(size: 14.5))
                        .lineSpacing(DensityMetrics(context.density).lineSpacing)
                        .foregroundStyle(message.delivery == .sending ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .tint(context.accent.color)
                case .code(let language, let body):
                    CodeBlock(language: language, code: body)
                }
            }
            ForEach(message.attachments) { ImagePlaceholder(attachment: $0) }
            if !message.reactions.isEmpty { ReactionsRow(reactions: message.reactions, accent: context.accent.color) }
            if message.delivery == .failed, let nonce = message.nonce {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text("Message failed to send.")
                    Button("Retry") { actions?.retry(nonce) }.buttonStyle(.link)
                }
                .font(.system(size: 12))
                .foregroundStyle(.red)
            }
        }
    }

    private var editedSuffix: Text {
        message.editedAt == nil ? Text("") : Text(" (edited)").font(.system(size: 10.5)).foregroundStyle(.tertiary)
    }
}

private struct CodeBlock: View {
    var language: String
    var code: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty {
                Text(language.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, 8)
            }
            Text(code)
                .font(.system(size: 12.5, design: .monospaced))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .frame(maxWidth: 620, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.05)))
        .hairline(cornerRadius: 10)
    }
}

private struct ImagePlaceholder: View {
    var attachment: Attachment
    var body: some View {
        let size = fittedSize
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color(hue: attachment.placeholderHue, saturation: 0.45, brightness: 0.95),
                                              Color(hue: (attachment.placeholderHue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.7)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "photo")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(attachment.filename)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(.black.opacity(0.28)))
                .padding(8)
        }
        .frame(width: size.width, height: size.height)
        .accessibilityLabel("Image \(attachment.filename)")
    }
    private var fittedSize: CGSize {
        let w = CGFloat(attachment.width ?? 400), h = CGFloat(attachment.height ?? 300)
        let scale = min(380 / w, 260 / h, 1)
        return CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
    }
}

private struct ReactionsRow: View {
    var reactions: [Reaction]
    var accent: Color
    var body: some View {
        HStack(spacing: 4) {
            ForEach(reactions, id: \.emoji) { reaction in
                HStack(spacing: 4) {
                    Text(reaction.emoji).font(.system(size: 13))
                    Text("\(reaction.count)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(reaction.me ? accent : .secondary)
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(Capsule().fill(reaction.me ? accent.opacity(0.16) : Color.primary.opacity(0.06)))
                .overlay(Capsule().strokeBorder(reaction.me ? accent.opacity(0.7) : .clear, lineWidth: 1))
                .accessibilityLabel("\(reaction.emoji) \(reaction.count)")
            }
        }
        .padding(.top, 2)
    }
}
