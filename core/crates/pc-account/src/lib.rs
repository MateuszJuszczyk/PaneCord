use pc_model::locks::RwLockRecover;
pub mod permissions;

use base64::{Engine, engine::general_purpose::STANDARD};
use prost::Message;
use serde_json::Value;
use std::{
    collections::{BTreeMap, BTreeSet},
    sync::RwLock,
};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Activity {
    pub kind: Option<u64>,
    pub name: Option<String>,
    pub state: Option<String>,
    pub details: Option<String>,
    /// Streaming URL; only kind-1 activities carry one.
    pub url: Option<String>,
    pub emoji: Option<ActivityEmoji>,
    pub assets: Option<ActivityAssets>,
    pub timestamps: Option<ActivityTimestamps>,
    pub party: Option<ActivityParty>,
    pub buttons: Vec<ActivityButton>,
    /// The application that published the activity, which owns its numbered image assets.
    pub application_id: Option<String>,
    /// The track a Listening to Spotify activity is playing.
    pub sync_id: Option<String>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ActivityEmoji {
    pub name: String,
    pub id: Option<String>,
    pub animated: Option<bool>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ActivityAssets {
    pub large_image: Option<String>,
    pub large_text: Option<String>,
    pub small_image: Option<String>,
    pub small_text: Option<String>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ActivityTimestamps {
    /// Milliseconds since the Unix epoch.
    pub start: Option<u64>,
    pub end: Option<u64>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ActivityParty {
    pub id: Option<String>,
    pub current: Option<u64>,
    pub max: Option<u64>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ActivityButton {
    pub label: String,
    pub url: String,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct User {
    pub id: String,
    pub username: Option<String>,
    pub display_name: Option<String>,
    pub avatar: Option<String>,
    pub bot: Option<bool>,
    pub status: Option<String>,
    pub activities: Vec<Activity>,
    /// The avatar decoration this user has equipped, if any. Unofficial: the field is read from
    /// `avatar_decoration_data` on user objects, as the official client does.
    pub avatar_decoration: Option<AvatarDecoration>,
    /// The nameplate this user has equipped, if any. Unofficial: read from
    /// `collectibles.nameplate` on user and member objects, as the official client does.
    pub nameplate: Option<Nameplate>,
    /// The Nitro display name style this user has equipped, if any. Unofficial: read from
    /// `display_name_styles` on user and member objects, as the official client does.
    pub name_style: Option<NameStyle>,
    /// 0 none, 1 Nitro Classic, 2 Nitro, 3 Nitro Basic. Only the account's own user object
    /// carries it reliably; other users' objects usually omit it.
    pub premium_type: Option<u64>,
    /// The server tag this user wears, if any. Unofficial: read from `primary_guild` (or the
    /// older `clan`) on user objects, as the official client does.
    pub guild_tag: Option<GuildTag>,
}
/// A server tag: up to four characters, an optional badge and the server that issued them.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildTag {
    pub guild: u64,
    pub tag: String,
    /// The badge asset hash, when it is a plain hash that can be placed in a CDN path.
    pub badge: Option<String>,
}
impl GuildTag {
    /// The longest tag Discord allows.
    pub const MAX_TAG_CHARS: usize = 4;
    /// Builds a tag from wire parts. A disabled identity, a missing server, or a tag that is
    /// empty, too long or holds control characters yields `None`; a malformed badge hash is
    /// dropped and the tag kept.
    pub fn from_parts(
        guild: Option<u64>,
        enabled: Option<bool>,
        tag: Option<&str>,
        badge: Option<&str>,
    ) -> Option<Self> {
        if enabled == Some(false) {
            return None;
        }
        let guild = guild.filter(|guild| *guild != 0)?;
        let tag = tag?.trim();
        if tag.is_empty()
            || tag.chars().count() > Self::MAX_TAG_CHARS
            || tag.chars().any(char::is_control)
        {
            return None;
        }
        let badge = badge
            .filter(|hash| {
                !hash.is_empty()
                    && hash.len() <= 128
                    && hash.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
            })
            .map(str::to_owned);
        Some(Self {
            guild,
            tag: tag.to_owned(),
            badge,
        })
    }
}
/// One equipped avatar decoration. The asset is a preset hash, not a URL.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AvatarDecoration {
    pub asset: String,
    pub sku: String,
    /// Seconds since the Unix epoch, or absent for a permanent decoration.
    pub expires_at: Option<u64>,
}
impl AvatarDecoration {
    /// A preset hash is 1..=128 characters of ASCII alphanumerics and underscores. `a_` marks an
    /// animated preset. Anything else is dropped rather than turned into a URL.
    pub fn valid(&self) -> bool {
        !self.asset.is_empty()
            && self.asset.len() <= 128
            && self
                .asset
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_')
    }
    pub fn animated(&self) -> bool {
        self.asset.starts_with("a_")
    }
    /// Whether the decoration is still equipped at `now` (seconds since the Unix epoch).
    pub fn active(&self, now: u64) -> bool {
        self.expires_at.is_none_or(|expires| expires > now)
    }
}
/// A Nitro display name style. Unofficial: `display_name_styles` on user and member objects, as
/// the official client reads it. Fonts and effects are the client's numeric IDs.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NameStyle {
    pub font: u32,
    pub effect: NameEffect,
    /// 0xRRGGBB colours, at most [`NameStyle::MAX_COLORS`].
    pub colors: Vec<u32>,
}
impl NameStyle {
    pub const MAX_COLORS: usize = 4;
    /// A style needs at least one colour and no more than four, each a real 0xRRGGBB value.
    /// Anything else is dropped rather than drawn as a broken gradient.
    pub fn valid(&self) -> bool {
        !self.colors.is_empty()
            && self.colors.len() <= Self::MAX_COLORS
            && self.colors.iter().all(|color| *color <= 0xff_ffff)
    }
}
/// The official client's display name effects.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum NameEffect {
    #[default]
    Solid,
    Gradient,
    Neon,
    Toon,
    Pop,
    Glow,
    Prism,
    Gummy,
}
impl NameEffect {
    /// The client's effect ID; unknown and test effects draw as a solid colour.
    pub fn from_id(id: u32) -> Self {
        match id {
            2 => Self::Gradient,
            3 => Self::Neon,
            4 => Self::Toon,
            5 => Self::Pop,
            6 => Self::Glow,
            7 => Self::Prism,
            8 => Self::Gummy,
            _ => Self::Solid,
        }
    }
    /// Whether the effect paints more than one colour, so a single-colour style stays solid.
    pub fn is_gradient(self) -> bool {
        !matches!(self, Self::Solid)
    }
}
/// Longest accepted nameplate asset path, such as `nameplates/nameplates_v3/bonsai/`.
pub const MAX_NAMEPLATE_ASSET: usize = 128;
/// Longest accepted nameplate label, in characters.
pub const MAX_NAMEPLATE_LABEL: usize = 256;
/// One equipped nameplate. The asset is a folder path below `/assets/collectibles/`, not a URL.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Nameplate {
    pub asset: String,
    pub sku: String,
    /// Accessibility description; may be a localization key rather than prose.
    pub label: String,
    pub palette: NameplatePalette,
    /// Seconds since the Unix epoch, or absent for a permanent nameplate.
    pub expires_at: Option<u64>,
}
impl Nameplate {
    /// The asset must be a folder path below `nameplates/`, end in `/`, and contain no segment
    /// that could escape the prefix or change the request. Anything else is dropped rather than
    /// turned into a URL.
    pub fn valid(&self) -> bool {
        !self.sku.is_empty()
            && self.sku.bytes().all(|b| b.is_ascii_digit())
            && valid_nameplate_asset(&self.asset)
            && self.label.chars().count() <= MAX_NAMEPLATE_LABEL
            && !self.label.chars().any(char::is_control)
    }
    /// Whether the nameplate is still equipped at `now` (seconds since the Unix epoch).
    pub fn active(&self, now: u64) -> bool {
        self.expires_at.is_none_or(|expires| expires > now)
    }
}
/// Whether `asset` is a usable nameplate folder path.
pub fn valid_nameplate_asset(asset: &str) -> bool {
    if asset.len() > MAX_NAMEPLATE_ASSET
        || !asset.starts_with("nameplates/")
        || !asset.ends_with('/')
    {
        return false;
    }
    let segments: Vec<&str> = asset[..asset.len() - 1].split('/').collect();
    // The prefix alone names no artwork, so at least one folder must follow it.
    segments.len() >= 2
        && segments.iter().all(|segment| {
            !segment.is_empty()
                && *segment != "."
                && *segment != ".."
                && segment
                    .chars()
                    .all(|c| !c.is_control() && !matches!(c, '?' | '#' | '%' | '\\' | '/'))
        })
}
/// Named nameplate background tints. An unknown name keeps the artwork and drops the tint.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum NameplatePalette {
    /// No tinted background.
    #[default]
    None,
    Crimson,
    Berry,
    Sky,
    Teal,
    Forest,
    BubbleGum,
    Violet,
    Cobalt,
    Clover,
    Lemon,
    White,
    Black,
}
impl NameplatePalette {
    pub fn parse(name: &str) -> Option<Self> {
        Some(match name {
            "none" => Self::None,
            "crimson" => Self::Crimson,
            "berry" => Self::Berry,
            "sky" => Self::Sky,
            "teal" => Self::Teal,
            "forest" => Self::Forest,
            "bubble_gum" => Self::BubbleGum,
            "violet" => Self::Violet,
            "cobalt" => Self::Cobalt,
            "clover" => Self::Clover,
            "lemon" => Self::Lemon,
            "white" => Self::White,
            "black" => Self::Black,
            _ => return None,
        })
    }
    /// The wire name, so a projection can round-trip the palette it read.
    pub fn name(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::Crimson => "crimson",
            Self::Berry => "berry",
            Self::Sky => "sky",
            Self::Teal => "teal",
            Self::Forest => "forest",
            Self::BubbleGum => "bubble_gum",
            Self::Violet => "violet",
            Self::Cobalt => "cobalt",
            Self::Clover => "clover",
            Self::Lemon => "lemon",
            Self::White => "white",
            Self::Black => "black",
        }
    }
    /// The dark and light 0xRRGGBB tints, or `None` when the palette draws no gradient.
    pub fn colors(self) -> Option<[u32; 2]> {
        Some(match self {
            Self::None => return None,
            Self::Crimson => [0x900007, 0xE7040F],
            Self::Berry => [0x893A99, 0xB11FCF],
            Self::Sky => [0x0080B7, 0x56CCFF],
            Self::Teal => [0x086460, 0x7DEED7],
            Self::Forest => [0x2D5401, 0x6AA624],
            Self::BubbleGum => [0xDC3E97, 0xF957B3],
            Self::Violet => [0x730BC8, 0x972FED],
            Self::Cobalt => [0x0131C2, 0x4278FF],
            Self::Clover => [0x047B20, 0x63CD5A],
            Self::Lemon => [0xF6CD12, 0xFED400],
            Self::White => [0xFFFFFF, 0xFFFFFF],
            Self::Black => [0x000000, 0x000000],
        })
    }
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Role {
    pub permissions: Option<String>,
    pub id: String,
    pub name: Option<String>,
    pub color: Option<u64>,
    pub position: Option<i64>,
    pub hoist: Option<bool>,
    pub mentionable: Option<bool>,
    pub managed: Option<bool>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Guild {
    pub owner_id: Option<String>,
    pub unavailable: bool,
    pub id: String,
    pub name: Option<String>,
    pub icon: Option<String>,
    pub roles: Option<Vec<Role>>,
    /// 0 none, 1 low, 2 medium, 3 high, 4 highest.
    pub verification_level: Option<u64>,
    /// 0 all messages, 1 only mentions.
    pub default_message_notifications: Option<u64>,
    /// 0 disabled, 1 members without roles, 2 all members.
    pub explicit_content_filter: Option<u64>,
    pub afk_channel_id: Option<String>,
    /// Seconds of inactivity before the AFK channel pulls a member.
    pub afk_timeout: Option<u64>,
    pub system_channel_id: Option<String>,
    /// Bit 0 suppresses join notifications, bit 1 boost notifications.
    pub system_channel_flags: Option<u64>,
    /// 0 none, 1 elevated.
    pub mfa_level: Option<u64>,
    pub preferred_locale: Option<String>,
    pub banner: Option<String>,
    pub splash: Option<String>,
    pub description: Option<String>,
    pub features: Option<Vec<String>>,
    /// Server boost level, 0...3.
    pub premium_tier: Option<u64>,
    /// How many boosts the server has right now.
    pub premium_subscription_count: Option<u64>,
}
/// Known gateway channel data, not a permission-filtered or complete guild listing.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildChannel {
    pub permission_overwrites: Option<Vec<permissions::PermissionOverwrite>>,
    pub id: String,
    pub guild_id: String,
    /// Raw Discord type, including unknown future values.
    pub kind: Option<u64>,
    pub name: Option<String>,
    pub position: Option<i64>,
    /// Category for ordinary channels; containing channel for threads.
    pub parent_id: Option<String>,
    pub topic: Option<String>,
    pub nsfw: Option<bool>,
    /// Per-user send cooldown in seconds; absent when the gateway omits it.
    pub rate_limit_per_user: Option<u64>,
    pub last_message_id: Option<String>,
    pub flags: Option<u64>,
    pub owner_id: Option<String>,
    pub thread_metadata: Option<ThreadMetadata>,
    /// The current account's own membership of a thread. Absent means the account is not a
    /// member, which is the only thing the gateway ever tells us about membership.
    pub member: Option<ThreadMember>,
    /// Unix seconds at which this voice channel's current session started. Absent means the
    /// channel is empty or Discord has not said; the gateway clears it when the last person
    /// leaves, so it is the only source for a call's duration.
    pub voice_start_time: Option<u64>,
    /// The short status line Discord shows under a voice channel's name. Absent means the
    /// channel has none, which is also what an empty status means: Discord clears it by
    /// sending an empty string, and this stores that as absent so the UI has one case.
    pub voice_status: Option<String>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ThreadMember {
    pub user_id: Option<String>,
    pub join_timestamp: Option<String>,
    pub flags: Option<u64>,
    /// Server nickname or user name, when the roster entry carried the member object.
    pub display_name: Option<String>,
}
/// Who is in one thread. `member_count` is Discord's own total, which can exceed the
/// members it listed, so the two are kept apart rather than derived from each other.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ThreadRoster {
    pub member_count: Option<u64>,
    /// In the order Discord listed them, deduplicated by user id.
    pub members: Vec<ThreadMember>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ThreadMetadata {
    pub archived: Option<bool>,
    pub auto_archive_duration: Option<u64>,
    pub archive_timestamp: Option<String>,
    pub locked: Option<bool>,
    pub invitable: Option<bool>,
    pub create_timestamp: Option<String>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PrivateChannel {
    pub id: String,
    pub name: Option<String>,
    pub kind: Option<u64>,
    pub icon: Option<String>,
    pub is_message_request: bool,
    pub recipient_ids: Vec<String>,
    pub last_message_id: Option<String>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildFolder {
    pub id: Option<String>,
    pub name: Option<String>,
    pub color: Option<u64>,
    pub guild_ids: Vec<String>,
}
/// Discord notification level. Unknown numeric values are retained for forward compatibility.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NotificationLevel {
    All,
    Mentions,
    Nothing,
    Inherit,
    Unknown(u64),
}
impl NotificationLevel {
    pub fn from_raw(value: u64) -> Self {
        match value {
            0 => Self::All,
            1 => Self::Mentions,
            2 => Self::Nothing,
            3 => Self::Inherit,
            n => Self::Unknown(n),
        }
    }
    pub fn raw(self) -> u64 {
        match self {
            Self::All => 0,
            Self::Mentions => 1,
            Self::Nothing => 2,
            Self::Inherit => 3,
            Self::Unknown(n) => n,
        }
    }
}
/// One channel override's mute window. `end_time` is an ISO 8601 timestamp;
/// `None` clears the window while keeping the override.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ChannelMuteConfig {
    pub selected_time_window: u64,
    pub end_time: Option<String>,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ChannelNotificationSettings {
    pub message_notifications: Option<NotificationLevel>,
    pub muted: Option<bool>,
    pub mute_config: Option<ChannelMuteConfig>,
    pub suppress_everyone: Option<bool>,
    pub suppress_roles: Option<bool>,
    /// The account picked this channel, or everything in this category, for its channel list.
    pub opted_in: bool,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildNotificationSettings {
    pub message_notifications: Option<NotificationLevel>,
    pub muted: Option<bool>,
    pub mute_config: Option<ChannelMuteConfig>,
    pub suppress_everyone: Option<bool>,
    pub suppress_roles: Option<bool>,
    pub mobile_push: Option<bool>,
    /// Only the channels the account opted in to are shown in the channel list.
    pub opt_in_channels: Option<bool>,
    pub hide_muted_channels: Option<bool>,
    pub channel_overrides: BTreeMap<String, ChannelNotificationSettings>,
}
/// Borrowed inputs for one incoming guild message, from the same gateway projection.
pub struct GuildNotificationContext<'a> {
    pub guild: Option<&'a GuildNotificationSettings>,
    pub channel: Option<&'a ChannelNotificationSettings>,
    pub category: Option<&'a ChannelNotificationSettings>,
    pub own_roles: Option<&'a [String]>,
}
impl GuildNotificationContext<'_> {
    pub fn mentions_recipient_role(&self, mut mentioned: impl Iterator<Item = u64>) -> bool {
        self.own_roles.is_some_and(|roles| {
            mentioned.any(|id| roles.iter().any(|role| role.parse::<u64>() == Ok(id)))
        })
    }
}

/// The account preferences the client can change. A field stays `None` until the
/// gateway reports it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct UserSettings {
    pub theme: Option<String>,
    pub locale: Option<String>,
    pub message_display_compact: Option<bool>,
    pub inline_attachment_media: Option<bool>,
    pub render_embeds: Option<bool>,
    pub gif_auto_play: Option<bool>,
    pub animate_emoji: Option<bool>,
    /// 0 disabled, 1 members without roles, 2 all members.
    pub explicit_content_filter: Option<u8>,
    pub friend_source_flags: Option<FriendSourceFlags>,
    /// True when DMs from guild members are blocked by default.
    pub default_guilds_restricted: Option<bool>,
    /// The guilds whose members cannot DM the account.
    pub restricted_guilds: Option<Vec<u64>>,
    /// True when message requests from strangers are filtered.
    pub filter_requests: Option<bool>,
    /// The guilds whose message requests are not filtered.
    pub unfiltered_guilds: Option<Vec<u64>>,
    pub allow_accessibility_detection: Option<bool>,
    pub detect_platform_accounts: Option<bool>,
    pub passwordless: Option<bool>,
    pub contact_sync_enabled: Option<bool>,
    pub activity_joining_restricted: Option<bool>,
    pub view_nsfw_guilds: Option<bool>,
    pub view_nsfw_commands: Option<bool>,
    pub developer_mode: Option<bool>,
    pub disable_games_tab: Option<bool>,
    pub enable_tts_command: Option<bool>,
    pub stream_notifications_enabled: Option<bool>,
    pub show_current_game: Option<bool>,
}
/// Who may send the account a direct message. Discord sends this as one object.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct FriendSourceFlags {
    pub all: bool,
    pub mutual_guilds: bool,
    pub mutual_friends: bool,
}
impl FriendSourceFlags {
    /// One `friend_source_flags` object. A payload that is not an object carries nothing.
    fn parse(value: &Value) -> Option<Self> {
        let object = value.as_object()?;
        let flag = |key: &str| object.get(key).and_then(Value::as_bool).unwrap_or(false);
        Some(Self {
            all: flag("all"),
            mutual_guilds: flag("mutual_guilds"),
            mutual_friends: flag("mutual_friends"),
        })
    }
    pub fn body(self) -> Value {
        serde_json::json!({
            "all": self.all,
            "mutual_guilds": self.mutual_guilds,
            "mutual_friends": self.mutual_friends,
        })
    }
}
/// An omitted key leaves the stored preference alone and a supplied one overwrites it.
/// A value of the wrong type is ignored rather than treated as a reset.
fn user_settings(s: &mut AccountSnapshot, v: &Value) {
    let settings = &mut s.user_settings;
    if let Some(theme) = v.get("theme").and_then(Value::as_str) {
        settings.theme = Some(theme.to_owned());
    }
    if let Some(locale) = v.get("locale").and_then(Value::as_str) {
        settings.locale = Some(locale.to_owned());
    }
    if let Some(b) = v.get("message_display_compact").and_then(Value::as_bool) {
        settings.message_display_compact = Some(b);
    }
    if let Some(b) = v.get("inline_attachment_media").and_then(Value::as_bool) {
        settings.inline_attachment_media = Some(b);
    }
    if let Some(b) = v.get("render_embeds").and_then(Value::as_bool) {
        settings.render_embeds = Some(b);
    }
    if let Some(b) = v.get("gif_auto_play").and_then(Value::as_bool) {
        settings.gif_auto_play = Some(b);
    }
    if let Some(b) = v.get("animate_emoji").and_then(Value::as_bool) {
        settings.animate_emoji = Some(b);
    }
    if let Some(level) = v.get("explicit_content_filter").and_then(Value::as_u64)
        && level <= 2
    {
        settings.explicit_content_filter = Some(level as u8);
    }
    if let Some(flags) = v
        .get("friend_source_flags")
        .and_then(FriendSourceFlags::parse)
    {
        settings.friend_source_flags = Some(flags);
    }
    for (key, slot) in [
        (
            "default_guilds_restricted",
            &mut settings.default_guilds_restricted,
        ),
        (
            "allow_accessibility_detection",
            &mut settings.allow_accessibility_detection,
        ),
        (
            "detect_platform_accounts",
            &mut settings.detect_platform_accounts,
        ),
        ("passwordless", &mut settings.passwordless),
        ("contact_sync_enabled", &mut settings.contact_sync_enabled),
        (
            "activity_joining_restricted",
            &mut settings.activity_joining_restricted,
        ),
        ("view_nsfw_guilds", &mut settings.view_nsfw_guilds),
        ("view_nsfw_commands", &mut settings.view_nsfw_commands),
        ("developer_mode", &mut settings.developer_mode),
        ("disable_games_tab", &mut settings.disable_games_tab),
        ("enable_tts_command", &mut settings.enable_tts_command),
        (
            "stream_notifications_enabled",
            &mut settings.stream_notifications_enabled,
        ),
        ("show_current_game", &mut settings.show_current_game),
    ] {
        if let Some(b) = v.get(key).and_then(Value::as_bool) {
            *slot = Some(b);
        }
    }
    if let Some(list) = v.get("restricted_guilds").and_then(Value::as_array) {
        settings.restricted_guilds = Some(
            list.iter()
                .filter_map(|id| id.as_str().and_then(|id| id.parse::<u64>().ok()))
                .filter(|id| *id != 0)
                .collect(),
        );
    }
    if let Some(b) = v.get("filter_requests").and_then(Value::as_bool) {
        settings.filter_requests = Some(b);
    }
    if let Some(list) = v.get("unfiltered_guilds").and_then(Value::as_array) {
        settings.unfiltered_guilds = Some(
            list.iter()
                .filter_map(|id| id.as_str().and_then(|id| id.parse::<u64>().ok()))
                .filter(|id| *id != 0)
                .collect(),
        );
    }
}
fn notification_fields(level: &mut Option<NotificationLevel>, muted: &mut Option<bool>, v: &Value) {
    if let Some(n) = v.get("message_notifications").and_then(Value::as_u64) {
        *level = Some(NotificationLevel::from_raw(n));
    }
    if let Some(b) = v.get("muted").and_then(Value::as_bool) {
        *muted = Some(b);
    }
}
/// A mute window needs a numeric `selected_time_window`; `end_time` is a string or null.
fn mute_config(v: &Value) -> Option<ChannelMuteConfig> {
    let selected_time_window = v.get("selected_time_window").and_then(Value::as_u64)?;
    let end_time = match v.get("end_time") {
        None | Some(Value::Null) => None,
        Some(Value::String(s)) => Some(s.clone()),
        Some(_) => return None,
    };
    Some(ChannelMuteConfig {
        selected_time_window,
        end_time,
    })
}
fn channel_notification_fields(entry: &mut ChannelNotificationSettings, v: &Value) {
    notification_fields(&mut entry.message_notifications, &mut entry.muted, v);
    optional(&mut entry.mute_config, v, "mute_config", mute_config);
    if let Some(b) = v.get("suppress_everyone").and_then(Value::as_bool) {
        entry.suppress_everyone = Some(b);
    }
    if let Some(b) = v.get("suppress_roles").and_then(Value::as_bool) {
        entry.suppress_roles = Some(b);
    }
}
/// `OPT_IN_CHANNELS_ON` in a guild's settings and `OPT_IN_ENABLED` in a channel override. Both
/// come from the community documentation; Discord does not document user settings.
const OPT_IN_CHANNELS_ON: u64 = 1 << 14;
const OPT_IN_ENABLED: u64 = 1 << 12;

/// The `guild_notifications` key for direct and group messages. Discord sends their
/// overrides in one entry whose `guild_id` is an explicit null.
pub const DIRECT_NOTIFICATIONS: &str = "0";

fn guild_notification(s: &mut AccountSnapshot, v: &Value) {
    let id = match v.get("guild_id") {
        Some(Value::Null) => DIRECT_NOTIFICATIONS.to_owned(),
        _ => match field(v, "guild_id") {
            Some(id) => id,
            None => return,
        },
    };
    let g = s.guild_notifications.entry(id).or_default();
    notification_fields(&mut g.message_notifications, &mut g.muted, v);
    optional(&mut g.mute_config, v, "mute_config", mute_config);
    if let Some(b) = v.get("suppress_everyone").and_then(Value::as_bool) {
        g.suppress_everyone = Some(b);
    }
    if let Some(b) = v.get("suppress_roles").and_then(Value::as_bool) {
        g.suppress_roles = Some(b);
    }
    if let Some(b) = v.get("mobile_push").and_then(Value::as_bool) {
        g.mobile_push = Some(b);
    }
    if let Some(flags) = v.get("flags").and_then(Value::as_u64) {
        g.opt_in_channels = Some(flags & OPT_IN_CHANNELS_ON != 0);
    }
    if let Some(b) = v.get("hide_muted_channels").and_then(Value::as_bool) {
        g.hide_muted_channels = Some(b);
    }
    // A supplied array is the complete override list; an omitted one leaves it unchanged.
    if let Some(overrides) = v.get("channel_overrides").and_then(Value::as_array) {
        let mut channels = BTreeMap::new();
        for c in overrides {
            if let Some(id) = field(c, "channel_id") {
                let mut entry = g.channel_overrides.get(&id).cloned().unwrap_or_default();
                channel_notification_fields(&mut entry, c);
                // Discord leaves the flags out when none is set, so a missing field is a choice too.
                let flags = c.get("flags").and_then(Value::as_u64).unwrap_or(0);
                entry.opted_in = flags & OPT_IN_ENABLED != 0;
                channels.insert(id, entry);
            }
        }
        g.channel_overrides = channels;
    }
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Member {
    /// None means roles were omitted, null, or malformed; Some(empty) is known empty.
    pub role_ids: Option<Vec<String>>,
    pub user_id: String,
    pub nick: Option<String>,
    pub avatar: Option<String>,
    /// Server mute and deafen; None when the member payload omits them.
    pub mute: Option<bool>,
    pub deaf: Option<bool>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum MemberListItem {
    Member(String),
    Group { id: String, count: u64 },
}
/// Hard bound on the member list rows of one channel; scrolling stops here.
pub const MEMBER_LIST_LIMIT: usize = 5_000;
/// Rows per subscribed range.
pub const MEMBER_LIST_CHUNK: usize = 100;

/// Sparse indices below [`MEMBER_LIST_LIMIT`]; missing entries are unloaded, not empty.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MemberList {
    pub guild_id: String,
    pub channel_id: String,
    pub list_id: Option<String>,
    pub items: BTreeMap<usize, MemberListItem>,
    pub member_count: Option<u64>,
    pub online_count: Option<u64>,
    /// Members whose range the session no longer subscribes to. They stay on screen but
    /// receive no further updates. Bounded by [`MEMBER_LIST_LIMIT`].
    pub retained: BTreeSet<String>,
    /// Rows the whole list has (one header per group plus its members), when reported.
    pub row_count: Option<u64>,
    /// Newest chunk asked for, and how many times it was asked again.
    pub chunk: u32,
    pub attempt: u32,
}

impl MemberList {
    /// Whether the newest requested chunk needs no more waiting: a row of it arrived, or
    /// the list has since shrunk to end before it.
    pub fn chunk_loaded(&self) -> bool {
        let first = self.chunk as usize * MEMBER_LIST_CHUNK;
        self.items
            .range(first..first + MEMBER_LIST_CHUNK)
            .next()
            .is_some()
            || (first > 0 && self.row_count.is_some_and(|rows| rows <= first as u64))
    }
    /// Whether rows exist past the newest requested chunk and the bound allows asking.
    pub fn has_more(&self) -> bool {
        let next = (self.chunk as usize + 1) * MEMBER_LIST_CHUNK;
        next < MEMBER_LIST_LIMIT && self.row_count.is_some_and(|rows| rows > next as u64)
    }
}
/// Progress of one opcode-8 guild member request.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MemberSync {
    pub nonce: Option<String>,
    pub chunk_count: Option<u64>,
    pub received: std::collections::BTreeSet<u64>,
    pub complete: bool,
    pub truncated: bool,
}
impl MemberSync {
    pub fn received_count(&self) -> usize {
        self.received.len()
    }
}
/// One user's voice presence. A user occupies at most one channel, so the snapshot
/// keys these by user id rather than by channel.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct VoiceState {
    pub user_id: String,
    pub channel_id: Option<String>,
    pub guild_id: Option<String>,
    pub session_id: Option<String>,
    pub mute: Option<bool>,
    pub deaf: Option<bool>,
    pub self_mute: Option<bool>,
    pub self_deaf: Option<bool>,
    pub suppress: Option<bool>,
    /// When the user asked for the microphone on a stage channel, as an ISO 8601 string.
    /// A moderator clears it to grant the request.
    pub request_to_speak: Option<String>,
    /// Microphone activity from the speaking opcode, not part of the voice state payload.
    pub speaking: bool,
    /// Soundboard activity, the second bit of the same speaking bitfield.
    pub speaking_soundboard: bool,
    /// Camera activity, from the `self_video` flag on the voice state payload.
    pub self_video: bool,
    /// Screen-share activity, from the `self_stream` flag on the voice state payload.
    pub self_stream: bool,
}
/// One live screen share. The stream key is what a later `STREAM_DELETE` names, so it is the
/// only stable identity the gateway gives.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Stream {
    pub stream_key: String,
    pub guild_id: Option<String>,
    pub channel_id: Option<String>,
    pub user_id: Option<String>,
    /// How many people are watching, as last reported by a stream dispatch.
    /// Absent means the viewer count is unknown.
    pub viewer_count: Option<u64>,
    /// True while the sharer paused the stream. Absent means Discord has not said.
    pub paused: Option<bool>,
}
/// One live direct-message call. A guild voice channel is described by its voice states
/// alone; a private call is announced by its own event, which is the only place the ringing
/// list appears.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Call {
    pub channel_id: String,
    /// Users Discord is ringing, in the order it named them.
    pub ringing: Vec<String>,
    /// Discord reports a call it cannot describe, such as one in a channel this account may
    /// no longer see.
    pub unavailable: bool,
}
/// A payload without a channel means the user left voice, so the entry is dropped
/// instead of kept as a half-empty record. Malformed payloads are ignored.
fn voice_state(s: &mut AccountSnapshot, guild: Option<&str>, v: &Value) {
    let Some(user_id) = field(v, "user_id") else {
        return;
    };
    let channel_id = match v.get("channel_id") {
        None | Some(Value::Null) => None,
        Some(value) => match string(value) {
            Some(id) => Some(id),
            None => return,
        },
    };
    let Some(channel_id) = channel_id else {
        s.voice_states.remove(&user_id);
        return;
    };
    // READY nests voice states under their guild, so the guild id can be implicit.
    let guild_id = field(v, "guild_id").or_else(|| guild.map(str::to_owned));
    let entry = s
        .voice_states
        .entry(user_id.clone())
        .or_insert_with(|| VoiceState {
            user_id,
            ..Default::default()
        });
    // A move to another channel invalidates the speaking flags, which only the
    // speaking opcode refreshes and which would otherwise stick to the old channel.
    if entry.channel_id.as_deref() != Some(channel_id.as_str()) {
        entry.speaking = false;
        entry.speaking_soundboard = false;
        // A private call names no guild, so the one of the channel before must not stay.
        entry.guild_id = None;
    }
    entry.channel_id = Some(channel_id);
    if guild_id.is_some() {
        entry.guild_id = guild_id;
    }
    assign(&mut entry.session_id, v, "session_id");
    optional(&mut entry.mute, v, "mute", Value::as_bool);
    optional(&mut entry.deaf, v, "deaf", Value::as_bool);
    optional(&mut entry.self_mute, v, "self_mute", Value::as_bool);
    optional(&mut entry.self_deaf, v, "self_deaf", Value::as_bool);
    optional(&mut entry.suppress, v, "suppress", Value::as_bool);
    optional(
        &mut entry.request_to_speak,
        v,
        "request_to_speak_timestamp",
        |v| v.as_str().map(str::to_owned),
    );
    // A payload that omits a flag leaves the stored value alone, so a partial
    // update cannot clear a camera or a screen share that is still running.
    if let Some(value) = v.get("self_video").and_then(Value::as_bool) {
        entry.self_video = value;
    }
    if let Some(value) = v.get("self_stream").and_then(Value::as_bool) {
        entry.self_stream = value;
    }
}
fn project_voice_states(s: &mut AccountSnapshot, guild: Option<&str>, v: &Value) {
    if let Some(states) = v.as_array() {
        for state in states {
            voice_state(s, guild, state);
        }
    }
}
/// The speaking opcode carries no channel, so it only refreshes a user already in
/// voice. A user without a voice state is left alone rather than created.
fn speaking(s: &mut AccountSnapshot, v: &Value) {
    let Some(user_id) = field(v, "user_id") else {
        return;
    };
    let Some(entry) = s.voice_states.get_mut(&user_id) else {
        return;
    };
    // Bit 0 is the microphone, bit 1 a soundboard sound; an absent field means silence.
    let bits = v.get("speaking").and_then(Value::as_u64).unwrap_or(0);
    entry.speaking = bits & 1 != 0;
    entry.speaking_soundboard = bits & 2 != 0;
}
/// Maximum number of relationships retained per READY generation.
pub const MAX_RELATIONSHIPS: usize = 10_000;
/// Safety bound for one guild's synchronized member directory.
pub const MAX_GUILD_MEMBERS: usize = 10_000;
/// Safety bound for one thread's roster. Discord caps a thread far below this, so a larger
/// list is a malformed payload rather than a real one.
pub const MAX_THREAD_ROSTER: usize = 1_000;

