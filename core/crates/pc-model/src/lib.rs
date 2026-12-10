//! Discord data types shared by the core crates.
pub mod links;
pub mod locks;
use serde::{Deserialize, Deserializer, Serialize, Serializer};

/// Discord snowflake, serialized as a decimal string.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)]
pub struct Snowflake(pub u64);
impl Snowflake {
    /// Creation time in milliseconds since the Unix epoch.
    pub const fn timestamp_ms(self) -> u64 {
        (self.0 >> 22) + 1_420_070_400_000
    }
}
impl Serialize for Snowflake {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&self.0.to_string())
    }
}
impl<'de> Deserialize<'de> for Snowflake {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        #[derive(Deserialize)]
        #[serde(untagged)]
        enum Input {
            String(String),
            Number(u64),
        }
        match Input::deserialize(deserializer)? {
            Input::String(s) => s.parse().map(Self).map_err(serde::de::Error::custom),
            Input::Number(n) => Ok(Self(n)),
        }
    }
}
macro_rules! integer_enum {
    ($name:ident { $($variant:ident = $value:literal),* $(,)? }) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
        #[serde(from = "u8", into = "u8")]
        pub enum $name { $($variant,)* Unknown(u8) }
        impl From<u8> for $name {
            fn from(value: u8) -> Self { match value { $($value => Self::$variant,)* other => Self::Unknown(other) } }
        }
        impl From<$name> for u8 {
            fn from(value: $name) -> Self { match value { $($name::$variant => $value,)* $name::Unknown(other) => other } }
        }
    };
}
integer_enum!(ChannelType { GuildText = 0, Dm = 1, GuildVoice = 2, GroupDm = 3, GuildCategory = 4, GuildAnnouncement = 5, AnnouncementThread = 10, PublicThread = 11, PrivateThread = 12, GuildStageVoice = 13, GuildDirectory = 14, GuildForum = 15, GuildMedia = 16 });
integer_enum!(MessageType { Default = 0, RecipientAdd = 1, RecipientRemove = 2, Call = 3, ChannelNameChange = 4, ChannelIconChange = 5, ChannelPinnedMessage = 6, UserJoin = 7, GuildBoost = 8, GuildBoostTier1 = 9, GuildBoostTier2 = 10, GuildBoostTier3 = 11, ChannelFollowAdd = 12, ThreadCreated = 18, Reply = 19, ChatInputCommand = 20, ThreadStarterMessage = 21, ContextMenuCommand = 23, AutoModerationAction = 24, PollResult = 46 });
#[allow(clippy::derivable_impls)]
impl Default for MessageType {
    fn default() -> Self {
        Self::Default
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct User {
    pub id: Snowflake,
    #[serde(default)]
    pub username: String,
    #[serde(default)]
    pub global_name: Option<String>,
    #[serde(default)]
    pub avatar: Option<String>,
    #[serde(default)]
    pub bot: bool,
    /// Present on mentions and authors in guild payloads.
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub member: Option<PartialMember>,
    /// The equipped avatar decoration. Unofficial: read from `avatar_decoration_data`, which the
    /// official client reads from user and member objects. A malformed object is dropped rather
    /// than failing the whole user.
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub avatar_decoration_data: Option<AvatarDecoration>,
    /// Equipped collectibles. Unofficial: read from `collectibles`, which the official client
    /// reads from user and member objects. A malformed object is dropped rather than failing the
    /// whole user.
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub collectibles: Option<Collectibles>,
    /// The equipped Nitro display name style. Unofficial: read from `display_name_styles`, which
    /// the official client reads from user and member objects. A malformed object is dropped
    /// rather than failing the whole user.
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub display_name_styles: Option<NameStyle>,
    /// The server tag the user wears. Unofficial for normal accounts: read from `primary_guild`,
    /// with the older `clan` shape as a fallback. A malformed object is dropped.
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub primary_guild: Option<PrimaryGuild>,
    #[serde(default, deserialize_with = "lenient::opt", skip_serializing)]
    pub clan: Option<PrimaryGuild>,
}
/// A server tag as it arrives on the wire. Nothing here is validated: `pc-account` decides
/// whether it is drawable.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct PrimaryGuild {
    #[serde(default)]
    pub identity_guild_id: Option<Snowflake>,
    #[serde(default)]
    pub identity_enabled: Option<bool>,
    #[serde(default)]
    pub tag: Option<String>,
    #[serde(default)]
    pub badge: Option<String>,
}
/// One equipped avatar decoration as it arrives on the wire. `asset` is a preset hash, not a URL.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct AvatarDecoration {
    #[serde(default)]
    pub asset: String,
    #[serde(default)]
    pub sku_id: Option<Snowflake>,
    /// Seconds since the Unix epoch, or absent for a permanent decoration.
    #[serde(default)]
    pub expires_at: Option<u64>,
}
/// One equipped display name style as it arrives on the wire. `colors` are 0xRRGGBB values.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct NameStyle {
    #[serde(default)]
    pub font_id: Option<u32>,
    #[serde(default)]
    pub effect_id: Option<u32>,
    #[serde(default)]
    pub colors: Option<Vec<i64>>,
}
/// Equipped collectibles other than the avatar decoration. Every field is optional, so a payload
/// carrying only one cosmetic keeps the others absent.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Collectibles {
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub nameplate: Option<Nameplate>,
}
/// One equipped nameplate as it arrives on the wire. `asset` is a folder path below
/// `/assets/collectibles/`, not a URL.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Nameplate {
    #[serde(default)]
    pub asset: String,
    #[serde(default)]
    pub sku_id: Option<Snowflake>,
    /// Accessibility description; may be a localization key rather than prose.
    #[serde(default)]
    pub label: Option<String>,
    /// A named palette, or absent for artwork with no tinted background.
    #[serde(default)]
    pub palette: Option<String>,
    /// Seconds since the Unix epoch, or absent for a permanent nameplate.
    #[serde(default)]
    pub expires_at: Option<u64>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Guild {
    pub id: Snowflake,
    #[serde(default)]
    pub name: String,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Channel {
    #[serde(default)]
    pub thread_metadata: Option<ChannelThreadMetadata>,
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub last_message_id: Option<Snowflake>,
    /// Messages in a thread excluding the starter and deleted messages. Zero differs from absent.
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub message_count: Option<u32>,
    pub id: Snowflake,
    #[serde(rename = "type")]
    pub kind: ChannelType,
    /// Omitted channel responses must not erase a known message-request state.
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub is_message_request: Option<bool>,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub icon: Option<String>,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub parent_id: Option<Snowflake>,
    #[serde(default)]
    pub position: i32,
    #[serde(default)]
    pub topic: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub nsfw: Option<bool>,
    /// Per-user send cooldown in seconds. Zero means slowmode is off.
    #[serde(default)]
    pub rate_limit_per_user: u32,
    #[serde(default)]
    pub recipients: Vec<User>,
    /// The forum tags applied to a post. Empty for every channel that is not a forum post.
    #[serde(default)]
    pub applied_tags: Vec<Snowflake>,
    /// The RTP region a voice or stage channel is pinned to. Absent means Discord picks the
    /// closest region for each call.
    #[serde(default)]
    pub rtc_region: Option<String>,
    /// The current account's own membership of a thread. Absent means it is not a member.
    #[serde(default)]
    pub member: Option<ChannelThreadMember>,
    /// The member who started a thread.
    #[serde(
        default,
        deserialize_with = "lenient::opt",
        skip_serializing_if = "Option::is_none"
    )]
    pub owner_id: Option<Snowflake>,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ChannelThreadMember {
    #[serde(default)]
    pub user_id: Option<Snowflake>,
    #[serde(default)]
    pub join_timestamp: Option<String>,
    #[serde(default)]
    pub flags: Option<u64>,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ChannelThreadMetadata {
    #[serde(default)]
    pub archived: Option<bool>,
    /// A locked thread accepts messages only from members who manage threads.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub locked: Option<bool>,
}
/// One announcement channel followed into a target channel through a webhook.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FollowedChannel {
    pub channel_id: Snowflake,
    pub webhook_id: Snowflake,
}
/// Lists that skip elements which fail to parse, so one unknown shape never drops a whole message.
pub mod lenient {
    use serde::{Deserialize, Deserializer, de::DeserializeOwned};
    fn parse<T: DeserializeOwned>(values: Vec<serde_json::Value>) -> Vec<T> {
        values
            .into_iter()
            .filter_map(|v| serde_json::from_value(v).ok())
            .collect()
    }
    pub fn vec<'de, D, T>(deserializer: D) -> Result<Vec<T>, D::Error>
    where
        D: Deserializer<'de>,
        T: DeserializeOwned,
    {
        Ok(Option::<Vec<serde_json::Value>>::deserialize(deserializer)?
            .map(parse)
            .unwrap_or_default())
    }
    pub fn opt_vec<'de, D, T>(deserializer: D) -> Result<Option<Vec<T>>, D::Error>
    where
        D: Deserializer<'de>,
        T: DeserializeOwned,
    {
        Ok(Option::<Vec<serde_json::Value>>::deserialize(deserializer)?.map(parse))
    }
    /// A single nested object that is dropped (instead of failing the parent) when malformed.
    pub fn opt<'de, D, T>(deserializer: D) -> Result<Option<T>, D::Error>
    where
        D: Deserializer<'de>,
        T: DeserializeOwned,
    {
        Ok(Option::<serde_json::Value>::deserialize(deserializer)?
            .and_then(|v| serde_json::from_value(v).ok()))
    }
}

