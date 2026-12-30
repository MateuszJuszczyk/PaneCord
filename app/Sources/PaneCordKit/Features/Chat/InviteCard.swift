import SwiftUI

/// Finds invite links in message text, so the row can draw a card for each.
enum InviteLinks {
    static let maximumPerMessage = 3
    private static let pattern = try! NSRegularExpression(
        pattern: #"https?://(?:www\.)?(?:discord\.gg|discord(?:app)?\.com/invite)/[A-Za-z0-9_-]+"#,
        options: [.caseInsensitive])

    /// The distinct invite codes in `content`, in order. Only links the core accepts as an invite
    /// count, so a lookalike host never gets a card.
    static func codes(in content: String) -> [String] {
        guard content.localizedCaseInsensitiveContains("discord") else { return [] }
        let range = NSRange(content.startIndex..., in: content)
        var codes: [String] = []
        for match in pattern.matches(in: content, range: range) {
            guard let r = Range(match.range, in: content), let url = URL(string: String(content[r])),
                  case .invite(let code)? = DeepLink.parse(url), !codes.contains(code) else { continue }
            codes.append(code)
            if codes.count == maximumPerMessage { break }
        }
        return codes
    }
}

/// Resolved invites, shared by every card so a link repeated in the timeline costs one request.
/// A failed lookup is remembered for a short while, so a dead invite is not asked for again on
/// every redraw.
@MainActor
final class InvitePreviewCache {
    private enum Entry {
        case found(InvitePreview)
        case missing(until: Date)
    }
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var inflight: [String: Task<InvitePreview?, Never>] = [:]
    private let capacity: Int
    private let failureTTL: TimeInterval

    init(capacity: Int = 64, failureTTL: TimeInterval = 60) {
        self.capacity = capacity
        self.failureTTL = failureTTL
    }

    func preview(code: String, now: Date = Date(),
                 resolve: @escaping @Sendable (String) async throws -> InvitePreview) async -> InvitePreview? {
        switch entries[code] {
        case .found(let value)?: return value
        case .missing(let until)? where until > now: return nil
        default: break
        }
        if let task = inflight[code] { return await task.value }
        let task = Task<InvitePreview?, Never> { try? await resolve(code) }
        inflight[code] = task
        let value = await task.value
        inflight[code] = nil
        store(value.map(Entry.found) ?? .missing(until: now.addingTimeInterval(failureTTL)), for: code)
        return value
    }

    private func store(_ entry: Entry, for code: String) {
        entries[code] = entry
        order.removeAll { $0 == code }
        order.append(code)
        while order.count > capacity { entries.removeValue(forKey: order.removeFirst()) }
    }
}

/// One invite link drawn as a card: server icon and name, how many are online and how many are
/// members, and a Join button that turns into "Joined". Without actions (the list's measuring
/// host) it stays in its loading state, which has the loaded card's height, and fetches nothing.
struct InviteCard: View {
    var code: String
    var actions: RowActions?
    @State private var preview: InvitePreview?
    @State private var loading = true
    @State private var joining = false
    @State private var joined = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedString.string(loading || preview != nil ? "invite.card.header" : "invite.card.invalid"))
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                .contentTransition(.opacity)
                .paneMotion(value: preview != nil ? "found" : loading ? "loading" : "invalid", duration: 0.15)
            if let preview {
                HStack(spacing: 12) {
                    MediaImage(url: preview.guildIconURL, size: 48, initials: initials(preview.guildName))
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: LayoutMetrics.innerRadius(LayoutMetrics.cardRadius, inset: 12), style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(preview.guildName ?? LocalizedString.string("invite.card.unknownServer"))
                            .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 10) {
                            if let online = preview.presenceCount {
                                Label(LocalizedString.string("invite.card.online", online.formatted()), systemImage: "circle.fill")
                                    .labelStyle(CountLabelStyle(tint: .green))
                            }
                            if let members = preview.memberCount {
                                Label(LocalizedString.string("invite.card.members", members.formatted()), systemImage: "circle.fill")
                                    .labelStyle(CountLabelStyle(tint: .secondary))
                            }
                        }
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    joinButton(preview)
                }
                .transition(.opacity)
                if failed {
                    Text(LocalizedString.string("invite.card.joinFailed")).font(.caption).foregroundStyle(.red)
                        .transition(.opacity)
                }
            } else if loading {
                // Same height as the loaded row (the 48pt icon), so resolving the preview
                // never changes the card's height inside the timeline.
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: LayoutMetrics.innerRadius(LayoutMetrics.cardRadius, inset: 12), style: .continuous)
                        .fill(.primary.opacity(0.08))
                        .frame(width: 48, height: 48)
                    ProgressView().controlSize(.small)
                    Spacer(minLength: 0)
                }
                .frame(height: 48, alignment: .leading)
                .transition(.opacity)
            }
        }
        .padding(12)
        .frame(maxWidth: 420, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: LayoutMetrics.cardRadius, style: .continuous).fill(.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: LayoutMetrics.cardRadius, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .paneMotion(value: preview != nil, duration: 0.15)
        .paneMotion(value: failed, duration: 0.15)
        .accessibilityElement(children: .contain)
        .task(id: code) {
            guard let resolve = actions?.invitePreview else { return }
            loading = true
            preview = await resolve(code)
            loading = false
        }
    }

    @ViewBuilder private func joinButton(_ preview: InvitePreview) -> some View {
        let member = joined || (preview.guildID.map { actions?.isGuildMember($0) ?? false } ?? false)
        Button(LocalizedString.string(member ? "invite.card.joined" : joining ? "invite.card.joining" : "invite.card.join")) {
            guard !member, !joining else { return }
            joining = true
            failed = false
            Task {
                let ok = await actions?.joinInvite?(code) ?? false
                joining = false
                joined = ok
                failed = !ok
            }
        }
        .buttonStyle(.mainAction)
        .controlSize(.regular)
        .disabled(member || joining || actions?.joinInvite == nil)
    }

    private func initials(_ name: String?) -> String {
        String((name ?? "?").split(separator: " ").prefix(2).compactMap(\.first)).uppercased()
    }
}

private struct CountLabelStyle: LabelStyle {
    var tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 6)).foregroundStyle(tint)
            configuration.title
        }
    }
}