/// Relationship type as received from the user gateway.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RelationshipKind {
    Friend,
    Blocked,
    IncomingRequest,
    OutgoingRequest,
    Unknown(u64),
}
impl RelationshipKind {
    pub fn from_raw(value: u64) -> Self {
        match value {
            1 => Self::Friend,
            2 => Self::Blocked,
            3 => Self::IncomingRequest,
            4 => Self::OutgoingRequest,
            n => Self::Unknown(n),
        }
    }
    pub fn raw(self) -> u64 {
        match self {
            Self::Friend => 1,
            Self::Blocked => 2,
            Self::IncomingRequest => 3,
            Self::OutgoingRequest => 4,
            Self::Unknown(n) => n,
        }
    }
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Relationship {
    pub user_id: String,
    /// None means the type has not been supplied.
    pub kind: Option<RelationshipKind>,
    pub nickname: Option<String>,
    /// `user_ignored`: the account hides this user's messages without blocking them.
    pub ignored: bool,
}

fn project_relationship(s: &mut AccountSnapshot, v: &Value) {
    let nested_id = v.get("user").and_then(|u| field(u, "id"));
    let Some(id) = field(v, "id").or_else(|| nested_id.clone()) else {
        return;
    };
    // Do not attach another user's details to this relationship.
    if nested_id.as_deref() == Some(id.as_str())
        && let Some(u) = v.get("user")
    {
        user(s, u);
    }
    if !s.relationships.contains_key(&id) && s.relationships.len() >= MAX_RELATIONSHIPS {
        return;
    }
    let entry = s
        .relationships
        .entry(id.clone())
        .or_insert_with(|| Relationship {
            user_id: id,
            ..Default::default()
        });
    if let Some(kind) = v.get("type").and_then(Value::as_u64) {
        entry.kind = Some(RelationshipKind::from_raw(kind));
    }
    if let Some(ignored) = v.get("user_ignored").and_then(Value::as_bool) {
        entry.ignored = ignored;
    }
    if let Some(nick) = v.get("nickname") {
        if nick.is_null() {
            entry.nickname = None;
        } else if let Some(nick) = nick.as_str() {
            entry.nickname = Some(nick.to_owned());
        }
    }
}

/// Maximum number of channel read states retained per READY generation.
pub const MAX_CHANNEL_READ_STATES: usize = 100_000;

/// Poll results are posted under the poll author's name but do not mark the channel read.
const POLL_RESULT_MESSAGE: u64 = 46;

fn own_message_read(me: Option<&str>, message: &Value) -> bool {
    me.is_some()
        && message
            .get("author")
            .and_then(|author| field(author, "id"))
            .as_deref()
            == me
        && message.get("type").and_then(Value::as_u64) != Some(POLL_RESULT_MESSAGE)
}

/// Moves the marker forward to `message` and clears the pings; never moves it back.
fn advance_read_state(
    states: &mut BTreeMap<String, ChannelReadState>,
    channel: String,
    message: u64,
) {
    let passed = states
        .get(&channel)
        .and_then(|state| state.last_message_id.as_ref()?.parse::<u64>().ok())
        .is_some_and(|marker| marker > message);
    if !passed {
        let ack = serde_json::json!({"message_id": message.to_string()});
        update_read_state(states, channel, &ack, true);
    }
}

/// Server-provided channel read state. Missing fields are unknown, not zero or read.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ChannelReadState {
    pub last_message_id: Option<String>,
    pub mention_count: Option<u64>,
    /// Raw flags, including unrecognized bits.
    pub flags: Option<u64>,
    pub last_pin_timestamp: Option<String>,
    pub last_viewed: Option<u64>,
    /// Messages that pinged the account since READY and are not read yet, oldest first, so that
    /// reading up to one of them leaves the later ones counted.
    pub pings: Vec<u64>,
}

/// Unread ping ids kept per channel. Further ones are still counted.
const MAX_CHANNEL_PINGS: usize = 1_000;

fn update_read_state(
    states: &mut BTreeMap<String, ChannelReadState>,
    id: String,
    v: &Value,
    ack: bool,
) {
    if !states.contains_key(&id) && states.len() >= MAX_CHANNEL_READ_STATES {
        return;
    }
    let state = states.entry(id).or_default();
    // Reading up to or past the marker clears the pings up to that message, and Discord sends no
    // count for it.
    // Only a manual acknowledge (mark as unread) keeps the count it does not mention.
    if ack
        && v.get("manual").and_then(Value::as_bool) != Some(true)
        && let Some(message) = field(v, "message_id").and_then(|id| id.parse::<u64>().ok())
        && state
            .last_message_id
            .as_ref()
            .and_then(|id| id.parse::<u64>().ok())
            .is_none_or(|marker| message >= marker)
    {
        state.pings.retain(|ping| *ping > message);
        state.mention_count = Some(state.pings.len() as u64);
    }
    if let Some(value) = field(v, if ack { "message_id" } else { "last_message_id" }) {
        state.last_message_id = Some(value);
    }
    if let Some(value) = v.get("mention_count").and_then(Value::as_u64) {
        state.mention_count = Some(value);
    }
    if let Some(value) = v.get("flags") {
        if value.is_null() {
            state.flags = None;
        } else if let Some(value) = value.as_u64() {
            state.flags = Some(value);
        }
    }
    if let Some(value) = field(v, "last_pin_timestamp") {
        state.last_pin_timestamp = Some(value);
    }
    if let Some(value) = v.get("last_viewed") {
        if value.is_null() {
            state.last_viewed = None;
        } else if let Some(value) = value.as_u64() {
            state.last_viewed = Some(value);
        }
    }
}

/// Records the application an event names. A payload without a usable id leaves the
/// set untouched; a zero, non-scalar, or non-numeric id is ignored rather than stored.
fn application_id(s: &mut AccountSnapshot, v: &Value, key: &str) {
    let Some(id) = field(v, key).filter(|id| id.parse::<u64>().is_ok_and(|id| id != 0)) else {
        return;
    };
    s.application_ids.insert(id);
}

/// Account preferences used for outbound presence, independent of other sessions' activities.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct OwnPresence {
    pub status: Option<String>,
    pub custom: Option<Activity>,
}

#[derive(Clone, Debug, Default)]
pub struct AccountSnapshot {
    pub read_states: BTreeMap<String, ChannelReadState>,
    pub relationships: BTreeMap<String, Relationship>,
    pub current_user_id: Option<String>,
    /// The signed-in account's Nitro tier (`premium_type`: 0 none, 1 Classic, 2 Nitro,
    /// 3 Basic). `None` until READY or a `USER_UPDATE` for the account reports it.
    pub premium_type: Option<u8>,
    pub users: BTreeMap<String, User>,
    pub guilds: BTreeMap<String, Guild>,
    pub members: BTreeMap<String, BTreeMap<String, Member>>,
    pub member_syncs: BTreeMap<String, MemberSync>,
    /// Keyed by user id: a user can only occupy one voice channel at a time.
    pub voice_states: BTreeMap<String, VoiceState>,
    /// Live screen shares, keyed by stream key. A private call does not set `self_stream` on
    /// its participants, so this is the only signal that someone is streaming there.
    pub streams: BTreeMap<String, Stream>,
    /// Live direct-message calls, keyed by channel id.
    pub calls: BTreeMap<String, Call>,
    pub selected_member_list: Option<MemberList>,
    pub guild_notifications: BTreeMap<String, GuildNotificationSettings>,
    pub private_channels: Vec<PrivateChannel>,
    pub guild_channels: BTreeMap<String, BTreeMap<String, GuildChannel>>,
    pub channel_lists_received: std::collections::BTreeSet<String>,
    pub guild_folders: Vec<GuildFolder>,
    pub guild_positions: Vec<String>,
    /// Applications the account has commands for, as received from the gateway.
    pub application_ids: BTreeSet<String>,
    /// Account preferences as last reported by the gateway.
    pub user_settings: UserSettings,
    pub own_presence: OwnPresence,
    /// Private notes the account keeps about other users, keyed by user id.
    pub notes: BTreeMap<String, String>,
    /// Who is in each thread, keyed by thread id. `THREAD_MEMBER_LIST_UPDATE` is the only
    /// event that names other members; the per-channel `member` object names the account
    /// alone.
    pub thread_rosters: BTreeMap<String, ThreadRoster>,
    /// Whether Discord has said which contacts are around. It names only those who are not
    /// offline.
    pub contact_presences_received: bool,
}
impl AccountSnapshot {
    /// A friend or somebody in a conversation. Discord does not say that such a person is
    /// offline: they are only missing from the presences it sends at the start.
    pub fn contact(&self, id: &str) -> Option<User> {
        let mut user = self.users.get(id)?.clone();
        if user.status.is_none()
            && self.contact_presences_received
            && self.current_user_id.as_deref() != Some(id)
        {
            user.status = Some("offline".into());
        }
        Some(user)
    }
    /// Clones only this guild's known channels. None means the guild is not current.
    /// Positions are ascending, missing positions last, then numeric snowflake (or text).
    /// Parent links remain explicit: this does not flatten categories or infer visibility.
    pub fn guild_channels(&self, guild_id: &str) -> Option<Vec<GuildChannel>> {
        self.guilds.get(guild_id)?;
        let mut channels: Vec<_> = self
            .guild_channels
            .get(guild_id)
            .into_iter()
            .flat_map(|channels| channels.values().cloned())
            .collect();
        // Numeric ids sort before text ids; keys are parsed once per channel.
        channels.sort_by_cached_key(|c| {
            let numeric = c.id.parse::<u64>().ok();
            (
                c.position.is_none(),
                c.position,
                numeric.is_none(),
                numeric,
                c.id.clone(),
            )
        });
        Some(channels)
    }

    pub fn user(&self, id: &str) -> Option<&User> {
        self.users.get(id)
    }
    /// The account's private note about one user, if it has one.
    pub fn note(&self, id: &str) -> Option<&str> {
        self.notes.get(id).map(String::as_str)
    }
    /// Participants of one voice channel. The map is keyed by user id, so the result
    /// is already ordered by user id.
    pub fn voice_states(&self, channel_id: &str) -> Vec<VoiceState> {
        self.voice_states
            .values()
            .filter(|state| state.channel_id.as_deref() == Some(channel_id))
            .cloned()
            .collect()
    }
    /// Live screen shares in one channel, ordered by stream key so the list is stable.
    pub fn channel_streams(&self, channel_id: &str) -> Vec<Stream> {
        self.streams
            .values()
            .filter(|stream| stream.channel_id.as_deref() == Some(channel_id))
            .cloned()
            .collect()
    }
    /// Live direct-message calls, ordered by channel id so the list is stable.
    pub fn calls(&self) -> Vec<Call> {
        self.calls.values().cloned().collect()
    }
    pub fn call(&self, channel_id: &str) -> Option<&Call> {
        self.calls.get(channel_id)
    }
    pub fn current_user(&self) -> Option<&User> {
        self.current_user_id.as_deref().and_then(|id| self.user(id))
    }
    /// The account preferences as last reported by the gateway.
    pub fn user_settings(&self) -> &UserSettings {
        &self.user_settings
    }
    /// Application ids parsed and sorted ascending. Entries that do not parse as a
    /// snowflake are skipped rather than reported as zero.
    pub fn application_ids(&self) -> Vec<u64> {
        let mut ids: Vec<u64> = self
            .application_ids
            .iter()
            .filter_map(|id| id.parse().ok())
            .collect();
        ids.sort_unstable();
        ids
    }
}
#[derive(Default)]
pub struct AccountState {
    inner: RwLock<AccountSnapshot>,
}
#[derive(Clone, PartialEq, Message)]
struct Settings {
    #[prost(message, optional, tag = "11")]
    status: Option<StatusSettings>,
    #[prost(message, optional, tag = "14")]
    folders: Option<Folders>,
    /// Text settings, which carry the explicit-content filter level.
    #[prost(message, optional, tag = "6")]
    text: Option<TextSettings>,
    /// Privacy settings: who may DM this account and who may send a friend request.
    #[prost(message, optional, tag = "8")]
    privacy: Option<PrivacySettings>,
}
#[derive(Clone, PartialEq, Message)]
struct TextSettings {
    #[prost(uint32, optional, tag = "27")]
    spam_filter: Option<u32>,
}
#[derive(Clone, PartialEq, Message)]
struct PrivacySettings {
    /// Guilds where DMs are off. Discord writes this packed, but accepts both encodings.
    #[prost(fixed64, repeated, tag = "3")]
    restricted_guilds: Vec<u64>,
    /// Guilds where message requests are unfiltered.
    #[prost(fixed64, repeated, tag = "16")]
    unfiltered_guilds: Vec<u64>,
    /// Inverted: true means DMs from server members are off.
    #[prost(bool, optional, tag = "4")]
    restricted_dms: Option<bool>,
    #[prost(message, optional, tag = "11")]
    friend_source_flags: Option<UInt32Value>,
    /// Inverted: true means requests from strangers are filtered.
    #[prost(message, optional, tag = "17")]
    filtered_requests: Option<UInt32Value>,
    #[prost(message, optional, tag = "26")]
    game_friend_dms: Option<UInt32Value>,
    #[prost(uint32, optional, tag = "28")]
    game_dms: Option<u32>,
    /// A newer spelling of tag 4 that wins when both are present.
    #[prost(message, optional, tag = "27")]
    restricted_dms_v2: Option<UInt32Value>,
    #[prost(message, optional, tag = "33")]
    personalized_requests: Option<UInt32Value>,
}
#[derive(Clone, PartialEq, Message)]
struct UInt32Value {
    #[prost(uint32, tag = "1")]
    value: u32,
}
#[derive(Clone, PartialEq, Message)]
struct StatusSettings {
    #[prost(message, optional, tag = "3")]
    show_current_game: Option<bool>,
    #[prost(message, optional, tag = "2")]
    custom: Option<CustomStatus>,
    #[prost(message, optional, tag = "1")]
    status: Option<Str>,
}
#[derive(Clone, PartialEq, Message)]
struct CustomStatus {
    #[prost(fixed64, tag = "2")]
    emoji_id: u64,
    #[prost(string, tag = "3")]
    emoji_name: String,
    #[prost(string, tag = "1")]
    text: String,
}
#[derive(Clone, PartialEq, Message)]
struct Folders {
    #[prost(fixed64, repeated, tag = "2")]
    positions: Vec<u64>,
    #[prost(message, repeated, tag = "1")]
    folders: Vec<Folder>,
}
#[derive(Clone, PartialEq, Message)]
struct Folder {
    #[prost(fixed64, repeated, tag = "1")]
    guild_ids: Vec<u64>,
    #[prost(message, optional, tag = "2")]
    id: Option<Int>,
    #[prost(message, optional, tag = "3")]
    name: Option<Str>,
    #[prost(message, optional, tag = "4")]
    color: Option<UInt>,
}
#[derive(Clone, PartialEq, Message)]
struct Int {
    #[prost(int64, tag = "1")]
    value: i64,
}
#[derive(Clone, PartialEq, Message)]
struct UInt {
    #[prost(uint64, tag = "1")]
    value: u64,
}
#[derive(Clone, PartialEq, Message)]
struct Str {
    #[prost(string, tag = "1")]
    value: String,
}
fn string(v: &Value) -> Option<String> {
    v.as_str()
        .map(str::to_owned)
        .or_else(|| v.as_u64().map(|x| x.to_string()))
}
/// The account's Nitro tier from a user object. Absent or out of range reads as unknown.
fn premium_type(v: &Value) -> Option<u8> {
    v.get("premium_type")
        .and_then(Value::as_u64)
        .and_then(|tier| u8::try_from(tier).ok())
}
fn field(v: &Value, key: &str) -> Option<String> {
    v.get(key).and_then(string)
}
fn assign(dst: &mut Option<String>, v: &Value, key: &str) {
    if v.get(key).is_some() {
        *dst = field(v, key);
    }
}
/// The server-settings half of a guild payload. An omitted key leaves the stored value
/// alone and a value of the wrong type is ignored, so a partial `GUILD_UPDATE` cannot
/// blank a setting it did not mention.
fn guild_settings(guild: &mut Guild, v: &Value) {
    for (key, slot) in [
        ("verification_level", &mut guild.verification_level),
        (
            "default_message_notifications",
            &mut guild.default_message_notifications,
        ),
        (
            "explicit_content_filter",
            &mut guild.explicit_content_filter,
        ),
        ("afk_timeout", &mut guild.afk_timeout),
        ("system_channel_flags", &mut guild.system_channel_flags),
        ("mfa_level", &mut guild.mfa_level),
        ("premium_tier", &mut guild.premium_tier),
        (
            "premium_subscription_count",
            &mut guild.premium_subscription_count,
        ),
    ] {
        if let Some(value) = v.get(key).and_then(Value::as_u64) {
            *slot = Some(value);
        }
    }
    for (key, slot) in [
        ("afk_channel_id", &mut guild.afk_channel_id),
        ("system_channel_id", &mut guild.system_channel_id),
        ("preferred_locale", &mut guild.preferred_locale),
        ("banner", &mut guild.banner),
        ("splash", &mut guild.splash),
        ("description", &mut guild.description),
    ] {
        match v.get(key) {
            // An explicit null clears the setting.
            Some(Value::Null) => *slot = None,
            // A string or a numeric id sets it.
            Some(value) => {
                if let Some(text) = string(value) {
                    *slot = Some(text);
                }
            }
            // An omitted key leaves it alone.
            None => {}
        }
    }
    if let Some(features) = v.get("features").and_then(Value::as_array) {
        guild.features = Some(
            features
                .iter()
                .filter_map(|f| f.as_str().map(str::to_owned))
                .collect(),
        );
    }
}
fn roles(v: &Value) -> Option<Vec<Role>> {
    v.get("roles")?.as_array().map(|a| {
        a.iter()
            .filter_map(|r| {
                Some(Role {
                    id: field(r, "id")?,
                    permissions: r.get("permissions").and_then(permissions::raw_bitfield),
                    name: field(r, "name"),
                    color: r.get("color").and_then(Value::as_u64),
                    position: r.get("position").and_then(Value::as_i64),
                    hoist: r.get("hoist").and_then(Value::as_bool),
                    mentionable: r.get("mentionable").and_then(Value::as_bool),
                    managed: r.get("managed").and_then(Value::as_bool),
                })
            })
            .collect()
    })
}
fn user(s: &mut AccountSnapshot, v: &Value) {
    let Some(id) = field(v, "id") else { return };
    let u = s.users.entry(id.clone()).or_insert_with(|| User {
        id,
        ..Default::default()
    });
    assign(&mut u.username, v, "username");
    assign(&mut u.display_name, v, "global_name");
    assign(&mut u.avatar, v, "avatar");
    if let Some(x) = v.get("bot") {
        u.bot = x.as_bool();
    }
    if let Some(x) = v.get("premium_type").and_then(Value::as_u64) {
        u.premium_type = Some(x);
    }
    optional(
        &mut u.avatar_decoration,
        v,
        "avatar_decoration_data",
        avatar_decoration,
    );
    optional(&mut u.name_style, v, "display_name_styles", name_style);
    // An object that is present is authoritative: a disabled or unusable tag clears the old one.
    match v.get("primary_guild").or_else(|| v.get("clan")) {
        Some(Value::Null) => u.guild_tag = None,
        Some(tag) => u.guild_tag = guild_tag(tag),
        None => {}
    }
    match v.get("collectibles") {
        Some(Value::Null) => u.nameplate = None,
        Some(collectibles) => optional(&mut u.nameplate, collectibles, "nameplate", nameplate),
        None => {}
    }
}
/// Reads one `primary_guild` object. A disabled or unusable tag yields `None`.
fn guild_tag(v: &Value) -> Option<GuildTag> {
    GuildTag::from_parts(
        field(v, "identity_guild_id").and_then(|id| id.parse().ok()),
        v.get("identity_enabled").and_then(Value::as_bool),
        v.get("tag").and_then(Value::as_str),
        v.get("badge").and_then(Value::as_str),
    )
}
/// Reads one `display_name_styles` object. A style without a usable colour yields `None`, so a
/// partial payload never clears a style that is already known.
fn name_style(v: &Value) -> Option<NameStyle> {
    let colors: Vec<u32> = v
        .get("colors")?
        .as_array()?
        .iter()
        .filter_map(Value::as_i64)
        .filter_map(|color| u32::try_from(color).ok())
        .collect();
    let style = NameStyle {
        font: v.get("font_id").and_then(Value::as_u64).unwrap_or(0) as u32,
        effect: NameEffect::from_id(v.get("effect_id").and_then(Value::as_u64).unwrap_or(0) as u32),
        colors,
    };
    style.valid().then_some(style)
}
/// Reads one `collectibles.nameplate` object. A missing or unusable asset yields `None`, so a
/// partial payload never clears a nameplate that is already known.
fn nameplate(v: &Value) -> Option<Nameplate> {
    let nameplate = Nameplate {
        asset: field(v, "asset")?,
        sku: field(v, "sku_id").unwrap_or_default(),
        label: field(v, "label").unwrap_or_default(),
        // An unknown palette still shows the artwork, without a tinted background.
        palette: v
            .get("palette")
            .and_then(Value::as_str)
            .and_then(NameplatePalette::parse)
            .unwrap_or_default(),
        expires_at: v.get("expires_at").and_then(Value::as_u64),
    };
    nameplate.valid().then_some(nameplate)
}
/// Reads one `avatar_decoration_data` object. A missing or unusable asset yields `None`, so a
/// partial payload never clears a decoration that is already known.
fn avatar_decoration(v: &Value) -> Option<AvatarDecoration> {
    let decoration = AvatarDecoration {
        asset: field(v, "asset")?,
        sku: field(v, "sku_id").unwrap_or_default(),
        expires_at: v.get("expires_at").and_then(Value::as_u64),
    };
    decoration.valid().then_some(decoration)
}
fn presence(s: &mut AccountSnapshot, v: &Value) {
    if let Some(u) = v.get("user") {
        user(s, u);
    }
    let Some(id) = v
        .get("user")
        .and_then(|u| field(u, "id"))
        .or_else(|| field(v, "user_id"))
    else {
        return;
    };
    let u = s.users.entry(id.clone()).or_insert_with(|| User {
        id,
        ..Default::default()
    });
    assign(&mut u.status, v, "status");
    if let Some(activities) = v.get("activities").and_then(Value::as_array) {
        u.activities = activities.iter().map(activity).collect();
    }
}
fn activity(v: &Value) -> Activity {
    Activity {
        kind: v.get("type").and_then(Value::as_u64),
        name: field(v, "name"),
        state: field(v, "state"),
        details: field(v, "details"),
        url: field(v, "url"),
        emoji: v.get("emoji").and_then(activity_emoji),
        assets: v.get("assets").and_then(activity_assets),
        timestamps: v.get("timestamps").and_then(activity_timestamps),
        party: v.get("party").and_then(activity_party),
        buttons: v
            .get("buttons")
            .and_then(Value::as_array)
            .map(|a| a.iter().filter_map(activity_button).collect())
            .unwrap_or_default(),
        application_id: field(v, "application_id"),
        sync_id: field(v, "sync_id"),
    }
}
// A sub-object that is not an object leaves the field absent instead of failing the activity.
fn activity_emoji(v: &Value) -> Option<ActivityEmoji> {
    Some(ActivityEmoji {
        name: field(v, "name")?,
        id: field(v, "id"),
        animated: v.get("animated").and_then(Value::as_bool),
    })
}
fn activity_assets(v: &Value) -> Option<ActivityAssets> {
    if !v.is_object() {
        return None;
    }
    Some(ActivityAssets {
        large_image: field(v, "large_image"),
        large_text: field(v, "large_text"),
        small_image: field(v, "small_image"),
        small_text: field(v, "small_text"),
    })
}
fn activity_timestamps(v: &Value) -> Option<ActivityTimestamps> {
    if !v.is_object() {
        return None;
    }
    Some(ActivityTimestamps {
        start: v.get("start").and_then(epoch_millis),
        end: v.get("end").and_then(epoch_millis),
    })
}
fn activity_party(v: &Value) -> Option<ActivityParty> {
    if !v.is_object() {
        return None;
    }
    let size = v.get("size").and_then(Value::as_array);
    Some(ActivityParty {
        id: field(v, "id"),
        current: size.and_then(|s| s.first()).and_then(Value::as_u64),
        max: size.and_then(|s| s.get(1)).and_then(Value::as_u64),
    })
}
fn activity_button(v: &Value) -> Option<ActivityButton> {
    Some(ActivityButton {
        label: field(v, "label")?,
        url: field(v, "url")?,
    })
}
// Discord sends epoch milliseconds as numbers, but some clients stringify them.
fn epoch_millis(v: &Value) -> Option<u64> {
    v.as_u64()
        .or_else(|| v.as_str().and_then(|s| s.parse().ok()))
}
fn presences(s: &mut AccountSnapshot, v: &Value) {
    if let Some(a) = v.as_array() {
        for x in a {
            if x.is_array() {
                presences(s, x)
            } else {
                presence(s, x)
            }
        }
    } else if v.get("user").is_some() || v.get("user_id").is_some() {
        presence(s, v);
    } else if let Some(o) = v.as_object() {
        for x in o.values() {
            presences(s, x);
        }
    }
}
/// Whether a member bypasses `MAX_GUILD_MEMBERS`: the signed-in account, or a row of the
/// bounded visible member list for that guild.
fn member_exempt(s: &AccountSnapshot, guild: &str, id: &str) -> bool {
    s.current_user_id.as_deref() == Some(id)
        || s.selected_member_list.as_ref().is_some_and(|list| {
            list.guild_id == guild
                && (list.retained.contains(id)
                    || list
                        .items
                        .values()
                        .any(|item| matches!(item, MemberListItem::Member(m) if m == id)))
        })
}
fn member(s: &mut AccountSnapshot, guild: &str, v: &Value) -> Option<String> {
    member_with(s, guild, v, false)
}
/// `listed`: the row comes from the visible member list itself, so the cap does not apply.
fn member_with(s: &mut AccountSnapshot, guild: &str, v: &Value, listed: bool) -> Option<String> {
    let id = v
        .get("user")
        .and_then(|u| field(u, "id"))
        .or_else(|| field(v, "user_id"))?;
    if let Some(u) = v.get("user") {
        user(s, u);
    }
    let exempt = listed || member_exempt(s, guild, &id);
    let members = s.members.entry(guild.to_owned()).or_default();
    if !exempt && !members.contains_key(&id) && members.len() >= MAX_GUILD_MEMBERS {
        // The user stays known; only the member projection is capped.
        if let Some(p) = v.get("presence") {
            presence(s, p);
        }
        return Some(id);
    }
    let m = members.entry(id.clone()).or_insert_with(|| Member {
        user_id: id.clone(),
        ..Default::default()
    });
    assign(&mut m.nick, v, "nick");
    assign(&mut m.avatar, v, "avatar");
    optional(&mut m.mute, v, "mute", Value::as_bool);
    optional(&mut m.deaf, v, "deaf", Value::as_bool);
    if let Some(value) = v.get("roles") {
        m.role_ids = value
            .as_array()
            .and_then(|a| a.iter().map(string).collect());
    }
    if let Some(p) = v.get("presence") {
        presence(s, p);
    }
    Some(id)
}
fn list_item(s: &mut AccountSnapshot, guild: &str, v: &Value) -> Option<MemberListItem> {
    if let Some(m) = v.get("member") {
        return member_with(s, guild, m, true).map(MemberListItem::Member);
    }
    let g = v.get("group")?;
    Some(MemberListItem::Group {
        id: field(g, "id")?,
        count: g.get("count")?.as_u64()?,
    })
}
fn member_chunk(s: &mut AccountSnapshot, v: &Value) {
    let Some(guild) = field(v, "guild_id") else {
        return;
    };
    let nonce = field(v, "nonce");
    {
        let sync = s.member_syncs.entry(guild.clone()).or_default();
        if let (Some(current), Some(incoming)) = (&sync.nonce, &nonce)
            && current != incoming
        {
            // A chunk from an older request must not extend the current sync.
            return;
        }
        if sync.nonce.is_none() {
            sync.nonce = nonce;
        }
    }
    let mut truncated = false;
    let mut answered = Vec::new();
    if let Some(members) = v.get("members").and_then(Value::as_array) {
        for m in members {
            let id = m
                .get("user")
                .and_then(|u| field(u, "id"))
                .or_else(|| field(m, "user_id"));
            let exists = id
                .as_ref()
                .is_some_and(|id| s.members.get(&guild).is_some_and(|g| g.contains_key(id)));
            let exempt = id.as_deref().is_some_and(|id| member_exempt(s, &guild, id));
            if !exists
                && !exempt
                && s.members.get(&guild).map_or(0, |g| g.len()) >= MAX_GUILD_MEMBERS
            {
                truncated = true;
                continue;
            }
            answered.extend(member(s, &guild, m));
        }
    }
    if let Some(p) = v.get("presences") {
        presences(s, p);
        // Discord names only the members who are not offline, so the rest of an answer that
        // covers presences are. Without the list nothing is known about them, and an empty one
        // is no reason to doubt a status that is.
        if let Some(present) = p.as_array() {
            let present: std::collections::HashSet<_> = present
                .iter()
                .filter_map(|p| {
                    p.get("user")
                        .and_then(|u| field(u, "id"))
                        .or_else(|| field(p, "user_id"))
                })
                .collect();
            let me = s.current_user_id.clone();
            for id in &answered {
                if present.contains(id) || me.as_ref() == Some(id) {
                    continue;
                }
                if let Some(user) = s.users.get_mut(id)
                    && (user.status.is_none() || !present.is_empty())
                {
                    user.status = Some("offline".into());
                    user.activities.clear();
                }
            }
        }
    }
    let sync = s.member_syncs.entry(guild).or_default();
    sync.truncated |= truncated;
    if let Some(index) = v.get("chunk_index").and_then(Value::as_u64) {
        sync.received.insert(index);
    }
    if let Some(count) = v.get("chunk_count").and_then(Value::as_u64) {
        sync.chunk_count = Some(count);
        if count == 0 || (0..count).all(|index| sync.received.contains(&index)) {
            sync.complete = true;
        }
    }
}

