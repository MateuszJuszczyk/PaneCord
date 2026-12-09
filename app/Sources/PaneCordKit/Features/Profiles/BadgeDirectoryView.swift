import SwiftUI

/// Every badge on a profile with what it means. The account's own directory also lists the
/// badges it can still earn, with every tier and the progress toward the next one.
struct BadgeDirectoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let user: Snowflake

    @State private var state: LoadState = .loading
    @State private var attempt = 0

    private enum LoadState: Equatable {
        case loading, loaded([UserBadge]), failed(String)
    }

    private var isOwn: Bool { user == model.currentUser?.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("badges.directory.title")).font(.headline)
            ZStack {
                switch state {
                case .loading:
                    ProgressView()
                case .failed(let message):
                    ContentUnavailableView {
                        Label(LocalizedString.string("badges.directory.failed"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button(LocalizedString.string("common.retry")) { attempt += 1 }
                    }
                case .loaded(let badges) where badges.isEmpty:
                    ContentUnavailableView(LocalizedString.string("badges.directory.empty"), systemImage: "rosette")
                case .loaded(let badges):
                    List(badges) { badge in BadgeDirectoryRow(badge: badge, isOwn: isOwn) }
                        .listStyle(.inset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            HStack {
                Spacer()
                Button(LocalizedString.string("common.done")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440, height: 460)
        .task(id: attempt) { await load() }
    }

    private func load() async {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { state = .loading }
        let next: LoadState
        do {
            next = .loaded(Self.directory(try await model.badgeCatalog(user), isOwn: isOwn))
        } catch {
            next = .failed(ServiceErrorMessage.text(error))
        }
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { state = next }
    }

    /// Earned badges first, in catalog order, then what is still to earn. Someone else's
    /// directory only shows what they earned and did not hide.
    nonisolated static func directory(_ catalog: [UserBadge], isOwn: Bool) -> [UserBadge] {
        let earned = catalog.filter { $0.owned && (isOwn || !$0.hidden) }
        guard isOwn else { return earned }
        return earned + catalog.filter { !$0.owned && $0.isEarnable }
    }
}

private struct BadgeDirectoryRow: View {
    var badge: UserBadge
    var isOwn: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            art(badge.iconURL, initial: badge.title, size: 40)
                .saturation(badge.owned ? 1 : 0)
                .opacity(badge.owned ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(badge.title).font(.callout.weight(.semibold))
                    if let rarity = badge.rarity {
                        Text(rarity.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let description = badge.description {
                    Text(description).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let info = badge.infoLabel {
                    Text(info).font(.caption).foregroundStyle(.secondary)
                }
                Text(status).font(.caption2).foregroundStyle(.tertiary)
                if isOwn, let progress = badge.progress {
                    ProgressView(value: progress.fraction)
                        .accessibilityLabel(progress.label ?? badge.title)
                    if let label = progress.label {
                        Text(label).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if !badge.tiers.isEmpty { tiers }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var status: String {
        guard badge.owned else { return LocalizedString.string("badges.directory.notEarned") }
        guard let date = badge.obtainedAt else { return LocalizedString.string("badges.directory.earned") }
        return LocalizedString.string("badges.directory.earnedOn",
                                      date.formatted(date: .abbreviated, time: .omitted))
    }

    /// The levels of a tiered badge, with the current one ringed.
    private var tiers: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(badge.tiers) { tier in
                    let current = tier.key == badge.currentTier
                    art(tier.iconURL, initial: tier.name ?? tier.key, size: 24)
                        .padding(2)
                        .overlay { if current { Circle().strokeBorder(.tint, lineWidth: 1.5) } }
                        .help([tier.name, tier.milestone].compactMap(\.self).joined(separator: " — "))
                        .accessibilityElement()
                        .accessibilityLabel([tier.name ?? tier.key, tier.milestone]
                            .compactMap(\.self).joined(separator: ", "))
                        .accessibilityAddTraits(current ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.automatic)
    }

    @ViewBuilder private func art(_ url: URL?, initial: String, size: CGFloat) -> some View {
        Group {
            if let url {
                MediaImage(url: url, size: size, initials: String(initial.prefix(1)))
            } else {
                Text(String(initial.prefix(1)).uppercased())
                    .font(.system(size: size * 0.4, weight: .bold))
                    .frame(width: size, height: size)
                    .background(Circle().fill(.secondary.opacity(0.2)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