/// Message flag bits used by the renderer.
pub mod message_flags {
    pub const CROSSPOSTED: u64 = 1 << 0;
    pub const SUPPRESS_EMBEDS: u64 = 1 << 2;
    pub const EPHEMERAL: u64 = 1 << 6;
    pub const LOADING: u64 = 1 << 7;
    pub const IS_VOICE_MESSAGE: u64 = 1 << 13;
    pub const HAS_SNAPSHOT: u64 = 1 << 14;
    pub const IS_COMPONENTS_V2: u64 = 1 << 15;
}
/// Attachment flag bits.
pub mod attachment_flags {
    pub const IS_CLIP: u64 = 1 << 0;
    pub const IS_THUMBNAIL: u64 = 1 << 1;
    pub const IS_SPOILER: u64 = 1 << 3;
    pub const CONTAINS_EXPLICIT_MEDIA: u64 = 1 << 4;
    pub const IS_ANIMATED: u64 = 1 << 5;
}

/// Guild-specific member data attached to messages and mentions.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct PartialMember {
    #[serde(default)]
    pub nick: Option<String>,
    #[serde(default)]
    pub avatar: Option<String>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Attachment {
    pub id: Snowflake,
    #[serde(default)]
    pub filename: String,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub size: u64,
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub proxy_url: String,
    #[serde(default)]
    pub content_type: Option<String>,
    #[serde(default)]
    pub width: Option<u64>,
    #[serde(default)]
    pub height: Option<u64>,
    #[serde(default)]
    pub placeholder: Option<String>,
    #[serde(default)]
    pub placeholder_version: Option<u64>,
    #[serde(default)]
    pub duration_secs: Option<f64>,
    #[serde(default)]
    pub waveform: Option<String>,
    #[serde(default)]
    pub flags: Option<u64>,
}
impl Attachment {
    pub fn has_flag(&self, flag: u64) -> bool {
        self.flags.unwrap_or(0) & flag != 0
    }
    /// The flag is authoritative; the legacy `SPOILER_` filename prefix is also honoured.
    pub fn is_spoiler(&self) -> bool {
        self.has_flag(attachment_flags::IS_SPOILER) || self.filename.starts_with("SPOILER_")
    }
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct EmbedMedia {
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub proxy_url: Option<String>,
    #[serde(default)]
    pub width: Option<u64>,
    #[serde(default)]
    pub height: Option<u64>,
    #[serde(default)]
    pub content_type: Option<String>,
    #[serde(default)]
    pub placeholder: Option<String>,
    #[serde(default)]
    pub flags: Option<u64>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct EmbedFooter {
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub icon_url: Option<String>,
    #[serde(default)]
    pub proxy_icon_url: Option<String>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct EmbedProvider {
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub url: Option<String>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct EmbedAuthor {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub icon_url: Option<String>,
    #[serde(default)]
    pub proxy_icon_url: Option<String>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct EmbedField {
    pub name: String,
    pub value: String,
    #[serde(default)]
    pub inline: bool,
}
/// Embed. Rendering follows the fields that are present, not `type` (types are loosely defined).
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Embed {
    #[serde(rename = "type", default)]
    pub kind: Option<String>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub timestamp: Option<String>,
    #[serde(default)]
    pub color: Option<u64>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub footer: Option<EmbedFooter>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub image: Option<EmbedMedia>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub thumbnail: Option<EmbedMedia>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub video: Option<EmbedMedia>,
    /// The audio file an `audio` embed carries; Discord's media proxy passes it through.
    #[serde(default, deserialize_with = "lenient::opt")]
    pub audio: Option<EmbedMedia>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub provider: Option<EmbedProvider>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub author: Option<EmbedAuthor>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub fields: Vec<EmbedField>,
    #[serde(default)]
    pub flags: Option<u64>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Emoji {
    #[serde(default)]
    pub id: Option<Snowflake>,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub animated: bool,
}
impl Emoji {
    /// Custom emoji match by id, Unicode emoji by name.
    pub fn same(&self, other: &Emoji) -> bool {
        match (self.id, other.id) {
            (Some(a), Some(b)) => a == b,
            (None, None) => self.name == other.name,
            _ => false,
        }
    }
}
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReactionCountDetails {
    #[serde(default)]
    pub normal: u64,
    #[serde(default)]
    pub burst: u64,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Reaction {
    #[serde(default)]
    pub count: u64,
    #[serde(default)]
    pub count_details: Option<ReactionCountDetails>,
    #[serde(default)]
    pub me: bool,
    #[serde(default)]
    pub me_burst: bool,
    pub emoji: Emoji,
    #[serde(default)]
    pub burst_colors: Vec<String>,
}
impl Reaction {
    /// Normal/burst split; payloads without `count_details` count everything as normal.
    pub fn details(&self) -> ReactionCountDetails {
        let mut details = self.count_details.unwrap_or(ReactionCountDetails {
            normal: self.count,
            burst: 0,
        });
        if details.normal + details.burst != self.count {
            details.normal = self.count.saturating_sub(details.burst);
        }
        details
    }
}
integer_enum!(StickerFormat {
    Png = 1,
    Apng = 2,
    Lottie = 3,
    Gif = 4
});
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct StickerItem {
    pub id: Snowflake,
    #[serde(default)]
    pub name: String,
    #[serde(default = "default_sticker_format")]
    pub format_type: StickerFormat,
}
fn default_sticker_format() -> StickerFormat {
    StickerFormat::Png
}
fn default_true() -> bool {
    true
}
/// One guild custom emoji from `GET /guilds/{id}/emojis`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct GuildEmoji {
    pub id: Snowflake,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub animated: bool,
    /// `false` once the guild lost the boost level; the emoji cannot be sent.
    #[serde(default = "default_true")]
    pub available: bool,
    #[serde(default)]
    pub managed: bool,
}
impl GuildEmoji {
    /// The `<:name:id>` or `<a:name:id>` token that sends this emoji.
    pub fn token(&self) -> String {
        let prefix = if self.animated { "a" } else { "" };
        format!("<{prefix}:{}:{}>", self.name, self.id.0)
    }
}
/// One guild sticker from `GET /guilds/{id}/stickers`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Sticker {
    pub id: Snowflake,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub tags: String,
    #[serde(default = "default_sticker_format")]
    pub format_type: StickerFormat,
    #[serde(default = "default_true")]
    pub available: bool,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    /// Set for a sticker that belongs to a global pack rather than a guild.
    #[serde(default)]
    pub pack_id: Option<Snowflake>,
}
/// One global sticker pack from `GET /sticker-packs`. Packs are not tied to a guild, so
/// they are the only stickers available in a direct message.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct StickerPack {
    pub id: Snowflake,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub stickers: Vec<Sticker>,
}
/// One soundboard sound from `GET /guilds/{id}/soundboard-sounds` or
/// `GET /soundboard-default-sounds`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SoundboardSound {
    pub id: Snowflake,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub volume: Option<f64>,
    #[serde(default)]
    pub emoji_id: Option<Snowflake>,
    #[serde(default)]
    pub emoji_name: Option<String>,
    #[serde(default)]
    pub available: bool,
    #[serde(default)]
    pub user_id: Option<Snowflake>,
}
/// One guild AutoModeration rule from `GET /guilds/{id}/auto-moderation/rules`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AutoModRule {
    pub id: Snowflake,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    pub name: String,
    #[serde(default)]
    pub creator_id: Option<Snowflake>,
    /// 1 message send, 2 member update.
    pub event_type: u8,
    /// 1 keyword, 3 spam, 4 keyword preset, 5 mention spam, 6 member profile.
    pub trigger_type: u8,
    #[serde(default)]
    pub trigger_metadata: AutoModTriggerMetadata,
    #[serde(default)]
    pub actions: Vec<AutoModAction>,
    pub enabled: bool,
    #[serde(default)]
    pub exempt_roles: Vec<Snowflake>,
    #[serde(default)]
    pub exempt_channels: Vec<Snowflake>,
}
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AutoModTriggerMetadata {
    #[serde(default)]
    pub keyword_filter: Vec<String>,
    #[serde(default)]
    pub regex_patterns: Vec<String>,
    #[serde(default)]
    pub presets: Vec<u8>,
    #[serde(default)]
    pub allow_list: Vec<String>,
    #[serde(default)]
    pub mention_total_limit: Option<u64>,
}
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AutoModAction {
    /// 1 block message, 2 send alert message, 3 timeout.
    #[serde(rename = "type")]
    pub kind: u8,
    #[serde(default)]
    pub metadata: Option<AutoModActionMetadata>,
}
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AutoModActionMetadata {
    #[serde(default)]
    pub channel_id: Option<Snowflake>,
    #[serde(default)]
    pub duration_seconds: Option<u64>,
    #[serde(default)]
    pub custom_message: Option<String>,
}
/// One guild scheduled event from `GET /guilds/{id}/scheduled-events`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScheduledEvent {
    pub id: Snowflake,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub channel_id: Option<Snowflake>,
    #[serde(default)]
    pub creator_id: Option<Snowflake>,
    pub name: String,
    #[serde(default)]
    pub description: Option<String>,
    /// ISO-8601 timestamp.
    #[serde(default)]
    pub scheduled_start_time: Option<String>,
    #[serde(default)]
    pub scheduled_end_time: Option<String>,
    /// 2 = guild only.
    pub privacy_level: u8,
    /// 1 scheduled, 2 active, 3 completed, 4 cancelled.
    pub status: u8,
    /// 1 stage instance, 2 voice, 3 external.
    pub entity_type: u8,
    #[serde(default)]
    pub entity_metadata: Option<ScheduledEventMetadata>,
    #[serde(default)]
    pub user_count: Option<u64>,
    #[serde(default)]
    pub image: Option<String>,
    /// Present only on a recurring event. Absent means the event happens once.
    #[serde(default)]
    pub recurrence_rule: Option<RecurrenceRule>,
    /// The occurrences of a recurring event that were cancelled or moved. Empty for a
    /// one-off event.
    #[serde(default)]
    pub guild_scheduled_event_exceptions: Vec<ScheduledEventException>,
}
/// How often a recurring scheduled event repeats. Discord sends this only on the event
/// object; the create and modify routes accept it as `recurrence_rule`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RecurrenceRule {
    /// ISO-8601 timestamp of the first occurrence.
    pub start: String,
    /// ISO-8601 timestamp after which the event stops repeating.
    #[serde(default)]
    pub end: Option<String>,
    /// 0 yearly, 1 monthly, 2 weekly, 3 daily.
    pub frequency: u8,
    /// Every how many `frequency` units. Discord defaults it to 1.
    #[serde(default = "one")]
    pub interval: u8,
    /// 0 Monday through 6 Sunday.
    #[serde(default)]
    pub by_weekday: Vec<u8>,
    /// The nth weekday of the month, such as the second Tuesday.
    #[serde(default)]
    pub by_n_weekday: Vec<NWeekday>,
    /// 1 through 12.
    #[serde(default)]
    pub by_month: Vec<u8>,
    /// 1 through 31, or -1 for the last day of the month.
    #[serde(default)]
    pub by_month_day: Vec<i8>,
    /// 1 through 364, or -1 for the last day of the year.
    #[serde(default)]
    pub by_year_day: Vec<i16>,
    /// How many occurrences to hold in total.
    #[serde(default)]
    pub count: Option<u8>,
}
fn one() -> u8 {
    1
}
/// One nth weekday of the month, such as the second Tuesday.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct NWeekday {
    /// 1 through 5, or -1 for the last one in the month.
    pub n: i8,
    /// 0 Monday through 6 Sunday.
    pub day: u8,
}
/// One occurrence of a recurring event that was cancelled or moved.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScheduledEventException {
    pub event_id: Snowflake,
    /// The occurrence this exception replaces. Absent means the occurrence is cancelled.
    #[serde(default)]
    pub scheduled_start_time: Option<String>,
    #[serde(default)]
    pub scheduled_end_time: Option<String>,
    /// True when the occurrence is cancelled rather than moved.
    #[serde(default)]
    pub is_canceled: bool,
}
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScheduledEventMetadata {
    #[serde(default)]
    pub location: Option<String>,
}
/// One guild welcome screen from `GET /guilds/{id}/welcome-screen`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct WelcomeScreen {
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub welcome_channels: Vec<WelcomeChannel>,
}
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WelcomeChannel {
    pub channel_id: Snowflake,
    pub description: String,
    #[serde(default)]
    pub emoji_id: Option<Snowflake>,
    #[serde(default)]
    pub emoji_name: Option<String>,
}
/// One live stage instance from `GET /stage-instances/{channel}`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct StageInstance {
    pub id: Snowflake,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub channel_id: Option<Snowflake>,
    pub topic: String,
    /// 1 live, 2 scheduled to end.
    #[serde(default)]
    pub privacy_level: u8,
    /// 0 not disclosed, 1 disclosed.
    #[serde(default)]
    pub discoverable_disabled: bool,
    #[serde(default)]
    pub guild_scheduled_event_id: Option<Snowflake>,
}
/// One application command from `GET /applications/{id}/commands` or
/// `GET /applications/{id}/guilds/{id}/commands`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ApplicationCommand {
    pub id: Snowflake,
    #[serde(default)]
    pub application_id: Option<Snowflake>,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    pub name: String,
    pub description: String,
    /// 1 chat input, 2 user context, 3 message context.
    #[serde(rename = "type")]
    pub kind: u8,
    #[serde(default)]
    pub options: Vec<CommandOption>,
    /// 0 guild install, 1 user install.
    #[serde(default)]
    pub integration_types: Vec<u8>,
    #[serde(default)]
    pub contexts: Vec<u8>,
    /// Set on a command the application marked age-restricted. The command index carries
    /// it; the per-application command routes do not, so they report false.
    #[serde(default)]
    pub nsfw: bool,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CommandOption {
    pub name: String,
    pub description: String,
    /// 3 string, 4 integer, 5 boolean, 6 user, 7 channel, 8 role,
    /// 9 mentionable, 10 number, 11 attachment.
    #[serde(rename = "type")]
    pub kind: u8,
    #[serde(default)]
    pub required: bool,
    #[serde(default)]
    pub options: Vec<CommandOption>,
    #[serde(default)]
    pub choices: Vec<CommandChoice>,
    /// Whether the application answers autocomplete requests for this option.
    #[serde(default)]
    pub autocomplete: bool,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CommandChoice {
    pub name: String,
    pub value: serde_json::Value,
}
/// `message_reference.type`: 0 = reply (default), 1 = forward.
pub mod reference_kind {
    pub const DEFAULT: u8 = 0;
    pub const FORWARD: u8 = 1;
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct MessageReference {
    #[serde(rename = "type", default)]
    pub kind: u8,
    #[serde(default)]
    pub message_id: Option<Snowflake>,
    #[serde(default)]
    pub channel_id: Option<Snowflake>,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub fail_if_not_exists: Option<bool>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct UnfurledMedia {
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub proxy_url: Option<String>,
    #[serde(default)]
    pub width: Option<u64>,
    #[serde(default)]
    pub height: Option<u64>,
    #[serde(default)]
    pub content_type: Option<String>,
    #[serde(default)]
    pub flags: Option<u64>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct MediaGalleryItem {
    #[serde(default)]
    pub media: UnfurledMedia,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub spoiler: bool,
}
/// Message component (legacy action rows and Components v2) as a minimal typed tree.
/// Unknown types parse fine and are skipped by the renderer.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Component {
    #[serde(rename = "type", default)]
    pub kind: u8,
    #[serde(default)]
    pub content: Option<String>,
    #[serde(default)]
    pub accent_color: Option<u64>,
    #[serde(default)]
    pub spoiler: bool,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub components: Vec<Component>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub accessory: Option<Box<Component>>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub media: Option<UnfurledMedia>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub items: Vec<MediaGalleryItem>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub file: Option<UnfurledMedia>,
    #[serde(default)]
    pub divider: Option<bool>,
    #[serde(default)]
    pub spacing: Option<u8>,
    #[serde(default)]
    pub label: Option<String>,
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub style: Option<u8>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub emoji: Option<Emoji>,
    #[serde(default)]
    pub disabled: bool,
    /// The id a button press or a select pick posts back. Absent for a link button.
    #[serde(default, deserialize_with = "lenient::opt")]
    pub custom_id: Option<String>,
    /// The text a select shows when nothing is picked.
    #[serde(default, deserialize_with = "lenient::opt")]
    pub placeholder: Option<String>,
    /// How many options a select requires and allows.
    #[serde(default, deserialize_with = "lenient::opt")]
    pub min_values: Option<u8>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub max_values: Option<u8>,
    /// The choices a string select offers. The user, role, mentionable and channel kinds
    /// carry none: Discord resolves those from the guild.
    #[serde(default, deserialize_with = "lenient::vec")]
    pub options: Vec<SelectOption>,
}
/// One choice of a string select.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SelectOption {
    #[serde(default)]
    pub label: String,
    #[serde(default)]
    pub value: String,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub description: Option<String>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub emoji: Option<Emoji>,
    #[serde(default)]
    pub default: bool,
}
/// Poll data carried by a message. Missing results are distinct from null and zero.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct PollMedia {
    #[serde(default)]
    pub text: Option<String>,
    #[serde(default)]
    pub emoji: Option<Emoji>,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PollAnswer {
    pub answer_id: u64,
    #[serde(default)]
    pub poll_media: PollMedia,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PollAnswerCount {
    pub id: u64,
    pub count: u64,
    #[serde(default)]
    pub me_voted: bool,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PollResults {
    #[serde(default)]
    pub is_finalized: bool,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub answer_counts: Vec<PollAnswerCount>,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Poll {
    #[serde(default)]
    pub question: PollMedia,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub answers: Vec<PollAnswer>,
    #[serde(default)]
    pub expiry: Option<String>,
    #[serde(default)]
    pub allow_multiselect: bool,
    /// Discord's only layout so far is `DEFAULT` (1).
    #[serde(default = "default_poll_layout")]
    pub layout_type: u64,
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub results: Option<Option<PollResults>>,
}
fn default_poll_layout() -> u64 {
    1
}
impl Poll {
    pub fn merge_snapshot(&mut self, mut incoming: Self) {
        if incoming.results.is_none() {
            incoming.results = self.results.take();
        }
        *self = incoming;
    }
}
/// The forwarded copy inside `message_snapshots[].message`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct SnapshotMessage {
    #[serde(default)]
    pub poll: Option<Poll>,
    #[serde(default)]
    pub content: String,
    #[serde(default)]
    pub timestamp: Option<String>,
    #[serde(default)]
    pub edited_timestamp: Option<String>,
    #[serde(rename = "type", default)]
    pub kind: MessageType,
    #[serde(default)]
    pub flags: u64,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub mentions: Vec<User>,
    #[serde(default)]
    pub mention_roles: Vec<Snowflake>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub attachments: Vec<Attachment>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub embeds: Vec<Embed>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub sticker_items: Vec<StickerItem>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub components: Vec<Component>,
}
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct MessageSnapshot {
    #[serde(default)]
    pub message: SnapshotMessage,
}
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Message {
    #[serde(default)]
    pub poll: Option<Poll>,
    pub id: Snowflake,
    pub channel_id: Snowflake,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub application_id: Option<Snowflake>,
    #[serde(default)]
    pub webhook_id: Option<Snowflake>,
    pub author: User,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub member: Option<PartialMember>,
    #[serde(default)]
    pub content: String,
    pub timestamp: String,
    #[serde(default)]
    pub edited_timestamp: Option<String>,
    #[serde(rename = "type", default)]
    pub kind: MessageType,
    #[serde(default)]
    pub flags: u64,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub mentions: Vec<User>,
    #[serde(default)]
    pub mention_roles: Vec<Snowflake>,
    #[serde(default)]
    pub mention_everyone: bool,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub attachments: Vec<Attachment>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub embeds: Vec<Embed>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub reactions: Vec<Reaction>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub message_reference: Option<MessageReference>,
    /// Missing = unknown, `null` = the referenced message was deleted.
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub referenced_message: Option<Option<Box<Message>>>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub message_snapshots: Vec<MessageSnapshot>,
    #[serde(default)]
    pub nonce: Option<serde_json::Value>,
    #[serde(default)]
    pub pinned: bool,
    /// The body is meant to be spoken. Discord's `/tts` command sets it.
    #[serde(default)]
    pub tts: bool,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub sticker_items: Vec<StickerItem>,
    #[serde(default, deserialize_with = "lenient::vec")]
    pub components: Vec<Component>,
}
/// Distinguishes a missing field from an explicitly null field.
pub mod double_option {
    use serde::{Deserialize, Deserializer, Serialize, Serializer};
    pub fn deserialize<'de, D, T>(deserializer: D) -> Result<Option<Option<T>>, D::Error>
    where
        D: Deserializer<'de>,
        T: Deserialize<'de>,
    {
        Option::<T>::deserialize(deserializer).map(Some)
    }
    pub fn serialize<S, T>(value: &Option<Option<T>>, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
        T: Serialize,
    {
        value.serialize(serializer)
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MessageUpdate {
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub poll: Option<Option<Poll>>,
    pub id: Snowflake,
    pub channel_id: Snowflake,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub application_id: Option<Snowflake>,
    #[serde(default)]
    pub webhook_id: Option<Snowflake>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub author: Option<User>,
    #[serde(default, deserialize_with = "lenient::opt")]
    pub member: Option<PartialMember>,
    #[serde(default)]
    pub content: Option<String>,
    #[serde(default)]
    pub timestamp: Option<String>,
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub edited_timestamp: Option<Option<String>>,
    #[serde(rename = "type", default)]
    pub kind: Option<MessageType>,
    #[serde(default)]
    pub flags: Option<u64>,
    #[serde(default, deserialize_with = "lenient::opt_vec")]
    pub mentions: Option<Vec<User>>,
    #[serde(default)]
    pub mention_roles: Option<Vec<Snowflake>>,
    #[serde(default)]
    pub mention_everyone: Option<bool>,
    #[serde(default, deserialize_with = "lenient::opt_vec")]
    pub attachments: Option<Vec<Attachment>>,
    #[serde(default, deserialize_with = "lenient::opt_vec")]
    pub embeds: Option<Vec<Embed>>,
    #[serde(default, deserialize_with = "lenient::opt_vec")]
    pub reactions: Option<Vec<Reaction>>,
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub message_reference: Option<Option<MessageReference>>,
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub referenced_message: Option<Option<Box<Message>>>,
    #[serde(default, deserialize_with = "lenient::opt_vec")]
    pub message_snapshots: Option<Vec<MessageSnapshot>>,
    #[serde(
        default,
        with = "double_option",
        skip_serializing_if = "Option::is_none"
    )]
    pub nonce: Option<Option<serde_json::Value>>,
    #[serde(default)]
    pub pinned: Option<bool>,
    #[serde(default, deserialize_with = "lenient::opt_vec")]
    pub sticker_items: Option<Vec<StickerItem>>,
    #[serde(default, deserialize_with = "lenient::opt_vec")]
    pub components: Option<Vec<Component>>,
}
impl Message {
    /// Merges the fields present in a (possibly partial) MESSAGE_UPDATE.
    pub fn apply_update(&mut self, u: MessageUpdate) {
        macro_rules! set {
            ($($field:ident),*) => { $(if let Some(v) = u.$field { self.$field = v; })* };
        }
        set!(
            author,
            content,
            timestamp,
            edited_timestamp,
            kind,
            flags,
            mentions,
            mention_roles,
            mention_everyone,
            attachments,
            embeds,
            reactions,
            message_reference,
            message_snapshots,
            nonce,
            pinned,
            sticker_items,
            components
        );
        if let Some(poll) = u.poll {
            match (self.poll.as_mut(), poll) {
                (Some(current), Some(incoming)) => current.merge_snapshot(incoming),
                (_, incoming) => self.poll = incoming,
            }
        }
        if u.application_id.is_some() {
            self.application_id = u.application_id;
        }
        if u.webhook_id.is_some() {
            self.webhook_id = u.webhook_id;
        }
        if u.member.is_some() {
            self.member = u.member;
        }
        if u.guild_id.is_some() {
            self.guild_id = u.guild_id;
        }
        if let Some(referenced) = u.referenced_message {
            self.referenced_message = Some(referenced);
        }
    }
    pub fn has_flag(&self, flag: u64) -> bool {
        self.flags & flag != 0
    }
    pub fn add_reaction(&mut self, emoji: &Emoji, burst: bool, me: bool) {
        let index = match self.reactions.iter().position(|r| r.emoji.same(emoji)) {
            Some(index) => index,
            None => {
                self.reactions.push(Reaction {
                    emoji: emoji.clone(),
                    count_details: Some(ReactionCountDetails::default()),
                    ..Default::default()
                });
                self.reactions.len() - 1
            }
        };
        let reaction = &mut self.reactions[index];
        let mut details = reaction.details();
        if burst {
            details.burst += 1;
            reaction.me_burst |= me;
        } else {
            details.normal += 1;
            reaction.me |= me;
        }
        reaction.count = details.normal + details.burst;
        reaction.count_details = Some(details);
    }
    pub fn remove_reaction(&mut self, emoji: &Emoji, burst: bool, me: bool) {
        let Some(index) = self.reactions.iter().position(|r| r.emoji.same(emoji)) else {
            return;
        };
        let reaction = &mut self.reactions[index];
        let mut details = reaction.details();
        if burst {
            details.burst = details.burst.saturating_sub(1);
            if me {
                reaction.me_burst = false;
            }
        } else {
            details.normal = details.normal.saturating_sub(1);
            if me {
                reaction.me = false;
            }
        }
        reaction.count = details.normal + details.burst;
        reaction.count_details = Some(details);
        if reaction.count == 0 {
            self.reactions.remove(index);
        }
    }
    pub fn remove_reaction_emoji(&mut self, emoji: &Emoji) {
        self.reactions.retain(|r| !r.emoji.same(emoji));
    }
}
impl MessageUpdate {
    /// A full message when the update carries everything a create would.
    pub fn into_message(self) -> Option<Message> {
        let author = self.author.clone()?;
        let timestamp = self.timestamp.clone()?;
        let mut message = Message {
            poll: None,
            id: self.id,
            channel_id: self.channel_id,
            guild_id: None,
            application_id: None,
            webhook_id: None,
            author,
            member: None,
            content: String::new(),
            timestamp,
            edited_timestamp: None,
            kind: MessageType::Default,
            flags: 0,
            mentions: vec![],
            mention_roles: vec![],
            mention_everyone: false,
            attachments: vec![],
            embeds: vec![],
            reactions: vec![],
            message_reference: None,
            referenced_message: None,
            message_snapshots: vec![],
            nonce: None,
            pinned: false,
            tts: false,
            sticker_items: vec![],
            components: vec![],
        };
        message.apply_update(self);
        Some(message)
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GatewayPayload {
    pub op: u8,
    #[serde(default)]
    pub d: serde_json::Value,
    #[serde(default)]
    pub s: Option<u64>,
    #[serde(default)]
    pub t: Option<String>,
}
#[derive(Debug, Clone, Deserialize)]
pub struct ReactionEvent {
    #[serde(default)]
    pub user_id: Option<Snowflake>,
    pub channel_id: Snowflake,
    pub message_id: Snowflake,
    #[serde(default)]
    pub guild_id: Option<Snowflake>,
    #[serde(default)]
    pub emoji: Emoji,
    #[serde(default)]
    pub burst: bool,
    #[serde(rename = "type", default)]
    pub kind: u8,
}
impl ReactionEvent {
    pub fn is_burst(&self) -> bool {
        self.burst || self.kind == 1
    }
}
#[derive(Debug, Clone)]
pub enum GatewayEvent {
    MessageCreate(Box<Message>),
    MessageUpdate(Box<MessageUpdate>),
    MessageDelete {
        id: Snowflake,
        channel_id: Snowflake,
        guild_id: Option<Snowflake>,
    },
    MessageDeleteBulk {
        ids: Vec<Snowflake>,
        channel_id: Snowflake,
    },
    PollVote {
        channel_id: Snowflake,
        message_id: Snowflake,
    },
    ReactionAdd(ReactionEvent),
    ReactionRemove(ReactionEvent),
    ReactionRemoveAll {
        channel_id: Snowflake,
        message_id: Snowflake,
    },
    ReactionRemoveEmoji {
        channel_id: Snowflake,
        message_id: Snowflake,
        emoji: Emoji,
    },
    Unknown {
        t: String,
    },
}
impl GatewayEvent {
    pub fn from_dispatch(t: &str, d: serde_json::Value) -> Result<Self, serde_json::Error> {
        #[derive(Deserialize)]
        struct Target {
            channel_id: Snowflake,
            message_id: Snowflake,
            #[serde(default)]
            emoji: Emoji,
        }
        match t {
            "MESSAGE_CREATE" => serde_json::from_value(d).map(|m| Self::MessageCreate(Box::new(m))),
            "MESSAGE_UPDATE" => serde_json::from_value(d).map(|m| Self::MessageUpdate(Box::new(m))),
            "MESSAGE_DELETE" => {
                #[derive(Deserialize)]
                struct Delete {
                    id: Snowflake,
                    channel_id: Snowflake,
                    guild_id: Option<Snowflake>,
                }
                let v: Delete = serde_json::from_value(d)?;
                Ok(Self::MessageDelete {
                    id: v.id,
                    channel_id: v.channel_id,
                    guild_id: v.guild_id,
                })
            }
            "MESSAGE_DELETE_BULK" => {
                #[derive(Deserialize)]
                struct Bulk {
                    ids: Vec<Snowflake>,
                    channel_id: Snowflake,
                }
                let v: Bulk = serde_json::from_value(d)?;
                Ok(Self::MessageDeleteBulk {
                    ids: v.ids,
                    channel_id: v.channel_id,
                })
            }
            "MESSAGE_POLL_VOTE_ADD" | "MESSAGE_POLL_VOTE_REMOVE" => {
                let v: Target = serde_json::from_value(d)?;
                Ok(Self::PollVote {
                    channel_id: v.channel_id,
                    message_id: v.message_id,
                })
            }
            "MESSAGE_REACTION_ADD" => serde_json::from_value(d).map(Self::ReactionAdd),
            "MESSAGE_REACTION_REMOVE" => serde_json::from_value(d).map(Self::ReactionRemove),
            "MESSAGE_REACTION_REMOVE_ALL" => {
                let v: Target = serde_json::from_value(d)?;
                Ok(Self::ReactionRemoveAll {
                    channel_id: v.channel_id,
                    message_id: v.message_id,
                })
            }
            "MESSAGE_REACTION_REMOVE_EMOJI" => {
                let v: Target = serde_json::from_value(d)?;
                Ok(Self::ReactionRemoveEmoji {
                    channel_id: v.channel_id,
                    message_id: v.message_id,
                    emoji: v.emoji,
                })
            }
            _ => Ok(Self::Unknown { t: t.to_owned() }),
        }
    }
    /// The channel a message event belongs to.
    pub fn channel_id(&self) -> Option<Snowflake> {
        Some(match self {
            Self::MessageCreate(m) => m.channel_id,
            Self::MessageUpdate(m) => m.channel_id,
            Self::MessageDelete { channel_id, .. }
            | Self::MessageDeleteBulk { channel_id, .. }
            | Self::PollVote { channel_id, .. }
            | Self::ReactionRemoveAll { channel_id, .. }
            | Self::ReactionRemoveEmoji { channel_id, .. } => *channel_id,
            Self::ReactionAdd(r) | Self::ReactionRemove(r) => r.channel_id,
            Self::Unknown { .. } => return None,
        })
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn enums_and_snowflakes() {
        let c: ChannelType = serde_json::from_str("99").unwrap();
        assert_eq!(c, ChannelType::Unknown(99));
        assert_eq!(serde_json::to_string(&c).unwrap(), "99");
        for s in ["\"123\"", "123"] {
            assert_eq!(
                serde_json::from_str::<Snowflake>(s).unwrap(),
                Snowflake(123)
            );
        }
        assert_eq!(serde_json::to_string(&Snowflake(123)).unwrap(), "\"123\"");
        assert_eq!(
            Snowflake(175928847299117063).timestamp_ms(),
            1_462_015_105_796
        );
    }
    #[test]
    fn update_and_unknown() {
        let a: MessageUpdate =
            serde_json::from_str(r#"{"id":"1","channel_id":"2","edited_timestamp":null}"#).unwrap();
        assert_eq!(a.edited_timestamp, Some(None));
        let b: MessageUpdate = serde_json::from_str(r#"{"id":"1","channel_id":"2"}"#).unwrap();
        assert_eq!(b.edited_timestamp, None);
        assert!(matches!(
            GatewayEvent::from_dispatch("NEW_EVENT", serde_json::Value::Null).unwrap(),
            GatewayEvent::Unknown { .. }
        ));
    }
    #[test]
    fn sparse_poll_does_not_drop_message() {
        let m: Message = serde_json::from_str(r#"{"id":"1","channel_id":"2","author":{"id":"3","username":"a"},"content":"","timestamp":"2024-01-01T00:00:00Z","poll":{"question":{"text":"Lunch?"},"answers":[{"answer_id":1},{"answer_id":2,"poll_media":{"text":"Pizza"}}],"expiry":null,"results":{"answer_counts":[{"id":2,"count":3}]}}}"#).unwrap();
        let poll = m.poll.unwrap();
        assert!(!poll.allow_multiselect);
        assert_eq!(poll.layout_type, 1);
        assert_eq!(poll.answers.len(), 2);
        assert_eq!(poll.answers[1].poll_media.text.as_deref(), Some("Pizza"));
        let results = poll.results.unwrap().unwrap();
        assert!(!results.is_finalized);
        assert!(!results.answer_counts[0].me_voted);
    }
    #[test]
    fn realistic_message() {
        let m: Message = serde_json::from_str(r#"{"id":"1","channel_id":"2","author":{"id":"3","username":"a","extra":true},"content":"reply","timestamp":"2024-01-01T00:00:00Z","type":19,"extra":42,"message_reference":{"message_id":"4"},"referenced_message":{"id":"4","channel_id":"2","author":{"id":"3","username":"a"},"timestamp":"2024-01-01T00:00:00Z"},"attachments":[{"id":"5","filename":"a.png","size":42,"url":"https://example.com/a","proxy_url":"https://example.com/p"}],"reactions":[{"count":1,"me":true,"emoji":{"id":null,"name":"👍"}}]}"#).unwrap();
        assert_eq!(m.kind, MessageType::Reply);
        assert_eq!(m.attachments.len(), 1);
        assert_eq!(m.reactions.len(), 1);
        assert!(matches!(m.referenced_message, Some(Some(_))));
    }

    fn fixture(name: &str) -> serde_json::Value {
        let text = match name {
            "image" => include_str!("../tests/fixtures/image_attachment.json"),
            "link_update" => include_str!("../tests/fixtures/link_embed_update.json"),
            "tenor" => include_str!("../tests/fixtures/tenor_gifv.json"),
            "youtube" => include_str!("../tests/fixtures/youtube_embed.json"),
            "sticker" => include_str!("../tests/fixtures/sticker.json"),
            "reply" => include_str!("../tests/fixtures/reply.json"),
            "forward" => include_str!("../tests/fixtures/forward.json"),
            "components" => include_str!("../tests/fixtures/components_v2.json"),
            _ => unreachable!(),
        };
        serde_json::from_str(text).unwrap()
    }
    #[test]
    fn image_attachment_fixture() {
        let m: Message = serde_json::from_value(fixture("image")).unwrap();
        // The malformed attachment is skipped, the rest survive.
        assert_eq!(m.attachments.len(), 3);
        let photo = &m.attachments[0];
        assert_eq!((photo.width, photo.height), (Some(1600), Some(900)));
        assert_eq!(photo.content_type.as_deref(), Some("image/png"));
        assert!(!photo.is_spoiler());
        let gif = &m.attachments[1];
        assert!(gif.is_spoiler() && gif.has_flag(attachment_flags::IS_ANIMATED));
        assert_eq!(m.attachments[2].duration_secs, Some(4.32));
        assert_eq!(m.member.as_ref().unwrap().nick.as_deref(), Some("Ali"));
        assert_eq!(
            m.reactions[0].details(),
            ReactionCountDetails {
                normal: 2,
                burst: 1
            }
        );
        assert_eq!(m.reactions[1].details().normal, 1);
        assert!(m.reactions[1].emoji.animated);
        assert_eq!(m.referenced_message, None);
    }
    #[test]
    fn link_embed_arrives_in_update() {
        let mut m: Message = serde_json::from_value(fixture("image")).unwrap();
        m.id = Snowflake(1300000000000000010);
        m.content = "https://example.com/post".into();
        let before = m.clone();
        let GatewayEvent::MessageUpdate(update) =
            GatewayEvent::from_dispatch("MESSAGE_UPDATE", fixture("link_update")).unwrap()
        else {
            panic!("expected update")
        };
        assert!(update.clone().into_message().is_none());
        m.apply_update(*update);
        assert_eq!(m.content, before.content);
        assert_eq!(m.attachments, before.attachments);
        let e = &m.embeds[0];
        assert_eq!(e.kind.as_deref(), Some("article"));
        assert_eq!(e.color, Some(5793266));
        assert_eq!(e.fields.len(), 2);
        assert!(e.fields[0].inline);
        assert!(
            e.thumbnail
                .as_ref()
                .unwrap()
                .proxy_url
                .as_ref()
                .unwrap()
                .contains("images-ext-1")
        );
        assert_eq!(e.footer.as_ref().unwrap().text, "example.com");
    }
    #[test]
    fn gifv_youtube_and_stickers() {
        let tenor: Message = serde_json::from_value(fixture("tenor")).unwrap();
        let e = &tenor.embeds[0];
        assert_eq!(e.kind.as_deref(), Some("gifv"));
        assert!(e.video.as_ref().unwrap().url.ends_with(".mp4"));
        let yt: Message = serde_json::from_value(fixture("youtube")).unwrap();
        assert_eq!(
            yt.embeds[0].provider.as_ref().unwrap().name.as_deref(),
            Some("YouTube")
        );
        assert_eq!(yt.embeds[0].thumbnail.as_ref().unwrap().width, Some(1280));
        let s: Message = serde_json::from_value(fixture("sticker")).unwrap();
        let formats: Vec<_> = s.sticker_items.iter().map(|s| s.format_type).collect();
        assert_eq!(
            formats,
            [
                StickerFormat::Png,
                StickerFormat::Gif,
                StickerFormat::Lottie,
                StickerFormat::Unknown(9)
            ]
        );
    }
    #[test]
    fn guild_emoji_tokens_and_sticker_availability() {
        let emoji: GuildEmoji = serde_json::from_value(serde_json::json!({
            "id":"55","name":"blob","animated":true
        }))
        .unwrap();
        assert!(emoji.available, "missing `available` means usable");
        assert_eq!(emoji.token(), "<a:blob:55>");
        let static_emoji: GuildEmoji = serde_json::from_value(serde_json::json!({
            "id":"56","name":"wave","available":false
        }))
        .unwrap();
        assert!(!static_emoji.available);
        assert_eq!(static_emoji.token(), "<:wave:56>");
        let sticker: Sticker = serde_json::from_value(serde_json::json!({
            "id":"77","name":"Wave","description":"hi","tags":"wave","format_type":4,"guild_id":"5"
        }))
        .unwrap();
        assert_eq!(sticker.format_type, StickerFormat::Gif);
        assert_eq!(sticker.guild_id, Some(Snowflake(5)));
        assert!(sticker.available);
    }
    #[test]
    fn automod_rule_parses_full_and_minimal_payloads() {
        let full: AutoModRule = serde_json::from_value(serde_json::json!({
            "id":"1",
            "guild_id":"2",
            "name":"No spam",
            "creator_id":"3",
            "event_type":1,
            "trigger_type":1,
            "trigger_metadata":{
                "keyword_filter":["bad"],
                "regex_patterns":["^bad$"],
                "presets":[1,2],
                "allow_list":["ok"],
                "mention_total_limit":5
            },
            "actions":[
                {"type":1,"metadata":{"custom_message":"blocked"}},
                {"type":3,"metadata":{"duration_seconds":60}}
            ],
            "enabled":true,
            "exempt_roles":["4"],
            "exempt_channels":["5"]
        }))
        .unwrap();
        assert_eq!(full.id, Snowflake(1));
        assert_eq!(full.guild_id, Some(Snowflake(2)));
        assert_eq!(full.creator_id, Some(Snowflake(3)));
        assert_eq!((full.event_type, full.trigger_type), (1, 1));
        assert_eq!(full.trigger_metadata.keyword_filter, ["bad"]);
        assert_eq!(full.trigger_metadata.regex_patterns, ["^bad$"]);
        assert_eq!(full.trigger_metadata.presets, [1, 2]);
        assert_eq!(full.trigger_metadata.allow_list, ["ok"]);
        assert_eq!(full.trigger_metadata.mention_total_limit, Some(5));
        assert_eq!(full.actions[0].kind, 1);
        assert_eq!(
            full.actions[0]
                .metadata
                .as_ref()
                .unwrap()
                .custom_message
                .as_deref(),
            Some("blocked")
        );
        assert_eq!(
            full.actions[1].metadata.as_ref().unwrap().duration_seconds,
            Some(60)
        );
        assert!(full.enabled);
        assert_eq!(full.exempt_roles, [Snowflake(4)]);
        assert_eq!(full.exempt_channels, [Snowflake(5)]);
        // `kind` is written back as the wire field `type`.
        let wire = serde_json::to_value(&full).unwrap();
        assert_eq!(wire["actions"][0]["type"], 1);
        assert_eq!(wire["actions"][1]["metadata"]["duration_seconds"], 60);
        let minimal: AutoModRule = serde_json::from_value(serde_json::json!({
            "id":"1","name":"Bare","event_type":2,"trigger_type":3,"enabled":false
        }))
        .unwrap();
        assert_eq!(minimal.name, "Bare");
        assert_eq!(minimal.guild_id, None);
        assert_eq!(minimal.creator_id, None);
        assert_eq!(minimal.trigger_metadata, AutoModTriggerMetadata::default());
        assert!(minimal.actions.is_empty());
        assert!(minimal.exempt_roles.is_empty());
        assert!(minimal.exempt_channels.is_empty());
        assert!(!minimal.enabled);
    }

    #[test]
    fn soundboard_sound_parses_full_and_minimal_payloads() {
        let full: SoundboardSound = serde_json::from_value(serde_json::json!({
            "id":"1",
            "guild_id":"2",
            "name":"Airhorn",
            "volume":0.5,
            "emoji_id":"3",
            "emoji_name":"📣",
            "available":true,
            "user_id":"4"
        }))
        .unwrap();
        assert_eq!(full.id, Snowflake(1));
        assert_eq!(full.guild_id, Some(Snowflake(2)));
        assert_eq!(full.name, "Airhorn");
        assert_eq!(full.volume, Some(0.5));
        assert_eq!(full.emoji_id, Some(Snowflake(3)));
        assert_eq!(full.emoji_name.as_deref(), Some("📣"));
        assert!(full.available);
        assert_eq!(full.user_id, Some(Snowflake(4)));
        let minimal: SoundboardSound =
            serde_json::from_value(serde_json::json!({"id":"1","name":"Bare"})).unwrap();
        assert_eq!(minimal.id, Snowflake(1));
        assert_eq!(minimal.name, "Bare");
        assert_eq!(minimal.guild_id, None);
        assert_eq!(minimal.volume, None);
        assert_eq!(minimal.emoji_id, None);
        assert_eq!(minimal.emoji_name, None);
        assert!(!minimal.available);
        assert_eq!(minimal.user_id, None);
    }

    #[test]
    fn scheduled_event_parses_full_and_minimal_payloads() {
        let full: ScheduledEvent = serde_json::from_value(serde_json::json!({
            "id":"1",
            "guild_id":"2",
            "channel_id":"3",
            "creator_id":"4",
            "name":"Launch party",
            "description":"Bring snacks",
            "scheduled_start_time":"2026-05-01T18:00:00.000000+02:00",
            "scheduled_end_time":"2026-05-01T20:00:00Z",
            "privacy_level":2,
            "status":1,
            "entity_type":3,
            "entity_metadata":{"location":"The park"},
            "user_count":12,
            "image":"a1b2c3"
        }))
        .unwrap();
        assert_eq!(full.id, Snowflake(1));
        assert_eq!(full.guild_id, Some(Snowflake(2)));
        assert_eq!(full.channel_id, Some(Snowflake(3)));
        assert_eq!(full.creator_id, Some(Snowflake(4)));
        assert_eq!(full.name, "Launch party");
        assert_eq!(full.description.as_deref(), Some("Bring snacks"));
        assert_eq!(
            full.scheduled_start_time.as_deref(),
            Some("2026-05-01T18:00:00.000000+02:00")
        );
        assert_eq!(
            full.scheduled_end_time.as_deref(),
            Some("2026-05-01T20:00:00Z")
        );
        assert_eq!(
            (full.privacy_level, full.status, full.entity_type),
            (2, 1, 3)
        );
        assert_eq!(
            full.entity_metadata,
            Some(ScheduledEventMetadata {
                location: Some("The park".into())
            })
        );
        assert_eq!(full.user_count, Some(12));
        assert_eq!(full.image.as_deref(), Some("a1b2c3"));
        let minimal: ScheduledEvent = serde_json::from_value(serde_json::json!({
            "id":"1","name":"Bare","privacy_level":2,"status":1,"entity_type":2
        }))
        .unwrap();
        assert_eq!(minimal.id, Snowflake(1));
        assert_eq!(minimal.name, "Bare");
        assert_eq!(minimal.guild_id, None);
        assert_eq!(minimal.channel_id, None);
        assert_eq!(minimal.creator_id, None);
        assert_eq!(minimal.description, None);
        assert_eq!(minimal.scheduled_start_time, None);
        assert_eq!(minimal.scheduled_end_time, None);
        assert_eq!(minimal.entity_metadata, None);
        assert_eq!(minimal.user_count, None);
        assert_eq!(minimal.image, None);
    }

    #[test]
    fn welcome_screen_parses_full_and_minimal_payloads() {
        let full: WelcomeScreen = serde_json::from_value(serde_json::json!({
            "guild_id":"2",
            "description":"Start here",
            "welcome_channels":[
                {"channel_id":"3","description":"Read the rules","emoji_id":"4","emoji_name":"wave"},
                {"channel_id":"5","description":"Say hi"}
            ]
        }))
        .unwrap();
        assert_eq!(full.guild_id, Some(Snowflake(2)));
        assert_eq!(full.description.as_deref(), Some("Start here"));
        assert_eq!(
            full.welcome_channels,
            vec![
                WelcomeChannel {
                    channel_id: Snowflake(3),
                    description: "Read the rules".into(),
                    emoji_id: Some(Snowflake(4)),
                    emoji_name: Some("wave".into()),
                },
                WelcomeChannel {
                    channel_id: Snowflake(5),
                    description: "Say hi".into(),
                    emoji_id: None,
                    emoji_name: None,
                },
            ]
        );
        let minimal: WelcomeScreen =
            serde_json::from_value(serde_json::json!({"guild_id":"2"})).unwrap();
        assert_eq!(minimal.guild_id, Some(Snowflake(2)));
        assert_eq!(minimal.description, None);
        assert!(minimal.welcome_channels.is_empty());
    }

    #[test]
    fn stage_instance_parses_full_and_minimal_payloads() {
        let full: StageInstance = serde_json::from_value(serde_json::json!({
            "id":"1",
            "guild_id":"2",
            "channel_id":"3",
            "topic":"Launch party",
            "privacy_level":2,
            "discoverable_disabled":true,
            "guild_scheduled_event_id":"4"
        }))
        .unwrap();
        assert_eq!(full.id, Snowflake(1));
        assert_eq!(full.guild_id, Some(Snowflake(2)));
        assert_eq!(full.channel_id, Some(Snowflake(3)));
        assert_eq!(full.topic, "Launch party");
        assert_eq!(full.privacy_level, 2);
        assert!(full.discoverable_disabled);
        assert_eq!(full.guild_scheduled_event_id, Some(Snowflake(4)));
        let minimal: StageInstance =
            serde_json::from_value(serde_json::json!({"id":"1","topic":"Bare"})).unwrap();
        assert_eq!(minimal.id, Snowflake(1));
        assert_eq!(minimal.topic, "Bare");
        assert_eq!(minimal.guild_id, None);
        assert_eq!(minimal.channel_id, None);
        assert_eq!(minimal.privacy_level, 0);
        assert!(!minimal.discoverable_disabled);
        assert_eq!(minimal.guild_scheduled_event_id, None);
    }

    #[test]
    fn reply_states_and_forward() {
        let reply: Message = serde_json::from_value(fixture("reply")).unwrap();
        assert_eq!(
            reply.message_reference.as_ref().unwrap().kind,
            reference_kind::DEFAULT
        );
        assert!(matches!(reply.referenced_message, Some(Some(_))));
        assert_eq!(
            reply.mentions[0].member.as_ref().unwrap().nick.as_deref(),
            Some("Ali")
        );
        let mut deleted = fixture("reply");
        deleted["referenced_message"] = serde_json::Value::Null;
        let deleted: Message = serde_json::from_value(deleted).unwrap();
        assert_eq!(deleted.referenced_message, Some(None));
        let forward: Message = serde_json::from_value(fixture("forward")).unwrap();
        assert_eq!(
            forward.message_reference.as_ref().unwrap().kind,
            reference_kind::FORWARD
        );
        assert!(forward.has_flag(message_flags::HAS_SNAPSHOT));
        let snapshot = &forward.message_snapshots[0].message;
        assert_eq!(snapshot.content, "forwarded text");
        assert_eq!(snapshot.attachments[0].width, Some(800));
    }
    #[test]
    fn components_v2_tree() {
        let m: Message = serde_json::from_value(fixture("components")).unwrap();
        assert!(m.has_flag(message_flags::IS_COMPONENTS_V2));
        let container = &m.components[0];
        assert_eq!(container.kind, 17);
        assert_eq!(container.accent_color, Some(5793266));
        let kinds: Vec<u8> = container.components.iter().map(|c| c.kind).collect();
        assert_eq!(kinds, [10, 9, 14, 12, 13, 99, 1]);
        assert_eq!(container.components[1].accessory.as_ref().unwrap().kind, 11);
        assert!(container.components[3].items[1].spoiler);
        assert_eq!(
            container.components[4].file.as_ref().unwrap().url,
            "attachment://report.pdf"
        );
    }
    #[test]
    fn reaction_events_update_counts() {
        let mut m: Message = serde_json::from_value(fixture("image")).unwrap();
        let thumbs = Emoji {
            id: None,
            name: Some("👍".into()),
            animated: false,
        };
        let add = |burst: bool| {
            GatewayEvent::from_dispatch(
                "MESSAGE_REACTION_ADD",
                serde_json::json!({"user_id":"9","channel_id":"1","message_id":"2","emoji":{"id":null,"name":"🔥"},"burst":burst,"type":u8::from(burst)}),
            )
            .unwrap()
        };
        let GatewayEvent::ReactionAdd(event) = add(false) else {
            panic!()
        };
        assert!(!event.is_burst());
        m.add_reaction(&event.emoji, false, true);
        assert_eq!(m.reactions.len(), 3);
        assert!(m.reactions[2].me);
        m.add_reaction(&thumbs, true, false);
        assert_eq!(m.reactions[0].count, 4);
        assert_eq!(m.reactions[0].details().burst, 2);
        m.remove_reaction(&event.emoji, false, true);
        assert_eq!(m.reactions.len(), 2);
        m.remove_reaction(&thumbs, false, true);
        assert!(!m.reactions[0].me);
        assert_eq!(m.reactions[0].count, 3);
        let custom = Emoji {
            id: Some(Snowflake(1400000000000000001)),
            name: None,
            animated: false,
        };
        m.remove_reaction_emoji(&custom);
        assert_eq!(m.reactions.len(), 1);
        assert!(matches!(
            GatewayEvent::from_dispatch(
                "MESSAGE_REACTION_REMOVE_ALL",
                serde_json::json!({"channel_id":"1","message_id":"2"})
            )
            .unwrap(),
            GatewayEvent::ReactionRemoveAll { .. }
        ));
        let GatewayEvent::MessageDeleteBulk { ids, .. } = GatewayEvent::from_dispatch(
            "MESSAGE_DELETE_BULK",
            serde_json::json!({"ids":["1","2"],"channel_id":"3"}),
        )
        .unwrap() else {
            panic!()
        };
        assert_eq!(ids.len(), 2);
    }

    #[test]
    fn application_command_parses_full_and_minimal_payloads() {
        let full: ApplicationCommand = serde_json::from_value(serde_json::json!({
            "id":"1",
            "application_id":"2",
            "guild_id":"3",
            "name":"moderate",
            "description":"Moderate a member",
            "type":2,
            "options":[
                {
                    "name":"target",
                    "description":"Who to moderate",
                    "type":6,
                    "required":true,
                    "options":[
                        {
                            "name":"reason",
                            "description":"Why",
                            "type":3,
                            "choices":[
                                {"name":"Spam","value":"spam"},
                                {"name":"Count","value":3}
                            ]
                        }
                    ]
                }
            ],
            "integration_types":[0,1],
            "contexts":[0,1,2]
        }))
        .unwrap();
        assert_eq!(full.id, Snowflake(1));
        assert_eq!(full.application_id, Some(Snowflake(2)));
        assert_eq!(full.guild_id, Some(Snowflake(3)));
        assert_eq!(full.name, "moderate");
        assert_eq!(full.description, "Moderate a member");
        assert_eq!(full.kind, 2);
        assert_eq!(full.integration_types, [0, 1]);
        assert_eq!(full.contexts, [0, 1, 2]);
        let target = &full.options[0];
        assert_eq!(target.name, "target");
        assert_eq!(target.kind, 6);
        assert!(target.required);
        assert!(target.choices.is_empty());
        let reason = &target.options[0];
        assert_eq!(reason.kind, 3);
        assert!(!reason.required);
        assert!(reason.options.is_empty());
        assert_eq!(reason.choices[0].name, "Spam");
        assert_eq!(reason.choices[0].value, serde_json::json!("spam"));
        assert_eq!(reason.choices[1].value, serde_json::json!(3));
        // `kind` is written back as the wire field `type`.
        let wire = serde_json::to_value(&full).unwrap();
        assert_eq!(wire["type"], 2);
        assert_eq!(wire["options"][0]["type"], 6);
        assert_eq!(wire["options"][0]["options"][0]["type"], 3);
        let minimal: ApplicationCommand = serde_json::from_value(serde_json::json!({
            "id":"1","name":"ping","description":"Ping","type":1
        }))
        .unwrap();
        assert_eq!(minimal.id, Snowflake(1));
        assert_eq!(minimal.name, "ping");
        assert_eq!(minimal.description, "Ping");
        assert_eq!(minimal.kind, 1);
        assert_eq!(minimal.application_id, None);
        assert_eq!(minimal.guild_id, None);
        assert!(minimal.options.is_empty());
        assert!(minimal.integration_types.is_empty());
        assert!(minimal.contexts.is_empty());
    }
    #[test]
    fn followed_channel_parses_full_and_minimal_payloads() {
        let full: FollowedChannel = serde_json::from_str(
            r#"{"channel_id":"10","webhook_id":"20","guild_id":"5","extra":true}"#,
        )
        .unwrap();
        assert_eq!(full.channel_id, Snowflake(10));
        assert_eq!(full.webhook_id, Snowflake(20));
        let minimal: FollowedChannel =
            serde_json::from_str(r#"{"channel_id":"10","webhook_id":"20"}"#).unwrap();
        assert_eq!(minimal, full);
        assert_eq!(
            serde_json::to_string(&minimal).unwrap(),
            r#"{"channel_id":"10","webhook_id":"20"}"#
        );
    }

    #[test]
    fn a_forum_post_carries_its_applied_tags() {
        let post: Channel = serde_json::from_str(
            r#"{"id":"10","type":11,"name":"A post","guild_id":"5","parent_id":"7","applied_tags":["1","2"]}"#,
        )
        .unwrap();
        assert_eq!(post.applied_tags, vec![Snowflake(1), Snowflake(2)]);

        // A channel without the key, and a plain text channel, both read as untagged.
        let plain: Channel =
            serde_json::from_str(r#"{"id":"11","type":0,"name":"general","guild_id":"5"}"#)
                .unwrap();
        assert!(plain.applied_tags.is_empty());
    }
}

#[cfg(test)]
mod poll_regression_tests {
    use super::*;

    #[test]
    fn missing_results_preserve_counts_and_null_clears_them() {
        let json = r#"{"question":{"text":"Pick"},"answers":[{"answer_id":7,"poll_media":{"text":"A"}}],"expiry":null,"allow_multiselect":false,"layout_type":99,"results":{"is_finalized":false,"answer_counts":[{"id":7,"count":0,"me_voted":false}]}}"#;
        let mut poll: Poll = serde_json::from_str(json).unwrap();
        let mut missing = poll.clone();
        missing.results = None;
        poll.merge_snapshot(missing);
        assert_eq!(
            poll.results
                .as_ref()
                .unwrap()
                .as_ref()
                .unwrap()
                .answer_counts[0]
                .count,
            0
        );
        let mut cleared = poll.clone();
        cleared.results = Some(None);
        poll.merge_snapshot(cleared);
        assert_eq!(poll.results, Some(None));
        let decoded: Poll = serde_json::from_str(&serde_json::to_string(&poll).unwrap()).unwrap();
        assert_eq!(decoded.results, Some(None));
        assert_eq!(decoded.layout_type, 99);
    }
}