fn member_list_update(s: &mut AccountSnapshot, v: &Value) {
    let Some(guild) = field(v, "guild_id") else {
        return;
    };
    let Some(mut list) = s.selected_member_list.take() else {
        return;
    };
    if list.guild_id != guild || (list.list_id.is_some() && field(v, "id") != list.list_id) {
        s.selected_member_list = Some(list);
        return;
    }
    if list.list_id.is_none() {
        list.list_id = field(v, "id");
    }
    if let Some(n) = v.get("member_count").and_then(Value::as_u64) {
        list.member_count = Some(n);
    }
    if let Some(n) = v.get("online_count").and_then(Value::as_u64) {
        list.online_count = Some(n);
    }
    let index = |v: &Value| {
        v.as_u64()
            .and_then(|n| usize::try_from(n).ok())
            .filter(|n| *n <= 100_000)
    };
    if let Some(groups) = v.get("groups").and_then(Value::as_array) {
        list.row_count = Some(groups.iter().fold(0u64, |rows, group| {
            rows.saturating_add(group.get("count").and_then(Value::as_u64).unwrap_or(0))
                .saturating_add(1)
        }));
    }
    if let Some(ops) = v.get("ops").and_then(Value::as_array) {
        for op in ops {
            match op.get("op").and_then(Value::as_str) {
                Some("SYNC") => {
                    let Some(r) = op
                        .get("range")
                        .and_then(Value::as_array)
                        .filter(|r| r.len() == 2)
                    else {
                        continue;
                    };
                    let (Some(a), Some(b)) = (index(&r[0]), index(&r[1])) else {
                        continue;
                    };
                    let Some(items) = op.get("items").and_then(Value::as_array) else {
                        continue;
                    };
                    // A list that ends inside the range is answered with the rows it has, and
                    // nothing comes after them.
                    if b < a || items.len() > b - a + 1 {
                        continue;
                    }
                    list.items
                        .retain(|i, _| *i < a + items.len() || items.len() > b - a);
                    for (i, item) in items
                        .iter()
                        .enumerate()
                        .take(MEMBER_LIST_LIMIT.saturating_sub(a))
                    {
                        if let Some(item) = list_item(s, &guild, item) {
                            list.items.insert(a + i, item);
                        } else {
                            list.items.remove(&(a + i));
                        }
                    }
                }
                // Rows the session no longer subscribes to stop being updated.
                Some("INVALIDATE") => {
                    let range = op.get("range").and_then(Value::as_array);
                    let (Some(a), Some(b)) = (
                        range.and_then(|r| r.first()).and_then(index),
                        range.and_then(|r| r.get(1)).and_then(index),
                    ) else {
                        continue;
                    };
                    let MemberList {
                        items, retained, ..
                    } = &mut list;
                    items.retain(|i, item| {
                        if *i < a || *i > b {
                            return true;
                        }
                        if let MemberListItem::Member(id) = item
                            && retained.len() < MEMBER_LIST_LIMIT
                        {
                            retained.insert(id.clone());
                        }
                        false
                    });
                }
                Some("INSERT") => {
                    let Some(i) = op.get("index").and_then(index) else {
                        continue;
                    };
                    if i >= MEMBER_LIST_LIMIT {
                        continue;
                    }
                    let Some(item) = op.get("item").and_then(|v| list_item(s, &guild, v)) else {
                        continue;
                    };
                    list.items = list
                        .items
                        .into_iter()
                        .filter_map(|(k, v)| {
                            if k >= i {
                                k.checked_add(1)
                                    .filter(|n| *n < MEMBER_LIST_LIMIT)
                                    .map(|n| (n, v))
                            } else {
                                Some((k, v))
                            }
                        })
                        .collect();
                    list.items.insert(i, item);
                }
                Some("UPDATE") => {
                    let Some(i) = op.get("index").and_then(index) else {
                        continue;
                    };
                    if list.items.contains_key(&i)
                        && let Some(item) = op.get("item").and_then(|v| list_item(s, &guild, v))
                    {
                        list.items.insert(i, item);
                    }
                }
                Some("DELETE") => {
                    let Some(i) = op.get("index").and_then(index) else {
                        continue;
                    };
                    list.items = list
                        .items
                        .into_iter()
                        .filter_map(|(k, v)| {
                            if k == i {
                                None
                            } else if k > i {
                                Some((k - 1, v))
                            } else {
                                Some((k, v))
                            }
                        })
                        .collect();
                }
                _ => {}
            }
        }
    }
    // A member who is live again, in any subscribed row, is no longer a retained one.
    for item in list.items.values() {
        if let MemberListItem::Member(id) = item {
            list.retained.remove(id);
        }
    }
    s.selected_member_list = Some(list);
}
// Missing fields preserve known values; explicit null clears nullable metadata.
fn optional<T>(dst: &mut Option<T>, v: &Value, key: &str, parse: impl FnOnce(&Value) -> Option<T>) {
    if let Some(value) = v.get(key) {
        if value.is_null() {
            *dst = None;
        } else if let Some(value) = parse(value) {
            *dst = Some(value);
        }
    }
}
/// `THREAD_LIST_SYNC` is authoritative for the threads of the channels it names. A thread
/// flagged as obfuscated is one the account may no longer see, so it is removed rather than
/// kept; every other thread is upserted. Threads the sync does not mention are left alone,
/// because the event scopes itself to `channel_ids` and a thread outside that scope is not
/// being revoked.
fn thread_list_sync(s: &mut AccountSnapshot, v: &Value) {
    let Some(guild) = field(v, "guild_id") else {
        return;
    };
    if !s.guilds.contains_key(&guild) {
        return;
    }
    let Some(threads) = v.get("threads").and_then(Value::as_array) else {
        return;
    };
    for thread in threads {
        let Some(id) = field(thread, "id") else {
            continue;
        };
        // Only a thread channel can appear here, and it must hang off a parent that is not
        // itself.
        if !matches!(thread.get("type").and_then(Value::as_u64), Some(10..=12))
            || field(thread, "parent_id").is_none_or(|parent| parent == id)
            || field(thread, "guild_id").is_some_and(|other| other != guild)
        {
            continue;
        }
        // Bit 17 marks a thread the account may no longer see.
        if thread
            .get("flags")
            .and_then(Value::as_u64)
            .is_some_and(|flags| flags & (1 << 17) != 0)
        {
            s.read_states.remove(&id);
            if let Some(channels) = s.guild_channels.get_mut(&guild) {
                channels.remove(&id);
            }
            continue;
        }
        // A visible sync entry can omit flags. Clear only the stale visibility bit.
        if thread.get("flags").and_then(Value::as_u64).is_none()
            && let Some(flags) =
                s.guild_channels
                    .get_mut(&guild)
                    .and_then(|channels| channels.get_mut(&id))
                    .filter(|channel| {
                        channel.kind.is_none_or(|kind| {
                            Some(kind) == thread.get("type").and_then(Value::as_u64)
                        }) && channel.parent_id.as_ref().is_none_or(|parent| {
                            Some(parent) == field(thread, "parent_id").as_ref()
                        })
                    })
                    .and_then(|channel| channel.flags.as_mut())
        {
            *flags &= !(1 << 17);
        }
        guild_channel(s, &guild, thread);
    }
}

/// The account's own membership of one thread changed. Only the current account is tracked:
/// the gateway reports other members' joins too, and none of them change what this client
/// may show.
fn thread_members_update(s: &mut AccountSnapshot, v: &Value) {
    let (Some(guild), Some(id)) = (field(v, "guild_id"), field(v, "id")) else {
        return;
    };
    let Some(me) = s.current_user_id.clone() else {
        return;
    };
    let Some(channel) = s
        .guild_channels
        .get_mut(&guild)
        .and_then(|channels| channels.get_mut(&id))
    else {
        return;
    };
    let removed = v
        .get("removed_member_ids")
        .and_then(Value::as_array)
        .is_some_and(|ids| ids.iter().any(|other| other.as_str() == Some(me.as_str())));
    if removed {
        channel.member = None;
        return;
    }
    let added = v
        .get("added_members")
        .and_then(Value::as_array)
        .and_then(|members| {
            members
                .iter()
                .find(|member| field(member, "user_id").as_deref() == Some(me.as_str()))
        });
    if let Some(member) = added {
        let m = channel.member.get_or_insert_default();
        m.user_id = Some(me);
        optional(&mut m.join_timestamp, member, "join_timestamp", string);
        optional(&mut m.flags, member, "flags", Value::as_u64);
    }
}

/// The account joined or left one thread, reported as a single member object.
fn thread_member_update(s: &mut AccountSnapshot, v: &Value) {
    let (Some(guild), Some(id)) = (field(v, "guild_id"), field(v, "id")) else {
        return;
    };
    let Some(me) = s.current_user_id.clone() else {
        return;
    };
    if field(v, "user_id").as_deref() != Some(me.as_str()) {
        return;
    }
    let Some(channel) = s
        .guild_channels
        .get_mut(&guild)
        .and_then(|channels| channels.get_mut(&id))
    else {
        return;
    };
    let m = channel.member.get_or_insert_default();
    m.user_id = Some(me);
    optional(&mut m.join_timestamp, v, "join_timestamp", string);
    optional(&mut m.flags, v, "flags", Value::as_u64);
}

/// The whole roster of one thread. This is the only event that names other members of a
/// thread: `THREAD_MEMBERS_UPDATE` reports joins and leaves but the client only tracks its
/// own, and the per-channel `member` object is the account alone.
///
/// The thread must already be a known channel in a known guild, for the same reason the
/// other thread events require it: a roster is not a source for the channel list. Entries
/// without a user id are dropped, and a repeated user id keeps its first position.
fn thread_member_list_update(s: &mut AccountSnapshot, v: &Value) {
    let (Some(guild), Some(id)) = (field(v, "guild_id"), field(v, "id")) else {
        return;
    };
    if !s
        .guild_channels
        .get(&guild)
        .is_some_and(|channels| channels.contains_key(&id))
    {
        return;
    }
    let mut roster = ThreadRoster {
        member_count: v.get("member_count").and_then(Value::as_u64),
        members: Vec::new(),
    };
    let mut seen = std::collections::BTreeSet::new();
    for entry in v
        .get("members")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let Some(user) = field(entry, "user_id") else {
            continue;
        };
        if roster.members.len() >= MAX_THREAD_ROSTER || !seen.insert(user.clone()) {
            continue;
        }
        let mut member = ThreadMember {
            user_id: Some(user),
            ..Default::default()
        };
        optional(&mut member.join_timestamp, entry, "join_timestamp", string);
        optional(&mut member.flags, entry, "flags", Value::as_u64);
        member.display_name = roster_display_name(entry);
        roster.members.push(member);
    }
    s.thread_rosters.insert(id, roster);
}

fn roster_display_name(entry: &Value) -> Option<String> {
    let member = entry.get("member")?;
    let user = member.get("user");
    [
        member.get("nick"),
        user.and_then(|u| u.get("global_name")),
        user.and_then(|u| u.get("username")),
    ]
    .into_iter()
    .flatten()
    .filter_map(Value::as_str)
    .find(|name| !name.is_empty() && name.len() <= 128)
    .map(str::to_owned)
}

/// A screen share started or ended. The stream key is the identity; a key longer than the
/// gateway's own bound is refused rather than stored, so a malformed payload cannot grow the
/// map without limit.
fn stream_lifecycle(s: &mut AccountSnapshot, v: &Value, started: bool) {
    let Some(key) = field(v, "stream_key") else {
        return;
    };
    if key.len() > 128 {
        return;
    }
    if !started {
        s.streams.remove(&key);
        return;
    }
    let mut parts = key.split(':');
    let parsed = (|| {
        let guild = match parts.next()? {
            "guild" => Some(parts.next()?),
            "call" => None,
            _ => return None,
        };
        let channel = parts.next()?;
        let user = parts.next()?;
        let usable = |value: &str| value.parse::<u64>().is_ok_and(|id| id != 0);
        (parts.next().is_none() && guild.is_none_or(usable) && usable(channel) && usable(user))
            .then_some((guild, channel, user))
    })();
    let (guild, channel, user) = parsed
        .map(|(guild, channel, user)| (guild, Some(channel), Some(user)))
        .unwrap_or_default();
    let entry = s.streams.entry(key.clone()).or_insert_with(|| Stream {
        stream_key: key.clone(),
        ..Default::default()
    });
    for (slot, field, fallback) in [
        (&mut entry.guild_id, "guild_id", guild),
        (&mut entry.channel_id, "channel_id", channel),
        (&mut entry.user_id, "user_id", user),
    ] {
        optional(slot, v, field, string);
        if slot.is_none() {
            *slot = fallback.map(str::to_owned);
        }
    }
    stream_metadata(entry, v);
}

/// A live stream's viewer count or pause state changed. The create carries the identity, so
/// an update for a key this client never saw is ignored rather than inventing a stream.
fn stream_update(s: &mut AccountSnapshot, v: &Value) {
    let Some(key) = field(v, "stream_key") else {
        return;
    };
    let Some(entry) = s.streams.get_mut(&key) else {
        return;
    };
    stream_metadata(entry, v);
}

fn stream_metadata(entry: &mut Stream, v: &Value) {
    match v.get("viewer_ids") {
        Some(Value::Array(viewers)) => entry.viewer_count = Some(viewers.len() as u64),
        Some(Value::Null) => entry.viewer_count = Some(0),
        _ => optional(&mut entry.viewer_count, v, "viewer_count", Value::as_u64),
    }
    optional(&mut entry.paused, v, "paused", Value::as_bool);
}

/// A direct-message call started, changed or ended. The payload carries the participants as
/// voice states, which is the only place a private call's roster arrives: a private call has
/// no guild, so no `VOICE_STATE_UPDATE` names it.
fn call_lifecycle(s: &mut AccountSnapshot, v: &Value, ended: bool) {
    let Some(channel) = field(v, "channel_id") else {
        return;
    };
    if ended {
        s.calls.remove(&channel);
        // The call is over, so nobody is in it. Leaving the states behind would keep a
        // roster for a channel that no longer has a call.
        s.voice_states
            .retain(|_, state| state.channel_id.as_deref() != Some(channel.as_str()));
        return;
    }
    let entry = s.calls.entry(channel.clone()).or_insert_with(|| Call {
        channel_id: channel,
        ..Default::default()
    });
    if let Some(ringing) = v.get("ringing").and_then(Value::as_array) {
        entry.ringing = ringing.iter().filter_map(string).take(100).collect();
    }
    if let Some(unavailable) = v.get("unavailable").and_then(Value::as_bool) {
        entry.unavailable = unavailable;
    }
    project_voice_states(s, None, v.get("voice_states").unwrap_or(&Value::Null));
}

fn guild_channel(s: &mut AccountSnapshot, guild_id: &str, v: &Value) {
    let Some(id) = field(v, "id") else { return };
    if !s.guilds.contains_key(guild_id)
        || matches!(v.get("type").and_then(Value::as_u64), Some(1 | 3))
        || field(v, "guild_id").is_some_and(|id| id != guild_id)
    {
        return;
    }
    let c = s
        .guild_channels
        .entry(guild_id.into())
        .or_default()
        .entry(id.clone())
        .or_insert_with(|| GuildChannel {
            id,
            guild_id: guild_id.into(),
            ..Default::default()
        });
    if let Some(value) = v.get("permission_overwrites") {
        c.permission_overwrites = permissions::parse_overwrites(value);
    }
    optional(&mut c.kind, v, "type", Value::as_u64);
    optional(&mut c.name, v, "name", string);
    optional(&mut c.position, v, "position", Value::as_i64);
    optional(&mut c.parent_id, v, "parent_id", string);
    optional(&mut c.topic, v, "topic", string);
    optional(&mut c.nsfw, v, "nsfw", Value::as_bool);
    optional(
        &mut c.rate_limit_per_user,
        v,
        "rate_limit_per_user",
        Value::as_u64,
    );
    optional(&mut c.last_message_id, v, "last_message_id", string);
    optional(&mut c.flags, v, "flags", Value::as_u64);
    optional(&mut c.owner_id, v, "owner_id", string);
    if let Some(metadata) = v.get("thread_metadata") {
        if metadata.is_null() {
            c.thread_metadata = None;
        } else if metadata.is_object() {
            let m = c.thread_metadata.get_or_insert_default();
            optional(&mut m.archived, metadata, "archived", Value::as_bool);
            optional(
                &mut m.auto_archive_duration,
                metadata,
                "auto_archive_duration",
                Value::as_u64,
            );
            optional(
                &mut m.archive_timestamp,
                metadata,
                "archive_timestamp",
                string,
            );
            optional(&mut m.locked, metadata, "locked", Value::as_bool);
            optional(&mut m.invitable, metadata, "invitable", Value::as_bool);
            optional(
                &mut m.create_timestamp,
                metadata,
                "create_timestamp",
                string,
            );
        }
    }
    if let Some(member) = v.get("member") {
        if member.is_null() {
            c.member = None;
        } else if member.is_object() {
            let m = c.member.get_or_insert_default();
            optional(&mut m.user_id, member, "user_id", string);
            optional(&mut m.join_timestamp, member, "join_timestamp", string);
            optional(&mut m.flags, member, "flags", Value::as_u64);
        }
    }
    // A channel object carries the start time only while the channel is in use, so an
    // explicit null clears it and an absent key leaves what we already know.
    if let Some(start) = v.get("voice_start_time") {
        c.voice_start_time = start.as_u64().filter(|s| *s > 0);
    }
    // The status is the same shape: an explicit null or an empty string clears it, and an
    // absent key leaves what we already know.
    if let Some(status) = v.get("status") {
        c.voice_status = status
            .as_str()
            .filter(|text| !text.is_empty())
            .map(str::to_owned);
    }
}

/// A voice channel's session started or ended. The payload names one channel, and a null
/// start time means the channel emptied.
fn voice_start_time(s: &mut AccountSnapshot, v: &Value) {
    let (Some(guild), Some(channel)) = (field(v, "guild_id"), field(v, "id")) else {
        return;
    };
    let start = v
        .get("voice_start_time")
        .and_then(Value::as_u64)
        .filter(|s| *s > 0);
    if let Some(c) = s
        .guild_channels
        .get_mut(&guild)
        .and_then(|channels| channels.get_mut(&channel))
    {
        c.voice_start_time = start;
    }
}

/// A voice channel's status line changed. The payload names one channel; an empty status
/// clears it, which is stored as absent so the UI has one case to render.
fn voice_status(s: &mut AccountSnapshot, v: &Value) {
    let (Some(guild), Some(channel)) = (field(v, "guild_id"), field(v, "id")) else {
        return;
    };
    let status = v
        .get("status")
        .and_then(Value::as_str)
        .filter(|text| !text.is_empty())
        .map(str::to_owned);
    if let Some(c) = s
        .guild_channels
        .get_mut(&guild)
        .and_then(|channels| channels.get_mut(&channel))
    {
        c.voice_status = status;
    }
}

/// A batch of channel start times for one guild. Discord sends this on connect so a client
/// that joins a busy guild knows how long each call has been running.
fn channel_info(s: &mut AccountSnapshot, v: &Value) {
    let Some(guild) = field(v, "guild_id") else {
        return;
    };
    let Some(channels) = v.get("channels").and_then(Value::as_array) else {
        return;
    };
    // A guild cannot have more channels than this, so a longer array is a broken payload
    // rather than a big guild.
    if channels.len() > 500 {
        return;
    }
    for entry in channels {
        let Some(channel) = field(entry, "id") else {
            continue;
        };
        let start = entry
            .get("voice_start_time")
            .and_then(Value::as_u64)
            .filter(|s| *s > 0);
        if let Some(c) = s
            .guild_channels
            .get_mut(&guild)
            .and_then(|channels| channels.get_mut(&channel))
        {
            c.voice_start_time = start;
        }
    }
}
fn guild_channel_lists(s: &mut AccountSnapshot, guild_id: &str, v: &Value) {
    if v.get("channels").is_some_and(Value::is_array) {
        s.channel_lists_received.insert(guild_id.into());
    }
    for key in ["channels", "threads"] {
        if let Some(channels) = v.get(key).and_then(Value::as_array) {
            for c in channels {
                guild_channel(s, guild_id, c);
            }
        }
    }
}
fn channel(s: &mut AccountSnapshot, v: &Value) {
    let Some(id) = field(v, "id") else { return };
    let pos = s.private_channels.iter().position(|c| c.id == id);
    let c = pos
        .map(|i| s.private_channels.remove(i))
        .unwrap_or_else(|| PrivateChannel {
            id,
            ..Default::default()
        });
    let c = merge_channel(s, c, v);
    s.private_channels.push(c);
}
/// Applies many private channel payloads with an id index, so a large list stays linear.
fn channels(s: &mut AccountSnapshot, list: &[Value]) {
    let mut out = std::mem::take(&mut s.private_channels);
    let mut index: std::collections::HashMap<String, usize> = out
        .iter()
        .enumerate()
        .map(|(i, c)| (c.id.clone(), i))
        .collect();
    for v in list {
        let Some(id) = field(v, "id") else { continue };
        match index.get(&id) {
            Some(&i) => {
                let c = std::mem::take(&mut out[i]);
                out[i] = merge_channel(s, c, v);
            }
            None => {
                let c = merge_channel(
                    s,
                    PrivateChannel {
                        id: id.clone(),
                        ..Default::default()
                    },
                    v,
                );
                index.insert(id, out.len());
                out.push(c);
            }
        }
    }
    s.private_channels = out;
}
fn merge_channel(s: &mut AccountSnapshot, mut c: PrivateChannel, v: &Value) -> PrivateChannel {
    assign(&mut c.name, v, "name");
    assign(&mut c.last_message_id, v, "last_message_id");
    if let Some(k) = v.get("type").and_then(Value::as_u64) {
        c.kind = Some(k);
    }
    if c.kind == Some(3) {
        match v.get("icon") {
            Some(Value::String(hash)) => c.icon = Some(hash.clone()),
            Some(Value::Null) => c.icon = None,
            _ => {}
        }
    } else {
        c.icon = None;
    }
    if c.kind == Some(1) {
        if let Some(pending) = v.get("is_message_request").and_then(Value::as_bool) {
            c.is_message_request = pending;
        }
    } else {
        c.is_message_request = false;
    }
    if let Some(rs) = v.get("recipients").and_then(Value::as_array) {
        c.recipient_ids = rs
            .iter()
            .filter_map(|r| {
                user(s, r);
                field(r, "id")
            })
            .collect();
    }
    if let Some(rs) = v.get("recipient_ids").and_then(Value::as_array) {
        c.recipient_ids = rs.iter().filter_map(string).collect();
    }
    c
}
/// Drops users no longer referenced by the account, a remaining guild member, a private
/// channel, a relationship, a note, a presence-bearing voice state or a thread roster.
fn prune_users(s: &mut AccountSnapshot) {
    let mut keep: BTreeSet<&str> = BTreeSet::new();
    if let Some(id) = s.current_user_id.as_deref() {
        keep.insert(id);
    }
    for members in s.members.values() {
        keep.extend(members.keys().map(String::as_str));
    }
    for c in &s.private_channels {
        keep.extend(c.recipient_ids.iter().map(String::as_str));
    }
    for r in s.relationships.values() {
        keep.insert(r.user_id.as_str());
    }
    keep.extend(s.notes.keys().map(String::as_str));
    keep.extend(s.voice_states.keys().map(String::as_str));
    for roster in s.thread_rosters.values() {
        keep.extend(roster.members.iter().filter_map(|m| m.user_id.as_deref()));
    }
    if let Some(list) = &s.selected_member_list {
        keep.extend(list.items.values().filter_map(|item| match item {
            MemberListItem::Member(id) => Some(id.as_str()),
            MemberListItem::Group { .. } => None,
        }));
    }
    let keep: BTreeSet<String> = keep.into_iter().map(str::to_owned).collect();
    s.users.retain(|id, _| keep.contains(id));
}
fn sort(s: &mut AccountSnapshot) {
    // Newest activity first, then id. Keys are parsed once per channel, not per comparison.
    s.private_channels.sort_by_cached_key(|c| {
        let key = c
            .last_message_id
            .as_deref()
            .and_then(|x| x.parse::<u64>().ok())
            .or_else(|| c.id.parse().ok())
            .unwrap_or(0);
        (std::cmp::Reverse(key), c.id.clone())
    });
}
fn aggregate_session(v: &Value) -> Option<&Value> {
    let sessions = v.as_array()?;
    sessions
        .iter()
        .find(|v| v["session_id"] == "all")
        .or_else(|| sessions.first())
}

fn own_sessions(s: &mut AccountSnapshot, v: &Value) {
    if let Some(session) = aggregate_session(v)
        && let Some(id) = s.current_user_id.clone()
    {
        let mut presence = session.clone();
        presence["user_id"] = Value::String(id);
        presence_fn(s, &presence);
    }
}
fn presence_fn(s: &mut AccountSnapshot, v: &Value) {
    presence(s, v);
}
fn settings(s: &mut AccountSnapshot, v: &Value, full: bool) -> Result<(), String> {
    let p = if v.is_string() {
        v.as_str()
    } else {
        v.get("proto")
            .or_else(|| v.get("settings"))
            .and_then(Value::as_str)
    };
    if let Some(p) = p {
        let bytes = STANDARD.decode(p).map_err(|e| e.to_string())?;
        let decoded = Settings::decode(bytes.as_slice()).map_err(|e| e.to_string())?;
        // Discord defaults an omitted sharing flag to true in a full settings snapshot.
        // Partial dispatches can omit the entire status section.
        if full && !bytes.is_empty() {
            s.user_settings.show_current_game.get_or_insert(true);
        }
        if let Some(settings) = decoded.status
            && let Some(id) = s.current_user_id.clone()
        {
            let user = s.users.entry(id.clone()).or_insert_with(|| User {
                id,
                ..Default::default()
            });
            if let Some(show) = settings.show_current_game {
                s.user_settings.show_current_game = Some(show);
            }
            if let Some(status) = settings.status {
                s.own_presence.status = Some(status.value.clone());
                user.status = Some(status.value);
            }
            if let Some(custom) = settings.custom {
                let value = serde_json::json!({"custom_status": {
                    "text": custom.text, "emoji_name": custom.emoji_name,
                    "emoji_id": (custom.emoji_id != 0).then(|| custom.emoji_id.to_string())
                }});
                custom_status(user, &value);
                s.own_presence.custom = user.activities.iter().find(|a| a.kind == Some(4)).cloned();
            }
        }
        if let Some(f) = decoded.folders {
            s.guild_positions = f.positions.into_iter().map(|id| id.to_string()).collect();
            s.guild_folders = f
                .folders
                .into_iter()
                .map(|f| GuildFolder {
                    id: f.id.map(|x| x.value.to_string()),
                    name: f.name.map(|x| x.value),
                    color: f.color.map(|x| x.value),
                    guild_ids: f.guild_ids.into_iter().map(|x| x.to_string()).collect(),
                })
                .collect();
        }
        privacy_settings(s, decoded.text.as_ref(), decoded.privacy.as_ref());
    }
    Ok(())
}
/// Privacy preferences live in the settings-proto payload, not in the legacy
/// `USER_SETTINGS_UPDATE` event, which Discord no longer sends. The proto carries the same
/// facts under different names, so they are folded into the one `UserSettings` the client
/// already reads rather than a second parallel shape.
///
/// The proto inverts two of them: `restricted_dms` and `filtered_requests` are true when the
/// feature is off. Tag 27 is a newer spelling of tag 4 and wins when both are present.
fn privacy_settings(
    s: &mut AccountSnapshot,
    text: Option<&TextSettings>,
    privacy: Option<&PrivacySettings>,
) {
    let Some(privacy) = privacy else { return };
    let settings = &mut s.user_settings;
    let restricted = privacy
        .restricted_dms_v2
        .as_ref()
        .map(|v| v.value != 0)
        .or(privacy.restricted_dms);
    if let Some(restricted) = restricted {
        settings.default_guilds_restricted = Some(restricted);
    }
    if let Some(flags) = privacy.friend_source_flags.as_ref() {
        // Bit 1 everyone, bit 2 mutual friends, bit 4 guild members. Bit 8 means nobody and
        // is not a source, so it is not projected.
        settings.friend_source_flags = Some(FriendSourceFlags {
            all: flags.value & 1 != 0,
            mutual_friends: flags.value & 2 != 0,
            mutual_guilds: flags.value & 4 != 0,
        });
    }
    if let Some(filtered) = privacy.filtered_requests.as_ref() {
        settings.filter_requests = Some(filtered.value != 0);
    }
    // Both lists are sorted and deduplicated by Discord, but a payload is not trusted to be.
    for (ids, slot) in [
        (&privacy.restricted_guilds, &mut settings.restricted_guilds),
        (&privacy.unfiltered_guilds, &mut settings.unfiltered_guilds),
    ] {
        let mut ids: Vec<u64> = ids.iter().copied().filter(|id| *id != 0).collect();
        ids.sort_unstable();
        ids.dedup();
        *slot = Some(ids);
    }
    // The explicit-content filter is a different enum from the legacy one, so it is only
    // projected when the payload names a level the legacy field can express.
    if let Some(level) = text.and_then(|t| t.spam_filter)
        && level <= 2
    {
        settings.explicit_content_filter = Some(level as u8);
    }
}
/// Custom status is stored as a kind-4 activity: `state` holds the text and
/// `name` holds the emoji name. Kind 4 never uses `name` for anything else, so
/// this keeps the text and emoji together without widening `Activity`.
///
/// An absent key leaves the stored status alone, `null` clears it, and a value
/// that is not an object is ignored rather than treated as a clear.
fn custom_status(user: &mut User, v: &Value) {
    let Some(custom) = v.get("custom_status") else {
        return;
    };
    if custom.is_null() {
        user.activities.retain(|a| a.kind != Some(4));
        return;
    }
    let Some(custom) = custom.as_object() else {
        return;
    };
    let text = custom
        .get("text")
        .and_then(string)
        .filter(|s| !s.is_empty());
    let emoji = custom
        .get("emoji_name")
        .and_then(string)
        .filter(|s| !s.is_empty());
    user.activities.retain(|a| a.kind != Some(4));
    if text.is_some() || emoji.is_some() {
        user.activities.insert(
            0,
            Activity {
                kind: Some(4),
                emoji: emoji.as_ref().map(|name| ActivityEmoji {
                    name: name.clone(),
                    id: custom.get("emoji_id").and_then(string),
                    animated: None,
                }),
                name: emoji,
                state: text,
                ..Default::default()
            },
        );
    }
}
fn legacy(s: &mut AccountSnapshot, v: &Value) {
    user_settings(s, v);
    if let Some(positions) = v.get("guild_positions").and_then(Value::as_array) {
        s.guild_positions = positions.iter().filter_map(string).collect();
    }
    if let Some(id) = s.current_user_id.clone() {
        let user = s.users.entry(id.clone()).or_insert_with(|| User {
            id,
            ..Default::default()
        });
        assign(&mut user.status, v, "status");
        assign(&mut s.own_presence.status, v, "status");
        custom_status(user, v);
        if v.get("custom_status")
            .is_some_and(|v| v.is_object() || v.is_null())
        {
            s.own_presence.custom = user.activities.iter().find(|a| a.kind == Some(4)).cloned();
        }
    }
    if let Some(a) = v.get("guild_folders").and_then(Value::as_array) {
        s.guild_folders = a
            .iter()
            .map(|f| GuildFolder {
                id: field(f, "id"),
                name: field(f, "name"),
                color: f.get("color").and_then(Value::as_u64),
                guild_ids: f
                    .get("guild_ids")
                    .and_then(Value::as_array)
                    .map(|a| a.iter().filter_map(string).collect())
                    .unwrap_or_default(),
            })
            .collect();
    }
}
fn guild_members(s: &mut AccountSnapshot, guild: &str, v: &Value) {
    if let Some(members) = v.get("members").and_then(Value::as_array) {
        for m in members {
            member(s, guild, m);
        }
    }
}

