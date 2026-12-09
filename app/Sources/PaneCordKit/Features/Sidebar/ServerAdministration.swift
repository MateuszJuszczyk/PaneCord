import SwiftUI

/// One server-administration surface and the permission Discord requires to use it. The server
/// menu in the sidebar header and the guild rail's context menu both read this list, so the two
/// never disagree about what the account may open.
enum ServerAdminSection: String, CaseIterable, Identifiable, Hashable {
    case roles, bans, audit, automod, screening, joinRequests, prune
    case welcome, onboarding, memberOnboarding, discovery
    case emoji, stickers, soundboard, templates
    case guildInvites, integrations, webhooks, widget

    var id: String { rawValue }

    enum Group: CaseIterable {
        case moderation, community, assets, integrations

        var titleKey: String {
            switch self {
            case .moderation: "sidebar.title.moderation"
            case .community: "sidebar.title.community"
            case .assets: "sidebar.title.serverAssets"
            case .integrations: "sidebar.title.invitesIntegrations"
            }
        }

        var symbol: String {
            switch self {
            case .moderation: "shield.lefthalf.filled"
            case .community: "person.3"
            case .assets: "face.smiling"
            case .integrations: "link"
            }
        }

        var sections: [ServerAdminSection] { ServerAdminSection.allCases.filter { $0.group == self } }
    }

    var group: Group {
        switch self {
        case .roles, .bans, .audit, .automod, .screening, .joinRequests, .prune: .moderation
        case .welcome, .onboarding, .memberOnboarding, .discovery: .community
        case .emoji, .stickers, .soundboard, .templates: .assets
        case .guildInvites, .integrations, .webhooks, .widget: .integrations
        }
    }

    var titleKey: String {
        switch self {
        case .roles: "sidebar.title.roles"
        case .bans: "sidebar.title.bannedMembers"
        case .audit: "sidebar.title.auditLog"
        case .automod: "sidebar.title.automod"
        case .screening: "sidebar.title.screening"
        case .joinRequests: "sidebar.title.joinRequests"
        case .prune: "sidebar.title.prune"
        case .welcome: "sidebar.title.welcomeScreen"
        case .onboarding: "sidebar.title.onboarding"
        case .memberOnboarding: "sidebar.title.memberOnboarding"
        case .discovery: "sidebar.title.discovery"
        case .emoji: "sidebar.title.emoji"
        case .stickers: "sidebar.title.stickers"
        case .soundboard: "sidebar.title.soundboard"
        case .templates: "sidebar.title.templates"
        case .guildInvites: "sidebar.title.invites"
        case .integrations: "sidebar.title.integrations"
        case .webhooks: "sidebar.title.webhooks"
        case .widget: "sidebar.title.widget"
        }
    }

    var symbol: String {
        switch self {
        case .roles: "shield.lefthalf.filled"
        case .bans: "hand.raised"
        case .audit: "list.bullet.rectangle"
        case .automod: "shield.checkerboard"
        case .screening: "checkmark.shield"
        case .joinRequests: "person.crop.circle.badge.questionmark"
        case .prune: "person.badge.minus"
        case .welcome: "hand.wave"
        case .onboarding: "sparkles"
        case .memberOnboarding: "hand.raised"
        case .discovery: "safari"
        case .emoji: "face.smiling"
        case .stickers: "seal"
        case .soundboard: "speaker.wave.2"
        case .templates: "square.grid.2x2"
        case .guildInvites: "link"
        case .integrations: "puzzlepiece.extension"
        case .webhooks: "link.badge.plus"
        case .widget: "square.on.square"
        }
    }

    /// Whether a holder of the permissions `has` reports may open the section. Any one of the
    /// listed permissions is enough; an empty list means every member may.
    func isPermitted(_ has: (PermissionFlag) -> Bool) -> Bool {
        let anyOf: [PermissionFlag] = switch self {
        case .roles: [.manageRoles]
        case .bans: [.banMembers]
        case .audit: [.viewAuditLog]
        case .automod, .screening, .welcome, .onboarding, .discovery, .templates,
             .guildInvites, .integrations, .widget: [.manageGuild]
        case .joinRequests: [.manageGuild, .kickMembers]
        case .prune: [.kickMembers]
        case .emoji, .stickers, .soundboard: [.manageGuildExpressions, .createGuildExpressions]
        case .webhooks: [.manageWebhooks]
        case .memberOnboarding: []
        }
        return anyOf.isEmpty || anyOf.contains(where: has)
    }
}

extension AppModel {
    /// The sections of one group the account may open in a server, in menu order.
    func adminSections(_ group: ServerAdminSection.Group, in guild: Snowflake) -> [ServerAdminSection] {
        group.sections.filter { $0.isPermitted { can($0, in: guild) } }
    }
}

/// The four administration submenus, without the ones the account has nothing to open in.
struct ServerAdminMenuItems: View {
    let model: AppModel
    let guild: Snowflake
    let open: (ServerAdminSection) -> Void

    var body: some View {
        ForEach(ServerAdminSection.Group.allCases, id: \.titleKey) { group in
            let sections = model.adminSections(group, in: guild)
            if !sections.isEmpty {
                Menu(LocalizedString.string(group.titleKey), systemImage: group.symbol) {
                    ForEach(sections) { section in
                        Button(LocalizedString.string(section.titleKey), systemImage: section.symbol) { open(section) }
                    }
                }
            }
        }
    }
}

/// The sheet for one section.
struct ServerAdminSheet: View {
    let section: ServerAdminSection
    let guild: Snowflake

    var body: some View {
        switch section {
        case .roles: RolesView(guild: guild)
        case .bans: BannedMembersView(guild: guild)
        case .audit: AuditLogView(guild: guild)
        case .automod: AutoModerationView(guild: guild)
        case .screening: MembershipScreeningSheet(guild: guild)
        case .joinRequests: JoinRequestsView(guild: guild)
        case .prune: GuildPruneSheet(guild: guild)
        case .welcome: WelcomeScreenView(guild: guild)
        case .onboarding: OnboardingView(guild: guild)
        case .memberOnboarding: MemberOnboardingSheet(guild: guild)
        case .discovery: DiscoveryBrowserView(guild: guild)
        case .emoji: EmojiManagementView(guild: guild)
        case .stickers: StickerManagementView(guild: guild)
        case .soundboard: SoundboardManagementView(guild: guild)
        case .templates: GuildTemplatesView(guild: guild)
        case .guildInvites: InvitesView(channel: nil, guild: guild)
        case .integrations: IntegrationsView(guild: guild)
        case .webhooks: GuildWebhooksView(guild: guild)
        case .widget: GuildWidgetSheet(guild: guild)
        }
    }
}
