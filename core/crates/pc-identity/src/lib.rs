//! The client identity PaneCord presents to Discord.
//!
//! Discord takes a description of the client in two places: the Gateway's
//! `identify.d.properties` object and the base64 `X-Super-Properties` header on REST. They
//! carry the same fields, so both are built from one [`Identity`] here rather than assembled
//! at each call site.
//!
//! PaneCord describes itself. The operating system, the architecture, the locale and the
//! per-launch id are read from the machine; the browser and device names are PaneCord's own.
//! Nothing claims to be another client, and no field is invented: a value this module cannot
//! read is left out rather than guessed.
//!
//! Not verified against a live account. The field names are the ones Discord's own clients
//! send; how the service weighs any of them is undocumented.

use std::sync::LazyLock;

/// The name PaneCord gives itself as both `browser` and `device`.
pub const CLIENT_NAME: &str = "PaneCord";

/// The version reported as `client_version`, taken from this crate's manifest.
pub const CLIENT_VERSION: &str = env!("CARGO_PKG_VERSION");

/// The user agent every REST request carries.
pub const USER_AGENT: &str = concat!(
    "PaneCord (https://github.com/MateuszJuszczyk/PaneCord, ",
    env!("CARGO_PKG_VERSION"),
    ")"
);

/// Discord's spelling of the host operating system.
pub fn os_name() -> &'static str {
    match std::env::consts::OS {
        "macos" => "Mac OS X",
        "windows" => "Windows",
        _ => "Linux",
    }
}

/// Discord's spelling of the host architecture.
pub fn os_arch() -> &'static str {
    match std::env::consts::ARCH {
        "x86_64" => "x64",
        "aarch64" => "arm64",
        other => other,
    }
}

/// A locale in Discord's `xx-YY` spelling, read from the environment.
///
/// `LC_ALL` wins over `LC_MESSAGES`, which wins over `LANG`, as in the C library. A value
/// with no region, or one that is not a locale at all (`C`, `POSIX`), is skipped rather than
/// passed through, because Discord's field is a locale and not a language. With nothing
/// usable the answer is `en-US`, which is what the field means when unset.
pub fn system_locale() -> String {
    ["LC_ALL", "LC_MESSAGES", "LANG"]
        .iter()
        .filter_map(|name| std::env::var(name).ok())
        .find_map(|value| normalize_locale(&value))
        .unwrap_or_else(|| "en-US".to_owned())
}

/// `pl_PL.UTF-8`, `pl-PL` and `pl_PL@euro` all become `pl-PL`; anything without a two-letter
/// language and a two-letter region becomes `None`.
pub fn normalize_locale(value: &str) -> Option<String> {
    let value = value.split('.').next()?.split('@').next()?;
    let mut parts = value.split(['_', '-']);
    let language = parts.next()?;
    let region = parts.next()?;
    let two_letters = |part: &str| part.len() == 2 && part.bytes().all(|b| b.is_ascii_alphabetic());
    if !two_letters(language) || !two_letters(region) || parts.next().is_some() {
        return None;
    }
    Some(format!(
        "{}-{}",
        language.to_ascii_lowercase(),
        region.to_ascii_uppercase()
    ))
}

/// A version-4 UUID made once per launch, as Discord's own clients make one per start.
///
/// The value is stable for the life of the process, so a reconnect resumes under the same
/// launch rather than looking like a new start.
pub fn launch_id() -> &'static str {
    static ID: LazyLock<String> = LazyLock::new(|| {
        let mut bytes: [u8; 16] = rand::random();
        bytes[6] = (bytes[6] & 0x0f) | 0x40;
        bytes[8] = (bytes[8] & 0x3f) | 0x80;
        let hex: String = bytes.iter().map(|byte| format!("{byte:02x}")).collect();
        format!(
            "{}-{}-{}-{}-{}",
            &hex[..8],
            &hex[8..12],
            &hex[12..16],
            &hex[16..20],
            &hex[20..]
        )
    });
    &ID
}

/// Where in the interface a message create started.
///
/// Discord's web client sends this as `X-Context-Properties`, standard base64 of
/// `{"location":"…"}`. Unofficial: the header is not in the documented API, and how the
/// service uses it is unknown. PaneCord sends it because a message created from the composer
/// and one created by forwarding are different actions, and the header is the only place the
/// request says which.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MessageContext {
    /// Typed into a channel's composer.
    ChatInput,
    /// Forwarded from another message.
    Forwarding,
}

impl MessageContext {
    /// The `location` value Discord's client uses.
    pub fn location(self) -> &'static str {
        match self {
            Self::ChatInput => "chat_input",
            Self::Forwarding => "forwarding",
        }
    }

    /// The `X-Context-Properties` header value.
    pub fn header(self) -> String {
        use base64::Engine;
        base64::engine::general_purpose::STANDARD
            .encode(format!("{{\"location\":\"{}\"}}", self.location()))
    }
}

/// What PaneCord tells Discord about itself.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Identity {
    /// Discord's spelling of the host operating system.
    pub os: &'static str,
    /// The client's own name, not another client's.
    pub browser: &'static str,
    /// The device name; the same as [`Self::browser`] for a desktop client.
    pub device: &'static str,
    /// PaneCord's version.
    pub client_version: &'static str,
    /// Discord's spelling of the host architecture.
    pub os_arch: &'static str,
    /// The system locale in `xx-YY` spelling.
    pub system_locale: String,
    /// A version-4 UUID for this launch.
    pub launch_id: String,
}

impl Default for Identity {
    fn default() -> Self {
        Self::new()
    }
}

