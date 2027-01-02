import SwiftUI

/// Wraps a guild id so it can drive a `sheet(item:)`.
struct GuildPreviewTarget: Identifiable, Hashable {
    let id: Snowflake
}

/// Guild discovery: the categories the guild is listed under on the left, the guilds of the
/// selected category on the right. A page that comes back full offers Load More, and the
/// guild's own listing state sits above both columns.
struct DiscoveryBrowserView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var selected: Snowflake?
    @State private var loadingGuilds = false
    @State private var loadingMore = false
    @State private var previewing: GuildPreviewTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.discovery.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.discovery.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            stateLine
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.discovery.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else if categories.isEmpty {
                Text(model.discoveryError ?? LocalizedString.string("members.discovery.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.discoveryError != nil {
                    Button(LocalizedString.string("members.discovery.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    categoryColumn
                    Divider()
                    guildColumn
                }
                .frame(height: 340)
            }
            if let error = model.discoveryError, !categories.isEmpty {
                HStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button(LocalizedString.string("members.discovery.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 640)
        .task(id: retry) { await load() }
        .sheet(item: $previewing) { target in
            GuildPreviewSheet(guild: target.id)
                .environment(model)
        }
    }

    /// The guild's own listing state, read on every open. A guild the core reports no
    /// metadata for reads as not listed.
    private var stateLine: some View {
        let discovery = model.guildDiscoveryByGuild[guild]
        let eligible = model.guildDiscoveryEligibility[guild]
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(LocalizedString.string("members.discovery.thisServer")).font(.system(size: 12.5, weight: .medium))
                badge(discovery?.isListed == true
                      ? LocalizedString.string("members.discovery.listed")
                      : LocalizedString.string("members.discovery.notListed"))
                if let eligible {
                    badge(eligible
                          ? LocalizedString.string("members.discovery.eligible")
                          : LocalizedString.string("members.discovery.notEligible"))
                }
            }
            if let description = discovery?.customBrowseDescription, !description.isEmpty {
                Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if let keywords = discovery?.keywords, !keywords.isEmpty {
                Text(keywords.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var categories: [DiscoveryCategory] { model.discoveryCategoriesByGuild[guild] ?? [] }

    private var categoryColumn: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(categories) { category in
                    Button { select(category.id) } label: {
                        HStack(spacing: 6) {
                            Text(category.name)
                                .font(.system(size: 12.5, weight: selected == category.id ? .semibold : .regular))
                                .lineLimit(1)
                            if category.isPrimary { badge(LocalizedString.string("members.discovery.badgePrimary")) }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(selected == category.id ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plainHand)
                }
            }
        }
        .frame(width: 190)
    }

    private var guilds: [DiscoveryGuild] {
        guard let selected else { return [] }
        return model.discoveryGuildsByCategory[selected] ?? []
    }

    private var guildColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            if selected == nil {
                placeholder(LocalizedString.string("members.discovery.pickCategory"))
            } else if loadingGuilds {
                ProgressView(LocalizedString.string("members.discovery.loadingServers"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else if guilds.isEmpty {
                placeholder(LocalizedString.string("members.discovery.noServers"))
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(guilds) { row($0) }
                    }
                }
                if let selected, model.discoveryHasMore(selected) {
                    Button(loadingMore
                           ? LocalizedString.string("members.discovery.loadingMore")
                           : LocalizedString.string("members.discovery.loadMore")) { loadMore() }
                        .controlSize(.small)
                        .disabled(loadingMore)
                }
            }
        }
        .padding(.leading, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func row(_ guild: DiscoveryGuild) -> some View {
        Button { previewing = GuildPreviewTarget(id: guild.id) } label: {
            HStack(alignment: .top, spacing: 8) {
                Text(guild.initials)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(guild.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        if guild.isVerified { badge(LocalizedString.string("members.discovery.badgeVerified")) }
                        if guild.isPartnered { badge(LocalizedString.string("members.discovery.badgePartnered")) }
                    }
                    if !guild.counts.isEmpty {
                        Text(guild.counts).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let description = guild.description, !description.isEmpty {
                        Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .accessibilityElement(children: .combine)
        .accessibilityHint(LocalizedString.string("members.discovery.previewHint"))
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }

    private func load() async {
        loading = true
        await model.guildDiscovery(for: guild)
        await model.discoveryCategories(guild: guild)
        if Task.isCancelled { return }
        loading = false
        if selected == nil, let first = categories.first { select(first.id) }
    }

    private func select(_ category: Snowflake) {
        selected = category
        loadingGuilds = true
        Task {
            await model.discoveryGuilds(for: category)
            if !Task.isCancelled, selected == category { loadingGuilds = false }
        }
    }

    private func loadMore() {
        guard let selected, !loadingMore else { return }
        loadingMore = true
        Task {
            await model.loadMoreDiscoveryGuilds(for: selected)
            if !Task.isCancelled { loadingMore = false }
        }
    }
}