impl AccountState {
    /// Returns true when this started a new list, so rows and scroll depth were reset.
    pub fn select_member_list(&self, guild_id: &str, channel_id: &str) -> bool {
        let mut state = self.inner.write_recover();
        if state
            .selected_member_list
            .as_ref()
            .is_some_and(|list| list.guild_id == guild_id && list.channel_id == channel_id)
        {
            return false;
        }
        state.selected_member_list = Some(MemberList {
            guild_id: guild_id.into(),
            channel_id: channel_id.into(),
            ..Default::default()
        });
        true
    }
    /// Moves the selected list one chunk down, or asks for a missing chunk again when
    /// `retry` is set. Returns `(channel_id, chunk, attempt)` when something must be sent.
    pub fn request_member_chunk(&self, retry: bool) -> Option<(String, u32, u32)> {
        let mut state = self.inner.write_recover();
        let list = state.selected_member_list.as_mut()?;
        if list.chunk_loaded() {
            if !list.has_more() {
                return None;
            }
            list.chunk += 1;
            list.attempt = 0;
        } else if retry && list.chunk > 0 {
            list.attempt = list.attempt.wrapping_add(1);
        } else {
            return None;
        }
        Some((list.channel_id.clone(), list.chunk, list.attempt))
    }
    pub fn clear_member_list(&self) {
        self.inner.write_recover().selected_member_list = None;
    }
    pub fn apply_ready(&self, v: Value) -> Result<(), String> {
        self.apply_ready_ref(&v)
    }
    /// Same as `apply_ready`, reading the payload in place so a caller can keep it.
    pub fn apply_ready_ref(&self, v: &Value) -> Result<(), String> {
        let mut s = AccountSnapshot::default();
        if let Some(entries) = v
            .get("read_state")
            .and_then(|r| r.get("entries"))
            .and_then(Value::as_array)
        {
            for entry in entries {
                if entry
                    .get("read_state_type")
                    .is_none_or(|t| t.as_u64() == Some(0))
                    && let Some(id) = field(entry, "id")
                {
                    update_read_state(&mut s.read_states, id, entry, false);
                }
            }
        }
        if let Some(u) = v.get("user") {
            user(&mut s, u);
            s.current_user_id = field(u, "id");
            s.premium_type = premium_type(u);
        }
        // Only bots carry a top-level application, and it names the bot's own app.
        if let Some(application) = v.get("application") {
            application_id(&mut s, application, "id");
        }
        if let Some(a) = v.get("users").and_then(Value::as_array) {
            for u in a {
                user(&mut s, u);
            }
        }
        // A note is a private string the account keeps about another user. An empty
        // note is the same as no note, so it is not stored.
        if let Some(notes) = v.get("notes").and_then(Value::as_object) {
            for (id, note) in notes {
                if let Some(note) = note.as_str().filter(|n| !n.is_empty()) {
                    s.notes.insert(id.clone(), note.to_string());
                }
            }
        }
        if let Some(a) = v.get("guilds").and_then(Value::as_array) {
            for g in a {
                let p = g.get("properties").unwrap_or(g);
                if let Some(id) = field(g, "id").or_else(|| field(p, "id")) {
                    let mut guild = Guild {
                        id: id.clone(),
                        name: field(p, "name"),
                        icon: field(p, "icon"),
                        roles: roles(g).or_else(|| roles(p)),
                        owner_id: field(p, "owner_id").or_else(|| field(g, "owner_id")),
                        unavailable: g.get("unavailable").and_then(Value::as_bool) == Some(true),
                        ..Default::default()
                    };
                    guild_settings(&mut guild, p);
                    if p != g {
                        guild_settings(&mut guild, g);
                    }
                    s.guilds.insert(id.clone(), guild);
                    guild_channel_lists(&mut s, &id, g);
                    guild_members(&mut s, &id, g);
                    if let Some(vs) = g.get("voice_states") {
                        project_voice_states(&mut s, Some(&id), vs);
                    }
                }
                if let Some(p) = g.get("presences") {
                    presences(&mut s, p);
                }
            }
        }
        // User READY can align merged member arrays with the guild array. Never guess
        // an association when either side is missing.
        if let (Some(guilds), Some(groups)) = (
            v.get("guilds").and_then(Value::as_array),
            v.get("merged_members").and_then(Value::as_array),
        ) {
            for (g, members) in guilds.iter().zip(groups) {
                if let Some(id) = field(g, "id")
                    && let Some(members) = members.as_array()
                {
                    for m in members {
                        member(&mut s, &id, m);
                    }
                }
            }
        }
        if let Some(a) = v.get("private_channels").and_then(Value::as_array) {
            channels(&mut s, a);
        }
        for p in ["presences", "merged_presences"]
            .iter()
            .filter_map(|k| v.get(k))
        {
            presences(&mut s, p);
            s.contact_presences_received |= !p.is_null();
        }
        if let Some(relationships) = v.get("relationships").and_then(Value::as_array) {
            for relationship in relationships {
                project_relationship(&mut s, relationship);
            }
        }
        if let Some(a) = v
            .get("user_guild_settings")
            .and_then(|x| x.get("entries"))
            .and_then(Value::as_array)
        {
            for entry in a {
                guild_notification(&mut s, entry);
            }
        }
        // A session supplies the initial status when the account has no explicit preference.
        // Never feed later aggregate session echoes back into our own gateway commands.
        if let Some(session) = v.get("sessions").and_then(aggregate_session) {
            s.own_presence.status = field(session, "status");
            s.own_presence.custom = session
                .get("activities")
                .and_then(Value::as_array)
                .and_then(|list| list.iter().find(|a| a["type"] == 4))
                .map(activity);
        }
        if let Some(x) = v.get("user_settings") {
            legacy(&mut s, x);
        }
        if let Some(x) = v.get("user_settings_proto") {
            let _ = settings(&mut s, x, true);
        }
        if let Some(sessions) = v.get("sessions") {
            own_sessions(&mut s, sessions);
        }
        sort(&mut s);
        let mut current = self.inner.write_recover();
        s.selected_member_list = current.selected_member_list.take().map(|list| MemberList {
            guild_id: list.guild_id,
            channel_id: list.channel_id,
            ..Default::default()
        });
        *current = s;
        Ok(())
    }
    pub fn apply_dispatch(&self, name: &str, v: Value) -> Result<(), String> {
        self.apply_dispatch_ref(name, &v)
    }
    /// Same as `apply_dispatch`, reading the payload in place so the gateway loop does not
    /// clone every dispatch before projecting it.
    pub fn apply_dispatch_ref(&self, name: &str, v: &Value) -> Result<(), String> {
        let mut s = self.inner.write_recover();
        // Only events that add or reorder private channels pay for a re-sort.
        let mut resort = false;
        match name {
            "READY" => {
                drop(s);
                return self.apply_ready_ref(v);
            }
            "READY_SUPPLEMENTAL" => {
                if let Some(p) = v.get("merged_presences") {
                    presences(&mut s, p);
                    s.contact_presences_received |= !p.is_null();
                }
                if let Some(gs) = v.get("guilds").and_then(Value::as_array) {
                    for g in gs {
                        if let Some(p) = g.get("presences") {
                            presences(&mut s, p);
                        }
                        if let Some(vs) = g.get("voice_states") {
                            project_voice_states(&mut s, field(g, "id").as_deref(), vs);
                        }
                    }
                }
                if let Some(vs) = v.get("voice_states") {
                    project_voice_states(&mut s, None, vs);
                }
                if let Some(a) = v.get("lazy_private_channels").and_then(Value::as_array) {
                    channels(&mut s, a);
                    resort = true;
                }
            }
            "PRESENCE_UPDATE" => presence(&mut s, v),
            "VOICE_STATE_UPDATE" => voice_state(&mut s, None, v),
            "SPEAKING" => speaking(&mut s, v),
            "RELATIONSHIP_ADD" | "RELATIONSHIP_UPDATE" => project_relationship(&mut s, v),
            "RELATIONSHIP_REMOVE" => {
                if let Some(id) =
                    field(v, "id").or_else(|| v.get("user").and_then(|u| field(u, "id")))
                {
                    s.relationships.remove(&id);
                }
            }
            "GUILD_MEMBER_LIST_UPDATE" => member_list_update(&mut s, v),
            "GUILD_MEMBERS_CHUNK" => member_chunk(&mut s, v),
            "GUILD_MEMBER_ADD" | "GUILD_MEMBER_UPDATE" => {
                if let Some(guild) = field(v, "guild_id") {
                    member(&mut s, &guild, v);
                }
            }
            "GUILD_MEMBER_REMOVE" => {
                if let (Some(g), Some(id)) = (
                    field(v, "guild_id"),
                    v.get("user").and_then(|u| field(u, "id")),
                ) && let Some(m) = s.members.get_mut(&g)
                {
                    m.remove(&id);
                }
            }
            "SESSIONS_REPLACE" => own_sessions(&mut s, v),
            "MESSAGE_CREATE" => {
                if let Some(author) = v.get("author") {
                    user(&mut s, author);
                }
                if let Some(channel) = field(v, "channel_id")
                    && let Some(c) = s.private_channels.iter_mut().find(|c| c.id == channel)
                {
                    c.last_message_id = field(v, "id");
                    resort = true;
                }
                if let (Some(guild), Some(channel), Some(message)) =
                    (field(v, "guild_id"), field(v, "channel_id"), field(v, "id"))
                    && let Some(c) = s
                        .guild_channels
                        .get_mut(&guild)
                        .and_then(|channels| channels.get_mut(&channel))
                    && let Ok(new_id) = message.parse::<u64>()
                    && c.last_message_id
                        .as_ref()
                        .and_then(|id| id.parse::<u64>().ok())
                        .is_none_or(|old| new_id > old)
                {
                    c.last_message_id = Some(message);
                }
                // Discord marks the channel read when this account posts, without an event.
                if own_message_read(s.current_user_id.as_deref(), v)
                    && let (Some(channel), Some(message)) = (
                        field(v, "channel_id"),
                        field(v, "id").and_then(|id| id.parse().ok()),
                    )
                {
                    advance_read_state(&mut s.read_states, channel, message);
                }
            }
            "GUILD_CREATE" | "GUILD_UPDATE" => {
                if let Some(id) = field(v, "id") {
                    let guild = s.guilds.entry(id.clone()).or_insert_with(|| Guild {
                        id: id.clone(),
                        ..Default::default()
                    });
                    let properties = v.get("properties").unwrap_or(v);
                    assign(&mut guild.name, properties, "name");
                    assign(&mut guild.icon, properties, "icon");
                    assign(&mut guild.owner_id, properties, "owner_id");
                    if properties != v {
                        assign(&mut guild.owner_id, v, "owner_id");
                    }
                    if v.get("unavailable").is_some() || name == "GUILD_CREATE" {
                        guild.unavailable =
                            v.get("unavailable").and_then(Value::as_bool) == Some(true);
                    }
                    if v.get("roles").is_some() {
                        guild.roles = roles(v);
                    } else if properties.get("roles").is_some() {
                        guild.roles = roles(properties);
                    }
                    guild_settings(guild, properties);
                    if properties != v {
                        guild_settings(guild, v);
                    }
                    guild_channel_lists(&mut s, &id, v);
                    guild_members(&mut s, &id, v);
                }
            }
            "GUILD_ROLE_CREATE" | "GUILD_ROLE_UPDATE" | "GUILD_ROLE_DELETE" => {
                permissions::role_dispatch(&mut s, name, v);
            }
            "GUILD_DELETE" => {
                if let Some(id) = field(v, "id")
                    && let Some(g) = s.guilds.get_mut(&id)
                    && v.get("unavailable").and_then(Value::as_bool) == Some(true)
                {
                    g.unavailable = true;
                }
                if v.get("unavailable").and_then(Value::as_bool) != Some(true)
                    && let Some(id) = field(v, "id")
                {
                    s.guilds.remove(&id);
                    s.members.remove(&id);
                    s.member_syncs.remove(&id);
                    if let Some(channels) = s.guild_channels.remove(&id) {
                        for channel_id in channels.keys() {
                            s.read_states.remove(channel_id);
                            s.thread_rosters.remove(channel_id);
                        }
                    }
                    s.channel_lists_received.remove(&id);
                    prune_users(&mut s);
                }
            }

            "USER_GUILD_SETTINGS_UPDATE" => guild_notification(&mut s, v),
            "APPLICATION_COMMAND_INDEX_UPDATE"
            | "GUILD_APPLICATION_COMMAND_INDEX_UPDATE"
            | "GUILD_APPLICATION_COMMAND_UPDATE"
            | "GUILD_APPLICATION_COMMAND_CREATE"
            | "GUILD_APPLICATION_COMMAND_DELETE"
            | "APPLICATION_COMMAND_PERMISSIONS_UPDATE" => {
                application_id(&mut s, v, "application_id")
            }
            "USER_UPDATE" => {
                if s.current_user_id.is_some()
                    && field(v, "id") == s.current_user_id
                    && let Some(tier) = premium_type(v)
                {
                    s.premium_type = Some(tier);
                }
                user(&mut s, v)
            }
            // A note update names the user it is about and carries the new text; an
            // empty note means the note was cleared.
            "USER_NOTE_UPDATE" => {
                if let Some(id) = field(v, "id") {
                    match field(v, "note").filter(|n| !n.is_empty()) {
                        Some(note) => {
                            s.notes.insert(id, note);
                        }
                        None => {
                            s.notes.remove(&id);
                        }
                    }
                }
            }
            "USER_SETTINGS_UPDATE" => legacy(&mut s, v),
            "USER_SETTINGS_PROTO_UPDATE" => {
                if let Some(x) = v.get("settings")
                    && x.get("type").and_then(Value::as_u64).unwrap_or(1) == 1
                {
                    settings(
                        &mut s,
                        x,
                        v.get("partial").and_then(Value::as_bool) == Some(false),
                    )?;
                }
            }
            "THREAD_LIST_SYNC" => thread_list_sync(&mut s, v),
            "THREAD_MEMBERS_UPDATE" => thread_members_update(&mut s, v),
            "THREAD_MEMBER_UPDATE" => thread_member_update(&mut s, v),
            "THREAD_MEMBER_LIST_UPDATE" => thread_member_list_update(&mut s, v),
            "STREAM_CREATE" => stream_lifecycle(&mut s, v, true),
            "STREAM_DELETE" => stream_lifecycle(&mut s, v, false),
            "STREAM_UPDATE" => stream_update(&mut s, v),
            "VOICE_CHANNEL_START_TIME_UPDATE" => voice_start_time(&mut s, v),
            "VOICE_CHANNEL_STATUS_UPDATE" => voice_status(&mut s, v),
            "CHANNEL_INFO" => channel_info(&mut s, v),
            "CALL_CREATE" | "CALL_UPDATE" => call_lifecycle(&mut s, v, false),
            "CALL_DELETE" => call_lifecycle(&mut s, v, true),
            "CHANNEL_CREATE" | "CHANNEL_UPDATE" | "THREAD_CREATE" | "THREAD_UPDATE" => {
                let id = field(v, "id");
                let guild = field(v, "guild_id").or_else(|| {
                    let id = id.as_deref()?;
                    s.guild_channels
                        .iter()
                        .find(|(_, channels)| channels.contains_key(id))
                        .map(|(guild, _)| guild.clone())
                });
                if let Some(guild) = guild {
                    guild_channel(&mut s, &guild, v);
                } else if v.get("guild_id").is_none_or(Value::is_null)
                    && (s
                        .private_channels
                        .iter()
                        .any(|c| Some(c.id.as_str()) == id.as_deref())
                        || matches!(v.get("type").and_then(Value::as_u64), Some(1 | 3)))
                {
                    channel(&mut s, v);
                    resort = true;
                }
            }
            "CHANNEL_RECIPIENT_ADD" | "CHANNEL_RECIPIENT_REMOVE" => {
                if let Some(channel_id) = field(v, "channel_id")
                    && let Some(recipient) = v.get("user")
                {
                    user(&mut s, recipient);
                    if let Some(user_id) = field(recipient, "id")
                        && let Some(c) = s.private_channels.iter_mut().find(|c| c.id == channel_id)
                    {
                        if name == "CHANNEL_RECIPIENT_ADD" {
                            if !c.recipient_ids.contains(&user_id) {
                                c.recipient_ids.push(user_id);
                            }
                        } else {
                            c.recipient_ids.retain(|id| id != &user_id);
                        }
                    }
                }
            }
            "MESSAGE_ACK" => {
                if v.get("ack_type").is_none_or(|t| t.as_u64() == Some(0))
                    && let Some(id) = field(v, "channel_id")
                {
                    update_read_state(&mut s.read_states, id, v, true);
                }
            }
            "CHANNEL_DELETE" | "THREAD_DELETE" => {
                if let Some(id) = field(v, "id") {
                    s.read_states.remove(&id);
                    s.thread_rosters.remove(&id);
                    s.private_channels.retain(|c| c.id != id);
                    for channels in s.guild_channels.values_mut() {
                        channels.remove(&id);
                    }
                }
            }
            _ => {}
        }
        if resort {
            sort(&mut s);
        }
        Ok(())
    }
    /// Clone relationships and their known user profiles, including presence, under one lock.
    pub fn relationships_snapshot(&self) -> AccountSnapshot {
        let s = self.inner.read_recover();
        let mut result = AccountSnapshot {
            relationships: s.relationships.clone(),
            ..Default::default()
        };
        for (id, relationship) in &result.relationships {
            // Discord does not share the presence of anybody else on this list.
            let user = if relationship.kind == Some(RelationshipKind::Friend) {
                s.contact(id)
            } else {
                s.users.get(id).cloned()
            };
            if let Some(user) = user {
                result.users.insert(id.clone(), user);
            }
        }
        result
    }
    /// Reads settings, the channel's category and the recipient's roles under one lock.
    pub fn with_guild_notifications<T>(
        &self,
        guild: &str,
        channel: &str,
        recipient: Option<&str>,
        project: impl FnOnce(GuildNotificationContext<'_>) -> T,
    ) -> T {
        let account = self.inner.read_recover();
        let settings = account.guild_notifications.get(guild);
        let available = account.guilds.get(guild).is_some_and(|g| !g.unavailable);
        let category = settings.filter(|_| available).and_then(|settings| {
            let channels = account.guild_channels.get(guild)?;
            let child = channels.get(channel)?;
            let parent = channels.get(child.parent_id.as_deref()?)?;
            if parent.kind != Some(4) || !matches!(child.kind, Some(0 | 2 | 5 | 13..=16)) {
                return None;
            }
            settings.channel_overrides.get(&parent.id)
        });
        let own_roles = recipient
            .filter(|_| available)
            .and_then(|user| account.members.get(guild)?.get(user)?.role_ids.as_deref());
        project(GuildNotificationContext {
            guild: settings,
            channel: settings.and_then(|s| s.channel_overrides.get(channel)),
            category,
            own_roles,
        })
    }
    /// Whether a new message moves this account's own read marker: Discord reads the channel
    /// for its author without sending an event.
    pub fn message_reads_channel(&self, message: &Value) -> bool {
        own_message_read(
            self.inner.read_recover().current_user_id.as_deref(),
            message,
        )
    }
    /// Applies an acknowledgement Discord accepted. A marker already past `message`, from a
    /// newer event, is kept.
    pub fn acknowledge(&self, channel: u64, message: u64) {
        let mut s = self.inner.write_recover();
        advance_read_state(&mut s.read_states, channel.to_string(), message);
    }
    /// Adds one ping to a channel's count. Discord counts a new message on its side and sends no
    /// event for it, so without this the count stays at what READY said. A message at or before
    /// the read marker is already read and changes nothing. Returns whether the count changed.
    pub fn record_ping(&self, channel: u64, message: u64) -> bool {
        let mut s = self.inner.write_recover();
        let id = channel.to_string();
        if !s.read_states.contains_key(&id) && s.read_states.len() >= MAX_CHANNEL_READ_STATES {
            return false;
        }
        let state = s.read_states.entry(id).or_default();
        let marker = state
            .last_message_id
            .as_ref()
            .and_then(|id| id.parse::<u64>().ok());
        if marker.is_some_and(|marker| message <= marker) || state.pings.contains(&message) {
            return false;
        }
        // A conversation or channel Discord never described has no marker, and without one it
        // could not be read again. This message is the first thing known to be unread in it.
        if marker.is_none() {
            state.last_message_id = Some(message.saturating_sub(1).to_string());
        }
        if state.pings.len() < MAX_CHANNEL_PINGS {
            state.pings.push(message);
        }
        state.mention_count = Some(state.mention_count.unwrap_or(0).saturating_add(1));
        true
    }
    /// Whether this account blocked or ignored a user, whose messages Discord never counts.
    pub fn is_silenced(&self, user: u64) -> bool {
        self.inner
            .read_recover()
            .relationships
            .get(&user.to_string())
            .is_some_and(|r| r.ignored || r.kind == Some(RelationshipKind::Blocked))
    }
    /// Unread pings per guild, for the server icons of guilds the app has not opened. Threads
    /// and channels the account may not see are left out, as they have no row to clear them in.
    pub fn guild_mention_counts(&self) -> Vec<(String, u64)> {
        let s = self.inner.read_recover();
        let mut counts = Vec::new();
        for (guild, channels) in &s.guild_channels {
            let mut total = 0_u64;
            for (id, channel) in channels {
                let count = s.read_states.get(id).and_then(|state| state.mention_count);
                let Some(count) = count.filter(|count| *count > 0) else {
                    continue;
                };
                let hidden = matches!(channel.kind, Some(10..=12))
                    || s.current_user_id.as_deref().is_some_and(|me| {
                        s.channel_visibility(guild, id, me) == permissions::Visibility::Denied
                    });
                if !hidden {
                    total = total.saturating_add(count);
                }
            }
            if total > 0 {
                counts.push((guild.clone(), total));
            }
        }
        counts
    }
    /// Reads one channel's projected state without cloning the account snapshot.
    pub fn channel_read_state(&self, channel_id: &str) -> Option<ChannelReadState> {
        self.inner.read().ok()?.read_states.get(channel_id).cloned()
    }
    /// Reads only one guild's channel projection without cloning the account snapshot.
    pub fn guild_channels(&self, guild_id: &str) -> Option<Vec<GuildChannel>> {
        self.inner.read().ok()?.guild_channels(guild_id)
    }
    /// Reads one guild channel without copying the rest of the guild's projection.
    pub fn guild_channel(&self, guild_id: &str, channel_id: &str) -> Option<GuildChannel> {
        self.inner
            .read()
            .ok()?
            .guild_channels
            .get(guild_id)?
            .get(channel_id)
            .cloned()
    }
    /// Participants of one voice channel, ordered by user id.
    pub fn voice_states(&self, channel_id: &str) -> Vec<VoiceState> {
        self.inner.read_recover().voice_states(channel_id)
    }
    pub fn channel_streams(&self, channel_id: &str) -> Vec<Stream> {
        self.inner.read_recover().channel_streams(channel_id)
    }
    pub fn calls(&self) -> Vec<Call> {
        self.inner.read_recover().calls()
    }
    /// Who is in one thread, or nil when the gateway has not named its roster.
    pub fn thread_roster(&self, thread_id: &str) -> Option<ThreadRoster> {
        self.inner
            .read_recover()
            .thread_rosters
            .get(thread_id)
            .cloned()
    }
    /// One live stream by its key, or nil when this client never saw it start.
    pub fn stream(&self, stream_key: &str) -> Option<Stream> {
        self.inner.read_recover().streams.get(stream_key).cloned()
    }
    pub fn call(&self, channel_id: &str) -> Option<Call> {
        self.inner.read_recover().call(channel_id).cloned()
    }
    /// Narrow read; list_received records supplied arrays, not permission completeness.
    pub fn guild_channel_listing(&self, guild_id: &str) -> Option<(Vec<GuildChannel>, bool)> {
        let s = self.inner.read().ok()?;
        Some((
            s.guild_channels(guild_id)?,
            s.channel_lists_received.contains(guild_id),
        ))
    }
    /// Resolve sparse updates/deletes before applying the mutation.
    pub fn channel_guild(&self, channel_id: &str) -> Option<String> {
        self.inner
            .read()
            .ok()?
            .guild_channels
            .iter()
            .find(|(_, channels)| channels.contains_key(channel_id))
            .map(|(guild, _)| guild.clone())
    }
    /// Read only this session's presence inputs when composing an outbound gateway command.
    pub fn presence_preferences(&self) -> (Option<String>, OwnPresence, bool) {
        let s = self.inner.read_recover();
        (
            s.current_user_id.clone(),
            s.own_presence.clone(),
            s.user_settings.show_current_game == Some(true),
        )
    }
    pub fn user(&self, id: &str) -> Option<User> {
        self.inner.read().ok()?.users.get(id).cloned()
    }
    /// Clone only requested users; absent IDs are omitted. They take the place of the people in
    /// the lists, so a contact has the same status here as there.
    pub fn users(&self, ids: &[String]) -> Vec<User> {
        let s = self.inner.read_recover();
        let partners: std::collections::HashSet<&String> = s
            .private_channels
            .iter()
            .flat_map(|channel| &channel.recipient_ids)
            .collect();
        ids.iter()
            .filter_map(|id| {
                let friend = s
                    .relationships
                    .get(id)
                    .is_some_and(|r| r.kind == Some(RelationshipKind::Friend));
                if friend || partners.contains(id) {
                    s.contact(id)
                } else {
                    s.users.get(id).cloned()
                }
            })
            .collect()
    }
    /// Clone ordered private channels and only their known recipients.
    pub fn private_channel_snapshot(&self) -> AccountSnapshot {
        let s = self.inner.read_recover();
        let mut result = AccountSnapshot {
            private_channels: s.private_channels.clone(),
            ..Default::default()
        };
        for channel in &result.private_channels {
            for id in &channel.recipient_ids {
                if let Some(user) = s.contact(id) {
                    result.users.insert(id.clone(), user);
                }
            }
        }
        result
    }
    /// Clone the selected sparse list and metadata for its known members only.
    pub fn member_list_snapshot(&self) -> AccountSnapshot {
        let s = self.inner.read_recover();
        let mut result = AccountSnapshot {
            selected_member_list: s.selected_member_list.clone(),
            ..Default::default()
        };
        if let Some(list) = &result.selected_member_list {
            let listed = list.items.values().filter_map(|item| match item {
                MemberListItem::Member(id) => Some(id),
                MemberListItem::Group { .. } => None,
            });
            for id in listed.chain(&list.retained) {
                if let Some(user) = s.users.get(id) {
                    result.users.insert(id.clone(), user.clone());
                }
                if let Some(member) = s.members.get(&list.guild_id).and_then(|m| m.get(id)) {
                    result
                        .members
                        .entry(list.guild_id.clone())
                        .or_default()
                        .insert(id.clone(), member.clone());
                }
            }
        }
        result
    }
    /// Progress of the last opcode-8 member request for one guild.
    pub fn member_sync(&self, guild_id: &str) -> Option<MemberSync> {
        self.inner.read().ok()?.member_syncs.get(guild_id).cloned()
    }
    /// Resets progress before a new opcode-8 request. The nonce fences stale chunks.
    pub fn mark_member_sync_requested(&self, guild_id: &str, nonce: String) {
        let mut s = self.inner.write_recover();
        s.member_syncs.insert(
            guild_id.to_owned(),
            MemberSync {
                nonce: Some(nonce),
                ..Default::default()
            },
        );
    }
    pub fn has_private_channel(&self, id: &str) -> bool {
        self.inner
            .read_recover()
            .private_channels
            .iter()
            .any(|c| c.id == id)
    }
    pub fn private_channel(&self, id: &str) -> Option<PrivateChannel> {
        self.inner
            .read()
            .ok()?
            .private_channels
            .iter()
            .find(|channel| channel.id == id)
            .cloned()
    }
    /// Applies successful consent to a pending DM already in the current projection.
    pub fn clear_message_request(&self, id: &str) -> bool {
        let mut state = self.inner.write_recover();
        let Some(channel) = state.private_channels.iter_mut().find(|channel| {
            channel.id == id && channel.kind == Some(1) && channel.is_message_request
        }) else {
            return false;
        };
        channel.is_message_request = false;
        true
    }
    pub fn snapshot(&self) -> AccountSnapshot {
        self.inner.read_recover().clone()
    }
    /// Reads the projection under the read lock without cloning it. Keep `f` short:
    /// gateway writes wait for it.
    pub fn with_snapshot<R>(&self, f: impl FnOnce(&AccountSnapshot) -> R) -> R {
        f(&self.inner.read_recover())
    }
    /// Replaces the projection from a validated cache snapshot. No change is emitted.
    pub fn restore(&self, snapshot: AccountSnapshot) {
        *self.inner.write_recover() = snapshot;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn premium_type_follows_ready_and_own_user_update() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"1","username":"me","premium_type":2}}))
            .unwrap();
        assert_eq!(s.snapshot().premium_type, Some(2));
        // Another user's update never changes the account's tier.
        s.apply_dispatch("USER_UPDATE", json!({"id":"2","premium_type":0}))
            .unwrap();
        assert_eq!(s.snapshot().premium_type, Some(2));
        // An update without the field keeps the last known tier.
        s.apply_dispatch("USER_UPDATE", json!({"id":"1","global_name":"Me"}))
            .unwrap();
        assert_eq!(s.snapshot().premium_type, Some(2));
        s.apply_dispatch("USER_UPDATE", json!({"id":"1","premium_type":0}))
            .unwrap();
        assert_eq!(s.snapshot().premium_type, Some(0));
        let fresh = AccountState::default();
        fresh
            .apply_ready(json!({"user":{"id":"1","username":"me"}}))
            .unwrap();
        assert_eq!(fresh.snapshot().premium_type, None);
    }
    use serde_json::json;
    #[test]
    fn a_relationship_reports_whether_the_user_is_ignored() {
        let s = AccountState::default();
        s.apply_ready(json!({"relationships":[
            {"id":"1","type":1,"user_ignored":true,"user":{"id":"1","username":"one"}},
            {"id":"2","type":1,"user":{"id":"2","username":"two"}}
        ]}))
        .unwrap();
        let view = s.relationships_snapshot();
        assert!(view.relationships["1"].ignored);
        assert!(!view.relationships["2"].ignored, "absent means not ignored");
        // A later update that omits the flag keeps the previous value.
        s.apply_dispatch("RELATIONSHIP_UPDATE", json!({"id":"1","nickname":"pal"}))
            .unwrap();
        assert!(s.relationships_snapshot().relationships["1"].ignored);
        // An explicit false clears it.
        s.apply_dispatch(
            "RELATIONSHIP_UPDATE",
            json!({"id":"1","user_ignored":false}),
        )
        .unwrap();
        assert!(!s.relationships_snapshot().relationships["1"].ignored);
    }

    #[test]
    fn relationships_replace_merge_remove_and_join_users() {
        let s = AccountState::default();
        s.apply_ready(json!({"relationships":[
            {"id":"1","type":1,"nickname":"pal","user":{"id":"1","username":"one"}},
            {"id":"2","type":99,"user":{"id":"2","username":"two"}}
        ]}))
        .unwrap();
        s.apply_dispatch("RELATIONSHIP_UPDATE", json!({"id":"1","type":3}))
            .unwrap();
        s.apply_dispatch("USER_UPDATE", json!({"id":"1","global_name":"One"}))
            .unwrap();
        s.apply_dispatch(
            "PRESENCE_UPDATE",
            json!({"user":{"id":"1"},"status":"online"}),
        )
        .unwrap();
        let view = s.relationships_snapshot();
        assert_eq!(view.relationships["1"].nickname.as_deref(), Some("pal"));
        assert_eq!(
            view.relationships["1"].kind,
            Some(RelationshipKind::IncomingRequest)
        );
        assert_eq!(
            view.relationships["2"].kind,
            Some(RelationshipKind::Unknown(99))
        );
        assert_eq!(view.users["1"].display_name.as_deref(), Some("One"));
        assert_eq!(view.users["1"].status.as_deref(), Some("online"));
        s.apply_dispatch("RELATIONSHIP_UPDATE", json!({"id":"1","nickname":null}))
            .unwrap();
        s.apply_dispatch(
            "RELATIONSHIP_ADD",
            json!({"id":"3","type":4,"user":{"id":"3","username":"three"}}),
        )
        .unwrap();
        s.apply_dispatch("RELATIONSHIP_REMOVE", json!({"id":"2"}))
            .unwrap();
        let view = s.relationships_snapshot();
        assert_eq!(view.relationships["1"].nickname, None);
        assert_eq!(
            view.relationships["3"].kind,
            Some(RelationshipKind::OutgoingRequest)
        );
        assert!(!view.relationships.contains_key("2"));
        assert!(s.user("2").is_some());
        s.apply_ready(json!({"relationships":[{"id":"4","type":2}]}))
            .unwrap();
        assert_eq!(
            s.relationships_snapshot()
                .relationships
                .keys()
                .collect::<Vec<_>>(),
            vec!["4"]
        );
        s.apply_ready(json!({})).unwrap();
        assert!(s.relationships_snapshot().relationships.is_empty());
    }

    #[test]
    fn relationship_limit_updates_and_removal_free_capacity() {
        let s = AccountState::default();
        let entries: Vec<_> = (0..MAX_RELATIONSHIPS)
            .map(|i| json!({"id":i.to_string(),"type":1}))
            .collect();
        s.apply_ready(json!({"relationships":entries})).unwrap();
        s.apply_dispatch("RELATIONSHIP_ADD", json!({"id":"extra","type":1}))
            .unwrap();
        s.apply_dispatch(
            "RELATIONSHIP_UPDATE",
            json!({"id":"0","nickname":"updated"}),
        )
        .unwrap();
        assert!(
            !s.relationships_snapshot()
                .relationships
                .contains_key("extra")
        );
        assert_eq!(
            s.relationships_snapshot().relationships["0"]
                .nickname
                .as_deref(),
            Some("updated")
        );
        s.apply_dispatch("RELATIONSHIP_REMOVE", json!({"id":"1"}))
            .unwrap();
        s.apply_dispatch("RELATIONSHIP_ADD", json!({"id":"extra","type":1}))
            .unwrap();
        assert!(
            s.relationships_snapshot()
                .relationships
                .contains_key("extra")
        );
    }

    #[test]
    fn guild_notification_ready_and_updates() {
        let state = AccountState::default();
        state.apply_ready(json!({"user_guild_settings":{"entries":[{"guild_id":"1","message_notifications":1,"muted":false,"channel_overrides":[{"channel_id":"2","message_notifications":3,"muted":true},{"channel_id":"3","message_notifications":99}]}]}})).unwrap();
        state
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({"guild_id":"1","muted":true}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        let guild = &snapshot.guild_notifications["1"];
        assert_eq!(
            guild.message_notifications,
            Some(NotificationLevel::Mentions)
        );
        assert_eq!(guild.muted, Some(true));
        assert_eq!(
            guild.channel_overrides["3"].message_notifications,
            Some(NotificationLevel::Unknown(99))
        );
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","muted":false}],"message_notifications":"bad"})).unwrap();
        let snapshot = state.snapshot();
        let guild = &snapshot.guild_notifications["1"];
        assert_eq!(guild.channel_overrides.len(), 1);
        assert_eq!(
            guild.channel_overrides["2"].message_notifications,
            Some(NotificationLevel::Inherit)
        );
        assert_eq!(guild.channel_overrides["2"].muted, Some(false));
        state
            .apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":null}))
            .unwrap();
    }
    #[test]
    fn channel_list_choices_follow_the_account() {
        let state = AccountState::default();
        state.apply_ready(json!({"user_guild_settings":{"entries":[{"guild_id":"1","flags":16384,"hide_muted_channels":true,"channel_overrides":[{"channel_id":"2","flags":4096},{"channel_id":"3","flags":2048},{"channel_id":"4"}]}]}})).unwrap();
        let read = || state.snapshot().guild_notifications["1"].clone();
        let guild = read();
        assert_eq!(guild.opt_in_channels, Some(true));
        assert_eq!(guild.hide_muted_channels, Some(true));
        let picked = |guild: &GuildNotificationSettings| {
            guild
                .channel_overrides
                .iter()
                .filter(|(_, c)| c.opted_in)
                .map(|(id, _)| id.clone())
                .collect::<Vec<_>>()
        };
        assert_eq!(picked(&guild), ["2"]);
        // Another device removes one channel and adds another. Flags left out are no flags.
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2"},{"channel_id":"3","flags":6144}]})).unwrap();
        let guild = read();
        assert_eq!(picked(&guild), ["3"]);
        assert_eq!(guild.opt_in_channels, Some(true));
        // An update about something else keeps the choice, and turning it off lists everything.
        state
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({"guild_id":"1","muted":true}),
            )
            .unwrap();
        assert_eq!(read().opt_in_channels, Some(true));
        state
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({"guild_id":"1","flags":8192,"hide_muted_channels":false}),
            )
            .unwrap();
        assert_eq!(read().opt_in_channels, Some(false));
        assert_eq!(read().hide_muted_channels, Some(false));
    }
    #[test]
    fn channel_mute_config_windows() {
        let state = AccountState::default();
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","mute_config":{"selected_time_window":3600,"end_time":"2024-05-01T12:00:00+00:00"}}]})).unwrap();
        let snapshot = state.snapshot();
        assert_eq!(
            snapshot.guild_notifications["1"].channel_overrides["2"].mute_config,
            Some(ChannelMuteConfig {
                selected_time_window: 3600,
                end_time: Some("2024-05-01T12:00:00+00:00".into()),
            })
        );
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","mute_config":{"selected_time_window":0,"end_time":null}}]})).unwrap();
        let snapshot = state.snapshot();
        assert_eq!(
            snapshot.guild_notifications["1"].channel_overrides["2"].mute_config,
            Some(ChannelMuteConfig {
                selected_time_window: 0,
                end_time: None,
            })
        );
        // A malformed window is ignored, so the previous value survives.
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","mute_config":{"selected_time_window":"soon","end_time":7}}]})).unwrap();
        let snapshot = state.snapshot();
        assert_eq!(
            snapshot.guild_notifications["1"].channel_overrides["2"].mute_config,
            Some(ChannelMuteConfig {
                selected_time_window: 0,
                end_time: None,
            })
        );
        state
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","mute_config":null}]}),
            )
            .unwrap();
        assert_eq!(
            state.snapshot().guild_notifications["1"].channel_overrides["2"].mute_config,
            None
        );
    }
    #[test]
    fn channel_suppression_flags() {
        let state = AccountState::default();
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","suppress_everyone":true,"suppress_roles":false}]})).unwrap();
        let snapshot = state.snapshot();
        let entry = &snapshot.guild_notifications["1"].channel_overrides["2"];
        assert_eq!(entry.suppress_everyone, Some(true));
        assert_eq!(entry.suppress_roles, Some(false));
        // Omitted flags keep their previous values.
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","suppress_roles":true}]})).unwrap();
        let snapshot = state.snapshot();
        let entry = &snapshot.guild_notifications["1"].channel_overrides["2"];
        assert_eq!(entry.suppress_everyone, Some(true));
        assert_eq!(entry.suppress_roles, Some(true));
    }
    #[test]
    fn guild_level_notification_fields() {
        let state = AccountState::default();
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","message_notifications":2,"muted":true,"mute_config":{"selected_time_window":3600,"end_time":"2024-05-01T12:00:00+00:00"},"suppress_everyone":true,"suppress_roles":false,"mobile_push":false})).unwrap();
        let snapshot = state.snapshot();
        let guild = &snapshot.guild_notifications["1"];
        assert_eq!(
            guild.message_notifications,
            Some(NotificationLevel::Nothing)
        );
        assert_eq!(guild.muted, Some(true));
        assert_eq!(
            guild.mute_config,
            Some(ChannelMuteConfig {
                selected_time_window: 3600,
                end_time: Some("2024-05-01T12:00:00+00:00".into()),
            })
        );
        assert_eq!(guild.suppress_everyone, Some(true));
        assert_eq!(guild.suppress_roles, Some(false));
        assert_eq!(guild.mobile_push, Some(false));
        // Omitted fields keep their previous values, and a wrong type is ignored.
        state.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","suppress_roles":true,"mobile_push":"yes","mute_config":{"selected_time_window":"soon"}})).unwrap();
        let snapshot = state.snapshot();
        let guild = &snapshot.guild_notifications["1"];
        assert_eq!(guild.suppress_everyone, Some(true));
        assert_eq!(guild.suppress_roles, Some(true));
        assert_eq!(guild.mobile_push, Some(false));
        assert_eq!(
            guild.mute_config.as_ref().map(|c| c.selected_time_window),
            Some(3600)
        );
        // A guild-level update never touches the channel overrides.
        assert!(guild.channel_overrides.is_empty());
        state
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({
                    "guild_id":"1", "mute_config":null
                }),
            )
            .unwrap();
        assert_eq!(state.snapshot().guild_notifications["1"].mute_config, None);
    }
    #[test]
    fn legacy_folders_keep_order() {
        let s = AccountState::default();
        s.apply_ready(json!({"guilds":[{"id":"2"},{"id":"1"}],"user_settings":{"guild_folders":[{"guild_ids":["1"]},{"id":"8","guild_ids":["2"]}]}})).unwrap();
        assert_eq!(s.snapshot().guild_folders[0].guild_ids, ["1"]);
    }
    #[test]
    fn proto_folders() {
        let p = Settings {
            status: None,
            text: None,
            privacy: None,
            folders: Some(Folders {
                positions: vec![42],
                folders: vec![Folder {
                    guild_ids: vec![42],
                    id: Some(Int { value: 7 }),
                    name: None,
                    color: None,
                }],
            }),
        };
        let s = AccountState::default();
        s.apply_ready(json!({"user_settings_proto":STANDARD.encode(p.encode_to_vec())}))
            .unwrap();
        assert_eq!(s.snapshot().guild_folders[0].id.as_deref(), Some("7"));
    }
    #[test]
    fn dm_order_and_fallback() {
        let s = AccountState::default();
        s.apply_ready(json!({"private_channels":[{"id":"10","type":1},{"id":"2","type":1,"last_message_id":"20"}]})).unwrap();
        assert_eq!(s.snapshot().private_channels[0].id, "2");
    }
    #[test]
    fn presence_merge() {
        let s = AccountState::default();
        s.apply_ready(json!({"users":[{"id":"1","username":"a","avatar":"x"}]}))
            .unwrap();
        s.apply_dispatch(
            "PRESENCE_UPDATE",
            json!({"user":{"id":"1"},"status":"idle"}),
        )
        .unwrap();
        let v = s.snapshot();
        let u = v.user("1").unwrap();
        assert_eq!(u.avatar.as_deref(), Some("x"));
        assert_eq!(u.status.as_deref(), Some("idle"));
    }
    #[test]
    fn activity_projects_every_rich_presence_field() {
        let s = AccountState::default();
        s.apply_dispatch(
            "PRESENCE_UPDATE",
            json!({"user":{"id":"1"},"status":"online","activities":[{
                "type":1,
                "name":"Stream",
                "state":"In game",
                "details":"Ranked",
                "url":"https://twitch.tv/example",
                "emoji":{"name":"wave","id":"9","animated":true},
                "assets":{"large_image":"big","large_text":"Big","small_image":"small","small_text":"Small"},
                "timestamps":{"start":1700000000000u64,"end":1700000600000u64},
                "party":{"id":"p1","size":[2,5]},
                "buttons":[{"label":"Join","url":"https://example.com/join"}]
            }]}),
        )
        .unwrap();
        let a = &s.user("1").unwrap().activities[0];
        assert_eq!(a.kind, Some(1));
        assert_eq!(a.name.as_deref(), Some("Stream"));
        assert_eq!(a.state.as_deref(), Some("In game"));
        assert_eq!(a.details.as_deref(), Some("Ranked"));
        assert_eq!(a.url.as_deref(), Some("https://twitch.tv/example"));
        assert_eq!(
            a.emoji,
            Some(ActivityEmoji {
                name: "wave".into(),
                id: Some("9".into()),
                animated: Some(true),
            })
        );
        assert_eq!(
            a.assets,
            Some(ActivityAssets {
                large_image: Some("big".into()),
                large_text: Some("Big".into()),
                small_image: Some("small".into()),
                small_text: Some("Small".into()),
            })
        );
        assert_eq!(
            a.timestamps,
            Some(ActivityTimestamps {
                start: Some(1_700_000_000_000),
                end: Some(1_700_000_600_000),
            })
        );
        assert_eq!(
            a.party,
            Some(ActivityParty {
                id: Some("p1".into()),
                current: Some(2),
                max: Some(5),
            })
        );
        assert_eq!(
            a.buttons,
            vec![ActivityButton {
                label: "Join".into(),
                url: "https://example.com/join".into(),
            }]
        );
    }
    #[test]
    fn malformed_activity_assets_leave_the_rest_of_the_activity() {
        let s = AccountState::default();
        s.apply_dispatch(
            "PRESENCE_UPDATE",
            json!({"user":{"id":"1"},"activities":[{"type":0,"name":"Game","state":"Menu","assets":"broken","party":{"id":"p","size":[1,2]}}]}),
        )
        .unwrap();
        let a = &s.user("1").unwrap().activities[0];
        assert_eq!(a.assets, None);
        assert_eq!(a.name.as_deref(), Some("Game"));
        assert_eq!(a.state.as_deref(), Some("Menu"));
        assert_eq!(a.party.as_ref().and_then(|p| p.max), Some(2));
    }
    #[test]
    fn activity_party_size_with_one_element_leaves_max_absent() {
        let s = AccountState::default();
        s.apply_dispatch(
            "PRESENCE_UPDATE",
            json!({"user":{"id":"1"},"activities":[{"type":0,"name":"Game","party":{"id":"p","size":[3]}}]}),
        )
        .unwrap();
        let a = &s.user("1").unwrap().activities[0];
        assert_eq!(
            a.party,
            Some(ActivityParty {
                id: Some("p".into()),
                current: Some(3),
                max: None,
            })
        );
    }
    #[test]
    fn activity_button_missing_url_is_skipped() {
        let s = AccountState::default();
        s.apply_dispatch(
            "PRESENCE_UPDATE",
            json!({"user":{"id":"1"},"activities":[{"type":0,"name":"Game","buttons":[{"label":"Join"},{"label":"Watch","url":"https://example.com/watch"}]}]}),
        )
        .unwrap();
        let a = &s.user("1").unwrap().activities[0];
        assert_eq!(
            a.buttons,
            vec![ActivityButton {
                label: "Watch".into(),
                url: "https://example.com/watch".into(),
            }]
        );
    }
    #[test]
    fn activity_timestamps_accept_numeric_strings() {
        let s = AccountState::default();
        s.apply_dispatch(
            "PRESENCE_UPDATE",
            json!({"user":{"id":"1"},"activities":[{"type":0,"name":"Game","timestamps":{"start":"1700000000000","end":"soon"}}]}),
        )
        .unwrap();
        let a = &s.user("1").unwrap().activities[0];
        assert_eq!(
            a.timestamps,
            Some(ActivityTimestamps {
                start: Some(1_700_000_000_000),
                end: None,
            })
        );
    }
    #[test]
    fn supplemental_and_partial_user() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"1","username":"a"}}))
            .unwrap();
        s.apply_dispatch("READY_SUPPLEMENTAL",json!({"merged_presences":{"friends":[{"user":{"id":"1"},"status":"dnd"}]},"lazy_private_channels":[{"id":"4","type":1}]})).unwrap();
        s.apply_dispatch("USER_UPDATE", json!({"id":"1","global_name":"A"}))
            .unwrap();
        let x = s.snapshot();
        assert_eq!(x.current_user().unwrap().username.as_deref(), Some("a"));
        assert_eq!(x.current_user().unwrap().status.as_deref(), Some("dnd"));
        assert_eq!(x.private_channels.len(), 1);
    }
}

