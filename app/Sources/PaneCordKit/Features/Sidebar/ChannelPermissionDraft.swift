import Foundation

/// The headings of the channel permission editor, and which permissions Discord applies to
/// each kind of channel. Server-wide permissions such as kick or ban are in no group, because
/// a channel cannot grant them.
enum ChannelPermissionGroup: CaseIterable, Hashable {
    case general, text, voice

    var title: String {
        switch self {
        case .general: LocalizedString.string("sidebar.permissions.groupGeneral")
        case .text: LocalizedString.string("sidebar.permissions.groupText")
        case .voice: LocalizedString.string("sidebar.permissions.groupVoice")
        }
    }

    func flags(for kind: ChannelKind) -> [PermissionFlag] {
        switch self {
        case .general:
            return [.viewChannel, .manageChannels, .manageRoles, .createInvite]
        case .text:
            // Voice and stage channels have a text chat of their own.
            return [.sendMessages, .embedLinks, .attachFiles, .addReactions, .readMessageHistory, .manageMessages]
        case .voice:
            switch kind {
            case .voice, .category: return [.connect, .speak, .muteMembers, .deafenMembers, .moveMembers]
            case .stage: return [.connect, .muteMembers, .moveMembers]
            case .text, .announcement, .forum, .media: return []
            }
        }
    }

    /// The groups with at least one permission for `kind`, in display order. A voice or stage
    /// channel lists its own permissions before those of its text chat.
    static func groups(for kind: ChannelKind) -> [(group: ChannelPermissionGroup, flags: [PermissionFlag])] {
        let order: [ChannelPermissionGroup] = kind == .voice || kind == .stage ? [.general, .voice, .text] : allCases
        return order.map { ($0, $0.flags(for: kind)) }.filter { !$0.flags.isEmpty }
    }
}

/// The working copy behind the channel permission editor. Edits to every role and member stay
/// here until they are saved together, so switching between them loses nothing.
struct ChannelPermissionDraft: Equatable {
    enum Change: Equatable, Sendable {
        case set(PermissionOverwrite)
        case delete(Snowflake)

        var target: Snowflake {
            switch self {
            case .set(let overwrite): overwrite.target
            case .delete(let target): target
            }
        }

        func send(to service: any DiscordClientService, channel: Snowflake) async throws {
            switch self {
            case .set(let overwrite):
                try await service.setChannelPermissionOverwrite(channel: channel, target: overwrite.target,
                                                                isRole: overwrite.isRole,
                                                                allow: overwrite.allow, deny: overwrite.deny)
            case .delete(let target):
                try await service.deleteChannelPermissionOverwrite(channel: channel, target: target)
            }
        }
    }

    /// `@everyone` carries the guild's id.
    let everyone: Snowflake
    let kind: ChannelKind
    private var saved: [PermissionOverwrite]
    /// `@everyone` first, whether or not the channel has an overwrite for it. Entries marked
    /// for removal stay listed until the removal is saved.
    private(set) var entries: [PermissionOverwrite]
    private var removed: Set<Snowflake> = []
    /// What the private switch took, for when it is turned off again.
    private var beforePrivate: [PermissionFlag: PermissionState] = [:]

    init(guild: Snowflake, kind: ChannelKind, overwrites: [PermissionOverwrite]) {
        everyone = guild
        self.kind = kind
        saved = overwrites
        entries = Self.listing(overwrites, everyone: guild)
    }

    private static func listing(_ overwrites: [PermissionOverwrite], everyone: Snowflake) -> [PermissionOverwrite] {
        let first = overwrites.first { $0.target == everyone }
            ?? PermissionOverwrite(target: everyone, isRole: true, allow: 0, deny: 0)
        return [first] + overwrites.filter { $0.target != everyone }
    }

    func entry(_ target: Snowflake) -> PermissionOverwrite? { entries.first { $0.target == target } }
    func isRemoved(_ target: Snowflake) -> Bool { removed.contains(target) }

    // MARK: Editing

    /// Touches only this permission's bit, so bits the editor has no row for are kept.
    mutating func setState(_ state: PermissionState, of flag: PermissionFlag, for target: Snowflake) {
        guard let index = entries.firstIndex(where: { $0.target == target }) else { return }
        entries[index].setState(state, for: flag)
    }

    mutating func add(_ target: Snowflake, isRole: Bool) {
        guard entry(target) == nil else { return }
        entries.append(PermissionOverwrite(target: target, isRole: isRole, allow: 0, deny: 0))
    }

    /// Marks an entry for removal. One that was never saved just goes away, and `@everyone`
    /// always stays.
    mutating func remove(_ target: Snowflake) {
        guard target != everyone, entry(target) != nil else { return }
        if saved.contains(where: { $0.target == target }) {
            removed.insert(target)
        } else {
            entries.removeAll { $0.target == target }
        }
    }

