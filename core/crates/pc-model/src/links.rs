//! Discord links resolved to the values they name. Parsing has no side effects, so every
//! shape Discord emits can be checked without a running app.

/// A destination a Discord link names.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LinkTarget {
    /// A guild channel, with the message to jump to when the link carries one.
    Channel {
        guild: u64,
        channel: u64,
        message: Option<u64>,
    },
    /// A direct-message channel, which the link names by channel rather than by user.
    DirectMessage { channel: u64, message: Option<u64> },
    /// A user, which the app opens as a direct message.
    User { user: u64 },
    /// A guild, which the app opens on its first readable channel.
    Guild { guild: u64 },
    /// An invite code, which the app offers to join.
    Invite { code: String },
}

/// Resolve a PaneCord or Discord link. Accepts `panecord://channels/…` (or `panecord://-/…`),
/// the Discord app scheme (`discord://-/…`), the same scheme with a
/// web host (`discord://discord.com/…`) and the web client (`https://discord.com/…`,
/// including the `ptb` and `canary` hosts and the legacy `discordapp.com`). Anything else —
/// another scheme, another host, a non-numeric or zero id, a missing or extra path segment —
/// is not a link this client can open.
pub fn parse_link(url: &str) -> Option<LinkTarget> {
    let (scheme, rest) = url.split_once("://")?;
    let scheme = scheme.to_ascii_lowercase();
    let (authority, path) = match rest.find(['/', '?', '#']) {
        Some(index) if rest.as_bytes()[index] == b'/' => (&rest[..index], &rest[index + 1..]),
        Some(index) => (&rest[..index], ""),
        None => (rest, ""),
    };
    let host = host_of(authority);
    let app_scheme = scheme == "discord" && host == "-";
    let web = scheme == "https" && is_discord_host(&host);
    let app_web = scheme == "discord" && is_discord_host(&host);
    let path = if scheme == "panecord" {
        // The short form uses the first route component as the URL authority.
        // Only accept literal routes here, never a web host, userinfo or port.
        match authority {
            "-" => path,
            "channels" | "users" | "invite" => rest,
            _ => return None,
        }
    } else if app_scheme || web || app_web {
        path
    } else {
        return None;
    };
    // A query or a fragment never changes the destination.
    let path = path.split(['?', '#']).next().unwrap_or_default();
    let segments: Vec<&str> = path.split('/').filter(|part| !part.is_empty()).collect();
    match segments.as_slice() {
        ["channels", "@me", channel, rest @ ..] => Some(LinkTarget::DirectMessage {
            channel: id(channel)?,
            message: message(rest)?,
        }),
        ["channels", guild, channel, rest @ ..] => Some(LinkTarget::Channel {
            guild: id(guild)?,
            channel: id(channel)?,
            message: message(rest)?,
        }),
        ["channels", guild] => Some(LinkTarget::Guild { guild: id(guild)? }),
        ["users", user] => Some(LinkTarget::User { user: id(user)? }),
        ["invite", code] => Some(LinkTarget::Invite {
            code: invite_code(code)?,
        }),
        // `discord.gg/{code}` is the short form of an invite.
        [code] if host == "discord.gg" => Some(LinkTarget::Invite {
            code: invite_code(code)?,
        }),
        _ => None,
    }
}

/// The host of an authority, without userinfo or a numeric port.
fn host_of(authority: &str) -> String {
    let host = authority.rsplit('@').next().unwrap_or(authority);
    let host = match host.rsplit_once(':') {
        Some((head, port)) if !port.is_empty() && port.chars().all(|c| c.is_ascii_digit()) => head,
        _ => host,
    };
    host.to_ascii_lowercase()
}

fn is_discord_host(host: &str) -> bool {
    if matches!(host, "discord.com" | "discordapp.com" | "discord.gg") {
        return true;
    }
    let Some(prefix) = host
        .strip_suffix(".discord.com")
        .or_else(|| host.strip_suffix(".discordapp.com"))
    else {
        return false;
    };
    !prefix.is_empty() && prefix.split('.').all(is_valid_dns_label)
}