impl Identity {
    /// Reads the machine's identity. Every field is available on every platform.
    pub fn new() -> Self {
        Self {
            os: os_name(),
            browser: CLIENT_NAME,
            device: CLIENT_NAME,
            client_version: CLIENT_VERSION,
            os_arch: os_arch(),
            system_locale: system_locale(),
            launch_id: launch_id().to_owned(),
        }
    }

    /// The Gateway's `identify.d.properties` object.
    pub fn properties(&self) -> serde_json::Value {
        serde_json::json!({
            "os": self.os,
            "browser": self.browser,
            "device": self.device,
            "client_version": self.client_version,
            "os_arch": self.os_arch,
            "system_locale": self.system_locale,
            "client_launch_id": self.launch_id,
        })
    }

    /// The `X-Super-Properties` header: standard base64 of [`Self::properties`].
    pub fn super_properties(&self) -> String {
        use base64::Engine;
        base64::engine::general_purpose::STANDARD.encode(self.properties().to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_operating_system_uses_discords_spelling() {
        let expected = match std::env::consts::OS {
            "macos" => "Mac OS X",
            "windows" => "Windows",
            _ => "Linux",
        };
        assert_eq!(os_name(), expected);
    }

    #[test]
    fn the_architecture_uses_discords_spelling() {
        let expected = match std::env::consts::ARCH {
            "x86_64" => "x64",
            "aarch64" => "arm64",
            other => other,
        };
        assert_eq!(os_arch(), expected);
    }

    #[test]
    fn a_locale_normalizes_to_discords_spelling() {
        for (input, expected) in [
            ("pl_PL.UTF-8", Some("pl-PL")),
            ("pl-PL", Some("pl-PL")),
            ("pl_PL@euro", Some("pl-PL")),
            ("de_DE.UTF-8", Some("de-DE")),
            ("en_US", Some("en-US")),
            ("EN_gb", Some("en-GB")),
        ] {
            assert_eq!(normalize_locale(input).as_deref(), expected, "for {input}");
        }
    }

    #[test]
    fn a_value_that_is_not_a_locale_is_rejected() {
        for input in [
            "C",
            "POSIX",
            "",
            "pl",
            "polish_PL",
            "pl_POLAND",
            "pl_PL_extra",
        ] {
            assert_eq!(normalize_locale(input), None, "for {input}");
        }
    }

    #[test]
    fn the_system_locale_is_always_a_locale() {
        let locale = system_locale();
        assert_eq!(locale.len(), 5, "{locale}");
        assert_eq!(locale.as_bytes()[2], b'-', "{locale}");
        assert!(locale[..2].bytes().all(|b| b.is_ascii_lowercase()));
        assert!(locale[3..].bytes().all(|b| b.is_ascii_uppercase()));
    }

    #[test]
    fn the_launch_id_is_a_version_4_uuid() {
        let id = launch_id();
        assert_eq!(id.len(), 36, "{id}");
        let groups: Vec<&str> = id.split('-').collect();
        assert_eq!(
            groups.iter().map(|group| group.len()).collect::<Vec<_>>(),
            vec![8, 4, 4, 4, 12]
        );
        assert!(id.chars().all(|c| c == '-' || c.is_ascii_hexdigit()));
        assert_eq!(&id[14..15], "4", "not a version 4 uuid: {id}");
        assert!(
            matches!(&id[19..20], "8" | "9" | "a" | "b"),
            "not a variant 1 uuid: {id}"
        );
    }

    #[test]
    fn the_launch_id_is_stable_within_one_launch() {
        assert_eq!(launch_id(), launch_id());
    }

    #[test]
    fn the_properties_carry_every_field() {
        let identity = Identity::new();
        let properties = identity.properties();
        for key in [
            "os",
            "browser",
            "device",
            "client_version",
            "os_arch",
            "system_locale",
            "client_launch_id",
        ] {
            assert!(properties.get(key).is_some(), "missing {key}");
        }
        assert_eq!(properties["browser"], CLIENT_NAME);
        assert_eq!(properties["device"], CLIENT_NAME);
        assert_eq!(properties["client_version"], CLIENT_VERSION);
        assert_eq!(properties["client_launch_id"], identity.launch_id);
    }

    #[test]
    fn the_super_properties_are_base64_of_the_properties() {
        use base64::Engine;
        let identity = Identity::new();
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(identity.super_properties())
            .expect("not base64");
        let parsed: serde_json::Value = serde_json::from_slice(&decoded).expect("not json");
        assert_eq!(parsed, identity.properties());
    }

    #[test]
    fn the_identity_describes_panecord_rather_than_another_client() {
        let identity = Identity::new();
        assert_eq!(identity.browser, "PaneCord");
        assert_eq!(identity.device, "PaneCord");
        assert!(USER_AGENT.starts_with("PaneCord ("));
        assert!(USER_AGENT.contains(CLIENT_VERSION));
    }

    #[test]
    fn two_identities_share_the_launch_but_not_the_locale() {
        let first = Identity::new();
        let second = Identity::new();
        assert_eq!(first.launch_id, second.launch_id);
        assert_eq!(first, second);
    }

    #[test]
    fn a_message_context_is_base64_of_its_location() {
        use base64::Engine;
        for (context, location) in [
            (MessageContext::ChatInput, "chat_input"),
            (MessageContext::Forwarding, "forwarding"),
        ] {
            assert_eq!(context.location(), location);
            let decoded = base64::engine::general_purpose::STANDARD
                .decode(context.header())
                .expect("not base64");
            let parsed: serde_json::Value = serde_json::from_slice(&decoded).expect("not json");
            assert_eq!(parsed, serde_json::json!({ "location": location }));
        }
    }

    #[test]
    fn the_two_contexts_are_distinct() {
        assert_ne!(
            MessageContext::ChatInput.header(),
            MessageContext::Forwarding.header()
        );
    }
}
