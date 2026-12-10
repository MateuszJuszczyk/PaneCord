import SwiftUI

/// The optional extras a profile card loads or opens, gathered so each host passes one value.
struct ProfileCardLoaders {
    var frame: (Snowflake) async -> ProfileFrame?
    var games: ([Snowflake]) async -> [Snowflake: GameInfo]
    /// Opens the server profile editor for the current server; nil where there is none to edit.
    var editServerProfile: (() -> Void)?
    /// A private friend nickname, shown where no server nickname applies.
    var friendNickname: String?
    /// Opens the badge directory.
    var viewBadges: (() -> Void)?
    /// Opens the report sheet for this user; nil for the signed-in account itself.
    var report: (() -> Void)?

    init(frame: @escaping (Snowflake) async -> ProfileFrame?,
         games: @escaping ([Snowflake]) async -> [Snowflake: GameInfo],
         editServerProfile: (() -> Void)? = nil, friendNickname: String? = nil,
         viewBadges: (() -> Void)? = nil, report: (() -> Void)? = nil) {
        self.frame = frame
        self.games = games
        self.editServerProfile = editServerProfile
        self.friendNickname = friendNickname
        self.viewBadges = viewBadges
        self.report = report
    }

    @MainActor init(_ model: AppModel, user: Snowflake) {
        var edit: (() -> Void)?
        if user == model.currentUser?.id, case .guild(let guild) = model.scope {
            edit = { [weak model] in model?.menuRequest = .editServerProfile(guild) }
        }
        var report: (() -> Void)?
        if user != model.currentUser?.id {
            let preview = model.knownUser(user)?.displayName
            report = { [weak model] in
                model?.menuRequest = .report(.user(user), preview: preview)
            }
        }
        self.init(frame: { [weak model] sku in await model?.loadProfileFrame(sku) },
                  games: { [weak model] ids in await model?.loadGames(ids) ?? [:] },
                  editServerProfile: edit, friendNickname: model.friendNickname(for: user),
                  viewBadges: { [weak model] in model?.menuRequest = .badgeDirectory(user) },
                  report: report)
    }
}

/// A one-line note above the profile when something is hidden or did not load.
struct ProfileNoticeStrip: View {
    var symbol: String
    var text: String
    var retry: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let retry {
                Button(LocalizedString.string("profile.retry"), action: retry)
                    .buttonStyle(.link).font(.caption)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.primary.opacity(0.06), in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

/// The game boards of a profile. Rows keep their height before names arrive, so a lookup
/// finishing never moves the content below.
struct ProfileBoardsView: View {
    var boards: [ProfileBoard]
    var load: ([Snowflake]) async -> [Snowflake: GameInfo]
    @State private var games: [Snowflake: GameInfo] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let visible = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(boards.filter { !$0.games.isEmpty }) { board in
                VStack(alignment: .leading, spacing: 6) {
                    Text(board.kind.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(board.games.prefix(Self.visible), id: \.gameID) { entry in
                        row(entry)
                    }
                    if board.games.count > Self.visible {
                        Text(LocalizedString.string("profile.board.more", board.games.count - Self.visible))
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .task(id: boards) {
            let ids = boards.flatMap { $0.games.prefix(Self.visible).map(\.gameID) }
            let loaded = await load(ids)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { games = loaded }
        }
    }

    private func row(_ entry: ProfileBoard.Entry) -> some View {
        let game = games[entry.gameID]
        return HStack(spacing: 8) {
            MediaImage(url: game?.iconURL ?? game?.coverURL, size: 28,
                       initials: game.map { String($0.name.prefix(1)) } ?? "")
                .clipShape(.rect(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(game?.name ?? LocalizedString.string("profile.board.unknownGame", String(entry.gameID)))
                    .font(.callout).lineLimit(1)
                if let comment = entry.comment {
                    Text(comment).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !entry.tags.isEmpty {
                    Text(entry.tags.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
