import Foundation

/// One page of the people behind a reaction, and whether another page follows.
///
/// Discord's reaction-user route pages by `after` — the last user id of the page just read —
/// and answers at most `limit` users. A page shorter than the limit is the last one, so the
/// popover can stop offering "Load more" without an extra request.
public struct ReactionUserPage: Equatable, Sendable {
    public var users: [User]
    public var hasMore: Bool
    /// The cursor for the next page: the last user id of this one, or nil when it is empty.
    public var nextAfter: Snowflake?

    public init(users: [User] = [], hasMore: Bool = false, nextAfter: Snowflake? = nil) {
        self.users = users
        self.hasMore = hasMore
        self.nextAfter = nextAfter
    }

    public static let pageSize = 100

    /// Reads one fetched page. A full page means another may follow; a short one is the end.
    public static func page(_ fetched: [User], limit: Int = pageSize) -> ReactionUserPage {
        ReactionUserPage(users: fetched,
                         hasMore: fetched.count >= limit,
                         nextAfter: fetched.last?.id)
    }

    /// Appends a page to what the popover already shows, dropping a user it already has.
    /// Discord can repeat a user across pages when the reaction changes mid-read, and a
    /// duplicate id would break the list's identity.
    public static func append(_ page: ReactionUserPage, to existing: [User]) -> [User] {
        var seen = Set(existing.map(\.id))
        var merged = existing
        for user in page.users where seen.insert(user.id).inserted {
            merged.append(user)
        }
        return merged
    }
}
