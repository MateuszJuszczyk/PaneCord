import Foundation

/// Adding a friend from whatever the person typed: a user id or a username.
extension AppModel {
    /// What a typed friend target means. A snowflake is at least 15 digits, so a shorter
    /// all-digit string is still a username (usernames may be numeric).
    enum FriendTarget: Equatable {
        case id(Snowflake)
        case username(String)

        init?(_ input: String) {
            var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("@") { text.removeFirst() }
            guard !text.isEmpty else { return nil }
            if text.count >= 15, let id = UInt64(text), id > 0 { self = .id(id) } else { self = .username(text) }
        }
    }

    /// Sends a friend request to the typed id or username. An id keeps the id-based flow;
    /// a username goes through Discord's by-name route and reports through the notice line.
    public func addFriend(_ input: String) async {
        guard let target = FriendTarget(input) else { return }
        switch target {
        case .id(let id):
            await performFriendAction(.add, user: id)
        case .username(let name):
            friendActionNotice = nil
            do {
                try await service.sendFriendRequest(username: name)
                friendActionNotice = LocalizedString.string("friends.requestSent", name)
                await refreshFriends()
            } catch {
                friendActionNotice = ServiceErrorMessage.text(error, fallback: LocalizedString.string("friends.requestFailed", name))
            }
        }
    }
}