#[cfg(test)]
mod fidelity_tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn legacy_and_deduplicated_presences_are_both_projected() {
        let state = AccountState::default();
        state.apply_ready(json!({"user":{"id":"1"},"users":[{"id":"2","username":"friend","avatar":"avatar"}],"presences":[{"user":{"id":"2"},"status":"idle","activities":[{"type":0,"name":"Game"}]}],"sessions":[{"session_id":"all","status":"dnd"}]})).unwrap();
        assert_eq!(state.user("2").unwrap().status.as_deref(), Some("idle"));
        assert_eq!(state.user("1").unwrap().status.as_deref(), Some("dnd"));
        state
            .apply_dispatch(
                "READY_SUPPLEMENTAL",
                json!({"merged_presences":{"friends":[{"user_id":"2","status":"online"}]}}),
            )
            .unwrap();
        let user = state.user("2").unwrap();
        assert_eq!(user.status.as_deref(), Some("online"));
        assert_eq!(user.activities[0].name.as_deref(), Some("Game"));
        assert_eq!(user.avatar.as_deref(), Some("avatar"));
    }
    #[test]
    fn contacts_discord_does_not_name_as_present_are_offline() {
        let state = AccountState::default();
        state
            .apply_ready(json!({
                "user":{"id":"1"},
                "users":[{"id":"2","username":"away"},{"id":"3","username":"gone"},
                    {"id":"4","username":"stranger"},{"id":"5","username":"blocked"}],
                "relationships":[{"id":"2","type":1},{"id":"3","type":1},{"id":"5","type":2}],
                "private_channels":[{"id":"20","type":1,"recipient_ids":["2"]},
                    {"id":"40","type":1,"recipient_ids":["4"]}]
            }))
            .unwrap();
        let friend = |id: &str| state.relationships_snapshot().users[id].status.clone();
        let partner = |id: &str| state.private_channel_snapshot().users[id].status.clone();
        // READY itself says nothing about presences here.
        assert_eq!((friend("3"), partner("4")), (None, None));

        state
            .apply_dispatch(
                "READY_SUPPLEMENTAL",
                json!({"merged_presences":{"friends":[{"user_id":"2","status":"idle"}],"guilds":[]}}),
            )
            .unwrap();
        assert_eq!(friend("2").as_deref(), Some("idle"));
        assert_eq!(partner("2").as_deref(), Some("idle"));
        assert_eq!(friend("3").as_deref(), Some("offline"));
        assert_eq!(partner("4").as_deref(), Some("offline"));
        // Nothing is known about somebody whose presence Discord does not share.
        assert_eq!(friend("5"), None);
        // The same people, read one by one when they change.
        let ids: Vec<String> = ["2", "3", "4", "5"].map(Into::into).into();
        let read = state.users(&ids);
        let statuses: Vec<_> = read.iter().map(|user| user.status.as_deref()).collect();
        assert_eq!(
            statuses,
            [Some("idle"), Some("offline"), Some("offline"), None]
        );
        assert_eq!(state.user("4").unwrap().status, None);

        state
            .apply_dispatch(
                "PRESENCE_UPDATE",
                json!({"user":{"id":"4"},"status":"online"}),
            )
            .unwrap();
        assert_eq!(partner("4").as_deref(), Some("online"));
        // A conversation opened later.
        state
            .apply_dispatch(
                "CHANNEL_CREATE",
                json!({"id":"60","type":1,"recipients":[{"id":"6","username":"new"}]}),
            )
            .unwrap();
        assert_eq!(partner("6").as_deref(), Some("offline"));
    }
    #[test]
    fn an_equipped_avatar_decoration_is_read_and_a_broken_one_is_dropped() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"users":[
                {"id":"2","username":"decorated","avatar_decoration_data":{"asset":"a_0123456789abcdef","sku_id":"7","expires_at":null}},
                {"id":"3","username":"expiring","avatar_decoration_data":{"asset":"0123456789abcdef","sku_id":"8","expires_at":4102444800u64}},
                {"id":"4","username":"broken","avatar_decoration_data":{"asset":"../evil","sku_id":"9"}},
                {"id":"5","username":"plain"}
            ]}))
            .unwrap();
        let decorated = state.user("2").unwrap().avatar_decoration.clone().unwrap();
        assert_eq!(decorated.asset, "a_0123456789abcdef");
        assert_eq!(decorated.sku, "7");
        assert!(decorated.animated());
        assert!(decorated.active(0));
        let expiring = state.user("3").unwrap().avatar_decoration.clone().unwrap();
        assert!(!expiring.animated());
        assert!(expiring.active(1_000_000_000));
        assert!(!expiring.active(4_102_444_800));
        // A path-like asset is not a preset hash, so it never becomes a URL.
        assert!(state.user("4").unwrap().avatar_decoration.is_none());
        assert!(state.user("5").unwrap().avatar_decoration.is_none());
    }
    #[test]
    fn a_partial_decoration_payload_keeps_the_known_one() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"users":[
                {"id":"2","username":"decorated","avatar_decoration_data":{"asset":"0123456789abcdef","sku_id":"7"}}
            ]}))
            .unwrap();
        state
            .apply_dispatch(
                "PRESENCE_UPDATE",
                json!({"user":{"id":"2","avatar_decoration_data":{"sku_id":"7"}},"status":"online"}),
            )
            .unwrap();
        let user = state.user("2").unwrap();
        assert_eq!(user.status.as_deref(), Some("online"));
        assert_eq!(
            user.avatar_decoration.as_ref().map(|d| d.asset.as_str()),
            Some("0123456789abcdef")
        );
    }
    #[test]
    fn an_equipped_nameplate_is_read_and_a_broken_one_is_dropped() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"users":[
                {"id":"2","username":"plated","collectibles":{"nameplate":{"asset":"nameplates/nameplates_v3/bonsai/","sku_id":"12","label":"Bonsai","palette":"bubble_gum","expires_at":null}}},
                {"id":"3","username":"expiring","collectibles":{"nameplate":{"asset":"nameplates/v1/rose/","sku_id":"13","label":"Rose","palette":"crimson","expires_at":4102444800u64}}},
                {"id":"4","username":"unknown-palette","collectibles":{"nameplate":{"asset":"nameplates/v1/plain/","sku_id":"14","label":"Plain","palette":"chartreuse"}}},
                {"id":"5","username":"escaping","collectibles":{"nameplate":{"asset":"nameplates/../../etc/","sku_id":"15","label":"Evil"}}},
                {"id":"6","username":"absolute","collectibles":{"nameplate":{"asset":"/etc/passwd/","sku_id":"16","label":"Evil"}}},
                {"id":"7","username":"no-sku","collectibles":{"nameplate":{"asset":"nameplates/v1/x/","label":"No sku"}}},
                {"id":"8","username":"plain"}
            ]}))
            .unwrap();
        let plated = state.user("2").unwrap().nameplate.clone().unwrap();
        assert_eq!(plated.asset, "nameplates/nameplates_v3/bonsai/");
        assert_eq!(plated.sku, "12");
        assert_eq!(plated.label, "Bonsai");
        assert_eq!(plated.palette, NameplatePalette::BubbleGum);
        assert!(plated.active(0));
        let expiring = state.user("3").unwrap().nameplate.clone().unwrap();
        assert!(expiring.active(1_000_000_000));
        assert!(!expiring.active(4_102_444_800));
        // An unknown palette keeps the artwork and drops only the tint.
        let unknown = state.user("4").unwrap().nameplate.clone().unwrap();
        assert_eq!(unknown.palette, NameplatePalette::None);
        // A path that could escape the prefix, or an absolute one, never becomes a URL.
        assert!(state.user("5").unwrap().nameplate.is_none());
        assert!(state.user("6").unwrap().nameplate.is_none());
        // The SKU is the animated artwork's key, so a nameplate without one is unusable.
        assert!(state.user("7").unwrap().nameplate.is_none());
        assert!(state.user("8").unwrap().nameplate.is_none());
    }
    #[test]
    fn a_server_tag_is_read_from_primary_guild_and_cleared_by_an_explicit_update() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"users":[
                {"id":"2","username":"tagged","primary_guild":{"identity_guild_id":"9","identity_enabled":true,"tag":"SRN","badge":"abc_123"}},
                {"id":"3","username":"off","primary_guild":{"identity_guild_id":"9","identity_enabled":false,"tag":"OFF"}},
                {"id":"4","username":"long","primary_guild":{"identity_guild_id":"9","identity_enabled":true,"tag":"TOOLONG"}},
                {"id":"5","username":"legacy","clan":{"identity_guild_id":"10","identity_enabled":true,"tag":"OLD","badge":"../bad"}},
                {"id":"6","username":"nobody","primary_guild":null}
            ]}))
            .unwrap();
        let tag = state.user("2").unwrap().guild_tag.clone().unwrap();
        assert_eq!(
            (tag.guild, tag.tag.as_str(), tag.badge.as_deref()),
            (9, "SRN", Some("abc_123"))
        );
        for id in ["3", "4", "6"] {
            assert!(state.user(id).unwrap().guild_tag.is_none(), "{id}");
        }
        let legacy = state.user("5").unwrap().guild_tag.clone().unwrap();
        assert_eq!(
            (legacy.guild, legacy.tag.as_str(), legacy.badge),
            (10, "OLD", None)
        );
        // A presence update that does not mention the tag keeps it; an explicit null removes it.
        state
            .apply_dispatch(
                "PRESENCE_UPDATE",
                json!({"user":{"id":"2"},"status":"idle"}),
            )
            .unwrap();
        assert!(state.user("2").unwrap().guild_tag.is_some());
        state
            .apply_dispatch("USER_UPDATE", json!({"id":"2","primary_guild":null}))
            .unwrap();
        assert!(state.user("2").unwrap().guild_tag.is_none());
    }
    #[test]
    fn a_partial_nameplate_payload_keeps_the_known_one() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"users":[
                {"id":"2","username":"plated","collectibles":{"nameplate":{"asset":"nameplates/v1/bonsai/","sku_id":"12","label":"Bonsai","palette":"sky"}}}
            ]}))
            .unwrap();
        state
            .apply_dispatch(
                "PRESENCE_UPDATE",
                json!({"user":{"id":"2","collectibles":{"nameplate":{"sku_id":"12"}}},"status":"online"}),
            )
            .unwrap();
        let user = state.user("2").unwrap();
        assert_eq!(user.status.as_deref(), Some("online"));
        let nameplate = user.nameplate.as_ref().unwrap();
        assert_eq!(nameplate.asset, "nameplates/v1/bonsai/");
        assert_eq!(nameplate.palette, NameplatePalette::Sky);
    }
    #[test]
    fn a_nameplate_asset_must_be_a_bounded_folder_path() {
        assert!(valid_nameplate_asset("nameplates/v1/bonsai/"));
        assert!(valid_nameplate_asset("nameplates/nameplates_v3/bonsai/"));
        for bad in [
            "",
            "nameplates/",
            "nameplates",
            "nameplates/v1/bonsai",
            "/nameplates/v1/bonsai/",
            "nameplates/../bonsai/",
            "nameplates/./bonsai/",
            "nameplates//bonsai/",
            "nameplates/v1/bonsai/?x=1/",
            "nameplates/v1/bonsai/#frag/",
            "nameplates/v1/bonsai/%2e%2e/",
            "nameplates/v1/bo\\nsai/",
            "collectibles/v1/bonsai/",
        ] {
            assert!(!valid_nameplate_asset(bad), "{bad:?}");
        }
        let long = format!("nameplates/{}/", "a".repeat(MAX_NAMEPLATE_ASSET));
        assert!(!valid_nameplate_asset(&long));
    }
    #[test]
    fn every_known_palette_round_trips_and_only_none_has_no_tint() {
        for name in [
            "none",
            "crimson",
            "berry",
            "sky",
            "teal",
            "forest",
            "bubble_gum",
            "violet",
            "cobalt",
            "clover",
            "lemon",
            "white",
            "black",
        ] {
            let palette = NameplatePalette::parse(name).unwrap();
            assert_eq!(palette.name(), name);
            assert_eq!(palette.colors().is_some(), name != "none", "{name}");
        }
        assert!(NameplatePalette::parse("chartreuse").is_none());
        assert!(NameplatePalette::parse("").is_none());
        assert!(NameplatePalette::parse("Bubble_Gum").is_none());
    }
    #[test]
    fn an_equipped_name_style_is_read_and_a_broken_one_is_dropped() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"users":[
                {"id":"2","username":"styled","display_name_styles":{"font_id":3,"effect_id":2,"colors":[16711680,65280]}},
                {"id":"3","username":"solid","display_name_styles":{"font_id":0,"effect_id":0,"colors":[255]}},
                {"id":"4","username":"unknown-effect","display_name_styles":{"effect_id":99,"colors":[255]}},
                {"id":"5","username":"no-colors","display_name_styles":{"font_id":3,"effect_id":2}},
                {"id":"6","username":"empty-colors","display_name_styles":{"effect_id":2,"colors":[]}},
                {"id":"7","username":"too-many","display_name_styles":{"effect_id":2,"colors":[1,2,3,4,5]}},
                {"id":"8","username":"out-of-range","display_name_styles":{"effect_id":2,"colors":[16777216]}},
                {"id":"9","username":"negative","display_name_styles":{"effect_id":2,"colors":[-1]}},
                {"id":"10","username":"plain"}
            ]}))
            .unwrap();
        let styled = state.user("2").unwrap().name_style.clone().unwrap();
        assert_eq!(styled.font, 3);
        assert_eq!(styled.effect, NameEffect::Gradient);
        assert!(styled.effect.is_gradient());
        assert_eq!(styled.colors, [0xff0000, 0x00ff00]);
        // A single colour with no effect is a solid name, not a gradient.
        let solid = state.user("3").unwrap().name_style.clone().unwrap();
        assert_eq!(solid.effect, NameEffect::Solid);
        assert!(!solid.effect.is_gradient());
        // An unknown effect ID still shows the colours, as a solid name.
        let unknown = state.user("4").unwrap().name_style.clone().unwrap();
        assert_eq!(unknown.effect, NameEffect::Solid);
        assert_eq!(unknown.colors, [255]);
        // A style without a usable colour is dropped, so the name keeps its role colour.
        for id in ["5", "6", "7", "8", "9", "10"] {
            assert!(state.user(id).unwrap().name_style.is_none(), "{id}");
        }
    }
    #[test]
    fn a_partial_name_style_payload_keeps_the_known_one() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"users":[
                {"id":"2","username":"styled","display_name_styles":{"font_id":3,"effect_id":2,"colors":[16711680,65280]}}
            ]}))
            .unwrap();
        state
            .apply_dispatch(
                "PRESENCE_UPDATE",
                json!({"user":{"id":"2","display_name_styles":{"effect_id":2}},"status":"online"}),
            )
            .unwrap();
        let user = state.user("2").unwrap();
        assert_eq!(user.status.as_deref(), Some("online"));
        let style = user.name_style.as_ref().unwrap();
        assert_eq!(style.font, 3);
        assert_eq!(style.colors, [0xff0000, 0x00ff00]);
    }
    #[test]
    fn recipient_cosmetics_follow_explicit_gateway_removals() {
        let state = AccountState::default();
        let equipped = json!({
            "id":"2", "username":"recipient",
            "avatar_decoration_data":{"asset":"a_0123456789abcdef","sku_id":"7"},
            "collectibles":{"nameplate":{"asset":"nameplates/v1/bonsai/","sku_id":"12"}},
            "display_name_styles":{"font_id":3,"effect_id":2,"colors":[16711680,65280]}
        });
        state
            .apply_ready(json!({"user":{"id":"1"}, "private_channels":[
                {"id":"10", "type":1, "recipients":[equipped]}
            ]}))
            .unwrap();
        let recipient = || state.private_channel_snapshot().user("2").unwrap().clone();
        let known = recipient();
        assert!(known.avatar_decoration.is_some());
        assert!(known.nameplate.is_some());
        assert!(known.name_style.is_some());

        for user in [
            json!({"id":"2"}),
            json!({"id":"2", "collectibles":{"profile_effect":{"id":"8"}}}),
            json!({"id":"2", "collectibles":"unexpected"}),
            json!({"id":"2", "avatar_decoration_data":{"sku_id":"7"},
                   "collectibles":{"nameplate":{"sku_id":"12"}},
                   "display_name_styles":{"effect_id":2}}),
        ] {
            state
                .apply_dispatch("PRESENCE_UPDATE", json!({"user":user,"status":"online"}))
                .unwrap();
            let current = recipient();
            assert_eq!(current.avatar_decoration, known.avatar_decoration);
            assert_eq!(current.nameplate, known.nameplate);
            assert_eq!(current.name_style, known.name_style);
        }

        for (update, expected) in [
            (
                json!({"id":"2","avatar_decoration_data":null}),
                [false, true, true],
            ),
            (
                json!({"id":"2","collectibles":{"nameplate":null}}),
                [false, false, true],
            ),
            (
                json!({"id":"2","display_name_styles":null}),
                [false, false, false],
            ),
            (equipped, [true, true, true]),
            (json!({"id":"2","collectibles":null}), [true, false, true]),
        ] {
            state.apply_dispatch("USER_UPDATE", update).unwrap();
            let current = recipient();
            assert_eq!(
                [
                    current.avatar_decoration.is_some(),
                    current.nameplate.is_some(),
                    current.name_style.is_some(),
                ],
                expected
            );
        }
    }
    #[test]
    fn every_known_name_effect_has_its_own_id() {
        for (id, effect) in [
            (0, NameEffect::Solid),
            (1, NameEffect::Solid),
            (2, NameEffect::Gradient),
            (3, NameEffect::Neon),
            (4, NameEffect::Toon),
            (5, NameEffect::Pop),
            (6, NameEffect::Glow),
            (7, NameEffect::Prism),
            (8, NameEffect::Gummy),
            (9, NameEffect::Solid),
            (u32::MAX, NameEffect::Solid),
        ] {
            assert_eq!(NameEffect::from_id(id), effect, "{id}");
        }
        assert!(!NameEffect::Solid.is_gradient());
        for effect in [
            NameEffect::Gradient,
            NameEffect::Neon,
            NameEffect::Toon,
            NameEffect::Pop,
            NameEffect::Glow,
            NameEffect::Prism,
            NameEffect::Gummy,
        ] {
            assert!(effect.is_gradient(), "{effect:?}");
        }
    }
    #[test]
    fn a_name_style_accepts_one_to_four_real_colours() {
        let style = |colors: Vec<u32>| NameStyle {
            font: 0,
            effect: NameEffect::Gradient,
            colors,
        };
        assert!(style(vec![0]).valid());
        assert!(style(vec![0xff_ffff]).valid());
        assert!(style(vec![1, 2, 3, 4]).valid());
        assert!(!style(vec![]).valid());
        assert!(!style(vec![1, 2, 3, 4, 5]).valid());
        assert!(!style(vec![0x100_0000]).valid());
    }
    #[test]
    fn new_dm_message_changes_order_without_erasing_identity() {
        let state = AccountState::default();
        state.apply_ready(json!({"private_channels":[{"id":"10","type":1,"last_message_id":"100","recipients":[{"id":"2","username":"friend"}]},{"id":"11","type":1,"last_message_id":"200"}]})).unwrap();
        assert_eq!(state.snapshot().private_channels[0].id, "11");
        state
            .apply_dispatch(
                "MESSAGE_CREATE",
                json!({"id":"300","channel_id":"10","author":{"id":"2","avatar":"new_avatar"}}),
            )
            .unwrap();
        assert_eq!(state.snapshot().private_channels[0].id, "10");
        assert_eq!(state.user("2").unwrap().username.as_deref(), Some("friend"));
    }
    #[test]
    fn protobuf_wire_fixture_preserves_unknown_data() {
        // Preloaded settings field14 -> folders field1 -> guild_ids packed fixed64.
        let wire = vec![
            0x72, 12, 0x0a, 10, 0x0a, 8, 42, 0, 0, 0, 0, 0, 0, 0, 0xf8, 0x07, 1,
        ];
        let state = AccountState::default();
        state
            .apply_ready(json!({"user_settings_proto":STANDARD.encode(&wire)}))
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(snapshot.guild_folders[0].guild_ids, ["42"]);
    }

    /// The custom status pair as the app reads it: text from `state`, emoji from `name`.
    fn custom_status_pair(state: &AccountState) -> Option<(Option<String>, Option<String>)> {
        let snapshot = state.snapshot();
        let activity = snapshot
            .current_user()?
            .activities
            .iter()
            .find(|a| a.kind == Some(4))?;
        Some((activity.state.clone(), activity.name.clone()))
    }

    fn ready_with_me() -> AccountState {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user": {"id": "1", "username": "me"}}))
            .unwrap();
        state
    }

    /// A guild payload carrying every server-settings field.
    fn guild_settings_payload() -> Value {
        json!({
            "id": "5",
            "name": "Server",
            "owner_id": "1",
            "icon": "abc",
            "banner": "def",
            "splash": "ghi",
            "description": "A place",
            "verification_level": 2,
            "default_message_notifications": 1,
            "explicit_content_filter": 2,
            "afk_channel_id": "7",
            "afk_timeout": 300,
            "system_channel_id": "8",
            "system_channel_flags": 3,
            "mfa_level": 1,
            "preferred_locale": "en-GB",
            "features": ["COMMUNITY", "NEWS"]
        })
    }

    #[test]
    fn ready_carries_every_guild_setting() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user": {"id": "1"}, "guilds": [guild_settings_payload()]}))
            .unwrap();
        let snapshot = state.snapshot();
        let guild = snapshot.guilds.get("5").unwrap();
        assert_eq!(guild.verification_level, Some(2));
        assert_eq!(guild.default_message_notifications, Some(1));
        assert_eq!(guild.explicit_content_filter, Some(2));
        assert_eq!(guild.afk_channel_id.as_deref(), Some("7"));
        assert_eq!(guild.afk_timeout, Some(300));
        assert_eq!(guild.system_channel_id.as_deref(), Some("8"));
        assert_eq!(guild.system_channel_flags, Some(3));
        assert_eq!(guild.mfa_level, Some(1));
        assert_eq!(guild.preferred_locale.as_deref(), Some("en-GB"));
        assert_eq!(guild.banner.as_deref(), Some("def"));
        assert_eq!(guild.splash.as_deref(), Some("ghi"));
        assert_eq!(guild.description.as_deref(), Some("A place"));
        assert_eq!(
            guild.features.as_deref(),
            Some(&["COMMUNITY".to_owned(), "NEWS".to_owned()][..])
        );
    }

    #[test]
    fn guild_update_overwrites_only_the_supplied_settings() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user": {"id": "1"}, "guilds": [guild_settings_payload()]}))
            .unwrap();
        state
            .apply_dispatch(
                "GUILD_UPDATE",
                json!({"id": "5", "name": "Renamed", "verification_level": 4}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        let guild = snapshot.guilds.get("5").unwrap();
        assert_eq!(guild.name.as_deref(), Some("Renamed"));
        assert_eq!(guild.verification_level, Some(4));
        // Everything the update did not mention survives.
        assert_eq!(guild.explicit_content_filter, Some(2));
        assert_eq!(guild.afk_timeout, Some(300));
        assert_eq!(guild.preferred_locale.as_deref(), Some("en-GB"));
        assert_eq!(guild.description.as_deref(), Some("A place"));
    }

    #[test]
    fn a_guild_update_can_clear_a_channel_and_an_image() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user": {"id": "1"}, "guilds": [guild_settings_payload()]}))
            .unwrap();
        state
            .apply_dispatch(
                "GUILD_UPDATE",
                json!({"id": "5", "afk_channel_id": null, "banner": null, "description": null}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        let guild = snapshot.guilds.get("5").unwrap();
        assert_eq!(guild.afk_channel_id, None);
        assert_eq!(guild.banner, None);
        assert_eq!(guild.description, None);
        // The system channel was not mentioned, so it stays.
        assert_eq!(guild.system_channel_id.as_deref(), Some("8"));
    }

    #[test]
    fn malformed_guild_settings_keep_the_stored_values() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user": {"id": "1"}, "guilds": [guild_settings_payload()]}))
            .unwrap();
        state
            .apply_dispatch(
                "GUILD_UPDATE",
                json!({
                    "id": "5",
                    "verification_level": "high",
                    "afk_timeout": -1,
                    "system_channel_flags": [1],
                    "mfa_level": {},
                    "preferred_locale": ["en-GB"],
                    "features": "COMMUNITY"
                }),
            )
            .unwrap();
        let snapshot = state.snapshot();
        let guild = snapshot.guilds.get("5").unwrap();
        assert_eq!(guild.verification_level, Some(2));
        assert_eq!(guild.afk_timeout, Some(300));
        assert_eq!(guild.system_channel_flags, Some(3));
        assert_eq!(guild.mfa_level, Some(1));
        assert_eq!(guild.preferred_locale.as_deref(), Some("en-GB"));
        assert_eq!(guild.features.as_ref().map(Vec::len), Some(2));
    }

    #[test]
    fn a_guild_without_settings_reports_none() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user": {"id": "1"}, "guilds": [{"id": "5", "name": "Bare"}]}))
            .unwrap();
        let snapshot = state.snapshot();
        let guild = snapshot.guilds.get("5").unwrap();
        assert_eq!(guild.verification_level, None);
        assert_eq!(guild.afk_timeout, None);
        assert_eq!(guild.features, None);
    }

    #[test]
    fn settings_update_applies_status_and_custom_status() {
        let state = ready_with_me();
        state
            .apply_dispatch(
                "USER_SETTINGS_UPDATE",
                json!({
                    "status": "dnd",
                    "custom_status": {"text": "shipping", "emoji_name": "🚀"},
                    "theme": "dark",
                    "locale": "en-US",
                    "message_display_compact": true
                }),
            )
            .unwrap();
        let snapshot = state.snapshot();
        let user = snapshot.current_user().unwrap();
        assert_eq!(user.status.as_deref(), Some("dnd"));
        // Unknown keys are ignored, so the custom status stays the only activity.
        assert_eq!(user.activities.len(), 1);
        assert_eq!(
            custom_status_pair(&state),
            Some((Some("shipping".to_owned()), Some("🚀".to_owned())))
        );
    }

    #[test]
    fn settings_update_with_only_status_keeps_custom_status() {
        let state = ready_with_me();
        state
            .apply_dispatch(
                "USER_SETTINGS_UPDATE",
                json!({"status": "idle", "custom_status": {"text": "shipping", "emoji_name": "🚀"}}),
            )
            .unwrap();
        state
            .apply_dispatch("USER_SETTINGS_UPDATE", json!({"status": "online"}))
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(
            snapshot.current_user().unwrap().status.as_deref(),
            Some("online")
        );
        assert_eq!(
            custom_status_pair(&state),
            Some((Some("shipping".to_owned()), Some("🚀".to_owned())))
        );
    }

    #[test]
    fn settings_update_with_null_custom_status_clears_it() {
        let state = ready_with_me();
        state
            .apply_dispatch(
                "USER_SETTINGS_UPDATE",
                json!({"status": "dnd", "custom_status": {"text": "shipping", "emoji_name": "🚀"}}),
            )
            .unwrap();
        state
            .apply_dispatch("USER_SETTINGS_UPDATE", json!({"custom_status": null}))
            .unwrap();
        let snapshot = state.snapshot();
        let user = snapshot.current_user().unwrap();
        assert!(user.activities.is_empty());
        // Clearing the custom status leaves the presence status alone.
        assert_eq!(user.status.as_deref(), Some("dnd"));
        assert_eq!(custom_status_pair(&state), None);
    }

    #[test]
    fn settings_update_accepts_an_emoji_only_custom_status() {
        let state = ready_with_me();
        state
            .apply_dispatch(
                "USER_SETTINGS_UPDATE",
                json!({"custom_status": {"text": "", "emoji_name": "🚀"}}),
            )
            .unwrap();
        assert_eq!(
            custom_status_pair(&state),
            Some((None, Some("🚀".to_owned())))
        );
    }

    #[test]
    fn malformed_custom_status_keeps_the_previous_value() {
        let state = ready_with_me();
        state
            .apply_dispatch(
                "USER_SETTINGS_UPDATE",
                json!({"status": "dnd", "custom_status": {"text": "shipping", "emoji_name": "🚀"}}),
            )
            .unwrap();
        for payload in [
            json!({"custom_status": "shipping"}),
            json!({"custom_status": ["shipping"]}),
            json!({"custom_status": 4}),
        ] {
            state
                .apply_dispatch("USER_SETTINGS_UPDATE", payload)
                .unwrap();
        }
        let snapshot = state.snapshot();
        assert_eq!(
            snapshot.current_user().unwrap().status.as_deref(),
            Some("dnd")
        );
        assert_eq!(
            custom_status_pair(&state),
            Some((Some("shipping".to_owned()), Some("🚀".to_owned())))
        );
    }

    #[test]
    fn ready_carries_private_notes_and_skips_empty_ones() {
        let state = AccountState::default();
        state
            .apply_ready(json!({
                "user": {"id": "1", "username": "me"},
                "notes": {"7": "owes me a coffee", "8": "", "9": 42}
            }))
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(snapshot.note("7"), Some("owes me a coffee"));
        assert_eq!(snapshot.note("8"), None);
        assert_eq!(snapshot.note("9"), None);
        assert_eq!(snapshot.note("10"), None);
        assert_eq!(snapshot.notes.len(), 1);
    }

    #[test]
    fn a_note_update_sets_and_clears_one_note() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user": {"id": "1", "username": "me"}}))
            .unwrap();
        state
            .apply_dispatch("USER_NOTE_UPDATE", json!({"id": "7", "note": "hi"}))
            .unwrap();
        assert_eq!(state.snapshot().note("7"), Some("hi"));
        state
            .apply_dispatch("USER_NOTE_UPDATE", json!({"id": "7", "note": ""}))
            .unwrap();
        assert_eq!(state.snapshot().note("7"), None);
        state
            .apply_dispatch("USER_NOTE_UPDATE", json!({"note": "no id"}))
            .unwrap();
        assert!(state.snapshot().notes.is_empty());
    }

    fn ready_with_user_settings(settings: Value) -> AccountState {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user": {"id": "1", "username": "me"}, "user_settings": settings}))
            .unwrap();
        state
    }

    #[test]
    fn ready_carries_the_theme() {
        let state = ready_with_user_settings(json!({"theme": "light"}));
        assert_eq!(
            state.snapshot().user_settings().theme.as_deref(),
            Some("light")
        );
    }

    #[test]
    fn ready_carries_the_locale() {
        let state = ready_with_user_settings(json!({"locale": "en-GB"}));
        assert_eq!(
            state.snapshot().user_settings().locale.as_deref(),
            Some("en-GB")
        );
    }

    #[test]
    fn ready_carries_compact_messages() {
        let state = ready_with_user_settings(json!({"message_display_compact": true}));
        assert_eq!(
            state.snapshot().user_settings().message_display_compact,
            Some(true)
        );
    }

    #[test]
    fn ready_carries_inline_attachment_media() {
        let state = ready_with_user_settings(json!({"inline_attachment_media": false}));
        assert_eq!(
            state.snapshot().user_settings().inline_attachment_media,
            Some(false)
        );
    }

    #[test]
    fn ready_carries_render_embeds() {
        let state = ready_with_user_settings(json!({"render_embeds": true}));
        assert_eq!(state.snapshot().user_settings().render_embeds, Some(true));
    }

    #[test]
    fn ready_carries_gif_auto_play() {
        let state = ready_with_user_settings(json!({"gif_auto_play": false}));
        assert_eq!(state.snapshot().user_settings().gif_auto_play, Some(false));
    }

    #[test]
    fn ready_carries_animate_emoji() {
        let state = ready_with_user_settings(json!({"animate_emoji": true}));
        assert_eq!(state.snapshot().user_settings().animate_emoji, Some(true));
    }

    #[test]
    fn ready_carries_the_explicit_content_filter() {
        for (raw, expected) in [(0, Some(0)), (1, Some(1)), (2, Some(2)), (3, None)] {
            let state = ready_with_user_settings(json!({ "explicit_content_filter": raw }));
            assert_eq!(
                state.snapshot().user_settings().explicit_content_filter,
                expected,
                "explicit_content_filter {raw}"
            );
        }
    }

    #[test]
    fn ready_carries_the_friend_source_flags() {
        let state = ready_with_user_settings(json!({
            "friend_source_flags": {"all": true, "mutual_guilds": false, "mutual_friends": true}
        }));
        assert_eq!(
            state.snapshot().user_settings().friend_source_flags,
            Some(FriendSourceFlags {
                all: true,
                mutual_guilds: false,
                mutual_friends: true,
            })
        );
    }

    #[test]
    fn a_friend_source_flag_object_without_keys_reads_as_all_false() {
        let state = ready_with_user_settings(json!({"friend_source_flags": {}}));
        assert_eq!(
            state.snapshot().user_settings().friend_source_flags,
            Some(FriendSourceFlags::default())
        );
    }

    #[test]
    fn ready_carries_every_privacy_boolean() {
        let keys = [
            "default_guilds_restricted",
            "allow_accessibility_detection",
            "detect_platform_accounts",
            "passwordless",
            "contact_sync_enabled",
            "activity_joining_restricted",
            "view_nsfw_guilds",
            "view_nsfw_commands",
            "developer_mode",
            "disable_games_tab",
            "enable_tts_command",
            "stream_notifications_enabled",
            "show_current_game",
        ];
        for key in keys {
            let state = ready_with_user_settings(json!({ key: true }));
            let settings = state.snapshot();
            let settings = settings.user_settings();
            let stored = match key {
                "default_guilds_restricted" => settings.default_guilds_restricted,
                "allow_accessibility_detection" => settings.allow_accessibility_detection,
                "detect_platform_accounts" => settings.detect_platform_accounts,
                "passwordless" => settings.passwordless,
                "contact_sync_enabled" => settings.contact_sync_enabled,
                "activity_joining_restricted" => settings.activity_joining_restricted,
                "view_nsfw_guilds" => settings.view_nsfw_guilds,
                "view_nsfw_commands" => settings.view_nsfw_commands,
                "developer_mode" => settings.developer_mode,
                "disable_games_tab" => settings.disable_games_tab,
                "enable_tts_command" => settings.enable_tts_command,
                "stream_notifications_enabled" => settings.stream_notifications_enabled,
                "show_current_game" => settings.show_current_game,
                other => panic!("unhandled key {other}"),
            };
            assert_eq!(stored, Some(true), "{key}");
        }
    }

    #[test]
    fn ready_carries_the_restricted_guilds() {
        let state = ready_with_user_settings(json!({
            "restricted_guilds": ["5", "7", "0", "not-an-id", 9]
        }));
        assert_eq!(
            state.snapshot().user_settings().restricted_guilds,
            Some(vec![5, 7])
        );
    }

    #[test]
    fn settings_update_overwrites_only_the_supplied_privacy_preferences() {
        let state = ready_with_user_settings(json!({
            "explicit_content_filter": 2,
            "friend_source_flags": {"all": true, "mutual_guilds": true, "mutual_friends": true},
            "default_guilds_restricted": true,
            "restricted_guilds": ["5"],
            "developer_mode": true,
            "view_nsfw_guilds": true
        }));
        state
            .apply_dispatch(
                "USER_SETTINGS_UPDATE",
                json!({
                    "explicit_content_filter": 0,
                    "friend_source_flags": {"all": false, "mutual_guilds": true, "mutual_friends": false},
                    "restricted_guilds": ["7", "8"]
                }),
            )
            .unwrap();
        let snapshot = state.snapshot();
        let settings = snapshot.user_settings();
        assert_eq!(settings.explicit_content_filter, Some(0));
        assert_eq!(
            settings.friend_source_flags,
            Some(FriendSourceFlags {
                all: false,
                mutual_guilds: true,
                mutual_friends: false,
            })
        );
        assert_eq!(settings.restricted_guilds, Some(vec![7, 8]));
        assert_eq!(settings.default_guilds_restricted, Some(true));
        assert_eq!(settings.developer_mode, Some(true));
        assert_eq!(settings.view_nsfw_guilds, Some(true));
    }

    #[test]
    fn malformed_privacy_preferences_keep_the_stored_values() {
        let state = ready_with_user_settings(json!({
            "explicit_content_filter": 1,
            "friend_source_flags": {"all": true, "mutual_guilds": false, "mutual_friends": false},
            "default_guilds_restricted": true,
            "restricted_guilds": ["5"],
            "developer_mode": true
        }));
        for payload in [
            json!({
                "explicit_content_filter": 9,
                "friend_source_flags": "all",
                "default_guilds_restricted": "yes",
                "restricted_guilds": "5",
                "developer_mode": 1
            }),
            json!({
                "explicit_content_filter": null,
                "friend_source_flags": null,
                "restricted_guilds": null
            }),
        ] {
            state
                .apply_dispatch("USER_SETTINGS_UPDATE", payload)
                .unwrap();
        }
        let snapshot = state.snapshot();
        let settings = snapshot.user_settings();
        assert_eq!(settings.explicit_content_filter, Some(1));
        assert_eq!(
            settings.friend_source_flags,
            Some(FriendSourceFlags {
                all: true,
                mutual_guilds: false,
                mutual_friends: false,
            })
        );
        assert_eq!(settings.default_guilds_restricted, Some(true));
        assert_eq!(settings.restricted_guilds, Some(vec![5]));
        assert_eq!(settings.developer_mode, Some(true));
    }

    #[test]
    fn settings_update_overwrites_only_the_supplied_preferences() {
        let state = ready_with_user_settings(json!({
            "theme": "dark",
            "locale": "en-US",
            "message_display_compact": false,
            "inline_attachment_media": true,
            "render_embeds": true,
            "gif_auto_play": true,
            "animate_emoji": true
        }));
        state
            .apply_dispatch(
                "USER_SETTINGS_UPDATE",
                json!({"theme": "light", "message_display_compact": true}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        let settings = snapshot.user_settings();
        assert_eq!(settings.theme.as_deref(), Some("light"));
        assert_eq!(settings.message_display_compact, Some(true));
        assert_eq!(settings.locale.as_deref(), Some("en-US"));
        assert_eq!(settings.inline_attachment_media, Some(true));
        assert_eq!(settings.render_embeds, Some(true));
        assert_eq!(settings.gif_auto_play, Some(true));
        assert_eq!(settings.animate_emoji, Some(true));
    }

    #[test]
    fn malformed_preferences_keep_the_stored_values() {
        let state = ready_with_user_settings(json!({
            "theme": "dark",
            "locale": "en-US",
            "message_display_compact": true,
            "inline_attachment_media": false,
            "render_embeds": true,
            "gif_auto_play": false,
            "animate_emoji": true
        }));
        for payload in [
            json!({
                "theme": 4,
                "locale": ["en-US"],
                "message_display_compact": "yes",
                "inline_attachment_media": null,
                "render_embeds": 1,
                "gif_auto_play": "false",
                "animate_emoji": {}
            }),
            json!({"theme": null, "locale": null}),
        ] {
            state
                .apply_dispatch("USER_SETTINGS_UPDATE", payload)
                .unwrap();
        }
        let snapshot = state.snapshot();
        let settings = snapshot.user_settings();
        assert_eq!(settings.theme.as_deref(), Some("dark"));
        assert_eq!(settings.locale.as_deref(), Some("en-US"));
        assert_eq!(settings.message_display_compact, Some(true));
        assert_eq!(settings.inline_attachment_media, Some(false));
        assert_eq!(settings.render_embeds, Some(true));
        assert_eq!(settings.gif_auto_play, Some(false));
        assert_eq!(settings.animate_emoji, Some(true));
    }

    #[test]
    fn unknown_dispatch_name_is_a_no_op() {
        let state = ready_with_me();
        state
            .apply_dispatch(
                "USER_SETTINGS_UPDATE",
                json!({"status": "dnd", "custom_status": {"text": "shipping", "emoji_name": "🚀"}}),
            )
            .unwrap();
        state
            .apply_dispatch(
                "USER_SETTINGS_UPDATE_UNKNOWN",
                json!({"status": "offline", "custom_status": null}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(
            snapshot.current_user().unwrap().status.as_deref(),
            Some("dnd")
        );
        assert_eq!(
            custom_status_pair(&state),
            Some((Some("shipping".to_owned()), Some("🚀".to_owned())))
        );
    }
}

#[cfg(test)]
mod member_tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn list_projection_stays_within_the_row_bound() {
        let s = AccountState::default();
        s.select_member_list("g", "c");
        let items: Vec<_> = (0..MEMBER_LIST_LIMIT + 1)
            .map(|i| json!({"member":{"user":{"id":i.to_string()}}}))
            .collect();
        s.apply_dispatch("GUILD_MEMBER_LIST_UPDATE", json!({"guild_id":"g","id":"list","ops":[{"op":"SYNC","range":[0,MEMBER_LIST_LIMIT],"items":items},{"op":"INSERT","index":0,"item":{"member":{"user":{"id":"new"}}}}]})).unwrap();
        let snapshot = s.snapshot();
        let list = snapshot.selected_member_list.unwrap();
        assert_eq!(list.items.len(), MEMBER_LIST_LIMIT);
        assert_eq!(list.items[&0], MemberListItem::Member("new".into()));
        assert!(!list.items.contains_key(&MEMBER_LIST_LIMIT));
        assert!(!snapshot.users.contains_key(&MEMBER_LIST_LIMIT.to_string()));
    }
    #[test]
    fn scrolling_asks_for_further_chunks_and_keeps_dropped_rows() {
        let s = AccountState::default();
        assert!(s.select_member_list("g", "c"));
        let rows = |from: usize, to: usize| -> Vec<Value> {
            (from..=to)
                .map(|i| json!({"member":{"user":{"id":i.to_string()}}}))
                .collect()
        };
        let apply = |ops: Value| {
            s.apply_dispatch(
                "GUILD_MEMBER_LIST_UPDATE",
                json!({"guild_id":"g","id":"list","groups":[{"id":"online","count":250}],"ops":ops}),
            )
            .unwrap()
        };
        // Nothing arrived yet, so there is nothing to scroll past.
        assert_eq!(s.request_member_chunk(false), None);
        apply(json!([{"op":"SYNC","range":[0,99],"items":rows(0, 99)}]));
        assert_eq!(s.request_member_chunk(false), Some(("c".into(), 1, 0)));
        // Still loading: scrolling again asks nothing, a retry asks the same chunk again.
        assert_eq!(s.request_member_chunk(false), None);
        assert_eq!(s.request_member_chunk(true), Some(("c".into(), 1, 1)));
        apply(json!([{"op":"SYNC","range":[100,199],"items":rows(100, 199)}]));
        assert_eq!(s.request_member_chunk(false), Some(("c".into(), 2, 0)));
        apply(json!([
            {"op":"INVALIDATE","range":[100,199]},
            {"op":"SYNC","range":[200,250],"items":rows(200, 250)}
        ]));
        // 251 rows in total: the third chunk is the last one.
        assert_eq!(s.request_member_chunk(false), None);
        // The projection the app reads must still know who the retained rows are.
        let projected = s.member_list_snapshot();
        assert!(projected.users.contains_key("150") || projected.members["g"].contains_key("150"));
        assert!(projected.members["g"].contains_key("150"));
        let list = projected.selected_member_list.unwrap();
        assert_eq!(list.items.len(), 151);
        assert_eq!(list.retained.len(), 100);
        apply(json!([{"op":"SYNC","range":[100,100],"items":rows(100, 100)}]));
        assert_eq!(
            s.snapshot().selected_member_list.unwrap().retained.len(),
            99
        );
        // The list shrinking above the asked rows ends the wait for them.
        s.apply_dispatch(
            "GUILD_MEMBER_LIST_UPDATE",
            json!({"guild_id":"g","id":"list","groups":[{"id":"online","count":50}],"ops":[{"op":"INVALIDATE","range":[200,299]}]}),
        )
        .unwrap();
        let list = s.snapshot().selected_member_list.unwrap();
        assert!(list.chunk_loaded() && !list.has_more());
        assert!(!s.select_member_list("g", "c"));
        assert!(s.select_member_list("g", "other"));
    }
    #[test]
    fn selection_survives_ready_but_resets_list_and_same_selection_is_stable() {
        let s = AccountState::default();
        s.select_member_list("g", "c");
        s.apply_dispatch("GUILD_MEMBER_LIST_UPDATE", json!({"guild_id":"g","id":"old","member_count":1,"ops":[{"op":"SYNC","range":[0,0],"items":[{"member":{"user":{"id":"u"}}}]}]})).unwrap();
        s.select_member_list("g", "c");
        assert_eq!(
            s.snapshot()
                .selected_member_list
                .unwrap()
                .list_id
                .as_deref(),
            Some("old")
        );
        s.apply_ready(json!({})).unwrap();
        let list = s.snapshot().selected_member_list.unwrap();
        assert_eq!(
            (list.guild_id.as_str(), list.channel_id.as_str()),
            ("g", "c")
        );
        assert!(list.list_id.is_none());
        assert!(list.member_count.is_none());
        assert!(list.items.is_empty());
    }
    #[test]
    fn sparse_list_operations_and_member_updates() {
        let s = AccountState::default();
        s.select_member_list("g", "c");
        s.apply_dispatch("GUILD_MEMBER_LIST_UPDATE", json!({"guild_id":"g","id":"list","member_count":2,"ops":[{"op":"SYNC","range":[1,2],"items":[{"group":{"id":"online","count":2}},{"member":{"user":{"id":"u","username":"Name"},"nick":"N","roles":["r"],"presence":{"user":{"id":"u"},"status":"online"}}}]}]})).unwrap();
        s.apply_dispatch("GUILD_MEMBER_LIST_UPDATE", json!({"guild_id":"g","id":"list","ops":[{"op":"INSERT","index":2,"item":{"member":{"user":{"id":"v"}}}},{"op":"DELETE","index":1},{"op":"UPDATE","index":1,"item":{"member":{"user":{"id":"v"},"nick":"V"}}},{"op":"DELETE","index":999999999}]})).unwrap();
        s.apply_dispatch(
            "GUILD_MEMBER_UPDATE",
            json!({"guild_id":"g","user":{"id":"u"},"nick":null,"avatar":"a","roles":[]}),
        )
        .unwrap();
        let x = s.snapshot();
        let l = x.selected_member_list.unwrap();
        assert!(!l.items.contains_key(&0));
        assert_eq!(l.items[&1], MemberListItem::Member("v".into()));
        assert_eq!(l.items[&2], MemberListItem::Member("u".into()));
        assert_eq!(x.members["g"]["u"].nick, None);
        assert_eq!(x.members["g"]["u"].avatar.as_deref(), Some("a"));
        assert_eq!(x.users["u"].status.as_deref(), Some("online"));
        s.select_member_list("g", "other");
        assert!(s.snapshot().selected_member_list.unwrap().items.is_empty());
    }
}

#[cfg(test)]
mod channel_projection_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn ready_shapes_order_categories_threads_and_private_channels() {
        let s = AccountState::default();
        s.apply_ready(json!({"guilds":[
            {"id":"g","properties":{"name":"Wrapped"},"channels":[
                {"id":"10","type":0,"position":1,"parent_id":"category","name":"ten"},
                {"id":"2","type":99,"position":1,"topic":"future"},
                {"id":"category","type":4,"position":0},
                {"id":"missing","type":0}],
             "threads":[{"id":"thread","type":11,"parent_id":"10","owner_id":"u","flags":2,
                "thread_metadata":{"archived":false,"locked":true,"invitable":false,
                "auto_archive_duration":60,"archive_timestamp":"synthetic","create_timestamp":"created"}}]},
            {"id":"plain","name":"Plain","channels":[{"id":"c","type":2}]}
        ],"private_channels":[{"id":"dm","type":1,"name":"private"}]})).unwrap();
        let channels = s.guild_channels("g").unwrap();
        assert_eq!(
            channels.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
            ["category", "2", "10", "missing", "thread"]
        );
        assert_eq!(channels[1].kind, Some(99));
        assert_eq!(channels[2].parent_id.as_deref(), Some("category"));
        let thread = &channels[4];
        assert_eq!(thread.parent_id.as_deref(), Some("10"));
        assert_eq!(thread.owner_id.as_deref(), Some("u"));
        assert_eq!(thread.flags, Some(2));
        let metadata = thread.thread_metadata.as_ref().unwrap();
        assert_eq!(metadata.archived, Some(false));
        assert_eq!(metadata.locked, Some(true));
        assert_eq!(metadata.invitable, Some(false));
        assert_eq!(metadata.auto_archive_duration, Some(60));
        assert_eq!(metadata.archive_timestamp.as_deref(), Some("synthetic"));
        assert_eq!(metadata.create_timestamp.as_deref(), Some("created"));
        assert_eq!(s.guild_channels("plain").unwrap()[0].id, "c");
        assert!(s.guild_channels("unknown").is_none());
        assert_eq!(s.snapshot().private_channels[0].id, "dm");
    }

    #[test]
    fn events_merge_sparse_fields_clear_nulls_and_keep_private_channels_distinct() {
        let s = AccountState::default();
        s.apply_ready(json!({"guilds":[{"id":"g"}]})).unwrap();
        s.apply_dispatch(
            "CHANNEL_CREATE",
            json!({"id":"c","guild_id":"g","type":11,
            "name":"original","position":3,"parent_id":"p","topic":"topic","nsfw":true,
            "rate_limit_per_user":30,
            "thread_metadata":{"archived":false,"locked":true}}),
        )
        .unwrap();
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","name":"changed",
            "parent_id":null,"position":"invalid","thread_metadata":{"archived":true}}),
        )
        .unwrap();
        let c = s.guild_channels("g").unwrap().remove(0);
        assert_eq!(c.name.as_deref(), Some("changed"));
        assert_eq!(c.kind, Some(11));
        assert_eq!(c.position, Some(3));
        assert_eq!(c.topic.as_deref(), Some("topic"));
        assert_eq!(c.nsfw, Some(true));
        assert_eq!(c.rate_limit_per_user, Some(30));
        assert!(c.parent_id.is_none());
        let metadata = c.thread_metadata.unwrap();
        assert_eq!(metadata.archived, Some(true));
        assert_eq!(metadata.locked, Some(true));
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","guild_id":"g","thread_metadata":null}),
        )
        .unwrap();
        assert!(s.guild_channels("g").unwrap()[0].thread_metadata.is_none());
        s.apply_dispatch("CHANNEL_CREATE", json!({"id":"dm","type":3,"name":"group"}))
            .unwrap();
        s.apply_dispatch("CHANNEL_UPDATE", json!({"id":"dm","name":"renamed"}))
            .unwrap();
        s.apply_dispatch(
            "CHANNEL_CREATE",
            json!({"id":"orphan","guild_id":"gone","type":0}),
        )
        .unwrap();
        assert_eq!(s.guild_channels("g").unwrap().len(), 1);
        assert_eq!(
            s.snapshot().private_channels[0].name.as_deref(),
            Some("renamed")
        );
        s.apply_dispatch("CHANNEL_DELETE", json!({"id":"c"}))
            .unwrap();
        assert!(s.guild_channels("g").unwrap().is_empty());
        assert_eq!(s.snapshot().private_channels.len(), 1);
        s.apply_dispatch("CHANNEL_DELETE", json!({"id":"dm"}))
            .unwrap();
        assert!(s.snapshot().private_channels.is_empty());
    }

    #[test]
    fn private_channel_metadata_merges_sparse_request_and_group_icon_updates() {
        let state = AccountState::default();
        state.apply_ready(json!({"user": {"id": "1"}, "private_channels": [
            {"id":"11", "type":1, "is_message_request":true, "is_spam":true, "flags":32, "icon":"not_a_group"},
            {"id":"12", "type":1},
            {"id":"13", "type":3, "is_message_request":true, "icon":"group_first"},
        ]})).unwrap();
        assert!(state.private_channel("11").unwrap().is_message_request);
        assert!(state.private_channel("11").unwrap().icon.is_none());
        assert!(!state.private_channel("12").unwrap().is_message_request);
        assert!(!state.private_channel("13").unwrap().is_message_request);
        assert_eq!(
            state.private_channel("13").unwrap().icon.as_deref(),
            Some("group_first")
        );

        state
            .apply_dispatch("CHANNEL_UPDATE", json!({"id":11, "name":"sparse"}))
            .unwrap();
        state
            .apply_dispatch(
                "CHANNEL_UPDATE",
                json!({"id":"11", "is_message_request":null}),
            )
            .unwrap();
        assert!(state.private_channel("11").unwrap().is_message_request);
        state
            .apply_dispatch(
                "CHANNEL_UPDATE",
                json!({"id":"11", "is_message_request":false}),
            )
            .unwrap();
        assert!(!state.private_channel("11").unwrap().is_message_request);
        state
            .apply_dispatch(
                "CHANNEL_UPDATE",
                json!({"id":"12", "is_message_request":true}),
            )
            .unwrap();
        assert!(state.clear_message_request("12"));
        assert!(!state.clear_message_request("12"));
        assert!(!state.clear_message_request("13"));

        state
            .apply_dispatch("CHANNEL_UPDATE", json!({"id":"13", "name":"renamed"}))
            .unwrap();
        assert_eq!(
            state.private_channel("13").unwrap().icon.as_deref(),
            Some("group_first")
        );
        state
            .apply_dispatch(
                "CHANNEL_UPDATE",
                json!({"id":"13", "icon":"group_second", "is_message_request":true}),
            )
            .unwrap();
        assert_eq!(
            state.private_channel("13").unwrap().icon.as_deref(),
            Some("group_second")
        );
        assert!(!state.private_channel("13").unwrap().is_message_request);
        state
            .apply_dispatch("CHANNEL_UPDATE", json!({"id":"13", "icon":null}))
            .unwrap();
        assert!(state.private_channel("13").unwrap().icon.is_none());
        state
            .apply_dispatch("CHANNEL_DELETE", json!({"id":"12"}))
            .unwrap();
        assert!(!state.clear_message_request("12"));
        assert!(state.private_channel("12").is_none());
    }

    #[test]
    fn a_thread_list_sync_upserts_every_listed_thread() {
        let s = AccountState::default();
        s.apply_ready(json!({"guilds":[{"id":"g","channels":[{"id":"parent","type":0}]}]}))
            .unwrap();
        s.apply_dispatch(
            "THREAD_LIST_SYNC",
            json!({
                "guild_id": "g",
                "channel_ids": ["parent"],
                "threads": [
                    {"id":"t1","guild_id":"g","type":11,"parent_id":"parent","name":"one",
                     "thread_metadata":{"archived":false}},
                    {"id":"t2","guild_id":"g","type":10,"parent_id":"parent","name":"two"}
                ]
            }),
        )
        .unwrap();
        let channels = s.guild_channels("g").unwrap();
        let ids: Vec<_> = channels.iter().map(|c| c.id.as_str()).collect();
        assert_eq!(ids, ["parent", "t1", "t2"]);
        let thread = channels.iter().find(|c| c.id == "t1").unwrap();
        assert_eq!(thread.name.as_deref(), Some("one"));
        assert_eq!(thread.parent_id.as_deref(), Some("parent"));
        assert_eq!(
            thread.thread_metadata.as_ref().unwrap().archived,
            Some(false)
        );
    }

    #[test]
    fn a_thread_list_sync_removes_an_obfuscated_thread() {
        let s = AccountState::default();
        s.apply_ready(json!({"guilds":[{"id":"g","channels":[
            {"id":"parent","type":0},
            {"id":"t1","guild_id":"g","type":11,"parent_id":"parent","name":"one"}
        ]}]}))
        .unwrap();
        assert_eq!(s.guild_channels("g").unwrap().len(), 2);
        // Bit 17 means the account may no longer see the thread.
        s.apply_dispatch(
            "THREAD_LIST_SYNC",
            json!({
                "guild_id": "g",
                "threads": [
                    {"id":"t1","guild_id":"g","type":11,"parent_id":"parent","flags":131072}
                ]
            }),
        )
        .unwrap();
        let ids: Vec<_> = s
            .guild_channels("g")
            .unwrap()
            .iter()
            .map(|c| c.id.clone())
            .collect();
        assert_eq!(ids, ["parent"]);
    }

    #[test]
    fn a_thread_list_sync_ignores_entries_that_are_not_threads() {
        let s = AccountState::default();
        s.apply_ready(json!({"guilds":[{"id":"g","channels":[{"id":"parent","type":0}]}]}))
            .unwrap();
        s.apply_dispatch(
            "THREAD_LIST_SYNC",
            json!({
                "guild_id": "g",
                "threads": [
                    // A text channel is not a thread.
                    {"id":"c","guild_id":"g","type":0,"parent_id":"parent"},
                    // A thread with no parent cannot be placed.
                    {"id":"orphan","guild_id":"g","type":11},
                    // A thread that is its own parent is malformed.
                    {"id":"self","guild_id":"g","type":11,"parent_id":"self"},
                    // A thread from another guild is not ours.
                    {"id":"other","guild_id":"h","type":11,"parent_id":"parent"},
                    // A sync for a guild the account does not have is ignored entirely.
                    {"id":"t1","guild_id":"g","type":11,"parent_id":"parent","name":"one"}
                ]
            }),
        )
        .unwrap();
        let ids: Vec<_> = s
            .guild_channels("g")
            .unwrap()
            .iter()
            .map(|c| c.id.clone())
            .collect();
        assert_eq!(ids, ["parent", "t1"]);
        s.apply_dispatch(
            "THREAD_LIST_SYNC",
            json!({"guild_id":"gone","threads":[
                {"id":"t9","guild_id":"gone","type":11,"parent_id":"parent"}
            ]}),
        )
        .unwrap();
        assert!(s.guild_channels("gone").is_none());
    }

    #[test]
    fn a_thread_members_update_records_the_current_account_joining() {
        let s = AccountState::default();
        s.apply_ready(json!({
            "user": {"id": "me"},
            "guilds": [{"id": "g", "channels": [
                {"id": "parent", "type": 0},
                {"id": "t1", "type": 11, "parent_id": "parent"}
            ]}]
        }))
        .unwrap();
        s.apply_dispatch(
            "THREAD_MEMBERS_UPDATE",
            json!({
                "id": "t1", "guild_id": "g", "member_count": 2,
                "added_members": [
                    {"id":"t1","user_id":"other","join_timestamp":"2026-01-01T00:00:00Z"},
                    {"id":"t1","user_id":"me","join_timestamp":"2026-01-02T00:00:00Z","flags":1}
                ]
            }),
        )
        .unwrap();
        let thread = s
            .guild_channels("g")
            .unwrap()
            .into_iter()
            .find(|c| c.id == "t1")
            .unwrap();
        let member = thread.member.unwrap();
        assert_eq!(member.user_id.as_deref(), Some("me"));
        assert_eq!(
            member.join_timestamp.as_deref(),
            Some("2026-01-02T00:00:00Z")
        );
        assert_eq!(member.flags, Some(1));
    }

    #[test]
    fn a_thread_members_update_clears_membership_when_the_account_is_removed() {
        let s = AccountState::default();
        s.apply_ready(json!({
            "user": {"id": "me"},
            "guilds": [{"id": "g", "channels": [
                {"id": "parent", "type": 0},
                {"id": "t1", "type": 11, "parent_id": "parent",
                 "member": {"id":"t1","user_id":"me","join_timestamp":"2026-01-01T00:00:00Z"}}
            ]}]
        }))
        .unwrap();
        // Someone else leaving says nothing about this account.
        s.apply_dispatch(
            "THREAD_MEMBERS_UPDATE",
            json!({"id":"t1","guild_id":"g","removed_member_ids":["other"]}),
        )
        .unwrap();
        let thread = s
            .guild_channels("g")
            .unwrap()
            .into_iter()
            .find(|c| c.id == "t1")
            .unwrap();
        assert!(thread.member.is_some());
        s.apply_dispatch(
            "THREAD_MEMBERS_UPDATE",
            json!({"id":"t1","guild_id":"g","removed_member_ids":["me"]}),
        )
        .unwrap();
        let thread = s
            .guild_channels("g")
            .unwrap()
            .into_iter()
            .find(|c| c.id == "t1")
            .unwrap();
        assert!(thread.member.is_none());
    }

    #[test]
    fn a_thread_member_update_records_only_the_current_account() {
        let s = AccountState::default();
        s.apply_ready(json!({
            "user": {"id": "me"},
            "guilds": [{"id": "g", "channels": [
                {"id": "parent", "type": 0},
                {"id": "t1", "type": 11, "parent_id": "parent"}
            ]}]
        }))
        .unwrap();
        s.apply_dispatch(
            "THREAD_MEMBER_UPDATE",
            json!({"id":"t1","guild_id":"g","user_id":"other",
                   "join_timestamp":"2026-01-01T00:00:00Z"}),
        )
        .unwrap();
        let thread = s
            .guild_channels("g")
            .unwrap()
            .into_iter()
            .find(|c| c.id == "t1")
            .unwrap();
        assert!(thread.member.is_none());
        s.apply_dispatch(
            "THREAD_MEMBER_UPDATE",
            json!({"id":"t1","guild_id":"g","user_id":"me",
                   "join_timestamp":"2026-01-03T00:00:00Z"}),
        )
        .unwrap();
        let thread = s
            .guild_channels("g")
            .unwrap()
            .into_iter()
            .find(|c| c.id == "t1")
            .unwrap();
        assert_eq!(
            thread.member.unwrap().join_timestamp.as_deref(),
            Some("2026-01-03T00:00:00Z")
        );
    }

    #[test]
    fn thread_membership_events_never_invent_a_channel() {
        let s = AccountState::default();
        s.apply_ready(json!({
            "user": {"id": "me"},
            "guilds": [{"id": "g", "channels": [{"id": "parent", "type": 0}]}]
        }))
        .unwrap();
        s.apply_dispatch(
            "THREAD_MEMBERS_UPDATE",
            json!({"id":"ghost","guild_id":"g","added_members":[{"user_id":"me"}]}),
        )
        .unwrap();
        s.apply_dispatch(
            "THREAD_MEMBER_UPDATE",
            json!({"id":"ghost","guild_id":"g","user_id":"me"}),
        )
        .unwrap();
        let ids: Vec<_> = s
            .guild_channels("g")
            .unwrap()
            .iter()
            .map(|c| c.id.clone())
            .collect();
        assert_eq!(ids, ["parent"]);
    }

    #[test]
    fn a_thread_roster_entry_names_its_member() {
        assert_eq!(
            roster_display_name(
                &json!({"member":{"nick":"Nick","user":{"global_name":"G","username":"u"}}})
            ),
            Some("Nick".into())
        );
        assert_eq!(
            roster_display_name(
                &json!({"member":{"nick":null,"user":{"global_name":null,"username":"u"}}})
            ),
            Some("u".into())
        );
        assert_eq!(roster_display_name(&json!({"user_id":"1"})), None);
    }

    #[test]
    fn invalidated_member_rows_are_dropped() {
        let s = AccountState::default();
        s.apply_ready(
            json!({"user":{"id":"me"},"guilds":[{"id":"g","channels":[{"id":"c","type":0}]}]}),
        )
        .unwrap();
        s.select_member_list("g", "c");
        s.apply_dispatch(
            "GUILD_MEMBER_LIST_UPDATE",
            json!({"guild_id":"g","id":"list","ops":[
                {"op":"SYNC","range":[0,1],"items":[
                    {"member":{"user":{"id":"u"}}},{"member":{"user":{"id":"v"}}}]},
                {"op":"INVALIDATE","range":[1,199]}]}),
        )
        .unwrap();
        let list = s.snapshot().selected_member_list.unwrap();
        assert_eq!(list.items.len(), 1);
        assert!(list.items.contains_key(&0));
    }
    #[test]
    fn a_thread_member_list_update_records_the_whole_roster() {
        let s = AccountState::default();
        s.apply_ready(json!({
            "user": {"id": "me"},
            "guilds": [{"id": "g", "channels": [
                {"id": "parent", "type": 0},
                {"id": "t1", "type": 11, "parent_id": "parent"}
            ]}]
        }))
        .unwrap();
        s.apply_dispatch(
            "THREAD_MEMBER_LIST_UPDATE",
            json!({
                "id": "t1",
                "guild_id": "g",
                "member_count": 3,
                "members": [
                    {"id": "t1", "user_id": "me", "join_timestamp": "2026-01-01T00:00:00Z", "flags": 1},
                    {"id": "t1", "user_id": "other"},
                    {"id": "t1", "user_id": "me", "flags": 2},
                    {"id": "t1"}
                ]
            }),
        )
        .unwrap();
        let roster = s.thread_roster("t1").unwrap();
        assert_eq!(roster.member_count, Some(3));
        // The repeated user keeps its first position and its first flags; the entry with no
        // user id is dropped.
        assert_eq!(
            roster
                .members
                .iter()
                .map(|m| (m.user_id.as_deref(), m.flags))
                .collect::<Vec<_>>(),
            [(Some("me"), Some(1)), (Some("other"), None),]
        );
        assert_eq!(
            roster.members[0].join_timestamp.as_deref(),
            Some("2026-01-01T00:00:00Z")
        );
    }

    #[test]
    fn a_thread_member_list_update_never_invents_a_thread() {
        let s = AccountState::default();
        s.apply_ready(json!({
            "user": {"id": "me"},
            "guilds": [{"id": "g", "channels": [{"id": "parent", "type": 0}]}]
        }))
        .unwrap();
        s.apply_dispatch(
            "THREAD_MEMBER_LIST_UPDATE",
            json!({"id": "t1", "guild_id": "g", "members": [{"user_id": "me"}]}),
        )
        .unwrap();
        assert!(s.thread_roster("t1").is_none());
        // A roster for a guild this account does not have is dropped too.
        s.apply_dispatch(
            "THREAD_MEMBER_LIST_UPDATE",
            json!({"id": "parent", "guild_id": "elsewhere", "members": [{"user_id": "me"}]}),
        )
        .unwrap();
        assert!(s.thread_roster("parent").is_none());
    }

    #[test]
    fn a_thread_member_list_update_is_bounded() {
        let s = AccountState::default();
        s.apply_ready(json!({
            "user": {"id": "me"},
            "guilds": [{"id": "g", "channels": [
                {"id": "parent", "type": 0},
                {"id": "t1", "type": 11, "parent_id": "parent"}
            ]}]
        }))
        .unwrap();
        let members: Vec<_> = (1..=MAX_THREAD_ROSTER + 5)
            .map(|id| json!({"user_id": id.to_string()}))
            .collect();
        s.apply_dispatch(
            "THREAD_MEMBER_LIST_UPDATE",
            json!({"id": "t1", "guild_id": "g", "members": members}),
        )
        .unwrap();
        assert_eq!(
            s.thread_roster("t1").unwrap().members.len(),
            MAX_THREAD_ROSTER
        );
    }

    #[test]
    fn a_stream_create_and_delete_track_one_screen_share() {
        let s = AccountState::default();
        s.apply_ready(
            json!({"user":{"id":"me"},"guilds":[{"id":"g","channels":[{"id":"c","type":2}]}]}),
        )
        .unwrap();
        s.apply_dispatch(
            "STREAM_CREATE",
            json!({"stream_key":"guild:g:c:7","guild_id":"g","channel_id":"c","user_id":"7"}),
        )
        .unwrap();
        let streams = s.channel_streams("c");
        assert_eq!(streams.len(), 1);
        assert_eq!(streams[0].stream_key, "guild:g:c:7");
        assert_eq!(streams[0].user_id.as_deref(), Some("7"));
        assert!(s.channel_streams("other").is_empty());
        s.apply_dispatch("STREAM_DELETE", json!({"stream_key":"guild:g:c:7"}))
            .unwrap();
        assert!(s.channel_streams("c").is_empty());
    }

    #[test]
    fn stream_keys_supply_identity_for_each_channel_and_owner() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"1"}})).unwrap();
        let guild_key = "guild:10:20:30";
        let call_key = "call:21:30";
        s.apply_dispatch(
            "STREAM_CREATE",
            json!({"stream_key":guild_key,"rtc_server_id":"40"}),
        )
        .unwrap();
        s.apply_dispatch(
            "STREAM_CREATE",
            json!({"stream_key":call_key,"guild_id":null,"channel_id":null,"user_id":null}),
        )
        .unwrap();
        let guild_streams = s.channel_streams("20");
        assert_eq!(guild_streams.len(), 1);
        assert_eq!(guild_streams[0].stream_key, guild_key);
        assert_eq!(guild_streams[0].guild_id.as_deref(), Some("10"));
        assert_eq!(guild_streams[0].user_id.as_deref(), Some("30"));
        let call_streams = s.channel_streams("21");
        assert_eq!(call_streams.len(), 1);
        assert_eq!(call_streams[0].stream_key, call_key);
        assert_eq!(call_streams[0].guild_id, None);
        assert_eq!(call_streams[0].user_id.as_deref(), Some("30"));
        s.apply_dispatch("STREAM_DELETE", json!({"stream_key":call_key}))
            .unwrap();
        assert!(s.channel_streams("21").is_empty());
        assert_eq!(s.channel_streams("20"), guild_streams);
    }

    #[test]
    fn stream_viewer_ids_update_the_count_and_preserve_omitted_flags() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"1"}})).unwrap();
        let key = "call:21:30";
        s.apply_dispatch(
            "STREAM_CREATE",
            json!({"stream_key":key,"viewer_ids":["31","32"],"paused":true}),
        )
        .unwrap();
        assert_eq!(s.stream(key).unwrap().viewer_count, Some(2));
        s.apply_dispatch("STREAM_UPDATE", json!({"stream_key":key,"viewer_ids":[]}))
            .unwrap();
        let stream = s.stream(key).unwrap();
        assert_eq!(stream.viewer_count, Some(0));
        assert_eq!(stream.paused, Some(true));
        s.apply_dispatch("STREAM_UPDATE", json!({"stream_key":key,"paused":false}))
            .unwrap();
        let stream = s.stream(key).unwrap();
        assert_eq!(stream.viewer_count, Some(0));
        assert_eq!(stream.paused, Some(false));
    }

    #[test]
    fn a_stream_update_records_the_viewer_count_and_the_pause() {
        let s = AccountState::default();
        s.apply_ready(
            json!({"user":{"id":"me"},"guilds":[{"id":"g","channels":[{"id":"c","type":2}]}]}),
        )
        .unwrap();
        s.apply_dispatch(
            "STREAM_CREATE",
            json!({"stream_key":"guild:g:c:7","guild_id":"g","channel_id":"c","user_id":"7"}),
        )
        .unwrap();
        // A create carries no count, so the absence is not read as zero viewers.
        assert_eq!(s.channel_streams("c")[0].viewer_count, None);
        assert_eq!(s.channel_streams("c")[0].paused, None);
        s.apply_dispatch(
            "STREAM_UPDATE",
            json!({"stream_key":"guild:g:c:7","viewer_count":4,"paused":true}),
        )
        .unwrap();
        let stream = &s.channel_streams("c")[0];
        assert_eq!(stream.viewer_count, Some(4));
        assert_eq!(stream.paused, Some(true));
        // An update that names only one field leaves the other alone.
        s.apply_dispatch(
            "STREAM_UPDATE",
            json!({"stream_key":"guild:g:c:7","viewer_count":5}),
        )
        .unwrap();
        let stream = &s.channel_streams("c")[0];
        assert_eq!(stream.viewer_count, Some(5));
        assert_eq!(stream.paused, Some(true));
        // The identity came from the create, so the guild is still known.
        assert_eq!(stream.guild_id.as_deref(), Some("g"));
    }

    #[test]
    fn a_stream_update_for_an_unknown_key_invents_nothing() {
        let s = AccountState::default();
        s.apply_ready(
            json!({"user":{"id":"me"},"guilds":[{"id":"g","channels":[{"id":"c","type":2}]}]}),
        )
        .unwrap();
        s.apply_dispatch(
            "STREAM_UPDATE",
            json!({"stream_key":"guild:g:c:7","viewer_count":4}),
        )
        .unwrap();
        assert!(s.channel_streams("c").is_empty());
        assert!(s.stream("guild:g:c:7").is_none());
    }

    #[test]
    fn a_stream_delete_for_an_unknown_key_changes_nothing() {
        let s = AccountState::default();
        s.apply_ready(
            json!({"user":{"id":"me"},"guilds":[{"id":"g","channels":[{"id":"c","type":2}]}]}),
        )
        .unwrap();
        s.apply_dispatch(
            "STREAM_CREATE",
            json!({"stream_key":"call:1:2","channel_id":"c","user_id":"7"}),
        )
        .unwrap();
        s.apply_dispatch("STREAM_DELETE", json!({"stream_key":"call:9:9"}))
            .unwrap();
        assert_eq!(s.channel_streams("c").len(), 1);
        // A private call names no guild, and the entry is still usable.
        assert!(s.channel_streams("c")[0].guild_id.is_none());
    }

    #[test]
    fn a_stream_without_a_key_or_with_an_oversized_one_is_ignored() {
        let s = AccountState::default();
        s.apply_ready(
            json!({"user":{"id":"me"},"guilds":[{"id":"g","channels":[{"id":"c","type":2}]}]}),
        )
        .unwrap();
        s.apply_dispatch("STREAM_CREATE", json!({"channel_id":"c","user_id":"7"}))
            .unwrap();
        s.apply_dispatch(
            "STREAM_CREATE",
            json!({"stream_key":"x".repeat(129),"channel_id":"c","user_id":"7"}),
        )
        .unwrap();
        assert!(s.channel_streams("c").is_empty());
        s.apply_dispatch(
            "STREAM_CREATE",
            json!({"stream_key":"x".repeat(128),"channel_id":"c","user_id":"7"}),
        )
        .unwrap();
        assert_eq!(s.channel_streams("c").len(), 1);
    }

    #[test]
    fn a_call_create_records_the_ringing_list_and_the_roster() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"me"},"private_channels":[
            {"id":"dm","type":1,"recipients":[{"id":"7"}]}
        ]}))
        .unwrap();
        s.apply_dispatch(
            "CALL_CREATE",
            json!({
                "channel_id": "dm",
                "ringing": ["7", "8"],
                "voice_states": [
                    {"user_id":"7","channel_id":"dm","session_id":"s7","self_video":true}
                ]
            }),
        )
        .unwrap();
        let call = s.call("dm").unwrap();
        assert_eq!(call.ringing, ["7", "8"]);
        assert!(!call.unavailable);
        // A private call has no guild, so the roster arrives only through this event.
        let states = s.voice_states("dm");
        assert_eq!(states.len(), 1);
        assert_eq!(states[0].user_id, "7");
        assert!(states[0].guild_id.is_none());
        assert!(states[0].self_video);
    }

    #[test]
    fn a_call_update_replaces_the_ringing_list_without_dropping_the_call() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"me"},"private_channels":[{"id":"dm","type":1}]}))
            .unwrap();
        s.apply_dispatch("CALL_CREATE", json!({"channel_id":"dm","ringing":["7"]}))
            .unwrap();
        s.apply_dispatch(
            "CALL_UPDATE",
            json!({"channel_id":"dm","ringing":[],"unavailable":true}),
        )
        .unwrap();
        let call = s.call("dm").unwrap();
        assert!(call.ringing.is_empty());
        assert!(call.unavailable);
        assert_eq!(s.calls().len(), 1);
    }

    #[test]
    fn a_call_delete_ends_the_call_and_clears_its_roster() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"me"},"private_channels":[{"id":"dm","type":1}]}))
            .unwrap();
        s.apply_dispatch(
            "CALL_CREATE",
            json!({"channel_id":"dm","ringing":["7"],
                   "voice_states":[{"user_id":"7","channel_id":"dm"}]}),
        )
        .unwrap();
        assert_eq!(s.voice_states("dm").len(), 1);
        s.apply_dispatch("CALL_DELETE", json!({"channel_id":"dm"}))
            .unwrap();
        assert!(s.call("dm").is_none());
        assert!(s.calls().is_empty());
        assert!(s.voice_states("dm").is_empty());
    }

    #[test]
    fn a_call_without_a_channel_is_ignored() {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"me"},"private_channels":[{"id":"dm","type":1}]}))
            .unwrap();
        s.apply_dispatch("CALL_CREATE", json!({"ringing":["7"]}))
            .unwrap();
        s.apply_dispatch("CALL_DELETE", json!({})).unwrap();
        assert!(s.calls().is_empty());
    }

    #[test]
    fn guild_lifecycle_and_ready_replacement_follow_current_guilds() {
        let s = AccountState::default();
        s.apply_ready(json!({"guilds":[{"id":"old","channels":[{"id":"old-c","type":0}]}]}))
            .unwrap();
        s.apply_dispatch(
            "GUILD_CREATE",
            json!({"id":"new","properties":{"name":"New"},
            "channels":[{"id":"new-c","type":0,"name":"kept"}]}),
        )
        .unwrap();
        s.apply_dispatch(
            "GUILD_CREATE",
            json!({"id":"new","channels":[{"id":"new-c","position":2}]}),
        )
        .unwrap();
        assert_eq!(
            s.guild_channels("new").unwrap()[0].name.as_deref(),
            Some("kept")
        );
        s.apply_dispatch("GUILD_DELETE", json!({"id":"new","unavailable":true}))
            .unwrap();
        assert_eq!(s.guild_channels("new").unwrap().len(), 1);
        s.apply_dispatch("GUILD_DELETE", json!({"id":"new"}))
            .unwrap();
        assert!(s.guild_channels("new").is_none());
        assert!(!s.snapshot().guild_channels.contains_key("new"));
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"new-c","guild_id":"new","name":"late"}),
        )
        .unwrap();
        assert!(s.guild_channels("new").is_none());
        s.apply_dispatch(
            "READY",
            json!({"guilds":[{"id":"replacement"}],
            "private_channels":[{"id":"new-dm","type":1}]}),
        )
        .unwrap();
        assert!(s.guild_channels("old").is_none());
        assert!(s.snapshot().guild_channels.is_empty());
        assert_eq!(s.guild_channels("replacement"), Some(vec![]));
        assert_eq!(s.snapshot().private_channels[0].id, "new-dm");
    }
}