    mutating func restore(_ target: Snowflake) { removed.remove(target) }

    /// Returns every permission to neutral, including the ones the editor does not show.
    mutating func clear(_ target: Snowflake) {
        guard let index = entries.firstIndex(where: { $0.target == target }) else { return }
        entries[index].allow = 0
        entries[index].deny = 0
    }

    mutating func reset() {
        entries = Self.listing(saved, everyone: everyone)
        removed = []
        beforePrivate = [:]
    }

    // MARK: Private channel

    /// The permissions the private switch takes from `@everyone`.
    private var accessFlags: [PermissionFlag] {
        kind == .voice || kind == .stage ? [.viewChannel, .connect] : [.viewChannel]
    }

    var isPrivate: Bool { entry(everyone)?.state(of: .viewChannel) == .deny }

    mutating func setPrivate(_ isPrivate: Bool) {
        guard isPrivate != self.isPrivate else { return }
        for flag in accessFlags {
            if isPrivate {
                beforePrivate[flag] = entry(everyone)?.state(of: flag)
                setState(.deny, of: flag, for: everyone)
            } else {
                setState(beforePrivate[flag] ?? .inherit, of: flag, for: everyone)
            }
        }
        if !isPrivate { beforePrivate = [:] }
    }

    /// Whether saving would hide the channel from a member who can see it now. The caller rules
    /// out the owner and administrators, whom overwrites do not bind.
    func losesAccess(member: Snowflake, roles: Set<Snowflake>) -> Bool {
        let kept = entries.filter { !removed.contains($0.target) }
        return canView(kept, member: member, roles: roles) == false
            && canView(saved, member: member, roles: roles) != false
    }

    /// Discord's order: the member's own entry, then their roles with allow winning, then
    /// `@everyone`. Nil means the server's roles decide.
    private func canView(_ overwrites: [PermissionOverwrite], member: Snowflake, roles: Set<Snowflake>) -> Bool? {
        let own = overwrites.filter { !$0.isRole && $0.target == member }
        let held = overwrites.filter { $0.isRole && $0.target != everyone && roles.contains($0.target) }
        for level in [own, held, overwrites.filter { $0.target == everyone }] {
            let states = level.map { $0.state(of: .viewChannel) }
            if states.contains(.allow) { return true }
            if states.contains(.deny) { return false }
        }
        return nil
    }

    // MARK: Saving

    var isDirty: Bool { entries.contains { hasChange($0.target) } }

    func hasChange(_ target: Snowflake) -> Bool { change(for: target) != nil }

    private func change(for target: Snowflake) -> Change? {
        if removed.contains(target) { return .delete(target) }
        guard let entry = entry(target) else { return nil }
        if let old = saved.first(where: { $0.target == target }) { return old == entry ? nil : .set(entry) }
        // An empty `@everyone` row is only a starting point.
        if target == everyone, entry.allow == 0, entry.deny == 0 { return nil }
        return .set(entry)
    }

    /// What saving sends, in steps that never lock the user out halfway: entries that allow
    /// viewing, then `@everyone`, then the rest and the removals.
    private var steps: [[Change]] {
        let changes = entries.compactMap { change(for: $0.target) }
        func grants(_ change: Change) -> Bool {
            guard case .set(let overwrite) = change else { return false }
            return overwrite.target != everyone && overwrite.state(of: .viewChannel) == .allow
        }
        return [changes.filter(grants),
                changes.filter { $0.target == everyone },
                changes.filter { !grants($0) && $0.target != everyone }]
    }

    var pendingChanges: [Change] { steps.flatMap { $0 } }

    /// Sends the changes. An accepted one becomes part of the saved state; a refused one stays
    /// pending, and the steps after it are not sent.
    mutating func save(isolation: isolated (any Actor)? = #isolation,
                       _ send: (Change) async throws -> Void) async -> [(target: Snowflake, error: any Error)] {
        var failures: [(target: Snowflake, error: any Error)] = []
        for step in steps where failures.isEmpty {
            for change in step {
                do {
                    try await send(change)
                    accept(change)
                } catch {
                    failures.append((change.target, error))
                }
            }
        }
        return failures
    }

    private mutating func accept(_ change: Change) {
        switch change {
        case .set(let overwrite):
            if let index = saved.firstIndex(where: { $0.target == overwrite.target }) {
                saved[index] = overwrite
            } else {
                saved.append(overwrite)
            }
        case .delete(let target):
            saved.removeAll { $0.target == target }
            entries.removeAll { $0.target == target }
            removed.remove(target)
        }
    }
}
