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
    @State private var filter = AuditLogFilter()

    private static let pageSize = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.audit.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.audit.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            filterRow
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.audit.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else if entries.isEmpty {
                Text(error ?? LocalizedString.string("members.audit.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(entries) { entry in
                            row(entry)
                        }
                    }
                }
                .frame(height: 320)
                if entries.count % Self.pageSize == 0 {
                    Button(loadingMore
                           ? LocalizedString.string("members.audit.loadingMore")
                           : LocalizedString.string("members.audit.loadMore")) { loadMore() }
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
        .onChange(of: filter) { _, _ in Task { await load() } }
    }

    /// Actor and action filters. Both are server-side, so changing one reloads the first
    /// page rather than narrowing what is already on screen.
    private var filterRow: some View {
        HStack(spacing: 8) {
            Menu {
                Button(LocalizedString.string("members.audit.filter.anyActor")) {
                    filter.userID = nil
                }
                Divider()
                ForEach(actors, id: \.id) { user in
                    Button(user.displayName) { filter.userID = user.id }
                }
            } label: {
                Text(filter.userID.flatMap { id in actors.first { $0.id == id }?.displayName }
                     ?? LocalizedString.string("members.audit.filter.anyActor"))
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel(LocalizedString.string("members.audit.filter.actor"))

            Menu {
                Button(LocalizedString.string("members.audit.filter.anyAction")) {
                    filter.actionType = nil
                }
                Divider()
                ForEach(Self.filterableActions, id: \.self) { action in
                    Button(Self.actionName(action)) { filter.actionType = action }
                }
            } label: {
                Text(filter.actionType.map(Self.actionName)
                     ?? LocalizedString.string("members.audit.filter.anyAction"))
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .frame(maxWidth: 170)
            .accessibilityLabel(LocalizedString.string("members.audit.filter.action"))

            if !filter.isEmpty {
                Button(LocalizedString.string("members.audit.filter.clear")) { filter = AuditLogFilter() }
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    /// The actors the log has reported, so the menu offers people who actually appear.
    private var actors: [User] {
        users.values.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// The action types the viewer can name, so the menu never offers a raw number.
    static let filterableActions: [UInt64] = [
        1, 10, 11, 12, 13, 14, 15, 20, 21, 22, 23, 24, 25, 26, 27, 28, 30, 31, 32,
        40, 41, 42, 50, 51, 52, 60, 61, 62, 72, 73, 74, 75, 80, 81, 82, 83, 84, 85,
    ]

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
                    Text(LocalizedString.string("members.audit.reason", reason))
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
        let actor = entry.userID.flatMap { users[$0]?.displayName }
            ?? LocalizedString.string("members.audit.unknownUser")
        guard let target = entry.targetID, !target.isEmpty else { return actor }
        if let id = Snowflake(target), let user = users[id] {
            return LocalizedString.string("members.audit.actorTarget", actor, user.displayName)
        }
        return LocalizedString.string("members.audit.actorTarget", actor, target)
    }

    /// One changed field: the key, the old value struck through in red and the new
    /// value in green. A missing side renders as an em dash.
    private func changeRow(_ change: AuditLogChange) -> some View {
        HStack(spacing: 4) {
            Text(Self.changeLabel(change.key))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(Self.shown(change.oldValue, key: change.key) ?? LocalizedString.string("members.audit.missingValue"))
                .font(.system(size: 10.5))
                .foregroundStyle(change.oldValue == nil ? Color.secondary : Color.red)
                .strikethrough(change.oldValue != nil)
                .lineLimit(1)
            Text(LocalizedString.string("members.audit.changeArrow"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(Self.shown(change.newValue, key: change.key) ?? LocalizedString.string("members.audit.missingValue"))
                .font(.system(size: 10.5))
                .foregroundStyle(change.newValue == nil ? Color.secondary : Color.green)
                .lineLimit(1)
        }
    }

    /// Discord sends a colour as a plain number, and zero for none.
    static func shown(_ value: String?, key: String) -> String? {
        guard key == "color", let value, let number = UInt32(value) else { return value }
        return number == 0 ? nil : String(format: "#%06X", number)
    }

    /// Well-known change keys get a readable label; anything else keeps the raw key.
    static func changeLabel(_ key: String) -> String {
        switch key {
        case "name": LocalizedString.string("members.audit.change.name")
        case "color": LocalizedString.string("members.audit.change.color")
        case "permissions": LocalizedString.string("members.audit.change.permissions")
        case "hoist": LocalizedString.string("members.audit.change.hoist")
        case "mentionable": LocalizedString.string("members.audit.change.mentionable")
        case "topic": LocalizedString.string("members.audit.change.topic")
        case "nsfw": LocalizedString.string("members.audit.change.nsfw")
        case "bitrate": LocalizedString.string("members.audit.change.bitrate")
        case "user_limit": LocalizedString.string("members.audit.change.userLimit")
        case "slowmode_seconds": LocalizedString.string("members.audit.change.slowmode")
        case "$add": LocalizedString.string("members.audit.change.roleAdded")
        case "$remove": LocalizedString.string("members.audit.change.roleRemoved")
        default: key
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            let page = try await model.service.guildAuditLog(guild: guild, limit: Self.pageSize, filter: filter)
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
                let page = try await model.service.guildAuditLog(
                    guild: guild, limit: Self.pageSize, filter: filter.paging(before: last))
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
        case 1: LocalizedString.string("members.audit.action.serverUpdated")
        case 10: LocalizedString.string("members.audit.action.channelCreated")
        case 11: LocalizedString.string("members.audit.action.channelUpdated")
        case 12: LocalizedString.string("members.audit.action.channelDeleted")
        case 13: LocalizedString.string("members.audit.action.channelOverwriteCreated")
        case 14: LocalizedString.string("members.audit.action.channelOverwriteUpdated")
        case 15: LocalizedString.string("members.audit.action.channelOverwriteDeleted")
        case 20: LocalizedString.string("members.audit.action.memberKicked")
        case 21: LocalizedString.string("members.audit.action.membersPruned")
        case 22: LocalizedString.string("members.audit.action.memberBanned")
        case 23: LocalizedString.string("members.audit.action.memberUnbanned")
        case 24: LocalizedString.string("members.audit.action.memberUpdated")
        case 25: LocalizedString.string("members.audit.action.memberRoleUpdated")
        case 26: LocalizedString.string("members.audit.action.memberMoved")
        case 27: LocalizedString.string("members.audit.action.memberDisconnected")
        case 28: LocalizedString.string("members.audit.action.botAdded")
        case 30: LocalizedString.string("members.audit.action.roleCreated")
        case 31: LocalizedString.string("members.audit.action.roleUpdated")
        case 32: LocalizedString.string("members.audit.action.roleDeleted")
        case 40: LocalizedString.string("members.audit.action.inviteCreated")
        case 42: LocalizedString.string("members.audit.action.inviteDeleted")
        case 50: LocalizedString.string("members.audit.action.webhookCreated")
        case 51: LocalizedString.string("members.audit.action.webhookUpdated")
        case 52: LocalizedString.string("members.audit.action.webhookDeleted")
        case 60: LocalizedString.string("members.audit.action.emojiCreated")
        case 61: LocalizedString.string("members.audit.action.emojiUpdated")
        case 62: LocalizedString.string("members.audit.action.emojiDeleted")
        case 72: LocalizedString.string("members.audit.action.messageDeleted")
        case 73: LocalizedString.string("members.audit.action.messagesBulkDeleted")
        case 74: LocalizedString.string("members.audit.action.messagePinned")
        case 75: LocalizedString.string("members.audit.action.messageUnpinned")
        case 80: LocalizedString.string("members.audit.action.memberTimedOut")
        case 81: LocalizedString.string("members.audit.action.memberTimeoutRemoved")
        case 82: LocalizedString.string("members.audit.action.memberVoiceMoved")
        case 83: LocalizedString.string("members.audit.action.memberVoiceDisconnected")
        case 90: LocalizedString.string("members.audit.action.integrationCreated")
        case 91: LocalizedString.string("members.audit.action.integrationUpdated")
        case 92: LocalizedString.string("members.audit.action.integrationDeleted")
        case 110: LocalizedString.string("members.audit.action.stageInstanceCreated")
        case 111: LocalizedString.string("members.audit.action.stageInstanceUpdated")
        case 112: LocalizedString.string("members.audit.action.stageInstanceDeleted")
        case 130: LocalizedString.string("members.audit.action.stickerCreated")
        case 131: LocalizedString.string("members.audit.action.stickerUpdated")
        case 132: LocalizedString.string("members.audit.action.stickerDeleted")
        case 140: LocalizedString.string("members.audit.action.eventCreated")
        case 141: LocalizedString.string("members.audit.action.eventUpdated")
        case 142: LocalizedString.string("members.audit.action.eventDeleted")
        case 150: LocalizedString.string("members.audit.action.threadCreated")
        case 151: LocalizedString.string("members.audit.action.threadUpdated")
        case 152: LocalizedString.string("members.audit.action.threadDeleted")
        case 163: LocalizedString.string("members.audit.action.membersMoved")
        case 164: LocalizedString.string("members.audit.action.membersDisconnected")
        case 190: LocalizedString.string("members.audit.action.scheduledEventCreated")
        case 191: LocalizedString.string("members.audit.action.scheduledEventUpdated")
        case 192: LocalizedString.string("members.audit.action.scheduledEventDeleted")
        default: LocalizedString.string("members.audit.action.unknown", actionType)
        }
    }
}
