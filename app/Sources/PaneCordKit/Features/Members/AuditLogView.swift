import SwiftUI

/// Guild audit log viewer. Discord pages by entry ID, so a full page offers
/// **Load More** with the last entry ID as the cursor. Each entry shows the action,
/// actor, target and reason, then its per-field change diff and raw options.
struct AuditLogView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var entries: [AuditLogEntry] = []
    @State private var users: [Snowflake: User] = [:]
    @State private var loading = true
    @State private var loadingMore = false
    @State private var error: String?
    @State private var retry = 0

    private static let pageSize = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Audit Log").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView("Loading audit log…").frame(maxWidth: .infinity, alignment: .center)
            } else if entries.isEmpty {
                Text(error ?? "Nothing has been recorded in this server yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(entries) { entry in
                            row(entry)
                        }
                    }
                }
                .frame(height: 320)
                if entries.count % Self.pageSize == 0 {
                    Button(loadingMore ? "Loading…" : "Load More") { loadMore() }
                        .controlSize(.small)
                        .disabled(loadingMore)
                }
            }
            if let error, !entries.isEmpty {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
    }

    private func row(_ entry: AuditLogEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let actor = entry.userID.flatMap({ users[$0] }) {
                AvatarView(user: actor, size: 24)
            } else {
                Image(systemName: "questionmark.circle")
                    .frame(width: 24, height: 24)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.actionName(entry.actionType))
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Text(detail(entry))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let reason = entry.reason, !reason.isEmpty {
                    Text("Reason: \(reason)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if !entry.changes.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(entry.changes.enumerated()), id: \.offset) { _, change in
                            changeRow(change)
                        }
                    }
                }
                if let options = entry.options, !options.isEmpty {
                    Text(options)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            Text(entry.timestamp.formatted(.relative(presentation: .named)))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ entry: AuditLogEntry) -> String {
        let actor = entry.userID.flatMap { users[$0]?.displayName } ?? "Unknown user"
        guard let target = entry.targetID, !target.isEmpty else { return actor }
        if let id = Snowflake(target), let user = users[id] {
            return "\(actor) → \(user.displayName)"
        }
        return "\(actor) → \(target)"
    }

    /// One changed field: the key, the old value struck through in red and the new
    /// value in green. A missing side renders as an em dash.
    private func changeRow(_ change: AuditLogChange) -> some View {
        HStack(spacing: 4) {
            Text(Self.changeLabel(change.key))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(change.oldValue ?? "—")
                .font(.system(size: 10.5))
                .foregroundStyle(change.oldValue == nil ? Color.secondary : Color.red)
                .strikethrough(change.oldValue != nil)
                .lineLimit(1)
            Text("→")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(change.newValue ?? "—")
                .font(.system(size: 10.5))
                .foregroundStyle(change.newValue == nil ? Color.secondary : Color.green)
                .lineLimit(1)
        }
    }

    /// Well-known change keys get a readable label; anything else keeps the raw key.
    static func changeLabel(_ key: String) -> String {
        switch key {
        case "name": "Name"
        case "color": "Color"
        case "permissions": "Permissions"
        case "hoist": "Hoisted"
        case "mentionable": "Mentionable"
        case "topic": "Topic"
        case "nsfw": "NSFW"
        case "bitrate": "Bitrate"
        case "user_limit": "User Limit"
        case "slowmode_seconds": "Slowmode"
        case "$add": "Role Added"
        case "$remove": "Role Removed"
        default: key
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            let page = try await model.service.guildAuditLog(guild: guild, limit: Self.pageSize, before: nil)
            entries = page.entries
            users = Dictionary(page.users.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        } catch {
            if Task.isCancelled { return }
            entries = []
            self.error = ServiceErrorMessage.text(error)
        }
        loading = false
    }

    private func loadMore() {
        guard let last = entries.last?.id, !loadingMore else { return }
        loadingMore = true
        error = nil
        Task {
            do {
                let page = try await model.service.guildAuditLog(guild: guild, limit: Self.pageSize, before: last)
                let known = Set(entries.map(\.id))
                entries += page.entries.filter { !known.contains($0.id) }
                for user in page.users { users[user.id] = user }
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            loadingMore = false
        }
    }

    /// Discord action type numbers are stable; unknown values fall back to the raw number.
    static func actionName(_ actionType: UInt64) -> String {
        switch actionType {
        case 1: "Server Updated"
        case 10: "Channel Created"
        case 11: "Channel Updated"
        case 12: "Channel Deleted"
        case 13: "Channel Overwrite Created"
        case 14: "Channel Overwrite Updated"
        case 15: "Channel Overwrite Deleted"
        case 20: "Member Kicked"
        case 21: "Members Pruned"
        case 22: "Member Banned"
        case 23: "Member Unbanned"
        case 24: "Member Updated"
        case 25: "Member Role Updated"
        case 26: "Member Moved"
        case 27: "Member Disconnected"
        case 28: "Bot Added"
        case 30: "Role Created"
        case 31: "Role Updated"
        case 32: "Role Deleted"
        case 40: "Invite Created"
        case 42: "Invite Deleted"
        case 50: "Webhook Created"
        case 51: "Webhook Updated"
        case 52: "Webhook Deleted"
        case 60: "Emoji Created"
        case 61: "Emoji Updated"
        case 62: "Emoji Deleted"
        case 72: "Message Deleted"
        case 73: "Messages Bulk Deleted"
        case 74: "Message Pinned"
        case 75: "Message Unpinned"
        case 80: "Member Timed Out"
        case 81: "Member Timeout Removed"
        case 82: "Member Voice Moved"
        case 83: "Member Voice Disconnected"
        case 90: "Integration Created"
        case 91: "Integration Updated"
        case 92: "Integration Deleted"
        case 110: "Stage Instance Created"
        case 111: "Stage Instance Updated"
        case 112: "Stage Instance Deleted"
        case 130: "Sticker Created"
        case 131: "Sticker Updated"
        case 132: "Sticker Deleted"
        case 140: "Event Created"
        case 141: "Event Updated"
        case 142: "Event Deleted"
        case 150: "Thread Created"
        case 151: "Thread Updated"
        case 152: "Thread Deleted"
        case 163: "Members Moved"
        case 164: "Members Disconnected"
        case 190: "Scheduled Event Created"
        case 191: "Scheduled Event Updated"
        case 192: "Scheduled Event Deleted"
        default: "Action \(actionType)"
        }
    }
}