#[cfg(test)]
mod read_state_projection_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn ready_replaces_and_ack_merges_sparse_fields_without_ordering() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"read_state":{"entries":[
                {"id":"a","last_message_id":"200","mention_count":3,"flags":129},
                {"id":"other","read_state_type":1,"last_acked_id":"4"},
                {"id":"b"}
            ]}}))
            .unwrap();
        assert_eq!(state.channel_read_state("other"), None);
        assert_eq!(
            state.channel_read_state("b"),
            Some(ChannelReadState::default())
        );
        state
            .apply_dispatch("MESSAGE_ACK", json!({"channel_id":"a","message_id":"100"}))
            .unwrap();
        let a = state.channel_read_state("a").unwrap();
        assert_eq!(a.last_message_id.as_deref(), Some("100"));
        assert_eq!(a.mention_count, Some(3));
        assert_eq!(a.flags, Some(129));
        state
            .apply_dispatch(
                "MESSAGE_ACK",
                json!({"channel_id":"a","mention_count":0,"flags":null}),
            )
            .unwrap();
        let a = state.channel_read_state("a").unwrap();
        assert_eq!(a.mention_count, Some(0));
        assert_eq!(a.flags, None);
        state
            .apply_dispatch(
                "MESSAGE_ACK",
                json!({"channel_id":"a","ack_type":9,"message_id":"9"}),
            )
            .unwrap();
        assert_eq!(
            state
                .channel_read_state("a")
                .unwrap()
                .last_message_id
                .as_deref(),
            Some("100")
        );
        state.apply_ready(json!({})).unwrap();
        assert_eq!(state.channel_read_state("a"), None);
    }

    #[test]
    fn reading_clears_pings_and_manual_unread_keeps_its_count() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"read_state":{"entries":[
                {"id":"a","last_message_id":"100","mention_count":3}
            ]}}))
            .unwrap();
        let read = |id: &str| {
            let s = state.channel_read_state(id).unwrap();
            (s.last_message_id.unwrap(), s.mention_count)
        };
        let ack = |v| state.apply_dispatch("MESSAGE_ACK", v).unwrap();
        ack(json!({"channel_id":"a","message_id":"200","mention_count":null}));
        assert_eq!(read("a"), ("200".into(), Some(0)));
        ack(json!({"channel_id":"a","message_id":"150","manual":true,"mention_count":2}));
        assert_eq!(read("a"), ("150".into(), Some(2)));
        // Pings left on a channel whose marker is already at its newest message.
        state.acknowledge(1, 5);
        ack(json!({"channel_id":"a","message_id":"150"}));
        assert_eq!(read("a"), ("150".into(), Some(0)));
        // A late acknowledgement never undoes a newer one.
        state.acknowledge(1, 4);
        assert_eq!(read("1"), ("5".into(), Some(0)));
    }

    #[test]
    fn a_new_ping_raises_the_count_until_it_is_read() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"read_state":{"entries":[
                {"id":"10","last_message_id":"100","mention_count":2}
            ]}}))
            .unwrap();
        let count = |id: &str| state.channel_read_state(id).and_then(|s| s.mention_count);
        assert!(state.record_ping(10, 101));
        assert_eq!(count("10"), Some(3));
        // Already read: at the marker, or before it.
        assert!(!state.record_ping(10, 100));
        assert_eq!(count("10"), Some(3));
        // The same message is counted once.
        assert!(!state.record_ping(10, 101));
        state.acknowledge(10, 101);
        assert_eq!(count("10"), Some(0));
    }

    #[test]
    fn reading_an_older_message_keeps_the_later_pings() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"read_state":{"entries":[
                {"id":"10","last_message_id":"100","mention_count":4}
            ]}}))
            .unwrap();
        let count = || state.channel_read_state("10").unwrap().mention_count;
        for message in [101, 102, 103] {
            assert!(state.record_ping(10, message));
        }
        assert_eq!(count(), Some(7));
        state.acknowledge(10, 101);
        assert_eq!(count(), Some(2));
        let ack = json!({"channel_id":"10","message_id":"103","mention_count":null});
        state.apply_dispatch("MESSAGE_ACK", ack).unwrap();
        assert_eq!(count(), Some(0));
    }

    /// A first message from someone new: Discord has sent no read state for the conversation.
    #[test]
    fn a_ping_where_nothing_was_read_before_can_be_read() {
        let state = AccountState::default();
        state.apply_ready(json!({"user":{"id":"1"}})).unwrap();
        assert!(state.record_ping(11, 50));
        assert!(state.record_ping(11, 51));
        let read = || {
            let s = state.channel_read_state("11").unwrap();
            (s.last_message_id.unwrap(), s.mention_count)
        };
        assert_eq!(read(), ("49".into(), Some(2)));
        state.acknowledge(11, 51);
        assert_eq!(read(), ("51".into(), Some(0)));
    }

    #[test]
    fn guild_counts_leave_out_threads_and_hidden_channels() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"9"},"guilds":[
                {"id":"1","owner_id":"5","roles":[{"id":"1","permissions":"1024"}],
                 "members":[{"user":{"id":"9"},"roles":[]}],
                 "channels":[
                    {"id":"20","type":0,"permission_overwrites":[]},
                    {"id":"21","type":0,"permission_overwrites":[{"id":"1","type":0,"allow":"0","deny":"1024"}]},
                    {"id":"22","type":0,"permission_overwrites":[]}],
                 "threads":[{"id":"30","type":11,"parent_id":"20"}]},
                {"id":"2","channels":[{"id":"40","type":0}]}],
                "read_state":{"entries":[
                    {"id":"20","mention_count":2},{"id":"21","mention_count":5},
                    {"id":"22","mention_count":1},{"id":"30","mention_count":7},
                    {"id":"40","mention_count":0}]}}))
            .unwrap();
        assert_eq!(state.guild_mention_counts(), vec![("1".to_owned(), 3)]);
    }

    #[test]
    fn own_messages_mark_the_channel_read() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"read_state":{"entries":[
                {"id":"a","last_message_id":"100","mention_count":3}
            ]}}))
            .unwrap();
        let post = |v| state.apply_dispatch("MESSAGE_CREATE", v).unwrap();
        let marker = || state.channel_read_state("a").unwrap();
        post(json!({"channel_id":"a","id":"101","author":{"id":"2"}}));
        post(json!({"channel_id":"a","id":"102","type":46,"author":{"id":"1"}}));
        assert_eq!(marker().last_message_id.as_deref(), Some("100"));
        assert_eq!(marker().mention_count, Some(3));
        post(json!({"channel_id":"a","id":"103","type":0,"author":{"id":"1"}}));
        assert_eq!(marker().last_message_id.as_deref(), Some("103"));
        assert_eq!(marker().mention_count, Some(0));
    }

    #[test]
    fn guild_latest_id_advances_without_regressing_on_older_arrivals() {
        let state = AccountState::default();
        state
            .apply_ready(
                json!({"guilds":[{"id":"1","channels":[{"id":"2","last_message_id":"100"}]}]}),
            )
            .unwrap();
        for id in ["200", "150"] {
            state
                .apply_dispatch(
                    "MESSAGE_CREATE",
                    json!({"guild_id":"1","channel_id":"2","id":id}),
                )
                .unwrap();
        }
        assert_eq!(
            state.guild_channels("1").unwrap()[0]
                .last_message_id
                .as_deref(),
            Some("200")
        );
    }

    #[test]
    fn capacity_preserves_existing_updates_and_deletion_frees_a_slot() {
        let state = AccountState::default();
        {
            let mut snapshot = state.inner.write_recover();
            for id in 0..MAX_CHANNEL_READ_STATES {
                update_read_state(&mut snapshot.read_states, id.to_string(), &json!({}), false);
            }
        }
        state
            .apply_dispatch(
                "MESSAGE_ACK",
                json!({"channel_id":"overflow","message_id":"9"}),
            )
            .unwrap();
        assert_eq!(state.channel_read_state("overflow"), None);
        state
            .apply_dispatch(
                "MESSAGE_ACK",
                json!({"channel_id":"0","message_id":"10","mention_count":4}),
            )
            .unwrap();
        assert_eq!(
            state.channel_read_state("0").unwrap().mention_count,
            Some(4)
        );
        state
            .apply_dispatch("CHANNEL_DELETE", json!({"id":"1"}))
            .unwrap();
        state
            .apply_dispatch(
                "MESSAGE_ACK",
                json!({"channel_id":"overflow","message_id":"9"}),
            )
            .unwrap();
        assert_eq!(
            state
                .channel_read_state("overflow")
                .unwrap()
                .last_message_id
                .as_deref(),
            Some("9")
        );
        assert_eq!(
            state.inner.read_recover().read_states.len(),
            MAX_CHANNEL_READ_STATES
        );
    }

    #[test]
    fn deletes_known_guild_channels_and_direct_channel_states() {
        let state = AccountState::default();
        state.apply_ready(json!({"guilds":[{"id":"g","channels":[{"id":"c"}]}],"read_state":{"entries":[{"id":"c"},{"id":"d"},{"id":"unknown"}]}})).unwrap();
        state
            .apply_dispatch("GUILD_DELETE", json!({"id":"g","unavailable":true}))
            .unwrap();
        assert!(state.channel_read_state("c").is_some());
        state
            .apply_dispatch("GUILD_DELETE", json!({"id":"g"}))
            .unwrap();
        assert_eq!(state.channel_read_state("c"), None);
        state
            .apply_dispatch("CHANNEL_DELETE", json!({"id":"d"}))
            .unwrap();
        assert_eq!(state.channel_read_state("d"), None);
        assert!(state.channel_read_state("unknown").is_some());
    }

    #[test]
    fn recipient_add_and_remove_update_the_private_channel() {
        let state = AccountState::default();
        state
            .apply_ready(json!({
                "private_channels":[{"id":"9","type":3,"recipient_ids":["2"]}]
            }))
            .unwrap();
        state
            .apply_dispatch(
                "CHANNEL_RECIPIENT_ADD",
                json!({"channel_id":"9","user":{"id":"3","username":"three"}}),
            )
            .unwrap();
        let snapshot = state.private_channel_snapshot();
        assert_eq!(snapshot.private_channels[0].recipient_ids, vec!["2", "3"]);
        assert_eq!(
            snapshot.users.get("3").unwrap().username.as_deref(),
            Some("three")
        );
        state
            .apply_dispatch(
                "CHANNEL_RECIPIENT_REMOVE",
                json!({"channel_id":"9","user":{"id":"2"}}),
            )
            .unwrap();
        let snapshot = state.private_channel_snapshot();
        assert_eq!(snapshot.private_channels[0].recipient_ids, vec!["3"]);
        // Unknown channels and malformed payloads are ignored.
        state
            .apply_dispatch(
                "CHANNEL_RECIPIENT_ADD",
                json!({"channel_id":"missing","user":{"id":"4"}}),
            )
            .unwrap();
        state
            .apply_dispatch("CHANNEL_RECIPIENT_ADD", json!({"user":{"id":"4"}}))
            .unwrap();
        assert_eq!(state.private_channel_snapshot().private_channels.len(), 1);
    }

    #[test]
    fn member_chunks_merge_and_track_completion_with_nonce_fencing() {
        let state = AccountState::default();
        state.apply_ready(json!({"guilds":[{"id":"g"}]})).unwrap();
        state.mark_member_sync_requested("g", "n1".into());
        state
            .apply_dispatch(
                "GUILD_MEMBERS_CHUNK",
                json!({
                    "guild_id":"g","nonce":"n1","chunk_index":0,"chunk_count":2,
                    "members":[{"user":{"id":"1","username":"one"},"roles":["r"]}],
                    "presences":[{"user_id":"1","status":"online"}]
                }),
            )
            .unwrap();
        let sync = state.member_sync("g").unwrap();
        assert!(!sync.complete);
        assert_eq!(sync.received_count(), 1);
        // A chunk from an older request is ignored.
        state
            .apply_dispatch(
                "GUILD_MEMBERS_CHUNK",
                json!({
                    "guild_id":"g","nonce":"old","chunk_index":1,"chunk_count":2,
                    "members":[{"user":{"id":"9","username":"nine"}}]
                }),
            )
            .unwrap();
        assert!(!state.member_sync("g").unwrap().complete);
        assert!(!state.snapshot().members["g"].contains_key("9"));
        state
            .apply_dispatch(
                "GUILD_MEMBERS_CHUNK",
                json!({
                    "guild_id":"g","nonce":"n1","chunk_index":1,"chunk_count":2,
                    "members":[{"user":{"id":"2","username":"two"}}]
                }),
            )
            .unwrap();
        let sync = state.member_sync("g").unwrap();
        assert!(sync.complete);
        assert_eq!(sync.received_count(), 2);
        let snapshot = state.snapshot();
        assert_eq!(snapshot.members["g"].len(), 2);
        assert_eq!(snapshot.users["1"].status.as_deref(), Some("online"));
    }
}

