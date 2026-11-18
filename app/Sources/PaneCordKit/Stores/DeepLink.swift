import Foundation

/// A Discord link resolved to the values it names. Parsing has no side effects, so every
/// shape Discord emits can be checked without a running app.
public enum DeepLink: Equatable, Sendable {
    /// A guild channel, with the message to jump to when the link carries one.
    case channel(guild: Snowflake, channel: Snowflake, message: Snowflake?)
    /// A direct message with one user.
    case directMessage(user: Snowflake)

    /// Accepts the app scheme (`discord://-/…`) and the web client (`https://discord.com/…`).
    /// Anything else — another scheme, another host, a non-numeric or zero id, a missing or
    /// extra path segment — is not a link this client can open.
    public static func parse(_ url: URL) -> DeepLink? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              (scheme == "discord" && host == "-") || (scheme == "https" && host == "discord.com")
        else { return nil }
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: true)
        guard let head = segments.first else { return nil }
        if head == "channels" {
            guard segments.count == 3 || segments.count == 4,
                  let guild = id(segments[1]), let channel = id(segments[2]) else { return nil }
            guard segments.count == 4 else { return .channel(guild: guild, channel: channel, message: nil) }
            guard let message = id(segments[3]) else { return nil }
            return .channel(guild: guild, channel: channel, message: message)
        }
        if head == "users" {
            guard segments.count == 2, let user = id(segments[1]) else { return nil }
            return .directMessage(user: user)
        }
        return nil
    }

    /// A snowflake is a non-zero run of ASCII digits. `UInt64` also accepts a leading sign,
    /// so the digits are checked before the conversion.
    private static func id(_ segment: Substring) -> Snowflake? {
        guard !segment.isEmpty, segment.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Snowflake(segment), value != 0 else { return nil }
        return value
    }
}
