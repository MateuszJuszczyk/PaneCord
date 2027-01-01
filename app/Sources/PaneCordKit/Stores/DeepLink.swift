import Foundation
import PaneCordCore

/// A page of a server that Discord writes as `<id:browse>`.
public enum GuildPage: String, Equatable, Sendable {
    case customize, browse, guide
    case linkedRoles = "linked-roles"

    var title: String {
        switch self {
        case .customize: LocalizedString.string("chat.mention.channelsAndRoles")
        case .browse: LocalizedString.string("sidebar.browse.title")
        case .guide: LocalizedString.string("chat.mention.serverGuide")
        case .linkedRoles: LocalizedString.string("chat.mention.linkedRoles")
        }
    }

    /// The pages this app has a view for.
    var opens: Bool { self == .customize || self == .browse }
}

/// A Discord link resolved to the values it names. The accepted shapes are a core contract —
/// `pc_model::links::parse_link` decides them and `parseDiscordLink` projects the result — so
/// the app only maps the projection onto its own cases.
public enum DeepLink: Equatable, Sendable {
    /// A guild channel, with the message to jump to when the link carries one.
    case channel(guild: Snowflake, channel: Snowflake, message: Snowflake?)
    /// A direct-message channel, which the link names by channel rather than by user.
    case directMessageChannel(channel: Snowflake, message: Snowflake?)
    /// A channel mentioned in a message, which does not say what server it is in.
    case mentionedChannel(Snowflake)
    /// A page of the server a message is in, mentioned like a channel.
    case guildPage(GuildPage)
    /// A user, which the app opens as a direct message.
    case user(Snowflake)
    /// A guild, which the app opens on its first readable channel.
    case guild(Snowflake)
    /// An invite code, which the app offers to join.
    case invite(code: String)

    /// Accepts `panecord://channels/…`, `panecord://-/…`, `discord://-/…`, Discord web hosts and the web
    /// client (`https://discord.com/…`, including `ptb`, `canary` and the legacy
    /// `discordapp.com`). Anything the core refuses is not a link this client can open.
    public static func parse(_ url: URL) -> DeepLink? {
        guard let view = parseDiscordLink(url: url.absoluteString) else { return nil }
        switch view.kind {
        case .channel:
            guard let guild = view.guild, let channel = view.channel else { return nil }
            return .channel(guild: guild, channel: channel, message: view.message)
        case .directMessage:
            guard let channel = view.channel else { return nil }
            return .directMessageChannel(channel: channel, message: view.message)
        case .user:
            guard let user = view.user else { return nil }
            return .user(user)
        case .guild:
            guard let guild = view.guild else { return nil }
            return .guild(guild)
        case .invite:
            guard let code = view.invite else { return nil }
            return .invite(code: code)
        }
    }
}

extension Message {
    func permalink(in scope: SidebarScope?) -> URL? {
        guard delivery == .sent, id != 0, channelID != 0 else { return nil }
        let segment: String
        switch (guildID, scope) {
        case (let guild?, _), (nil, .guild(let guild)): segment = String(guild)
        case (nil, .home): segment = "@me"
        case (nil, nil): return nil
        }
        return URL(string: "https://discord.com/channels/\(segment)/\(channelID)/\(id)")
    }
}

/// Only the newest link is relevant while a window is waiting for its projection.
/// A failed switch changes the attempt even when it restores the same account.
public struct PendingWindowLink: Equatable {
    private var pending: DeepLink?
    private var owner: Snowflake?
    private var attempt: UUID?

    public init() {}

    public mutating func receive(_ link: DeepLink, attempt: UUID, account: Snowflake?) {
        self.pending = link
        self.attempt = attempt
        owner = account
    }

    public mutating func take(attempt: UUID, readyAccount: Snowflake?) -> DeepLink? {
        guard let pending else { return nil }
        guard self.attempt == attempt else { self = Self(); return nil }
        guard let readyAccount else { return nil }
        defer { self = Self() }
        return owner == nil || owner == readyAccount ? pending : nil
    }
}