#[cfg(test)]
mod role_flag_tests {
    use super::*;
    use serde_json::json;

    /// The role sheet decides whether a role is read-only from these flags, so the READY
    /// projection has to carry them rather than dropping them.
    #[test]
    fn ready_roles_keep_hoist_mentionable_and_managed() {
        let state = AccountState::default();
        state
            .apply_ready(json!({
                "guilds": [{
                    "id": "1",
                    "roles": [
                        {"id": "2", "name": "Bot", "color": 255, "position": 3,
                         "hoist": true, "mentionable": false, "managed": true},
                        {"id": "3", "name": "Plain", "position": 1}
                    ]
                }]
            }))
            .unwrap();
        let guild = state.snapshot().guilds.get("1").cloned().unwrap();
        let roles = guild.roles.unwrap();
        let bot = roles.iter().find(|r| r.id == "2").unwrap();
        assert_eq!(bot.hoist, Some(true));
        assert_eq!(bot.mentionable, Some(false));
        assert_eq!(bot.managed, Some(true));
        // An omitted flag stays unknown rather than defaulting to false.
        let plain = roles.iter().find(|r| r.id == "3").unwrap();
        assert_eq!(plain.hoist, None);
        assert_eq!(plain.mentionable, None);
        assert_eq!(plain.managed, None);
    }
}

