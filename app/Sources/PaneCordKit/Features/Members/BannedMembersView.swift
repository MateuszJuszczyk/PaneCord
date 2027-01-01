import SwiftUI

/// Guild ban list with per-row unban. Discord pages by user ID, so a full page offers
/// **Load More** with the last user ID as the cursor.
struct BannedMembersView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var bans: [GuildBan] = []
    @State private var loading = true
    @State private var loadingMore = false
    @State private var error: String?
    @State private var retry = 0
    @State private var unbanning: Snowflake?
    @State private var confirming: GuildBan?

    private static let pageSize = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.bans.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.bans.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.bans.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else if bans.isEmpty {
                Text(error ?? LocalizedString.string("members.bans.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(bans) { ban in
                            row(ban)
                        }
                    }
                }
                .frame(height: 300)
                if bans.count % Self.pageSize == 0 {
                    Button(loadingMore
                           ? LocalizedString.string("members.bans.loadingMore")
                           : LocalizedString.string("members.bans.loadMore")) { loadMore() }
                        .controlSize(.small)
                        .disabled(loadingMore)
                }
            }
            if let error, !bans.isEmpty {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 420)
        .task(id: retry) { await load() }
        .confirmationDialog(
            confirming.map { LocalizedString.string("members.bans.unbanTitle", $0.user.displayName) }
                ?? LocalizedString.string("members.bans.unbanTitleFallback"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let ban = confirming {
                Button(LocalizedString.string("members.bans.unban"), role: .destructive) { unban(ban) }
            }
            Button(LocalizedString.string("members.bans.cancel"), role: .cancel) { confirming = nil }
        } message: {
            Text(LocalizedString.string("members.bans.unbanDetail"))
        }
    }

    private func row(_ ban: GuildBan) -> some View {
        HStack(spacing: 8) {
            AvatarView(user: ban.user, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(ban.user.displayName).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                if let reason = ban.reason, !reason.isEmpty {
                    Text(reason).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Button(unbanning == ban.user.id
                   ? LocalizedString.string("members.bans.unbanning")
                   : LocalizedString.string("members.bans.unban")) { confirming = ban }
                .controlSize(.small)
                .disabled(unbanning != nil)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        loading = true
        error = nil
        do {
            bans = try await model.service.guildBans(guild: guild, limit: Self.pageSize, before: nil)
        } catch {
            if Task.isCancelled { return }
            bans = []
            self.error = ServiceErrorMessage.text(error)
        }
        loading = false
    }

    private func loadMore() {
        guard let last = bans.last?.user.id, !loadingMore else { return }
        loadingMore = true
        error = nil
        Task {
            do {
                let page = try await model.service.guildBans(guild: guild, limit: Self.pageSize, before: last)
                let known = Set(bans.map(\.user.id))
                bans += page.filter { !known.contains($0.user.id) }
            } catch {
                if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            }
            loadingMore = false
        }
    }

    private func unban(_ ban: GuildBan) {
        confirming = nil
        unbanning = ban.user.id
        error = nil
        Task {
            if await model.unbanMember(guild: guild, user: ban.user.id) {
                bans.removeAll { $0.user.id == ban.user.id }
            } else {
                error = model.memberLoadError ?? LocalizedString.string("members.bans.unbanFailed")
            }
            unbanning = nil
        }
    }
}