fn is_valid_dns_label(label: &str) -> bool {
    !label.is_empty()
        && !label.starts_with('-')
        && !label.ends_with('-')
        && label
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

/// The optional message segment. Anything past it is not a link this client opens.
fn message(rest: &[&str]) -> Option<Option<u64>> {
    match rest {
        [] => Some(None),
        [message] => Some(Some(id(message)?)),
        _ => None,
    }
}

/// A snowflake is a non-zero run of ASCII digits. `u64` also accepts a leading sign, so the
/// digits are checked before the conversion.
fn id(segment: &str) -> Option<u64> {
    if segment.is_empty() || !segment.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    segment.parse::<u64>().ok().filter(|value| *value != 0)
}

/// An invite code is ASCII alphanumerics with `-` and `_`, which is what Discord issues.
fn invite_code(segment: &str) -> Option<String> {
    let valid = !segment.is_empty()
        && segment.len() <= 64
        && segment
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
    valid.then(|| segment.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn panecord_links_use_the_same_destinations_and_validation_as_discord() {
        for path in [
            "channels/5",
            "channels/5/7/9",
            "channels/@me/7/9?source=example",
            "users/7#profile",
            "invite/abc-1_2",
        ] {
            let expected = parse_link(&format!("discord://-/{path}")).unwrap();
            for prefix in ["panecord://", "panecord://-/", "PaneCord://"] {
                assert_eq!(
                    parse_link(&format!("{prefix}{path}")).as_ref(),
                    Some(&expected)
                );
            }
        }
        for url in [
            "panecord://example.com/channels/5/7",
            "panecord://user@-/channels/5/7",
            "panecord://-:8080/users/7",
            "panecord://channels/5/0",
            "panecord://channels/5/7/9/10",
            "panecord://invite/abc%20def",
            "panecord://-/users/0",
            "panecord://settings",
            "discord://channels/5/7",
        ] {
            assert_eq!(parse_link(url), None, "{url}");
        }
    }

    #[test]
    fn a_guild_channel_link_names_the_guild_and_channel() {
        for url in [
            "discord://-/channels/5/7",
            "discord://discord.com/channels/5/7",
            "https://discord.com/channels/5/7",
            "https://ptb.discord.com/channels/5/7",
            "https://canary.discord.com/channels/5/7",
            "https://discordapp.com/channels/5/7",
            "https://discord.com:443/channels/5/7",
            "https://discord.com/channels/5/7?foo=bar",
            "https://discord.com/channels/5/7#frag",
        ] {
            assert_eq!(
                parse_link(url),
                Some(LinkTarget::Channel {
                    guild: 5,
                    channel: 7,
                    message: None
                }),
                "{url}"
            );
        }
    }

    #[test]
    fn a_message_link_carries_the_message() {
        assert_eq!(
            parse_link("https://discord.com/channels/5/7/9"),
            Some(LinkTarget::Channel {
                guild: 5,
                channel: 7,
                message: Some(9)
            })
        );
        assert_eq!(
            parse_link("discord://-/channels/5/7/9"),
            Some(LinkTarget::Channel {
                guild: 5,
                channel: 7,
                message: Some(9)
            })
        );
    }

    #[test]
    fn a_direct_message_link_names_the_channel() {
        assert_eq!(
            parse_link("discord://-/channels/@me/7"),
            Some(LinkTarget::DirectMessage {
                channel: 7,
                message: None
            })
        );
        assert_eq!(
            parse_link("https://discord.com/channels/@me/7/9"),
            Some(LinkTarget::DirectMessage {
                channel: 7,
                message: Some(9)
            })
        );
    }

    #[test]
    fn a_guild_link_names_only_the_guild() {
        assert_eq!(
            parse_link("https://discord.com/channels/5"),
            Some(LinkTarget::Guild { guild: 5 })
        );
        // `@me` alone is not a guild.
        assert_eq!(parse_link("https://discord.com/channels/@me"), None);
    }

    #[test]
    fn a_user_link_names_the_user() {
        assert_eq!(
            parse_link("discord://-/users/5"),
            Some(LinkTarget::User { user: 5 })
        );
        assert_eq!(
            parse_link("https://discord.com/users/5"),
            Some(LinkTarget::User { user: 5 })
        );
    }

    #[test]
    fn an_invite_link_names_the_code() {
        for url in [
            "https://discord.gg/abc-1_2",
            "https://discord.com/invite/abc-1_2",
            "discord://-/invite/abc-1_2",
        ] {
            assert_eq!(
                parse_link(url),
                Some(LinkTarget::Invite {
                    code: "abc-1_2".into()
                }),
                "{url}"
            );
        }
        // A bare path on another host is not an invite.
        assert_eq!(parse_link("https://discord.com/abc"), None);
        // A code with a character Discord never issues is refused.
        assert_eq!(parse_link("https://discord.gg/abc/def"), None);
        assert_eq!(parse_link("https://discord.gg/abc%20def"), None);
    }

    #[test]
    fn a_foreign_scheme_host_or_shape_is_refused() {
        for url in [
            "https://example.com/channels/5/7",
            "https://notdiscord.com/channels/5/7",
            "https://discord.com.evil.example/channels/5/7",
            "http://discord.gg/abc",
            "slack://-/channels/5/7",
            "discord://-/channels/0/7",
            "discord://-/channels/5/0",
            "discord://-/channels/5/7/0",
            "discord://-/channels/5/7/9/11",
            "discord://-/channels/5/7/notanid",
            "discord://-/channels/-5/7",
            "discord://-/",
            "discord://-",
            "not a url",
            "",
        ] {
            assert_eq!(parse_link(url), None, "{url}");
        }
    }

    #[test]
    fn a_trailing_slash_does_not_change_the_destination() {
        assert_eq!(
            parse_link("discord://-/channels/5/7/"),
            Some(LinkTarget::Channel {
                guild: 5,
                channel: 7,
                message: None
            })
        );
        assert_eq!(
            parse_link("https://discord.gg/abc/"),
            Some(LinkTarget::Invite { code: "abc".into() })
        );
    }

    #[test]
    fn a_port_is_only_stripped_when_it_is_numeric() {
        assert_eq!(
            parse_link("https://discord.com:8443/channels/5/7"),
            Some(LinkTarget::Channel {
                guild: 5,
                channel: 7,
                message: None
            })
        );
        // A colon that is not a port leaves the host alone, so it is not a Discord host.
        assert_eq!(parse_link("https://discord.com:abc/channels/5/7"), None);
    }
}