#[cfg(test)]
mod voice_state_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn members_left_out_of_an_answer_about_presences_are_offline() {
        let state = AccountState::default();
        state.apply_ready(json!({"guilds":[{"id":"g"}]})).unwrap();
        let chunk = |index: u64, members: &[&str], presences: Option<Value>| {
            let members: Vec<_> = members.iter().map(|id| json!({"user":{"id":id}})).collect();
            let mut chunk = json!({"guild_id":"g","nonce":"n","chunk_index":index,"chunk_count":3,"members":members});
            if let Some(presences) = presences {
                chunk["presences"] = presences;
            }
            state.apply_dispatch("GUILD_MEMBERS_CHUNK", chunk).unwrap();
        };
        let status = |id: &str| state.snapshot().users[id].status.clone();
        state.mark_member_sync_requested("g", "n".into());
        // An answer that says nothing about presences leaves them unknown.
        chunk(0, &["5"], None);
        assert_eq!(status("5"), None);
        chunk(
            1,
            &["1", "2"],
            Some(json!([{"user":{"id":"1"},"status":"online"}])),
        );
        assert_eq!(status("1").as_deref(), Some("online"));
        assert_eq!(status("2").as_deref(), Some("offline"));
        // An answer without anyone in it does not replace what is known.
        state
            .apply_dispatch(
                "PRESENCE_UPDATE",
                json!({"guild_id":"g","user":{"id":"3"},"status":"idle"}),
            )
            .unwrap();
        chunk(2, &["3", "4"], Some(json!([])));
        assert_eq!(status("3").as_deref(), Some("idle"));
        assert_eq!(status("4").as_deref(), Some("offline"));
        assert_eq!(status("5"), None);
        // One that names others does: they went offline since.
        chunk(
            2,
            &["1", "3"],
            Some(json!([{"user":{"id":"1"},"status":"dnd"}])),
        );
        assert_eq!(status("1").as_deref(), Some("dnd"));
        assert_eq!(status("3").as_deref(), Some("offline"));
    }

    #[test]
    fn a_member_list_shorter_than_the_range_is_kept() {
        let state = AccountState::default();
        state.apply_ready(json!({"guilds":[{"id":"g"}]})).unwrap();
        state.select_member_list("g", "c");
        let sync = |ids: &[&str]| {
            let mut items = vec![json!({"group":{"id":"online","count":ids.len()}})];
            items.extend(ids.iter().map(|id| {
                json!({"member":{"user":{"id":id},"presence":{"user":{"id":id},"status":"idle"}}})
            }));
            state
                .apply_dispatch(
                    "GUILD_MEMBER_LIST_UPDATE",
                    json!({"guild_id":"g","id":"l","ops":[{"op":"SYNC","range":[0,99],"items":items}]}),
                )
                .unwrap();
            state.snapshot().selected_member_list.unwrap().items.len()
        };
        assert_eq!(sync(&["1", "2"]), 3);
        assert_eq!(state.snapshot().users["2"].status.as_deref(), Some("idle"));
        // Rows the new answer no longer has are gone, those of a later range too.
        state
            .apply_dispatch(
                "GUILD_MEMBER_LIST_UPDATE",
                json!({"guild_id":"g","id":"l","ops":[{"op":"SYNC","range":[100,100],
                    "items":[{"member":{"user":{"id":"9"}}}]}]}),
            )
            .unwrap();
        assert_eq!(sync(&["1"]), 2);
    }

    #[test]
    fn ready_seeds_voice_states_per_guild_and_supplemental() {
        let state = AccountState::default();
        state
            .apply_ready(json!({
                "guilds": [{
                    "id": "1",
                    "voice_states": [
                        {"user_id": "2", "channel_id": "10", "session_id": "s2",
                         "mute": false, "deaf": false, "self_mute": true,
                         "self_deaf": false, "suppress": false},
                        {"user_id": "3", "channel_id": "11"}
                    ]
                }]
            }))
            .unwrap();
        let snapshot = state.snapshot();
        let two = &snapshot.voice_states["2"];
        assert_eq!(two.channel_id.as_deref(), Some("10"));
        assert_eq!(two.guild_id.as_deref(), Some("1"));
        assert_eq!(two.session_id.as_deref(), Some("s2"));
        assert_eq!(two.mute, Some(false));
        assert_eq!(two.deaf, Some(false));
        assert_eq!(two.self_mute, Some(true));
        assert_eq!(two.self_deaf, Some(false));
        assert_eq!(two.suppress, Some(false));
        assert_eq!(snapshot.voice_states["3"].channel_id.as_deref(), Some("11"));
        // An omitted flag stays unknown rather than defaulting to false.
        assert_eq!(snapshot.voice_states["3"].mute, None);
        state
            .apply_dispatch(
                "READY_SUPPLEMENTAL",
                json!({"guilds": [{"id": "1",
                    "voice_states": [{"user_id": "4", "channel_id": "10"}]}]}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(snapshot.voice_states["4"].guild_id.as_deref(), Some("1"));
        assert_eq!(snapshot.voice_states.len(), 3);
    }

    #[test]
    fn updates_replace_flags_and_leaving_removes_the_entry() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10", "mute": false, "deaf": false}
            ]}]}))
            .unwrap();
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10",
                       "mute": true, "deaf": true, "self_mute": true}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(snapshot.voice_states["2"].mute, Some(true));
        assert_eq!(snapshot.voice_states["2"].deaf, Some(true));
        assert_eq!(snapshot.voice_states["2"].self_mute, Some(true));
        // A null channel means the user left voice, so nothing is retained.
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": null}),
            )
            .unwrap();
        assert!(state.snapshot().voice_states.is_empty());
    }

    #[test]
    fn malformed_payloads_leave_the_previous_entry_intact() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10", "mute": true}
            ]}]}))
            .unwrap();
        for payload in [
            json!({"guild_id": "1", "channel_id": "10"}),
            json!({"guild_id": "1", "user_id": "2", "channel_id": {"id": "10"}}),
            json!({"guild_id": "1", "user_id": "2", "channel_id": ["10"]}),
            json!("not an object"),
        ] {
            state.apply_dispatch("VOICE_STATE_UPDATE", payload).unwrap();
        }
        let snapshot = state.snapshot();
        assert_eq!(snapshot.voice_states.len(), 1);
        assert_eq!(snapshot.voice_states["2"].channel_id.as_deref(), Some("10"));
        assert_eq!(snapshot.voice_states["2"].mute, Some(true));
    }

    #[test]
    fn speaking_bits_set_the_microphone_and_soundboard_flags() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10"}
            ]}]}))
            .unwrap();
        // Seeding from READY leaves the user silent.
        let seeded = &state.snapshot().voice_states["2"];
        assert!(!seeded.speaking);
        assert!(!seeded.speaking_soundboard);
        for (bits, microphone, soundboard) in [(1, true, false), (2, false, true), (3, true, true)]
        {
            state
                .apply_dispatch(
                    "SPEAKING",
                    json!({"speaking": bits, "delay": 0, "ssrc": 1234, "user_id": "2"}),
                )
                .unwrap();
            let snapshot = state.snapshot();
            let entry = &snapshot.voice_states["2"];
            assert_eq!(entry.speaking, microphone, "speaking {bits}");
            assert_eq!(entry.speaking_soundboard, soundboard, "speaking {bits}");
        }
        // Zero, and a payload without the field, both mean the user stopped.
        for payload in [
            json!({"speaking": 0, "user_id": "2"}),
            json!({"user_id": "2"}),
        ] {
            state.apply_dispatch("SPEAKING", payload).unwrap();
            let snapshot = state.snapshot();
            assert!(!snapshot.voice_states["2"].speaking);
            assert!(!snapshot.voice_states["2"].speaking_soundboard);
        }
    }

    #[test]
    fn speaking_for_a_user_without_voice_state_creates_nothing() {
        let state = AccountState::default();
        state
            .apply_dispatch("SPEAKING", json!({"speaking": 3, "user_id": "9"}))
            .unwrap();
        assert!(state.snapshot().voice_states.is_empty());
    }

    #[test]
    fn speaking_without_a_user_id_changes_nothing() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10"}
            ]}]}))
            .unwrap();
        state
            .apply_dispatch("SPEAKING", json!({"speaking": 1, "user_id": "2"}))
            .unwrap();
        for payload in [
            json!({"speaking": 0}),
            json!({"speaking": 0, "user_id": null}),
            json!({"speaking": 0, "user_id": {"id": "2"}}),
        ] {
            state.apply_dispatch("SPEAKING", payload).unwrap();
        }
        let snapshot = state.snapshot();
        assert_eq!(snapshot.voice_states.len(), 1);
        assert!(snapshot.voice_states["2"].speaking);
    }

    #[test]
    fn moving_from_a_server_to_a_private_call_forgets_the_server() {
        let state = AccountState::default();
        let guild = || state.voice_states("20").first().map(|s| s.guild_id.clone());
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id":"1","channel_id":"10","user_id":"2"}),
            )
            .unwrap();
        let states = json!([{"user_id":"2","channel_id":"20","self_stream":true}]);
        state
            .apply_dispatch(
                "CALL_CREATE",
                json!({"channel_id":"20","voice_states":states}),
            )
            .unwrap();
        assert_eq!(guild(), Some(None));
        assert!(state.voice_states("10").is_empty());

        // An update that names neither changes nothing else.
        for id in [Some("3"), None] {
            let mut update = json!({"channel_id":"20","user_id":"2","self_mute":true});
            if let Some(id) = id {
                update["guild_id"] = json!(id);
            }
            state.apply_dispatch("VOICE_STATE_UPDATE", update).unwrap();
            assert_eq!(guild(), Some(Some("3".into())));
        }
    }

    #[test]
    fn moving_channels_clears_the_speaking_flags() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10"}
            ]}]}))
            .unwrap();
        state
            .apply_dispatch("SPEAKING", json!({"speaking": 3, "user_id": "2"}))
            .unwrap();
        // An update that keeps the channel leaves the indicator alone.
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10", "mute": true}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        assert!(snapshot.voice_states["2"].speaking);
        assert!(snapshot.voice_states["2"].speaking_soundboard);
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "11"}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(snapshot.voice_states["2"].channel_id.as_deref(), Some("11"));
        assert!(!snapshot.voice_states["2"].speaking);
        assert!(!snapshot.voice_states["2"].speaking_soundboard);
    }

    #[test]
    fn leaving_voice_drops_the_speaking_flags_with_the_entry() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10"}
            ]}]}))
            .unwrap();
        state
            .apply_dispatch("SPEAKING", json!({"speaking": 3, "user_id": "2"}))
            .unwrap();
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": null}),
            )
            .unwrap();
        assert!(state.snapshot().voice_states.is_empty());
    }

    #[test]
    fn self_video_lands_from_the_update_and_survives_an_omitted_key() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10"}
            ]}]}))
            .unwrap();
        // Seeding from READY leaves the camera off.
        assert!(!state.snapshot().voice_states["2"].self_video);
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10",
                       "self_video": true}),
            )
            .unwrap();
        assert!(state.snapshot().voice_states["2"].self_video);
        // A payload without the key leaves the camera on.
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10", "mute": true}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        assert!(snapshot.voice_states["2"].self_video);
        assert_eq!(snapshot.voice_states["2"].mute, Some(true));
        // An explicit false turns it off.
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10",
                       "self_video": false}),
            )
            .unwrap();
        assert!(!state.snapshot().voice_states["2"].self_video);
    }

    #[test]
    fn self_stream_lands_from_the_update_and_survives_an_omitted_key() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10"}
            ]}]}))
            .unwrap();
        // Seeding from READY leaves the screen share off.
        assert!(!state.snapshot().voice_states["2"].self_stream);
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10",
                       "self_stream": true}),
            )
            .unwrap();
        assert!(state.snapshot().voice_states["2"].self_stream);
        // A payload without the key leaves the screen share on.
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10", "deaf": true}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        assert!(snapshot.voice_states["2"].self_stream);
        assert_eq!(snapshot.voice_states["2"].deaf, Some(true));
        // An explicit false stops it.
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10",
                       "self_stream": false}),
            )
            .unwrap();
        assert!(!state.snapshot().voice_states["2"].self_stream);
    }

    #[test]
    fn a_ready_seed_carries_the_camera_and_screen_share_flags() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10", "self_video": true, "self_stream": true},
                {"user_id": "3", "channel_id": "10"}
            ]}]}))
            .unwrap();
        let snapshot = state.snapshot();
        assert!(snapshot.voice_states["2"].self_video);
        assert!(snapshot.voice_states["2"].self_stream);
        // A seed without the flags leaves both off.
        assert!(!snapshot.voice_states["3"].self_video);
        assert!(!snapshot.voice_states["3"].self_stream);
    }

    #[test]
    fn request_to_speak_lands_from_the_update_and_survives_an_omitted_key() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10"}
            ]}]}))
            .unwrap();
        // Seeding from READY leaves the request unset.
        assert_eq!(state.snapshot().voice_states["2"].request_to_speak, None);
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10",
                       "request_to_speak_timestamp": "2024-01-02T03:04:05.000Z"}),
            )
            .unwrap();
        assert_eq!(
            state.snapshot().voice_states["2"]
                .request_to_speak
                .as_deref(),
            Some("2024-01-02T03:04:05.000Z")
        );
        // A payload without the key leaves the stored request alone.
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10", "mute": true}),
            )
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(
            snapshot.voice_states["2"].request_to_speak.as_deref(),
            Some("2024-01-02T03:04:05.000Z")
        );
        assert_eq!(snapshot.voice_states["2"].mute, Some(true));
    }

    #[test]
    fn an_explicit_null_clears_the_request_to_speak() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10",
                 "request_to_speak_timestamp": "2024-01-02T03:04:05.000Z"}
            ]}]}))
            .unwrap();
        assert!(
            state.snapshot().voice_states["2"]
                .request_to_speak
                .is_some()
        );
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10",
                       "request_to_speak_timestamp": null}),
            )
            .unwrap();
        assert_eq!(state.snapshot().voice_states["2"].request_to_speak, None);
    }

    #[test]
    fn leaving_the_channel_clears_the_request_to_speak() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "2", "channel_id": "10",
                 "request_to_speak_timestamp": "2024-01-02T03:04:05.000Z"}
            ]}]}))
            .unwrap();
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": null}),
            )
            .unwrap();
        assert!(state.snapshot().voice_states.is_empty());
        // Rejoining starts a fresh entry, so the old request does not come back.
        state
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                json!({"guild_id": "1", "user_id": "2", "channel_id": "10"}),
            )
            .unwrap();
        assert_eq!(state.snapshot().voice_states["2"].request_to_speak, None);
    }

    #[test]
    fn channel_participants_are_filtered_and_ordered_by_user_id() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"guilds": [{"id": "1", "voice_states": [
                {"user_id": "30", "channel_id": "10"},
                {"user_id": "4", "channel_id": "10"},
                {"user_id": "5", "channel_id": "11"}
            ]}]}))
            .unwrap();
        let snapshot = state.snapshot();
        assert_eq!(
            snapshot
                .voice_states("10")
                .iter()
                .map(|s| s.user_id.as_str())
                .collect::<Vec<_>>(),
            ["30", "4"]
        );
        assert_eq!(snapshot.voice_states("11").len(), 1);
        assert!(snapshot.voice_states("12").is_empty());
    }

    #[test]
    fn ready_carries_the_bot_application_id() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user": {"id": "1"}, "application": {"id": "5"}}))
            .unwrap();
        assert_eq!(state.snapshot().application_ids(), vec![5]);
    }

    #[test]
    fn application_command_index_update_carries_the_application_id() {
        let state = AccountState::default();
        state
            .apply_dispatch(
                "APPLICATION_COMMAND_INDEX_UPDATE",
                json!({"applications": [], "application_id": "5"}),
            )
            .unwrap();
        assert_eq!(state.snapshot().application_ids(), vec![5]);
    }

    #[test]
    fn guild_application_command_index_update_carries_the_application_id() {
        let state = AccountState::default();
        state
            .apply_dispatch(
                "GUILD_APPLICATION_COMMAND_INDEX_UPDATE",
                json!({"guild_id": "3", "application_id": "5", "versions": []}),
            )
            .unwrap();
        assert_eq!(state.snapshot().application_ids(), vec![5]);
    }

    #[test]
    fn guild_application_command_update_carries_the_application_id() {
        let state = AccountState::default();
        state
            .apply_dispatch(
                "GUILD_APPLICATION_COMMAND_UPDATE",
                json!({"guild_id": "3", "application_id": "5", "id": "7", "name": "moderate"}),
            )
            .unwrap();
        assert_eq!(state.snapshot().application_ids(), vec![5]);
    }

    #[test]
    fn guild_application_command_create_carries_the_application_id() {
        let state = AccountState::default();
        state
            .apply_dispatch(
                "GUILD_APPLICATION_COMMAND_CREATE",
                json!({"guild_id": "3", "application_id": "5", "id": "7", "name": "moderate"}),
            )
            .unwrap();
        assert_eq!(state.snapshot().application_ids(), vec![5]);
    }

    #[test]
    fn guild_application_command_delete_carries_the_application_id() {
        let state = AccountState::default();
        state
            .apply_dispatch(
                "GUILD_APPLICATION_COMMAND_DELETE",
                json!({"guild_id": "3", "application_id": "5", "id": "7"}),
            )
            .unwrap();
        assert_eq!(state.snapshot().application_ids(), vec![5]);
    }

    #[test]
    fn application_command_permissions_update_carries_the_application_id() {
        let state = AccountState::default();
        state
            .apply_dispatch(
                "APPLICATION_COMMAND_PERMISSIONS_UPDATE",
                json!({"guild_id": "3", "application_id": "5", "id": "7", "permissions": []}),
            )
            .unwrap();
        assert_eq!(state.snapshot().application_ids(), vec![5]);
    }

    #[test]
    fn a_payload_without_an_application_id_leaves_the_set_unchanged() {
        let state = AccountState::default();
        state
            .apply_dispatch(
                "APPLICATION_COMMAND_INDEX_UPDATE",
                json!({"application_id": "5"}),
            )
            .unwrap();
        for (name, payload) in [
            (
                "APPLICATION_COMMAND_INDEX_UPDATE",
                json!({"applications": []}),
            ),
            (
                "GUILD_APPLICATION_COMMAND_INDEX_UPDATE",
                json!({"guild_id": "3"}),
            ),
            (
                "GUILD_APPLICATION_COMMAND_UPDATE",
                json!({"guild_id": "3", "id": "7"}),
            ),
            (
                "GUILD_APPLICATION_COMMAND_CREATE",
                json!({"guild_id": "3", "id": "7"}),
            ),
            (
                "GUILD_APPLICATION_COMMAND_DELETE",
                json!({"guild_id": "3", "id": "7"}),
            ),
            (
                "APPLICATION_COMMAND_PERMISSIONS_UPDATE",
                json!({"guild_id": "3", "id": "7"}),
            ),
        ] {
            state.apply_dispatch(name, payload).unwrap();
        }
        assert_eq!(state.snapshot().application_ids(), vec![5]);
    }

    #[test]
    fn zero_and_non_numeric_application_ids_are_ignored() {
        let state = AccountState::default();
        for payload in [
            json!({"application_id": "0"}),
            json!({"application_id": 0}),
            json!({"application_id": "not-a-snowflake"}),
            json!({"application_id": ""}),
            json!({"application_id": null}),
            json!({"application_id": {"id": "5"}}),
            json!({"application_id": ["5"]}),
            json!({"application_id": true}),
        ] {
            state
                .apply_dispatch("APPLICATION_COMMAND_INDEX_UPDATE", payload)
                .unwrap();
        }
        state
            .apply_ready(json!({"application": {"id": "0"}}))
            .unwrap();
        assert!(state.snapshot().application_ids.is_empty());
        assert!(state.snapshot().application_ids().is_empty());
    }

    #[test]
    fn application_ids_are_sorted_and_skip_unparseable_entries() {
        let mut snapshot = AccountSnapshot::default();
        for id in ["30", "4", "not-a-snowflake", "", "100"] {
            snapshot.application_ids.insert(id.into());
        }
        assert_eq!(snapshot.application_ids(), vec![4, 30, 100]);
    }
}

#[cfg(test)]
mod voice_status_tests {
    use super::*;
    use serde_json::json;

    fn ready() -> AccountState {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"me"},"guilds":[{"id":"g","channels":[
            {"id":"c","type":2},{"id":"t","type":0}]}]}))
            .unwrap();
        s
    }

    fn status_of(s: &AccountState, channel: &str) -> Option<String> {
        s.guild_channels("g")
            .unwrap()
            .into_iter()
            .find(|c| c.id == channel)
            .unwrap()
            .voice_status
    }

    #[test]
    fn a_status_update_sets_and_clears_one_channel() {
        let s = ready();
        assert_eq!(status_of(&s, "c"), None);
        s.apply_dispatch(
            "VOICE_CHANNEL_STATUS_UPDATE",
            json!({"id":"c","guild_id":"g","status":"Playing something loud"}),
        )
        .unwrap();
        assert_eq!(
            status_of(&s, "c").as_deref(),
            Some("Playing something loud")
        );
        // Discord clears the status with an empty string, which is stored as absent so the
        // UI has one case to render.
        s.apply_dispatch(
            "VOICE_CHANNEL_STATUS_UPDATE",
            json!({"id":"c","guild_id":"g","status":""}),
        )
        .unwrap();
        assert_eq!(status_of(&s, "c"), None);
    }

    #[test]
    fn a_status_update_for_an_unknown_channel_is_ignored() {
        let s = ready();
        s.apply_dispatch(
            "VOICE_CHANNEL_STATUS_UPDATE",
            json!({"id":"nope","guild_id":"g","status":"x"}),
        )
        .unwrap();
        assert_eq!(status_of(&s, "c"), None);
        // A missing guild or id is not a channel either.
        s.apply_dispatch(
            "VOICE_CHANNEL_STATUS_UPDATE",
            json!({"id":"c","status":"x"}),
        )
        .unwrap();
        assert_eq!(status_of(&s, "c"), None);
    }

    #[test]
    fn a_channel_object_carries_its_status_and_an_absent_key_keeps_it() {
        let s = ready();
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","guild_id":"g","type":2,"status":"Listening"}),
        )
        .unwrap();
        assert_eq!(status_of(&s, "c").as_deref(), Some("Listening"));
        // A rename that does not mention the status leaves it alone.
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","guild_id":"g","type":2,"name":"renamed"}),
        )
        .unwrap();
        assert_eq!(status_of(&s, "c").as_deref(), Some("Listening"));
        // An explicit null clears it.
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","guild_id":"g","type":2,"status":null}),
        )
        .unwrap();
        assert_eq!(status_of(&s, "c"), None);
    }
}

#[cfg(test)]
mod voice_start_time_tests {
    use super::*;
    use serde_json::json;

    fn ready() -> AccountState {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"me"},"guilds":[{"id":"g","channels":[
            {"id":"c","type":2},{"id":"t","type":0}]}]}))
            .unwrap();
        s
    }

    fn start_of(s: &AccountState, channel: &str) -> Option<u64> {
        s.guild_channels("g")
            .unwrap()
            .into_iter()
            .find(|c| c.id == channel)
            .unwrap()
            .voice_start_time
    }

    #[test]
    fn a_start_time_update_sets_and_clears_one_channel() {
        let s = ready();
        assert_eq!(start_of(&s, "c"), None);
        s.apply_dispatch(
            "VOICE_CHANNEL_START_TIME_UPDATE",
            json!({"id":"c","guild_id":"g","voice_start_time":1_700_000_000}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), Some(1_700_000_000));
        // A null start time means the channel emptied.
        s.apply_dispatch(
            "VOICE_CHANNEL_START_TIME_UPDATE",
            json!({"id":"c","guild_id":"g","voice_start_time":null}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), None);
    }

    #[test]
    fn a_start_time_update_for_an_unknown_channel_is_ignored() {
        let s = ready();
        s.apply_dispatch(
            "VOICE_CHANNEL_START_TIME_UPDATE",
            json!({"id":"nope","guild_id":"g","voice_start_time":5}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), None);
        // A missing guild or id is not a channel either.
        s.apply_dispatch(
            "VOICE_CHANNEL_START_TIME_UPDATE",
            json!({"id":"c","voice_start_time":5}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), None);
    }

    #[test]
    fn a_zero_start_time_is_treated_as_no_session() {
        let s = ready();
        s.apply_dispatch(
            "VOICE_CHANNEL_START_TIME_UPDATE",
            json!({"id":"c","guild_id":"g","voice_start_time":0}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), None);
    }

    #[test]
    fn channel_info_applies_every_entry_it_names() {
        let s = ready();
        s.apply_dispatch(
            "CHANNEL_INFO",
            json!({"guild_id":"g","channels":[
                {"id":"c","voice_start_time":1_700_000_100},
                {"id":"t","voice_start_time":1_700_000_200},
                {"id":"missing","voice_start_time":1_700_000_300}]}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), Some(1_700_000_100));
        assert_eq!(start_of(&s, "t"), Some(1_700_000_200));
    }

    #[test]
    fn channel_info_ignores_a_payload_that_is_not_a_channel_list() {
        let s = ready();
        s.apply_dispatch(
            "CHANNEL_INFO",
            json!({"guild_id":"g","channels":[{"id":"c","voice_start_time":9}]}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), Some(9));
        // No guild, no list, or an oversized list changes nothing.
        s.apply_dispatch(
            "CHANNEL_INFO",
            json!({"channels":[{"id":"c","voice_start_time":1}]}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), Some(9));
        s.apply_dispatch("CHANNEL_INFO", json!({"guild_id":"g","channels":"nope"}))
            .unwrap();
        assert_eq!(start_of(&s, "c"), Some(9));
        let many: Vec<_> = (0..501)
            .map(|i| json!({"id":format!("{i}"),"voice_start_time":1}))
            .collect();
        s.apply_dispatch("CHANNEL_INFO", json!({"guild_id":"g","channels":many}))
            .unwrap();
        assert_eq!(start_of(&s, "c"), Some(9));
    }

    #[test]
    fn a_channel_object_carries_its_start_time_and_an_absent_key_keeps_it() {
        let s = ready();
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","guild_id":"g","type":2,"voice_start_time":1_700_000_500}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), Some(1_700_000_500));
        // A later update that does not mention the field leaves it alone.
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","guild_id":"g","name":"Renamed"}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), Some(1_700_000_500));
        // An explicit null clears it.
        s.apply_dispatch(
            "CHANNEL_UPDATE",
            json!({"id":"c","guild_id":"g","voice_start_time":null}),
        )
        .unwrap();
        assert_eq!(start_of(&s, "c"), None);
    }
}

#[cfg(test)]
mod privacy_settings_tests {
    use super::*;
    use serde_json::json;

    fn apply(settings: Settings) -> AccountSnapshot {
        let s = AccountState::default();
        s.apply_ready(json!({"user":{"id":"1"},"user_settings_proto":STANDARD.encode(settings.encode_to_vec())}))
            .unwrap();
        s.snapshot()
    }

    fn privacy(p: PrivacySettings) -> Settings {
        Settings {
            status: None,
            folders: None,
            text: None,
            privacy: Some(p),
        }
    }

    fn empty_privacy() -> PrivacySettings {
        PrivacySettings {
            restricted_guilds: vec![],
            unfiltered_guilds: vec![],
            restricted_dms: None,
            friend_source_flags: None,
            filtered_requests: None,
            game_friend_dms: None,
            game_dms: None,
            restricted_dms_v2: None,
            personalized_requests: None,
        }
    }

    #[test]
    fn the_privacy_subtree_fills_the_settings_the_client_already_reads() {
        let snapshot = apply(privacy(PrivacySettings {
            restricted_guilds: vec![7, 5, 5],
            unfiltered_guilds: vec![9],
            restricted_dms: Some(true),
            friend_source_flags: Some(UInt32Value { value: 6 }),
            filtered_requests: Some(UInt32Value { value: 1 }),
            ..empty_privacy()
        }));
        let settings = &snapshot.user_settings;
        // Sorted and deduplicated, because a payload is not trusted to be.
        assert_eq!(settings.restricted_guilds, Some(vec![5, 7]));
        assert_eq!(settings.unfiltered_guilds, Some(vec![9]));
        assert_eq!(settings.default_guilds_restricted, Some(true));
        assert_eq!(settings.filter_requests, Some(true));
        let flags = settings.friend_source_flags.unwrap();
        assert!(!flags.all);
        assert!(flags.mutual_friends);
        assert!(flags.mutual_guilds);
    }

    #[test]
    fn the_newer_restricted_flag_wins_over_the_older_one() {
        let snapshot = apply(privacy(PrivacySettings {
            restricted_dms: Some(false),
            restricted_dms_v2: Some(UInt32Value { value: 1 }),
            ..empty_privacy()
        }));
        assert_eq!(snapshot.user_settings.default_guilds_restricted, Some(true));
        // With only the older flag, it is the answer.
        let snapshot = apply(privacy(PrivacySettings {
            restricted_dms: Some(true),
            ..empty_privacy()
        }));
        assert_eq!(snapshot.user_settings.default_guilds_restricted, Some(true));
    }

    #[test]
    fn a_payload_without_the_privacy_subtree_leaves_the_settings_alone() {
        let snapshot = apply(Settings {
            status: None,
            folders: None,
            text: None,
            privacy: None,
        });
        assert_eq!(snapshot.user_settings.restricted_guilds, None);
        assert_eq!(snapshot.user_settings.filter_requests, None);
        assert_eq!(snapshot.user_settings.default_guilds_restricted, None);
    }

    #[test]
    fn a_zero_guild_id_is_dropped_rather_than_stored() {
        let snapshot = apply(privacy(PrivacySettings {
            restricted_guilds: vec![0, 4],
            ..empty_privacy()
        }));
        assert_eq!(snapshot.user_settings.restricted_guilds, Some(vec![4]));
    }

    #[test]
    fn the_spam_filter_only_projects_levels_the_legacy_field_can_express() {
        let with = |level: u32| {
            apply(Settings {
                status: None,
                folders: None,
                text: Some(TextSettings {
                    spam_filter: Some(level),
                }),
                privacy: Some(empty_privacy()),
            })
            .user_settings
            .explicit_content_filter
        };
        assert_eq!(with(0), Some(0));
        assert_eq!(with(2), Some(2));
        // Level 3 has no legacy equivalent, so it is not projected rather than mislabelled.
        assert_eq!(with(3), None);
    }
}

#[cfg(test)]
mod perf_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn guild_delete_drops_rosters_and_unreferenced_users() {
        let state = AccountState::default();
        state
            .apply_ready(json!({
                "user":{"id":"1"},
                "guilds":[
                    {"id":"g","channels":[{"id":"c","type":0}],"members":[{"user":{"id":"2"}},{"user":{"id":"3"}}]},
                    {"id":"h","members":[{"user":{"id":"3"}}]}
                ],
                "private_channels":[{"id":"d","type":1,"recipients":[{"id":"4"}]}]
            }))
            .unwrap();
        state
            .apply_dispatch(
                "THREAD_MEMBER_LIST_UPDATE",
                json!({"guild_id":"g","id":"c","members":[{"user_id":"2"}]}),
            )
            .unwrap();
        assert!(state.thread_roster("c").is_some());
        state
            .apply_dispatch("GUILD_DELETE", json!({"id":"g"}))
            .unwrap();
        state.with_snapshot(|s| {
            assert!(s.thread_rosters.is_empty());
            assert!(s.users.contains_key("1"));
            assert!(!s.users.contains_key("2"));
            assert!(s.users.contains_key("3"));
            assert!(s.users.contains_key("4"));
        });
    }

    #[test]
    fn thread_delete_drops_its_roster() {
        let state = AccountState::default();
        state
            .apply_ready(
                json!({"user":{"id":"1"},"guilds":[{"id":"g","channels":[{"id":"t","type":11}]}]}),
            )
            .unwrap();
        state
            .apply_dispatch(
                "THREAD_MEMBER_LIST_UPDATE",
                json!({"guild_id":"g","id":"t","members":[{"user_id":"2"}]}),
            )
            .unwrap();
        assert!(state.thread_roster("t").is_some());
        state
            .apply_dispatch("THREAD_DELETE", json!({"id":"t","guild_id":"g"}))
            .unwrap();
        assert!(state.thread_roster("t").is_none());
    }

    #[test]
    fn ready_dedupes_private_channels_and_sorts_newest_first() {
        let state = AccountState::default();
        state
            .apply_ready(json!({
                "user":{"id":"1"},
                "private_channels":[
                    {"id":"10","type":1,"last_message_id":"5"},
                    {"id":"11","type":1,"last_message_id":"9"},
                    {"id":"10","type":1,"last_message_id":"20"}
                ]
            }))
            .unwrap();
        let ids: Vec<_> = state.with_snapshot(|s| {
            s.private_channels
                .iter()
                .map(|c| (c.id.clone(), c.last_message_id.clone()))
                .collect()
        });
        assert_eq!(
            ids,
            [
                ("10".to_owned(), Some("20".to_owned())),
                ("11".to_owned(), Some("9".to_owned()))
            ]
        );
    }

    #[test]
    fn guild_message_and_presence_leave_private_order_alone() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"private_channels":[{"id":"10","type":1,"last_message_id":"5"},{"id":"11","type":1,"last_message_id":"9"}]}))
            .unwrap();
        // Force a non-canonical order: only private-channel events may re-sort it.
        state.inner.write().unwrap().private_channels.reverse();
        state
            .apply_dispatch(
                "PRESENCE_UPDATE",
                json!({"user":{"id":"2"},"status":"online"}),
            )
            .unwrap();
        state
            .apply_dispatch(
                "MESSAGE_CREATE",
                json!({"id":"30","channel_id":"99","guild_id":"g","author":{"id":"2"}}),
            )
            .unwrap();
        assert_eq!(
            state.with_snapshot(|s| s.private_channels[0].id.clone()),
            "10"
        );
        state
            .apply_dispatch(
                "MESSAGE_CREATE",
                json!({"id":"31","channel_id":"11","author":{"id":"2"}}),
            )
            .unwrap();
        assert_eq!(
            state.with_snapshot(|s| s.private_channels[0].id.clone()),
            "11"
        );
    }

    #[test]
    fn member_inserts_respect_the_guild_cap() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"g"}]}))
            .unwrap();
        {
            let mut s = state.inner.write().unwrap();
            let members = s.members.entry("g".into()).or_default();
            for i in 0..MAX_GUILD_MEMBERS {
                members.insert(format!("m{i}"), Member::default());
            }
        }
        state
            .apply_dispatch(
                "GUILD_MEMBER_ADD",
                json!({"guild_id":"g","user":{"id":"new"}}),
            )
            .unwrap();
        state.with_snapshot(|s| {
            assert_eq!(s.members["g"].len(), MAX_GUILD_MEMBERS);
            assert!(!s.members["g"].contains_key("new"));
            assert!(s.users.contains_key("new"));
        });
    }

    #[test]
    fn member_cap_keeps_current_user_and_visible_list_rows() {
        let state = AccountState::default();
        state
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"g"}]}))
            .unwrap();
        {
            let mut s = state.inner.write().unwrap();
            let members = s.members.entry("g".into()).or_default();
            members.clear();
            for i in 0..MAX_GUILD_MEMBERS {
                members.insert(format!("m{i}"), Member::default());
            }
        }
        state.select_member_list("g", "c");
        state
            .apply_dispatch(
                "GUILD_MEMBER_LIST_UPDATE",
                json!({"guild_id":"g","id":"everyone","ops":[{"op":"SYNC","range":[0,0],
                    "items":[{"member":{"user":{"id":"listed"},"nick":"L"}}]}]}),
            )
            .unwrap();
        state
            .apply_dispatch(
                "GUILD_MEMBER_ADD",
                json!({"guild_id":"g","user":{"id":"1"},"nick":"Me"}),
            )
            .unwrap();
        state
            .apply_dispatch(
                "GUILD_MEMBER_UPDATE",
                json!({"guild_id":"g","user":{"id":"listed"},"nick":"L2"}),
            )
            .unwrap();
        state
            .apply_dispatch(
                "GUILD_MEMBER_ADD",
                json!({"guild_id":"g","user":{"id":"other"}}),
            )
            .unwrap();
        state.with_snapshot(|s| {
            let g = &s.members["g"];
            assert_eq!(g["listed"].nick.as_deref(), Some("L2"));
            assert_eq!(g["1"].nick.as_deref(), Some("Me"));
            assert!(!g.contains_key("other"));
        });
    }
}
