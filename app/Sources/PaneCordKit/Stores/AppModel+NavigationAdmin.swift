import Foundation

// Role hierarchy, channel layout and forum post moderation. The service calls live in
// `NavigationAdminService`; this file decides what the account may do and keeps the model in
// step with what it asked for.

/// Pure role-hierarchy rules, so they can be tested without a model.
enum RoleHierarchy {
    /// Whether an account in `standing` may moderate a member whose roles rank up to
    /// `targetTop`. The owner may moderate anyone but themselves, and nobody may moderate the
    /// owner. An unknown standing allows it, leaving the call to Discord, which enforces the
    /// same rule.
    static func canModerate(standing: GuildStanding?, me: Snowflake?, target: Snowflake, targetTop: Int) -> Bool {
        guard let me, target != me else { return false }
        guard let standing else { return true }
        if standing.ownerID == me { return true }
        if target == standing.ownerID { return false }
        return standing.highestRole > targetTop
    }

    /// Whether the account may grant or take away a role at `position`: strictly below its own
    /// highest role, unless it owns the server.
    static func canAssign(standing: GuildStanding?, me: Snowflake?, rolePosition: Int) -> Bool {
        guard let standing else { return true }
        if let me, standing.ownerID == me { return true }
        return standing.highestRole > rolePosition
    }
}

extension AppModel {
    /// Whether the account sits above this member in the server's role hierarchy, which Discord
    /// requires for kick, ban, timeout, nickname and role changes. It does not check the
    /// permission itself; `can(_:in:)` does that.
    func canModerate(_ member: Member, in guild: Snowflake) -> Bool {
        let top = member.roles.filter { $0.id != guild }.map(\.position).max() ?? 0
        return RoleHierarchy.canModerate(standing: guildStandings[guild], me: currentUser?.id,
                                         target: member.id, targetTop: top)
    }

    /// Whether the account may hand out or take away one role.
    func canAssign(_ role: Role, in guild: Snowflake) -> Bool {
        RoleHierarchy.canAssign(standing: guildStandings[guild], me: currentUser?.id, rolePosition: role.position)
    }
}

extension AppModel {
    /// Writes a forum's guidelines and defaults.
    func saveForumSettings(_ channel: Channel, _ settings: ForumSettings) async -> Bool {
        guard channel.id != 0, channel.guildID != 0, channel.kind.holdsPosts else { return false }
        do {
            _ = try await service.saveForumSettings(channel: channel.id, settings)
            await refreshProjectedChannels(guild: channel.guildID)
            return true
        } catch {
            loadError = ServiceErrorMessage.text(error)
            return false
        }
    }
}
