import Foundation
import PaneCordCore

/// A Discord link resolved to the values it names. The accepted shapes are a core contract —
/// `pc_model::links::parse_link` decides them and `parseDiscordLink` projects the result — so
/// the app only maps the projection onto its own cases.
public enum DeepLink: Equatable, Sendable {
    /// A guild channel, with the message to jump to when the link carries one.
    case channel(guild: Snowflake, channel: Snowflake, message: Snowflake?)
    /// A direct-message channel, which the link names by channel rather than by user.
    case directMessageChannel(channel: Snowflake, message: Snowflake?)
    /// A user, which the app opens as a direct message.
    case user(Snowflake)
    /// A guild, which the app opens on its first readable channel.
    case guild(Snowflake)
    /// An invite code, which the app offers to join.
    case invite(code: String)

    /// Accepts the app scheme (`discord://-/…`), the same scheme with a web host and the web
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
