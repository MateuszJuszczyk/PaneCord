//! Authenticated Discord REST client over an injected transport.
pub mod account_profile;
pub mod account_security;
pub mod captcha;
pub mod catalog;
pub mod connections;
pub mod emoji_frecency;
pub mod forum_posts;
pub mod game_catalog;
pub mod gif_favorites;
pub mod gif_search;
pub mod guild_folders;
pub mod guild_notifications;
pub mod guild_preview;
pub mod interactions;
pub mod invites;
pub mod navigation_admin;
pub mod poll_actions;
pub mod privacy_settings;
pub mod profile_extras;
pub mod prune;
pub mod reports;
pub mod restrictions;
pub mod screening;
pub mod thread_actions;
pub mod upload;
pub mod voice_regions;
pub mod voice_settings;
pub mod widget;

use pc_transport::{Http, HttpHeader, HttpRequest, HttpResponse};
use serde::de::DeserializeOwned;
use std::{
    collections::{HashMap, HashSet, VecDeque},
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::sync::Mutex;
use tokio::time::Instant;
use unicode_segmentation::UnicodeSegmentation;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("authentication rejected (HTTP {status}, code {code:?}): {message}")]
    AuthInvalid {
        status: u16,
        code: Option<i64>,
        message: String,
    },
    #[error("rate limited (HTTP {status}, code {code:?}): {message}")]
    RateLimited {
        status: u16,
        code: Option<i64>,
        message: String,
        retry_after_ms: u64,
        global: bool,
    },
    #[error("HTTP {status}, code {code:?}: {message}")]
    Http {
        status: u16,
        code: Option<i64>,
        message: String,
    },
    #[error("transport failed")]
    Transport,
    #[error("invalid response")]
    InvalidResponse,
    #[error("response exceeds the local size limit")]
    ResponseTooLarge,
    #[error("invalid or self-targeted user ID")]
    InvalidUserId,
    #[error("limit must be between 1 and 100")]
    InvalidLimit,
    #[error("search index unavailable; retry after {retry_after_ms} ms")]
    SearchIndexing { retry_after_ms: u64 },
    #[error("invalid search offset")]
    InvalidSearchOffset,
    #[error("request cancelled")]
    Cancelled,
    #[error("attachment count must be between 1 and 10")]
    InvalidAttachmentCount,
    #[error("invalid attachment filename")]
    InvalidAttachmentFilename,
    #[error("attachment exceeds local size limit")]
    AttachmentTooLarge,
    #[error("multipart body exceeds local size limit")]
    MultipartTooLarge,
    #[error("attachment content collides with multipart boundaries")]
    MultipartBoundaryCollision,
    #[error("invalid ID")]
    InvalidId,
    #[error("invalid invite code")]
    InvalidInviteCode,
    #[error("invalid group conversation")]
    InvalidGroupDm,
    #[error("invalid name")]
    InvalidName,
    #[error("invalid image data")]
    InvalidImage,
    #[error("invalid audio data")]
    InvalidAudio,
    #[error("invalid channel settings")]
    InvalidChannelSettings,
    #[error("invalid voice channel status")]
    InvalidVoiceStatus,
    #[error("invalid voice channel effect")]
    InvalidVoiceChannelEffect,
    #[error("invalid guild settings")]
    InvalidGuildSettings,
    #[error("invalid server folder layout")]
    InvalidFolderSettings,
    #[error("server folders changed elsewhere; refresh folders and try again")]
    FolderSettingsChanged,
    #[error("server folder settings are unavailable or unsupported")]
    UnsupportedFolderSettings,
    #[error("invalid messaging privacy settings")]
    InvalidPrivacySettings,
    #[error("messaging privacy changed elsewhere; refresh and try again")]
    PrivacySettingsChanged,
    #[error("messaging privacy settings are unavailable or unsupported")]
    UnsupportedPrivacySettings,
    #[error("voice idle timeout must be between 60 and 3600 seconds")]
    InvalidVoiceSettings,
    #[error("voice settings changed elsewhere; refresh and try again")]
    VoiceSettingsChanged,
    #[error("voice settings are unavailable or unsupported")]
    UnsupportedVoiceSettings,
    #[error("GIF favorites changed or Discord did not confirm the save")]
    GifFavoritesChanged,
    #[error("GIF favorite data is unsupported")]
    UnsupportedGifFavorites,
    #[error("invalid emoji frecency entry")]
    InvalidEmojiFrecency,
    #[error("emoji frecency changed elsewhere; refresh and try again")]
    EmojiFrecencyChanged,
    #[error("emoji frecency settings are unavailable or unsupported")]
    UnsupportedEmojiFrecency,
    #[error("this person is not accepting messages from you")]
    NotMessageable,
    #[error("opening direct messages too fast; wait {retry_after_ms} ms before opening another")]
    OpeningDmsTooFast { retry_after_ms: u64 },
    #[error("bulk delete needs between 2 and 100 distinct message ids")]
    InvalidBulkDelete,
    #[error("invalid nonce")]
    InvalidNonce,
    #[error("CAPTCHA required")]
    CaptchaRequired {
        sitekey: String,
        rqdata: Option<String>,
        rqtoken: Option<String>,
        session_id: Option<String>,
    },
    #[error("the invite does not point to a guild")]
    NotAGuildInvite,
    #[error("invalid ban timeout")]
    InvalidBanTimeout,
    #[error("invalid member timeout")]
    InvalidTimeout,
    #[error("invalid role color")]
    InvalidRoleColor,
    #[error("role position list must not be empty")]
    InvalidRolePositions,
    #[error("invalid profile")]
    InvalidProfile,
    #[error("bulk acknowledge needs between 1 and 1024 distinct channel ids")]
    InvalidBulkAck,
    #[error("invalid badge display settings")]
    InvalidBadgeSettings,
    #[error("invalid upload storage address")]
    InvalidUploadUrl,
    #[error("the upload storage host rejected the file")]
    UploadRejected,
}

/// Local safety limits; Discord may enforce lower limits for a particular request.
pub const MAX_ATTACHMENT_BYTES: usize = 8 * 1024 * 1024;
pub const MAX_MULTIPART_BYTES: usize = 10 * 1024 * 1024;
pub const MAX_ATTACHMENTS: usize = 10;
pub const MAX_ONBOARDING_PROMPTS: usize = 5;
pub const MAX_ONBOARDING_OPTIONS: usize = 15;
pub const MAX_ONBOARDING_DEFAULT_CHANNELS: usize = 7;
/// Discord's ceiling for an invite lifetime; `0` means the invite never expires.
pub const MAX_INVITE_AGE_SECONDS: u32 = 604_800;
/// Discord's ceiling for invite uses; `0` means unlimited uses.
pub const MAX_INVITE_USES: u32 = 100;
/// Discord's ceiling for one bulk delete; the floor is two, since a single message has its
/// own route.
pub const MAX_BULK_DELETE: usize = 100;
/// Discord usernames are 2 to 32 characters.
const MAX_USERNAME_CHARS: usize = 32;

/// Discord's ceiling for one bulk acknowledge. Requests are chunked well below it, because
/// the route is undocumented and a smaller body is the safer bet.
pub const MAX_BULK_ACK: usize = 1024;
/// How many read states go into one `ack-bulk` request.
pub const BULK_ACK_CHUNK: usize = 100;
/// Discord's page size for `members-search`; the route takes no other value.
pub const MEMBER_SEARCH_PAGE: usize = 100;
/// Discord's ceiling for the role filter on `members-search`.
pub const MAX_MEMBER_SEARCH_ROLES: usize = 100;

/// An already-loaded file. This client never reads attachment paths.
#[derive(Debug, Clone)]
pub struct UploadAttachment {
    pub filename: String,
    pub bytes: Vec<u8>,
    /// Voice-message duration in seconds (included only when sending a voice message).
    pub duration_secs: Option<f64>,
    /// Base64-encoded voice-message waveform samples (0–255 per bucket).
    pub waveform: Option<String>,
}

/// Discord's `SUPPRESS_NOTIFICATIONS` message flag, which the `@silent` prefix sets. A silent
/// message still mentions and still counts as unread; it only skips the push notification.
pub const SUPPRESS_NOTIFICATIONS: u32 = 1 << 12;

/// Discord's `IS_VOICE_MESSAGE` message flag (`1 << 13`).
pub const IS_VOICE_MESSAGE: u32 = pc_model::message_flags::IS_VOICE_MESSAGE as u32;

/// Combines silent and voice-message flags on a message body; omitted when zero.
pub(crate) fn apply_message_flags(body: &mut serde_json::Value, silent: bool, is_voice: bool) {
    let mut flags = 0u32;
    if silent {
        flags |= SUPPRESS_NOTIFICATIONS;
    }
    if is_voice {
        flags |= IS_VOICE_MESSAGE;
    }
    if flags != 0 {
        body["flags"] = serde_json::json!(flags);
    }
}

/// Adds finite non-negative `duration_secs` and non-empty `waveform` to an attachment JSON object.
pub(crate) fn apply_voice_attachment_fields(
    entry: &mut serde_json::Value,
    duration_secs: Option<f64>,
    waveform: Option<&str>,
) {
    if let Some(duration) = duration_secs.filter(|d| d.is_finite() && *d >= 0.0) {
        entry["duration_secs"] = serde_json::json!(duration);
    }
    if let Some(wave) = waveform.filter(|w| !w.is_empty()) {
        entry["waveform"] = serde_json::json!(wave);
    }
}

/// Marks a message for text-to-speech playback. Discord's `/tts` command sets it, and the
/// receiving clients speak the body instead of only drawing it.
fn apply_tts(body: &mut serde_json::Value, tts: bool) {
    if tts {
        body["tts"] = serde_json::json!(true);
    }
}

fn multipart_body(
    content: String,
    nonce: String,
    reply_to: Option<u64>,
    files: &[UploadAttachment],
    silent: bool,
    tts: bool,
) -> Result<(String, Vec<u8>), Error> {
    let is_voice = files
        .iter()
        .any(|f| f.duration_secs.is_some() || f.waveform.is_some());
    let mut payload = serde_json::json!({
        "content": content,
        "nonce": nonce,
        "enforce_nonce": true,
        "attachments": files.iter().enumerate().map(|(id, f)| {
            let mut entry = serde_json::json!({"id": id, "filename": f.filename});
            apply_voice_attachment_fields(&mut entry, f.duration_secs, f.waveform.as_deref());
            entry
        }).collect::<Vec<_>>(),
    });
    if let Some(id) = reply_to {
        payload["message_reference"] = serde_json::json!({"message_id":id.to_string()});
    }
    apply_message_flags(&mut payload, silent, is_voice);
    apply_tts(&mut payload, tts);
    multipart_with_payload(payload, files)
}

/// Wraps an already-built JSON payload and its files in one multipart body. The payload
/// must already carry the `attachments` array that names each file by index.
fn multipart_with_payload(
    payload: serde_json::Value,
    files: &[UploadAttachment],
) -> Result<(String, Vec<u8>), Error> {
    if files.is_empty() || files.len() > MAX_ATTACHMENTS {
        return Err(Error::InvalidAttachmentCount);
    }
    // Reject header delimiters, paths and control characters rather than escaping them.
    for file in files {
        if file.filename.is_empty()
            || file.filename.len() > 255
            || file
                .filename
                .chars()
                .any(|c| c.is_control() || matches!(c, '"' | '\\' | '/'))
        {
            return Err(Error::InvalidAttachmentFilename);
        }
        if file.bytes.len() > MAX_ATTACHMENT_BYTES {
            return Err(Error::AttachmentTooLarge);
        }
    }
    let payload = payload.to_string();
    if files
        .iter()
        .fold(0usize, |sum, f| sum.saturating_add(f.bytes.len()))
        .saturating_add(payload.len())
        > MAX_MULTIPART_BYTES
    {
        return Err(Error::MultipartTooLarge);
    }
    // A candidate absent from every part cannot be interpreted as a delimiter.
    let boundary = (0u64..16)
        .map(|n| format!("panecord-boundary-{n}"))
        .find(|candidate| {
            !payload.contains(candidate)
                && files.iter().all(|f| {
                    !f.filename.contains(candidate)
                        && !f
                            .bytes
                            .windows(candidate.len())
                            .any(|w| w == candidate.as_bytes())
                })
        })
        .ok_or(Error::MultipartBoundaryCollision)?;
    let mut body = Vec::new();
    fn append(body: &mut Vec<u8>, bytes: &[u8]) -> Result<(), Error> {
        if body.len().saturating_add(bytes.len()) > MAX_MULTIPART_BYTES {
            return Err(Error::MultipartTooLarge);
        }
        body.extend_from_slice(bytes);
        Ok(())
    }
    append(&mut body, format!("--{boundary}\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n{payload}\r\n").as_bytes())?;
    for (index, file) in files.iter().enumerate() {
        append(&mut body, format!("--{boundary}\r\nContent-Disposition: form-data; name=\"files[{index}]\"; filename=\"{}\"\r\nContent-Type: application/octet-stream\r\n\r\n", file.filename).as_bytes())?;
        append(&mut body, &file.bytes)?;
        append(&mut body, b"\r\n")?;
    }
    append(&mut body, format!("--{boundary}--\r\n").as_bytes())?;
    Ok((format!("multipart/form-data; boundary={boundary}"), body))
}

/// Search result ordering; `Relevance` is the documented default.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SearchSort {
    Relevance,
    Timestamp,
}

impl SearchSort {
    fn wire(self) -> &'static str {
        match self {
            Self::Relevance => "relevance",
            Self::Timestamp => "timestamp",
        }
    }
}

#[allow(clippy::derivable_impls)]
impl Default for SearchSort {
    fn default() -> Self {
        Self::Relevance
    }
}

/// Search result direction; `Descending` is the documented default.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SortOrder {
    Descending,
    Ascending,
}

impl SortOrder {
    fn wire(self) -> &'static str {
        match self {
            Self::Descending => "desc",
            Self::Ascending => "asc",
        }
    }
}

#[allow(clippy::derivable_impls)]
impl Default for SortOrder {
    fn default() -> Self {
        Self::Descending
    }
}

/// Search filters use resolved Discord IDs; name and date resolution belongs to the caller.
/// An absent field omits its parameter, so the server default applies.
#[derive(Debug, Default, Clone)]
pub struct SearchQuery {
    pub content: Option<String>,
    pub author_ids: Vec<u64>,
    pub channel_ids: Vec<u64>,
    pub has: Vec<String>,
    pub min_id: Option<u64>,
    pub max_id: Option<u64>,
    pub offset: u32,
    pub sort_by: Option<SearchSort>,
    pub sort_order: Option<SortOrder>,
    pub pinned: Option<bool>,
    /// A user id; zero is rejected.
    pub mention: Option<u64>,
    /// A URL fragment, not a full URL.
    pub link: Option<String>,
    /// One of `image`, `video`, `sound` or `article`.
    pub embed_type: Option<String>,
    pub attachment_filename: Option<String>,
    pub attachment_extension: Option<String>,
    pub include_nsfw: Option<bool>,
    /// Fuzziness, `0..=2`.
    pub slop: Option<u32>,
}

#[derive(Debug, serde::Deserialize)]
pub struct SearchResultsPage {
    pub total_results: u64,
    pub messages: Vec<Vec<SearchMessage>>,
}

#[derive(Debug, serde::Deserialize)]
pub struct SearchMessage {
    #[serde(flatten)]
    pub message: pc_model::Message,
    #[serde(default)]
    pub hit: bool,
}

/// One archived thread and its server-provided archive timestamp, if present.
#[derive(Debug, serde::Deserialize)]
pub struct ArchivedThread {
    #[serde(flatten)]
    pub channel: pc_model::Channel,
    #[serde(default)]
    pub thread_metadata: Option<ArchivedThreadMetadata>,
}

#[derive(Debug, serde::Deserialize)]
pub struct ArchivedThreadMetadata {
    #[serde(default)]
    pub archived: Option<bool>,
    #[serde(default)]
    pub archive_timestamp: Option<String>,
}

/// A single server page; `has_more` means potentially more, not completeness.
#[derive(Debug, serde::Deserialize)]
pub struct ArchivedThreadsPage {
    pub threads: Vec<ArchivedThread>,
    pub has_more: bool,
}

#[derive(serde::Deserialize)]
struct ListedThreadMember {
    id: pc_model::Snowflake,
    #[serde(flatten)]
    member: pc_model::ChannelThreadMember,
}

#[derive(serde::Deserialize)]
struct ArchivedThreadsResponse {
    #[serde(flatten)]
    page: ArchivedThreadsPage,
    #[serde(default, deserialize_with = "pc_model::lenient::vec")]
    members: Vec<ListedThreadMember>,
}

fn attach_listed_thread_members<'a>(
    threads: impl Iterator<Item = &'a mut pc_model::Channel>,
    members: Vec<ListedThreadMember>,
) {
    // A REST listing may send the signed-in account's memberships alongside the threads.
    let mut by_thread: HashMap<_, _> = members
        .into_iter()
        .map(|entry| (entry.id, entry.member))
        .collect();
    for thread in threads {
        if thread.member.is_none() {
            thread.member = by_thread.remove(&thread.id);
        }
    }
}

/// A resolved invite. Counts and inviter are optional because Discord omits them
/// for expired or partially visible invites.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct InviteInfo {
    pub code: String,
    #[serde(default)]
    pub guild: Option<InviteGuild>,
    #[serde(default)]
    pub channel: Option<InviteChannel>,
    #[serde(default)]
    pub inviter: Option<pc_model::User>,
    #[serde(default)]
    pub approximate_member_count: Option<u64>,
    #[serde(default)]
    pub approximate_presence_count: Option<u64>,
    #[serde(default)]
    pub expires_at: Option<String>,
}

#[derive(Debug, Clone, serde::Deserialize)]
pub struct InviteGuild {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub icon: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
}

#[derive(Debug, Clone, serde::Deserialize)]
pub struct InviteChannel {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(rename = "type", default)]
    pub kind: Option<u8>,
}

/// `POST /invites/{code}` returns the invite object, not a bare guild.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct JoinInviteResponse {
    #[serde(default)]
    pub guild: Option<InviteGuild>,
    #[serde(default)]
    pub channel: Option<InviteChannel>,
    #[serde(default)]
    pub new_member: Option<bool>,
}

/// One guild member as returned by member fetch/search/modify routes.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct GuildMember {
    #[serde(default)]
    pub nick: Option<String>,
    #[serde(default)]
    pub avatar: Option<String>,
    #[serde(default)]
    pub roles: Vec<pc_model::Snowflake>,
    #[serde(default)]
    pub joined_at: Option<String>,
    #[serde(default)]
    pub premium_since: Option<String>,
    #[serde(default)]
    pub communication_disabled_until: Option<String>,
    #[serde(default)]
    pub mute: Option<bool>,
    #[serde(default)]
    pub deaf: Option<bool>,
    /// Discord's member flags. Bit 1 is COMPLETED_ONBOARDING and bit 2 is
    /// BYPASSES_VERIFICATION; either means the member owes no screening form.
    #[serde(default)]
    pub flags: Option<u64>,
    #[serde(default)]
    pub user: Option<pc_model::User>,
}

/// The filters `POST /guilds/{guild}/members-search` accepts. An empty `query` means no
/// name filter, and an empty `role_ids` means no role filter; both are omitted from the body
/// rather than sent empty.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MemberSearchQuery {
    /// A username, a display name or a user id. Discord matches it as a prefix.
    pub query: String,
    /// Every listed role must be held. Discord ANDs them.
    pub role_ids: Vec<u64>,
    /// Only members who joined at or after this instant, in milliseconds since the epoch.
    pub joined_after_ms: Option<i64>,
    /// Discord's sort order, `1..=4`. `1` is the default.
    pub sort: u8,
    /// Pagination cursor: the last member of the previous page.
    pub after: Option<MemberSearchCursor>,
}

impl Default for MemberSearchQuery {
    fn default() -> Self {
        Self {
            query: String::new(),
            role_ids: Vec::new(),
            joined_after_ms: None,
            // Discord's own default; a derived `Default` would give 0, which the route rejects.
            sort: 1,
            after: None,
        }
    }
}

/// Where the next member-search page starts. Discord needs both halves, so they travel
/// together rather than as two independent options.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MemberSearchCursor {
    pub user_id: u64,
    /// The member's `joined_at`, in milliseconds since the epoch.
    pub joined_at_ms: i64,
}

/// One page of `POST /guilds/{guild}/members-search`.
#[derive(Debug, Clone)]
pub struct MemberSearchPage {
    pub members: Vec<GuildMember>,
    /// How many members match in total, not just on this page.
    pub total: u64,
    /// Where the next page starts, or `None` when this is the last one.
    pub next: Option<MemberSearchCursor>,
}

/// One guild role as returned by the role create/modify/position routes.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct GuildRole {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub color: u64,
    #[serde(default)]
    pub hoist: bool,
    #[serde(default)]
    pub position: i64,
    #[serde(default)]
    pub permissions: String,
    #[serde(default)]
    pub mentionable: bool,
    #[serde(default)]
    pub managed: bool,
}

/// One entry of `GET /guilds/{guild}/bans`.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct GuildBan {
    pub user: pc_model::User,
    #[serde(default)]
    pub reason: Option<String>,
}

/// One entry of `GET /guilds/{guild}/audit-logs`.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct AuditLogEntry {
    pub id: pc_model::Snowflake,
    pub action_type: u64,
    #[serde(default)]
    pub user_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub target_id: Option<String>,
    #[serde(default)]
    pub reason: Option<String>,
    #[serde(default, deserialize_with = "audit_log_changes")]
    pub changes: Vec<AuditLogChange>,
    #[serde(default)]
    pub options: Option<serde_json::Value>,
}

/// One field a moderator changed. Either side may be absent: a create has no
/// old value and a delete has no new value.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct AuditLogChange {
    pub key: String,
    #[serde(default)]
    pub old_value: Option<serde_json::Value>,
    #[serde(default)]
    pub new_value: Option<serde_json::Value>,
}

/// Decode the `changes` array, dropping entries that carry no `key` so one
/// malformed change cannot fail the whole page.
fn audit_log_changes<'de, D>(deserializer: D) -> Result<Vec<AuditLogChange>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let raw = <Vec<serde_json::Value> as serde::Deserialize>::deserialize(deserializer)?;
    Ok(raw
        .into_iter()
        .filter_map(|value| serde_json::from_value::<AuditLogChange>(value).ok())
        .filter(|change| !change.key.is_empty())
        .collect())
}

/// The audit log's server-side filters. Every field is optional, and an absent one is
/// left out of the query rather than sent empty. `before` and `after` may both be set,
/// which asks for the entries between the two ids.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AuditLogFilter {
    /// Only entries whose actor is this user.
    pub user_id: Option<u64>,
    /// Only entries of this action type.
    pub action_type: Option<u16>,
    /// Entries older than this entry id.
    pub before: Option<u64>,
    /// Entries newer than this entry id.
    pub after: Option<u64>,
}
/// Discord's highest audit log action type. The bound only rejects a value no action can
/// carry, so a new action type does not need a code change here.
pub const MAX_AUDIT_ACTION_TYPE: u16 = 1000;

/// One page of the audit log plus the users it references.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct AuditLogPage {
    #[serde(default)]
    pub audit_log_entries: Vec<AuditLogEntry>,
    #[serde(default)]
    pub users: Vec<pc_model::User>,
}

/// One autocomplete suggestion an application returned for a focused option. `value` keeps
/// its JSON shape, because a choice may be a string, a number or a boolean.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AutocompleteChoice {
    pub name: String,
    pub value: serde_json::Value,
}

/// Reads the choice list out of an autocomplete interaction response. A response that is
/// not type 8, or that carries no `data.choices`, yields an empty list rather than an
/// error: an application is allowed to answer with nothing.
fn autocomplete_choices(response: &serde_json::Value) -> Vec<AutocompleteChoice> {
    let Some(choices) = response
        .get("data")
        .and_then(|data| data.get("choices"))
        .and_then(|choices| choices.as_array())
    else {
        return Vec::new();
    };
    choices
        .iter()
        .filter_map(|choice| {
            let name = choice.get("name")?.as_str()?.to_string();
            let value = choice.get("value")?.clone();
            Some(AutocompleteChoice { name, value })
        })
        .collect()
}

/// One channel webhook. `token` is a credential: it is carried so a caller can build a
/// webhook URL, and must never be logged or shown unmasked.
#[derive(Clone, serde::Deserialize)]
pub struct Webhook {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub channel_id: Option<pc_model::Snowflake>,
    /// Set on the guild-wide list, where a webhook may belong to any channel.
    #[serde(default)]
    pub guild_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub token: Option<String>,
    #[serde(default)]
    pub avatar: Option<String>,
    /// The user that created the webhook, when Discord reports one.
    #[serde(default)]
    pub user: Option<pc_model::User>,
    /// Set when an application owns the webhook instead of a user.
    #[serde(default)]
    pub application_id: Option<pc_model::Snowflake>,
}

impl std::fmt::Debug for Webhook {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Webhook")
            .field("id", &self.id)
            .field("name", &self.name)
            .field("channel_id", &self.channel_id)
            .field("guild_id", &self.guild_id)
            .field("token", &self.token.as_ref().map(|_| "<redacted>"))
            .field("avatar", &self.avatar)
            .field("user", &self.user)
            .field("application_id", &self.application_id)
            .finish()
    }
}

/// The profile payload used by the native profile card.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct UserProfileResponse {
    pub user: pc_model::User,
    #[serde(default)]
    pub user_profile: Option<UserProfileDetails>,
    #[serde(default)]
    pub guild_member: Option<ProfileGuildMember>,
    #[serde(default)]
    pub guild_member_profile: Option<GuildMemberProfile>,
    #[serde(default)]
    pub guild: Option<InviteGuild>,
    #[serde(default)]
    pub mutual_guilds: Option<Vec<MutualGuild>>,
    #[serde(default)]
    pub mutual_friends: Option<Vec<pc_model::User>>,
    #[serde(default)]
    pub mutual_friends_count: Option<u64>,
    #[serde(default)]
    pub connected_accounts: Option<Vec<ConnectedAccount>>,
    /// The profile's equipped collectibles. Unofficial: a list of `{sku_id, type, expires_at}`,
    /// which the official client reads to find the equipped effect and frame.
    #[serde(default)]
    pub collectibles: Option<Vec<ProfileCollectible>>,
    /// Legacy effect metadata; its `id` is the effect SKU when `collectibles` is absent.
    #[serde(default)]
    pub profile_effect: Option<LegacyProfileEffect>,
    /// Profile Privacy withheld details from this viewer. Unofficial, seen in the official client.
    #[serde(default)]
    pub private: bool,
    /// Game widgets (favourite game, rotation, played, want to play), kept raw because the
    /// shape evolves; `profile_extras::parse_board` reads what it understands.
    #[serde(default, deserialize_with = "pc_model::lenient::vec")]
    pub widgets: Vec<serde_json::Value>,
}
/// One entry of a profile's `collectibles` list.
#[derive(Debug, Clone, Default, serde::Deserialize)]
pub struct ProfileCollectible {
    pub sku_id: pc_model::Snowflake,
    #[serde(rename = "type")]
    pub kind: u8,
    /// A timestamp string or a number, so it is kept unparsed: only its presence matters here.
    #[serde(default)]
    pub expires_at: Option<serde_json::Value>,
}
/// Legacy `profile_effect` metadata; its `id` is used as the effect SKU.
#[derive(Debug, Clone, Default, serde::Deserialize)]
pub struct LegacyProfileEffect {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub expires_at: Option<u64>,
}
/// A stream key names a guild or a call, then the channel and the user. Anything else names
/// nothing, so it never reaches a route.
pub fn validate_stream_key(key: &str) -> Result<(), Error> {
    if key.len() > MAX_STREAM_KEY {
        return Err(Error::InvalidName);
    }
    let mut parts = key.split(':');
    let head = parts.next().ok_or(Error::InvalidName)?;
    let guild = match head {
        "guild" => Some(parts.next().ok_or(Error::InvalidName)?),
        "call" => None,
        _ => return Err(Error::InvalidName),
    };
    let channel = parts.next().ok_or(Error::InvalidName)?;
    let user = parts.next().ok_or(Error::InvalidName)?;
    if parts.next().is_some() {
        return Err(Error::InvalidName);
    }
    let id = |value: &str| value.parse::<u64>().ok().filter(|id| *id != 0);
    if guild.is_some_and(|value| id(value).is_none()) || id(channel).is_none() || id(user).is_none()
    {
        return Err(Error::InvalidName);
    }
    Ok(())
}
/// A preview URL is only usable when it is Discord's own CDN below `/streams/{key}/` with a
/// hex hash, so a foreign host or a path that could escape the prefix never loads.
pub fn stream_preview_url(url: &str, key: &str) -> Option<String> {
    if url.len() > MAX_STREAM_PREVIEW_URL
        || url
            .bytes()
            .any(|byte| byte.is_ascii_control() || byte == b'\\')
    {
        return None;
    }
    let path = [
        format!("https://cdn.discordapp.com/streams/{key}/"),
        format!("https://media.discordapp.net/streams/{key}/"),
    ]
    .into_iter()
    .find_map(|prefix| url.strip_prefix(&prefix).map(str::to_owned))?;
    let hash = path.split_once('?').map_or(path.as_str(), |(path, _)| path);
    let hash = hash.strip_suffix(".png").unwrap_or(hash);
    let usable = (16..=128).contains(&hash.len()) && hash.bytes().all(|b| b.is_ascii_hexdigit());
    usable.then(|| url.to_owned())
}
/// A stream key is a short structured token, never free text.
pub const MAX_STREAM_KEY: usize = 128;
/// A preview URL longer than this is not a CDN address.
pub const MAX_STREAM_PREVIEW_URL: usize = 2048;
/// One channel that follows an announcement channel, as `GET /channels/{id}/followers` returns
/// it. The response is a list of webhooks, so the webhook id is what undoes the follow.
#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Deserialize)]
pub struct ChannelFollower {
    /// The webhook that republishes into the follower channel.
    pub id: pc_model::Snowflake,
    /// The channel the announcement is republished into.
    #[serde(default)]
    pub channel_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub guild_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub name: Option<String>,
}
/// One catalog product, as `GET /collectibles-products/{sku}` returns it. Items are kept as raw
/// values because a product bundles several variants and only one of them is the effect.
#[derive(Debug, Clone, Default, serde::Deserialize)]
pub struct CollectibleProduct {
    pub sku_id: pc_model::Snowflake,
    #[serde(default)]
    pub items: Vec<serde_json::Value>,
}
/// One equipped profile effect: the layers to paint, ordered back to front.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ProfileEffect {
    pub sku: u64,
    pub layers: Vec<EffectLayer>,
}
/// One equipped profile frame: the decoration drawn around a profile card.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ProfileFrame {
    pub sku: u64,
    /// The catalog label, empty when the product omits one.
    pub label: String,
    /// The card width the layer geometry is authored for.
    pub inner_width: u32,
    /// How far the decoration reaches beyond the card, in authored units.
    pub overflow_top: u32,
    pub overflow_bottom: u32,
    pub overflow_horizontal: u32,
    /// The decoration pieces, in catalog order.
    pub layers: Vec<FrameLayer>,
}
impl ProfileFrame {
    /// The overflow beyond a card `width` points wide: top, bottom and each side.
    pub fn overflow(&self, width: f32) -> [f32; 3] {
        let scale = width / self.inner_width.max(1) as f32;
        [
            self.overflow_top as f32 * scale,
            self.overflow_bottom as f32 * scale,
            self.overflow_horizontal as f32 * scale,
        ]
    }
}
/// What one frame layer draws.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum FrameLayerKind {
    /// Pinned to the top or bottom edge, overflowing outward.
    #[default]
    Staple,
    /// Spans the card height, aligned by its anchor.
    Rail,
    /// Tiled down the full card height.
    Border,
}
/// Where a frame layer sits vertically.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum FrameAnchor {
    Top,
    Bottom,
    #[default]
    Center,
}
/// One decoration piece of a profile frame.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct FrameLayer {
    /// The catalog layer id, which also names its artwork.
    pub id: u64,
    pub kind: FrameLayerKind,
    /// Front layers cover the card; back layers sit behind it.
    pub front: bool,
    pub anchor: FrameAnchor,
    /// Whether the layer stretches with the card width.
    pub responsive: bool,
}
/// One layer of a profile effect, positioned on the [`EFFECT_CANVAS`] canvas.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct EffectLayer {
    /// The layer artwork, already resolved to a CDN address.
    pub url: String,
    /// Paint order; a lower value is painted first.
    pub z: i32,
    pub start_ms: u32,
    pub duration_ms: u32,
    pub loop_delay_ms: u32,
    pub looping: bool,
    pub x: i16,
    pub y: i16,
    /// The authored size, or `None` when the layer omits it.
    pub width: Option<u16>,
    pub height: Option<u16>,
}
#[derive(Debug, Clone, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct EffectLayerDto {
    src: String,
    #[serde(default, rename = "loop")]
    looping: bool,
    #[serde(default)]
    width: Option<u16>,
    #[serde(default)]
    height: Option<u16>,
    #[serde(default)]
    duration: u32,
    #[serde(default)]
    start: u32,
    #[serde(default)]
    loop_delay: u32,
    #[serde(default)]
    position: Option<EffectPositionDto>,
    #[serde(default)]
    z_index: i32,
    #[serde(default)]
    randomized_sources: Vec<serde_json::Value>,
}
#[derive(Debug, Clone, serde::Deserialize)]
struct EffectPositionDto {
    x: i16,
    y: i16,
}
#[derive(Debug, Clone, serde::Deserialize)]
struct EffectItemDto {
    #[serde(rename = "type")]
    kind: u8,
    sku_id: pc_model::Snowflake,
    #[serde(default)]
    effects: Vec<serde_json::Value>,
}
#[derive(Debug, Clone, serde::Deserialize)]
struct FrameItemDto {
    #[serde(rename = "type")]
    kind: u8,
    sku_id: pc_model::Snowflake,
    #[serde(default)]
    label: Option<String>,
    #[serde(default)]
    layers: Vec<serde_json::Value>,
    #[serde(default)]
    inner_width: Option<u32>,
    #[serde(default)]
    overflow_top: u32,
    #[serde(default)]
    overflow_bottom: u32,
    #[serde(default)]
    overflow_horizontal: u32,
}
#[derive(Debug, Clone, serde::Deserialize)]
struct FrameLayerDto {
    id: pc_model::Snowflake,
    #[serde(rename = "type")]
    kind: String,
    order: String,
    #[serde(default)]
    anchor: Option<String>,
    #[serde(default)]
    responsive: bool,
}
/// A layer source is only usable when it is an absolute https address on Discord's CDN below
/// `/assets/content/`, so a foreign host or a path that could escape the prefix never loads.
pub fn effect_asset(src: &str) -> Option<String> {
    let rest = src
        .strip_prefix("https://cdn.discordapp.com/assets/content/")
        .or_else(|| src.strip_prefix("https://media.discordapp.net/assets/content/"))?;
    let hash = rest.strip_suffix(".png").unwrap_or(rest);
    let usable = !hash.is_empty()
        && hash.len() <= 128
        && hash
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.'))
        && !hash.contains("..");
    usable.then(|| format!("https://cdn.discordapp.com/assets/content/{hash}"))
}
/// The effect sold as `sku`, or `None` when the product carries no usable effect. Randomized
/// layer sources are resolved once here, sharing one index as the official client does.
pub fn decode_effect(product: &CollectibleProduct, sku: u64) -> Option<ProfileEffect> {
    if product.sku_id.0 != sku {
        return None;
    }
    let item = product
        .items
        .iter()
        .take(8)
        .filter_map(|item| serde_json::from_value::<EffectItemDto>(item.clone()).ok())
        .find(|item| item.kind == PROFILE_EFFECT_KIND && item.sku_id.0 == sku)?;
    let layers: Vec<EffectLayerDto> = item
        .effects
        .into_iter()
        .filter_map(|layer| serde_json::from_value(layer).ok())
        .take(MAX_EFFECT_LAYERS)
        .collect();
    // Every layer that offers alternatives must offer the same number, so one index picks a
    // coherent set; a layer with fewer choices is left out of the draw.
    let choices = layers
        .iter()
        .map(|layer| layer.randomized_sources.len())
        .filter(|count| *count > 0)
        .min()
        .unwrap_or(0);
    let pick = if choices > 1 {
        (std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |elapsed| elapsed.subsec_nanos()) as usize)
            % choices
    } else {
        0
    };
    let mut layers: Vec<EffectLayer> = layers
        .into_iter()
        .filter_map(|layer| {
            let source = layer
                .randomized_sources
                .get(pick)
                .and_then(|value| value.get("src"))
                .and_then(serde_json::Value::as_str)
                .unwrap_or(&layer.src);
            Some(EffectLayer {
                url: effect_asset(source)?,
                z: layer.z_index,
                start_ms: layer.start,
                duration_ms: layer.duration,
                loop_delay_ms: layer.loop_delay,
                looping: layer.looping,
                x: layer.position.as_ref().map_or(0, |p| p.x),
                y: layer.position.as_ref().map_or(0, |p| p.y),
                width: layer.width,
                height: layer.height,
            })
        })
        .collect();
    if layers.is_empty() {
        return None;
    }
    // Paint back to front, so a caller can stack them in order.
    layers.sort_by_key(|layer| layer.z);
    Some(ProfileEffect { sku, layers })
}
/// The frame sold as `sku`, or `None` when the product carries no usable frame. A layer with an
/// unknown kind, order or anchor is dropped rather than guessed at.
pub fn decode_frame(product: &CollectibleProduct, sku: u64) -> Option<ProfileFrame> {
    if product.sku_id.0 != sku {
        return None;
    }
    let item = product
        .items
        .iter()
        .take(8)
        .filter_map(|item| serde_json::from_value::<FrameItemDto>(item.clone()).ok())
        .find(|item| item.kind == PROFILE_FRAME_KIND && item.sku_id.0 == sku)?;
    let layers: Vec<FrameLayer> = item
        .layers
        .into_iter()
        .filter_map(|layer| serde_json::from_value::<FrameLayerDto>(layer).ok())
        .filter_map(|layer| {
            let kind = match layer.kind.as_str() {
                "staple" => FrameLayerKind::Staple,
                "rail" => FrameLayerKind::Rail,
                "border" => FrameLayerKind::Border,
                _ => return None,
            };
            let front = match layer.order.as_str() {
                "front" => true,
                "back" => false,
                _ => return None,
            };
            let anchor = match layer.anchor.as_deref() {
                Some("top") => FrameAnchor::Top,
                Some("bottom") => FrameAnchor::Bottom,
                Some("center") | None => FrameAnchor::Center,
                Some(_) => return None,
            };
            // A staple needs an edge to pin to, so a centred one has nowhere to go.
            (layer.id.0 != 0 && !(kind == FrameLayerKind::Staple && anchor == FrameAnchor::Center))
                .then_some(FrameLayer {
                    id: layer.id.0,
                    kind,
                    front,
                    anchor,
                    responsive: layer.responsive,
                })
        })
        .take(MAX_FRAME_LAYERS)
        .collect();
    if layers.is_empty() {
        return None;
    }
    // The official client falls back to this width when the catalog omits one.
    let inner_width = item
        .inner_width
        .filter(|width| (1..=MAX_FRAME_INNER_WIDTH).contains(width))
        .unwrap_or(FRAME_DEFAULT_INNER_WIDTH);
    let label = item
        .label
        .filter(|label| label.len() <= MAX_FRAME_LABEL && !label.chars().any(char::is_control))
        .unwrap_or_default();
    let overflow = |value: u32| value.min(inner_width);
    Some(ProfileFrame {
        sku,
        label,
        inner_width,
        overflow_top: overflow(item.overflow_top),
        overflow_bottom: overflow(item.overflow_bottom),
        overflow_horizontal: overflow(item.overflow_horizontal),
        layers,
    })
}
/// The catalog product type of a profile effect.
pub const PROFILE_EFFECT_KIND: u8 = 1;
/// The catalog product type of a profile frame.
pub const PROFILE_FRAME_KIND: u8 = 3;
/// Observed frames carry at most a handful of layers; later layers are dropped.
pub const MAX_FRAME_LAYERS: usize = 8;
/// The card width a frame is authored against when the catalog omits one.
pub const FRAME_DEFAULT_INNER_WIDTH: u32 = 1200;
/// A frame wider than this is not a card decoration, so the default is used instead.
pub const MAX_FRAME_INNER_WIDTH: u32 = 8192;
/// A frame label longer than this is dropped rather than shown.
pub const MAX_FRAME_LABEL: usize = 256;
/// Observed effects carry at most five layers; later layers are dropped.
pub const MAX_EFFECT_LAYERS: usize = 8;
/// Profile effects are authored on a 450 x 880 canvas.
pub const EFFECT_CANVAS: [u16; 2] = [450, 880];
impl UserProfileResponse {
    /// The profile effect SKU equipped on this profile, or `None`. The `collectibles` list wins
    /// over the legacy field, as in the official client.
    pub fn profile_effect_sku(&self) -> Option<u64> {
        if let Some(list) = &self.collectibles
            && let Some(entry) = list
                .iter()
                .find(|entry| entry.kind == PROFILE_EFFECT_KIND && entry.sku_id.0 != 0)
        {
            return Some(entry.sku_id.0);
        }
        self.profile_effect
            .as_ref()
            .map(|legacy| legacy.id.0)
            .filter(|sku| *sku != 0)
    }
    /// The profile frame SKU equipped on this profile, or `None`. Frames have no legacy field,
    /// so only the `collectibles` list can name one.
    pub fn profile_frame_sku(&self) -> Option<u64> {
        self.collectibles
            .as_ref()?
            .iter()
            .find(|entry| entry.kind == PROFILE_FRAME_KIND && entry.sku_id.0 != 0)
            .map(|entry| entry.sku_id.0)
    }
}

#[derive(Debug, Clone, Default, serde::Deserialize)]
pub struct UserProfileDetails {
    #[serde(default)]
    pub bio: Option<String>,
    #[serde(default)]
    pub pronouns: Option<String>,
    #[serde(default)]
    pub accent_color: Option<u64>,
    #[serde(default)]
    pub banner: Option<String>,
    #[serde(default)]
    pub theme_colors: Option<Vec<u64>>,
}

#[derive(Debug, Clone, Default, serde::Deserialize)]
pub struct GuildMemberProfile {
    #[serde(default)]
    pub guild_id: Option<pc_model::Snowflake>,
    #[serde(flatten)]
    pub details: UserProfileDetails,
}

#[derive(Debug, Clone, Default, serde::Deserialize)]
pub struct ProfileGuildMember {
    #[serde(default)]
    pub nick: Option<String>,
    #[serde(default)]
    pub avatar: Option<String>,
    #[serde(default)]
    pub banner: Option<String>,
    #[serde(default)]
    pub bio: Option<String>,
    #[serde(default)]
    pub roles: Vec<pc_model::Snowflake>,
    #[serde(default)]
    pub joined_at: Option<String>,
}

#[derive(Debug, Clone, serde::Deserialize)]
pub struct MutualGuild {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub nick: Option<String>,
}

#[derive(Debug, Clone, serde::Deserialize)]
pub struct ConnectedAccount {
    #[serde(rename = "type", default)]
    pub kind: String,
    #[serde(default)]
    pub id: String,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub verified: bool,
}

/// A guild's discovery metadata. Discord omits the browse fields for guilds that
/// are not listed, so only the guild id is required.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct GuildDiscovery {
    pub guild_id: pc_model::Snowflake,
    #[serde(default)]
    pub primary_category_id: Option<u64>,
    #[serde(default)]
    pub keywords: Vec<String>,
    #[serde(rename = "emoji_discoverability_enabled", default)]
    pub emoji_discoverable: bool,
    #[serde(default)]
    pub custom_browse_enabled: bool,
    #[serde(default)]
    pub custom_browse_description: Option<String>,
    #[serde(default)]
    pub custom_browse_primary_color: Option<String>,
    #[serde(default)]
    pub custom_browse_secondary_color: Option<String>,
    #[serde(default)]
    pub custom_browse_banner: Option<String>,
    #[serde(default)]
    pub custom_browse_emoji: Option<String>,
    #[serde(default)]
    pub custom_browse_emoji_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub custom_browse_emoji_name: Option<String>,
    #[serde(default)]
    pub custom_browse_emoji_animated: bool,
}

/// One discovery category. Category ids are small integers, not snowflakes.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct DiscoveryCategory {
    pub id: u64,
    #[serde(default)]
    pub name: String,
    #[serde(rename = "is_primary", default)]
    pub primary: bool,
}

/// One guild as listed by a discovery category.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct DiscoveryGuild {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub icon: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub approximate_member_count: Option<u64>,
    #[serde(default)]
    pub approximate_presence_count: Option<u64>,
    #[serde(default)]
    pub verified: bool,
    #[serde(default)]
    pub partnered: bool,
    #[serde(default)]
    pub primary_category_id: Option<u64>,
}

/// One option of an onboarding prompt. Discord requires a title and a description
/// when the configuration is written back.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct OnboardingPromptOption {
    #[serde(default)]
    pub id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub channel_ids: Vec<pc_model::Snowflake>,
    #[serde(default)]
    pub role_ids: Vec<pc_model::Snowflake>,
    #[serde(default)]
    pub emoji_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub emoji_name: Option<String>,
}

/// One onboarding prompt: a question with the options a new member picks from.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct OnboardingPrompt {
    #[serde(default)]
    pub id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub single_select: bool,
    #[serde(default)]
    pub required: bool,
    #[serde(default)]
    pub in_onboarding: bool,
    #[serde(default)]
    pub options: Vec<OnboardingPromptOption>,
}

/// A guild's onboarding configuration. Discord answers 404 for a guild that has none.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct GuildOnboarding {
    pub guild_id: pc_model::Snowflake,
    #[serde(default)]
    pub enabled: bool,
    #[serde(default)]
    pub default_channel_ids: Vec<pc_model::Snowflake>,
    #[serde(default)]
    pub prompts: Vec<OnboardingPrompt>,
    /// The option ids this member already picked, so a reopened form can show them.
    #[serde(default)]
    pub responses: Vec<pc_model::Snowflake>,
    /// 0 default, 1 advanced.
    #[serde(default)]
    pub mode: u8,
}

/// One onboarding prompt the member answered, with the options they picked. A prompt left
/// unanswered is simply absent, and an answer carrying no options is ignored, so a skipped
/// optional prompt needs no special case.
#[derive(Debug, Clone)]
pub struct OnboardingAnswer {
    pub prompt_id: u64,
    pub option_ids: Vec<u64>,
}

/// The account an integration belongs to.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct IntegrationAccount {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: String,
}

/// One guild integration. Discord does not let a client add one, so this is read-only.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct GuildIntegration {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: String,
    #[serde(rename = "type", default)]
    pub kind: String,
    #[serde(default)]
    pub enabled: bool,
    #[serde(default)]
    pub account: Option<IntegrationAccount>,
    #[serde(default)]
    pub syncing: bool,
    #[serde(default)]
    pub role_connections: bool,
}

/// One answer on a join request's application form. Discord sends the field type as a
/// word, so it stays a string here rather than an enum this client would have to keep
/// in step with.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct JoinRequestFormResponse {
    #[serde(rename = "field_type", default)]
    pub field_type: String,
    #[serde(default)]
    pub label: String,
    #[serde(default)]
    pub values: Vec<String>,
}

/// One request to join a guild that requires approval. Discord identifies it by an
/// opaque string, not a snowflake, so the id stays a `String` all the way through.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct GuildJoinRequest {
    pub id: String,
    #[serde(default)]
    pub guild_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub user_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub created_at: Option<String>,
    #[serde(default)]
    pub actioned_at: Option<String>,
    #[serde(default)]
    pub actioned_by_user_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub interview_channel_id: Option<pc_model::Snowflake>,
    /// `SUBMITTED`, `APPROVED` or `REJECTED`.
    #[serde(default)]
    pub application_status: String,
    #[serde(default)]
    pub form_responses: Vec<JoinRequestFormResponse>,
    #[serde(default)]
    pub user: Option<pc_model::User>,
}

/// The status a join request can be filtered by or moved to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JoinRequestStatus {
    Submitted,
    Approved,
    Rejected,
}

impl JoinRequestStatus {
    pub const fn wire(self) -> &'static str {
        match self {
            Self::Submitted => "SUBMITTED",
            Self::Approved => "APPROVED",
            Self::Rejected => "REJECTED",
        }
    }

    /// The status a request carries, or `None` for a word this client does not know.
    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "SUBMITTED" => Some(Self::Submitted),
            "APPROVED" => Some(Self::Approved),
            "REJECTED" => Some(Self::Rejected),
            _ => None,
        }
    }
}

/// What a moderator does with one join request.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JoinRequestAction {
    Approve,
    Reject,
}

impl JoinRequestAction {
    pub const fn wire(self) -> &'static str {
        match self {
            Self::Approve => "APPROVED",
            Self::Reject => "REJECTED",
        }
    }
}

/// Discord's ceiling for one page of join requests.
pub const MAX_JOIN_REQUESTS: u32 = 100;

/// One guild's vanity invite. `code` is absent for a guild that has never claimed one, and
/// `uses` counts the times the vanity link has been followed.
#[derive(Debug, Clone, Default, serde::Deserialize)]
pub struct GuildVanityUrl {
    #[serde(default)]
    pub code: Option<String>,
    #[serde(default)]
    pub uses: u64,
}

/// Discord's bounds for a vanity code.
pub const MIN_VANITY_CODE: usize = 3;
pub const MAX_VANITY_CODE: usize = 32;

/// A vanity code is lowercase alphanumerics and single hyphens, with no hyphen at either end.
fn validate_vanity_code(code: &str) -> Result<(), Error> {
    if code.len() < MIN_VANITY_CODE || code.len() > MAX_VANITY_CODE {
        return Err(Error::InvalidInviteCode);
    }
    if !code
        .chars()
        .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
    {
        return Err(Error::InvalidInviteCode);
    }
    if code.starts_with('-') || code.ends_with('-') || code.contains("--") {
        return Err(Error::InvalidInviteCode);
    }
    Ok(())
}

/// One guild template. Discord nests the role and channel lists inside
/// `serialized_source_guild`; both are kept as raw JSON because this client
/// never interprets them.
#[derive(Debug, Clone)]
pub struct GuildTemplate {
    pub code: String,
    pub name: String,
    pub description: Option<String>,
    pub usage_count: u64,
    pub creator_id: pc_model::Snowflake,
    pub created_at: String,
    pub source_guild_id: pc_model::Snowflake,
    pub is_dirty: Option<bool>,
    pub roles: serde_json::Value,
    pub channels: serde_json::Value,
}

/// The wire shape of a template; the role and channel lists sit one level down.
#[derive(Debug, Clone, serde::Deserialize)]
struct RawGuildTemplate {
    code: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    description: Option<String>,
    #[serde(default)]
    usage_count: u64,
    creator_id: pc_model::Snowflake,
    #[serde(default)]
    created_at: String,
    source_guild_id: pc_model::Snowflake,
    #[serde(default)]
    is_dirty: Option<bool>,
    #[serde(default)]
    serialized_source_guild: serde_json::Value,
}

impl From<RawGuildTemplate> for GuildTemplate {
    fn from(raw: RawGuildTemplate) -> Self {
        let list = |key: &str| {
            raw.serialized_source_guild
                .get(key)
                .cloned()
                .unwrap_or_else(|| serde_json::Value::Array(Vec::new()))
        };
        let roles = list("roles");
        let channels = list("channels");
        Self {
            code: raw.code,
            name: raw.name,
            description: raw.description,
            usage_count: raw.usage_count,
            creator_id: raw.creator_id,
            created_at: raw.created_at,
            source_guild_id: raw.source_guild_id,
            is_dirty: raw.is_dirty,
            roles,
            channels,
        }
    }
}

/// Where one signed-in client runs, as Discord describes it. Every field is optional
/// on the wire, so an unknown value reads as empty rather than failing the read.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct SessionClientInfo {
    #[serde(default)]
    pub client: String,
    #[serde(default)]
    pub os: String,
    #[serde(default)]
    pub platform: String,
    /// Discord's approximate location for the client, such as "Amsterdam, Netherlands".
    #[serde(default)]
    pub location: String,
}

/// One place the account is signed in. The id is an opaque hash, not a snowflake.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct ActiveSession {
    pub id: String,
    #[serde(default)]
    pub client_info: Option<SessionClientInfo>,
    /// Discord does not report which session made the request, so this stays false
    /// unless a caller marks it.
    #[serde(default)]
    pub current: bool,
}

/// One application the account has authorized. Discord returns no credential here,
/// and this record carries none.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct AuthorizedApplication {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: String,
    /// The icon hash, not a URL.
    #[serde(default)]
    pub icon: Option<String>,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub scopes: Vec<String>,
    /// The partial bot user Discord attaches to an application that has one.
    #[serde(default)]
    pub bot: Option<serde_json::Value>,
}

/// One application the client can launch as an embedded activity.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct EmbeddedApplication {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: String,
    /// The icon hash, not a URL.
    #[serde(default)]
    pub icon: Option<String>,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub summary: String,
    /// Whether the application can be added to a guild by anyone.
    #[serde(default)]
    pub bot_public: bool,
}

/// The invite that launches an embedded activity. Discord echoes the application
/// back as a partial object, so only its id is kept.
#[derive(Debug, Clone, serde::Deserialize)]
pub struct ActivityInvite {
    pub code: String,
    #[serde(default)]
    pub target_application: Option<ActivityInviteApplication>,
}

impl ActivityInvite {
    /// The application the invite launches, when Discord echoed it back.
    pub fn target_application_id(&self) -> Option<u64> {
        self.target_application.as_ref().map(|app| app.id.0)
    }
}

#[derive(Debug, Clone, serde::Deserialize)]
pub struct ActivityInviteApplication {
    pub id: pc_model::Snowflake,
}

/// Days since 1970-01-01 for a proleptic Gregorian date, by Howard Hinnant's civil-from-days
/// algorithm. Kept here rather than pulling in a date crate for one conversion.
fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = if year >= 0 { year } else { year - 399 } / 400;
    let year_of_era = year - era * 400;
    let shifted_month = (month + 9) % 12;
    let day_of_year = (153 * shifted_month + 2) / 5 + day - 1;
    let day_of_era = year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year;
    era * 146_097 + day_of_era - 719_468
}

/// Parse Discord's `joined_at` into milliseconds since the epoch.
///
/// Discord sends `YYYY-MM-DDTHH:MM:SS.ffffff+00:00` or the same with a `Z`. A value this
/// function cannot read returns `None`, which the caller treats as "no cursor" rather than
/// as the epoch.
fn iso_millis(value: &str) -> Option<i64> {
    let bytes = value.as_bytes();
    if bytes.len() < 19 || bytes[4] != b'-' || bytes[7] != b'-' || bytes[10] != b'T' {
        return None;
    }
    let number = |range: std::ops::Range<usize>| -> Option<i64> {
        let slice = value.get(range)?;
        if !slice.bytes().all(|byte| byte.is_ascii_digit()) {
            return None;
        }
        slice.parse().ok()
    };
    let year = number(0..4)?;
    let month = number(5..7)?;
    let day = number(8..10)?;
    let hour = number(11..13)?;
    let minute = number(14..16)?;
    let second = number(17..19)?;
    if !(1..=12).contains(&month)
        || !(1..=31).contains(&day)
        || hour > 23
        || minute > 59
        || second > 60
    {
        return None;
    }
    let mut rest = &value[19..];
    let mut millis = 0;
    if let Some(fraction) = rest.strip_prefix('.') {
        let digits: String = fraction.chars().take_while(char::is_ascii_digit).collect();
        if digits.is_empty() {
            return None;
        }
        // Only the first three digits matter; the rest is below millisecond resolution.
        let mut padded = digits.chars().take(3).collect::<String>();
        while padded.len() < 3 {
            padded.push('0');
        }
        millis = padded.parse().ok()?;
        rest = &fraction[digits.len()..];
    }
    let offset_seconds = match rest {
        "" | "Z" | "z" => 0,
        _ => {
            let sign = match rest.as_bytes().first()? {
                b'+' => 1,
                b'-' => -1,
                _ => return None,
            };
            let body = rest.get(1..)?;
            let (hours, minutes) = match body.len() {
                5 if body.as_bytes()[2] == b':' => (body.get(0..2)?, body.get(3..5)?),
                4 => (body.get(0..2)?, body.get(2..4)?),
                _ => return None,
            };
            let hours: i64 = hours.parse().ok()?;
            let minutes: i64 = minutes.parse().ok()?;
            if hours > 23 || minutes > 59 {
                return None;
            }
            sign * (hours * 3600 + minutes * 60)
        }
    };
    let days = days_from_civil(year, month, day);
    let seconds = days * 86_400 + hour * 3_600 + minute * 60 + second - offset_seconds;
    Some(seconds * 1_000 + millis)
}

fn encode_query(value: &str) -> String {
    value
        .bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
                (b as char).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect()
}

fn validate_target(own_id: u64, user_id: u64) -> Result<(), Error> {
    if own_id == 0 || user_id == 0 || own_id == user_id {
        return Err(Error::InvalidUserId);
    }
    Ok(())
}

/// The most commands one index may carry. Discord caps a guild well below this, so a
/// larger answer is a malformed one rather than a big guild.
pub const MAX_COMMAND_INDEX: usize = 500;

/// Unpack `application-command-index`. Each entry is a JSON *string* holding the command
/// object, which is why this cannot be a plain `Deserialize` on the response.
fn command_index_entries(
    body: &serde_json::Value,
    guild: Option<u64>,
) -> Vec<pc_model::ApplicationCommand> {
    let Some(entries) = body.get("application_commands").and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    let mut commands = Vec::new();
    for entry in entries.iter().take(MAX_COMMAND_INDEX) {
        // Discord sends a string; accept a bare object too so a proxy that re-encodes the
        // body does not empty the composer.
        let parsed: Option<pc_model::ApplicationCommand> = match entry {
            serde_json::Value::String(raw) => serde_json::from_str(raw).ok(),
            other => serde_json::from_value(other.clone()).ok(),
        };
        let Some(command) = parsed else { continue };
        if command.kind != 1 || command.nsfw {
            continue;
        }
        if command.guild_id.is_some_and(|id| Some(id.0) != guild) {
            continue;
        }
        // `contexts` is 0 for a guild channel and 1 for a direct message. An empty list
        // means the command declares no restriction.
        if !command.contexts.is_empty() && !command.contexts.contains(&u8::from(guild.is_none())) {
            continue;
        }
        commands.push(command);
    }
    commands
}

/// Longest voice channel status Discord accepts, in characters.
pub const MAX_VOICE_STATUS: usize = 500;

/// The template code Discord's own client sends when it creates a blank server. The route
/// refuses a creation that names no template, so this is not optional.
pub const BLANK_GUILD_TEMPLATE: &str = "2TffvPucqHkN";

/// Longest emoji name a voice channel effect may carry, in characters. Discord's own names
/// are far shorter; the bound only stops a broken caller from sending a whole message.
pub const MAX_VOICE_EFFECT_EMOJI: usize = 64;

/// The two burst styles Discord accepts. `Premium` is the wider animation, which only an
/// account with the entitlement can send; the client does not decide that, Discord does.
pub const VOICE_EFFECT_PREMIUM: u8 = 0;
pub const VOICE_EFFECT_BASIC: u8 = 1;

/// One emoji burst in a voice channel. Exactly one of `emoji_id` and `emoji_name` is set:
/// a custom emoji has an id, a unicode one has only its name.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoiceChannelEffect {
    pub emoji_id: Option<u64>,
    pub emoji_name: Option<String>,
    pub animation_type: u8,
    pub animation_id: u32,
}

impl VoiceChannelEffect {
    /// A unicode emoji burst, which is the only kind this client sends.
    pub fn unicode(emoji: &str, animation_id: u32) -> Self {
        Self {
            emoji_id: None,
            emoji_name: Some(emoji.to_string()),
            animation_type: VOICE_EFFECT_BASIC,
            animation_id,
        }
    }

    /// A custom emoji burst, which needs the guild's emoji id.
    pub fn custom(emoji_id: u64, animation_id: u32) -> Self {
        Self {
            emoji_id: Some(emoji_id),
            emoji_name: None,
            animation_type: VOICE_EFFECT_BASIC,
            animation_id,
        }
    }

    fn validate(&self) -> Result<(), Error> {
        match (&self.emoji_id, &self.emoji_name) {
            (Some(id), None) if *id != 0 => {}
            (None, Some(name))
                if !name.is_empty()
                    && name.chars().count() <= MAX_VOICE_EFFECT_EMOJI
                    && !name.chars().any(char::is_control) => {}
            _ => return Err(Error::InvalidVoiceChannelEffect),
        }
        if self.animation_type > VOICE_EFFECT_BASIC {
            return Err(Error::InvalidVoiceChannelEffect);
        }
        Ok(())
    }

    fn body(&self) -> serde_json::Value {
        let mut body = serde_json::json!({
            "animation_type": self.animation_type,
            "animation_id": self.animation_id,
        });
        if let Some(id) = self.emoji_id {
            body["emoji_id"] = serde_json::json!(id.to_string());
        }
        if let Some(name) = &self.emoji_name {
            body["emoji_name"] = serde_json::json!(name);
        }
        body
    }
}

fn validate_id(id: u64) -> Result<(), Error> {
    if id == 0 {
        return Err(Error::InvalidId);
    }
    Ok(())
}

/// A join request id is an opaque string, not a snowflake. Discord's are URL-safe, so
/// anything outside that set is rejected rather than escaped into the path.
fn validate_request_id(id: &str) -> Result<(), Error> {
    if id.is_empty()
        || id.len() > 64
        || !id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_'))
    {
        return Err(Error::InvalidId);
    }
    Ok(())
}

/// An activity invite names both a channel and an application, and Discord rejects
/// lifetimes and use counts above its own ceilings.
fn validate_activity_invite(
    channel: u64,
    application: u64,
    max_age: u32,
    max_uses: u32,
) -> Result<(), Error> {
    validate_id(channel)?;
    validate_id(application)?;
    if max_age > MAX_INVITE_AGE_SECONDS || max_uses > MAX_INVITE_USES {
        return Err(Error::InvalidChannelSettings);
    }
    Ok(())
}

/// A session id is an opaque hash that goes straight into the path, so anything that
/// could change the route is rejected before the transport sees it.
fn validate_session_id(id: &str) -> Result<(), Error> {
    if id.is_empty()
        || id.chars().any(|c| {
            c.is_control() || c.is_whitespace() || matches!(c, '/' | '\\' | '?' | '#' | '%')
        })
    {
        return Err(Error::InvalidId);
    }
    Ok(())
}

/// Build a voice-state patch body, keeping only the flags the caller supplied.
fn voice_state_body(
    mute: Option<bool>,
    deaf: Option<bool>,
    self_video: Option<bool>,
) -> serde_json::Map<String, serde_json::Value> {
    let mut body = serde_json::Map::new();
    if let Some(mute) = mute {
        body.insert("mute".into(), mute.into());
    }
    if let Some(deaf) = deaf {
        body.insert("deaf".into(), deaf.into());
    }
    if let Some(self_video) = self_video {
        body.insert("self_video".into(), self_video.into());
    }
    body
}

fn validate_name(name: &str) -> Result<(), Error> {
    if name.is_empty() || name.chars().count() > 100 || name.chars().any(char::is_control) {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// Percent-encode one emoji for a reaction route. Raw Unicode and `name:id` both go through
/// the same rule, which is what Discord expects on both the write and the read.
fn encode_emoji(emoji: &str) -> String {
    emoji
        .bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
                (b as char).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect()
}

/// Discord's documented `embed_type` values.
const SEARCH_EMBED_TYPES: [&str; 4] = ["image", "video", "sound", "article"];
/// Longest accepted `link`, `attachment_filename` and `attachment_extension`.
const MAX_SEARCH_FILTER_CHARS: usize = 256;
/// Discord's ceiling on a private user note.
const MAX_NOTE_CHARS: usize = 256;

/// An empty filter string means "no filter", not an empty match.
fn search_filter(value: &Option<String>) -> Option<&str> {
    value.as_deref().filter(|value| !value.is_empty())
}

/// Search filters are checked before any transport call, so a rejected query
/// never reaches the network.
fn validate_search(query: &SearchQuery) -> Result<(), Error> {
    if query.offset > 9975 {
        return Err(Error::InvalidSearchOffset);
    }
    if query.mention == Some(0) {
        return Err(Error::InvalidId);
    }
    if query.slop.is_some_and(|slop| slop > 2) {
        return Err(Error::InvalidSearchOffset);
    }
    if let Some(embed_type) = &query.embed_type
        && !SEARCH_EMBED_TYPES.contains(&embed_type.as_str())
    {
        return Err(Error::InvalidSearchOffset);
    }
    for value in [
        &query.link,
        &query.attachment_filename,
        &query.attachment_extension,
    ]
    .into_iter()
    .flatten()
    {
        if value.chars().count() > MAX_SEARCH_FILTER_CHARS {
            return Err(Error::InvalidName);
        }
    }
    Ok(())
}

fn validate_role_name(name: &str) -> Result<(), Error> {
    if name.chars().count() > 100 || name.chars().any(char::is_control) {
        return Err(Error::InvalidName);
    }
    Ok(())
}

fn validate_role_color(color: u64) -> Result<(), Error> {
    if color > 0xFF_FFFF {
        return Err(Error::InvalidRoleColor);
    }
    Ok(())
}

/// A role permission bitfield is a decimal string; `"0"` means "no bits".
fn validate_role_permissions(permissions: &str) -> Result<(), Error> {
    if permissions.is_empty() || !permissions.bytes().all(|b| b.is_ascii_digit()) {
        return Err(Error::InvalidChannelSettings);
    }
    Ok(())
}

/// Length limits shared with the Swift validators count user-perceived
/// characters (extended grapheme clusters), matching Swift's `String.count`.
pub(crate) fn grapheme_count(value: &str) -> usize {
    value.graphemes(true).count()
}

/// Event descriptions allow newlines but no other control characters.
fn validate_event_description(description: &str) -> Result<(), Error> {
    if grapheme_count(description) > 1000
        || description.chars().any(|c| c != '\n' && c.is_control())
    {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// Welcome screen descriptions allow newlines but no other control characters.
fn validate_welcome_description(description: &str) -> Result<(), Error> {
    if grapheme_count(description) > 140 || description.chars().any(|c| c != '\n' && c.is_control())
    {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// Welcome channel descriptions are single-line and short.
fn validate_welcome_channel_description(description: &str) -> Result<(), Error> {
    if grapheme_count(description) > 42 || description.chars().any(char::is_control) {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// An onboarding prompt needs a title and at least one option, and every option needs a
/// title and a description.
fn validate_onboarding_prompt(prompt: &OnboardingPrompt) -> Result<(), Error> {
    if prompt.title.trim().is_empty()
        || prompt.title.chars().count() > 100
        || prompt.title.chars().any(char::is_control)
    {
        return Err(Error::InvalidName);
    }
    if prompt.options.is_empty() || prompt.options.len() > MAX_ONBOARDING_OPTIONS {
        return Err(Error::InvalidChannelSettings);
    }
    for option in &prompt.options {
        if option.title.trim().is_empty()
            || option.title.chars().count() > 50
            || option.title.chars().any(char::is_control)
        {
            return Err(Error::InvalidName);
        }
        let description = option.description.as_deref().unwrap_or_default();
        if description.trim().is_empty()
            || description.chars().count() > 100
            || description.chars().any(char::is_control)
        {
            return Err(Error::InvalidName);
        }
        for channel in &option.channel_ids {
            validate_id(channel.0)?;
        }
        for role in &option.role_ids {
            validate_id(role.0)?;
        }
    }
    Ok(())
}

/// 0 = default, 1 = advanced.
fn validate_onboarding_mode(mode: u8) -> Result<(), Error> {
    if mode > 1 {
        return Err(Error::InvalidChannelSettings);
    }
    Ok(())
}

/// Milliseconds since the Unix epoch, or 0 when the clock reads before it.
fn now_millis() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as u64)
}

/// The `POST /guilds/{guild}/onboarding-responses` body. Discord wants the chosen option ids
/// flat, plus every prompt and option the member was shown stamped as seen, so the form does
/// not reappear. An unknown prompt or option, a repeated prompt, a repeated option, more than
/// one option on a single-select prompt and a missing required prompt are rejected here rather
/// than sent.
fn onboarding_response_body(
    form: &GuildOnboarding,
    answers: &[OnboardingAnswer],
    now_ms: u64,
) -> Result<Vec<u8>, Error> {
    let mut chosen: Vec<u64> = Vec::new();
    let mut answered: Vec<u64> = Vec::new();
    for answer in answers {
        validate_id(answer.prompt_id)?;
        if answer.option_ids.is_empty() {
            continue;
        }
        if answered.contains(&answer.prompt_id) {
            return Err(Error::InvalidChannelSettings);
        }
        let Some(prompt) = form
            .prompts
            .iter()
            .find(|prompt| prompt.id.is_some_and(|id| id.0 == answer.prompt_id))
        else {
            return Err(Error::InvalidId);
        };
        if !prompt.in_onboarding {
            return Err(Error::InvalidId);
        }
        if prompt.single_select && answer.option_ids.len() > 1 {
            return Err(Error::InvalidChannelSettings);
        }
        for option in &answer.option_ids {
            validate_id(*option)?;
            if !prompt
                .options
                .iter()
                .any(|candidate| candidate.id.is_some_and(|id| id.0 == *option))
            {
                return Err(Error::InvalidId);
            }
            if chosen.contains(option) {
                return Err(Error::InvalidChannelSettings);
            }
            chosen.push(*option);
        }
        answered.push(answer.prompt_id);
    }
    for prompt in &form.prompts {
        if prompt.required && prompt.in_onboarding {
            let id = prompt.id.map(|id| id.0).unwrap_or_default();
            if !answered.contains(&id) {
                return Err(Error::InvalidChannelSettings);
            }
        }
    }
    let mut prompts_seen = serde_json::Map::new();
    let mut options_seen = serde_json::Map::new();
    for prompt in &form.prompts {
        if let Some(id) = prompt.id {
            prompts_seen.insert(id.0.to_string(), now_ms.into());
        }
        for option in &prompt.options {
            if let Some(id) = option.id {
                options_seen.insert(id.0.to_string(), now_ms.into());
            }
        }
    }
    let body = serde_json::json!({
        "onboarding_responses": chosen.iter().map(u64::to_string).collect::<Vec<_>>(),
        "onboarding_prompts_seen": prompts_seen,
        "onboarding_responses_seen": options_seen,
    });
    Ok(body.to_string().into_bytes())
}

/// A stage topic is single-line and short.
fn validate_stage_topic(topic: &str) -> Result<(), Error> {
    if topic.is_empty() || topic.chars().count() > 120 || topic.chars().any(char::is_control) {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// 1 = live, 2 = scheduled to end.
fn validate_stage_privacy_level(privacy_level: u8) -> Result<(), Error> {
    if !(1..=2).contains(&privacy_level) {
        return Err(Error::InvalidChannelSettings);
    }
    Ok(())
}

/// `YYYY-MM-DDTHH:MM:SS` with an optional fractional part and an optional `Z` or
/// `±HH:MM` offset. Only the shape is checked; Discord owns the calendar.
fn validate_event_time(value: &str) -> Result<(), Error> {
    let bytes = value.as_bytes();
    let digits = |start: usize, len: usize| {
        bytes
            .get(start..start + len)
            .is_some_and(|slice| slice.iter().all(u8::is_ascii_digit))
    };
    let shaped = bytes.len() >= 19
        && digits(0, 4)
        && digits(5, 2)
        && digits(8, 2)
        && digits(11, 2)
        && digits(14, 2)
        && digits(17, 2)
        && [(4, b'-'), (7, b'-'), (10, b'T'), (13, b':'), (16, b':')]
            .iter()
            .all(|(index, byte)| bytes[*index] == *byte);
    if !shaped {
        return Err(Error::InvalidChannelSettings);
    }
    let mut rest = &bytes[19..];
    if rest.first() == Some(&b'.') {
        let fraction = rest[1..].iter().take_while(|b| b.is_ascii_digit()).count();
        if fraction == 0 {
            return Err(Error::InvalidChannelSettings);
        }
        rest = &rest[1 + fraction..];
    }
    let offset = match rest.len() {
        0 => true,
        1 => rest[0] == b'Z',
        6 => {
            (rest[0] == b'+' || rest[0] == b'-')
                && rest[1..3].iter().all(u8::is_ascii_digit)
                && rest[3] == b':'
                && rest[4..6].iter().all(u8::is_ascii_digit)
        }
        _ => false,
    };
    if !offset {
        return Err(Error::InvalidChannelSettings);
    }
    Ok(())
}

/// A recurrence rule is checked for shape only: Discord owns the calendar, so a rule that
/// names a real weekday and a real frequency is accepted and the server decides the rest.
fn validate_recurrence_rule(rule: &pc_model::RecurrenceRule) -> Result<(), Error> {
    validate_event_time(&rule.start)?;
    if let Some(end) = &rule.end {
        validate_event_time(end)?;
        if end < &rule.start {
            return Err(Error::InvalidChannelSettings);
        }
    }
    if rule.frequency > 3 || rule.interval == 0 {
        return Err(Error::InvalidChannelSettings);
    }
    if rule.by_weekday.iter().any(|day| *day > 6)
        || rule.by_month.iter().any(|month| !(1..=12).contains(month))
        || rule
            .by_month_day
            .iter()
            .any(|day| *day == 0 || *day < -1 || *day > 31)
        || rule
            .by_year_day
            .iter()
            .any(|day| *day == 0 || *day < -1 || *day > 364)
        || rule
            .by_n_weekday
            .iter()
            .any(|entry| entry.day > 6 || entry.n == 0 || entry.n < -1 || entry.n > 5)
        || rule.count == Some(0)
    {
        return Err(Error::InvalidChannelSettings);
    }
    Ok(())
}

/// The body both exception writes share. A cancelled occurrence names no time, and a moved
/// one names both ends, so a half-specified exception is refused before it reaches the wire.
fn exception_body(
    scheduled_start_time: Option<String>,
    scheduled_end_time: Option<String>,
    is_canceled: bool,
) -> Result<serde_json::Value, Error> {
    if is_canceled {
        if scheduled_start_time.is_some() || scheduled_end_time.is_some() {
            return Err(Error::InvalidChannelSettings);
        }
    } else {
        let start = scheduled_start_time
            .as_deref()
            .ok_or(Error::InvalidChannelSettings)?;
        validate_event_time(start)?;
        if let Some(end) = &scheduled_end_time {
            validate_event_time(end)?;
            if end.as_str() < start {
                return Err(Error::InvalidChannelSettings);
            }
        }
    }
    let mut body = serde_json::Map::new();
    if let Some(start) = scheduled_start_time {
        body.insert("scheduled_start_time".into(), start.into());
    }
    if let Some(end) = scheduled_end_time {
        body.insert("scheduled_end_time".into(), end.into());
    }
    body.insert("is_canceled".into(), is_canceled.into());
    Ok(serde_json::Value::Object(body))
}

fn validate_emoji_name(name: &str) -> Result<(), Error> {
    let name = name.trim();
    if !(2..=32).contains(&grapheme_count(name))
        || !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
    {
        return Err(Error::InvalidName);
    }
    Ok(())
}

fn validate_sticker_name(name: &str) -> Result<(), Error> {
    if !(2..=30).contains(&grapheme_count(name.trim())) {
        return Err(Error::InvalidName);
    }
    Ok(())
}

fn validate_sticker_description(description: &str) -> Result<(), Error> {
    if grapheme_count(description) > 100 {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// Sticker tags are Discord's autocomplete/suggestion tags (max 200
/// characters): a comma-separated list of emoji and words, not one emoji.
fn validate_sticker_tags(tags: &str) -> Result<(), Error> {
    let tags = tags.trim();
    if tags.is_empty() || grapheme_count(tags) > 200 {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// A soundboard sound name is a single short line: trimmed, 2–32
/// user-perceived characters, no control characters (mirrors the Swift rule).
fn validate_soundboard_name(name: &str) -> Result<(), Error> {
    let name = name.trim();
    if !(2..=32).contains(&grapheme_count(name)) || name.chars().any(char::is_control) {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// A soundboard sound is an already-encoded `data:audio/<type>;base64,` URI.
fn validate_soundboard_audio(data: &str) -> Result<(), Error> {
    let Some(rest) = data.strip_prefix("data:audio/") else {
        return Err(Error::InvalidAudio);
    };
    match rest.split_once(";base64,") {
        Some((subtype, _)) if !subtype.is_empty() => Ok(()),
        _ => Err(Error::InvalidAudio),
    }
}

/// Discord stores the playback volume as a fraction of full scale.
fn validate_soundboard_volume(volume: f64) -> Result<(), Error> {
    if !(0.0..=1.0).contains(&volume) {
        return Err(Error::InvalidChannelSettings);
    }
    Ok(())
}

/// A scheduled event's name is trimmed, 1–100 user-perceived characters with
/// no control characters, mirroring the Swift editor (which trims and refuses
/// an empty name) and Discord's own limit.
fn validate_scheduled_event_name(name: &str) -> Result<(), Error> {
    let name = name.trim();
    if name.is_empty() || grapheme_count(name) > 100 || name.chars().any(char::is_control) {
        return Err(Error::InvalidName);
    }
    Ok(())
}

fn validate_soundboard_emoji_name(name: &str) -> Result<(), Error> {
    if grapheme_count(name.trim()) > 64 {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// Emoji role allow-list as a JSON array of snowflake strings.
fn emoji_roles(roles: Vec<u64>) -> Result<serde_json::Value, Error> {
    if roles.contains(&0) {
        return Err(Error::InvalidId);
    }
    Ok(serde_json::Value::Array(
        roles
            .into_iter()
            .map(|id| serde_json::json!(id.to_string()))
            .collect(),
    ))
}

fn validate_invite_code(code: &str) -> Result<(), Error> {
    if !(2..=64).contains(&code.len())
        || !code
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    {
        return Err(Error::InvalidInviteCode);
    }
    Ok(())
}

/// A guild template code is a short slug of ASCII letters, digits, `-` and `_`.
fn validate_template_code(code: &str) -> Result<(), Error> {
    if !(1..=64).contains(&code.len())
        || !code
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// Discord usernames are lowercase, digits, `.` and `_`.
fn validate_username(name: &str) -> Result<(), Error> {
    if !(2..=32).contains(&name.chars().count())
        || !name
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '.' | '_'))
    {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// A display name may use any printable characters.
fn validate_global_name(name: &str) -> Result<(), Error> {
    if !(1..=32).contains(&name.chars().count()) || name.chars().any(char::is_control) {
        return Err(Error::InvalidName);
    }
    Ok(())
}

/// An avatar is a base64 data URI; the payload itself is not decoded here.
fn validate_avatar_data(data: &str) -> Result<(), Error> {
    if !data.starts_with("data:image/") || !data.contains(";base64,") {
        return Err(Error::InvalidImage);
    }
    Ok(())
}

fn validate_locale(locale: &str) -> Result<(), Error> {
    if locale.is_empty()
        || locale.chars().count() > 35
        || !locale
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_'))
    {
        return Err(Error::InvalidProfile);
    }
    Ok(())
}

/// A custom status is one line of text; only `\n` is allowed as a control character.
fn validate_custom_status_text(text: &str) -> Result<(), Error> {
    if text.chars().count() > 128 || text.chars().any(|c| c != '\n' && c.is_control()) {
        return Err(Error::InvalidProfile);
    }
    Ok(())
}

fn validate_image_data(data: &str) -> Result<(), Error> {
    // Discord group icons are small data URIs; reject anything that is not a
    // bounded image payload rather than forwarding arbitrary bytes.
    if !data.starts_with("data:image/")
        || data.len() > 256 * 1024
        || data.chars().any(char::is_control)
    {
        return Err(Error::InvalidImage);
    }
    Ok(())
}

// Exactly one cursor can be represented in a channel message request.
enum MessageCursor {
    Before(u64),
    After(u64),
    Around(u64),
}

/// One channel override's mute window. `end_time` is an ISO 8601 timestamp;
/// `None` clears the window while keeping the override.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ChannelMuteConfig {
    pub selected_time_window: u64,
    pub end_time: Option<String>,
}

/// One server-settings update. Only the supplied fields change, so a `None` field is
/// absent from the body. The image and channel fields are doubly optional: the outer
/// `None` leaves the setting alone, `Some(None)` clears it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildPatch {
    pub name: Option<String>,
    /// A base64 data URI.
    pub icon: Option<Option<String>>,
    pub banner: Option<Option<String>>,
    pub splash: Option<Option<String>>,
    pub description: Option<Option<String>>,
    /// 0 none, 1 low, 2 medium, 3 high, 4 highest.
    pub verification_level: Option<u8>,
    /// 0 all messages, 1 only mentions.
    pub default_message_notifications: Option<u8>,
    /// 0 disabled, 1 members without roles, 2 all members.
    pub explicit_content_filter: Option<u8>,
    pub afk_channel_id: Option<Option<u64>>,
    /// Seconds of inactivity; Discord accepts only its five presets.
    pub afk_timeout: Option<u32>,
    pub system_channel_id: Option<Option<u64>>,
    /// Bit 0 suppresses join notifications, bit 1 boost notifications.
    pub system_channel_flags: Option<u8>,
    /// 0 none, 1 elevated.
    pub mfa_level: Option<u8>,
    pub preferred_locale: Option<String>,
}

/// Discord's five AFK timeouts, in seconds.
pub const AFK_TIMEOUTS: [u32; 5] = [60, 300, 900, 1800, 3600];
/// Discord's ceiling for a server description.
pub const MAX_GUILD_DESCRIPTION: usize = 300;

/// The most badges one catalog may carry. Discord's own list is far shorter, so a larger
/// answer is a malformed one.
pub const MAX_USER_BADGES: usize = 100;

/// One badge from `GET /users/{user}/badges`. The catalog is unofficial, so every field
/// except the id is optional and a badge that cannot be read is dropped rather than
/// rejecting the whole list.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct UserBadge {
    pub badge_id: u32,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    /// Whether the account has earned it. A catalog also lists badges it does not own.
    #[serde(default)]
    pub owned: bool,
    #[serde(default)]
    pub hidden: bool,
    #[serde(default)]
    pub is_earnable: bool,
    /// The first usable artwork URL, in the order Discord prefers them.
    #[serde(default)]
    pub icon_url: Option<String>,
    /// Catalog rarity code (1 common, 2 rare, 3 epic, 5 mythic).
    #[serde(default)]
    pub rarity: Option<u8>,
    #[serde(default)]
    pub current_tier: Option<String>,
    #[serde(default)]
    pub next_tier: Option<String>,
    #[serde(default)]
    pub info_label: Option<String>,
    /// Every level of a tiered badge, lowest first.
    #[serde(default)]
    pub tiers: Vec<UserBadgeTier>,
    /// The count toward the next tier.
    #[serde(default)]
    pub progress: Option<UserBadgeProgress>,
    /// When the account earned it: ISO-8601 text or a Unix number, as Discord sent it.
    #[serde(default)]
    pub obtained_at: Option<String>,
}

/// The most tiers kept for one badge.
pub const MAX_BADGE_TIERS: usize = 24;

/// One level of a tiered badge.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct UserBadgeTier {
    pub key: String,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub icon_url: Option<String>,
    #[serde(default)]
    pub milestone_text: Option<String>,
}

/// How far the account is toward a badge's next tier.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct UserBadgeProgress {
    pub current: f64,
    pub threshold: f64,
    #[serde(default)]
    pub label: Option<String>,
}

fn badge_text(value: &serde_json::Value, key: &str) -> Option<String> {
    value
        .get(key)
        .and_then(|v| v.as_str())
        .filter(|text| !text.is_empty() && text.chars().count() <= 200)
        .map(str::to_owned)
}

/// Discord sends the artwork under three names; take the first that is a usable URL.
fn badge_icon(value: &serde_json::Value) -> Option<String> {
    [
        "simple_icon_raster_url",
        "complex_icon_static_url",
        "simple_icon_url",
    ]
    .iter()
    .find_map(|key| {
        badge_text(value, key).filter(|url| {
            let path = url.split(['?', '#']).next().unwrap_or(url);
            url.starts_with("https://") && !path.to_ascii_lowercase().ends_with(".svg")
        })
    })
}

fn badge_progress(value: &serde_json::Value) -> Option<UserBadgeProgress> {
    let number = |key: &str| {
        let value = value.get(key)?;
        value
            .as_f64()
            .or_else(|| value.as_str()?.trim().parse().ok())
            .filter(|number: &f64| number.is_finite() && *number >= 0.0)
    };
    Some(UserBadgeProgress {
        current: number("current")?,
        threshold: number("threshold").filter(|threshold| *threshold > 0.0)?,
        label: badge_text(value, "progress_helper_text"),
    })
}

/// Read one badge entry. Returns `None` for anything the UI could not render, which is how
/// a single unknown badge is skipped instead of emptying the catalog.
fn user_badge(value: &serde_json::Value) -> Option<UserBadge> {
    let badge_id = value.get("badge_id")?.as_u64()?;
    let badge_id = u32::try_from(badge_id).ok()?;
    let text = |key: &str| badge_text(value, key);
    let flag = |key: &str| value.get(key).and_then(|v| v.as_bool()).unwrap_or(false);
    let list = |key: &str| value.get(key).and_then(|v| v.as_array());
    let tiers = list("tiers")
        .into_iter()
        .flatten()
        .filter_map(|tier| {
            Some(UserBadgeTier {
                key: badge_text(tier, "key")?,
                name: badge_text(tier, "name"),
                icon_url: badge_icon(tier),
                milestone_text: badge_text(tier, "milestone_text"),
            })
        })
        .take(MAX_BADGE_TIERS)
        .collect();
    let obtained_at = text("obtained_at").or_else(|| {
        value
            .get("obtained_at")
            .and_then(|v| v.as_u64())
            .map(|number| number.to_string())
    });
    Some(UserBadge {
        badge_id,
        name: text("name"),
        description: text("description"),
        owned: flag("owned"),
        hidden: flag("hidden"),
        is_earnable: flag("is_earnable"),
        icon_url: badge_icon(value),
        rarity: value
            .get("rarity")
            .and_then(|v| v.as_u64())
            .and_then(|v| u8::try_from(v).ok())
            .filter(|v| matches!(v, 1 | 2 | 3 | 5)),
        current_tier: text("current_tier"),
        next_tier: text("next_tier"),
        info_label: text("info_label"),
        tiers,
        progress: list("progress")
            .into_iter()
            .flatten()
            .find_map(badge_progress),
        obtained_at,
    })
}

/// Unpack a badge catalog. A missing `badges` array is an empty catalog, not an error.
fn user_badges(body: &serde_json::Value) -> Vec<UserBadge> {
    let Some(entries) = body.get("badges").and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    entries
        .iter()
        .take(MAX_USER_BADGES)
        .filter_map(user_badge)
        .collect()
}

/// The most badges one settings write may carry. Discord's own catalog is far shorter.
pub const MAX_BADGE_SETTINGS: usize = 40;
/// Staff is pinned first: it can be neither reordered nor hidden.
pub const PINNED_BADGE: u32 = 22;
/// Nitro tenure can be reordered but not hidden.
pub const UNHIDEABLE_BADGE: u32 = 1;

/// Whether the account may hide one badge. Staff and Nitro tenure are fixed.
pub fn hideable_badge(number: u32) -> bool {
    !matches!(number, PINNED_BADGE | UNHIDEABLE_BADGE)
}

/// The account's own badge display settings: the visible order and the hidden set. Both
/// lists carry catalog numbers, and a badge appears in at most one of them.
#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct BadgeSettings {
    #[serde(default)]
    pub order: Vec<u32>,
    #[serde(default)]
    pub hidden: Vec<u32>,
}

/// Reject a settings write the client would not be able to read back: a zero or repeated
/// badge, a pinned badge in the order, or a badge that cannot be hidden in the hidden set.
fn validate_badge_settings(settings: &BadgeSettings) -> Result<(), Error> {
    let all: Vec<u32> = settings
        .order
        .iter()
        .chain(&settings.hidden)
        .copied()
        .collect();
    if all.len() > MAX_BADGE_SETTINGS || all.contains(&0) {
        return Err(Error::InvalidBadgeSettings);
    }
    if settings.order.contains(&PINNED_BADGE) {
        return Err(Error::InvalidBadgeSettings);
    }
    if settings.hidden.iter().any(|id| !hideable_badge(*id)) {
        return Err(Error::InvalidBadgeSettings);
    }
    if all
        .iter()
        .enumerate()
        .any(|(index, id)| all[..index].contains(id))
    {
        return Err(Error::InvalidBadgeSettings);
    }
    Ok(())
}

/// Discord's ceiling for the traits a guild profile may carry.
pub const MAX_GUILD_PROFILE_TRAITS: usize = 5;

/// One badge on a guild profile, e.g. "Community" or "Verified". Discord sends them with a
/// position, and the list is only meaningful in that order.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct GuildProfileTrait {
    pub label: String,
    #[serde(default)]
    pub emoji_name: Option<String>,
    #[serde(default)]
    pub emoji_id: Option<pc_model::Snowflake>,
    #[serde(default)]
    pub emoji_animated: bool,
    #[serde(default)]
    pub position: u8,
}

/// `GET /guilds/{guild}/profile`: the public-facing card of a guild, which is a different
/// resource from the guild settings object. `brand_color` is decoded from the `#rrggbb`
/// string Discord sends.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct GuildProfile {
    pub id: pc_model::Snowflake,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub icon_hash: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(
        default,
        rename = "brand_color_primary",
        deserialize_with = "brand_color_field"
    )]
    pub brand_color: Option<u32>,
    #[serde(default)]
    pub traits: Vec<GuildProfileTrait>,
    #[serde(default)]
    pub online_count: Option<u64>,
    #[serde(default)]
    pub member_count: Option<u64>,
}

/// Read `#rrggbb` into `0xRRGGBB`. Anything else is a malformed profile rather than a
/// colour the UI could guess at.
fn brand_color(value: &str) -> Option<u32> {
    let hex = value.strip_prefix('#')?;
    if hex.len() != 6 || !hex.chars().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    u32::from_str_radix(hex, 16).ok()
}

/// Discord sends the brand colour as a `#rrggbb` string, so the field needs its own reader.
fn brand_color_field<'de, D>(deserializer: D) -> Result<Option<u32>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let raw = <Option<String> as serde::Deserialize>::deserialize(deserializer)?;
    match raw {
        None => Ok(None),
        Some(text) => brand_color(&text)
            .map(Some)
            .ok_or_else(|| serde::de::Error::custom("brand colour is not #rrggbb")),
    }
}

impl GuildPatch {
    /// Validate the patch and build the PATCH body.
    pub fn body(&self) -> Result<serde_json::Value, Error> {
        let mut fields = serde_json::Map::new();
        if let Some(name) = &self.name {
            if !(2..=100).contains(&name.chars().count()) || name.chars().any(char::is_control) {
                return Err(Error::InvalidName);
            }
            fields.insert("name".into(), name.clone().into());
        }
        for (key, value) in [
            ("icon", &self.icon),
            ("banner", &self.banner),
            ("splash", &self.splash),
        ] {
            if let Some(value) = value {
                if let Some(data) = value {
                    validate_avatar_data(data)?;
                }
                fields.insert(key.into(), value.clone().into());
            }
        }
        if let Some(description) = &self.description {
            if let Some(text) = description
                && (text.chars().count() > MAX_GUILD_DESCRIPTION
                    || text.chars().any(|c| c.is_control() && c != '\n'))
            {
                return Err(Error::InvalidGuildSettings);
            }
            fields.insert("description".into(), description.clone().into());
        }
        for (key, value, ceiling) in [
            ("verification_level", self.verification_level, 4),
            (
                "default_message_notifications",
                self.default_message_notifications,
                1,
            ),
            ("explicit_content_filter", self.explicit_content_filter, 2),
            ("system_channel_flags", self.system_channel_flags, 3),
            ("mfa_level", self.mfa_level, 1),
        ] {
            if let Some(value) = value {
                if value > ceiling {
                    return Err(Error::InvalidGuildSettings);
                }
                fields.insert(key.into(), value.into());
            }
        }
        if let Some(timeout) = self.afk_timeout {
            if !AFK_TIMEOUTS.contains(&timeout) {
                return Err(Error::InvalidGuildSettings);
            }
            fields.insert("afk_timeout".into(), timeout.into());
        }
        for (key, value) in [
            ("afk_channel_id", &self.afk_channel_id),
            ("system_channel_id", &self.system_channel_id),
        ] {
            if let Some(value) = value {
                if let Some(id) = value {
                    validate_id(*id)?;
                }
                fields.insert(key.into(), value.map(|id| id.to_string()).into());
            }
        }
        if let Some(locale) = &self.preferred_locale {
            validate_locale(locale)?;
            fields.insert("preferred_locale".into(), locale.clone().into());
        }
        if fields.is_empty() {
            return Err(Error::InvalidGuildSettings);
        }
        Ok(serde_json::Value::Object(fields))
    }
}

/// One account settings update. Only the supplied fields change.
#[derive(Debug, Clone, Default)]
pub struct UserSettingsPatch {
    pub status: Option<String>,
    pub custom_status_text: Option<String>,
    pub custom_status_emoji: Option<String>,
    pub clear_custom_status: bool,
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
    pub default_guilds_restricted: Option<bool>,
    /// The guilds whose members cannot DM the account.
    pub restricted_guilds: Option<Vec<u64>>,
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
    pub fn body(self) -> serde_json::Value {
        serde_json::json!({
            "all": self.all,
            "mutual_guilds": self.mutual_guilds,
            "mutual_friends": self.mutual_friends,
        })
    }
}

/// Discord's ceiling for the guilds whose members cannot DM the account.
pub const MAX_RESTRICTED_GUILDS: usize = 200;

impl UserSettingsPatch {
    /// Validate the patch and build the PATCH body. Callers that need the exact
    /// body they sent can build it once and reuse it.
    pub fn body(&self) -> Result<serde_json::Value, Error> {
        if let Some(status) = self.status.as_deref()
            && !matches!(status, "online" | "idle" | "dnd" | "invisible")
        {
            return Err(Error::InvalidProfile);
        }
        if let Some(theme) = self.theme.as_deref()
            && !matches!(theme, "dark" | "light")
        {
            return Err(Error::InvalidProfile);
        }
        if let Some(locale) = self.locale.as_deref() {
            validate_locale(locale)?;
        }
        if let Some(text) = self.custom_status_text.as_deref() {
            validate_custom_status_text(text)?;
        }
        if self
            .custom_status_emoji
            .as_deref()
            .is_some_and(|emoji| emoji.chars().count() > 64)
        {
            return Err(Error::InvalidProfile);
        }
        if self.clear_custom_status
            && (self.custom_status_text.is_some() || self.custom_status_emoji.is_some())
        {
            return Err(Error::InvalidProfile);
        }
        let mut fields = serde_json::Map::new();
        if let Some(status) = &self.status {
            fields.insert("status".into(), status.clone().into());
        }
        if let Some(theme) = &self.theme {
            fields.insert("theme".into(), theme.clone().into());
        }
        if let Some(locale) = &self.locale {
            fields.insert("locale".into(), locale.clone().into());
        }
        if self.clear_custom_status {
            fields.insert("custom_status".into(), serde_json::Value::Null);
        } else if self.custom_status_text.is_some() || self.custom_status_emoji.is_some() {
            let mut custom = serde_json::Map::new();
            if let Some(text) = &self.custom_status_text {
                custom.insert("text".into(), text.clone().into());
            }
            if let Some(emoji) = &self.custom_status_emoji {
                custom.insert("emoji_name".into(), emoji.clone().into());
            }
            fields.insert("custom_status".into(), serde_json::Value::Object(custom));
        }
        for (key, value) in [
            ("message_display_compact", self.message_display_compact),
            ("inline_attachment_media", self.inline_attachment_media),
            ("render_embeds", self.render_embeds),
            ("gif_auto_play", self.gif_auto_play),
            ("animate_emoji", self.animate_emoji),
            ("default_guilds_restricted", self.default_guilds_restricted),
            (
                "allow_accessibility_detection",
                self.allow_accessibility_detection,
            ),
            ("detect_platform_accounts", self.detect_platform_accounts),
            ("passwordless", self.passwordless),
            ("contact_sync_enabled", self.contact_sync_enabled),
            (
                "activity_joining_restricted",
                self.activity_joining_restricted,
            ),
            ("view_nsfw_guilds", self.view_nsfw_guilds),
            ("view_nsfw_commands", self.view_nsfw_commands),
            ("developer_mode", self.developer_mode),
            ("disable_games_tab", self.disable_games_tab),
            ("enable_tts_command", self.enable_tts_command),
            (
                "stream_notifications_enabled",
                self.stream_notifications_enabled,
            ),
            ("show_current_game", self.show_current_game),
        ] {
            if let Some(value) = value {
                fields.insert(key.into(), value.into());
            }
        }
        if let Some(level) = self.explicit_content_filter {
            if level > 2 {
                return Err(Error::InvalidProfile);
            }
            fields.insert("explicit_content_filter".into(), level.into());
        }
        if let Some(flags) = self.friend_source_flags {
            fields.insert("friend_source_flags".into(), flags.body());
        }
        if let Some(guilds) = &self.restricted_guilds {
            if guilds.len() > MAX_RESTRICTED_GUILDS
                || guilds.contains(&0)
                || guilds
                    .iter()
                    .collect::<std::collections::HashSet<_>>()
                    .len()
                    != guilds.len()
            {
                return Err(Error::InvalidProfile);
            }
            fields.insert(
                "restricted_guilds".into(),
                serde_json::json!(guilds.iter().map(u64::to_string).collect::<Vec<_>>()),
            );
        }
        if fields.is_empty() {
            return Err(Error::InvalidProfile);
        }
        Ok(serde_json::Value::Object(fields))
    }
}

#[derive(Clone, Copy)]
enum RequestIdentity {
    Account(Option<pc_identity::MessageContext>),
    Anonymous,
}

#[derive(Clone, Copy)]
enum ResponsePolicy {
    RetryRateLimit,
    Once,
    BoundedOnce(usize),
}

impl ResponsePolicy {
    /// Reuse the parser budgets at the streaming boundary. The parser still
    /// checks untrusted responses supplied by external Http implementations.
    fn body_limit(self, path: &str) -> Option<u32> {
        let bytes = match self {
            Self::BoundedOnce(max) => max,
            _ => match path {
                game_catalog::ROUTE => game_catalog::MAX_BYTES,
                "/users/@me/settings-proto/1" | emoji_frecency::FRECENCY_SETTINGS_ROUTE => {
                    guild_folders::MAX_SETTINGS_RESPONSE
                }
                _ => account_profile::response_limit(path)?,
            },
        };
        u32::try_from(bytes.min(pc_transport::MAX_HTTP_BODY_BYTES)).ok()
    }
}

/// Activity counters for the Diagnostics report: requests this process presented since
/// launch. Process-lifetime only, never persisted.
static REST_REQUESTS: AtomicU64 = AtomicU64::new(0);
static TYPING_SIGNALS: AtomicU64 = AtomicU64::new(0);

/// A snapshot of [`http_activity`].
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct HttpActivityCounters {
    /// Wire attempts sent, retries included.
    pub rest_requests: u64,
    /// Typing signals successfully sent.
    pub typing_signals: u64,
}

/// This process's HTTP activity since launch.
pub fn http_activity() -> HttpActivityCounters {
    HttpActivityCounters {
        rest_requests: REST_REQUESTS.load(Ordering::Relaxed),
        typing_signals: TYPING_SIGNALS.load(Ordering::Relaxed),
    }
}

/// What a remote logout attempt established. `Rejected` carries the HTTP status;
/// `Unknown` means no answer arrived (timeout or transport failure), so the session
/// may still be live server-side even though the local one is gone.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LogoutOutcome {
    Confirmed,
    Rejected(u16),
    Unknown,
}

impl LogoutOutcome {
    pub fn from_status(status: u16) -> Self {
        if (200..300).contains(&status) {
            Self::Confirmed
        } else {
            Self::Rejected(status)
        }
    }
}

pub struct HttpClient {
    transport: Arc<dyn Http>,
    token: String,
    rates: Mutex<Rates>,
    restrictions: Mutex<restrictions::Restrictions>,
    cancelled: tokio::sync::watch::Sender<bool>,
    identity: Arc<pc_identity::Identity>,
}
impl HttpClient {
    pub fn new(transport: Arc<dyn Http>, token: String) -> Self {
        Self {
            transport,
            token,
            rates: Mutex::new(Rates::default()),
            restrictions: Mutex::new(restrictions::Restrictions::default()),
            cancelled: tokio::sync::watch::channel(false).0,
            identity: Arc::new(pc_identity::Identity::new()),
        }
    }
    /// Replaces the identity every request describes itself with. The default is the
    /// machine's own, so this exists for a caller that wants one launch id shared with the
    /// Gateway rather than a second one made here.
    pub fn with_identity(mut self, identity: Arc<pc_identity::Identity>) -> Self {
        self.identity = identity;
        self
    }
    pub fn identity(&self) -> &pc_identity::Identity {
        &self.identity
    }
    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
    }
    /// The headers every signed-in request carries, so all of them describe the same
    /// client (see `pc_identity`). Writes also carry the page `Origin`, as the desktop
    /// client's own writes do; reads do not.
    fn account_headers(&self, method: &str, content_type: &str) -> Vec<HttpHeader> {
        let mut headers = vec![
            HttpHeader {
                name: "Authorization".into(),
                value: self.token.clone(),
            },
            HttpHeader {
                name: "Content-Type".into(),
                value: content_type.into(),
            },
            HttpHeader {
                name: "User-Agent".into(),
                value: pc_identity::user_agent(),
            },
            HttpHeader {
                name: "X-Super-Properties".into(),
                value: self.identity.super_properties(),
            },
            HttpHeader {
                name: "X-Discord-Locale".into(),
                value: pc_identity::discord_locale().into(),
            },
            HttpHeader {
                name: "X-Discord-Timezone".into(),
                value: pc_identity::timezone().into(),
            },
            HttpHeader {
                name: "Accept-Language".into(),
                value: pc_identity::accept_language(),
            },
            HttpHeader {
                name: "Referer".into(),
                value: "https://discord.com/channels/@me".into(),
            },
            HttpHeader {
                name: "Accept".into(),
                value: "*/*".into(),
            },
            HttpHeader {
                name: "X-Debug-Options".into(),
                value: "bugReporterEnabled".into(),
            },
            HttpHeader {
                name: "sec-fetch-dest".into(),
                value: "empty".into(),
            },
            HttpHeader {
                name: "sec-fetch-mode".into(),
                value: "cors".into(),
            },
            HttpHeader {
                name: "sec-fetch-site".into(),
                value: "same-origin".into(),
            },
        ];
        headers.extend(
            pc_identity::client_hints()
                .into_iter()
                .map(|(name, value)| HttpHeader {
                    name: name.into(),
                    value,
                }),
        );
        headers.push(HttpHeader {
            name: "priority".into(),
            value: "u=1, i".into(),
        });
        if let Some(installation) = pc_identity::installation_id() {
            headers.push(HttpHeader {
                name: "X-Installation-ID".into(),
                value: installation,
            });
        }
        if !matches!(method, "GET" | "HEAD") {
            headers.push(HttpHeader {
                name: "Origin".into(),
                value: "https://discord.com".into(),
            });
        }
        headers
    }
    /// Asks Discord to revoke this session, once, without retrying: a rate-limited or
    /// timed-out logout stays exactly that — reported, not repeated. The outcome is
    /// classified for the caller; local sign-out happens regardless of it, and only
    /// `Confirmed` may be presented as a remote revocation.
    pub async fn logout(&self) -> LogoutOutcome {
        let answered = tokio::time::timeout(
            Duration::from_secs(5),
            self.transport.send(HttpRequest {
                method: "POST".into(),
                url: "https://discord.com/api/v9/auth/logout".into(),
                headers: self.account_headers("POST", "application/json"),
                body: Some(b"{}".to_vec()),
                timeout_ms: Some(5000),
                response_limit: None,
            }),
        )
        .await;
        match answered {
            Ok(Ok(response)) => LogoutOutcome::from_status(response.status),
            // Timeout or transport failure: the server may or may not have revoked.
            _ => LogoutOutcome::Unknown,
        }
    }
    pub async fn current_user(&self) -> Result<pc_model::User, Error> {
        self.request("GET", "/users/@me".into(), None).await
    }
    pub async fn user_settings(&self) -> Result<serde_json::Value, Error> {
        self.request("GET", "/users/@me/settings-proto/1".into(), None)
            .await
    }
    /// Every place the account is signed in.
    pub async fn active_sessions(&self) -> Result<Vec<ActiveSession>, Error> {
        self.request("GET", "/users/@me/sessions".into(), None)
            .await
    }
    /// End one signed-in session. The id is the hash the session list reports.
    pub async fn revoke_session(&self, session: &str) -> Result<(), Error> {
        validate_session_id(session)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/users/@me/sessions/{session}"), None)
            .await?;
        Ok(())
    }
    /// Every application the account has authorized.
    pub async fn authorized_applications(&self) -> Result<Vec<AuthorizedApplication>, Error> {
        self.request("GET", "/oauth2/tokens".into(), None).await
    }
    /// Revoke one authorized application.
    pub async fn revoke_authorized_application(&self, id: u64) -> Result<(), Error> {
        validate_id(id)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/oauth2/tokens/{id}"), None)
            .await?;
        Ok(())
    }
    /// Every application the client can launch as an embedded activity.
    pub async fn embedded_applications(
        &self,
        guild: Option<u64>,
    ) -> Result<Vec<EmbeddedApplication>, Error> {
        #[derive(serde::Deserialize)]
        struct Shelf {
            applications: Vec<EmbeddedApplication>,
        }
        let path = match guild {
            Some(id) => {
                validate_id(id)?;
                format!("/activities/shelf?guild_id={id}")
            }
            None => "/activities/shelf".into(),
        };
        let shelf: Shelf = self.request("GET", path, None).await?;
        Ok(shelf.applications)
    }
    /// Create the invite that launches one embedded activity in a channel.
    /// `target_type` 2 is `EMBEDDED_APPLICATION`.
    pub async fn create_activity_invite(
        &self,
        channel: u64,
        application: u64,
        max_age: u32,
        max_uses: u32,
    ) -> Result<ActivityInvite, Error> {
        validate_activity_invite(channel, application, max_age, max_uses)?;
        let body = serde_json::json!({
            "max_age": max_age,
            "max_uses": max_uses,
            "target_type": 2,
            "target_application_id": application.to_string(),
        });
        let invite: ActivityInvite = self
            .request(
                "POST",
                format!("/channels/{channel}/invites"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        if validate_invite_code(&invite.code).is_err()
            || invite
                .target_application_id()
                .is_some_and(|id| id != application)
        {
            return Err(Error::InvalidResponse);
        }
        Ok(invite)
    }
    /// Modify the authenticated user's profile. Only the supplied fields change.
    pub async fn modify_current_user(
        &self,
        username: Option<String>,
        global_name: Option<String>,
        avatar: Option<String>,
        clear_avatar: bool,
    ) -> Result<pc_model::User, Error> {
        if avatar.is_some() && clear_avatar {
            return Err(Error::InvalidImage);
        }
        let mut fields = serde_json::Map::new();
        if let Some(name) = username {
            validate_username(&name)?;
            fields.insert("username".into(), name.into());
        }
        if let Some(name) = global_name {
            validate_global_name(&name)?;
            fields.insert("global_name".into(), name.into());
        }
        if let Some(data) = avatar {
            validate_avatar_data(&data)?;
            fields.insert("avatar".into(), data.into());
        }
        if clear_avatar {
            fields.insert("avatar".into(), serde_json::Value::Null);
        }
        if fields.is_empty() {
            return Err(Error::InvalidProfile);
        }
        self.request(
            "PATCH",
            "/users/@me".into(),
            Some(serde_json::Value::Object(fields).to_string().into_bytes()),
        )
        .await
    }
    /// Modify only the supplied account settings. Returns the updated settings JSON.
    pub async fn modify_user_settings(
        &self,
        patch: UserSettingsPatch,
    ) -> Result<serde_json::Value, Error> {
        self.modify_user_settings_body(patch.body()?).await
    }
    /// Send an already-validated settings body. Callers that fold the change into
    /// a local projection reuse the body they built instead of rebuilding it.
    pub async fn modify_user_settings_body(
        &self,
        body: serde_json::Value,
    ) -> Result<serde_json::Value, Error> {
        self.request(
            "PATCH",
            "/users/@me/settings".into(),
            Some(body.to_string().into_bytes()),
        )
        .await
    }
    /// Modify only the supplied fields of one channel override. Returns the updated guild settings JSON.
    #[allow(clippy::too_many_arguments)]
    pub async fn update_channel_notifications(
        &self,
        guild: u64,
        channel: u64,
        message_notifications: Option<pc_account::NotificationLevel>,
        muted: Option<bool>,
        mute_config: Option<ChannelMuteConfig>,
        clear_mute_config: bool,
        suppress_everyone: Option<bool>,
        suppress_roles: Option<bool>,
    ) -> Result<serde_json::Value, Error> {
        let mut fields = serde_json::Map::new();
        if let Some(level) = message_notifications {
            fields.insert("message_notifications".into(), level.raw().into());
        }
        if let Some(value) = muted {
            fields.insert("muted".into(), value.into());
        }
        if clear_mute_config && mute_config.is_some() {
            return Err(Error::InvalidChannelSettings);
        }
        if clear_mute_config {
            fields.insert("mute_config".into(), serde_json::Value::Null);
        } else if let Some(config) = mute_config {
            if config
                .end_time
                .as_ref()
                .is_some_and(|end| end.is_empty() || end.chars().any(char::is_control))
            {
                return Err(Error::InvalidChannelSettings);
            }
            fields.insert(
                "mute_config".into(),
                serde_json::json!({
                    "selected_time_window": config.selected_time_window,
                    "end_time": config.end_time,
                }),
            );
        }
        if let Some(value) = suppress_everyone {
            fields.insert("suppress_everyone".into(), value.into());
        }
        if let Some(value) = suppress_roles {
            fields.insert("suppress_roles".into(), value.into());
        }
        if fields.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        let body = serde_json::json!({"channel_overrides": {channel.to_string(): fields}});
        // Guild 0 names direct and group messages, which Discord addresses as `@me`.
        let scope = if guild == 0 {
            "@me".to_owned()
        } else {
            guild.to_string()
        };
        self.request(
            "PATCH",
            format!("/users/@me/guilds/{scope}/settings"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }
    pub async fn private_channels(&self) -> Result<Vec<pc_model::Channel>, Error> {
        self.request("GET", "/users/@me/channels".into(), None)
            .await
    }
    /// Send a request to one user. An existing incoming request may be accepted by Discord.
    pub async fn send_friend_request(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        self.put_relationship(own_id, user_id, b"{}").await
    }
    /// Send a friend request to the account with this username (new-style, no discriminator).
    pub async fn send_friend_request_by_username(&self, username: &str) -> Result<(), Error> {
        let username = username.trim().trim_start_matches('@');
        if username.is_empty()
            || username.chars().count() > MAX_USERNAME_CHARS
            || username
                .chars()
                .any(|c| c.is_control() || c.is_whitespace())
        {
            return Err(Error::InvalidName);
        }
        self.request(
            "POST",
            "/users/@me/relationships".into(),
            Some(
                serde_json::json!({"username": username, "discriminator": null})
                    .to_string()
                    .into_bytes(),
            ),
        )
        .await
    }
    /// Accept one incoming request. The caller must establish that it is incoming;
    /// the server route also creates a request if none exists.
    pub async fn accept_friend_request(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        self.put_relationship(own_id, user_id, b"{}").await
    }
    /// Remove a friend, cancel or reject a request, or unblock one user.
    pub async fn remove_relationship(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        validate_target(own_id, user_id)?;
        self.request(
            "DELETE",
            format!("/users/@me/relationships/{user_id}"),
            None,
        )
        .await
    }
    /// Block one user.
    pub async fn block_user(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        self.put_relationship(own_id, user_id, br#"{"type":2}"#)
            .await
    }
    /// The badge catalog of one user, or of the authenticated account when `user` is `None`.
    /// A badge that cannot be read is dropped, so one unknown entry does not empty the list.
    pub async fn user_badges(&self, user: Option<u64>) -> Result<Vec<UserBadge>, Error> {
        let path = match user {
            Some(user) => {
                validate_id(user)?;
                format!("/users/{user}/badges")
            }
            None => "/users/@me/badges".to_owned(),
        };
        let body: serde_json::Value = self.request("GET", path, None).await?;
        Ok(user_badges(&body))
    }

    /// Reordering replaces the entire visible/hidden set. Require complete, distinct
    /// ownership records before offering edits; public profile reads remain tolerant.
    pub async fn editable_badges(&self) -> Result<Vec<UserBadge>, Error> {
        let body: serde_json::Value = self
            .request("GET", "/users/@me/badges".to_owned(), None)
            .await?;
        let entries = body
            .get("badges")
            .and_then(|v| v.as_array())
            .ok_or(Error::InvalidResponse)?;
        if entries.len() > MAX_USER_BADGES {
            return Err(Error::InvalidResponse);
        }
        let mut owned = Vec::new();
        let mut seen = std::collections::HashSet::new();
        for entry in entries {
            let is_owned = match entry.get("owned") {
                None => false,
                Some(flag) => flag.as_bool().ok_or(Error::InvalidResponse)?,
            };
            if !is_owned {
                continue;
            }
            let badge = user_badge(entry).ok_or(Error::InvalidResponse)?;
            if badge.badge_id == 0
                || !seen.insert(badge.badge_id)
                || entry.get("hidden").is_some_and(|v| !v.is_boolean())
                || (badge.hidden && !hideable_badge(badge.badge_id))
            {
                return Err(Error::InvalidResponse);
            }
            owned.push(badge);
        }
        if owned
            .iter()
            .filter(|badge| badge.badge_id != PINNED_BADGE)
            .count()
            > MAX_BADGE_SETTINGS
        {
            return Err(Error::InvalidResponse);
        }
        Ok(owned)
    }

    /// Ring the other side of a direct-message call. `recipient` names one member of a group
    /// conversation; `None` rings everyone in it. The route is unofficial, so a failure is
    /// reported rather than retried — a repeated ring would ring twice.
    pub async fn ring_call(&self, channel: u64, recipient: Option<u64>) -> Result<(), Error> {
        validate_id(channel)?;
        if let Some(recipient) = recipient {
            validate_id(recipient)?;
        }
        let body = match recipient {
            Some(recipient) => serde_json::json!({ "recipients": [recipient.to_string()] }),
            None => serde_json::json!({ "recipients": null }),
        };
        let _: serde_json::Value = self
            .request_once(
                "POST",
                format!("/channels/{channel}/call/ring"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Stop ringing a direct-message call. The body is empty: Discord stops every ring the
    /// account started in that channel.
    pub async fn stop_ringing(&self, channel: u64) -> Result<(), Error> {
        validate_id(channel)?;
        let _: serde_json::Value = self
            .request(
                "POST",
                format!("/channels/{channel}/call/stop-ringing"),
                Some(b"{}".to_vec()),
            )
            .await?;
        Ok(())
    }

    /// Write the account's own badge display settings. The route answers with the stored
    /// settings, but the client already knows them, so the validated input is returned.
    pub async fn save_badge_settings(
        &self,
        settings: BadgeSettings,
    ) -> Result<BadgeSettings, Error> {
        validate_badge_settings(&settings)?;
        let body = serde_json::json!({
            "display_order": settings.order,
            "hidden_badges": settings.hidden,
        });
        let _: serde_json::Value = self
            .request(
                "PATCH",
                "/users/@me/badges/settings".to_owned(),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(settings)
    }

    /// The public profile of one guild: its description, brand colour, badges and counts.
    /// This is a different resource from the guild settings object, so it is a separate
    /// request rather than a field on `Guild`.
    pub async fn guild_profile(&self, guild: u64) -> Result<GuildProfile, Error> {
        validate_id(guild)?;
        let body: serde_json::Value = self
            .request("GET", format!("/guilds/{guild}/profile"), None)
            .await?;
        let mut profile: GuildProfile =
            serde_json::from_value(body).map_err(|_| Error::InvalidResponse)?;
        if profile.id.0 != guild {
            return Err(Error::InvalidResponse);
        }
        if profile.name.chars().count() > 100
            || profile
                .description
                .as_ref()
                .is_some_and(|text| text.chars().count() > MAX_GUILD_DESCRIPTION)
            || profile.traits.len() > MAX_GUILD_PROFILE_TRAITS
        {
            return Err(Error::InvalidResponse);
        }
        // Discord sends the traits out of order, so sort by position and then require the
        // positions to be a dense 0..n run. A gap means the payload is not what it claims.
        profile.traits.sort_by_key(|value| value.position);
        if profile
            .traits
            .iter()
            .enumerate()
            .any(|(index, value)| usize::from(value.position) != index)
        {
            return Err(Error::InvalidResponse);
        }
        Ok(profile)
    }

    /// Ignore one user: their messages are hidden without blocking them, so they can still
    /// send friend requests and see the account. The state lives on the relationship, which
    /// reports it as `user_ignored`.
    pub async fn ignore_user(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        validate_target(own_id, user_id)?;
        self.request(
            "PUT",
            format!("/users/@me/relationships/{user_id}/ignore"),
            None,
        )
        .await
    }
    /// Stop ignoring one user.
    pub async fn unignore_user(&self, own_id: u64, user_id: u64) -> Result<(), Error> {
        validate_target(own_id, user_id)?;
        self.request(
            "DELETE",
            format!("/users/@me/relationships/{user_id}/ignore"),
            None,
        )
        .await
    }
    async fn put_relationship(&self, own_id: u64, user_id: u64, body: &[u8]) -> Result<(), Error> {
        validate_target(own_id, user_id)?;
        self.request(
            "PUT",
            format!("/users/@me/relationships/{user_id}"),
            Some(body.to_vec()),
        )
        .await
    }
    /// Set or clear the account's private note about one user. An empty note clears it.
    /// Returns the note the server stored.
    pub async fn set_user_note(
        &self,
        own_id: u64,
        user_id: u64,
        note: &str,
    ) -> Result<String, Error> {
        validate_target(own_id, user_id)?;
        if note.chars().count() > MAX_NOTE_CHARS || note.chars().any(char::is_control) {
            return Err(Error::InvalidName);
        }
        let body: serde_json::Value = self
            .request(
                "PUT",
                format!("/users/@me/notes/{user_id}"),
                Some(serde_json::json!({"note": note}).to_string().into_bytes()),
            )
            .await?;
        match body.get("note").and_then(serde_json::Value::as_str) {
            Some(stored) => Ok(stored.to_owned()),
            None => Err(Error::InvalidResponse),
        }
    }
    /// Create or open one DM; no message is sent. Returns the server channel.
    pub async fn open_dm(&self, own_id: u64, user_id: u64) -> Result<pc_model::Channel, Error> {
        validate_target(own_id, user_id)?;
        let channel: pc_model::Channel = self
            .request(
                "POST",
                "/users/@me/channels".into(),
                Some(
                    serde_json::json!({"recipients": [user_id.to_string()]})
                        .to_string()
                        .into_bytes(),
                ),
            )
            .await?;
        if channel.id.0 == 0 || channel.kind != pc_model::ChannelType::Dm {
            return Err(Error::InvalidResponse);
        }
        Ok(channel)
    }
    pub async fn guild_channels(&self, id: u64) -> Result<Vec<pc_model::Channel>, Error> {
        self.request("GET", format!("/guilds/{id}/channels"), None)
            .await
    }
    /// Guild custom emoji. Unavailable emoji are kept so the picker can show them disabled.
    pub async fn guild_emojis(&self, guild: u64) -> Result<Vec<pc_model::GuildEmoji>, Error> {
        self.request("GET", format!("/guilds/{guild}/emojis"), None)
            .await
    }
    /// Create one guild emoji. `image` is a base64 data URI.
    pub async fn create_guild_emoji(
        &self,
        guild: u64,
        name: String,
        image: String,
        roles: Option<Vec<u64>>,
    ) -> Result<pc_model::GuildEmoji, Error> {
        validate_id(guild)?;
        validate_emoji_name(&name)?;
        if image.is_empty() {
            return Err(Error::InvalidImage);
        }
        let mut body = serde_json::Map::new();
        body.insert("name".into(), name.into());
        body.insert("image".into(), image.into());
        if let Some(roles) = roles {
            body.insert("roles".into(), emoji_roles(roles)?);
        }
        self.request(
            "POST",
            format!("/guilds/{guild}/emojis"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }
    /// Modify one guild emoji. At least one field is required.
    pub async fn modify_guild_emoji(
        &self,
        guild: u64,
        emoji: u64,
        name: Option<String>,
        roles: Option<Vec<u64>>,
    ) -> Result<pc_model::GuildEmoji, Error> {
        validate_id(guild)?;
        validate_id(emoji)?;
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            validate_emoji_name(&name)?;
            body.insert("name".into(), name.into());
        }
        if let Some(roles) = roles {
            body.insert("roles".into(), emoji_roles(roles)?);
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/guilds/{guild}/emojis/{emoji}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }
    /// Delete one guild emoji.
    pub async fn delete_guild_emoji(&self, guild: u64, emoji: u64) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(emoji)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/guilds/{guild}/emojis/{emoji}"), None)
            .await?;
        Ok(())
    }
    /// Guild stickers. Unavailable stickers are dropped: Discord rejects sending them.
    pub async fn guild_stickers(&self, guild: u64) -> Result<Vec<pc_model::Sticker>, Error> {
        let stickers: Vec<pc_model::Sticker> = self
            .request("GET", format!("/guilds/{guild}/stickers"), None)
            .await?;
        Ok(stickers
            .into_iter()
            .filter(|sticker| sticker.available)
            .collect())
    }
    /// The preview still of one screen stream. `key` is the stream key Discord handed out, in
    /// the `guild:<guild>:<channel>:<user>` or `call:<channel>:<user>` shape.
    ///
    /// The response is a URL rather than an image, so it is validated here: only Discord's own
    /// CDN below `/streams/{key}/` with a hex hash is accepted, and anything else is refused
    /// instead of being handed to an image loader.
    pub async fn stream_preview(&self, key: &str) -> Result<String, Error> {
        validate_stream_key(key)?;
        #[derive(serde::Deserialize)]
        struct Preview {
            url: String,
        }
        let preview: Preview = self
            .request("GET", format!("/streams/{key}/preview"), None)
            .await?;
        stream_preview_url(&preview.url, key).ok_or(Error::InvalidResponse)
    }
    /// One sticker by id, from either a guild or a global pack. A sticker that is no longer
    /// available is still returned: the caller decides whether it can be sent, and a sticker
    /// that vanished from a guild list is exactly the case this route answers.
    pub async fn sticker(&self, sticker: u64) -> Result<pc_model::Sticker, Error> {
        validate_id(sticker)?;
        let value: pc_model::Sticker = self
            .request("GET", format!("/stickers/{sticker}"), None)
            .await?;
        // A response for another sticker is not the one that was asked for.
        if value.id.0 != sticker || value.name.is_empty() {
            return Err(Error::InvalidResponse);
        }
        Ok(value)
    }
    /// Global sticker packs. Packs are not tied to a guild, so they are the only stickers a
    /// direct message can send. A pack without an id or name is dropped, and so is a sticker
    /// without one, because neither can be rendered or sent.
    pub async fn sticker_packs(&self) -> Result<Vec<pc_model::StickerPack>, Error> {
        #[derive(serde::Deserialize)]
        struct Packs {
            #[serde(default)]
            sticker_packs: Vec<pc_model::StickerPack>,
        }
        let packs: Packs = self.request("GET", "/sticker-packs".into(), None).await?;
        Ok(packs
            .sticker_packs
            .into_iter()
            .filter(|pack| pack.id.0 != 0 && !pack.name.is_empty())
            .map(|mut pack| {
                // Discord omits `pack_id` on the stickers inside a pack, so it is filled in
                // here rather than left for every caller to remember.
                for sticker in &mut pack.stickers {
                    sticker.pack_id = Some(pack.id);
                }
                pack.stickers
                    .retain(|sticker| sticker.id.0 != 0 && !sticker.name.is_empty());
                pack
            })
            .collect())
    }
    /// Create one guild sticker. `image` is a base64 data URI.
    pub async fn create_guild_sticker(
        &self,
        guild: u64,
        name: String,
        description: String,
        tags: String,
        image: String,
    ) -> Result<pc_model::Sticker, Error> {
        validate_id(guild)?;
        validate_sticker_name(&name)?;
        validate_sticker_description(&description)?;
        validate_sticker_tags(&tags)?;
        if image.is_empty() {
            return Err(Error::InvalidImage);
        }
        let body = serde_json::json!({
            "name": name,
            "description": description,
            "tags": tags,
            "file": image
        });
        self.request(
            "POST",
            format!("/guilds/{guild}/stickers"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }
    /// Modify one guild sticker. At least one field is required.
    pub async fn modify_guild_sticker(
        &self,
        guild: u64,
        sticker: u64,
        name: Option<String>,
        description: Option<String>,
        tags: Option<String>,
    ) -> Result<pc_model::Sticker, Error> {
        validate_id(guild)?;
        validate_id(sticker)?;
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            validate_sticker_name(&name)?;
            body.insert("name".into(), name.into());
        }
        if let Some(description) = description {
            validate_sticker_description(&description)?;
            body.insert("description".into(), description.into());
        }
        if let Some(tags) = tags {
            validate_sticker_tags(&tags)?;
            body.insert("tags".into(), tags.into());
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/guilds/{guild}/stickers/{sticker}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }
    /// Delete one guild sticker.
    pub async fn delete_guild_sticker(&self, guild: u64, sticker: u64) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(sticker)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/guilds/{guild}/stickers/{sticker}"),
                None,
            )
            .await?;
        Ok(())
    }
    /// List the sounds the default soundboard offers.
    pub async fn default_soundboard_sounds(&self) -> Result<Vec<pc_model::SoundboardSound>, Error> {
        self.request("GET", "/soundboard-default-sounds".into(), None)
            .await
    }
    /// List one guild's soundboard sounds.
    pub async fn guild_soundboard_sounds(
        &self,
        guild: u64,
    ) -> Result<Vec<pc_model::SoundboardSound>, Error> {
        validate_id(guild)?;
        self.request("GET", format!("/guilds/{guild}/soundboard-sounds"), None)
            .await
    }
    /// Create one guild soundboard sound from an already-loaded audio file.
    pub async fn create_guild_soundboard_sound(
        &self,
        guild: u64,
        name: String,
        sound: String,
        volume: Option<f64>,
        emoji_id: Option<u64>,
        emoji_name: Option<String>,
    ) -> Result<pc_model::SoundboardSound, Error> {
        validate_id(guild)?;
        validate_soundboard_name(&name)?;
        validate_soundboard_audio(&sound)?;
        let mut body = serde_json::Map::new();
        body.insert("name".into(), name.into());
        body.insert("sound".into(), sound.into());
        if let Some(volume) = volume {
            validate_soundboard_volume(volume)?;
            body.insert("volume".into(), volume.into());
        }
        if let Some(emoji_id) = emoji_id {
            validate_id(emoji_id)?;
            body.insert("emoji_id".into(), emoji_id.to_string().into());
        }
        if let Some(emoji_name) = emoji_name {
            validate_soundboard_emoji_name(&emoji_name)?;
            body.insert("emoji_name".into(), emoji_name.into());
        }
        self.request(
            "POST",
            format!("/guilds/{guild}/soundboard-sounds"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }
    /// Modify one guild soundboard sound. At least one field is required.
    pub async fn modify_guild_soundboard_sound(
        &self,
        guild: u64,
        sound: u64,
        name: Option<String>,
        volume: Option<f64>,
        emoji_id: Option<u64>,
        emoji_name: Option<String>,
    ) -> Result<pc_model::SoundboardSound, Error> {
        validate_id(guild)?;
        validate_id(sound)?;
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            validate_soundboard_name(&name)?;
            body.insert("name".into(), name.into());
        }
        if let Some(volume) = volume {
            validate_soundboard_volume(volume)?;
            body.insert("volume".into(), volume.into());
        }
        if let Some(emoji_id) = emoji_id {
            validate_id(emoji_id)?;
            body.insert("emoji_id".into(), emoji_id.to_string().into());
        }
        if let Some(emoji_name) = emoji_name {
            validate_soundboard_emoji_name(&emoji_name)?;
            body.insert("emoji_name".into(), emoji_name.into());
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/guilds/{guild}/soundboard-sounds/{sound}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }
    /// Delete one guild soundboard sound.
    pub async fn delete_guild_soundboard_sound(&self, guild: u64, sound: u64) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(sound)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/guilds/{guild}/soundboard-sounds/{sound}"),
                None,
            )
            .await?;
        Ok(())
    }
    /// Play one sound in a voice channel the caller is connected to.
    pub async fn send_soundboard_sound(&self, channel: u64, sound: u64) -> Result<(), Error> {
        validate_id(channel)?;
        validate_id(sound)?;
        let body = serde_json::json!({ "sound_id": sound.to_string() });
        let _: serde_json::Value = self
            .request(
                "POST",
                format!("/channels/{channel}/send-soundboard-sound"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }
    /// Send one sticker. Discord rejects content alongside `sticker_ids`.
    pub async fn send_sticker(
        &self,
        channel: u64,
        sticker: u64,
        nonce: String,
    ) -> Result<pc_model::Message, Error> {
        let body = serde_json::json!({
            "sticker_ids":[sticker.to_string()],
            "nonce":nonce,
            "enforce_nonce":true
        });
        self.request(
            "POST",
            format!("/channels/{channel}/messages"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }
    /// Active threads visible to the current account in one parent channel.
    pub async fn active_threads(
        &self,
        guild: u64,
        parent: u64,
    ) -> Result<Vec<pc_model::Channel>, Error> {
        #[derive(serde::Deserialize)]
        struct Response {
            threads: Vec<pc_model::Channel>,
            #[serde(default, deserialize_with = "pc_model::lenient::vec")]
            members: Vec<ListedThreadMember>,
        }
        let Response {
            mut threads,
            members,
        } = self
            .request("GET", format!("/guilds/{guild}/threads/active"), None)
            .await?;
        threads.retain(|thread| thread.parent_id.map(|id| id.0) == Some(parent));
        attach_listed_thread_members(threads.iter_mut(), members);
        Ok(threads)
    }
    /// Fetch one public archived page. `before` is an ISO8601 archive timestamp.
    pub async fn public_archived_threads(
        &self,
        parent: u64,
        before: Option<&str>,
        limit: u32,
    ) -> Result<ArchivedThreadsPage, Error> {
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        let mut path = format!("/channels/{parent}/threads/archived/public?limit={limit}");
        if let Some(timestamp) = before {
            path.push_str(&format!("&before={}", encode_query(timestamp)));
        }
        self.archived_threads_page(path).await
    }

    /// Fetch one joined-private archived page. `before` is a thread snowflake.
    pub async fn joined_private_archived_threads(
        &self,
        parent: u64,
        before: Option<u64>,
        limit: u32,
    ) -> Result<ArchivedThreadsPage, Error> {
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        let mut path =
            format!("/channels/{parent}/users/@me/threads/archived/private?limit={limit}");
        if let Some(id) = before {
            path.push_str(&format!("&before={id}"));
        }
        self.archived_threads_page(path).await
    }

    async fn archived_threads_page(&self, path: String) -> Result<ArchivedThreadsPage, Error> {
        let ArchivedThreadsResponse { mut page, members } = self.request("GET", path, None).await?;
        attach_listed_thread_members(
            page.threads.iter_mut().map(|thread| &mut thread.channel),
            members,
        );
        Ok(page)
    }
    pub async fn messages(
        &self,
        channel: u64,
        before: Option<u64>,
        limit: u32,
    ) -> Result<Vec<pc_model::Message>, Error> {
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        self.message_page(channel, before.map(MessageCursor::Before), limit)
            .await
    }
    /// Messages after one message, oldest first. Used to fill the window below a jump target.
    pub async fn messages_after(
        &self,
        channel: u64,
        after: u64,
        limit: u32,
    ) -> Result<Vec<pc_model::Message>, Error> {
        validate_id(channel)?;
        validate_id(after)?;
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        self.message_page(channel, Some(MessageCursor::After(after)), limit)
            .await
    }
    /// A window centred on one message: up to `limit` messages before it, the message
    /// itself, and up to `limit` messages after it, oldest first.
    pub async fn messages_around(
        &self,
        channel: u64,
        around: u64,
        limit: u32,
    ) -> Result<Vec<pc_model::Message>, Error> {
        validate_id(channel)?;
        validate_id(around)?;
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        self.message_page(channel, Some(MessageCursor::Around(around)), limit)
            .await
    }
    async fn message_page(
        &self,
        channel: u64,
        cursor: Option<MessageCursor>,
        limit: u32,
    ) -> Result<Vec<pc_model::Message>, Error> {
        let mut path = format!("/channels/{channel}/messages?limit={limit}");
        match cursor {
            Some(MessageCursor::Before(id)) => path.push_str(&format!("&before={id}")),
            Some(MessageCursor::After(id)) => path.push_str(&format!("&after={id}")),
            Some(MessageCursor::Around(id)) => path.push_str(&format!("&around={id}")),
            None => {}
        }
        let mut messages: Vec<pc_model::Message> = self.request("GET", path, None).await?;
        messages.sort_by_key(|m| m.id.0);
        Ok(messages)
    }
    /// Fetch one 25-result search page. Retry indexing at most three times, with
    /// a maximum individual wait of ten seconds; cancellation interrupts waits.
    pub async fn search_guild(
        &self,
        guild: u64,
        query: &SearchQuery,
    ) -> Result<SearchResultsPage, Error> {
        self.search(format!("/guilds/{guild}/messages/search"), query)
            .await
    }
    pub async fn search_channel(
        &self,
        channel: u64,
        query: &SearchQuery,
    ) -> Result<SearchResultsPage, Error> {
        self.search(format!("/channels/{channel}/messages/search"), query)
            .await
    }
    async fn search(
        &self,
        mut path: String,
        query: &SearchQuery,
    ) -> Result<SearchResultsPage, Error> {
        validate_search(query)?;
        path.push_str(&format!("?limit=25&offset={}", query.offset));
        if let Some(content) = &query.content {
            path.push_str(&format!("&content={}", encode_query(content)));
        }
        for id in &query.author_ids {
            path.push_str(&format!("&author_id={id}"));
        }
        for id in &query.channel_ids {
            path.push_str(&format!("&channel_id={id}"));
        }
        for value in &query.has {
            path.push_str(&format!("&has={}", encode_query(value)));
        }
        if let Some(id) = query.min_id {
            path.push_str(&format!("&min_id={id}"));
        }
        if let Some(id) = query.max_id {
            path.push_str(&format!("&max_id={id}"));
        }
        if let Some(sort) = query.sort_by {
            path.push_str(&format!("&sort_by={}", sort.wire()));
        }
        if let Some(order) = query.sort_order {
            path.push_str(&format!("&sort_order={}", order.wire()));
        }
        if let Some(pinned) = query.pinned {
            path.push_str(&format!("&pinned={pinned}"));
        }
        if let Some(mention) = query.mention {
            path.push_str(&format!("&mention={mention}"));
        }
        if let Some(link) = search_filter(&query.link) {
            path.push_str(&format!("&link={}", encode_query(link)));
        }
        if let Some(embed_type) = &query.embed_type {
            path.push_str(&format!("&embed_type={}", encode_query(embed_type)));
        }
        if let Some(filename) = search_filter(&query.attachment_filename) {
            path.push_str(&format!("&attachment_filename={}", encode_query(filename)));
        }
        if let Some(extension) = search_filter(&query.attachment_extension) {
            path.push_str(&format!(
                "&attachment_extension={}",
                encode_query(extension)
            ));
        }
        if let Some(include_nsfw) = query.include_nsfw {
            path.push_str(&format!("&include_nsfw={include_nsfw}"));
        }
        if let Some(slop) = query.slop {
            path.push_str(&format!("&slop={slop}"));
        }
        let mut cancelled = self.cancelled.subscribe();
        for attempt in 0..=3 {
            match self.request("GET", path.clone(), None).await {
                Err(Error::SearchIndexing { retry_after_ms })
                    if attempt < 3 && retry_after_ms <= 10_000 =>
                {
                    tokio::select! {
                        biased;
                        _ = cancelled.wait_for(|value| *value) => return Err(Error::Cancelled),
                        _ = tokio::time::sleep(Duration::from_millis(retry_after_ms.max(100))) => {}
                    }
                }
                result => return result,
            }
        }
        unreachable!()
    }
    pub async fn pins(&self, channel: u64) -> Result<Vec<pc_model::Message>, Error> {
        #[derive(serde::Deserialize)]
        struct Pin {
            pinned_at: String,
            message: pc_model::Message,
        }
        #[derive(serde::Deserialize)]
        struct Page {
            items: Vec<Pin>,
            has_more: bool,
        }
        let mut result = Vec::new();
        let mut before: Option<String> = None;
        loop {
            let mut path = format!("/channels/{channel}/messages/pins?limit=50");
            if let Some(ref timestamp) = before {
                let encoded: String = timestamp
                    .bytes()
                    .map(|b| {
                        if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
                            (b as char).to_string()
                        } else {
                            format!("%{b:02X}")
                        }
                    })
                    .collect();
                path.push_str(&format!("&before={encoded}"));
            }
            let page: Page = self.request("GET", path, None).await?;
            let next = page.items.last().map(|pin| pin.pinned_at.clone());
            result.extend(page.items.into_iter().map(|pin| pin.message));
            if !page.has_more {
                break;
            }
            if next.is_none() || next == before {
                return Err(Error::InvalidResponse);
            }
            before = next;
        }
        Ok(result)
    }
    pub async fn send_message(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
        silent: bool,
        tts: bool,
    ) -> Result<pc_model::Message, Error> {
        let mut body = serde_json::json!({"content":content,"nonce":nonce,"enforce_nonce":true});
        if let Some(id) = reply_to {
            body["message_reference"] = serde_json::json!({"message_id":id.to_string()});
        }
        apply_message_flags(&mut body, silent, false);
        apply_tts(&mut body, tts);
        self.request_with_context(
            "POST",
            format!("/channels/{channel}/messages"),
            Some(body.to_string().into_bytes()),
            pc_identity::MessageContext::ChatInput,
        )
        .await
    }
    /// Send already-loaded attachments with the same nonce and reply semantics as `send_message`.
    #[allow(clippy::too_many_arguments)]
    pub async fn send_message_with_attachments(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
        files: Vec<UploadAttachment>,
        silent: bool,
        tts: bool,
    ) -> Result<pc_model::Message, Error> {
        self.send_message_with_attachment_progress(
            channel, content, nonce, reply_to, files, silent, tts, None,
        )
        .await
    }
    #[allow(clippy::too_many_arguments)]
    pub async fn send_message_with_attachment_progress(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
        files: Vec<UploadAttachment>,
        silent: bool,
        tts: bool,
        progress: Option<upload::UploadObserver>,
    ) -> Result<pc_model::Message, Error> {
        if *self.cancelled.borrow() {
            return Err(Error::Cancelled);
        }
        let (content_type, body) = multipart_body(content, nonce, reply_to, &files, silent, tts)?;
        self.request_with_retry_policy(
            "POST",
            format!("/channels/{channel}/messages"),
            Some(body),
            &content_type,
            ResponsePolicy::RetryRateLimit,
            RequestIdentity::Account(Some(pc_identity::MessageContext::ChatInput)),
            progress,
        )
        .await
    }
    pub async fn edit_message(
        &self,
        channel: u64,
        message: u64,
        content: String,
    ) -> Result<pc_model::Message, Error> {
        self.request(
            "PATCH",
            format!("/channels/{channel}/messages/{message}"),
            Some(
                serde_json::json!({"content": content})
                    .to_string()
                    .into_bytes(),
            ),
        )
        .await
    }
    /// Acknowledge a channel message for the authenticated user.
    ///
    /// This only sends the request; callers must coordinate local read state and
    /// avoid using it to move the acknowledgement backwards.
    pub async fn acknowledge_message(&self, channel: u64, message: u64) -> Result<(), Error> {
        let _: serde_json::Value = self
            .request(
                "POST",
                format!("/channels/{channel}/messages/{message}/ack"),
                Some(serde_json::json!({"token": null}).to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }
    /// Mark a channel unread from the message after `cursor`: Discord's manual acknowledge,
    /// which moves the read marker back to `cursor`. `mention_count` is the number of pings
    /// past the cursor, which Discord does not work out for a manual acknowledge.
    pub async fn mark_unread(
        &self,
        channel: u64,
        cursor: u64,
        mention_count: u32,
    ) -> Result<(), Error> {
        validate_id(channel)?;
        validate_id(cursor)?;
        let _: serde_json::Value = self
            .request(
                "POST",
                format!("/channels/{channel}/messages/{cursor}/ack"),
                Some(
                    serde_json::json!({"manual": true, "mention_count": mention_count})
                        .to_string()
                        .into_bytes(),
                ),
            )
            .await?;
        Ok(())
    }
    /// Acknowledge several channels in one go, so "mark all as read" reaches Discord instead
    /// of only clearing the local badge.
    ///
    /// `states` pairs each channel with the message to acknowledge. Duplicate channels are
    /// rejected, because Discord would apply them in an unspecified order. The list is sent
    /// in chunks of [`BULK_ACK_CHUNK`]; a failure part-way leaves the earlier chunks applied,
    /// so the caller should refresh read state rather than assume nothing happened.
    ///
    /// Returns how many channels were acknowledged.
    pub async fn acknowledge_bulk(&self, states: &[(u64, u64)]) -> Result<usize, Error> {
        if states.is_empty() || states.len() > MAX_BULK_ACK {
            return Err(Error::InvalidBulkAck);
        }
        let mut seen = HashSet::new();
        for (channel, message) in states {
            validate_id(*channel)?;
            validate_id(*message)?;
            if !seen.insert(*channel) {
                return Err(Error::InvalidBulkAck);
            }
        }
        let mut acknowledged = 0;
        for chunk in states.chunks(BULK_ACK_CHUNK) {
            let read_states: Vec<serde_json::Value> = chunk
                .iter()
                .map(|(channel, message)| {
                    serde_json::json!({
                        "channel_id": channel.to_string(),
                        "message_id": message.to_string(),
                        "read_state_type": 0,
                    })
                })
                .collect();
            let _: serde_json::Value = self
                .request(
                    "POST",
                    "/read-states/ack-bulk".into(),
                    Some(
                        serde_json::json!({"read_states": read_states})
                            .to_string()
                            .into_bytes(),
                    ),
                )
                .await?;
            acknowledged += chunk.len();
        }
        Ok(acknowledged)
    }
    pub async fn delete_message(&self, channel: u64, message: u64) -> Result<(), Error> {
        self.request(
            "DELETE",
            format!("/channels/{channel}/messages/{message}"),
            None,
        )
        .await
    }
    /// Delete several messages in one request. Discord accepts 2 to 100 distinct ids and
    /// refuses messages older than two weeks; the age check is the server's, not ours.
    pub async fn bulk_delete_messages(&self, channel: u64, ids: &[u64]) -> Result<(), Error> {
        validate_id(channel)?;
        if !(2..=MAX_BULK_DELETE).contains(&ids.len()) {
            return Err(Error::InvalidBulkDelete);
        }
        let mut seen = HashSet::new();
        for id in ids {
            if *id == 0 || !seen.insert(*id) {
                return Err(Error::InvalidBulkDelete);
            }
        }
        let body = serde_json::json!({
            "messages": ids.iter().map(|id| id.to_string()).collect::<Vec<_>>(),
        });
        let _: serde_json::Value = self
            .request(
                "POST",
                format!("/channels/{channel}/messages/bulk-delete"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }
    /// Set the authenticated user's normal reaction; emoji is raw Unicode or name:id.
    pub async fn set_reaction(
        &self,
        channel: u64,
        message: u64,
        emoji: String,
        add: bool,
    ) -> Result<(), Error> {
        let encoded = encode_emoji(&emoji);
        self.request(
            if add { "PUT" } else { "DELETE" },
            format!("/channels/{channel}/messages/{message}/reactions/{encoded}/@me"),
            None,
        )
        .await
    }
    /// Set the authenticated user's super (burst) reaction. Discord keeps it apart from the
    /// normal reaction with the same emoji, so adding and removing both name `type=1`.
    pub async fn set_burst_reaction(
        &self,
        channel: u64,
        message: u64,
        emoji: String,
        add: bool,
    ) -> Result<(), Error> {
        let encoded = encode_emoji(&emoji);
        self.request(
            if add { "PUT" } else { "DELETE" },
            format!("/channels/{channel}/messages/{message}/reactions/{encoded}/@me?type=1"),
            None,
        )
        .await
    }
    /// The users who reacted with one emoji, newest first. `after` pages past the last id
    /// of the previous page, which is how a long reaction list is walked.
    pub async fn reaction_users(
        &self,
        channel: u64,
        message: u64,
        emoji: String,
        after: Option<u64>,
        limit: u32,
    ) -> Result<Vec<pc_model::User>, Error> {
        validate_id(channel)?;
        validate_id(message)?;
        if emoji.trim().is_empty() || !(1..=100).contains(&limit) {
            return Err(Error::InvalidId);
        }
        if let Some(after) = after {
            validate_id(after)?;
        }
        let encoded = encode_emoji(&emoji);
        let mut path =
            format!("/channels/{channel}/messages/{message}/reactions/{encoded}?limit={limit}");
        if let Some(after) = after {
            path.push_str(&format!("&after={after}"));
        }
        self.request("GET", path, None).await
    }
    /// `POST /attachments/refresh-urls`: re-signs expired attachment URLs, at most 50 per
    /// request. Returns `(original, refreshed)` pairs in server order.
    pub async fn refresh_attachment_urls(
        &self,
        urls: &[String],
    ) -> Result<Vec<(String, String)>, Error> {
        #[derive(serde::Deserialize)]
        struct Pair {
            original: String,
            refreshed: String,
        }
        #[derive(serde::Deserialize)]
        struct Response {
            #[serde(default)]
            refreshed_urls: Vec<Pair>,
        }
        let mut result = Vec::with_capacity(urls.len());
        for chunk in urls.chunks(50) {
            let body = serde_json::json!({ "attachment_urls": chunk });
            let response: Response = self
                .request(
                    "POST",
                    "/attachments/refresh-urls".into(),
                    Some(body.to_string().into_bytes()),
                )
                .await?;
            result.extend(
                response
                    .refreshed_urls
                    .into_iter()
                    .map(|p| (p.original, p.refreshed)),
            );
        }
        Ok(result)
    }

    /// Signal that the authenticated user is typing in one channel.
    pub async fn send_typing(&self, channel: u64) -> Result<(), Error> {
        validate_id(channel)?;
        let _: serde_json::Value = self
            .request("POST", format!("/channels/{channel}/typing"), None)
            .await?;
        TYPING_SIGNALS.fetch_add(1, Ordering::Relaxed);
        Ok(())
    }

    /// Pin or unpin one message in a channel.
    pub async fn set_pin(&self, channel: u64, message: u64, pinned: bool) -> Result<(), Error> {
        validate_id(channel)?;
        validate_id(message)?;
        let _: serde_json::Value = self
            .request(
                if pinned { "PUT" } else { "DELETE" },
                format!("/channels/{channel}/pins/{message}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// Forward one message into another channel. Discord builds the snapshot
    /// server-side; the reference carries the source channel and optional guild.
    pub async fn forward_message(
        &self,
        target_channel: u64,
        source_channel: u64,
        source_message: u64,
        guild_id: Option<u64>,
        nonce: String,
    ) -> Result<pc_model::Message, Error> {
        validate_id(target_channel)?;
        validate_id(source_channel)?;
        validate_id(source_message)?;
        if nonce.is_empty() || nonce.len() > 64 {
            return Err(Error::InvalidNonce);
        }
        let mut reference = serde_json::json!({
            "type": 1,
            "message_id": source_message.to_string(),
            "channel_id": source_channel.to_string(),
        });
        if let Some(guild) = guild_id {
            validate_id(guild)?;
            reference["guild_id"] = serde_json::json!(guild.to_string());
        }
        let body = serde_json::json!({
            "content": "",
            "nonce": nonce,
            "enforce_nonce": true,
            "flags": 0,
            "message_reference": reference,
        });
        self.request_with_context(
            "POST",
            format!("/channels/{target_channel}/messages"),
            Some(body.to_string().into_bytes()),
            pc_identity::MessageContext::Forwarding,
        )
        .await
    }

    /// Publish one message from an announcement channel to every channel that follows it.
    pub async fn crosspost_message(
        &self,
        channel: u64,
        message: u64,
    ) -> Result<pc_model::Message, Error> {
        validate_id(channel)?;
        validate_id(message)?;
        self.request(
            "POST",
            format!("/channels/{channel}/messages/{message}/crosspost"),
            None,
        )
        .await
    }

    /// Follow one announcement channel into a target channel.
    pub async fn follow_announcement_channel(
        &self,
        channel: u64,
        webhook_channel: u64,
    ) -> Result<pc_model::FollowedChannel, Error> {
        validate_id(channel)?;
        validate_id(webhook_channel)?;
        if channel == webhook_channel {
            return Err(Error::InvalidChannelSettings);
        }
        let body = serde_json::json!({ "webhook_channel_id": webhook_channel.to_string() });
        self.request(
            "POST",
            format!("/channels/{channel}/followers"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// Every channel that follows this announcement channel. Each entry names the webhook that
    /// republishes into it, so the follow can be undone.
    pub async fn channel_followers(&self, channel: u64) -> Result<Vec<ChannelFollower>, Error> {
        validate_id(channel)?;
        self.request("GET", format!("/channels/{channel}/followers"), None)
            .await
    }

    /// Stop one channel from following this announcement channel. `webhook` is the follower's
    /// webhook id, as `channel_followers` reports it.
    pub async fn unfollow_channel(&self, channel: u64, webhook: u64) -> Result<(), Error> {
        validate_id(channel)?;
        validate_id(webhook)?;
        self.request(
            "DELETE",
            format!("/channels/{channel}/followers/{webhook}"),
            None,
        )
        .await
    }

    /// Resolve one invite without joining it.
    pub async fn invite_info(&self, code: &str) -> Result<InviteInfo, Error> {
        validate_invite_code(code)?;
        self.request(
            "GET",
            format!("/invites/{code}?with_counts=true&with_expiration=true"),
            None,
        )
        .await
    }

    /// Join one guild through an invite. The response is the joined guild.
    /// Join one guild through an invite. Discord responds with the invite object;
    /// only its nested guild is a successful guild join.
    pub async fn join_invite(&self, code: &str) -> Result<pc_model::Guild, Error> {
        validate_invite_code(code)?;
        let response: JoinInviteResponse = self
            .request("POST", format!("/invites/{code}"), Some(b"{}".to_vec()))
            .await?;
        let guild = response.guild.ok_or(Error::NotAGuildInvite)?;
        Ok(pc_model::Guild {
            id: guild.id,
            name: guild.name,
        })
    }

    /// Leave one guild. This never deletes the guild for other members.
    pub async fn leave_guild(&self, guild: u64) -> Result<(), Error> {
        validate_id(guild)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/users/@me/guilds/{guild}"), None)
            .await?;
        Ok(())
    }

    /// One guild template by its code.
    pub async fn guild_template(&self, code: String) -> Result<GuildTemplate, Error> {
        validate_template_code(&code)?;
        let template: RawGuildTemplate = self
            .request("GET", format!("/guilds/templates/{code}"), None)
            .await?;
        Ok(template.into())
    }

    /// Create a guild from scratch. Returns the new guild's id.
    ///
    /// The route is the same one the template flow uses, so it carries the template code
    /// Discord's own client sends for a blank server: without it the request is refused.
    /// A guild name is 2 to 100 characters, one more than a channel name allows.
    pub async fn create_guild(&self, name: &str, icon: Option<&str>) -> Result<u64, Error> {
        let name = name.trim();
        if !(2..=100).contains(&name.chars().count()) || name.chars().any(char::is_control) {
            return Err(Error::InvalidName);
        }
        let mut body = serde_json::Map::new();
        body.insert("name".into(), name.into());
        body.insert("system_channel_id".into(), serde_json::Value::Null);
        body.insert("channels".into(), serde_json::Value::Array(Vec::new()));
        body.insert("guild_template_code".into(), BLANK_GUILD_TEMPLATE.into());
        if let Some(icon) = icon {
            validate_image_data(icon)?;
            body.insert("icon".into(), icon.into());
        }
        let response: serde_json::Value = self
            .request(
                "POST",
                "/guilds".to_string(),
                Some(serde_json::Value::Object(body).to_string().into_bytes()),
            )
            .await?;
        response
            .get("id")
            .cloned()
            .and_then(|id| serde_json::from_value::<pc_model::Snowflake>(id).ok())
            .filter(|id| id.0 != 0)
            .map(|id| id.0)
            .ok_or(Error::InvalidId)
    }

    /// Every template the guild has.
    pub async fn guild_templates(&self, guild: u64) -> Result<Vec<GuildTemplate>, Error> {
        validate_id(guild)?;
        let templates: Vec<RawGuildTemplate> = self
            .request("GET", format!("/guilds/{guild}/templates"), None)
            .await?;
        Ok(templates.into_iter().map(Into::into).collect())
    }

    /// Create a guild from a template. Returns the new guild's id.
    pub async fn create_guild_from_template(
        &self,
        code: String,
        name: String,
        icon: Option<String>,
    ) -> Result<u64, Error> {
        validate_template_code(&code)?;
        validate_name(&name)?;
        let mut body = serde_json::Map::new();
        body.insert("name".into(), name.into());
        if let Some(icon) = icon {
            validate_image_data(&icon)?;
            body.insert("icon".into(), icon.into());
        }
        let response: serde_json::Value = self
            .request(
                "POST",
                format!("/guilds/templates/{code}"),
                Some(serde_json::Value::Object(body).to_string().into_bytes()),
            )
            .await?;
        response
            .get("id")
            .cloned()
            .and_then(|id| serde_json::from_value::<pc_model::Snowflake>(id).ok())
            .filter(|id| id.0 != 0)
            .map(|id| id.0)
            .ok_or(Error::InvalidId)
    }

    /// Fetch one guild member, including the user object.
    pub async fn guild_member(&self, guild: u64, user: u64) -> Result<GuildMember, Error> {
        validate_id(guild)?;
        validate_id(user)?;
        self.request("GET", format!("/guilds/{guild}/members/{user}"), None)
            .await
    }

    /// One page of guild bans, newest first. `before` is the last user ID of the
    /// previous page.
    pub async fn guild_bans(
        &self,
        guild: u64,
        limit: u32,
        before: Option<u64>,
    ) -> Result<Vec<GuildBan>, Error> {
        validate_id(guild)?;
        if !(1..=1000).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        let mut path = format!("/guilds/{guild}/bans?limit={limit}");
        if let Some(before) = before {
            validate_id(before)?;
            path.push_str(&format!("&before={before}"));
        }
        self.request("GET", path, None).await
    }

    /// One page of the guild audit log, newest first. `before` is the last entry ID
    /// of the previous page.
    pub async fn guild_audit_log(
        &self,
        guild: u64,
        limit: u32,
        filter: &AuditLogFilter,
    ) -> Result<AuditLogPage, Error> {
        validate_id(guild)?;
        if !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        if let Some(user) = filter.user_id {
            validate_id(user)?;
        }
        if let Some(action) = filter.action_type
            && !(1..=MAX_AUDIT_ACTION_TYPE).contains(&action)
        {
            return Err(Error::InvalidLimit);
        }
        if let Some(before) = filter.before {
            validate_id(before)?;
        }
        if let Some(after) = filter.after {
            validate_id(after)?;
        }
        let mut path = format!("/guilds/{guild}/audit-logs?limit={limit}");
        if let Some(user) = filter.user_id {
            path.push_str(&format!("&user_id={user}"));
        }
        if let Some(action) = filter.action_type {
            path.push_str(&format!("&action_type={action}"));
        }
        if let Some(before) = filter.before {
            path.push_str(&format!("&before={before}"));
        }
        if let Some(after) = filter.after {
            path.push_str(&format!("&after={after}"));
        }
        self.request("GET", path, None).await
    }

    /// Search guild members by name. Discord caps the result at 1000.
    pub async fn search_guild_members(
        &self,
        guild: u64,
        query: &str,
        limit: u32,
    ) -> Result<Vec<GuildMember>, Error> {
        validate_id(guild)?;
        if query.trim().is_empty() || query.chars().count() > 100 || !(1..=100).contains(&limit) {
            return Err(Error::InvalidLimit);
        }
        self.request(
            "GET",
            format!(
                "/guilds/{guild}/members/search?query={}&limit={limit}",
                encode_query(query.trim())
            ),
            None,
        )
        .await
    }

    /// Search guild members through `POST /guilds/{guild}/members-search`, the route that
    /// also filters by role and join date and reports a total.
    ///
    /// The older `GET .../members/search` above only takes a name and a limit. This one is
    /// what the roles sheet needs to answer "who holds this role".
    pub async fn member_search(
        &self,
        guild: u64,
        query: &MemberSearchQuery,
    ) -> Result<MemberSearchPage, Error> {
        validate_id(guild)?;
        let name = query.query.trim();
        if name.chars().count() > 100 {
            return Err(Error::InvalidLimit);
        }
        if !(1..=4).contains(&query.sort) {
            return Err(Error::InvalidLimit);
        }
        if query.role_ids.len() > MAX_MEMBER_SEARCH_ROLES {
            return Err(Error::InvalidLimit);
        }
        let mut seen = HashSet::new();
        for role in &query.role_ids {
            validate_id(*role)?;
            if !seen.insert(*role) {
                return Err(Error::InvalidRolePositions);
            }
        }
        if query.joined_after_ms.is_some_and(|value| value < 0) {
            return Err(Error::InvalidLimit);
        }
        if let Some(cursor) = query.after {
            validate_id(cursor.user_id)?;
            if cursor.joined_at_ms < 0 {
                return Err(Error::InvalidLimit);
            }
        }

        let mut body = serde_json::Map::new();
        body.insert("limit".into(), serde_json::json!(MEMBER_SEARCH_PAGE));
        body.insert("sort".into(), serde_json::json!(query.sort));
        if !name.is_empty() {
            // A numeric query is a user id; anything else is a name prefix.
            let filter = if name.bytes().all(|byte| byte.is_ascii_digit()) {
                serde_json::json!({"user_id": {"or_query": [name]}})
            } else {
                serde_json::json!({"usernames": {"or_query": [name]}})
            };
            body.insert("or_query".into(), filter);
        }
        let mut and_query = serde_json::Map::new();
        if !query.role_ids.is_empty() {
            let ids: Vec<String> = query.role_ids.iter().map(u64::to_string).collect();
            and_query.insert("role_ids".into(), serde_json::json!({"and_query": ids}));
        }
        if let Some(after) = query.joined_after_ms {
            and_query.insert(
                "guild_joined_at".into(),
                serde_json::json!({"range": {"gte": after}}),
            );
        }
        if !and_query.is_empty() {
            body.insert("and_query".into(), serde_json::Value::Object(and_query));
        }
        if let Some(cursor) = query.after {
            body.insert(
                "after".into(),
                serde_json::json!({
                    "user_id": cursor.user_id.to_string(),
                    "guild_joined_at": cursor.joined_at_ms,
                }),
            );
        }

        #[derive(serde::Deserialize)]
        struct Row {
            #[serde(default)]
            member: Option<GuildMember>,
        }
        #[derive(serde::Deserialize)]
        struct Page {
            #[serde(default)]
            members: Vec<Row>,
            #[serde(default)]
            total_result_count: u64,
        }
        let page: Page = self
            .request(
                "POST",
                format!("/guilds/{guild}/members-search"),
                Some(serde_json::Value::Object(body).to_string().into_bytes()),
            )
            .await?;
        let members: Vec<GuildMember> = page
            .members
            .into_iter()
            .filter_map(|row| row.member)
            .filter(|member| member.user.is_some())
            .collect();
        // A full page means there may be more; the cursor is the last member's join instant.
        // A member without a readable `joined_at` cannot be a cursor, so paging stops there
        // rather than silently restarting from the top.
        let next = if members.len() == MEMBER_SEARCH_PAGE {
            members
                .last()
                .and_then(|member| member.joined_at.as_deref())
                .and_then(iso_millis)
                .zip(
                    members
                        .last()
                        .and_then(|member| member.user.as_ref())
                        .map(|user| user.id.0),
                )
                .map(|(joined_at_ms, user_id)| MemberSearchCursor {
                    user_id,
                    joined_at_ms,
                })
        } else {
            None
        };
        Ok(MemberSearchPage {
            members,
            total: page.total_result_count,
            next,
        })
    }

    /// Modify one member's nickname and/or roles. `Some(None)` clears the nickname.
    pub async fn modify_guild_member(
        &self,
        guild: u64,
        user: u64,
        nick: Option<Option<String>>,
        roles: Option<Vec<u64>>,
    ) -> Result<GuildMember, Error> {
        validate_id(guild)?;
        validate_id(user)?;
        let mut body = serde_json::Map::new();
        if let Some(nick) = nick {
            if let Some(value) = &nick
                && (value.chars().count() > 32 || value.chars().any(char::is_control))
            {
                return Err(Error::InvalidName);
            }
            body.insert("nick".into(), nick.into());
        }
        if let Some(roles) = roles {
            if roles.contains(&0) {
                return Err(Error::InvalidId);
            }
            body.insert(
                "roles".into(),
                roles
                    .into_iter()
                    .map(|id| serde_json::json!(id.to_string()))
                    .collect::<Vec<_>>()
                    .into(),
            );
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/guilds/{guild}/members/{user}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Add one role to one member without replacing the rest of their roles. Discord's
    /// dedicated route, so a concurrent edit elsewhere cannot be clobbered by a full list.
    pub async fn add_guild_member_role(
        &self,
        guild: u64,
        user: u64,
        role: u64,
    ) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(user)?;
        validate_id(role)?;
        let _: serde_json::Value = self
            .request(
                "PUT",
                format!("/guilds/{guild}/members/{user}/roles/{role}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// Remove one role from one member, leaving their other roles alone.
    pub async fn remove_guild_member_role(
        &self,
        guild: u64,
        user: u64,
        role: u64,
    ) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(user)?;
        validate_id(role)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/guilds/{guild}/members/{user}/roles/{role}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// Remove one member from a guild (kick).
    pub async fn kick_guild_member(&self, guild: u64, user: u64) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(user)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/guilds/{guild}/members/{user}"), None)
            .await?;
        Ok(())
    }

    /// Ban one user from a guild.
    pub async fn ban_guild_member(
        &self,
        guild: u64,
        user: u64,
        delete_message_seconds: Option<u32>,
    ) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(user)?;
        if delete_message_seconds.is_some_and(|seconds| seconds > 604_800) {
            return Err(Error::InvalidBanTimeout);
        }
        let body = delete_message_seconds
            .map(|seconds| serde_json::json!({"delete_message_seconds": seconds}))
            .unwrap_or_else(|| serde_json::json!({}));
        let _: serde_json::Value = self
            .request(
                "PUT",
                format!("/guilds/{guild}/bans/{user}"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Remove a guild ban.
    pub async fn unban_guild_member(&self, guild: u64, user: u64) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(user)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/guilds/{guild}/bans/{user}"), None)
            .await?;
        Ok(())
    }

    /// Time a member out until `until` (ISO 8601), or clear the timeout with `None`.
    /// Discord caps a timeout at 28 days; the caller owns the duration choice.
    pub async fn timeout_guild_member(
        &self,
        guild: u64,
        user: u64,
        until: Option<String>,
    ) -> Result<GuildMember, Error> {
        validate_id(guild)?;
        validate_id(user)?;
        if let Some(value) = &until
            && (value.is_empty()
                || value.chars().count() > 64
                || value.chars().any(char::is_control))
        {
            return Err(Error::InvalidTimeout);
        }
        let body = serde_json::json!({ "communication_disabled_until": until });
        self.request(
            "PATCH",
            format!("/guilds/{guild}/members/{user}"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// Server-mute and/or server-deafen one member. At least one flag is required.
    pub async fn set_member_voice_state(
        &self,
        guild: u64,
        user: u64,
        mute: Option<bool>,
        deaf: Option<bool>,
    ) -> Result<GuildMember, Error> {
        validate_id(guild)?;
        validate_id(user)?;
        let body = voice_state_body(mute, deaf, None);
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/guilds/{guild}/members/{user}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Move one member to another voice channel, or disconnect them with `None`.
    ///
    /// This is the member route, not the voice-state route: Discord documents the move as
    /// a `channel_id` on the member, and the voice-state route only accepts the account's
    /// own state. The response is the member, whose `channel_id` is the new voice channel.
    pub async fn move_member_voice(
        &self,
        guild: u64,
        user: u64,
        channel: Option<u64>,
    ) -> Result<GuildMember, Error> {
        validate_id(guild)?;
        validate_id(user)?;
        if let Some(channel) = channel {
            validate_id(channel)?;
        }
        let body = serde_json::json!({ "channel_id": channel.map(|id| id.to_string()) });
        self.request(
            "PATCH",
            format!("/guilds/{guild}/members/{user}"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// Turn your own camera on or off. Discord negotiates screen sharing over the
    /// voice websocket, so there is no REST route for it.
    pub async fn set_self_video(&self, guild: u64, self_video: bool) -> Result<(), Error> {
        validate_id(guild)?;
        let body = voice_state_body(None, None, Some(self_video));
        let _: serde_json::Value = self
            .request(
                "PATCH",
                format!("/guilds/{guild}/voice-states/@me"),
                Some(serde_json::Value::Object(body).to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Set the short status line under a voice channel's name, or clear it with `None`.
    ///
    /// The route takes the whole status, so clearing sends an empty string rather than
    /// omitting the field: an absent `status` would leave the old one in place. Discord
    /// caps the text at 500 characters and refuses control characters, so both are checked
    /// before the request rather than after a refusal.
    pub async fn set_voice_channel_status(
        &self,
        channel: u64,
        status: Option<&str>,
    ) -> Result<(), Error> {
        validate_id(channel)?;
        let status = status.unwrap_or("");
        if status.chars().count() > MAX_VOICE_STATUS
            || status.chars().any(|c| c.is_control() && c != '\n')
        {
            return Err(Error::InvalidVoiceStatus);
        }
        let body = serde_json::json!({ "status": status });
        let _: serde_json::Value = self
            .request(
                "PUT",
                format!("/channels/{channel}/voice-status"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Send one emoji burst into a voice channel. The route answers with no body, so a
    /// refusal is the only thing worth reporting.
    pub async fn send_voice_channel_effect(
        &self,
        channel: u64,
        effect: &VoiceChannelEffect,
    ) -> Result<(), Error> {
        validate_id(channel)?;
        effect.validate()?;
        let body = effect.body();
        let _: serde_json::Value = self
            .request(
                "POST",
                format!("/channels/{channel}/voice-channel-effects"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Ask for the microphone on a stage channel, or withdraw the request with `None`.
    /// The timestamp is checked for ISO 8601 shape only; Discord owns the calendar.
    pub async fn request_to_speak(
        &self,
        guild: u64,
        channel: u64,
        timestamp: Option<String>,
    ) -> Result<(), Error> {
        self.patch_request_to_speak(guild, "@me", channel, timestamp)
            .await
    }

    /// Clear one member's request to speak, which is how a moderator grants the
    /// microphone. `None` is the only useful value here.
    pub async fn request_to_speak_for(
        &self,
        guild: u64,
        channel: u64,
        user: u64,
        timestamp: Option<String>,
    ) -> Result<(), Error> {
        validate_id(user)?;
        self.patch_request_to_speak(guild, &user.to_string(), channel, timestamp)
            .await
    }

    async fn patch_request_to_speak(
        &self,
        guild: u64,
        user: &str,
        channel: u64,
        timestamp: Option<String>,
    ) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(channel)?;
        if let Some(value) = &timestamp {
            validate_event_time(value)?;
        }
        let body = serde_json::json!({
            "channel_id": channel.to_string(),
            "request_to_speak_timestamp": timestamp,
        });
        let _: serde_json::Value = self
            .request(
                "PATCH",
                format!("/guilds/{guild}/voice-states/{user}"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Move one member between the audience and the speakers of a stage channel.
    /// `suppressed` true puts them in the audience, false makes them a speaker.
    /// Discord requires `MUTE_MEMBERS` to move someone else and refuses the
    /// request for yourself, so `@me` is not accepted here.
    pub async fn set_voice_suppressed(
        &self,
        guild: u64,
        user: u64,
        suppressed: bool,
    ) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(user)?;
        let body = serde_json::json!({ "suppress": suppressed });
        let _: serde_json::Value = self
            .request(
                "PATCH",
                format!("/guilds/{guild}/voice-states/{user}"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Move the signed-in member between the audience and the speakers of a stage channel
    /// (`PATCH /guilds/{guild}/voice-states/@me` with `suppress`). Suppressing yourself is
    /// always allowed, which is how an invited member declines; unsuppressing yourself
    /// needs `MUTE_MEMBERS`, except to accept an open invite, which Discord also reads
    /// from a cleared `request_to_speak_timestamp`.
    pub async fn set_self_voice_suppressed(
        &self,
        guild: u64,
        suppressed: bool,
    ) -> Result<(), Error> {
        validate_id(guild)?;
        let body = serde_json::json!({ "suppress": suppressed });
        let _: serde_json::Value = self
            .request(
                "PATCH",
                format!("/guilds/{guild}/voice-states/@me"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Create one guild role. Every field is optional; Discord fills the rest.
    pub async fn create_guild_role(
        &self,
        guild: u64,
        name: Option<String>,
        color: Option<u64>,
        hoist: Option<bool>,
        mentionable: Option<bool>,
    ) -> Result<GuildRole, Error> {
        validate_id(guild)?;
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            validate_role_name(&name)?;
            body.insert("name".into(), name.into());
        }
        if let Some(color) = color {
            validate_role_color(color)?;
            body.insert("color".into(), color.into());
        }
        if let Some(hoist) = hoist {
            body.insert("hoist".into(), hoist.into());
        }
        if let Some(mentionable) = mentionable {
            body.insert("mentionable".into(), mentionable.into());
        }
        self.request(
            "POST",
            format!("/guilds/{guild}/roles"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// How many members each role has. Discord answers with a map of role id to count and
    /// omits a role nobody holds, so an absent role is unknown rather than zero.
    pub async fn guild_role_member_counts(
        &self,
        guild: u64,
    ) -> Result<std::collections::BTreeMap<u64, u64>, Error> {
        validate_id(guild)?;
        let counts: std::collections::BTreeMap<String, u64> = self
            .request("GET", format!("/guilds/{guild}/roles/member-counts"), None)
            .await?;
        Ok(counts
            .into_iter()
            .filter_map(|(role, count)| role.parse::<u64>().ok().map(|role| (role, count)))
            .collect())
    }

    /// Modify one guild role. At least one field is required. `permissions` is a
    /// raw bitfield string; a supplied `"0"` means "no bits".
    #[allow(clippy::too_many_arguments)]
    pub async fn modify_guild_role(
        &self,
        guild: u64,
        role: u64,
        name: Option<String>,
        color: Option<u64>,
        hoist: Option<bool>,
        mentionable: Option<bool>,
        permissions: Option<String>,
    ) -> Result<GuildRole, Error> {
        validate_id(guild)?;
        validate_id(role)?;
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            validate_role_name(&name)?;
            body.insert("name".into(), name.into());
        }
        if let Some(color) = color {
            validate_role_color(color)?;
            body.insert("color".into(), color.into());
        }
        if let Some(hoist) = hoist {
            body.insert("hoist".into(), hoist.into());
        }
        if let Some(mentionable) = mentionable {
            body.insert("mentionable".into(), mentionable.into());
        }
        if let Some(permissions) = permissions {
            validate_role_permissions(&permissions)?;
            body.insert("permissions".into(), permissions.into());
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/guilds/{guild}/roles/{role}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Delete one guild role.
    pub async fn delete_guild_role(&self, guild: u64, role: u64) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(role)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/guilds/{guild}/roles/{role}"), None)
            .await?;
        Ok(())
    }

    /// Reorder guild roles. The response is the guild's full role list.
    pub async fn modify_guild_role_positions(
        &self,
        guild: u64,
        positions: Vec<(u64, i64)>,
    ) -> Result<Vec<GuildRole>, Error> {
        validate_id(guild)?;
        if positions.is_empty() {
            return Err(Error::InvalidRolePositions);
        }
        let mut body = Vec::with_capacity(positions.len());
        for (role, position) in positions {
            validate_id(role)?;
            body.push(serde_json::json!({"id": role.to_string(), "position": position}));
        }
        self.request(
            "PATCH",
            format!("/guilds/{guild}/roles"),
            Some(serde_json::Value::Array(body).to_string().into_bytes()),
        )
        .await
    }

    /// Read one user's profile, optionally scoped to a guild for server-specific
    /// nick, roles and bio. Mutual data is requested explicitly.
    pub async fn user_profile(
        &self,
        user: u64,
        guild: Option<u64>,
    ) -> Result<UserProfileResponse, Error> {
        validate_id(user)?;
        let mut path = format!(
            "/users/{user}/profile?with_mutual_guilds=true&with_mutual_friends=true&with_mutual_friends_count=true"
        );
        if let Some(guild) = guild {
            validate_id(guild)?;
            path.push_str(&format!("&guild_id={guild}"));
        }
        let profile: UserProfileResponse = self.request("GET", path, None).await?;
        if profile.user.id.0 != user
            || guild.is_some_and(|expected| {
                profile.guild.as_ref().is_some_and(|g| g.id.0 != expected)
                    || profile
                        .guild_member_profile
                        .as_ref()
                        .and_then(|m| m.guild_id)
                        .is_some_and(|g| g.0 != expected)
            })
        {
            return Err(Error::InvalidResponse);
        }
        Ok(profile)
    }

    /// The catalog product sold as `sku`, or `None` when the catalog has no usable effect for it.
    /// A refused or oversized product is not an error: the profile simply shows no effect.
    pub async fn profile_effect(&self, sku: u64) -> Result<Option<ProfileEffect>, Error> {
        validate_id(sku)?;
        let product: CollectibleProduct = match self
            .request("GET", format!("/collectibles-products/{sku}"), None)
            .await
        {
            Ok(product) => product,
            // A refused or missing product will not change this session, so it is not an error.
            Err(Error::Http {
                status: 403 | 404, ..
            }) => return Ok(None),
            Err(error) => return Err(error),
        };
        Ok(decode_effect(&product, sku))
    }

    /// The catalog product sold as `sku`, or `None` when the catalog has no usable frame for it.
    /// A refused or oversized product is not an error: the profile simply shows no frame.
    pub async fn profile_frame(&self, sku: u64) -> Result<Option<ProfileFrame>, Error> {
        validate_id(sku)?;
        let product: CollectibleProduct = match self
            .request("GET", format!("/collectibles-products/{sku}"), None)
            .await
        {
            Ok(product) => product,
            // A refused or missing product will not change this session, so it is not an error.
            Err(Error::Http {
                status: 403 | 404, ..
            }) => return Ok(None),
            Err(error) => return Err(error),
        };
        Ok(decode_frame(&product, sku))
    }

    /// Create a group DM. `own_id` is validated locally but not sent.
    pub async fn create_group_dm(
        &self,
        own_id: u64,
        recipients: &[u64],
    ) -> Result<pc_model::Channel, Error> {
        validate_id(own_id)?;
        if recipients.len() < 2 || recipients.len() > 9 {
            return Err(Error::InvalidGroupDm);
        }
        let mut seen = std::collections::HashSet::new();
        for id in recipients {
            if *id == 0 || *id == own_id || !seen.insert(*id) {
                return Err(Error::InvalidGroupDm);
            }
        }
        let channel: pc_model::Channel = self
            .request(
                "POST",
                "/users/@me/channels".into(),
                Some(
                    serde_json::json!({
                        "recipients": recipients.iter().map(|id| id.to_string()).collect::<Vec<_>>()
                    })
                    .to_string()
                    .into_bytes(),
                ),
            )
            .await?;
        if channel.id.0 == 0 || channel.kind != pc_model::ChannelType::GroupDm {
            return Err(Error::InvalidGroupDm);
        }
        Ok(channel)
    }

    /// Rename a group DM and/or replace its icon. `Some(None)` clears a field.
    pub async fn edit_group_dm(
        &self,
        channel: u64,
        name: Option<Option<String>>,
        icon: Option<Option<String>>,
    ) -> Result<pc_model::Channel, Error> {
        validate_id(channel)?;
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            if let Some(value) = &name {
                validate_name(value)?;
            }
            body.insert("name".into(), name.into());
        }
        if let Some(icon) = icon {
            if let Some(value) = &icon {
                validate_image_data(value)?;
            }
            body.insert("icon".into(), icon.into());
        }
        if body.is_empty() {
            return Err(Error::InvalidGroupDm);
        }
        let updated: pc_model::Channel = self
            .request(
                "PATCH",
                format!("/channels/{channel}"),
                Some(serde_json::Value::Object(body).to_string().into_bytes()),
            )
            .await?;
        if updated.id.0 != channel || updated.kind != pc_model::ChannelType::GroupDm {
            return Err(Error::InvalidGroupDm);
        }
        Ok(updated)
    }

    /// Add one recipient to a group DM.
    pub async fn add_group_recipient(&self, channel: u64, user: u64) -> Result<(), Error> {
        validate_id(channel)?;
        validate_id(user)?;
        let _: serde_json::Value = self
            .request(
                "PUT",
                format!("/channels/{channel}/recipients/{user}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// Remove one recipient from a group DM.
    pub async fn remove_group_recipient(&self, channel: u64, user: u64) -> Result<(), Error> {
        validate_id(channel)?;
        validate_id(user)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/channels/{channel}/recipients/{user}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// Leave a group DM or close a one-to-one DM.
    /// Delete a channel outright. For a group direct message this removes it for everyone
    /// and only the owner may call it; use [`Self::leave_group_dm`] to leave instead.
    pub async fn leave_channel(&self, channel: u64) -> Result<(), Error> {
        validate_id(channel)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/channels/{channel}"), None)
            .await?;
        Ok(())
    }

    /// Leave a group direct message without deleting it for the other recipients. This is
    /// the route Discord's own client uses; the channel-delete route above would remove the
    /// conversation for everyone and is refused to a non-owner.
    pub async fn leave_group_dm(&self, channel: u64) -> Result<(), Error> {
        validate_id(channel)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/channels/{channel}/recipients/@me"),
                None,
            )
            .await?;
        Ok(())
    }

    /// Accept an existing direct-message request without changing relationships.
    pub async fn accept_message_request(&self, channel: u64) -> Result<(), Error> {
        validate_id(channel)?;
        let _: serde_json::Value = self
            .request_once(
                "PUT",
                format!("/channels/{channel}/recipients/@me"),
                Some(br#"{"consent_status":2}"#.to_vec()),
            )
            .await?;
        Ok(())
    }

    /// Edit a guild channel's basic settings. `Some(None)` clears the topic.
    pub async fn edit_channel(
        &self,
        channel: u64,
        name: Option<String>,
        topic: Option<Option<String>>,
        slowmode: Option<u32>,
        nsfw: Option<bool>,
    ) -> Result<pc_model::Channel, Error> {
        validate_id(channel)?;
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            validate_scheduled_event_name(&name)?;
            body.insert("name".into(), name.into());
        }
        if let Some(topic) = topic {
            if let Some(value) = &topic
                && (value.chars().count() > 4096 || value.chars().any(char::is_control))
            {
                return Err(Error::InvalidName);
            }
            body.insert("topic".into(), topic.into());
        }
        if let Some(slowmode) = slowmode {
            if slowmode > 21_600 {
                return Err(Error::InvalidChannelSettings);
            }
            body.insert("rate_limit_per_user".into(), slowmode.into());
        }
        if let Some(nsfw) = nsfw {
            body.insert("nsfw".into(), nsfw.into());
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/channels/{channel}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Update one server's settings. Discord answers with the whole guild, so the raw
    /// body is returned and folded through `GUILD_UPDATE` rather than through the
    /// narrow `pc_model::Guild`.
    pub async fn modify_guild(
        &self,
        guild: u64,
        patch: GuildPatch,
    ) -> Result<serde_json::Value, Error> {
        validate_id(guild)?;
        let body = patch.body()?;
        self.request(
            "PATCH",
            format!("/guilds/{guild}"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// Create one guild channel. Only ordinary text/voice/category/forum kinds
    /// are accepted by this client.
    pub async fn create_guild_channel(
        &self,
        guild: u64,
        name: String,
        kind: u8,
        parent: Option<u64>,
        topic: Option<String>,
        region: Option<String>,
    ) -> Result<pc_model::Channel, Error> {
        validate_id(guild)?;
        validate_name(&name)?;
        if !matches!(kind, 0 | 2 | 4 | 5 | 13 | 15) {
            return Err(Error::InvalidChannelSettings);
        }
        let mut body = serde_json::json!({"name": name, "type": kind});
        if let Some(parent) = parent {
            validate_id(parent)?;
            body["parent_id"] = serde_json::json!(parent.to_string());
        }
        if let Some(topic) = topic {
            if topic.chars().count() > 4096 || topic.chars().any(char::is_control) {
                return Err(Error::InvalidName);
            }
            body["topic"] = serde_json::json!(topic);
        }
        // Only a voice or stage channel carries an RTP region; Discord ignores it elsewhere.
        if let Some(region) = region {
            if !matches!(kind, 2 | 13) {
                return Err(Error::InvalidChannelSettings);
            }
            crate::voice_regions::validate_region(&region)?;
            body["rtc_region"] = serde_json::json!(region);
        }
        self.request(
            "POST",
            format!("/guilds/{guild}/channels"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// Delete one guild channel or thread.
    pub async fn delete_channel(&self, channel: u64) -> Result<(), Error> {
        validate_id(channel)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/channels/{channel}"), None)
            .await?;
        Ok(())
    }

    /// Replace one channel permission overwrite. `kind` is 0 for a role and 1 for
    /// a member; `allow` and `deny` are raw bitfield strings, and at least one of
    /// them must be supplied. A supplied `"0"` means "no bits".
    pub async fn set_channel_permission_overwrite(
        &self,
        channel: u64,
        target: u64,
        kind: u64,
        allow: Option<String>,
        deny: Option<String>,
    ) -> Result<(), Error> {
        validate_id(channel)?;
        validate_id(target)?;
        if !matches!(kind, 0 | 1) {
            return Err(Error::InvalidChannelSettings);
        }
        if allow.is_none() && deny.is_none() {
            return Err(Error::InvalidChannelSettings);
        }
        let mut body = serde_json::Map::new();
        body.insert("type".into(), kind.into());
        for (key, value) in [("allow", allow), ("deny", deny)] {
            if let Some(value) = value {
                if value.is_empty() || !value.bytes().all(|b| b.is_ascii_digit()) {
                    return Err(Error::InvalidChannelSettings);
                }
                body.insert(key.into(), value.into());
            }
        }
        let _: serde_json::Value = self
            .request(
                "PUT",
                format!("/channels/{channel}/permissions/{target}"),
                Some(serde_json::Value::Object(body).to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }

    /// Remove one channel permission overwrite.
    pub async fn delete_channel_permission_overwrite(
        &self,
        channel: u64,
        target: u64,
    ) -> Result<(), Error> {
        validate_id(channel)?;
        validate_id(target)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/channels/{channel}/permissions/{target}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// The webhooks a channel owns. The token is a credential and is never logged.
    pub async fn channel_webhooks(&self, channel: u64) -> Result<Vec<Webhook>, Error> {
        validate_id(channel)?;
        self.request("GET", format!("/channels/{channel}/webhooks"), None)
            .await
    }

    /// Create one channel webhook. `avatar` is a base64 data URI.
    pub async fn create_channel_webhook(
        &self,
        channel: u64,
        name: String,
        avatar: Option<String>,
    ) -> Result<Webhook, Error> {
        validate_id(channel)?;
        validate_name(&name)?;
        let mut body = serde_json::Map::new();
        body.insert("name".into(), name.into());
        if let Some(avatar) = avatar {
            if avatar.is_empty() {
                return Err(Error::InvalidImage);
            }
            body.insert("avatar".into(), avatar.into());
        }
        self.request(
            "POST",
            format!("/channels/{channel}/webhooks"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Delete one webhook.
    pub async fn delete_webhook(&self, webhook: u64) -> Result<(), Error> {
        validate_id(webhook)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/webhooks/{webhook}"), None)
            .await?;
        Ok(())
    }

    /// Every webhook in a guild, across all its channels. The token is a credential and is
    /// never logged.
    pub async fn guild_webhooks(&self, guild: u64) -> Result<Vec<Webhook>, Error> {
        validate_id(guild)?;
        self.request("GET", format!("/guilds/{guild}/webhooks"), None)
            .await
    }

    /// Rename a webhook, move it to another channel, or replace its avatar. Every field is
    /// optional and an absent one is left alone; `avatar` is a base64 data URI.
    pub async fn modify_webhook(
        &self,
        webhook: u64,
        name: Option<String>,
        channel: Option<u64>,
        avatar: Option<String>,
    ) -> Result<Webhook, Error> {
        validate_id(webhook)?;
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            validate_name(&name)?;
            body.insert("name".into(), name.into());
        }
        if let Some(channel) = channel {
            validate_id(channel)?;
            body.insert("channel_id".into(), channel.to_string().into());
        }
        if let Some(avatar) = avatar {
            if avatar.is_empty() {
                return Err(Error::InvalidImage);
            }
            body.insert("avatar".into(), avatar.into());
        }
        if body.is_empty() {
            return Err(Error::InvalidName);
        }
        self.request(
            "PATCH",
            format!("/webhooks/{webhook}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// List one guild's AutoModeration rules.
    pub async fn automod_rules(&self, guild: u64) -> Result<Vec<pc_model::AutoModRule>, Error> {
        validate_id(guild)?;
        self.request(
            "GET",
            format!("/guilds/{guild}/auto-moderation/rules"),
            None,
        )
        .await
    }

    /// Create one AutoModeration rule. A keyword rule needs at least one keyword or
    /// regex pattern; a mention-spam rule needs a mention limit.
    #[allow(clippy::too_many_arguments)]
    pub async fn create_automod_rule(
        &self,
        guild: u64,
        name: String,
        event_type: u8,
        trigger_type: u8,
        keyword_filter: Vec<String>,
        regex_patterns: Vec<String>,
        presets: Vec<u8>,
        allow_list: Vec<String>,
        mention_limit: Option<u64>,
        block_message: bool,
        alert_channel: Option<u64>,
        timeout_seconds: Option<u64>,
        exempt_roles: Vec<u64>,
        exempt_channels: Vec<u64>,
        enabled: bool,
    ) -> Result<pc_model::AutoModRule, Error> {
        validate_id(guild)?;
        if let Some(channel) = alert_channel {
            validate_id(channel)?;
        }
        for id in exempt_roles.iter().chain(exempt_channels.iter()) {
            validate_id(*id)?;
        }
        validate_name(&name)?;
        if !(1..=2).contains(&event_type) {
            return Err(Error::InvalidChannelSettings);
        }
        if !(1..=6).contains(&trigger_type) {
            return Err(Error::InvalidChannelSettings);
        }
        if trigger_type == 1 && keyword_filter.is_empty() && regex_patterns.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        if trigger_type == 5 && !mention_limit.is_some_and(|limit| (1..=100).contains(&limit)) {
            return Err(Error::InvalidChannelSettings);
        }
        if keyword_filter
            .iter()
            .any(|keyword| keyword.chars().count() > 60)
            || regex_patterns
                .iter()
                .any(|pattern| pattern.chars().count() > 260)
            || allow_list.iter().any(|entry| entry.chars().count() > 60)
        {
            return Err(Error::InvalidName);
        }
        if let Some(seconds) = timeout_seconds
            && !(60..=2_419_200).contains(&seconds)
        {
            return Err(Error::InvalidTimeout);
        }
        if !block_message && alert_channel.is_none() && timeout_seconds.is_none() {
            return Err(Error::InvalidChannelSettings);
        }
        let mut trigger_metadata = serde_json::Map::new();
        if !keyword_filter.is_empty() {
            trigger_metadata.insert("keyword_filter".into(), keyword_filter.into());
        }
        if !regex_patterns.is_empty() {
            trigger_metadata.insert("regex_patterns".into(), regex_patterns.into());
        }
        if !presets.is_empty() {
            trigger_metadata.insert("presets".into(), presets.into());
        }
        if !allow_list.is_empty() {
            trigger_metadata.insert("allow_list".into(), allow_list.into());
        }
        if let Some(limit) = mention_limit {
            trigger_metadata.insert("mention_total_limit".into(), limit.into());
        }
        let mut actions = Vec::new();
        if block_message {
            actions.push(serde_json::json!({ "type": 1 }));
        }
        if let Some(channel) = alert_channel {
            actions.push(serde_json::json!({
                "type": 2,
                "metadata": { "channel_id": channel.to_string() },
            }));
        }
        if let Some(seconds) = timeout_seconds {
            actions.push(serde_json::json!({
                "type": 3,
                "metadata": { "duration_seconds": seconds },
            }));
        }
        let body = serde_json::json!({
            "name": name,
            "event_type": event_type,
            "trigger_type": trigger_type,
            "trigger_metadata": serde_json::Value::Object(trigger_metadata),
            "actions": actions,
            "enabled": enabled,
            "exempt_roles": exempt_roles.iter().map(u64::to_string).collect::<Vec<_>>(),
            "exempt_channels": exempt_channels.iter().map(u64::to_string).collect::<Vec<_>>(),
        });
        self.request(
            "POST",
            format!("/guilds/{guild}/auto-moderation/rules"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// Enable or disable one rule, and optionally rename it. At least one field is required.
    pub async fn modify_automod_rule(
        &self,
        guild: u64,
        rule: u64,
        enabled: Option<bool>,
        name: Option<String>,
    ) -> Result<pc_model::AutoModRule, Error> {
        validate_id(guild)?;
        validate_id(rule)?;
        let mut body = serde_json::Map::new();
        if let Some(enabled) = enabled {
            body.insert("enabled".into(), enabled.into());
        }
        if let Some(name) = name {
            validate_name(&name)?;
            body.insert("name".into(), name.into());
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/guilds/{guild}/auto-moderation/rules/{rule}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Delete one rule.
    pub async fn delete_automod_rule(&self, guild: u64, rule: u64) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(rule)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/guilds/{guild}/auto-moderation/rules/{rule}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// List one guild's scheduled events.
    pub async fn guild_scheduled_events(
        &self,
        guild: u64,
    ) -> Result<Vec<pc_model::ScheduledEvent>, Error> {
        validate_id(guild)?;
        self.request("GET", format!("/guilds/{guild}/scheduled-events"), None)
            .await
    }

    /// Create one scheduled event. `channel` is required for stage and voice events and
    /// must be absent for external ones, which require `location` instead.
    #[allow(clippy::too_many_arguments)]
    pub async fn create_guild_scheduled_event(
        &self,
        guild: u64,
        name: String,
        description: Option<String>,
        scheduled_start_time: String,
        scheduled_end_time: Option<String>,
        entity_type: u8,
        channel: Option<u64>,
        location: Option<String>,
        image: Option<String>,
        recurrence_rule: Option<pc_model::RecurrenceRule>,
    ) -> Result<pc_model::ScheduledEvent, Error> {
        validate_id(guild)?;
        if let Some(channel) = channel {
            validate_id(channel)?;
        }
        validate_scheduled_event_name(&name)?;
        if let Some(rule) = &recurrence_rule {
            validate_recurrence_rule(rule)?;
        }
        if let Some(image) = &image {
            validate_avatar_data(image)?;
        }
        if let Some(description) = &description {
            validate_event_description(description)?;
        }
        if !(1..=3).contains(&entity_type) {
            return Err(Error::InvalidChannelSettings);
        }
        validate_event_time(&scheduled_start_time)?;
        if let Some(end) = &scheduled_end_time
            && end < &scheduled_start_time
        {
            return Err(Error::InvalidChannelSettings);
        }
        if entity_type == 3 {
            if channel.is_some() || location.as_deref().is_none_or(str::is_empty) {
                return Err(Error::InvalidChannelSettings);
            }
        } else if channel.is_none() {
            return Err(Error::InvalidChannelSettings);
        }
        let mut body = serde_json::Map::new();
        body.insert("name".into(), name.into());
        if let Some(description) = description {
            body.insert("description".into(), description.into());
        }
        body.insert("scheduled_start_time".into(), scheduled_start_time.into());
        if let Some(end) = scheduled_end_time {
            body.insert("scheduled_end_time".into(), end.into());
        }
        body.insert("privacy_level".into(), 2.into());
        body.insert("entity_type".into(), entity_type.into());
        if let Some(channel) = channel {
            body.insert("channel_id".into(), channel.to_string().into());
        }
        if entity_type == 3 {
            body.insert(
                "entity_metadata".into(),
                serde_json::json!({ "location": location }),
            );
        }
        if let Some(image) = image {
            body.insert("image".into(), image.into());
        }
        if let Some(rule) = recurrence_rule {
            body.insert("recurrence_rule".into(), serde_json::json!(rule));
        }
        self.request(
            "POST",
            format!("/guilds/{guild}/scheduled-events"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Modify only the supplied fields of one event.
    #[allow(clippy::too_many_arguments)]
    pub async fn modify_guild_scheduled_event(
        &self,
        guild: u64,
        event: u64,
        name: Option<String>,
        description: Option<String>,
        scheduled_start_time: Option<String>,
        scheduled_end_time: Option<String>,
        status: Option<u8>,
        channel: Option<u64>,
        location: Option<String>,
        image: Option<String>,
        clear_image: bool,
        recurrence_rule: Option<pc_model::RecurrenceRule>,
    ) -> Result<pc_model::ScheduledEvent, Error> {
        validate_id(guild)?;
        validate_id(event)?;
        if image.is_some() && clear_image {
            return Err(Error::InvalidImage);
        }
        if let Some(rule) = &recurrence_rule {
            validate_recurrence_rule(rule)?;
        }
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            validate_name(&name)?;
            body.insert("name".into(), name.into());
        }
        if let Some(description) = description {
            validate_event_description(&description)?;
            body.insert("description".into(), description.into());
        }
        if let Some(start) = scheduled_start_time {
            validate_event_time(&start)?;
            body.insert("scheduled_start_time".into(), start.into());
        }
        if let Some(end) = scheduled_end_time {
            if let Some(start) = body.get("scheduled_start_time").and_then(|v| v.as_str())
                && end.as_str() < start
            {
                return Err(Error::InvalidChannelSettings);
            }
            body.insert("scheduled_end_time".into(), end.into());
        }
        if let Some(status) = status {
            if !(1..=4).contains(&status) {
                return Err(Error::InvalidChannelSettings);
            }
            body.insert("status".into(), status.into());
        }
        if let Some(channel) = channel {
            validate_id(channel)?;
            body.insert("channel_id".into(), channel.to_string().into());
        }
        if let Some(location) = location {
            body.insert(
                "entity_metadata".into(),
                serde_json::json!({ "location": location }),
            );
        }
        if let Some(image) = image {
            validate_avatar_data(&image)?;
            body.insert("image".into(), image.into());
        }
        if clear_image {
            body.insert("image".into(), serde_json::Value::Null);
        }
        if let Some(rule) = recurrence_rule {
            body.insert("recurrence_rule".into(), serde_json::json!(rule));
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/guilds/{guild}/scheduled-events/{event}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Delete one event.
    pub async fn delete_guild_scheduled_event(&self, guild: u64, event: u64) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(event)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/guilds/{guild}/scheduled-events/{event}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// List the users interested in one event.
    pub async fn guild_scheduled_event_users(
        &self,
        guild: u64,
        event: u64,
    ) -> Result<Vec<pc_model::User>, Error> {
        validate_id(guild)?;
        validate_id(event)?;
        self.request(
            "GET",
            format!("/guilds/{guild}/scheduled-events/{event}/users?limit=100&with_member=false"),
            None,
        )
        .await
    }

    /// The occurrences of a recurring event that were cancelled or moved.
    pub async fn guild_scheduled_event_exceptions(
        &self,
        guild: u64,
        event: u64,
    ) -> Result<Vec<pc_model::ScheduledEventException>, Error> {
        validate_id(guild)?;
        validate_id(event)?;
        self.request(
            "GET",
            format!("/guilds/{guild}/scheduled-events/{event}/exceptions"),
            None,
        )
        .await
    }

    /// Cancel one occurrence of a recurring event, or move it to a new time. A cancelled
    /// occurrence carries no start time; a moved one must carry both.
    pub async fn create_guild_scheduled_event_exception(
        &self,
        guild: u64,
        event: u64,
        scheduled_start_time: Option<String>,
        scheduled_end_time: Option<String>,
        is_canceled: bool,
    ) -> Result<pc_model::ScheduledEventException, Error> {
        validate_id(guild)?;
        validate_id(event)?;
        let body = exception_body(scheduled_start_time, scheduled_end_time, is_canceled)?;
        self.request(
            "POST",
            format!("/guilds/{guild}/scheduled-events/{event}/exceptions"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// Change one existing exception. The same shape rules apply as on create.
    pub async fn modify_guild_scheduled_event_exception(
        &self,
        guild: u64,
        event: u64,
        exception: u64,
        scheduled_start_time: Option<String>,
        scheduled_end_time: Option<String>,
        is_canceled: bool,
    ) -> Result<pc_model::ScheduledEventException, Error> {
        validate_id(guild)?;
        validate_id(event)?;
        validate_id(exception)?;
        let body = exception_body(scheduled_start_time, scheduled_end_time, is_canceled)?;
        self.request(
            "PATCH",
            format!("/guilds/{guild}/scheduled-events/{event}/exceptions/{exception}"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// Drop one exception, which puts the occurrence back on its original schedule.
    pub async fn delete_guild_scheduled_event_exception(
        &self,
        guild: u64,
        event: u64,
        exception: u64,
    ) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(event)?;
        validate_id(exception)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/guilds/{guild}/scheduled-events/{event}/exceptions/{exception}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// Read one guild's welcome screen. A guild without one returns an empty screen.
    pub async fn guild_welcome_screen(&self, guild: u64) -> Result<pc_model::WelcomeScreen, Error> {
        validate_id(guild)?;
        self.request("GET", format!("/guilds/{guild}/welcome-screen"), None)
            .await
    }

    /// Replace one guild's welcome screen. An empty description and no channels disables it.
    pub async fn modify_guild_welcome_screen(
        &self,
        guild: u64,
        description: Option<String>,
        channels: Vec<pc_model::WelcomeChannel>,
        enabled: bool,
    ) -> Result<pc_model::WelcomeScreen, Error> {
        validate_id(guild)?;
        if let Some(description) = &description {
            validate_welcome_description(description)?;
        }
        if channels.len() > 5 {
            return Err(Error::InvalidChannelSettings);
        }
        let mut seen = HashSet::new();
        for channel in &channels {
            validate_id(channel.channel_id.0)?;
            validate_welcome_channel_description(&channel.description)?;
            if !seen.insert(channel.channel_id.0) {
                return Err(Error::InvalidChannelSettings);
            }
        }
        let mut body = serde_json::Map::new();
        if let Some(description) = description {
            body.insert("description".into(), description.into());
        }
        body.insert(
            "welcome_channels".into(),
            channels
                .into_iter()
                .map(|channel| {
                    let mut entry = serde_json::Map::new();
                    entry.insert("channel_id".into(), channel.channel_id.0.to_string().into());
                    entry.insert("description".into(), channel.description.into());
                    if let Some(emoji_id) = channel.emoji_id {
                        entry.insert("emoji_id".into(), emoji_id.0.to_string().into());
                    }
                    if let Some(emoji_name) = channel.emoji_name {
                        entry.insert("emoji_name".into(), emoji_name.into());
                    }
                    serde_json::Value::Object(entry)
                })
                .collect(),
        );
        body.insert("enabled".into(), enabled.into());
        self.request(
            "PATCH",
            format!("/guilds/{guild}/welcome-screen"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// The guild's discovery metadata, or `None` when the guild is not discoverable.
    pub async fn guild_discovery(&self, guild: u64) -> Result<Option<GuildDiscovery>, Error> {
        validate_id(guild)?;
        not_found_is_none(
            self.request("GET", format!("/guilds/{guild}/discovery"), None)
                .await,
        )
    }

    /// The discovery categories the guild is listed under.
    pub async fn guild_discovery_categories(
        &self,
        guild: u64,
    ) -> Result<Vec<DiscoveryCategory>, Error> {
        validate_id(guild)?;
        self.request("GET", format!("/guilds/{guild}/discovery/categories"), None)
            .await
    }

    /// The guilds a discovery category lists, with the paging the route accepts.
    pub async fn discovery_guilds(
        &self,
        category: u64,
        offset: Option<u64>,
        limit: Option<u64>,
    ) -> Result<Vec<DiscoveryGuild>, Error> {
        validate_id(category)?;
        if let Some(limit) = limit
            && !(1..=24).contains(&limit)
        {
            return Err(Error::InvalidChannelSettings);
        }
        let mut path = format!("/discovery/guilds?category_id={category}");
        if let Some(offset) = offset {
            path.push_str(&format!("&offset={offset}"));
        }
        if let Some(limit) = limit {
            path.push_str(&format!("&limit={limit}"));
        }
        self.request("GET", path, None).await
    }

    /// Whether the guild satisfies the requirements to be listed.
    pub async fn guild_discovery_valid(&self, guild: u64) -> Result<bool, Error> {
        validate_id(guild)?;
        self.request(
            "GET",
            format!("/guilds/{guild}/discovery/valid-terminal"),
            None,
        )
        .await
    }

    /// The guild's onboarding configuration, or `None` when the guild has none.
    pub async fn guild_onboarding(&self, guild: u64) -> Result<Option<GuildOnboarding>, Error> {
        validate_id(guild)?;
        not_found_is_none(
            self.request("GET", format!("/guilds/{guild}/onboarding"), None)
                .await,
        )
    }

    /// Replace the guild's onboarding configuration. A prompt without a title or without
    /// options, and an option without a title or a description, are rejected here.
    pub async fn modify_guild_onboarding(
        &self,
        guild: u64,
        enabled: bool,
        default_channel_ids: Vec<u64>,
        prompts: Vec<OnboardingPrompt>,
        mode: u8,
    ) -> Result<GuildOnboarding, Error> {
        validate_id(guild)?;
        validate_onboarding_mode(mode)?;
        if default_channel_ids.len() > MAX_ONBOARDING_DEFAULT_CHANNELS {
            return Err(Error::InvalidChannelSettings);
        }
        for channel in &default_channel_ids {
            validate_id(*channel)?;
        }
        if prompts.len() > MAX_ONBOARDING_PROMPTS {
            return Err(Error::InvalidChannelSettings);
        }
        for prompt in &prompts {
            validate_onboarding_prompt(prompt)?;
        }
        let mut body = serde_json::Map::new();
        body.insert("enabled".into(), enabled.into());
        body.insert(
            "default_channel_ids".into(),
            serde_json::Value::Array(
                default_channel_ids
                    .into_iter()
                    .map(|id| id.to_string().into())
                    .collect(),
            ),
        );
        body.insert("mode".into(), mode.into());
        body.insert(
            "prompts".into(),
            serde_json::Value::Array(
                prompts
                    .into_iter()
                    .map(|prompt| {
                        let mut entry = serde_json::Map::new();
                        if let Some(id) = prompt.id {
                            entry.insert("id".into(), id.0.to_string().into());
                        }
                        entry.insert("title".into(), prompt.title.into());
                        entry.insert("single_select".into(), prompt.single_select.into());
                        entry.insert("required".into(), prompt.required.into());
                        entry.insert("in_onboarding".into(), prompt.in_onboarding.into());
                        entry.insert(
                            "options".into(),
                            serde_json::Value::Array(
                                prompt
                                    .options
                                    .into_iter()
                                    .map(|option| {
                                        let mut entry = serde_json::Map::new();
                                        if let Some(id) = option.id {
                                            entry.insert("id".into(), id.0.to_string().into());
                                        }
                                        entry.insert("title".into(), option.title.into());
                                        if let Some(description) = option.description {
                                            entry.insert("description".into(), description.into());
                                        }
                                        entry.insert(
                                            "channel_ids".into(),
                                            serde_json::Value::Array(
                                                option
                                                    .channel_ids
                                                    .into_iter()
                                                    .map(|id| id.0.to_string().into())
                                                    .collect(),
                                            ),
                                        );
                                        entry.insert(
                                            "role_ids".into(),
                                            serde_json::Value::Array(
                                                option
                                                    .role_ids
                                                    .into_iter()
                                                    .map(|id| id.0.to_string().into())
                                                    .collect(),
                                            ),
                                        );
                                        if let Some(emoji_id) = option.emoji_id {
                                            entry.insert(
                                                "emoji_id".into(),
                                                emoji_id.0.to_string().into(),
                                            );
                                        }
                                        if let Some(emoji_name) = option.emoji_name {
                                            entry.insert("emoji_name".into(), emoji_name.into());
                                        }
                                        serde_json::Value::Object(entry)
                                    })
                                    .collect(),
                            ),
                        );
                        serde_json::Value::Object(entry)
                    })
                    .collect(),
            ),
        );
        self.request(
            "PUT",
            format!("/guilds/{guild}/onboarding"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Answer the guild's onboarding prompts as the current member. The form is read first, so
    /// an unknown prompt or option is rejected before transport and every prompt and option the
    /// member was shown is stamped as seen. A guild with no onboarding, or with it switched off,
    /// has nothing to answer and is refused here.
    pub async fn submit_guild_onboarding(
        &self,
        guild: u64,
        answers: Vec<OnboardingAnswer>,
    ) -> Result<(), Error> {
        validate_id(guild)?;
        let Some(form) = self.guild_onboarding(guild).await? else {
            return Err(Error::InvalidChannelSettings);
        };
        if !form.enabled || form.prompts.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        let body = onboarding_response_body(&form, &answers, now_millis())?;
        let _: serde_json::Value = self
            .request(
                "POST",
                format!("/guilds/{guild}/onboarding-responses"),
                Some(body),
            )
            .await?;
        Ok(())
    }

    /// Every integration the guild has. Discord does not let a client add one.
    pub async fn guild_integrations(&self, guild: u64) -> Result<Vec<GuildIntegration>, Error> {
        validate_id(guild)?;
        self.request("GET", format!("/guilds/{guild}/integrations"), None)
            .await
    }

    /// Remove one integration from the guild. Discord does not let a client add one, so this
    /// is the only write the surface has.
    pub async fn delete_guild_integration(
        &self,
        guild: u64,
        integration: u64,
    ) -> Result<(), Error> {
        validate_id(guild)?;
        validate_id(integration)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/guilds/{guild}/integrations/{integration}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// One guild's vanity invite. A guild that has never claimed one reports no code.
    pub async fn guild_vanity_url(&self, guild: u64) -> Result<GuildVanityUrl, Error> {
        validate_id(guild)?;
        self.request("GET", format!("/guilds/{guild}/vanity-url"), None)
            .await
    }

    /// Claim or change one guild's vanity code.
    pub async fn modify_guild_vanity_url(
        &self,
        guild: u64,
        code: &str,
    ) -> Result<GuildVanityUrl, Error> {
        validate_id(guild)?;
        validate_vanity_code(code)?;
        let body = serde_json::json!({ "code": code });
        self.request(
            "PATCH",
            format!("/guilds/{guild}/vanity-url"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// One page of join requests in the given status. `after` pages forward by request id,
    /// which is an opaque string rather than a snowflake.
    pub async fn guild_join_requests(
        &self,
        guild: u64,
        status: JoinRequestStatus,
        limit: Option<u32>,
        after: Option<&str>,
    ) -> Result<Vec<GuildJoinRequest>, Error> {
        validate_id(guild)?;
        let limit = limit.unwrap_or(MAX_JOIN_REQUESTS);
        if limit == 0 || limit > MAX_JOIN_REQUESTS {
            return Err(Error::InvalidLimit);
        }
        let mut path = format!(
            "/guilds/{guild}/requests?status={}&limit={limit}",
            status.wire()
        );
        if let Some(after) = after {
            validate_request_id(after)?;
            path.push_str("&after=");
            path.push_str(after);
        }
        self.request("GET", path, None).await
    }

    /// Read one join request.
    pub async fn guild_join_request(
        &self,
        guild: u64,
        request: &str,
    ) -> Result<GuildJoinRequest, Error> {
        validate_id(guild)?;
        validate_request_id(request)?;
        self.request("GET", format!("/guilds/{guild}/requests/{request}"), None)
            .await
    }

    /// Approve or reject one join request and return the updated request.
    pub async fn action_guild_join_request(
        &self,
        guild: u64,
        request: &str,
        action: JoinRequestAction,
    ) -> Result<GuildJoinRequest, Error> {
        validate_id(guild)?;
        validate_request_id(request)?;
        let body = serde_json::json!({ "action": action.wire() });
        self.request(
            "PATCH",
            format!("/guilds/{guild}/requests/{request}"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }

    /// Delete one join request, which withdraws it without an approval or a rejection.
    pub async fn delete_guild_join_request(&self, guild: u64, request: &str) -> Result<(), Error> {
        validate_id(guild)?;
        validate_request_id(request)?;
        let _: serde_json::Value = self
            .request(
                "DELETE",
                format!("/guilds/{guild}/requests/{request}"),
                None,
            )
            .await?;
        Ok(())
    }

    /// Read the stage instance of one stage channel, if it is live.
    pub async fn stage_instance(
        &self,
        channel: u64,
    ) -> Result<Option<pc_model::StageInstance>, Error> {
        validate_id(channel)?;
        match self
            .request::<pc_model::StageInstance>("GET", format!("/stage-instances/{channel}"), None)
            .await
        {
            Ok(instance) => Ok(Some(instance)),
            // A stage channel without a live instance is the normal case.
            Err(Error::Http { status: 404, .. }) => Ok(None),
            Err(error) => Err(error),
        }
    }

    /// Start a stage instance in one stage channel.
    pub async fn create_stage_instance(
        &self,
        channel: u64,
        topic: String,
        privacy_level: Option<u8>,
        send_start_notification: Option<bool>,
    ) -> Result<pc_model::StageInstance, Error> {
        validate_id(channel)?;
        validate_stage_topic(&topic)?;
        if let Some(privacy_level) = privacy_level {
            validate_stage_privacy_level(privacy_level)?;
        }
        let mut body = serde_json::Map::new();
        body.insert("channel_id".into(), channel.to_string().into());
        body.insert("topic".into(), topic.into());
        if let Some(privacy_level) = privacy_level {
            body.insert("privacy_level".into(), privacy_level.into());
        }
        if let Some(send_start_notification) = send_start_notification {
            body.insert(
                "send_start_notification".into(),
                send_start_notification.into(),
            );
        }
        self.request(
            "POST",
            "/stage-instances".into(),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Modify the topic or privacy level of one stage instance.
    pub async fn modify_stage_instance(
        &self,
        channel: u64,
        topic: Option<String>,
        privacy_level: Option<u8>,
    ) -> Result<pc_model::StageInstance, Error> {
        validate_id(channel)?;
        let mut body = serde_json::Map::new();
        if let Some(topic) = topic {
            validate_stage_topic(&topic)?;
            body.insert("topic".into(), topic.into());
        }
        if let Some(privacy_level) = privacy_level {
            validate_stage_privacy_level(privacy_level)?;
            body.insert("privacy_level".into(), privacy_level.into());
        }
        if body.is_empty() {
            return Err(Error::InvalidChannelSettings);
        }
        self.request(
            "PATCH",
            format!("/stage-instances/{channel}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// End the stage instance of one stage channel.
    pub async fn delete_stage_instance(&self, channel: u64) -> Result<(), Error> {
        validate_id(channel)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/stage-instances/{channel}"), None)
            .await?;
        Ok(())
    }

    /// List the global commands of one application.
    pub async fn global_application_commands(
        &self,
        application: u64,
    ) -> Result<Vec<pc_model::ApplicationCommand>, Error> {
        validate_id(application)?;
        self.request("GET", format!("/applications/{application}/commands"), None)
            .await
    }

    /// List the commands one application registered in one guild.
    pub async fn guild_application_commands(
        &self,
        application: u64,
        guild: u64,
    ) -> Result<Vec<pc_model::ApplicationCommand>, Error> {
        validate_id(application)?;
        validate_id(guild)?;
        self.request(
            "GET",
            format!("/applications/{application}/guilds/{guild}/commands"),
            None,
        )
        .await
    }

    /// The commands available in one channel, in a single request. Discord answers with an
    /// index that already merges the guild's commands, the user-installed ones and the
    /// built-ins, so this replaces walking every application the account knows about.
    ///
    /// A guild channel reads `/guilds/{guild}/application-command-index`; a direct message
    /// reads `/channels/{channel}/application-command-index`. Commands that are not chat
    /// input, are marked NSFW, belong to another guild or are not offered in this context
    /// are dropped, because the composer cannot invoke them.
    pub async fn application_command_index(
        &self,
        channel: u64,
        guild: Option<u64>,
    ) -> Result<Vec<pc_model::ApplicationCommand>, Error> {
        validate_id(channel)?;
        if let Some(guild) = guild {
            validate_id(guild)?;
        }
        let path = match guild {
            Some(guild) => format!("/guilds/{guild}/application-command-index"),
            None => format!("/channels/{channel}/application-command-index"),
        };
        let body: serde_json::Value = self.request("GET", path, None).await?;
        Ok(command_index_entries(&body, guild))
    }

    /// Invoke one command. Returns the raw interaction response body, which the caller
    /// renders or ignores depending on the response type.
    pub async fn invoke_application_command(
        &self,
        application: u64,
        guild: Option<u64>,
        channel: u64,
        command: u64,
        options: serde_json::Value,
    ) -> Result<serde_json::Value, Error> {
        validate_id(application)?;
        if let Some(guild) = guild {
            validate_id(guild)?;
        }
        validate_id(channel)?;
        validate_id(command)?;
        if !options.is_array() {
            return Err(Error::InvalidChannelSettings);
        }
        let mut data = serde_json::Map::new();
        data.insert("id".into(), command.to_string().into());
        data.insert("type".into(), 1.into());
        data.insert("options".into(), options);
        let mut body = serde_json::Map::new();
        body.insert("type".into(), 2.into());
        body.insert("application_id".into(), application.to_string().into());
        if let Some(guild) = guild {
            body.insert("guild_id".into(), guild.to_string().into());
        }
        body.insert("channel_id".into(), channel.to_string().into());
        body.insert("data".into(), serde_json::Value::Object(data));
        self.request(
            "POST",
            "/interactions".into(),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }

    /// Ask an application for autocomplete suggestions for one focused option. The
    /// response is the choice list the application returned, which may be empty.
    #[allow(clippy::too_many_arguments)]
    pub async fn autocomplete_application_command(
        &self,
        application: u64,
        guild: Option<u64>,
        channel: u64,
        command: u64,
        options: serde_json::Value,
        focused: &str,
        value: serde_json::Value,
    ) -> Result<Vec<AutocompleteChoice>, Error> {
        validate_id(application)?;
        if let Some(guild) = guild {
            validate_id(guild)?;
        }
        validate_id(channel)?;
        validate_id(command)?;
        if !options.is_array() {
            return Err(Error::InvalidChannelSettings);
        }
        if focused.is_empty() || focused.chars().count() > 100 {
            return Err(Error::InvalidName);
        }
        let mut data = serde_json::Map::new();
        data.insert("id".into(), command.to_string().into());
        data.insert("type".into(), 1.into());
        data.insert("options".into(), options);
        data.insert(
            "focused".into(),
            serde_json::json!({"name": focused, "value": value}),
        );
        let mut body = serde_json::Map::new();
        body.insert("type".into(), 4.into());
        body.insert("application_id".into(), application.to_string().into());
        if let Some(guild) = guild {
            body.insert("guild_id".into(), guild.to_string().into());
        }
        body.insert("channel_id".into(), channel.to_string().into());
        body.insert("data".into(), serde_json::Value::Object(data));
        let response: serde_json::Value = self
            .request(
                "POST",
                "/interactions".into(),
                Some(serde_json::Value::Object(body).to_string().into_bytes()),
            )
            .await?;
        Ok(autocomplete_choices(&response))
    }

    async fn request<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
    ) -> Result<T, Error> {
        self.request_with_content_type(method, path, body, "application/json")
            .await
    }
    async fn request_with_content_type<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
        content_type: &str,
    ) -> Result<T, Error> {
        self.request_with_retry_policy(
            method,
            path,
            body,
            content_type,
            ResponsePolicy::RetryRateLimit,
            RequestIdentity::Account(None),
            None,
        )
        .await
    }
    /// A request that says where in the interface it started. Only a message create has a
    /// context, so every other request passes `None`.
    async fn request_with_context<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
        context: pc_identity::MessageContext,
    ) -> Result<T, Error> {
        self.request_with_retry_policy(
            method,
            path,
            body,
            "application/json",
            ResponsePolicy::RetryRateLimit,
            RequestIdentity::Account(Some(context)),
            None,
        )
        .await
    }
    async fn request_once<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
    ) -> Result<T, Error> {
        self.request_with_retry_policy(
            method,
            path,
            body,
            "application/json",
            ResponsePolicy::Once,
            RequestIdentity::Account(None),
            None,
        )
        .await
    }
    #[allow(clippy::too_many_arguments)]
    async fn request_with_retry_policy<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
        content_type: &str,
        policy: ResponsePolicy,
        identity: RequestIdentity,
        progress: Option<upload::UploadObserver>,
    ) -> Result<T, Error> {
        let mut cancelled = self.cancelled.subscribe();
        if *cancelled.borrow() {
            return Err(Error::Cancelled);
        }
        tokio::select! {
            biased;
            _ = cancelled.wait_for(|cancelled| *cancelled) => Err(Error::Cancelled),
            result = self.request_active(method,path,body,content_type,policy,identity,progress) => result,
        }
    }
    #[allow(clippy::too_many_arguments)]
    async fn request_active<T: DeserializeOwned>(
        &self,
        method: &str,
        path: String,
        body: Option<Vec<u8>>,
        content_type: &str,
        policy: ResponsePolicy,
        identity: RequestIdentity,
        progress: Option<upload::UploadObserver>,
    ) -> Result<T, Error> {
        let route = route_key(method, &path);
        let major = major_resource(&path);
        self.restrictions
            .lock()
            .await
            .check(method, &path, std::time::Instant::now())?;
        let route_gate = self.rates.lock().await.gate(&route)?;
        // Keep our place on this route across cooldowns and retries. Otherwise a
        // later send can wake first and overtake a message that received a 429.
        let _gate = route_gate.lock().await;
        for attempt in 0..=3 {
            loop {
                let mut rates = self.rates.lock().await;
                rates.check_invalid()?;
                let deadline = rates.deadline(&route);
                let global = rates.global.is_some_and(|time| time > Instant::now());
                drop(rates);
                match deadline.filter(|t| *t > Instant::now()) {
                    Some(deadline) => {
                        let delay = deadline.saturating_duration_since(Instant::now());
                        if delay > Duration::from_secs(10) {
                            return Err(rate_error(delay, global));
                        }
                        tokio::time::sleep_until(deadline).await;
                    }
                    None => break,
                }
            }
            let headers = match identity {
                RequestIdentity::Anonymous => Vec::new(),
                RequestIdentity::Account(context) => self
                    .account_headers(method, content_type)
                    .into_iter()
                    .chain(context.map(|context| HttpHeader {
                        name: "X-Context-Properties".into(),
                        value: context.header(),
                    }))
                    .chain(captcha::headers())
                    .collect(),
            };
            REST_REQUESTS.fetch_add(1, Ordering::Relaxed);
            let req = HttpRequest {
                method: method.into(),
                url: format!("https://discord.com/api/v9{path}"),
                headers,
                body: body.clone(),
                timeout_ms: Some(30_000),
                response_limit: policy.body_limit(&path),
            };
            let mut response = self
                .send_upload_request(req, attempt, progress.as_ref())
                .await?;
            let oversized =
                matches!(policy, ResponsePolicy::BoundedOnce(max) if response.body.len() > max);
            if oversized {
                // Rate headers remain useful, but a bounded response must not be decoded.
                response.body.clear();
            }
            self.rates.lock().await.observe(&route, &major, &response);
            if oversized {
                return Err(Error::ResponseTooLarge);
            }
            if policy
                .body_limit(&path)
                .is_some_and(|max| response.body.len() > max as usize)
            {
                return Err(Error::InvalidResponse);
            }
            if response.status == 429
                && attempt < 3
                && matches!(policy, ResponsePolicy::RetryRateLimit)
            {
                let delay = retry_delay(&response).unwrap_or(Duration::from_secs(1));
                if delay <= Duration::from_secs(10) {
                    continue;
                }
            }
            if response.status == 202
                && path
                    .split('?')
                    .next()
                    .unwrap_or(&path)
                    .ends_with("/messages/search")
            {
                let delay = retry_delay(&response).unwrap_or(Duration::from_secs(1));
                return Err(Error::SearchIndexing {
                    retry_after_ms: delay.as_millis().min(u128::from(u64::MAX)) as u64,
                });
            }
            if !(200..300).contains(&response.status) {
                let v: serde_json::Value =
                    serde_json::from_slice(&response.body).unwrap_or_default();
                let code = v.get("code").and_then(serde_json::Value::as_i64);
                if let Some(sitekey) = v.get("captcha_sitekey").and_then(serde_json::Value::as_str)
                {
                    return Err(Error::CaptchaRequired {
                        session_id: v
                            .get("captcha_session_id")
                            .and_then(serde_json::Value::as_str)
                            .map(str::to_owned),
                        sitekey: sitekey.to_owned(),
                        rqdata: v
                            .get("captcha_rqdata")
                            .and_then(serde_json::Value::as_str)
                            .map(str::to_owned),
                        rqtoken: v
                            .get("captcha_rqtoken")
                            .and_then(serde_json::Value::as_str)
                            .map(str::to_owned),
                    });
                }
                let message = v
                    .get("message")
                    .and_then(serde_json::Value::as_str)
                    .unwrap_or("Request rejected")
                    .replace(&self.token, "<redacted>")
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(512)
                    .collect();
                return Err(match response.status {
                    401 if matches!(identity, RequestIdentity::Account(_)) => Error::AuthInvalid {
                        status: response.status,
                        code,
                        message,
                    },
                    429 => Error::RateLimited {
                        status: response.status,
                        code,
                        message,
                        retry_after_ms: retry_delay(&response)
                            .unwrap_or(Duration::from_secs(1))
                            .as_millis() as u64,
                        global: serde_json::from_slice::<serde_json::Value>(&response.body)
                            .ok()
                            .and_then(|v| v.get("global").and_then(serde_json::Value::as_bool))
                            == Some(true)
                            || header(&response, "x-ratelimit-global") == Some("true")
                            || header(&response, "x-ratelimit-scope") == Some("global"),
                    },
                    status => {
                        let retry_after_ms = retry_delay(&response)
                            .map(|delay| delay.as_millis().min(u128::from(u64::MAX)) as u64);
                        match self.restrictions.lock().await.rejected(
                            method,
                            &path,
                            code,
                            retry_after_ms,
                            std::time::Instant::now(),
                        ) {
                            Some(restriction) => restriction,
                            None => Error::Http {
                                status,
                                code,
                                message,
                            },
                        }
                    }
                });
            }
            return serde_json::from_slice(if response.body.is_empty() {
                b"null"
            } else {
                &response.body
            })
            .map_err(|_| Error::InvalidResponse);
        }
        unreachable!()
    }
}
fn rate_error(delay: Duration, global: bool) -> Error {
    Error::RateLimited {
        status: 429,
        code: None,
        message: "Rate limit cooldown".into(),
        retry_after_ms: delay.as_millis().min(u128::from(u64::MAX)) as u64,
        global,
    }
}
/// A 404 means the optional resource is absent, which is a normal answer rather
/// than a failure. Every other error propagates.
fn not_found_is_none<T>(result: Result<T, Error>) -> Result<Option<T>, Error> {
    match result {
        Ok(value) => Ok(Some(value)),
        Err(Error::Http { status: 404, .. }) => Ok(None),
        Err(error) => Err(error),
    }
}
#[derive(Default)]
struct Rates {
    gates: HashMap<String, (Arc<Mutex<()>>, Instant)>,
    invalid: VecDeque<Instant>,
    next_cleanup: Option<Instant>,
    global: Option<Instant>,
    buckets: HashMap<String, String>,
    deadlines: HashMap<String, Instant>,
}
const RETENTION: Duration = Duration::from_secs(600);
const MAX_ROUTES: usize = 1024;
const INVALID_LIMIT: usize = 100;

// Normalize only numeric message IDs. Literal children (search, pins), methods,
// major resources and every other path component remain distinct.
fn route_key(method: &str, path: &str) -> String {
    let mut parts: Vec<_> = path.split('?').next().unwrap_or(path).split('/').collect();
    for i in 1..parts.len() {
        if parts[i - 1] == "messages"
            && !parts[i].is_empty()
            && parts[i].bytes().all(|b| b.is_ascii_digit())
        {
            parts[i] = ":message_id";
        }
    }
    format!("{method} {}", parts.join("/"))
}

fn major_resource(path: &str) -> String {
    let parts: Vec<_> = path.split('?').next().unwrap_or(path).split('/').collect();
    if let Some(pair) = parts
        .windows(2)
        .find(|pair| matches!(pair[0], "channels" | "guilds"))
    {
        return format!("/{}/{}", pair[0], pair[1]);
    }
    parts.into_iter().take(3).collect::<Vec<_>>().join("/")
}

impl Rates {
    fn check_invalid(&mut self) -> Result<(), Error> {
        let now = Instant::now();
        while self
            .invalid
            .front()
            .is_some_and(|time| *time + RETENTION <= now)
        {
            self.invalid.pop_front();
        }
        if self.invalid.len() >= INVALID_LIMIT {
            return Err(rate_error(self.invalid[0] + RETENTION - now, true));
        }
        Ok(())
    }

    fn gate(&mut self, route: &str) -> Result<Arc<Mutex<()>>, Error> {
        self.check_invalid()?;
        let now = Instant::now();
        self.deadlines.retain(|_, time| *time > now);
        let at_capacity = self.gates.len() >= MAX_ROUTES;
        // An Arc is held for the entire request, including waits/retries. Never
        // remove its registry entry while any caller could still use that gate.
        let cleanup = at_capacity || self.next_cleanup.is_none_or(|time| time <= now);
        if cleanup {
            self.next_cleanup = Some(now + Duration::from_secs(60));
            let remove: Vec<_> = self
                .gates
                .iter()
                .filter(|(key, (gate, used))| {
                    Arc::strong_count(gate) == 1
                        && (at_capacity || *used + RETENTION <= now)
                        && self.deadline(key).is_none_or(|until| until <= now)
                })
                .map(|(key, _)| key.clone())
                .collect();
            for key in remove {
                self.gates.remove(&key);
                self.buckets.remove(&key);
            }
        }
        if !self.gates.contains_key(route) && self.gates.len() >= MAX_ROUTES {
            return Err(rate_error(RETENTION, false));
        }
        let (gate, used) = self
            .gates
            .entry(route.to_owned())
            .or_insert_with(|| (Arc::new(Mutex::new(())), now));
        *used = now;
        Ok(gate.clone())
    }
    fn deadline(&self, route: &str) -> Option<Instant> {
        let key = self.buckets.get(route).map(String::as_str).unwrap_or(route);
        self.global
            .into_iter()
            .chain(self.deadlines.get(key).copied())
            .max()
    }
    fn observe(&mut self, route: &str, major: &str, response: &HttpResponse) {
        let now = Instant::now();
        self.deadlines.retain(|_, time| *time > now);
        if matches!(response.status, 401 | 403 | 429)
            && !(response.status == 429 && header(response, "x-ratelimit-scope") == Some("shared"))
        {
            // Calls already in flight can finish after the breaker trips.
            // Keeping the latest 100 timestamps conservatively extends the pause.
            if self.invalid.len() == INVALID_LIMIT {
                self.invalid.pop_front();
            }
            self.invalid.push_back(now);
        }
        if let Some((_, used)) = self.gates.get_mut(route) {
            *used = now;
        }
        let previous_deadline = self.deadline(route);
        if let Some(bucket) = header(response, "x-ratelimit-bucket") {
            self.buckets
                .insert(route.to_owned(), format!("{bucket}:{major}"));
        }
        // A remapped bucket must not shorten a previously learned cooldown.
        if let Some(until) = previous_deadline.filter(|time| *time > now) {
            let key = self.buckets.get(route).map(String::as_str).unwrap_or(route);
            if self.deadlines.contains_key(key) || self.deadlines.len() < MAX_ROUTES {
                self.deadlines
                    .entry(key.to_owned())
                    .and_modify(|old| *old = (*old).max(until))
                    .or_insert(until);
            } else {
                self.global = Some(self.global.map_or(until, |old| old.max(until)));
            }
        }
        if response.status == 429 || header(response, "x-ratelimit-remaining") == Some("0") {
            let json: serde_json::Value =
                serde_json::from_slice(&response.body).unwrap_or_default();
            let global = json.get("global").and_then(serde_json::Value::as_bool) == Some(true)
                || header(response, "x-ratelimit-global") == Some("true")
                || header(response, "x-ratelimit-scope") == Some("global");
            let delay = retry_delay_from_json(response, &json).unwrap_or(Duration::from_secs(1));
            let until = now + delay.max(Duration::from_millis(1));
            if global {
                self.global = Some(self.global.map_or(until, |old| old.max(until)));
            } else {
                let key = self
                    .buckets
                    .get(route)
                    .cloned()
                    .unwrap_or_else(|| route.to_owned());
                // Bucket IDs can change even for one route. If their live
                // cooldowns fill the budget, conservatively pause all routes.
                if !self.deadlines.contains_key(&key) && self.deadlines.len() >= MAX_ROUTES {
                    self.global = Some(self.global.map_or(until, |old| old.max(until)));
                    return;
                }
                self.deadlines
                    .entry(key)
                    .and_modify(|old| *old = (*old).max(until))
                    .or_insert(until);
            }
        }
    }
}
fn header<'a>(r: &'a HttpResponse, name: &str) -> Option<&'a str> {
    r.headers
        .iter()
        .find(|h| h.name.eq_ignore_ascii_case(name))
        .map(|h| h.value.as_str())
}
fn retry_delay(r: &HttpResponse) -> Option<Duration> {
    let json: serde_json::Value = serde_json::from_slice(&r.body).unwrap_or_default();
    retry_delay_from_json(r, &json)
}
fn retry_delay_from_json(r: &HttpResponse, json: &serde_json::Value) -> Option<Duration> {
    let secs = json
        .get("retry_after")
        .and_then(serde_json::Value::as_f64)
        .or_else(|| header(r, "retry-after").and_then(|s| s.parse().ok()))
        .or_else(|| header(r, "x-ratelimit-reset-after").and_then(|s| s.parse().ok()))?;
    if secs.is_finite() && (0.0..=86400.0).contains(&secs) {
        Some(Duration::from_secs_f64(secs))
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn streaming_budgets_follow_operation_and_do_not_limit_unrelated_routes() {
        let policy = super::ResponsePolicy::RetryRateLimit;
        assert_eq!(policy.body_limit("/users/@me/profile"), Some(256 * 1024));
        for path in ["/users/@me/settings-proto/1", "/users/@me/settings-proto/2"] {
            assert_eq!(policy.body_limit(path), Some(6 * 1024 * 1024));
        }
        assert_eq!(
            policy.body_limit(super::game_catalog::ROUTE),
            Some(32 * 1024 * 1024)
        );
        assert_eq!(
            policy.body_limit("/users/12/profile?with_mutual_guilds=true"),
            None
        );
        assert_eq!(policy.body_limit("/channels/1/messages"), None);
    }

    use super::*;
    use pc_transport::TransportError;
    use serde_json::json;
    use std::{collections::VecDeque, sync::Mutex as StdMutex};
    pub(super) struct Fake {
        responses: StdMutex<VecDeque<Result<HttpResponse, TransportError>>>,
        pub(super) requests: StdMutex<Vec<(Instant, HttpRequest)>>,
    }
    #[async_trait::async_trait]
    impl Http for Fake {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests
                .lock()
                .unwrap()
                .push((Instant::now(), request));
            self.responses
                .lock()
                .unwrap()
                .pop_front()
                .expect("unexpected retry")
        }
    }
    pub(super) fn response(
        status: u16,
        body: serde_json::Value,
        headers: &[(&str, &str)],
    ) -> Result<HttpResponse, TransportError> {
        Ok(HttpResponse {
            status,
            body: serde_json::to_vec(&body).unwrap(),
            headers: headers
                .iter()
                .map(|(k, v)| HttpHeader {
                    name: (*k).into(),
                    value: (*v).into(),
                })
                .collect(),
        })
    }
    pub(super) fn client(
        responses: Vec<Result<HttpResponse, TransportError>>,
    ) -> (HttpClient, Arc<Fake>) {
        let fake = Arc::new(Fake {
            responses: StdMutex::new(responses.into()),
            requests: StdMutex::new(vec![]),
        });
        (HttpClient::new(fake.clone(), "secret-token".into()), fake)
    }
    #[tokio::test]
    async fn a_profile_effect_reads_the_catalog_and_orders_its_layers() {
        let (client, fake) = client(vec![response(
            200,
            json!({
                "sku_id": "20",
                "items": [
                    {"type": 3, "sku_id": "20", "layers": []},
                    {"type": 1, "sku_id": "20", "effects": [
                        {"src": "https://cdn.discordapp.com/assets/content/bbb", "loop": true,
                         "height": 880, "width": 450, "duration": 2000, "start": 5146,
                         "loopDelay": 4000, "position": {"x": 0, "y": 0}, "zIndex": 101,
                         "randomizedSources": []},
                        {"src": "https://media.discordapp.net/assets/content/aaa.png", "loop": false,
                         "duration": 2573, "start": 0, "loopDelay": 0, "zIndex": 100,
                         "randomizedSources": []},
                        {"src": "https://example.com/evil.png", "zIndex": 0},
                        {"bad": true}
                    ]}
                ]
            }),
            &[],
        )]);
        let effect = client.profile_effect(20).await.unwrap().unwrap();
        assert_eq!(effect.sku, 20);
        // The foreign host is dropped, so two of the four layers survive.
        assert_eq!(effect.layers.len(), 2);
        // Painted back to front.
        assert_eq!(effect.layers[0].z, 100);
        assert_eq!(
            effect.layers[0].url,
            "https://cdn.discordapp.com/assets/content/aaa"
        );
        assert!(!effect.layers[0].looping);
        assert_eq!(effect.layers[0].duration_ms, 2573);
        assert_eq!(effect.layers[1].z, 101);
        assert!(effect.layers[1].looping);
        assert_eq!(effect.layers[1].start_ms, 5146);
        assert_eq!(effect.layers[1].loop_delay_ms, 4000);
        assert_eq!(
            (effect.layers[1].width, effect.layers[1].height),
            (Some(450), Some(880))
        );
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/collectibles-products/20"
        );
    }
    #[tokio::test]
    async fn a_refused_or_missing_product_is_not_an_error() {
        for status in [403, 404] {
            let (http, _) = client(vec![response(status, json!({"message": "no"}), &[])]);
            assert!(http.profile_effect(20).await.unwrap().is_none(), "{status}");
        }
        // A product for another SKU, or one with no usable layer, yields nothing.
        let (http, _) = client(vec![response(
            200,
            json!({"sku_id": "21", "items": []}),
            &[],
        )]);
        assert!(http.profile_effect(20).await.unwrap().is_none());
        let (http, _) = client(vec![response(
            200,
            json!({"sku_id": "20", "items": [{"type": 1, "sku_id": "20", "effects": []}]}),
            &[],
        )]);
        assert!(http.profile_effect(20).await.unwrap().is_none());
        // A zero SKU never reaches the transport.
        let (http, fake) = client(vec![]);
        assert!(matches!(
            http.profile_effect(0).await.unwrap_err(),
            Error::InvalidId
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test]
    async fn a_profile_frame_reads_the_catalog_and_keeps_its_geometry() {
        let (client, fake) = client(vec![response(
            200,
            json!({
                "sku_id": "30",
                "items": [
                    {"type": 1, "sku_id": "30", "effects": []},
                    {"type": 3, "sku_id": "30", "label": "Gilded",
                     "inner_width": 1200, "overflow_top": 40, "overflow_bottom": 24,
                     "overflow_horizontal": 12,
                     "layers": [
                        {"id": "1", "type": "staple", "order": "front", "anchor": "top"},
                        {"id": "2", "type": "rail", "order": "back", "anchor": "bottom",
                         "responsive": true},
                        {"id": "3", "type": "border", "order": "front"},
                        {"id": "4", "type": "sparkle", "order": "front", "anchor": "top"},
                        {"id": "5", "type": "rail", "order": "sideways", "anchor": "top"},
                        {"id": "6", "type": "rail", "order": "front", "anchor": "middle"},
                        {"id": "0", "type": "rail", "order": "front", "anchor": "top"},
                        {"id": "7", "type": "staple", "order": "front", "anchor": "center"},
                        {"bad": true}
                     ]}
                ]
            }),
            &[],
        )]);
        let frame = client.profile_frame(30).await.unwrap().unwrap();
        assert_eq!(frame.sku, 30);
        assert_eq!(frame.label, "Gilded");
        assert_eq!(frame.inner_width, 1200);
        assert_eq!(
            (
                frame.overflow_top,
                frame.overflow_bottom,
                frame.overflow_horizontal
            ),
            (40, 24, 12)
        );
        // The unknown kind, unknown order, unknown anchor, zero id and centred staple are all
        // dropped, leaving the three well-formed layers in catalog order.
        assert_eq!(frame.layers.len(), 3);
        assert_eq!(frame.layers[0].id, 1);
        assert_eq!(frame.layers[0].kind, FrameLayerKind::Staple);
        assert!(frame.layers[0].front);
        assert_eq!(frame.layers[0].anchor, FrameAnchor::Top);
        assert_eq!(frame.layers[1].kind, FrameLayerKind::Rail);
        assert!(!frame.layers[1].front);
        assert_eq!(frame.layers[1].anchor, FrameAnchor::Bottom);
        assert!(frame.layers[1].responsive);
        assert_eq!(frame.layers[2].kind, FrameLayerKind::Border);
        // An omitted anchor is centred.
        assert_eq!(frame.layers[2].anchor, FrameAnchor::Center);
        // Overflow scales with the card width.
        assert_eq!(frame.overflow(600.0), [20.0, 12.0, 6.0]);
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/collectibles-products/30"
        );
    }
    #[tokio::test]
    async fn a_frame_falls_back_to_the_authored_width_and_drops_a_bad_label() {
        let (client, _) = client(vec![response(
            200,
            json!({
                "sku_id": "30",
                "items": [{"type": 3, "sku_id": "30", "label": "bad\u{7}label",
                           "inner_width": 0, "overflow_top": 9000,
                           "layers": [{"id": "1", "type": "rail", "order": "front"}]}]
            }),
            &[],
        )]);
        let frame = client.profile_frame(30).await.unwrap().unwrap();
        assert_eq!(frame.inner_width, FRAME_DEFAULT_INNER_WIDTH);
        assert_eq!(frame.label, "");
        // Overflow never exceeds the card width it is measured against.
        assert_eq!(frame.overflow_top, FRAME_DEFAULT_INNER_WIDTH);
    }
    #[tokio::test]
    async fn a_refused_or_missing_frame_is_not_an_error() {
        for status in [403, 404] {
            let (http, _) = client(vec![response(status, json!({"message": "no"}), &[])]);
            assert!(http.profile_frame(30).await.unwrap().is_none(), "{status}");
        }
        // A product for another SKU, an effect-only product, and a frame with no usable layer
        // all yield nothing.
        for body in [
            json!({"sku_id": "31", "items": []}),
            json!({"sku_id": "30", "items": [{"type": 1, "sku_id": "30", "effects": []}]}),
            json!({"sku_id": "30", "items": [{"type": 3, "sku_id": "30", "layers": []}]}),
        ] {
            let (http, _) = client(vec![response(200, body, &[])]);
            assert!(http.profile_frame(30).await.unwrap().is_none());
        }
        // A zero SKU never reaches the transport.
        let (http, fake) = client(vec![]);
        assert!(matches!(
            http.profile_frame(0).await.unwrap_err(),
            Error::InvalidId
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[test]
    fn a_profile_frame_sku_reads_only_the_collectibles_list() {
        let profile = |value: serde_json::Value| -> UserProfileResponse {
            serde_json::from_value(value).unwrap()
        };
        let listed = profile(json!({
            "user": {"id": "2"},
            "collectibles": [
                {"sku_id": "5", "type": 1},
                {"sku_id": "30", "type": 3}
            ]
        }));
        assert_eq!(listed.profile_frame_sku(), Some(30));
        assert_eq!(listed.profile_effect_sku(), Some(5));
        // Frames have no legacy field, so an effect-only profile has no frame.
        let effect_only = profile(json!({
            "user": {"id": "2"},
            "profile_effect": {"id": "9"}
        }));
        assert_eq!(effect_only.profile_frame_sku(), None);
        // A zero SKU is not a frame.
        let zero = profile(json!({
            "user": {"id": "2"},
            "collectibles": [{"sku_id": "0", "type": 3}]
        }));
        assert_eq!(zero.profile_frame_sku(), None);
        let none = profile(json!({"user": {"id": "2"}}));
        assert_eq!(none.profile_frame_sku(), None);
    }
    #[test]
    fn an_effect_layer_source_must_be_discord_cdn_artwork() {
        assert_eq!(
            effect_asset("https://cdn.discordapp.com/assets/content/abc123").as_deref(),
            Some("https://cdn.discordapp.com/assets/content/abc123")
        );
        assert_eq!(
            effect_asset("https://media.discordapp.net/assets/content/abc123.png").as_deref(),
            Some("https://cdn.discordapp.com/assets/content/abc123")
        );
        for bad in [
            "",
            "https://example.com/assets/content/abc",
            "http://cdn.discordapp.com/assets/content/abc",
            "https://cdn.discordapp.com/assets/content/",
            "https://cdn.discordapp.com/assets/content/../x",
            "https://cdn.discordapp.com/media/v1/collectibles-shop/abc",
            "https://cdn.discordapp.com/assets/content/a b",
        ] {
            assert!(effect_asset(bad).is_none(), "{bad:?}");
        }
        let long = format!(
            "https://cdn.discordapp.com/assets/content/{}",
            "a".repeat(129)
        );
        assert!(effect_asset(&long).is_none());
    }
    #[test]
    fn a_profile_effect_sku_prefers_the_collectibles_list() {
        let profile = |value: serde_json::Value| -> UserProfileResponse {
            serde_json::from_value(value).unwrap()
        };
        let listed = profile(json!({
            "user": {"id": "2"},
            "collectibles": [
                {"sku_id": "6", "type": 3, "expires_at": null},
                {"sku_id": "5", "type": 1, "expires_at": null}
            ]
        }));
        assert_eq!(listed.profile_effect_sku(), Some(5));
        // The legacy field is the fallback when the list carries no effect.
        let legacy = profile(json!({
            "user": {"id": "2"},
            "collectibles": [{"sku_id": "6", "type": 3}],
            "profile_effect": {"id": "9", "expires_at": null}
        }));
        assert_eq!(legacy.profile_effect_sku(), Some(9));
        let legacy_only = profile(json!({
            "user": {"id": "2"},
            "profile_effect": {"id": "9"}
        }));
        assert_eq!(legacy_only.profile_effect_sku(), Some(9));
        // A zero SKU is not an effect.
        let zero = profile(json!({
            "user": {"id": "2"},
            "collectibles": [{"sku_id": "0", "type": 1}],
            "profile_effect": {"id": "0"}
        }));
        assert_eq!(zero.profile_effect_sku(), None);
        let none = profile(json!({"user": {"id": "2"}}));
        assert_eq!(none.profile_effect_sku(), None);
    }

    #[tokio::test]
    async fn a_user_note_uses_the_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(200, json!({"note": "owes me a coffee"}), &[]),
            response(200, json!({"note": ""}), &[]),
        ]);
        assert_eq!(
            client
                .set_user_note(1, 2, "owes me a coffee")
                .await
                .unwrap(),
            "owes me a coffee"
        );
        assert_eq!(client.set_user_note(1, 2, "").await.unwrap(), "");
        let requests = fake.requests.lock().unwrap();
        for (i, (method, path, body)) in [
            (
                "PUT",
                "/users/@me/notes/2",
                Some(json!({"note": "owes me a coffee"})),
            ),
            ("PUT", "/users/@me/notes/2", Some(json!({"note": ""}))),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[i].1;
            assert_eq!(request.method, method);
            assert_eq!(request.url, format!("https://discord.com/api/v9{path}"));
            assert_eq!(
                request
                    .body
                    .as_ref()
                    .map(|b| serde_json::from_slice::<serde_json::Value>(b).unwrap()),
                body
            );
        }
    }

    #[tokio::test]
    async fn a_user_note_is_validated_before_transport() {
        let (client, fake) = client(vec![
            response(200, json!({"note": "x"}), &[]),
            response(200, json!({"id": "2"}), &[]),
        ]);
        for (own, target) in [(0, 2), (1, 0), (1, 1)] {
            assert!(matches!(
                client.set_user_note(own, target, "x").await,
                Err(Error::InvalidUserId)
            ));
        }
        assert!(matches!(
            client.set_user_note(1, 2, &"x".repeat(257)).await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client.set_user_note(1, 2, "two\nlines").await,
            Err(Error::InvalidName)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 0);
        assert_eq!(
            client.set_user_note(1, 2, &"x".repeat(256)).await.unwrap(),
            "x"
        );
        assert!(matches!(
            client.set_user_note(1, 2, "x").await,
            Err(Error::InvalidResponse)
        ));
    }

    #[tokio::test]
    async fn user_badges_read_the_catalog_and_pick_the_first_artwork() {
        let (client, fake) = client(vec![response(
            200,
            json!({"badges": [
                {"badge_id": 1, "name": "Staff", "description": "Works here", "owned": true,
                 "simple_icon_url": "https://cdn.example/staff.svg",
                 "complex_icon_static_url": "https://cdn.example/staff.png", "rarity": 5},
                {"badge_id": 2, "name": "Beta", "is_earnable": true,
                 "simple_icon_url": "", "simple_icon_raster_url": "https://cdn.example/beta.png",
                 "current_tier": "gold", "next_tier": "diamond", "info_label": "Beta tester"},
                {"badge_id": 3, "name": "Hidden", "hidden": true}
            ]}),
            &[],
        )]);
        let badges = client.user_badges(None).await.unwrap();
        assert_eq!(badges.len(), 3);
        assert_eq!(badges[0].badge_id, 1);
        assert!(badges[0].owned);
        assert_eq!(badges[0].rarity, Some(5));
        assert_eq!(
            badges[0].icon_url.as_deref(),
            Some("https://cdn.example/staff.png"),
            "prefer displayable raster artwork"
        );
        assert_eq!(
            badges[1].icon_url.as_deref(),
            Some("https://cdn.example/beta.png"),
            "an empty first URL falls through to the next"
        );
        assert_eq!(badges[1].current_tier.as_deref(), Some("gold"));
        assert_eq!(badges[1].info_label.as_deref(), Some("Beta tester"));
        assert!(badges[2].hidden);
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/users/@me/badges"
        );
    }

    #[test]
    fn badge_tiers_progress_and_dates_are_kept() {
        let badges = user_badges(&json!({"badges": [
            {"badge_id": 18, "is_earnable": true, "obtained_at": "2018-08-30T00:00:00Z",
             "progress": [{"current": "x"}, {"current": 8.5, "threshold": "9",
                           "progress_helper_text": "11 months to go"}],
             "tiers": [
                {"key": "first", "name": "First", "milestone_text": "1 year",
                 "simple_icon_url": "https://cdn.example/first.svg",
                 "simple_icon_raster_url": "https://cdn.example/first.png"},
                {"name": "no key"}
             ]},
            {"badge_id": 1, "obtained_at": 1776556800000u64}
        ]}));
        assert_eq!(badges[0].tiers.len(), 1);
        assert_eq!(
            badges[0].tiers[0].icon_url.as_deref(),
            Some("https://cdn.example/first.png")
        );
        let progress = badges[0].progress.as_ref().unwrap();
        assert_eq!((progress.current, progress.threshold), (8.5, 9.0));
        assert_eq!(progress.label.as_deref(), Some("11 months to go"));
        assert_eq!(badges[1].obtained_at.as_deref(), Some("1776556800000"));
        assert!(badges[1].tiers.is_empty() && badges[1].progress.is_none());
    }

    #[tokio::test]
    async fn editing_reads_owned_badges_without_writing_or_dropping_hidden_entries() {
        let (client, fake) = client(vec![
            response(
                200,
                json!({"badges":[{"badge_id":3,"owned":false},{"badge_id":2,"owned":true,"hidden":true},{"badge_id":1,"owned":true}]}),
                &[],
            ),
            response(
                200,
                json!({"badges":[{"badge_id":2,"owned":true},{"badge_id":2,"owned":true}]}),
                &[],
            ),
            response(
                200,
                json!({"badges":[{"badge_id":2,"owned":"invalid"}]}),
                &[],
            ),
        ]);
        let owned = client.editable_badges().await.unwrap();
        assert_eq!(
            owned
                .iter()
                .map(|b| (b.badge_id, b.hidden))
                .collect::<Vec<_>>(),
            vec![(2, true), (1, false)]
        );
        assert!(matches!(
            client.editable_badges().await,
            Err(Error::InvalidResponse)
        ));
        assert!(matches!(
            client.editable_badges().await,
            Err(Error::InvalidResponse)
        ));
        assert!(
            fake.requests
                .lock()
                .unwrap()
                .iter()
                .all(|(_, req)| req.method == "GET" && req.url.ends_with("/users/@me/badges"))
        );
    }

    #[tokio::test]
    async fn ringing_a_direct_message_call_names_the_recipient() {
        let (client, fake) = client(vec![
            response(200, json!({}), &[]),
            response(200, json!({}), &[]),
        ]);
        client
            .ring_call(5, Some(12_345_678_901_234_567))
            .await
            .unwrap();
        client.ring_call(5, None).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/5/call/ring"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(body, json!({"recipients": ["12345678901234567"]}));
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/channels/5/call/ring"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(
            body,
            json!({"recipients": null}),
            "a group conversation rings everyone"
        );
    }

    #[tokio::test]
    async fn stopping_a_ring_sends_an_empty_body() {
        let (client, fake) = client(vec![response(200, json!({}), &[])]);
        client.stop_ringing(5).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/5/call/stop-ringing"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(body, json!({}));
    }

    #[tokio::test]
    async fn ringing_rejects_a_zero_id_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.ring_call(0, Some(9)).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.ring_call(5, Some(0)).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.stop_ringing(0).await,
            Err(Error::InvalidId)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 0);
    }

    #[tokio::test]
    async fn ring_call_does_not_retry_on_429() {
        let (client, fake) = client(vec![response(429, json!({"retry_after": 0.01}), &[])]);
        let err = client.ring_call(5, Some(9)).await.unwrap_err();
        assert!(matches!(err, Error::RateLimited { .. }));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }

    #[test]
    fn webhook_debug_redacts_token() {
        let webhook = Webhook {
            id: pc_model::Snowflake(1),
            name: Some("hook".into()),
            channel_id: Some(pc_model::Snowflake(2)),
            guild_id: Some(pc_model::Snowflake(3)),
            token: Some("super-secret-webhook-token".into()),
            avatar: None,
            user: None,
            application_id: None,
        };
        let formatted = format!("{webhook:?}");
        assert!(!formatted.contains("super-secret-webhook-token"));
        assert!(formatted.contains("<redacted>"));
    }

    #[tokio::test]
    async fn badge_settings_patch_the_display_order_and_hidden_set() {
        let (client, fake) = client(vec![response(200, json!({}), &[])]);
        let settings = BadgeSettings {
            order: vec![18, 12, 8],
            hidden: vec![19, 20],
        };
        let saved = client.save_badge_settings(settings.clone()).await.unwrap();
        assert_eq!(
            saved, settings,
            "the validated input is what the client keeps"
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "PATCH");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/users/@me/badges/settings"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(body["display_order"], json!([18, 12, 8]));
        assert_eq!(body["hidden_badges"], json!([19, 20]));
    }

    #[tokio::test]
    async fn badge_settings_reject_what_the_client_could_not_read_back() {
        let (client, fake) = client(vec![]);
        let cases = [
            BadgeSettings {
                order: vec![0],
                hidden: vec![],
            },
            BadgeSettings {
                order: vec![18, 18],
                hidden: vec![],
            },
            BadgeSettings {
                order: vec![18],
                hidden: vec![18],
            },
            BadgeSettings {
                order: vec![PINNED_BADGE],
                hidden: vec![],
            },
            BadgeSettings {
                order: vec![],
                hidden: vec![PINNED_BADGE],
            },
            BadgeSettings {
                order: vec![],
                hidden: vec![UNHIDEABLE_BADGE],
            },
            BadgeSettings {
                order: (1..=MAX_BADGE_SETTINGS as u32 + 1).collect(),
                hidden: vec![],
            },
        ];
        for settings in cases {
            assert!(
                matches!(
                    client.save_badge_settings(settings.clone()).await,
                    Err(Error::InvalidBadgeSettings)
                ),
                "{settings:?} should be rejected"
            );
        }
        assert_eq!(fake.requests.lock().unwrap().len(), 0);
    }

    #[tokio::test]
    async fn badge_settings_accept_an_empty_write_and_the_ceiling() {
        let (client, fake) = client(vec![
            response(200, json!({}), &[]),
            response(200, json!({}), &[]),
        ]);
        assert_eq!(
            client
                .save_badge_settings(BadgeSettings::default())
                .await
                .unwrap(),
            BadgeSettings::default()
        );
        // The ceiling is reachable, but staff is pinned and may not appear in the order.
        let full = BadgeSettings {
            order: (1..=MAX_BADGE_SETTINGS as u32 + 1)
                .filter(|id| *id != PINNED_BADGE)
                .collect(),
            hidden: vec![],
        };
        assert_eq!(full.order.len(), MAX_BADGE_SETTINGS);
        assert_eq!(
            client.save_badge_settings(full.clone()).await.unwrap(),
            full
        );
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }

    #[test]
    fn only_staff_and_nitro_tenure_are_fixed() {
        assert!(!hideable_badge(PINNED_BADGE));
        assert!(!hideable_badge(UNHIDEABLE_BADGE));
        assert!(hideable_badge(18));
        assert!(hideable_badge(12));
    }

    #[tokio::test]
    async fn user_badges_read_another_user_by_id() {
        let (client, fake) = client(vec![response(200, json!({"badges": []}), &[])]);
        assert!(client.user_badges(Some(7)).await.unwrap().is_empty());
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/users/7/badges"
        );
    }

    #[tokio::test]
    async fn user_badges_drop_a_malformed_entry_without_emptying_the_catalog() {
        let (client, _fake) = client(vec![response(
            200,
            json!({"badges": [
                {"name": "no id"},
                {"badge_id": "not a number"},
                {"badge_id": 5, "name": "Fine", "rarity": 9},
                {"badge_id": 6, "name": "x".repeat(201)}
            ]}),
            &[],
        )]);
        let badges = client.user_badges(None).await.unwrap();
        // The two entries without a usable id are dropped; the other two survive, with the
        // out-of-range rarity and the over-long name cleared rather than the badge lost.
        assert_eq!(badges.len(), 2);
        assert_eq!(badges[0].badge_id, 5);
        assert_eq!(badges[0].rarity, None, "an out-of-range rarity is dropped");
        assert_eq!(badges[0].name.as_deref(), Some("Fine"));
        assert_eq!(badges[1].badge_id, 6);
        assert_eq!(badges[1].name, None, "an over-long name is dropped");
    }

    #[tokio::test]
    async fn user_badges_treat_a_missing_array_as_empty() {
        let (client, _fake) = client(vec![response(200, json!({}), &[])]);
        assert!(client.user_badges(None).await.unwrap().is_empty());
    }

    #[tokio::test]
    async fn user_badges_reject_a_zero_id_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.user_badges(Some(0)).await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn guild_profile_reads_the_card_and_sorts_its_traits() {
        let (client, fake) = client(vec![response(
            200,
            json!({
                "id": "3",
                "name": "PaneCord",
                "icon_hash": "abc",
                "description": "A guild about panes",
                "brand_color_primary": "#5865F2",
                "traits": [
                    {"label": "Verified", "position": 1},
                    {"label": "Community", "emoji_name": "🌍", "position": 0}
                ],
                "online_count": 42,
                "member_count": 900
            }),
            &[],
        )]);
        let profile = client.guild_profile(3).await.unwrap();
        assert_eq!(profile.id.0, 3);
        assert_eq!(profile.name, "PaneCord");
        assert_eq!(profile.brand_color, Some(0x58_65F2));
        assert_eq!(profile.online_count, Some(42));
        assert_eq!(profile.member_count, Some(900));
        let labels: Vec<&str> = profile.traits.iter().map(|t| t.label.as_str()).collect();
        assert_eq!(labels, vec!["Community", "Verified"], "sorted by position");
        assert_eq!(profile.traits[0].emoji_name.as_deref(), Some("🌍"));
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/guilds/3/profile"
        );
    }

    #[tokio::test]
    async fn guild_profile_accepts_an_absent_brand_colour_and_no_traits() {
        let (client, _fake) = client(vec![response(200, json!({"id": "3", "name": "Bare"}), &[])]);
        let profile = client.guild_profile(3).await.unwrap();
        assert_eq!(profile.brand_color, None);
        assert!(profile.traits.is_empty());
        assert_eq!(profile.description, None);
    }

    #[tokio::test]
    async fn guild_profile_rejects_a_malformed_card() {
        // A brand colour that is not #rrggbb, a trait gap, a foreign id and an over-long
        // description are all malformed rather than something the UI could render.
        let (client, _fake) = client(vec![
            response(
                200,
                json!({"id":"3","name":"X","brand_color_primary":"blue"}),
                &[],
            ),
            response(
                200,
                json!({"id":"3","name":"X","traits":[{"label":"A","position":0},{"label":"B","position":2}]}),
                &[],
            ),
            response(200, json!({"id":"9","name":"X"}), &[]),
            response(
                200,
                json!({"id":"3","name":"X","description":"x".repeat(301)}),
                &[],
            ),
        ]);
        for _ in 0..4 {
            assert!(matches!(
                client.guild_profile(3).await,
                Err(Error::InvalidResponse)
            ));
        }
    }

    #[tokio::test]
    async fn guild_profile_rejects_a_zero_id_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.guild_profile(0).await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn ignoring_a_user_uses_the_relationship_ignore_route() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        client.ignore_user(1, 2).await.unwrap();
        client.unignore_user(1, 2).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "PUT");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/users/@me/relationships/2/ignore"
        );
        assert!(requests[0].1.body.is_none(), "the route takes no body");
        assert_eq!(requests[1].1.method, "DELETE");
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/users/@me/relationships/2/ignore"
        );
    }

    #[tokio::test]
    async fn ignoring_rejects_a_self_or_zero_target_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.ignore_user(1, 1).await,
            Err(Error::InvalidUserId)
        ));
        assert!(matches!(
            client.unignore_user(1, 0).await,
            Err(Error::InvalidUserId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn relationship_actions_and_dm_use_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(200, json!({"id":"9","type":1}), &[]),
        ]);
        client.send_friend_request(1, 2).await.unwrap();
        client.accept_friend_request(1, 2).await.unwrap();
        client.remove_relationship(1, 2).await.unwrap();
        client.block_user(1, 2).await.unwrap();
        assert_eq!(client.open_dm(1, 2).await.unwrap().id.0, 9);
        let requests = fake.requests.lock().unwrap();
        for (i, (method, path, body)) in [
            ("PUT", "/users/@me/relationships/2", Some(json!({}))),
            ("PUT", "/users/@me/relationships/2", Some(json!({}))),
            ("DELETE", "/users/@me/relationships/2", None),
            ("PUT", "/users/@me/relationships/2", Some(json!({"type":2}))),
            (
                "POST",
                "/users/@me/channels",
                Some(json!({"recipients":["2"]})),
            ),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[i].1;
            assert_eq!(request.method, method);
            assert_eq!(request.url, format!("https://discord.com/api/v9{path}"));
            assert!(
                request
                    .headers
                    .iter()
                    .any(|h| h.name == "Authorization" && h.value == "secret-token")
            );
            assert_eq!(
                request
                    .body
                    .as_ref()
                    .map(|b| serde_json::from_slice::<serde_json::Value>(b).unwrap()),
                body
            );
        }
    }
    #[tokio::test]
    async fn relationship_validation_errors_and_ambiguous_writes() {
        let (client, fake) = client(vec![
            response(403, json!({"code": 42, "message":"denied"}), &[]),
            Err(TransportError::Timeout),
            response(200, json!({"id":"9","type":3}), &[]),
            response(200, json!({"id":"9"}), &[]),
        ]);
        for (own, target) in [(0, 2), (1, 0), (1, 1)] {
            assert!(matches!(
                client.send_friend_request(own, target).await,
                Err(Error::InvalidUserId)
            ));
            assert!(matches!(
                client.open_dm(own, target).await,
                Err(Error::InvalidUserId)
            ));
        }
        assert!(matches!(
            client.block_user(1, 2).await,
            Err(Error::Http {
                status: 403,
                code: Some(42),
                ..
            })
        ));
        assert!(matches!(
            client.remove_relationship(1, 2).await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
        assert!(matches!(
            client.open_dm(1, 2).await,
            Err(Error::InvalidResponse)
        ));
        assert!(matches!(
            client.open_dm(1, 2).await,
            Err(Error::InvalidResponse)
        ));
        client.cancel();
        assert!(matches!(
            client.accept_friend_request(1, 2).await,
            Err(Error::Cancelled)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 4);
    }
    #[tokio::test]
    async fn search_distinguishes_hits_from_context() {
        let message = |id: &str, hit: Option<bool>| {
            let mut value = json!({"id":id,"channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"});
            if let Some(hit) = hit {
                value["hit"] = json!(hit);
            }
            value
        };
        let (client, _) = client(vec![response(
            200,
            json!({"total_results":1,"messages":[[message("1",None),message("2",Some(true)),message("3",Some(false))]]}),
            &[],
        )]);
        let page = client
            .search_guild(9, &SearchQuery::default())
            .await
            .unwrap();
        assert_eq!(page.messages[0].iter().filter(|m| m.hit).count(), 1);
        assert_eq!(page.messages[0][1].message.id.0, 2);
    }

    #[tokio::test]
    async fn search_encodes_filters_and_preserves_pagination() {
        let (client, fake) = client(vec![response(
            200,
            json!({"total_results": 42, "messages": []}),
            &[],
        )]);
        let query = SearchQuery {
            content: Some("hello & ż".into()),
            author_ids: vec![1, 2],
            channel_ids: vec![3],
            has: vec!["image".into()],
            min_id: Some(4),
            max_id: Some(5),
            offset: 25,
            ..Default::default()
        };
        let page = client.search_guild(9, &query).await.unwrap();
        assert_eq!(page.total_results, 42);
        assert!(page.messages.is_empty());
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/guilds/9/messages/search?limit=25&offset=25&content=hello%20%26%20%C5%BC&author_id=1&author_id=2&channel_id=3&has=image&min_id=4&max_id=5"
        );
    }

    #[tokio::test]
    async fn search_encodes_every_extended_filter() {
        let (client, fake) = client(vec![response(
            200,
            json!({"total_results": 0, "messages": []}),
            &[],
        )]);
        let query = SearchQuery {
            sort_by: Some(SearchSort::Timestamp),
            sort_order: Some(SortOrder::Ascending),
            pinned: Some(true),
            mention: Some(6),
            link: Some("example.com/a b".into()),
            embed_type: Some("image".into()),
            attachment_filename: Some("report final.pdf".into()),
            attachment_extension: Some("pdf".into()),
            include_nsfw: Some(false),
            slop: Some(2),
            ..Default::default()
        };
        client.search_channel(7, &query).await.unwrap();
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/channels/7/messages/search?limit=25&offset=0&sort_by=timestamp&sort_order=asc&pinned=true&mention=6&link=example.com%2Fa%20b&embed_type=image&attachment_filename=report%20final.pdf&attachment_extension=pdf&include_nsfw=false&slop=2"
        );
    }

    #[tokio::test]
    async fn search_omits_absent_and_empty_extended_filters() {
        let (client, fake) = client(vec![
            response(200, json!({"total_results": 0, "messages": []}), &[]),
            response(200, json!({"total_results": 0, "messages": []}), &[]),
        ]);
        client
            .search_guild(9, &SearchQuery::default())
            .await
            .unwrap();
        let empty = SearchQuery {
            link: Some(String::new()),
            attachment_filename: Some(String::new()),
            attachment_extension: Some(String::new()),
            ..Default::default()
        };
        client.search_guild(9, &empty).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/9/messages/search?limit=25&offset=0"
        );
        assert_eq!(requests[1].1.url, requests[0].1.url);
    }

    #[tokio::test]
    async fn search_rejects_invalid_extended_filters_before_transport() {
        let (client, fake) = client(vec![]);
        let long = "x".repeat(257);
        assert!(matches!(
            client
                .search_guild(
                    9,
                    &SearchQuery {
                        mention: Some(0),
                        ..Default::default()
                    }
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .search_guild(
                    9,
                    &SearchQuery {
                        slop: Some(3),
                        ..Default::default()
                    }
                )
                .await,
            Err(Error::InvalidSearchOffset)
        ));
        assert!(matches!(
            client
                .search_guild(
                    9,
                    &SearchQuery {
                        embed_type: Some("gif".into()),
                        ..Default::default()
                    }
                )
                .await,
            Err(Error::InvalidSearchOffset)
        ));
        assert!(matches!(
            client
                .search_guild(
                    9,
                    &SearchQuery {
                        link: Some(long.clone()),
                        ..Default::default()
                    }
                )
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .search_guild(
                    9,
                    &SearchQuery {
                        attachment_filename: Some(long.clone()),
                        ..Default::default()
                    }
                )
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .search_guild(
                    9,
                    &SearchQuery {
                        attachment_extension: Some(long),
                        ..Default::default()
                    }
                )
                .await,
            Err(Error::InvalidName)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test(start_paused = true)]
    async fn search_retries_indexing_and_channel_errors_propagate() {
        let (client, fake) = client(vec![
            response(202, json!({"retry_after": 0}), &[]),
            response(200, json!({"total_results": 0, "messages": []}), &[]),
            response(403, json!({"message":"Forbidden"}), &[]),
        ]);
        client
            .search_channel(7, &SearchQuery::default())
            .await
            .unwrap();
        assert!(matches!(
            client.search_channel(7, &SearchQuery::default()).await,
            Err(Error::Http { status: 403, .. })
        ));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert!(requests[0].1.url.contains("/channels/7/messages/search"));
        assert!(requests[1].0.duration_since(requests[0].0) >= Duration::from_millis(100));
    }

    #[tokio::test(start_paused = true)]
    async fn search_indexing_is_bounded_and_cancelled() {
        let (first_client, _) = client(vec![response(202, json!({"retry_after": 30}), &[])]);
        assert!(matches!(
            first_client.search_guild(1, &SearchQuery::default()).await,
            Err(Error::SearchIndexing {
                retry_after_ms: 30000
            })
        ));
        let (client, _) = client(vec![response(202, json!({"retry_after": 5}), &[])]);
        let task = async {
            tokio::task::yield_now().await;
            client.cancel();
        };
        let query = SearchQuery::default();
        let (result, ()) = tokio::join!(client.search_guild(1, &query), task);
        assert!(matches!(result, Err(Error::Cancelled)));
        assert!(matches!(
            client
                .search_guild(
                    1,
                    &SearchQuery {
                        offset: 9976,
                        ..Default::default()
                    }
                )
                .await,
            Err(Error::InvalidSearchOffset)
        ));
    }

    #[tokio::test]
    async fn channel_notification_patch_is_partial_and_authenticated() {
        let result = json!({"guild_id":"5","channel_overrides":[{"channel_id":"9","muted":true}]});
        let (client, fake) = client(vec![response(200, result.clone(), &[])]);
        assert_eq!(
            client
                .update_channel_notifications(
                    5,
                    9,
                    Some(pc_account::NotificationLevel::Mentions),
                    Some(true),
                    None,
                    false,
                    None,
                    None,
                )
                .await
                .unwrap(),
            result
        );
        let requests = fake.requests.lock().unwrap();
        let req = &requests[0].1;
        assert_eq!(req.method, "PATCH");
        assert_eq!(
            req.url,
            "https://discord.com/api/v9/users/@me/guilds/5/settings"
        );
        assert!(
            req.headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(req.body.as_ref().unwrap()).unwrap(),
            json!({"channel_overrides":{"9":{"message_notifications":1,"muted":true}}})
        );
    }
    #[tokio::test]
    async fn channel_notification_mute_config_carries_window_and_end_time() {
        let (client, fake) = client(vec![response(200, json!({"guild_id":"5"}), &[])]);
        client
            .update_channel_notifications(
                5,
                9,
                None,
                None,
                Some(ChannelMuteConfig {
                    selected_time_window: 3600,
                    end_time: Some("2024-05-01T12:00:00+00:00".into()),
                }),
                false,
                None,
                None,
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"channel_overrides":{"9":{"mute_config":{"selected_time_window":3600,"end_time":"2024-05-01T12:00:00+00:00"}}}})
        );
    }
    #[tokio::test]
    async fn channel_notification_cleared_mute_sends_null_end_time() {
        let (client, fake) = client(vec![response(200, json!({"guild_id":"5"}), &[])]);
        client
            .update_channel_notifications(
                5,
                9,
                None,
                Some(false),
                Some(ChannelMuteConfig::default()),
                false,
                None,
                None,
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"channel_overrides":{"9":{"muted":false,"mute_config":{"selected_time_window":0,"end_time":null}}}})
        );
    }
    #[tokio::test]
    async fn channel_notification_cleared_window_sends_an_explicit_null() {
        let (client, fake) = client(vec![response(200, json!({"guild_id":"5"}), &[])]);
        client
            .update_channel_notifications(5, 9, None, Some(false), None, true, None, None)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"channel_overrides":{"9":{"muted":false,"mute_config":null}}})
        );
    }
    #[tokio::test]
    async fn channel_notification_rejects_a_window_and_a_clear_at_once() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .update_channel_notifications(
                    5,
                    9,
                    None,
                    None,
                    Some(ChannelMuteConfig::default()),
                    true,
                    None,
                    None,
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test]
    async fn channel_notification_suppress_flags_are_sent() {
        let (client, fake) = client(vec![response(200, json!({"guild_id":"5"}), &[])]);
        client
            .update_channel_notifications(5, 9, None, None, None, false, Some(true), Some(false))
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"channel_overrides":{"9":{"suppress_everyone":true,"suppress_roles":false}}})
        );
    }
    #[tokio::test]
    async fn channel_notification_empty_override_is_rejected() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .update_channel_notifications(5, 9, None, None, None, false, None, None)
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test]
    async fn channel_notification_malformed_mute_end_time_is_rejected() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .update_channel_notifications(
                    5,
                    9,
                    None,
                    None,
                    Some(ChannelMuteConfig {
                        selected_time_window: 60,
                        end_time: Some("2024-05-01\n12:00".into()),
                    }),
                    false,
                    None,
                    None,
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test]
    async fn profile_patch_carries_only_the_supplied_fields() {
        let (client, fake) = client(vec![response(
            200,
            json!({"id":"1","username":"new_name","global_name":"New"}),
            &[],
        )]);
        let user = client
            .modify_current_user(
                Some("new_name".into()),
                None,
                Some("data:image/png;base64,AAA".into()),
                false,
            )
            .await
            .unwrap();
        assert_eq!(user.username, "new_name");
        let requests = fake.requests.lock().unwrap();
        let req = &requests[0].1;
        assert_eq!(req.method, "PATCH");
        assert_eq!(req.url, "https://discord.com/api/v9/users/@me");
        assert!(
            req.headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(req.body.as_ref().unwrap()).unwrap(),
            json!({"username":"new_name","avatar":"data:image/png;base64,AAA"})
        );
    }
    #[tokio::test]
    async fn profile_clear_avatar_sends_null() {
        let (client, fake) = client(vec![response(200, json!({"id":"1"}), &[])]);
        client
            .modify_current_user(None, Some("New".into()), None, true)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"global_name":"New","avatar":null})
        );
    }
    #[tokio::test]
    async fn profile_rejections_never_reach_the_transport() {
        let (client, fake) = client(vec![]);
        for username in ["a", "has space", "Upper", "bad-dash", &"x".repeat(33)] {
            assert!(matches!(
                client
                    .modify_current_user(Some(username.into()), None, None, false)
                    .await,
                Err(Error::InvalidName)
            ));
        }
        for global_name in ["", "line\nbreak", &"x".repeat(33)] {
            assert!(matches!(
                client
                    .modify_current_user(None, Some(global_name.into()), None, false)
                    .await,
                Err(Error::InvalidName)
            ));
        }
        for avatar in ["https://example.com/a.png", "data:image/png,AAA"] {
            assert!(matches!(
                client
                    .modify_current_user(None, None, Some(avatar.into()), false)
                    .await,
                Err(Error::InvalidImage)
            ));
        }
        assert!(matches!(
            client
                .modify_current_user(None, None, Some("data:image/png;base64,AAA".into()), true)
                .await,
            Err(Error::InvalidImage)
        ));
        assert!(matches!(
            client.modify_current_user(None, None, None, false).await,
            Err(Error::InvalidProfile)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test]
    async fn settings_patch_carries_only_the_supplied_fields() {
        let (client, fake) = client(vec![response(200, json!({"status":"idle"}), &[])]);
        let patch = UserSettingsPatch {
            status: Some("idle".into()),
            custom_status_text: Some("brb".into()),
            message_display_compact: Some(true),
            ..Default::default()
        };
        assert_eq!(
            client.modify_user_settings(patch).await.unwrap(),
            json!({"status":"idle"})
        );
        let requests = fake.requests.lock().unwrap();
        let req = &requests[0].1;
        assert_eq!(req.method, "PATCH");
        assert_eq!(req.url, "https://discord.com/api/v9/users/@me/settings");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(req.body.as_ref().unwrap()).unwrap(),
            json!({"status":"idle","custom_status":{"text":"brb"},"message_display_compact":true})
        );
    }
    #[tokio::test]
    async fn settings_patch_carries_every_privacy_field() {
        let (client, fake) = client(vec![response(200, json!({}), &[])]);
        client
            .modify_user_settings(UserSettingsPatch {
                explicit_content_filter: Some(2),
                friend_source_flags: Some(FriendSourceFlags {
                    all: true,
                    mutual_guilds: false,
                    mutual_friends: true,
                }),
                default_guilds_restricted: Some(true),
                restricted_guilds: Some(vec![5, 7]),
                allow_accessibility_detection: Some(false),
                detect_platform_accounts: Some(true),
                passwordless: Some(false),
                contact_sync_enabled: Some(true),
                activity_joining_restricted: Some(false),
                view_nsfw_guilds: Some(true),
                view_nsfw_commands: Some(false),
                developer_mode: Some(true),
                disable_games_tab: Some(false),
                enable_tts_command: Some(true),
                stream_notifications_enabled: Some(false),
                show_current_game: Some(true),
                ..Default::default()
            })
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "explicit_content_filter": 2,
                "friend_source_flags": {"all": true, "mutual_guilds": false, "mutual_friends": true},
                "default_guilds_restricted": true,
                "restricted_guilds": ["5", "7"],
                "allow_accessibility_detection": false,
                "detect_platform_accounts": true,
                "passwordless": false,
                "contact_sync_enabled": true,
                "activity_joining_restricted": false,
                "view_nsfw_guilds": true,
                "view_nsfw_commands": false,
                "developer_mode": true,
                "disable_games_tab": false,
                "enable_tts_command": true,
                "stream_notifications_enabled": false,
                "show_current_game": true
            })
        );
    }
    #[tokio::test]
    async fn settings_accept_an_empty_restricted_guild_list() {
        let (client, fake) = client(vec![response(200, json!({}), &[])]);
        client
            .modify_user_settings(UserSettingsPatch {
                restricted_guilds: Some(Vec::new()),
                ..Default::default()
            })
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"restricted_guilds": []})
        );
    }
    #[tokio::test]
    async fn settings_reject_invalid_privacy_values() {
        let (client, fake) = client(vec![]);
        let rejected = [
            UserSettingsPatch {
                explicit_content_filter: Some(3),
                ..Default::default()
            },
            UserSettingsPatch {
                restricted_guilds: Some(vec![5, 0]),
                ..Default::default()
            },
            UserSettingsPatch {
                restricted_guilds: Some(vec![5, 5]),
                ..Default::default()
            },
            UserSettingsPatch {
                restricted_guilds: Some((1..=MAX_RESTRICTED_GUILDS as u64 + 1).collect()),
                ..Default::default()
            },
        ];
        for patch in rejected {
            assert!(matches!(
                client.modify_user_settings(patch).await,
                Err(Error::InvalidProfile)
            ));
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test]
    async fn settings_clear_custom_status_sends_null() {
        let (client, fake) = client(vec![response(200, json!({}), &[])]);
        client
            .modify_user_settings(UserSettingsPatch {
                clear_custom_status: true,
                theme: Some("light".into()),
                ..Default::default()
            })
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"theme":"light","custom_status":null})
        );
    }
    #[tokio::test]
    async fn settings_rejections_never_reach_the_transport() {
        let (client, fake) = client(vec![]);
        let rejected = [
            UserSettingsPatch {
                status: Some("away".into()),
                ..Default::default()
            },
            UserSettingsPatch {
                theme: Some("midnight".into()),
                ..Default::default()
            },
            UserSettingsPatch {
                locale: Some(String::new()),
                ..Default::default()
            },
            UserSettingsPatch {
                locale: Some("en US".into()),
                ..Default::default()
            },
            UserSettingsPatch {
                locale: Some("x".repeat(36)),
                ..Default::default()
            },
            UserSettingsPatch {
                custom_status_text: Some("x".repeat(129)),
                ..Default::default()
            },
            UserSettingsPatch {
                custom_status_text: Some("tab\there".into()),
                ..Default::default()
            },
            UserSettingsPatch {
                custom_status_emoji: Some("x".repeat(65)),
                ..Default::default()
            },
            UserSettingsPatch {
                clear_custom_status: true,
                custom_status_text: Some("brb".into()),
                ..Default::default()
            },
            UserSettingsPatch {
                clear_custom_status: true,
                custom_status_emoji: Some("wave".into()),
                ..Default::default()
            },
            UserSettingsPatch::default(),
        ];
        for patch in rejected {
            assert!(matches!(
                client.modify_user_settings(patch).await,
                Err(Error::InvalidProfile)
            ));
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test(start_paused = true)]
    async fn rate_limit_is_retried_after_deadline() {
        let (client, fake) = client(vec![
            response(429, json!({"retry_after":2.0,"global":true}), &[]),
            response(200, json!({"id":"1"}), &[]),
        ]);
        client.current_user().await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert!(requests[1].0.duration_since(requests[0].0) >= Duration::from_secs(2));
    }
    #[tokio::test]
    async fn long_rate_limit_returns_without_waiting() {
        let (client, fake) = client(vec![response(
            429,
            json!({"retry_after":3600,"global":true}),
            &[],
        )]);
        let error = client.current_user().await.unwrap_err();
        assert!(matches!(
            error,
            Error::RateLimited {
                retry_after_ms: 3_600_000,
                global: true,
                ..
            }
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }
    #[tokio::test]
    async fn post_transport_failure_is_never_retried() {
        let (client, fake) = client(vec![Err(TransportError::Timeout)]);
        assert!(matches!(
            client
                .send_message(1, "hi".into(), "123".into(), None, false, false)
                .await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }
    #[tokio::test]
    async fn a_silent_message_sets_the_suppress_notifications_flag() {
        let (client, fake) = client(vec![
            response(
                200,
                json!({"id":"1","channel_id":"5","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"hi"}),
                &[],
            ),
            response(
                200,
                json!({"id":"2","channel_id":"5","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"hi"}),
                &[],
            ),
        ]);
        client
            .send_message(5, "hi".into(), "1".into(), None, true, false)
            .await
            .unwrap();
        client
            .send_message(5, "hi".into(), "2".into(), None, false, false)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        let silent: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(silent["flags"], json!(SUPPRESS_NOTIFICATIONS));
        assert_eq!(silent["flags"], json!(4096));
        // A normal message leaves the field out rather than sending zero.
        let normal: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_deref().unwrap()).unwrap();
        assert!(normal.get("flags").is_none());
    }
    #[tokio::test]
    async fn a_tts_message_sets_the_tts_field() {
        let (client, fake) = client(vec![
            response(
                200,
                json!({"id":"1","channel_id":"5","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"hi"}),
                &[],
            ),
            response(
                200,
                json!({"id":"2","channel_id":"5","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"hi"}),
                &[],
            ),
        ]);
        client
            .send_message(5, "hi".into(), "1".into(), None, false, true)
            .await
            .unwrap();
        client
            .send_message(5, "hi".into(), "2".into(), None, false, false)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        let spoken: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(spoken["tts"], json!(true));
        // A normal message leaves the field out rather than sending false.
        let normal: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_deref().unwrap()).unwrap();
        assert!(normal.get("tts").is_none());
    }
    #[tokio::test]
    async fn a_tts_message_can_also_be_silent() {
        let (client, fake) = client(vec![response(
            200,
            json!({"id":"1","channel_id":"5","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"hi"}),
            &[],
        )]);
        client
            .send_message(5, "hi".into(), "1".into(), None, true, true)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(body["tts"], json!(true));
        assert_eq!(body["flags"], json!(SUPPRESS_NOTIFICATIONS));
    }
    #[tokio::test]
    async fn unauthorized_is_distinct_from_missing_permissions_and_redacts_token() {
        let (client, _) = client(vec![
            response(401, json!({"code":40001,"message":"bad secret-token"}), &[]),
            response(
                403,
                json!({"code":50013,"message":"Missing Permissions"}),
                &[],
            ),
        ]);
        let error = client.current_user().await.unwrap_err();
        assert!(matches!(error, Error::AuthInvalid { .. }));
        assert!(!error.to_string().contains("secret-token"));
        assert!(matches!(
            client.current_user().await,
            Err(Error::Http { status: 403, .. })
        ));
    }
    #[tokio::test]
    async fn active_threads_are_filtered_by_parent() {
        let (client, fake) = client(vec![response(
            200,
            json!({"threads":[
            {"id":"1","type":11,"parent_id":"10","name":"First","last_message_id":"99","message_count":6},
            {"id":"2","type":11,"parent_id":"11","name":"Other","last_message_id":"unavailable"},
            {"id":"3","type":11,"parent_id":"10","name":"Third","last_message_id":"unavailable","message_count":-1}
        ],"members":[]}),
            &[],
        )]);
        let threads = client.active_threads(5, 10).await.unwrap();
        assert_eq!(threads.len(), 2);
        assert_eq!(threads[0].id.0, 1);
        assert_eq!(threads[0].last_message_id.map(|id| id.0), Some(99));
        assert_eq!(threads[0].message_count, Some(6));
        assert_eq!(threads[1].id.0, 3);
        assert_eq!(threads[1].last_message_id, None);
        assert_eq!(threads[1].message_count, None);
        assert!(
            fake.requests.lock().unwrap()[0]
                .1
                .url
                .ends_with("/guilds/5/threads/active")
        );
    }
    #[tokio::test]
    async fn active_threads_keep_the_current_accounts_membership() {
        let (client, _) = client(vec![response(
            200,
            json!({"threads":[
                {"id":"1","type":11,"parent_id":"10","name":"Joined",
                 "member":{"id":"1","user_id":"7","join_timestamp":"2026-01-01T00:00:00Z","flags":1}},
                {"id":"2","type":11,"parent_id":"10","name":"Joined via sibling membership"},
                {"id":"3","type":11,"parent_id":"10","name":"Not joined"}
            ],"members":[{"id":"1","user_id":"7","flags":8},
                {"id":"2","user_id":"7","flags":2}, {"id":"3","flags":"bad"},
                {"id":"4","user_id":"7","flags":1}]}),
            &[],
        )]);
        let threads = client.active_threads(5, 10).await.unwrap();
        assert_eq!(threads.len(), 3);
        let joined = threads.iter().find(|t| t.id.0 == 1).unwrap();
        let member = joined.member.as_ref().unwrap();
        assert_eq!(member.user_id.map(|id| id.0), Some(7));
        assert_eq!(
            member.join_timestamp.as_deref(),
            Some("2026-01-01T00:00:00Z")
        );
        assert_eq!(member.flags, Some(1));
        assert_eq!(
            threads[1].member.as_ref().and_then(|member| member.flags),
            Some(2)
        );
        assert!(
            threads
                .iter()
                .find(|t| t.id.0 == 3)
                .unwrap()
                .member
                .is_none()
        );
    }
    #[tokio::test]
    async fn archived_pages_preserve_cursors_and_use_authenticated_routes() {
        let (client, fake) = client(vec![
            response(
                200,
                json!({"threads":[{"id":"22","type":11,"parent_id":"10","thread_metadata":{"archive_timestamp":"2026-01-02T10:00:00+00:00"}}],"members":[{"id":"22","user_id":"7"}],"has_more":true}),
                &[],
            ),
            response(
                200,
                json!({"threads":[{"id":"21","type":12,"parent_id":"10"}],"members":[{"id":"21","user_id":"7"}],"has_more":false}),
                &[],
            ),
        ]);
        let public = client
            .public_archived_threads(10, Some("2026-01-02T10:00:00+00:00"), 50)
            .await
            .unwrap();
        assert!(public.has_more);
        assert_eq!(public.threads[0].channel.id.0, 22);
        assert!(public.threads[0].channel.member.is_some());
        assert_eq!(
            public.threads[0]
                .thread_metadata
                .as_ref()
                .unwrap()
                .archive_timestamp
                .as_deref(),
            Some("2026-01-02T10:00:00+00:00")
        );
        let private = client
            .joined_private_archived_threads(10, Some(22), 1)
            .await
            .unwrap();
        assert!(!private.has_more);
        assert_eq!(private.threads[0].channel.id.0, 21);
        assert!(private.threads[0].channel.member.is_some());
        assert!(private.threads[0].thread_metadata.is_none());
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/10/threads/archived/public?limit=50&before=2026-01-02T10%3A00%3A00%2B00%3A00"
        );
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/channels/10/users/@me/threads/archived/private?limit=1&before=22"
        );
        for (_, request) in requests.iter() {
            assert_eq!(request.method, "GET");
            assert!(
                request
                    .headers
                    .iter()
                    .any(|h| h.name == "Authorization" && h.value == "secret-token")
            );
        }
    }
    #[tokio::test]
    async fn archived_pages_validate_and_propagate_errors_and_cancellation() {
        let (client, fake) = client(vec![
            response(403, json!({"message":"Forbidden"}), &[]),
            response(200, json!({"threads":[],"members":[]}), &[]),
            Err(TransportError::Timeout),
        ]);
        assert!(matches!(
            client.public_archived_threads(1, None, 0).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.joined_private_archived_threads(1, None, 101).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.public_archived_threads(1, None, 1).await,
            Err(Error::Http { status: 403, .. })
        ));
        assert!(matches!(
            client.joined_private_archived_threads(1, None, 1).await,
            Err(Error::InvalidResponse)
        ));
        assert!(matches!(
            client.public_archived_threads(1, None, 1).await,
            Err(Error::Transport)
        ));
        client.cancel();
        assert!(matches!(
            client.joined_private_archived_threads(1, None, 1).await,
            Err(Error::Cancelled)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 3);
    }
    #[tokio::test]
    async fn pins_follow_cursor_and_project_messages_in_pin_order() {
        let message = |id| json!({"id":id,"channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"});
        let (client, fake) = client(vec![
            response(
                200,
                json!({"items":[{"pinned_at":"2026-01-02T10:00:00+00:00","message":message("4")}],"has_more":true}),
                &[],
            ),
            response(
                200,
                json!({"items":[{"pinned_at":"2026-01-01T00:00:00Z","message":message("3")}],"has_more":false}),
                &[],
            ),
        ]);
        let pins = client.pins(10).await.unwrap();
        assert_eq!(pins.iter().map(|m| m.id.0).collect::<Vec<_>>(), vec![4, 3]);
        let requests = fake.requests.lock().unwrap();
        assert!(
            requests[0]
                .1
                .url
                .ends_with("/channels/10/messages/pins?limit=50")
        );
        assert!(
            requests[1]
                .1
                .url
                .ends_with("&before=2026-01-02T10%3A00%3A00%2B00%3A00")
        );
        assert!(
            requests[0]
                .1
                .headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
    }
    #[tokio::test]
    async fn own_reactions_encode_one_path_segment_and_accept_204() {
        let mut empty = response(204, json!(null), &[]).unwrap();
        empty.body.clear();
        let (client, fake) = client(vec![Ok(empty.clone()), Ok(empty)]);
        client
            .set_reaction(10, 12, "👍".into(), true)
            .await
            .unwrap();
        client
            .set_reaction(10, 12, "blob:123".into(), false)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert!(requests[0].1.url.ends_with("/reactions/%F0%9F%91%8D/@me"));
        assert!(requests[1].1.url.ends_with("/reactions/blob%3A123/@me"));
        for (_, req) in requests.iter() {
            assert!(
                req.headers
                    .iter()
                    .any(|h| h.name == "Authorization" && h.value == "secret-token")
            );
        }
    }
    #[tokio::test]
    async fn reaction_users_page_by_after_and_validate_first() {
        let users = json!([
            {"id":"2","username":"two","global_name":"Two"},
            {"id":"3","username":"three"}
        ]);
        let (client, fake) = client(vec![
            response(200, users.clone(), &[]),
            response(200, users, &[]),
        ]);
        let first = client
            .reaction_users(10, 12, "👍".into(), None, 25)
            .await
            .unwrap();
        assert_eq!(first.len(), 2);
        assert_eq!(first[0].id.0, 2);
        assert_eq!(first[1].id.0, 3);
        client
            .reaction_users(10, 12, "blob:123".into(), Some(3), 100)
            .await
            .unwrap();
        for (channel, message, emoji, after, limit) in [
            (0, 12, "👍", None, 25),
            (10, 0, "👍", None, 25),
            (10, 12, "   ", None, 25),
            (10, 12, "👍", None, 0),
            (10, 12, "👍", None, 101),
            (10, 12, "👍", Some(0), 25),
        ] {
            assert!(
                client
                    .reaction_users(channel, message, emoji.into(), after, limit)
                    .await
                    .is_err(),
                "{channel} {message} {emoji:?} {after:?} {limit} must be rejected"
            );
        }
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests.len(),
            2,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].1.method, "GET");
        assert!(
            requests[0]
                .1
                .url
                .ends_with("/channels/10/messages/12/reactions/%F0%9F%91%8D?limit=25")
        );
        assert!(
            requests[1]
                .1
                .url
                .ends_with("/channels/10/messages/12/reactions/blob%3A123?limit=100&after=3")
        );
    }
    #[tokio::test]
    async fn edit_and_delete_use_authenticated_message_routes() {
        let message = json!({"id":"12","channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"changed"});
        let mut empty = response(204, json!(null), &[]).unwrap();
        empty.body.clear();
        let (client, fake) = client(vec![response(200, message, &[]), Ok(empty)]);
        client.edit_message(10, 12, "changed".into()).await.unwrap();
        client.delete_message(10, 12).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        for (_, req) in requests.iter() {
            assert_eq!(
                req.url,
                "https://discord.com/api/v9/channels/10/messages/12"
            );
            assert!(
                req.headers
                    .iter()
                    .any(|h| h.name == "Authorization" && h.value == "secret-token")
            );
        }
        assert_eq!(requests[0].1.method, "PATCH");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"content":"changed"})
        );
        assert_eq!(requests[1].1.method, "DELETE");
        assert!(requests[1].1.body.is_none());
    }
    #[tokio::test]
    async fn acknowledgement_uses_authenticated_route_and_payload() {
        let (client, fake) = client(vec![response(200, json!({"token": null}), &[])]);
        client.acknowledge_message(10, 12).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        let req = &requests[0].1;
        assert_eq!(req.method, "POST");
        assert_eq!(
            req.url,
            "https://discord.com/api/v9/channels/10/messages/12/ack"
        );
        assert!(
            req.headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
        assert!(
            req.headers
                .iter()
                .any(|h| h.name == "Content-Type" && h.value == "application/json")
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(req.body.as_ref().unwrap()).unwrap(),
            json!({"token": null})
        );
    }
    #[tokio::test]
    async fn mark_unread_sends_a_manual_acknowledge_before_the_message() {
        let (client, fake) = client(vec![response(200, json!({}), &[])]);
        client.mark_unread(10, 11, 2).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        let req = &requests[0].1;
        assert_eq!(req.method, "POST");
        assert_eq!(
            req.url,
            "https://discord.com/api/v9/channels/10/messages/11/ack"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(req.body.as_ref().unwrap()).unwrap(),
            json!({"manual": true, "mention_count": 2})
        );
    }
    #[tokio::test]
    async fn burst_reactions_name_the_burst_type() {
        let mut empty = response(204, json!(null), &[]).unwrap();
        empty.body.clear();
        let (client, fake) = client(vec![Ok(empty.clone()), Ok(empty)]);
        client
            .set_burst_reaction(10, 12, "👍".into(), true)
            .await
            .unwrap();
        client
            .set_burst_reaction(10, 12, "blob:123".into(), false)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "PUT");
        assert!(
            requests[0]
                .1
                .url
                .ends_with("/reactions/%F0%9F%91%8D/@me?type=1")
        );
        assert_eq!(requests[1].1.method, "DELETE");
        assert!(
            requests[1]
                .1
                .url
                .ends_with("/reactions/blob%3A123/@me?type=1")
        );
    }
    #[tokio::test]
    async fn friend_request_by_username_posts_the_name() {
        let mut empty = response(204, json!(null), &[]).unwrap();
        empty.body.clear();
        let (client, fake) = client(vec![Ok(empty)]);
        client
            .send_friend_request_by_username("  @wumpus ")
            .await
            .unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            let req = &requests[0].1;
            assert_eq!(req.method, "POST");
            assert!(req.url.ends_with("/users/@me/relationships"));
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(req.body.as_ref().unwrap()).unwrap(),
                json!({"username": "wumpus", "discriminator": null})
            );
        }
        for bad in ["", "   ", "a b", &"x".repeat(33)] {
            assert!(client.send_friend_request_by_username(bad).await.is_err());
        }
    }
    #[tokio::test]
    async fn bulk_acknowledge_sends_every_channel_in_one_request() {
        let (client, fake) = client(vec![response(200, json!({}), &[])]);
        let acked = client
            .acknowledge_bulk(&[(10, 100), (11, 101)])
            .await
            .unwrap();
        assert_eq!(acked, 2);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        let req = &requests[0].1;
        assert_eq!(req.method, "POST");
        assert_eq!(req.url, "https://discord.com/api/v9/read-states/ack-bulk");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(req.body.as_ref().unwrap()).unwrap(),
            json!({"read_states": [
                {"channel_id": "10", "message_id": "100", "read_state_type": 0},
                {"channel_id": "11", "message_id": "101", "read_state_type": 0}
            ]})
        );
    }

    #[tokio::test]
    async fn bulk_acknowledge_chunks_a_long_list() {
        let states: Vec<(u64, u64)> = (0..150).map(|i| (10 + i, 1_000 + i)).collect();
        let (client, fake) = client(vec![
            response(200, json!({}), &[]),
            response(200, json!({}), &[]),
        ]);
        let acked = client.acknowledge_bulk(&states).await.unwrap();
        assert_eq!(acked, 150);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2, "150 states split into 100 and 50");
        let first =
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap();
        let second =
            serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                .unwrap();
        assert_eq!(first["read_states"].as_array().unwrap().len(), 100);
        assert_eq!(second["read_states"].as_array().unwrap().len(), 50);
    }

    #[tokio::test]
    async fn bulk_acknowledge_rejects_bad_input_before_transport() {
        let (client, fake) = client(vec![]);
        assert_eq!(
            client.acknowledge_bulk(&[]).await.unwrap_err().to_string(),
            "bulk acknowledge needs between 1 and 1024 distinct channel ids"
        );
        assert_eq!(
            client
                .acknowledge_bulk(&[(10, 100), (10, 101)])
                .await
                .unwrap_err()
                .to_string(),
            "bulk acknowledge needs between 1 and 1024 distinct channel ids",
            "a repeated channel is refused"
        );
        assert_eq!(
            client
                .acknowledge_bulk(&[(0, 100)])
                .await
                .unwrap_err()
                .to_string(),
            "invalid ID"
        );
        assert_eq!(
            client
                .acknowledge_bulk(&[(10, 0)])
                .await
                .unwrap_err()
                .to_string(),
            "invalid ID"
        );
        let too_many: Vec<(u64, u64)> = (0..1025).map(|i| (10 + i, 1_000 + i)).collect();
        assert_eq!(
            client
                .acknowledge_bulk(&too_many)
                .await
                .unwrap_err()
                .to_string(),
            "bulk acknowledge needs between 1 and 1024 distinct channel ids"
        );
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn acknowledgement_propagates_errors_without_retrying_transport() {
        let (client, fake) = client(vec![
            response(401, json!({"code": 42, "message": "bad secret-token"}), &[]),
            response(403, json!({"code": 50013, "message": "Forbidden"}), &[]),
            Err(TransportError::Timeout),
            response(200, json!("valid response"), &[]),
        ]);
        assert!(
            matches!(client.acknowledge_message(1, 2).await, Err(Error::AuthInvalid { code: Some(42), message, .. }) if !message.contains("secret-token"))
        );
        assert!(matches!(
            client.acknowledge_message(1, 2).await,
            Err(Error::Http {
                status: 403,
                code: Some(50013),
                ..
            })
        ));
        assert!(matches!(
            client.acknowledge_message(1, 2).await,
            Err(Error::Transport)
        ));
        assert!(client.acknowledge_message(1, 2).await.is_ok());
        assert_eq!(fake.requests.lock().unwrap().len(), 4);
    }
    #[tokio::test]
    async fn bulk_delete_posts_every_id_as_a_string() {
        let (client, fake) = client(vec![response(204, json!(null), &[])]);
        client
            .bulk_delete_messages(10, &[11, 12, 13])
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/10/messages/bulk-delete"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"messages": ["11", "12", "13"]})
        );
    }
    #[tokio::test]
    async fn bulk_delete_rejects_bad_input_before_transport() {
        let (client, fake) = client(vec![]);
        // One id has its own route, and more than 100 is over the ceiling.
        assert!(matches!(
            client.bulk_delete_messages(10, &[11]).await,
            Err(Error::InvalidBulkDelete)
        ));
        let too_many: Vec<u64> = (1..=101).collect();
        assert!(matches!(
            client.bulk_delete_messages(10, &too_many).await,
            Err(Error::InvalidBulkDelete)
        ));
        // A zero id and a duplicate are both refused.
        assert!(matches!(
            client.bulk_delete_messages(10, &[0, 11]).await,
            Err(Error::InvalidBulkDelete)
        ));
        assert!(matches!(
            client.bulk_delete_messages(10, &[11, 11]).await,
            Err(Error::InvalidBulkDelete)
        ));
        assert!(matches!(
            client.bulk_delete_messages(0, &[11, 12]).await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test]
    async fn message_mutations_do_not_retry_transport_failures() {
        let (client, fake) = client(vec![
            Err(TransportError::Timeout),
            Err(TransportError::Timeout),
        ]);
        assert!(matches!(
            client.edit_message(1, 2, "x".into()).await,
            Err(Error::Transport)
        ));
        assert!(matches!(
            client.delete_message(1, 2).await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }
    #[tokio::test]
    async fn messages_after_requests_the_after_cursor_and_returns_oldest_first() {
        let message = |id| json!({"id":id,"channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"});
        let (client, fake) = client(vec![response(
            200,
            json!([message("13"), message("11"), message("12")]),
            &[],
        )]);
        let page = client.messages_after(10, 10, 50).await.unwrap();
        assert_eq!(
            page.iter().map(|m| m.id.0).collect::<Vec<_>>(),
            [11, 12, 13]
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/10/messages?limit=50&after=10"
        );
        assert!(requests[0].1.body.is_none());
        assert!(
            requests[0]
                .1
                .headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
    }
    #[tokio::test]
    async fn messages_around_requests_the_around_cursor_and_returns_oldest_first() {
        let message = |id| json!({"id":id,"channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"});
        let (client, fake) = client(vec![response(
            200,
            json!([message("12"), message("10"), message("11")]),
            &[],
        )]);
        let page = client.messages_around(10, u64::MAX, 50).await.unwrap();
        assert_eq!(
            page.iter().map(|m| m.id.0).collect::<Vec<_>>(),
            [10, 11, 12]
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            format!(
                "https://discord.com/api/v9/channels/10/messages?limit=50&around={}",
                u64::MAX
            )
        );
        assert!(requests[0].1.body.is_none());
        assert!(
            requests[0]
                .1
                .headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
    }
    #[tokio::test]
    async fn message_window_cursors_reject_invalid_ids_and_limits_without_transport() {
        let (client, fake) = client(vec![]);
        for (channel, cursor) in [(0, 10), (10, 0)] {
            assert!(matches!(
                client.messages_after(channel, cursor, 50).await,
                Err(Error::InvalidId)
            ));
            assert!(matches!(
                client.messages_around(channel, cursor, 50).await,
                Err(Error::InvalidId)
            ));
        }
        for limit in [0, 101, u32::MAX] {
            assert!(matches!(
                client.messages_after(10, 11, limit).await,
                Err(Error::InvalidLimit)
            ));
            assert!(matches!(
                client.messages_around(10, 11, limit).await,
                Err(Error::InvalidLimit)
            ));
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected calls never reach the transport"
        );
    }
    #[tokio::test]
    async fn messages_around_propagates_http_and_transport_errors() {
        let (client, fake) = client(vec![
            response(401, json!({"message":"bad secret-token","code": 42}), &[]),
            Err(TransportError::Timeout),
        ]);
        assert!(
            matches!(client.messages_around(1, 2, 10).await, Err(Error::AuthInvalid { code: Some(42), message, .. }) if !message.contains("secret-token"))
        );
        assert!(matches!(
            client.messages_around(1, 2, 10).await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }
    #[tokio::test]
    async fn messages_are_sorted_and_send_has_idempotency_nonce() {
        let message = |id| json!({"id":id,"channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"});
        let (client, fake) = client(vec![
            response(200, json!([message("4"), message("3")]), &[]),
            response(200, message("5"), &[]),
        ]);
        let messages = client.messages(10, Some(6), 2).await.unwrap();
        assert_eq!(messages.iter().map(|m| m.id.0).collect::<Vec<_>>(), [3, 4]);
        client
            .send_message(10, "hi".into(), "123".into(), Some(4), false, false)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert!(requests[0].1.url.ends_with("limit=2&before=6"));
        let body: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["nonce"], "123");
        assert_eq!(body["enforce_nonce"], true);
        assert_eq!(body["message_reference"]["message_id"], "4");
    }
    #[tokio::test]
    async fn attachments_use_authenticated_multipart_and_preserve_message_fields() {
        let (client, fake) = client(vec![response(
            200,
            json!({"id":"5","channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z"}),
            &[],
        )]);
        let files = vec![
            UploadAttachment {
                filename: "a.txt".into(),
                bytes: b"panecord-boundary-0\0data".to_vec(),
                duration_secs: None,
                waveform: None,
            },
            UploadAttachment {
                filename: "b.bin".into(),
                bytes: vec![0, 255, 1],
                duration_secs: None,
                waveform: None,
            },
        ];
        client
            .send_message_with_attachments(
                10,
                "hello".into(),
                "123".into(),
                Some(4),
                files,
                false,
                false,
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        let request = &requests[0].1;
        assert!(request.url.ends_with("/channels/10/messages"));
        assert!(
            request
                .headers
                .iter()
                .any(|h| h.name == "Authorization" && h.value == "secret-token")
        );
        assert!(
            request
                .headers
                .iter()
                .any(|h| h.name == "Content-Type"
                    && h.value.ends_with("boundary=panecord-boundary-1"))
        );
        let body = request.body.as_ref().unwrap();
        let text = String::from_utf8_lossy(body);
        assert!(text.contains("name=\"files[0]\"; filename=\"a.txt\""));
        assert!(text.contains("name=\"files[1]\"; filename=\"b.bin\""));
        assert!(body.windows(3).any(|w| w == [0, 255, 1]));
        let json = text
            .split("Content-Type: application/json\r\n\r\n")
            .nth(1)
            .unwrap()
            .split("\r\n--panecord-boundary-1")
            .next()
            .unwrap();
        let payload: serde_json::Value = serde_json::from_str(json).unwrap();
        assert_eq!(payload["content"], "hello");
        assert_eq!(payload["nonce"], "123");
        assert_eq!(payload["enforce_nonce"], true);
        assert_eq!(payload["message_reference"]["message_id"], "4");
        assert_eq!(
            payload["attachments"],
            json!([{"id":0,"filename":"a.txt"},{"id":1,"filename":"b.bin"}])
        );
        // A normal send leaves the tts field out of the multipart payload too.
        assert!(payload.get("tts").is_none());
    }
    #[tokio::test]
    async fn a_tts_message_with_attachments_sets_the_tts_field() {
        let (client, fake) = client(vec![response(
            200,
            json!({"id":"1","channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"hello"}),
            &[],
        )]);
        let files = vec![UploadAttachment {
            filename: "a.txt".into(),
            bytes: b"bytes".to_vec(),
            duration_secs: None,
            waveform: None,
        }];
        client
            .send_message_with_attachments(
                10,
                "hello".into(),
                "123".into(),
                None,
                files,
                false,
                true,
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        let text = String::from_utf8_lossy(requests[0].1.body.as_ref().unwrap());
        let json = text
            .split("Content-Type: application/json\r\n\r\n")
            .nth(1)
            .unwrap()
            .split("\r\n--")
            .next()
            .unwrap();
        let payload: serde_json::Value = serde_json::from_str(json).unwrap();
        assert_eq!(payload["tts"], json!(true));
        assert!(payload.get("flags").is_none());
    }
    #[test]
    fn multipart_voice_message_sets_flag_and_attachment_metadata() {
        let (_, body) = multipart_body(
            String::new(),
            "voice-1".into(),
            None,
            &[UploadAttachment {
                filename: "voice-message.ogg".into(),
                bytes: b"OggS".to_vec(),
                duration_secs: Some(2.5),
                waveform: Some("AAEC".into()),
            }],
            false,
            false,
        )
        .unwrap();
        let text = String::from_utf8_lossy(&body);
        let json = text
            .split("Content-Type: application/json\r\n\r\n")
            .nth(1)
            .unwrap()
            .split("\r\n--")
            .next()
            .unwrap();
        let payload: serde_json::Value = serde_json::from_str(json).unwrap();
        assert_eq!(payload["flags"], json!(IS_VOICE_MESSAGE));
        assert_eq!(payload["attachments"][0]["duration_secs"], json!(2.5));
        assert_eq!(payload["attachments"][0]["waveform"], json!("AAEC"));
    }
    #[test]
    fn attachment_boundary_search_is_bounded() {
        let bytes = (0..16)
            .map(|n| format!("panecord-boundary-{n}\n"))
            .collect::<String>()
            .into_bytes();
        assert!(matches!(
            multipart_body(
                "".into(),
                "1".into(),
                None,
                &[UploadAttachment {
                    filename: "fixture.txt".into(),
                    bytes,
                    duration_secs: None,
                    waveform: None,
                }],
                false,
                false
            ),
            Err(Error::MultipartBoundaryCollision)
        ));
    }
    #[tokio::test]
    async fn attachments_reject_invalid_input_and_do_not_retry_transport_failure() {
        let (client, fake) = client(vec![Err(TransportError::Timeout)]);
        let file = |name: &str, bytes: Vec<u8>| UploadAttachment {
            filename: name.into(),
            bytes,
            duration_secs: None,
            waveform: None,
        };
        for name in ["", "a\r\nb", "a\"b", "a/b", "a\\b"] {
            assert!(matches!(
                client
                    .send_message_with_attachments(
                        1,
                        "".into(),
                        "1".into(),
                        None,
                        vec![file(name, vec![])],
                        false,
                        false
                    )
                    .await,
                Err(Error::InvalidAttachmentFilename)
            ));
        }
        assert!(matches!(
            client
                .send_message_with_attachments(1, "".into(), "1".into(), None, vec![], false, false)
                .await,
            Err(Error::InvalidAttachmentCount)
        ));
        assert!(matches!(
            client
                .send_message_with_attachments(
                    1,
                    "".into(),
                    "1".into(),
                    None,
                    vec![file("a", vec![0; MAX_ATTACHMENT_BYTES + 1])],
                    false,
                    false
                )
                .await,
            Err(Error::AttachmentTooLarge)
        ));
        assert!(matches!(
            client
                .send_message_with_attachments(
                    1,
                    "".into(),
                    "1".into(),
                    None,
                    vec![
                        file("a", vec![0; MAX_ATTACHMENT_BYTES]),
                        file("b", vec![0; MAX_ATTACHMENT_BYTES])
                    ],
                    false,
                    false
                )
                .await,
            Err(Error::MultipartTooLarge)
        ));
        assert!(matches!(
            client
                .send_message_with_attachments(
                    1,
                    "".into(),
                    "1".into(),
                    None,
                    vec![file("a", vec![])],
                    false,
                    false
                )
                .await,
            Err(Error::Transport)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
        client.cancel();
        assert!(matches!(
            client
                .send_message_with_attachments(
                    1,
                    "".into(),
                    "1".into(),
                    None,
                    vec![file("a", vec![])],
                    false,
                    false
                )
                .await,
            Err(Error::Cancelled)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }
    #[tokio::test]
    async fn refresh_urls_batches_by_fifty() {
        let urls: Vec<String> = (0..51)
            .map(|i| format!("https://cdn.discordapp.com/attachments/1/{i}/a.png?ex=1&is=2&hm=3"))
            .collect();
        let pair = |i: usize| json!({"original":urls[i],"refreshed":format!("{}&fresh", urls[i])});
        let (client, fake) = client(vec![
            response(
                200,
                json!({"refreshed_urls":(0..50).map(pair).collect::<Vec<_>>()}),
                &[],
            ),
            response(200, json!({"refreshed_urls":[pair(50)]}), &[]),
        ]);
        let refreshed = client.refresh_attachment_urls(&urls).await.unwrap();
        assert_eq!(refreshed.len(), 51);
        assert_eq!(refreshed[50].0, urls[50]);
        assert!(refreshed[50].1.ends_with("&fresh"));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].1.method, "POST");
        assert!(
            requests[0]
                .1
                .url
                .ends_with("/api/v9/attachments/refresh-urls")
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["attachment_urls"].as_array().unwrap().len(), 50);
    }
    #[test]
    fn bucket_limits_share_only_within_major_resource_and_global_affects_all() {
        let mut rates = Rates::default();
        let limited = response(
            200,
            json!({}),
            &[
                ("X-RateLimit-Bucket", "same"),
                ("X-RateLimit-Remaining", "0"),
                ("X-RateLimit-Reset-After", "5"),
            ],
        )
        .unwrap();
        rates.observe("GET /channels/1/messages", "/channels/1", &limited);
        let shared = response(200, json!({}), &[("X-RateLimit-Bucket", "same")]).unwrap();
        rates.observe("POST /channels/1/messages", "/channels/1", &shared);
        rates.observe("GET /channels/2/messages", "/channels/2", &shared);
        assert!(rates.deadline("POST /channels/1/messages").is_some());
        assert!(rates.deadline("GET /channels/2/messages").is_none());
        rates.observe(
            "anything",
            "/",
            &response(429, json!({"retry_after":7,"global":true}), &[]).unwrap(),
        );
        assert!(rates.deadline("GET /channels/2/messages").is_some());
    }
    #[tokio::test]
    async fn channel_permission_overwrites_use_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        client
            .set_channel_permission_overwrite(5, 7, 0, Some("1024".into()), Some("0".into()))
            .await
            .unwrap();
        client
            .set_channel_permission_overwrite(5, 7, 1, None, Some("0".into()))
            .await
            .unwrap();
        client
            .delete_channel_permission_overwrite(5, 7)
            .await
            .unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests[0].1.method, "PUT");
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/channels/5/permissions/7"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"type":0,"allow":"1024","deny":"0"})
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"type":1,"deny":"0"})
            );
            assert_eq!(requests[2].1.method, "DELETE");
            assert_eq!(
                requests[2].1.url,
                "https://discord.com/api/v9/channels/5/permissions/7"
            );
            assert!(requests[2].1.body.is_none());
        }
        for (channel, target) in [(0, 7), (5, 0)] {
            assert!(matches!(
                client
                    .set_channel_permission_overwrite(channel, target, 0, Some("1".into()), None)
                    .await,
                Err(Error::InvalidId)
            ));
            assert!(matches!(
                client
                    .delete_channel_permission_overwrite(channel, target)
                    .await,
                Err(Error::InvalidId)
            ));
        }
        for kind in [2, u64::MAX] {
            assert!(matches!(
                client
                    .set_channel_permission_overwrite(5, 7, kind, Some("1".into()), None)
                    .await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        for (allow, deny) in [
            (Some("".to_string()), None),
            (Some("-1".to_string()), None),
            (Some("1e3".to_string()), None),
            (Some(" 1".to_string()), None),
            (None, Some("0x10".to_string())),
            (None, None),
        ] {
            assert!(matches!(
                client
                    .set_channel_permission_overwrite(5, 7, 0, allow, deny)
                    .await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        assert_eq!(fake.requests.lock().unwrap().len(), 3);
    }

    fn stage_instance_payload() -> serde_json::Value {
        json!({
            "id":"7",
            "guild_id":"5",
            "channel_id":"3",
            "topic":"Launch party",
            "privacy_level":2,
            "discoverable_disabled":true,
            "guild_scheduled_event_id":"9"
        })
    }

    #[tokio::test]
    async fn stage_instance_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(200, stage_instance_payload(), &[])]);
        let instance = client.stage_instance(3).await.unwrap().unwrap();
        assert_eq!(instance.id, pc_model::Snowflake(7));
        assert_eq!(instance.guild_id, Some(pc_model::Snowflake(5)));
        assert_eq!(instance.channel_id, Some(pc_model::Snowflake(3)));
        assert_eq!(instance.topic, "Launch party");
        assert_eq!(instance.privacy_level, 2);
        assert!(instance.discoverable_disabled);
        assert_eq!(
            instance.guild_scheduled_event_id,
            Some(pc_model::Snowflake(9))
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/stage-instances/3"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn stage_instance_maps_a_missing_instance_to_none() {
        let (client, fake) = client(vec![
            response(
                404,
                json!({"code":10067,"message":"Unknown Stage Instance"}),
                &[],
            ),
            response(403, json!({"code":50001,"message":"Missing Access"}), &[]),
        ]);
        assert_eq!(client.stage_instance(3).await.unwrap(), None);
        assert!(matches!(
            client.stage_instance(3).await,
            Err(Error::Http { status: 403, .. })
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn create_stage_instance_builds_the_expected_body() {
        let (client, fake) = client(vec![
            response(200, stage_instance_payload(), &[]),
            response(200, stage_instance_payload(), &[]),
        ]);
        client
            .create_stage_instance(3, "Launch party".into(), Some(2), Some(true))
            .await
            .unwrap();
        // Optional fields are omitted rather than sent as null.
        client
            .create_stage_instance(3, "Launch party".into(), None, None)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for request in requests.iter() {
            assert_eq!(request.1.method, "POST");
            assert_eq!(request.1.url, "https://discord.com/api/v9/stage-instances");
        }
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "channel_id":"3",
                "topic":"Launch party",
                "privacy_level":2,
                "send_start_notification":true
            })
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"channel_id":"3","topic":"Launch party"})
        );
    }

    #[tokio::test]
    async fn modify_stage_instance_builds_the_expected_body() {
        let (client, fake) = client(vec![
            response(200, stage_instance_payload(), &[]),
            response(200, stage_instance_payload(), &[]),
        ]);
        client
            .modify_stage_instance(3, Some("Launch party".into()), Some(1))
            .await
            .unwrap();
        client
            .modify_stage_instance(3, None, Some(2))
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for request in requests.iter() {
            assert_eq!(request.1.method, "PATCH");
            assert_eq!(
                request.1.url,
                "https://discord.com/api/v9/stage-instances/3"
            );
        }
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"topic":"Launch party","privacy_level":1})
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"privacy_level":2})
        );
    }

    #[tokio::test]
    async fn delete_stage_instance_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(204, json!(null), &[])]);
        client.delete_stage_instance(3).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "DELETE");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/stage-instances/3"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn stage_instance_rejects_invalid_input_before_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.stage_instance(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_stage_instance(0, "Topic".into(), None, None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.modify_stage_instance(0, None, Some(1)).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.delete_stage_instance(0).await,
            Err(Error::InvalidId)
        ));
        for topic in ["".to_string(), "a".repeat(121), "bad\u{7}text".into()] {
            assert!(matches!(
                client
                    .create_stage_instance(3, topic.clone(), None, None)
                    .await,
                Err(Error::InvalidName)
            ));
            assert!(matches!(
                client.modify_stage_instance(3, Some(topic), None).await,
                Err(Error::InvalidName)
            ));
        }
        for privacy_level in [0, 3] {
            assert!(matches!(
                client
                    .create_stage_instance(3, "Topic".into(), Some(privacy_level), None)
                    .await,
                Err(Error::InvalidChannelSettings)
            ));
            assert!(matches!(
                client
                    .modify_stage_instance(3, None, Some(privacy_level))
                    .await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        assert!(matches!(
            client.modify_stage_instance(3, None, None).await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    fn guild_discovery_payload() -> serde_json::Value {
        json!({
            "guild_id":"5",
            "primary_category_id":1,
            "keywords":["gaming","friends"],
            "emoji_discoverability_enabled":true,
            "custom_browse_enabled":true,
            "custom_browse_description":"A cozy server",
            "custom_browse_primary_color":"#5865f2",
            "custom_browse_secondary_color":"#57f287",
            "custom_browse_banner":"banner_hash",
            "custom_browse_emoji":"emoji_hash",
            "custom_browse_emoji_id":"9",
            "custom_browse_emoji_name":"wave",
            "custom_browse_emoji_animated":true
        })
    }

    #[tokio::test]
    async fn guild_discovery_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(200, guild_discovery_payload(), &[])]);
        let discovery = client.guild_discovery(5).await.unwrap().unwrap();
        assert_eq!(discovery.guild_id, pc_model::Snowflake(5));
        assert_eq!(discovery.primary_category_id, Some(1));
        assert_eq!(discovery.keywords, vec!["gaming", "friends"]);
        assert!(discovery.emoji_discoverable);
        assert!(discovery.custom_browse_enabled);
        assert_eq!(
            discovery.custom_browse_description.as_deref(),
            Some("A cozy server")
        );
        assert_eq!(
            discovery.custom_browse_primary_color.as_deref(),
            Some("#5865f2")
        );
        assert_eq!(
            discovery.custom_browse_secondary_color.as_deref(),
            Some("#57f287")
        );
        assert_eq!(
            discovery.custom_browse_banner.as_deref(),
            Some("banner_hash")
        );
        assert_eq!(discovery.custom_browse_emoji.as_deref(), Some("emoji_hash"));
        assert_eq!(
            discovery.custom_browse_emoji_id,
            Some(pc_model::Snowflake(9))
        );
        assert_eq!(discovery.custom_browse_emoji_name.as_deref(), Some("wave"));
        assert!(discovery.custom_browse_emoji_animated);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/discovery"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn guild_discovery_maps_a_missing_guild_to_none() {
        let (client, fake) = client(vec![
            response(404, json!({"code":10004,"message":"Unknown Guild"}), &[]),
            response(403, json!({"code":50001,"message":"Missing Access"}), &[]),
        ]);
        assert!(client.guild_discovery(5).await.unwrap().is_none());
        assert!(matches!(
            client.guild_discovery(5).await,
            Err(Error::Http { status: 403, .. })
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn guild_discovery_categories_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(
            200,
            json!([
                {"id":1,"name":"Gaming","is_primary":true},
                {"id":2,"name":"Music"}
            ]),
            &[],
        )]);
        let categories = client.guild_discovery_categories(5).await.unwrap();
        assert_eq!(categories.len(), 2);
        assert_eq!(categories[0].id, 1);
        assert_eq!(categories[0].name, "Gaming");
        assert!(categories[0].primary);
        assert_eq!(categories[1].id, 2);
        assert_eq!(categories[1].name, "Music");
        assert!(!categories[1].primary);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/discovery/categories"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn discovery_guilds_uses_expected_wire_contract() {
        let page = json!([
            {
                "id":"7",
                "name":"Gaming Hub",
                "icon":"icon_hash",
                "description":"Play together",
                "approximate_member_count":1200,
                "approximate_presence_count":340,
                "verified":true,
                "partnered":false,
                "primary_category_id":1
            },
            {"id":"8","name":"Bare"}
        ]);
        let (client, fake) = client(vec![
            response(200, page.clone(), &[]),
            response(200, page, &[]),
        ]);
        let guilds = client
            .discovery_guilds(1, Some(24), Some(12))
            .await
            .unwrap();
        assert_eq!(guilds.len(), 2);
        assert_eq!(guilds[0].id, pc_model::Snowflake(7));
        assert_eq!(guilds[0].name, "Gaming Hub");
        assert_eq!(guilds[0].icon.as_deref(), Some("icon_hash"));
        assert_eq!(guilds[0].description.as_deref(), Some("Play together"));
        assert_eq!(guilds[0].approximate_member_count, Some(1200));
        assert_eq!(guilds[0].approximate_presence_count, Some(340));
        assert!(guilds[0].verified);
        assert!(!guilds[0].partnered);
        assert_eq!(guilds[0].primary_category_id, Some(1));
        assert_eq!(guilds[1].id, pc_model::Snowflake(8));
        assert_eq!(guilds[1].icon, None);
        assert_eq!(guilds[1].approximate_member_count, None);
        // Paging is optional and omitted rather than sent empty.
        client.discovery_guilds(1, None, None).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for request in requests.iter() {
            assert_eq!(request.1.method, "GET");
            assert_eq!(request.1.body, None);
        }
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/discovery/guilds?category_id=1&offset=24&limit=12"
        );
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/discovery/guilds?category_id=1"
        );
    }

    #[tokio::test]
    async fn guild_discovery_valid_reads_the_boolean_body() {
        let (client, fake) = client(vec![
            response(200, json!(true), &[]),
            response(200, json!(false), &[]),
        ]);
        assert!(client.guild_discovery_valid(5).await.unwrap());
        assert!(!client.guild_discovery_valid(5).await.unwrap());
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for request in requests.iter() {
            assert_eq!(request.1.method, "GET");
            assert_eq!(
                request.1.url,
                "https://discord.com/api/v9/guilds/5/discovery/valid-terminal"
            );
            assert_eq!(request.1.body, None);
        }
    }

    #[tokio::test]
    async fn discovery_validation_errors_never_reach_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.guild_discovery(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.guild_discovery_categories(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.guild_discovery_valid(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.discovery_guilds(0, None, None).await,
            Err(Error::InvalidId)
        ));
        for limit in [0, 25] {
            assert!(matches!(
                client.discovery_guilds(1, None, Some(limit)).await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn sessions_and_authorized_apps_use_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(
                200,
                json!([{
                    "id": "abc123",
                    "client_info": {
                        "client": "Discord Client",
                        "os": "macOS",
                        "platform": "desktop",
                        "location": "Amsterdam, Netherlands"
                    }
                }]),
                &[],
            ),
            response(204, json!(null), &[]),
            response(
                200,
                json!([{
                    "id": "42",
                    "name": "PaneCord Test",
                    "icon": "hash",
                    "description": "A test app",
                    "scopes": ["identify", "guilds"],
                    "bot": {"id": "43", "username": "tester"}
                }]),
                &[],
            ),
            response(204, json!(null), &[]),
        ]);
        let sessions = client.active_sessions().await.unwrap();
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].id, "abc123");
        let info = sessions[0].client_info.as_ref().unwrap();
        assert_eq!(info.client, "Discord Client");
        assert_eq!(info.os, "macOS");
        assert_eq!(info.platform, "desktop");
        assert_eq!(info.location, "Amsterdam, Netherlands");
        assert!(
            !sessions[0].current,
            "Discord never reports the current one"
        );
        client.revoke_session("abc123").await.unwrap();
        let apps = client.authorized_applications().await.unwrap();
        assert_eq!(apps.len(), 1);
        assert_eq!(apps[0].id.0, 42);
        assert_eq!(apps[0].name, "PaneCord Test");
        assert_eq!(apps[0].icon.as_deref(), Some("hash"));
        assert_eq!(apps[0].description, "A test app");
        assert_eq!(
            apps[0].scopes,
            vec!["identify".to_string(), "guilds".to_string()]
        );
        assert!(apps[0].bot.is_some());
        client.revoke_authorized_application(42).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        for (i, (method, path)) in [
            ("GET", "/users/@me/sessions"),
            ("DELETE", "/users/@me/sessions/abc123"),
            ("GET", "/oauth2/tokens"),
            ("DELETE", "/oauth2/tokens/42"),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[i].1;
            assert_eq!(request.method, method);
            assert_eq!(request.url, format!("https://discord.com/api/v9{path}"));
            assert_eq!(request.body, None);
        }
    }

    #[tokio::test]
    async fn session_and_application_ids_are_validated_before_the_transport() {
        let (client, fake) = client(vec![]);
        for id in [
            "",
            "a/b",
            "a b",
            "a?b",
            "a#b",
            "a%b",
            "a\nb",
            "..\\relationships\\1",
        ] {
            assert!(
                matches!(client.revoke_session(id).await, Err(Error::InvalidId)),
                "accepted {id:?}"
            );
        }
        assert!(matches!(
            client.revoke_authorized_application(0).await,
            Err(Error::InvalidId)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }
}

#[cfg(test)]
mod cancellation_tests {
    use super::*;
    struct Blocking {
        started: tokio::sync::Notify,
        count: std::sync::atomic::AtomicUsize,
    }
    #[async_trait::async_trait]
    impl Http for Blocking {
        async fn send(&self, _: HttpRequest) -> Result<HttpResponse, pc_transport::TransportError> {
            self.count.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            self.started.notify_one();
            std::future::pending().await
        }
    }
    #[tokio::test]
    async fn logout_cancels_the_active_storage_upload() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let request = client.clone();
        let task = tokio::spawn(async move {
            let slot = upload::StagedAttachment {
                id: 0,
                upload_filename: "0/file".into(),
                upload_url: "https://discord-attachments-uploads-prd.storage.googleapis.com/file"
                    .into(),
            };
            request.upload_staged(&slot, &[1, 2]).await
        });
        transport.started.notified().await;
        client.cancel();
        let result = tokio::time::timeout(std::time::Duration::from_secs(1), task)
            .await
            .unwrap()
            .unwrap();
        assert!(matches!(result, Err(Error::Cancelled)));
    }
    #[tokio::test]
    async fn relationship_write_cancels_inflight_without_retry() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let request = client.clone();
        let task = tokio::spawn(async move { request.block_user(1, 2).await });
        transport.started.notified().await;
        client.cancel();
        assert!(matches!(task.await.unwrap(), Err(Error::Cancelled)));
        assert_eq!(transport.count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
    #[tokio::test]
    async fn acknowledgement_cancels_inflight_and_queued_requests() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let first = client.clone();
        let one = tokio::spawn(async move { first.acknowledge_message(1, 2).await });
        transport.started.notified().await;
        let second = client.clone();
        let two = tokio::spawn(async move { second.acknowledge_message(1, 3).await });
        tokio::task::yield_now().await;
        client.cancel();
        assert!(matches!(one.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(two.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(
            client.acknowledge_message(1, 4).await,
            Err(Error::Cancelled)
        ));
        assert_eq!(transport.count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
    #[tokio::test]
    async fn messages_around_cancels_inflight_and_queued_requests() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let first = client.clone();
        let one = tokio::spawn(async move { first.messages_around(1, 2, 50).await });
        transport.started.notified().await;
        let second = client.clone();
        let two = tokio::spawn(async move { second.messages_around(1, 3, 50).await });
        tokio::task::yield_now().await;
        client.cancel();
        assert!(matches!(one.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(two.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(
            client.messages_around(1, 4, 50).await,
            Err(Error::Cancelled)
        ));
        assert_eq!(transport.count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
    #[tokio::test]
    async fn logout_cancels_inflight_and_queued_posts() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let first = client.clone();
        let one = tokio::spawn(async move {
            first
                .send_message(1, "first".into(), "1".into(), None, false, false)
                .await
        });
        transport.started.notified().await;
        let second = client.clone();
        let two = tokio::spawn(async move {
            second
                .send_message(1, "second".into(), "2".into(), None, false, false)
                .await
        });
        tokio::task::yield_now().await;
        client.cancel();
        assert!(matches!(one.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(two.await.unwrap(), Err(Error::Cancelled)));
        assert!(matches!(
            client
                .send_message(3, "after".into(), "3".into(), None, false, false)
                .await,
            Err(Error::Cancelled)
        ));
        assert_eq!(transport.count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
    #[tokio::test(start_paused = true)]
    async fn logout_cancels_rate_limit_wait_without_retry() {
        let (client, fake) = super::tests::client(vec![super::tests::response(
            429,
            serde_json::json!({"retry_after":5}),
            &[],
        )]);
        let client = Arc::new(client);
        let request = client.clone();
        let task = tokio::spawn(async move { request.current_user().await });
        tokio::task::yield_now().await;
        client.cancel();
        assert!(matches!(task.await.unwrap(), Err(Error::Cancelled)));
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }
    #[tokio::test(start_paused = true)]
    async fn logout_without_an_answer_is_unknown_not_confirmed() {
        let transport = Arc::new(Blocking {
            started: tokio::sync::Notify::new(),
            count: 0.into(),
        });
        let client = HttpClient::new(transport.clone(), "fixture".into());
        assert_eq!(client.logout().await, LogoutOutcome::Unknown);
        assert_eq!(transport.count.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
}

#[cfg(test)]
mod protection_tests {
    use super::tests::{client, response};
    use super::*;
    use serde_json::json;

    #[tokio::test(start_paused = true)]
    async fn breaker_counts_exactly_100_and_expires_with_logout_escape() {
        let mut replies = vec![];
        for i in 0..100 {
            replies.push(response(if i == 0 { 401 } else { 403 }, json!({}), &[]));
        }
        replies.push(response(204, json!(null), &[]));
        replies.push(response(200, json!({"id":"1"}), &[]));
        let (client, fake) = client(replies);
        for _ in 0..100 {
            assert!(client.current_user().await.is_err());
        }
        assert!(matches!(
            client.current_user().await,
            Err(Error::RateLimited {
                retry_after_ms: 600_000,
                global: true,
                ..
            })
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 100);
        client.logout().await;
        assert!(
            fake.requests.lock().unwrap()[100]
                .1
                .url
                .ends_with("/auth/logout")
        );
        tokio::time::advance(RETENTION - Duration::from_millis(1)).await;
        assert!(matches!(
            client.current_user().await,
            Err(Error::RateLimited {
                retry_after_ms: 1,
                ..
            })
        ));
        tokio::time::advance(Duration::from_millis(1)).await;
        client.current_user().await.unwrap();
        assert!(client.rates.lock().await.invalid.is_empty());
    }

    #[test]
    fn logout_statuses_are_classified_without_claiming_revocation() {
        assert_eq!(LogoutOutcome::from_status(204), LogoutOutcome::Confirmed);
        assert_eq!(LogoutOutcome::from_status(200), LogoutOutcome::Confirmed);
        assert_eq!(
            LogoutOutcome::from_status(401),
            LogoutOutcome::Rejected(401)
        );
        assert_eq!(
            LogoutOutcome::from_status(429),
            LogoutOutcome::Rejected(429)
        );
        assert_eq!(
            LogoutOutcome::from_status(500),
            LogoutOutcome::Rejected(500)
        );
    }

    #[tokio::test]
    async fn logout_reports_the_answered_status_and_never_retries() {
        for (status, expected) in [
            (204, LogoutOutcome::Confirmed),
            (401, LogoutOutcome::Rejected(401)),
            (429, LogoutOutcome::Rejected(429)),
        ] {
            let (client, fake) = client(vec![response(status, json!({}), &[])]);
            assert_eq!(client.logout().await, expected);
            assert_eq!(
                fake.requests.lock().unwrap().len(),
                1,
                "status {status} must be asked about exactly once"
            );
        }
    }

    #[tokio::test(start_paused = true)]
    async fn shared_429_is_exempt_but_other_429_counts_and_retries_stop() {
        let (client, fake) = client(vec![
            response(
                429,
                json!({"retry_after":11}),
                &[("X-RateLimit-Scope", "shared")],
            ),
            response(429, json!({"retry_after":1}), &[]),
        ]);
        assert!(matches!(
            client.current_user().await,
            Err(Error::RateLimited { .. })
        ));
        assert!(client.rates.lock().await.invalid.is_empty());
        tokio::time::advance(Duration::from_secs(11)).await;
        {
            let mut rates = client.rates.lock().await;
            for _ in 0..99 {
                rates.invalid.push_back(Instant::now());
            }
        }
        assert!(matches!(
            client.current_user().await,
            Err(Error::RateLimited { global: true, .. })
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
        assert_eq!(client.rates.lock().await.invalid.len(), 100);
        client.cancel();
        assert!(matches!(client.current_user().await, Err(Error::Cancelled)));
    }

    #[tokio::test(start_paused = true)]
    async fn route_normalization_and_idle_retention_are_bounded() {
        let (client, _) = client(
            (0..1000)
                .map(|_| response(204, json!(null), &[("X-RateLimit-Bucket", "messages")]))
                .collect(),
        );
        for id in 1..=1000 {
            client.delete_message(1, id).await.unwrap();
        }
        let mut rates = client.rates.lock().await;
        assert_eq!(rates.gates.len(), 1);
        assert_eq!(rates.buckets.len(), 1);
        assert_ne!(
            route_key("DELETE", "/channels/1/messages/1"),
            route_key("PATCH", "/channels/1/messages/1")
        );
        assert_ne!(
            route_key("GET", "/channels/1/messages/1"),
            route_key("GET", "/channels/2/messages/1")
        );
        assert_ne!(
            route_key("GET", "/guilds/1/messages/search"),
            route_key("GET", "/guilds/2/messages/search")
        );
        assert_ne!(
            route_key("GET", "/channels/1/messages/search"),
            route_key("GET", "/channels/1/messages/1")
        );
        tokio::time::advance(RETENTION).await;
        drop(rates.gate("GET /users/@me").unwrap());
        assert_eq!(rates.gates.len(), 1);
        assert!(rates.buckets.is_empty());
    }

    #[tokio::test(start_paused = true)]
    async fn rolling_budget_and_bucket_churn_preserve_bounds_and_deadlines() {
        let mut rates = Rates::default();
        let forbidden = response(403, json!({}), &[]).unwrap();
        for _ in 0..50 {
            rates.observe("route", "/", &forbidden);
        }
        tokio::time::advance(Duration::from_secs(300)).await;
        for _ in 0..50 {
            rates.observe("route", "/", &forbidden);
        }
        assert!(rates.check_invalid().is_err());
        tokio::time::advance(Duration::from_secs(300)).await;
        assert!(rates.check_invalid().is_ok());
        assert_eq!(rates.invalid.len(), 50);
        rates = Rates::default();
        for i in 0..MAX_ROUTES + 10 {
            rates.observe(
                "route",
                "/channels/1",
                &response(
                    200,
                    json!({}),
                    &[
                        ("X-RateLimit-Bucket", &format!("bucket{i}")),
                        ("X-RateLimit-Remaining", "0"),
                        ("X-RateLimit-Reset-After", "3600"),
                    ],
                )
                .unwrap(),
            );
        }
        assert_eq!(rates.buckets.len(), 1);
        assert_eq!(rates.deadlines.len(), MAX_ROUTES);
        assert_eq!(
            rates.deadline("unrelated"),
            Some(Instant::now() + Duration::from_secs(3600))
        );
        tokio::time::advance(Duration::from_secs(3600)).await;
        drop(rates.gate("new").unwrap());
        assert!(rates.deadlines.is_empty());
        assert_eq!(major_resource("/users/@me/guilds/5/settings"), "/guilds/5");
        assert_eq!(major_resource("/channels/5/messages/6"), "/channels/5");
    }

    #[tokio::test(start_paused = true)]
    async fn same_channel_send_keeps_its_place_after_429() {
        let success = |id: &str| {
            response(
                200,
                json!({"id":id,"channel_id":"5","author":{"id":"2"},
                    "timestamp":"2026-01-01T00:00:00Z","content":"hi"}),
                &[],
            )
        };
        let (client, fake) = client(vec![
            response(429, json!({"retry_after": 1}), &[]),
            success("10"),
            success("11"),
        ]);
        let (first, second) = tokio::join!(
            client.send_message(5, "first".into(), "1".into(), None, false, false),
            client.send_message(5, "second".into(), "2".into(), None, false, false),
        );
        first.unwrap();
        second.unwrap();
        let requests = fake.requests.lock().unwrap();
        let nonces: Vec<_> = requests
            .iter()
            .map(|(_, request)| {
                let body: serde_json::Value =
                    serde_json::from_slice(request.body.as_deref().unwrap()).unwrap();
                body["nonce"].clone()
            })
            .collect();
        assert_eq!(nonces, ["1", "1", "2"]);
    }

    #[tokio::test(start_paused = true)]
    async fn active_normalized_route_stays_serial_under_capacity_pressure() {
        struct FirstBlocks {
            started: tokio::sync::Notify,
            release: tokio::sync::Notify,
            calls: std::sync::atomic::AtomicUsize,
        }
        #[async_trait::async_trait]
        impl Http for FirstBlocks {
            async fn send(
                &self,
                _: HttpRequest,
            ) -> Result<HttpResponse, pc_transport::TransportError> {
                if self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst) == 0 {
                    self.started.notify_one();
                    self.release.notified().await;
                    response(
                        204,
                        json!(null),
                        &[
                            ("X-RateLimit-Remaining", "0"),
                            ("X-RateLimit-Reset-After", "5"),
                        ],
                    )
                } else {
                    response(204, json!(null), &[])
                }
            }
        }
        let transport = Arc::new(FirstBlocks {
            started: Default::default(),
            release: Default::default(),
            calls: 0.into(),
        });
        let client = Arc::new(HttpClient::new(transport.clone(), "fixture".into()));
        let first = client.clone();
        let one = tokio::spawn(async move { first.delete_message(1, 1).await });
        transport.started.notified().await;
        {
            let mut rates = client.rates.lock().await;
            for i in 0..MAX_ROUTES * 2 {
                drop(rates.gate(&format!("other{i}")).unwrap());
            }
        }
        let second = client.clone();
        let two = tokio::spawn(async move { second.delete_message(1, 2).await });
        tokio::task::yield_now().await;
        assert_eq!(transport.calls.load(std::sync::atomic::Ordering::SeqCst), 1);
        transport.release.notify_one();
        one.await.unwrap().unwrap();
        tokio::task::yield_now().await;
        assert_eq!(transport.calls.load(std::sync::atomic::Ordering::SeqCst), 1);
        tokio::time::advance(Duration::from_secs(4)).await;
        assert_eq!(transport.calls.load(std::sync::atomic::Ordering::SeqCst), 1);
        tokio::time::advance(Duration::from_secs(1)).await;
        two.await.unwrap().unwrap();
        assert_eq!(transport.calls.load(std::sync::atomic::Ordering::SeqCst), 2);
    }

    #[tokio::test(start_paused = true)]
    async fn capacity_never_evicts_live_gates_or_cooldowns() {
        let mut rates = Rates::default();
        let held = rates.gate("held").unwrap();
        for i in 1..MAX_ROUTES {
            drop(rates.gate(&format!("route{i}")).unwrap());
        }
        let limited = response(
            429,
            json!({"retry_after":3600}),
            &[("X-RateLimit-Bucket", "same")],
        )
        .unwrap();
        rates.observe("held", "/channels/1", &limited);
        for i in MAX_ROUTES..MAX_ROUTES * 2 {
            drop(rates.gate(&format!("route{i}")).unwrap());
        }
        assert!(Arc::ptr_eq(&held, &rates.gate("held").unwrap()));
        drop(held);
        tokio::time::advance(RETENTION).await;
        drop(rates.gate("new").unwrap());
        assert!(rates.gates.contains_key("held"));
        assert!(rates.deadline("held").unwrap() > Instant::now());
        tokio::time::advance(Duration::from_secs(3000)).await;
        drop(rates.gate("newer").unwrap());
        assert!(!rates.gates.contains_key("held"));
        assert!(rates.deadlines.is_empty());
        let mut held = Vec::new();
        for i in 0..MAX_ROUTES {
            held.push(rates.gate(&format!("active{i}")).unwrap());
        }
        assert!(matches!(
            rates.gate("overflow"),
            Err(Error::RateLimited { .. })
        ));
        assert!(rates.gates.len() <= MAX_ROUTES);
    }

    #[tokio::test]
    async fn typing_and_pin_actions_use_expected_routes() {
        let before = http_activity();
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        client.send_typing(10).await.unwrap();
        client.set_pin(10, 20, true).await.unwrap();
        client.set_pin(10, 20, false).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests[0].1.method, "POST");
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/channels/10/typing"
            );
            assert_eq!(requests[1].1.method, "PUT");
            assert_eq!(
                requests[1].1.url,
                "https://discord.com/api/v9/channels/10/pins/20"
            );
            assert_eq!(requests[2].1.method, "DELETE");
            for (_, request) in requests.iter() {
                assert!(
                    request
                        .headers
                        .iter()
                        .any(|h| h.name == "Authorization" && h.value == "secret-token")
                );
            }
        }
        assert!(matches!(client.send_typing(0).await, Err(Error::InvalidId)));
        assert!(matches!(
            client.set_pin(1, 0, true).await,
            Err(Error::InvalidId)
        ));
        let after = http_activity();
        assert_eq!(after.typing_signals, before.typing_signals + 1);
        assert!(after.rest_requests >= before.rest_requests + 3);
    }

    #[tokio::test]
    async fn forwarding_uses_a_type_one_reference_and_nonce() {
        let message = json!({"id":"30","channel_id":"11","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"","message_reference":{"type":1}});
        let (client, fake) = client(vec![response(200, message, &[])]);
        let forwarded = client
            .forward_message(11, 10, 20, Some(5), "nonce-1".into())
            .await
            .unwrap();
        assert_eq!(forwarded.id.0, 30);
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests[0].1.method, "POST");
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/channels/11/messages"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({
                    "content":"",
                    "nonce":"nonce-1",
                    "enforce_nonce":true,
                    "flags":0,
                    "message_reference":{
                        "type":1,
                        "message_id":"20",
                        "channel_id":"10",
                        "guild_id":"5"
                    }
                })
            );
        }
        for (target, source, message, nonce) in [
            (0, 10, 20, "n"),
            (11, 0, 20, "n"),
            (11, 10, 0, "n"),
            (11, 10, 20, ""),
        ] {
            assert!(
                client
                    .forward_message(target, source, message, None, nonce.into())
                    .await
                    .is_err()
            );
        }
    }

    #[tokio::test]
    async fn a_sticker_is_read_by_id_and_must_be_the_one_asked_for() {
        let (http, fake) = client(vec![response(
            200,
            json!({"id": "77", "name": "wave", "description": "hi", "tags": "wave",
                   "format_type": 4, "available": false, "guild_id": "5"}),
            &[],
        )]);
        let sticker = http.sticker(77).await.unwrap();
        assert_eq!(sticker.id.0, 77);
        assert_eq!(sticker.name, "wave");
        assert_eq!(sticker.tags, "wave");
        // An unavailable sticker is still returned: the caller decides whether it can be sent.
        assert!(!sticker.available);
        assert_eq!(sticker.guild_id.map(|id| id.0), Some(5));
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/stickers/77"
        );
        // A response for another sticker, or one with no name, is not the sticker asked for.
        for body in [
            json!({"id": "78", "name": "wave"}),
            json!({"id": "77", "name": ""}),
        ] {
            let (http, _) = client(vec![response(200, body, &[])]);
            assert!(matches!(
                http.sticker(77).await.unwrap_err(),
                Error::InvalidResponse
            ));
        }
        let (bare, bare_fake) = client(vec![]);
        assert!(matches!(
            bare.sticker(0).await.unwrap_err(),
            Error::InvalidId
        ));
        assert!(bare_fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test]
    async fn a_stream_preview_is_read_and_its_url_validated() {
        let key = "guild:1:2:3";
        let (http, fake) = client(vec![response(
            200,
            json!({"url": "https://cdn.discordapp.com/streams/guild:1:2:3/0123456789abcdef.png"}),
            &[],
        )]);
        let url = http.stream_preview(key).await.unwrap();
        assert_eq!(
            url,
            "https://cdn.discordapp.com/streams/guild:1:2:3/0123456789abcdef.png"
        );
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/streams/guild:1:2:3/preview"
        );
        // A URL that is not this stream's own CDN path is refused rather than loaded.
        for bad in [
            "https://evil.example/streams/guild:1:2:3/0123456789abcdef.png",
            "https://cdn.discordapp.com/streams/guild:1:2:4/0123456789abcdef.png",
            "https://cdn.discordapp.com/streams/guild:1:2:3/../token.png",
            "https://cdn.discordapp.com/streams/guild:1:2:3/short.png",
            "https://cdn.discordapp.com/streams/guild:1:2:3/0123456789abcdeZ.png",
        ] {
            let (http, _) = client(vec![response(200, json!({"url": bad}), &[])]);
            assert!(
                matches!(
                    http.stream_preview(key).await.unwrap_err(),
                    Error::InvalidResponse
                ),
                "{bad}"
            );
        }
        // A malformed key never reaches the transport.
        let (bare, bare_fake) = client(vec![]);
        for bad in [
            "",
            "guild",
            "guild:1",
            "guild:1:2",
            "guild:1:2:3:4",
            "call:2",
            "channel:1:2:3",
            "guild:0:2:3",
            "guild:1:0:3",
            "guild:1:2:0",
            "guild:x:2:3",
        ] {
            assert!(
                matches!(
                    bare.stream_preview(bad).await.unwrap_err(),
                    Error::InvalidName
                ),
                "{bad:?}"
            );
        }
        assert!(bare_fake.requests.lock().unwrap().is_empty());
    }
    #[test]
    fn a_stream_key_names_a_guild_or_a_call() {
        assert!(validate_stream_key("guild:1:2:3").is_ok());
        assert!(validate_stream_key("call:2:3").is_ok());
        // A key longer than the bound is refused before it is split.
        let long = format!("guild:1:2:{}", "3".repeat(MAX_STREAM_KEY));
        assert!(matches!(
            validate_stream_key(&long),
            Err(Error::InvalidName)
        ));
        // A media host is normalised to the same accepted shape.
        assert_eq!(
            stream_preview_url(
                "https://media.discordapp.net/streams/call:2:3/0123456789abcdef.png",
                "call:2:3"
            )
            .as_deref(),
            Some("https://media.discordapp.net/streams/call:2:3/0123456789abcdef.png")
        );
        // A query string after the hash is allowed; the hash is what is checked.
        assert!(
            stream_preview_url(
                "https://cdn.discordapp.com/streams/call:2:3/0123456789abcdef.png?size=128",
                "call:2:3"
            )
            .is_some()
        );
        // A backslash or a control character is refused outright.
        assert!(
            stream_preview_url(
                "https://cdn.discordapp.com/streams/call:2:3/0123456789abcdef.png\\x",
                "call:2:3"
            )
            .is_none()
        );
    }
    #[tokio::test]
    async fn followers_are_listed_and_a_follow_can_be_undone() {
        // A zero id never reaches the transport.
        let (bare, bare_fake) = client(vec![]);
        assert!(matches!(
            bare.channel_followers(0).await.unwrap_err(),
            Error::InvalidId
        ));
        assert!(matches!(
            bare.unfollow_channel(10, 0).await.unwrap_err(),
            Error::InvalidId
        ));
        assert!(matches!(
            bare.unfollow_channel(0, 40).await.unwrap_err(),
            Error::InvalidId
        ));
        assert!(bare_fake.requests.lock().unwrap().is_empty());
        let (client, fake) = client(vec![
            response(
                200,
                json!([
                    {"id": "40", "channel_id": "11", "guild_id": "5", "name": "news"},
                    {"id": "41", "channel_id": "12", "guild_id": "5"},
                    {"id": "42"}
                ]),
                &[],
            ),
            response(204, json!(null), &[]),
        ]);
        let followers = client.channel_followers(10).await.unwrap();
        assert_eq!(followers.len(), 3);
        assert_eq!(followers[0].id.0, 40);
        assert_eq!(followers[0].channel_id.map(|id| id.0), Some(11));
        assert_eq!(followers[0].guild_id.map(|id| id.0), Some(5));
        assert_eq!(followers[0].name.as_deref(), Some("news"));
        // A follower that omits its target channel is still a follower, so it can be undone.
        assert_eq!(followers[1].channel_id.map(|id| id.0), Some(12));
        assert_eq!(followers[1].name, None);
        assert_eq!(followers[2].channel_id, None);
        client.unfollow_channel(10, 40).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests.len(), 2);
            assert_eq!(requests[0].1.method, "GET");
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/channels/10/followers"
            );
            assert!(requests[0].1.body.is_none());
            assert_eq!(requests[1].1.method, "DELETE");
            assert_eq!(
                requests[1].1.url,
                "https://discord.com/api/v9/channels/10/followers/40"
            );
            assert!(requests[1].1.body.is_none());
        }
    }
    #[tokio::test]
    async fn crosspost_and_follow_use_expected_routes() {
        let message = json!({"id":"30","channel_id":"10","author":{"id":"2"},"timestamp":"2026-01-01T00:00:00Z","content":"news","flags":1});
        let (client, fake) = client(vec![
            response(200, message, &[]),
            response(200, json!({"channel_id":"10","webhook_id":"40"}), &[]),
        ]);
        let crossposted = client.crosspost_message(10, 30).await.unwrap();
        assert_eq!(crossposted.id.0, 30);
        let followed = client.follow_announcement_channel(10, 11).await.unwrap();
        assert_eq!(followed.channel_id.0, 10);
        assert_eq!(followed.webhook_id.0, 40);
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests.len(), 2);
            assert_eq!(requests[0].1.method, "POST");
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/channels/10/messages/30/crosspost"
            );
            assert!(requests[0].1.body.is_none(), "crossposting sends no body");
            assert_eq!(requests[1].1.method, "POST");
            assert_eq!(
                requests[1].1.url,
                "https://discord.com/api/v9/channels/10/followers"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"webhook_channel_id":"11"})
            );
        }
        for (channel, message) in [(0, 30), (10, 0)] {
            assert!(matches!(
                client.crosspost_message(channel, message).await,
                Err(Error::InvalidId)
            ));
        }
        for (channel, webhook_channel) in [(0, 11), (10, 0)] {
            assert!(matches!(
                client
                    .follow_announcement_channel(channel, webhook_channel)
                    .await,
                Err(Error::InvalidId)
            ));
        }
        assert!(matches!(
            client.follow_announcement_channel(10, 10).await,
            Err(Error::InvalidChannelSettings)
        ));
        assert_eq!(
            fake.requests.lock().unwrap().len(),
            2,
            "rejected calls never reach the transport"
        );
    }

    #[tokio::test]
    async fn invite_resolution_join_and_leave_use_expected_routes() {
        let invite = json!({
            "code":"abc-DEF_1",
            "guild":{"id":"5","name":"Server","icon":"hash"},
            "channel":{"id":"6","name":"general","type":0},
            "inviter":{"id":"7","username":"inviter"},
            "approximate_member_count":42,
            "approximate_presence_count":7,
            "expires_at":"2026-02-01T00:00:00+00:00"
        });
        let (client, fake) = client(vec![
            response(200, invite, &[]),
            response(
                200,
                json!({"code":"abc-DEF_1","guild":{"id":"5","name":"Server"},"new_member":true}),
                &[],
            ),
            response(204, json!(null), &[]),
        ]);
        let info = client.invite_info("abc-DEF_1").await.unwrap();
        assert_eq!(info.guild.as_ref().unwrap().name, "Server");
        assert_eq!(info.channel.as_ref().unwrap().id.0, 6);
        assert_eq!(info.approximate_member_count, Some(42));
        let joined = client.join_invite("abc-DEF_1").await.unwrap();
        assert_eq!(joined.id.0, 5);
        client.leave_guild(5).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/invites/abc-DEF_1?with_counts=true&with_expiration=true"
            );
            assert_eq!(requests[1].1.method, "POST");
            assert_eq!(
                requests[1].1.url,
                "https://discord.com/api/v9/invites/abc-DEF_1"
            );
            assert_eq!(requests[2].1.method, "DELETE");
            assert_eq!(
                requests[2].1.url,
                "https://discord.com/api/v9/users/@me/guilds/5"
            );
        }
        for code in ["", "a", "bad code", "bad/code", "x".repeat(65).as_str()] {
            assert!(matches!(
                client.invite_info(code).await,
                Err(Error::InvalidInviteCode)
            ));
        }
    }

    #[tokio::test]
    async fn invite_join_rejects_non_guild_invites_and_surfaces_captcha() {
        let (dm_client, _) = client(vec![response(
            200,
            json!({"code":"dm-invite","channel":{"id":"9","type":3},"new_member":true}),
            &[],
        )]);
        assert!(matches!(
            dm_client.join_invite("dm-invite").await,
            Err(Error::NotAGuildInvite)
        ));
        let (captcha_client, _) = client(vec![response(
            400,
            json!({"captcha_key":["captcha-required"],"captcha_sitekey":"site","captcha_rqdata":"rq","captcha_rqtoken":"token"}),
            &[],
        )]);
        assert!(matches!(
            captcha_client.join_invite("abc").await,
            Err(Error::CaptchaRequired { sitekey, rqdata, rqtoken, session_id: None })
                if sitekey == "site" && rqdata.as_deref() == Some("rq") && rqtoken.as_deref() == Some("token")
        ));
    }

    #[tokio::test]
    async fn embedded_applications_parse_the_list_response() {
        let (client, fake) = client(vec![response(
            200,
            json!({"activities": [], "applications": [
                {
                    "id":"42",
                    "name":"Watch Together",
                    "icon":"hash",
                    "description":"Watch videos together",
                    "summary":"",
                    "bot_public":true
                },
                {"id":"43","name":"Sketch Heads"}
            ]}),
            &[],
        )]);
        let apps = client.embedded_applications(Some(7)).await.unwrap();
        assert_eq!(apps.len(), 2);
        assert_eq!(apps[0].id.0, 42);
        assert_eq!(apps[0].name, "Watch Together");
        assert_eq!(apps[0].icon.as_deref(), Some("hash"));
        assert_eq!(apps[0].description, "Watch videos together");
        assert_eq!(apps[0].summary, "");
        assert!(apps[0].bot_public);
        assert_eq!(apps[1].id.0, 43);
        assert_eq!(apps[1].icon, None);
        assert_eq!(apps[1].summary, "");
        assert!(!apps[1].bot_public);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/activities/shelf?guild_id=7"
        );
        assert!(requests[0].1.body.is_none());
    }

    #[tokio::test]
    async fn activity_invite_uses_the_expected_route_and_body() {
        let (client, fake) = client(vec![response(
            200,
            json!({
                "code":"activity-code",
                "type":2,
                "channel":{"id":"10","type":0},
                "target_type":2,
                "target_application":{"id":"42","name":"Watch Together","icon":"hash"}
            }),
            &[],
        )]);
        let invite = client
            .create_activity_invite(10, 42, 3600, 5)
            .await
            .unwrap();
        assert_eq!(invite.code, "activity-code");
        assert_eq!(invite.target_application_id(), Some(42));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/10/invites"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "max_age":3600,
                "max_uses":5,
                "target_type":2,
                "target_application_id":"42"
            })
        );
    }

    #[tokio::test]
    async fn activity_invite_requires_a_usable_code_and_the_requested_app() {
        let (client, _) = client(vec![
            response(
                200,
                json!({"code":"activity","target_application":{"id":"3"}}),
                &[],
            ),
            response(200, json!({"code":"not/a/code"}), &[]),
        ]);
        for _ in 0..2 {
            assert!(matches!(
                client.create_activity_invite(10, 42, 600, 0).await,
                Err(Error::InvalidResponse)
            ));
        }
    }

    #[tokio::test]
    async fn activity_invite_rejects_zero_ids_before_the_transport() {
        let (client, fake) = client(vec![]);
        for (channel, application) in [(0, 42), (10, 0), (0, 0)] {
            assert!(matches!(
                client
                    .create_activity_invite(channel, application, 3600, 5)
                    .await,
                Err(Error::InvalidId)
            ));
        }
        assert_eq!(
            fake.requests.lock().unwrap().len(),
            0,
            "rejected calls never reach the transport"
        );
    }

    #[tokio::test]
    async fn activity_invite_rejects_out_of_range_limits_before_the_transport() {
        let (client, fake) = client(vec![
            response(200, json!({"code":"at-the-ceiling"}), &[]),
            response(200, json!({"code":"never-expires"}), &[]),
        ]);
        for (max_age, max_uses) in [
            (MAX_INVITE_AGE_SECONDS + 1, 5),
            (3600, MAX_INVITE_USES + 1),
            (u32::MAX, u32::MAX),
        ] {
            assert!(matches!(
                client
                    .create_activity_invite(10, 42, max_age, max_uses)
                    .await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        assert_eq!(
            fake.requests.lock().unwrap().len(),
            0,
            "rejected calls never reach the transport"
        );
        let at_ceiling = client
            .create_activity_invite(10, 42, MAX_INVITE_AGE_SECONDS, MAX_INVITE_USES)
            .await
            .unwrap();
        assert_eq!(at_ceiling.code, "at-the-ceiling");
        assert_eq!(at_ceiling.target_application_id(), None);
        let unlimited = client.create_activity_invite(10, 42, 0, 0).await.unwrap();
        assert_eq!(unlimited.code, "never-expires");
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn group_dm_create_edit_recipients_and_leave_use_expected_wire_contract() {
        let group = |name: Option<&str>| json!({"id":"9","type":3,"name":name,"recipients":[{"id":"2","username":"two"}]});
        let (client, fake) = client(vec![
            response(200, group(Some("Group")), &[]),
            response(200, group(Some("Renamed")), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        let created = client.create_group_dm(1, &[2, 3]).await.unwrap();
        assert_eq!(created.kind, pc_model::ChannelType::GroupDm);
        let renamed = client
            .edit_group_dm(9, Some(Some("Renamed".into())), None)
            .await
            .unwrap();
        assert_eq!(renamed.name.as_deref(), Some("Renamed"));
        client.add_group_recipient(9, 4).await.unwrap();
        client.remove_group_recipient(9, 4).await.unwrap();
        client.leave_channel(9).await.unwrap();
        client.leave_group_dm(9).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"recipients":["2","3"]})
            );
            assert_eq!(requests[1].1.method, "PATCH");
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"name":"Renamed"})
            );
            assert_eq!(requests[2].1.method, "PUT");
            assert_eq!(
                requests[2].1.url,
                "https://discord.com/api/v9/channels/9/recipients/4"
            );
            assert_eq!(requests[3].1.method, "DELETE");
            assert_eq!(requests[4].1.method, "DELETE");
            assert_eq!(requests[4].1.url, "https://discord.com/api/v9/channels/9");
            // Leaving is a different route from deleting: it removes only this recipient.
            assert_eq!(requests[5].1.method, "DELETE");
            assert_eq!(
                requests[5].1.url,
                "https://discord.com/api/v9/channels/9/recipients/@me"
            );
            assert_eq!(requests[5].1.body, None);
        }
        assert!(matches!(
            client.leave_group_dm(0).await,
            Err(Error::InvalidId)
        ));
        for (own, recipients) in [
            (1, vec![]),
            (1, vec![2]),
            (1, vec![1]),
            (1, vec![0]),
            (1, vec![2, 2]),
            (1, vec![2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
        ] {
            assert!(matches!(
                client.create_group_dm(own, &recipients).await,
                Err(Error::InvalidGroupDm)
            ));
        }
        assert!(matches!(
            client.create_group_dm(0, &[2]).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .edit_group_dm(9, Some(Some("bad\nname".into())), None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .edit_group_dm(9, None, Some(Some("not-data".into())))
                .await,
            Err(Error::InvalidImage)
        ));
        assert!(matches!(
            client.edit_group_dm(9, None, None).await,
            Err(Error::InvalidGroupDm)
        ));
    }

    #[tokio::test]
    async fn message_request_consent_uses_one_authenticated_scoped_put() {
        let (client, http) = client(vec![
            Ok(HttpResponse {
                status: 204,
                body: Vec::new(),
                headers: Vec::new(),
            }),
            response(429, json!({"retry_after": 1.5}), &[]),
        ]);
        assert!(matches!(
            client.accept_message_request(0).await,
            Err(Error::InvalidId)
        ));
        client.accept_message_request(21).await.unwrap();
        assert!(matches!(
            client.accept_message_request(22).await,
            Err(Error::RateLimited {
                retry_after_ms: 1500,
                ..
            })
        ));
        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for ((_, request), id) in requests.iter().zip([21, 22]) {
            assert_eq!(request.method, "PUT");
            assert!(
                request
                    .url
                    .ends_with(&format!("/channels/{id}/recipients/@me"))
            );
            assert!(
                request
                    .headers
                    .iter()
                    .any(|header| header.name == "Authorization" && header.value == "secret-token")
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(request.body.as_deref().unwrap())
                    .unwrap(),
                json!({"consent_status": 2})
            );
        }
    }

    #[tokio::test]
    async fn profile_and_member_routes_are_authenticated_and_bounded() {
        let profile = json!({
            "user":{"id":"2","username":"two","global_name":"Two"},
            "user_profile":{"bio":"hello","pronouns":"they/them","accent_color":1193046},
            "guild_member":{"nick":"nick","roles":["7"],"joined_at":"2025-01-01T00:00:00Z"},
            "mutual_guilds":[{"id":"5","nick":"there"}],
            "mutual_friends":[{"id":"3","username":"three"}],
            "mutual_friends_count":1,
            "connected_accounts":[{"type":"github","id":"x","name":"x","verified":true}]
        });
        let member = json!({"nick":"nick","roles":["7"],"user":{"id":"2","username":"two"}});
        let (client, fake) = client(vec![
            response(200, profile, &[]),
            response(200, member.clone(), &[]),
            response(200, json!([member.clone()]), &[]),
            response(200, member, &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        let profile = client.user_profile(2, Some(5)).await.unwrap();
        assert_eq!(profile.user.username, "two");
        assert_eq!(
            profile.user_profile.as_ref().unwrap().accent_color,
            Some(1_193_046)
        );
        assert_eq!(
            profile.guild_member.as_ref().unwrap().nick.as_deref(),
            Some("nick")
        );
        assert_eq!(profile.mutual_friends.as_ref().unwrap()[0].id.0, 3);
        let one = client.guild_member(5, 2).await.unwrap();
        assert_eq!(one.user.as_ref().unwrap().id.0, 2);
        let found = client
            .search_guild_members(5, "two & three", 25)
            .await
            .unwrap();
        assert_eq!(found.len(), 1);
        client
            .modify_guild_member(5, 2, Some(None), Some(vec![7, 8]))
            .await
            .unwrap();
        client.kick_guild_member(5, 2).await.unwrap();
        client.ban_guild_member(5, 2, Some(3600)).await.unwrap();
        client.unban_guild_member(5, 2).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/users/2/profile?with_mutual_guilds=true&with_mutual_friends=true&with_mutual_friends_count=true&guild_id=5"
            );
            assert_eq!(
                requests[2].1.url,
                "https://discord.com/api/v9/guilds/5/members/search?query=two%20%26%20three&limit=25"
            );
            assert_eq!(requests[3].1.method, "PATCH");
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[3].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"nick":null,"roles":["7","8"]})
            );
            assert_eq!(requests[4].1.method, "DELETE");
            assert_eq!(
                requests[5].1.url,
                "https://discord.com/api/v9/guilds/5/bans/2"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[5].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"delete_message_seconds":3600})
            );
            assert_eq!(requests[6].1.method, "DELETE");
        }
        for id in [0] {
            assert!(matches!(
                client.user_profile(id, None).await,
                Err(Error::InvalidId)
            ));
            assert!(matches!(
                client.guild_member(id, 2).await,
                Err(Error::InvalidId)
            ));
        }
        assert!(matches!(
            client.search_guild_members(5, "", 25).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.search_guild_members(5, "x", 0).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.search_guild_members(5, "x", 101).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.modify_guild_member(5, 2, None, None).await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client.ban_guild_member(5, 2, Some(604_801)).await,
            Err(Error::InvalidBanTimeout)
        ));
    }

    #[tokio::test]
    async fn single_member_role_routes_use_the_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        client.add_guild_member_role(5, 2, 7).await.unwrap();
        client.remove_guild_member_role(5, 2, 7).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests[0].1.method, "PUT");
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/guilds/5/members/2/roles/7"
            );
            assert!(
                requests[0].1.body.is_none(),
                "the dedicated route carries no body"
            );
            assert_eq!(requests[1].1.method, "DELETE");
            assert_eq!(
                requests[1].1.url,
                "https://discord.com/api/v9/guilds/5/members/2/roles/7"
            );
        }
        // Every id is validated before the path is built.
        for (guild, user, role) in [(0, 2, 7), (5, 0, 7), (5, 2, 0)] {
            assert!(matches!(
                client.add_guild_member_role(guild, user, role).await,
                Err(Error::InvalidId)
            ));
            assert!(matches!(
                client.remove_guild_member_role(guild, user, role).await,
                Err(Error::InvalidId)
            ));
        }
        assert!(
            fake.requests.lock().unwrap().len() == 2,
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn member_timeout_sends_the_iso_deadline_and_clears_with_null() {
        let member = json!({
            "nick":"nick",
            "roles":["7"],
            "communication_disabled_until":"2026-01-01T00:00:00Z",
            "user":{"id":"2","username":"two"}
        });
        let (client, fake) = client(vec![
            response(200, member.clone(), &[]),
            response(200, member, &[]),
        ]);
        let timed = client
            .timeout_guild_member(5, 2, Some("2026-01-01T00:00:00Z".into()))
            .await
            .unwrap();
        assert_eq!(
            timed.communication_disabled_until.as_deref(),
            Some("2026-01-01T00:00:00Z")
        );
        client.timeout_guild_member(5, 2, None).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests[0].1.method, "PATCH");
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/guilds/5/members/2"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"communication_disabled_until":"2026-01-01T00:00:00Z"})
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"communication_disabled_until":null})
            );
        }
        assert!(matches!(
            client.timeout_guild_member(0, 2, None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.timeout_guild_member(5, 2, Some(String::new())).await,
            Err(Error::InvalidTimeout)
        ));
        assert!(matches!(
            client
                .timeout_guild_member(5, 2, Some("a".repeat(65)))
                .await,
            Err(Error::InvalidTimeout)
        ));
    }

    #[tokio::test]
    async fn member_voice_state_patches_only_the_supplied_flags() {
        let member = json!({
            "nick":"nick",
            "roles":["7"],
            "user":{"id":"2","username":"two"}
        });
        let (client, fake) = client(vec![
            response(200, member.clone(), &[]),
            response(200, member.clone(), &[]),
            response(200, member, &[]),
        ]);
        client
            .set_member_voice_state(5, 2, Some(true), None)
            .await
            .unwrap();
        client
            .set_member_voice_state(5, 2, None, Some(false))
            .await
            .unwrap();
        let both = client
            .set_member_voice_state(5, 2, Some(true), Some(true))
            .await
            .unwrap();
        assert_eq!(both.user.as_ref().unwrap().id.0, 2);
        {
            let requests = fake.requests.lock().unwrap();
            for (index, body) in [
                json!({"mute":true}),
                json!({"deaf":false}),
                json!({"mute":true,"deaf":true}),
            ]
            .into_iter()
            .enumerate()
            {
                assert_eq!(requests[index].1.method, "PATCH");
                assert_eq!(
                    requests[index].1.url,
                    "https://discord.com/api/v9/guilds/5/members/2"
                );
                assert_eq!(
                    serde_json::from_slice::<serde_json::Value>(
                        requests[index].1.body.as_ref().unwrap()
                    )
                    .unwrap(),
                    body
                );
            }
        }
        assert!(matches!(
            client.set_member_voice_state(5, 2, None, None).await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client.set_member_voice_state(0, 2, Some(true), None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.set_member_voice_state(5, 0, Some(true), None).await,
            Err(Error::InvalidId)
        ));
    }

    #[tokio::test]
    async fn moving_a_member_sends_the_channel_and_disconnect_sends_null() {
        let member = json!({
            "nick":"nick",
            "roles":["7"],
            "user":{"id":"2","username":"two"}
        });
        let (client, fake) = client(vec![
            response(200, member.clone(), &[]),
            response(200, member, &[]),
        ]);
        client.move_member_voice(5, 2, Some(9)).await.unwrap();
        client.move_member_voice(5, 2, None).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            for (index, body) in [json!({"channel_id":"9"}), json!({"channel_id":null})]
                .into_iter()
                .enumerate()
            {
                assert_eq!(requests[index].1.method, "PATCH");
                assert_eq!(
                    requests[index].1.url,
                    "https://discord.com/api/v9/guilds/5/members/2"
                );
                assert_eq!(
                    serde_json::from_slice::<serde_json::Value>(
                        requests[index].1.body.as_ref().unwrap()
                    )
                    .unwrap(),
                    body
                );
            }
        }
        assert!(matches!(
            client.move_member_voice(0, 2, Some(9)).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.move_member_voice(5, 0, Some(9)).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.move_member_voice(5, 2, Some(0)).await,
            Err(Error::InvalidId)
        ));
    }

    #[tokio::test]
    async fn self_video_patches_the_own_voice_state() {
        let (client, fake) = client(vec![
            response(200, json!({"self_video": true}), &[]),
            response(200, json!({"self_video": false}), &[]),
        ]);
        client.set_self_video(5, true).await.unwrap();
        client.set_self_video(5, false).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            for (index, body) in [json!({"self_video":true}), json!({"self_video":false})]
                .into_iter()
                .enumerate()
            {
                assert_eq!(requests[index].1.method, "PATCH");
                assert_eq!(
                    requests[index].1.url,
                    "https://discord.com/api/v9/guilds/5/voice-states/@me"
                );
                assert_eq!(
                    serde_json::from_slice::<serde_json::Value>(
                        requests[index].1.body.as_ref().unwrap()
                    )
                    .unwrap(),
                    body
                );
            }
        }
        // A zero guild id is rejected before the transport is touched.
        assert!(matches!(
            client.set_self_video(0, true).await,
            Err(Error::InvalidId)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn voice_channel_status_puts_the_text_and_clears_it_with_an_empty_string() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        client
            .set_voice_channel_status(5, Some("Playing something loud"))
            .await
            .unwrap();
        // Clearing sends an empty string, not an absent field: an absent `status` would
        // leave the old one in place.
        client.set_voice_channel_status(5, None).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            for (index, body) in [
                json!({"status":"Playing something loud"}),
                json!({"status":""}),
            ]
            .into_iter()
            .enumerate()
            {
                assert_eq!(requests[index].1.method, "PUT");
                assert_eq!(
                    requests[index].1.url,
                    "https://discord.com/api/v9/channels/5/voice-status"
                );
                assert_eq!(
                    serde_json::from_slice::<serde_json::Value>(
                        requests[index].1.body.as_ref().unwrap()
                    )
                    .unwrap(),
                    body
                );
            }
        }
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn voice_channel_status_rejects_bad_input_before_transport() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        // The ceiling is characters, not bytes, so a multi-byte status at the limit passes.
        let at_limit = "ą".repeat(MAX_VOICE_STATUS);
        client
            .set_voice_channel_status(5, Some(&at_limit))
            .await
            .unwrap();
        // A newline is allowed; any other control character is not.
        client
            .set_voice_channel_status(5, Some("two\nlines"))
            .await
            .unwrap();
        assert_eq!(fake.requests.lock().unwrap().len(), 2);

        assert!(matches!(
            client.set_voice_channel_status(0, Some("x")).await,
            Err(Error::InvalidId)
        ));
        let over = "a".repeat(MAX_VOICE_STATUS + 1);
        assert!(matches!(
            client.set_voice_channel_status(5, Some(&over)).await,
            Err(Error::InvalidVoiceStatus)
        ));
        assert!(matches!(
            client.set_voice_channel_status(5, Some("bell\u{7}")).await,
            Err(Error::InvalidVoiceStatus)
        ));
        // Nothing reached the transport for the three refusals.
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn a_voice_channel_effect_posts_one_emoji_and_its_animation() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        client
            .send_voice_channel_effect(5, &VoiceChannelEffect::unicode("🎉", 2))
            .await
            .unwrap();
        client
            .send_voice_channel_effect(5, &VoiceChannelEffect::custom(9, 0))
            .await
            .unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            for (index, body) in [
                // A unicode emoji carries only its name; a custom one only its id.
                json!({"emoji_name":"🎉","animation_type":1,"animation_id":2}),
                json!({"emoji_id":"9","animation_type":1,"animation_id":0}),
            ]
            .into_iter()
            .enumerate()
            {
                assert_eq!(requests[index].1.method, "POST");
                assert_eq!(
                    requests[index].1.url,
                    "https://discord.com/api/v9/channels/5/voice-channel-effects"
                );
                assert_eq!(
                    serde_json::from_slice::<serde_json::Value>(
                        requests[index].1.body.as_ref().unwrap()
                    )
                    .unwrap(),
                    body
                );
            }
        }
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }

    #[tokio::test]
    async fn a_voice_channel_effect_rejects_bad_input_before_transport() {
        let (client, fake) = client(vec![response(204, json!(null), &[])]);
        // The emoji ceiling is characters, not bytes, so a multi-byte name at the limit passes.
        let at_limit = "ą".repeat(MAX_VOICE_EFFECT_EMOJI);
        client
            .send_voice_channel_effect(5, &VoiceChannelEffect::unicode(&at_limit, 0))
            .await
            .unwrap();
        assert_eq!(fake.requests.lock().unwrap().len(), 1);

        assert!(matches!(
            client
                .send_voice_channel_effect(0, &VoiceChannelEffect::unicode("🎉", 0))
                .await,
            Err(Error::InvalidId)
        ));
        // An effect names exactly one emoji: both or neither is refused.
        let both = VoiceChannelEffect {
            emoji_id: Some(9),
            emoji_name: Some("🎉".into()),
            animation_type: VOICE_EFFECT_BASIC,
            animation_id: 0,
        };
        assert!(matches!(
            client.send_voice_channel_effect(5, &both).await,
            Err(Error::InvalidVoiceChannelEffect)
        ));
        let neither = VoiceChannelEffect {
            emoji_id: None,
            emoji_name: None,
            animation_type: VOICE_EFFECT_BASIC,
            animation_id: 0,
        };
        assert!(matches!(
            client.send_voice_channel_effect(5, &neither).await,
            Err(Error::InvalidVoiceChannelEffect)
        ));
        assert!(matches!(
            client
                .send_voice_channel_effect(5, &VoiceChannelEffect::unicode("", 0))
                .await,
            Err(Error::InvalidVoiceChannelEffect)
        ));
        assert!(matches!(
            client
                .send_voice_channel_effect(5, &VoiceChannelEffect::unicode("bell\u{7}", 0))
                .await,
            Err(Error::InvalidVoiceChannelEffect)
        ));
        assert!(matches!(
            client
                .send_voice_channel_effect(5, &VoiceChannelEffect::custom(0, 0))
                .await,
            Err(Error::InvalidVoiceChannelEffect)
        ));
        // Only the two known burst styles are accepted.
        let unknown = VoiceChannelEffect {
            emoji_id: None,
            emoji_name: Some("🎉".into()),
            animation_type: 2,
            animation_id: 0,
        };
        assert!(matches!(
            client.send_voice_channel_effect(5, &unknown).await,
            Err(Error::InvalidVoiceChannelEffect)
        ));
        // Nothing reached the transport for the seven refusals.
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn request_to_speak_patches_the_timestamp_or_clears_it() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        client
            .request_to_speak(5, 10, Some("2024-01-02T03:04:05.000Z".into()))
            .await
            .unwrap();
        client.request_to_speak(5, 10, None).await.unwrap();
        client.request_to_speak_for(5, 10, 2, None).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            for (index, (path, body)) in [
                (
                    "/guilds/5/voice-states/@me",
                    json!({"channel_id":"10","request_to_speak_timestamp":"2024-01-02T03:04:05.000Z"}),
                ),
                (
                    "/guilds/5/voice-states/@me",
                    json!({"channel_id":"10","request_to_speak_timestamp":null}),
                ),
                (
                    "/guilds/5/voice-states/2",
                    json!({"channel_id":"10","request_to_speak_timestamp":null}),
                ),
            ]
            .into_iter()
            .enumerate()
            {
                assert_eq!(requests[index].1.method, "PATCH");
                assert_eq!(
                    requests[index].1.url,
                    format!("https://discord.com/api/v9{path}")
                );
                assert_eq!(
                    serde_json::from_slice::<serde_json::Value>(
                        requests[index].1.body.as_ref().unwrap()
                    )
                    .unwrap(),
                    body
                );
            }
        }
    }

    #[tokio::test]
    async fn a_stage_member_is_moved_between_audience_and_speakers() {
        let (client, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        client.set_voice_suppressed(5, 2, false).await.unwrap();
        client.set_voice_suppressed(5, 2, true).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        for (index, suppressed) in [false, true].into_iter().enumerate() {
            assert_eq!(requests[index].1.method, "PATCH");
            assert_eq!(
                requests[index].1.url,
                "https://discord.com/api/v9/guilds/5/voice-states/2"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(
                    requests[index].1.body.as_ref().unwrap()
                )
                .unwrap(),
                json!({ "suppress": suppressed })
            );
        }
    }

    #[tokio::test]
    async fn the_signed_in_member_suppresses_themselves_through_the_me_route() {
        let (member, fake) = client(vec![
            response(204, json!(null), &[]),
            response(204, json!(null), &[]),
        ]);
        member.set_self_voice_suppressed(5, true).await.unwrap();
        member.set_self_voice_suppressed(5, false).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests.len(), 2);
            for (index, suppressed) in [true, false].into_iter().enumerate() {
                assert_eq!(requests[index].1.method, "PATCH");
                assert_eq!(
                    requests[index].1.url,
                    "https://discord.com/api/v9/guilds/5/voice-states/@me"
                );
                assert_eq!(
                    serde_json::from_slice::<serde_json::Value>(
                        requests[index].1.body.as_ref().unwrap()
                    )
                    .unwrap(),
                    json!({ "suppress": suppressed })
                );
            }
        }
        let (bad_client, bad_fake) = client(vec![]);
        assert!(matches!(
            bad_client.set_self_voice_suppressed(0, true).await,
            Err(Error::InvalidId)
        ));
        assert!(bad_fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn moving_a_stage_member_rejects_bad_ids_before_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.set_voice_suppressed(0, 2, false).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.set_voice_suppressed(5, 0, true).await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn request_to_speak_rejects_bad_input_before_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.request_to_speak(0, 10, None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.request_to_speak(5, 0, None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .request_to_speak(5, 10, Some("tomorrow".into()))
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client.request_to_speak(5, 10, Some(String::new())).await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client.request_to_speak_for(5, 10, 0, None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .request_to_speak_for(5, 10, 2, Some("2024-01-02T03:04:05+0100".into()))
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        // A rejected call never reaches the transport.
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn guild_role_writes_build_the_expected_bodies() {
        let role = json!({
            "id":"7",
            "name":"Mods",
            "color":16711680,
            "hoist":true,
            "position":3,
            "permissions":"8",
            "mentionable":false,
            "managed":false
        });
        let (client, fake) = client(vec![
            response(200, role.clone(), &[]),
            response(200, role.clone(), &[]),
            response(204, json!(null), &[]),
            response(200, json!([role]), &[]),
        ]);
        let created = client
            .create_guild_role(
                5,
                Some("Mods".into()),
                Some(0xFF0000),
                Some(true),
                Some(false),
            )
            .await
            .unwrap();
        assert_eq!(created.id.0, 7);
        assert_eq!(created.name, "Mods");
        assert_eq!(created.color, 0xFF0000);
        assert!(created.hoist);
        assert_eq!(created.position, 3);
        assert_eq!(created.permissions, "8");
        assert!(!created.mentionable);
        assert!(!created.managed);
        let modified = client
            .modify_guild_role(5, 7, Some("Staff".into()), None, None, Some(true), None)
            .await
            .unwrap();
        assert_eq!(modified.id.0, 7);
        client.delete_guild_role(5, 7).await.unwrap();
        let reordered = client
            .modify_guild_role_positions(5, vec![(7, 1), (8, 2)])
            .await
            .unwrap();
        assert_eq!(reordered.len(), 1);
        {
            let requests = fake.requests.lock().unwrap();
            for (index, (method, path, body)) in [
                (
                    "POST",
                    "/guilds/5/roles",
                    Some(json!({"name":"Mods","color":16711680,"hoist":true,"mentionable":false})),
                ),
                (
                    "PATCH",
                    "/guilds/5/roles/7",
                    Some(json!({"name":"Staff","mentionable":true})),
                ),
                ("DELETE", "/guilds/5/roles/7", None),
                (
                    "PATCH",
                    "/guilds/5/roles",
                    Some(json!([{"id":"7","position":1},{"id":"8","position":2}])),
                ),
            ]
            .into_iter()
            .enumerate()
            {
                let request = &requests[index].1;
                assert_eq!(request.method, method);
                assert_eq!(request.url, format!("https://discord.com/api/v9{path}"));
                assert_eq!(
                    request
                        .body
                        .as_ref()
                        .map(|b| serde_json::from_slice::<serde_json::Value>(b).unwrap()),
                    body
                );
            }
        }
    }

    #[tokio::test]
    async fn guild_role_validation_rejects_bad_input() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.create_guild_role(0, None, None, None, None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_guild_role(5, Some("a".repeat(101)), None, None, None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_role(5, Some("bad\nname".into()), None, None, None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_role(5, None, Some(0x100_0000), None, None)
                .await,
            Err(Error::InvalidRoleColor)
        ));
        assert!(matches!(
            client
                .modify_guild_role(5, 0, Some("x".into()), None, None, None, None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_role(5, 7, None, None, None, None, None)
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client.modify_guild_role_positions(5, vec![]).await,
            Err(Error::InvalidRolePositions)
        ));
        assert!(matches!(
            client.modify_guild_role_positions(5, vec![(0, 1)]).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.delete_guild_role(5, 0).await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn guild_role_permissions_are_written_and_validated() {
        let role = json!({
            "id":"7",
            "name":"Mods",
            "color":16711680,
            "hoist":true,
            "position":3,
            "permissions":"8",
            "mentionable":false,
            "managed":false
        });
        let (client, fake) = client(vec![
            response(200, role.clone(), &[]),
            response(200, role.clone(), &[]),
            response(200, role.clone(), &[]),
        ]);
        let together = client
            .modify_guild_role(
                5,
                7,
                Some("Staff".into()),
                Some(0x00FF00),
                Some(false),
                Some(true),
                Some("1024".into()),
            )
            .await
            .unwrap();
        assert_eq!(together.permissions, "8");
        client
            .modify_guild_role(5, 7, None, None, None, None, Some("2048".into()))
            .await
            .unwrap();
        client
            .modify_guild_role(5, 7, None, None, None, None, Some("0".into()))
            .await
            .unwrap();
        for bad in ["", " 8", "8 ", "-1", "0x10", "8\n"] {
            assert!(
                matches!(
                    client
                        .modify_guild_role(5, 7, None, None, None, None, Some(bad.into()))
                        .await,
                    Err(Error::InvalidChannelSettings)
                ),
                "{bad:?} must be rejected"
            );
        }
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests.len(),
            3,
            "rejected input never reaches the transport"
        );
        for (index, body) in [
            json!({"name":"Staff","color":65280,"hoist":false,"mentionable":true,"permissions":"1024"}),
            json!({"permissions":"2048"}),
            json!({"permissions":"0"}),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[index].1;
            assert_eq!(request.method, "PATCH");
            assert_eq!(request.url, "https://discord.com/api/v9/guilds/5/roles/7");
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(request.body.as_ref().unwrap())
                    .unwrap(),
                body
            );
        }
    }

    #[tokio::test]
    async fn guild_emoji_writes_build_the_expected_bodies() {
        let emoji = json!({
            "id":"55",
            "name":"blob",
            "animated":true,
            "available":true,
            "managed":false
        });
        let (client, fake) = client(vec![
            response(200, emoji.clone(), &[]),
            response(200, emoji.clone(), &[]),
            response(200, emoji.clone(), &[]),
            response(204, json!(null), &[]),
        ]);
        let created = client
            .create_guild_emoji(
                5,
                "blob".into(),
                "data:image/png;base64,AAA".into(),
                Some(vec![7, 8]),
            )
            .await
            .unwrap();
        assert_eq!(created.id.0, 55);
        assert_eq!(created.name, "blob");
        assert!(created.animated);
        assert!(created.available);
        assert!(!created.managed);
        assert_eq!(created.token(), "<a:blob:55>");
        let open = client
            .create_guild_emoji(5, "wave".into(), "data:image/png;base64,BBB".into(), None)
            .await
            .unwrap();
        assert_eq!(open.id.0, 55);
        let modified = client
            .modify_guild_emoji(5, 55, Some("wave".into()), Some(vec![9]))
            .await
            .unwrap();
        assert_eq!(modified.id.0, 55);
        client.delete_guild_emoji(5, 55).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            for (index, (method, path, body)) in [
                (
                    "POST",
                    "/guilds/5/emojis",
                    Some(json!({"name":"blob","image":"data:image/png;base64,AAA","roles":["7","8"]})),
                ),
                (
                    "POST",
                    "/guilds/5/emojis",
                    Some(json!({"name":"wave","image":"data:image/png;base64,BBB"})),
                ),
                (
                    "PATCH",
                    "/guilds/5/emojis/55",
                    Some(json!({"name":"wave","roles":["9"]})),
                ),
                ("DELETE", "/guilds/5/emojis/55", None),
            ]
            .into_iter()
            .enumerate()
            {
                let request = &requests[index].1;
                assert_eq!(request.method, method);
                assert_eq!(request.url, format!("https://discord.com/api/v9{path}"));
                assert_eq!(
                    request
                        .body
                        .as_ref()
                        .map(|b| serde_json::from_slice::<serde_json::Value>(b).unwrap()),
                    body
                );
            }
        }
    }

    #[tokio::test]
    async fn guild_emoji_validation_rejects_bad_input() {
        let (client, fake) = client(vec![]);
        let image = || "data:image/png;base64,AAA".to_string();
        assert!(matches!(
            client
                .create_guild_emoji(0, "blob".into(), image(), None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_guild_emoji(5, "a".into(), image(), None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_emoji(5, "a".repeat(33), image(), None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_emoji(5, "bad name".into(), image(), None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_emoji(5, "bad-name".into(), image(), None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_emoji(5, "blob".into(), String::new(), None)
                .await,
            Err(Error::InvalidImage)
        ));
        assert!(matches!(
            client
                .create_guild_emoji(5, "blob".into(), image(), Some(vec![0]))
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_emoji(5, 0, Some("blob".into()), None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_emoji(5, 55, Some("a".into()), None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client.modify_guild_emoji(5, 55, None, Some(vec![0])).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.modify_guild_emoji(5, 55, None, None).await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client.delete_guild_emoji(0, 55).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.delete_guild_emoji(5, 0).await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn guild_sticker_writes_build_the_expected_bodies() {
        let sticker = json!({
            "id":"77",
            "name":"Wave",
            "description":"a wave",
            "tags":"\u{1f44b}",
            "format_type":4,
            "available":true,
            "guild_id":"5"
        });
        let (client, fake) = client(vec![
            response(200, sticker.clone(), &[]),
            response(200, sticker.clone(), &[]),
            response(200, sticker.clone(), &[]),
            response(204, json!(null), &[]),
        ]);
        let created = client
            .create_guild_sticker(
                5,
                "Wave".into(),
                "a wave".into(),
                "\u{1f44b}".into(),
                "data:image/png;base64,AAA".into(),
            )
            .await
            .unwrap();
        assert_eq!(created.id.0, 77);
        assert_eq!(created.name, "Wave");
        assert_eq!(created.description.as_deref(), Some("a wave"));
        assert_eq!(created.tags, "\u{1f44b}");
        assert_eq!(created.format_type, pc_model::StickerFormat::Gif);
        assert!(created.available);
        assert_eq!(created.guild_id.map(|id| id.0), Some(5));
        let modified = client
            .modify_guild_sticker(
                5,
                77,
                Some("Wave 2".into()),
                Some(String::new()),
                Some(":wave:".into()),
            )
            .await
            .unwrap();
        assert_eq!(modified.id.0, 77);
        let flagged = client
            .modify_guild_sticker(5, 77, None, None, Some("\u{1f1f5}\u{1f1f1}".into()))
            .await
            .unwrap();
        assert_eq!(flagged.id.0, 77);
        client.delete_guild_sticker(5, 77).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            for (index, (method, path, body)) in [
                (
                    "POST",
                    "/guilds/5/stickers",
                    Some(json!({
                        "name":"Wave",
                        "description":"a wave",
                        "tags":"\u{1f44b}",
                        "file":"data:image/png;base64,AAA"
                    })),
                ),
                (
                    "PATCH",
                    "/guilds/5/stickers/77",
                    Some(json!({"name":"Wave 2","description":"","tags":":wave:"})),
                ),
                (
                    "PATCH",
                    "/guilds/5/stickers/77",
                    Some(json!({"tags":"\u{1f1f5}\u{1f1f1}"})),
                ),
                ("DELETE", "/guilds/5/stickers/77", None),
            ]
            .into_iter()
            .enumerate()
            {
                let request = &requests[index].1;
                assert_eq!(request.method, method);
                assert_eq!(request.url, format!("https://discord.com/api/v9{path}"));
                assert_eq!(
                    request
                        .body
                        .as_ref()
                        .map(|b| serde_json::from_slice::<serde_json::Value>(b).unwrap()),
                    body
                );
            }
        }
    }

    #[tokio::test]
    async fn guild_sticker_validation_rejects_bad_input() {
        let (client, fake) = client(vec![]);
        let image = || "data:image/png;base64,AAA".to_string();
        let tags = || "\u{1f44b}".to_string();
        assert!(matches!(
            client
                .create_guild_sticker(0, "Wave".into(), String::new(), tags(), image())
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_guild_sticker(5, "W".into(), String::new(), tags(), image())
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_sticker(5, "W".repeat(31), String::new(), tags(), image())
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_sticker(5, "Wave".into(), "d".repeat(101), tags(), image())
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_sticker(5, "Wave".into(), String::new(), String::new(), image())
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_sticker(5, "Wave".into(), String::new(), "w".repeat(201), image())
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_sticker(5, "Wave".into(), String::new(), "   ".into(), image())
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_sticker(5, "Wave".into(), String::new(), tags(), String::new())
                .await,
            Err(Error::InvalidImage)
        ));
        assert!(matches!(
            client
                .modify_guild_sticker(5, 0, Some("Wave".into()), None, None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_sticker(5, 77, Some("W".into()), None, None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .modify_guild_sticker(5, 77, None, Some("d".repeat(101)), None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .modify_guild_sticker(5, 77, None, None, Some(String::new()))
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client.modify_guild_sticker(5, 77, None, None, None).await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client.delete_guild_sticker(0, 77).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.delete_guild_sticker(5, 0).await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn channel_webhook_routes_use_the_expected_urls_and_bodies() {
        let webhook = json!({
            "id":"77",
            "name":"Build bot",
            "channel_id":"10",
            "token":"abc123",
            "avatar":"a1b2c3",
            "user":{"id":"2","username":"two","global_name":"Two"},
            "application_id":"9"
        });
        let (client, fake) = client(vec![
            response(200, json!([webhook.clone()]), &[]),
            response(200, webhook.clone(), &[]),
            response(200, webhook.clone(), &[]),
            response(204, json!(null), &[]),
        ]);
        let listed = client.channel_webhooks(10).await.unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].id.0, 77);
        assert_eq!(listed[0].name.as_deref(), Some("Build bot"));
        assert_eq!(listed[0].channel_id.map(|id| id.0), Some(10));
        assert_eq!(listed[0].token.as_deref(), Some("abc123"));
        assert_eq!(listed[0].avatar.as_deref(), Some("a1b2c3"));
        assert_eq!(listed[0].user.as_ref().map(|u| u.id.0), Some(2));
        assert_eq!(listed[0].application_id.map(|id| id.0), Some(9));
        let created = client
            .create_channel_webhook(10, "Build bot".into(), None)
            .await
            .unwrap();
        assert_eq!(created.id.0, 77);
        let with_avatar = client
            .create_channel_webhook(
                10,
                "Build bot".into(),
                Some("data:image/png;base64,AAA".into()),
            )
            .await
            .unwrap();
        assert_eq!(with_avatar.id.0, 77);
        client.delete_webhook(77).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            for (index, (method, path, body)) in [
                ("GET", "/channels/10/webhooks", None),
                (
                    "POST",
                    "/channels/10/webhooks",
                    Some(json!({"name":"Build bot"})),
                ),
                (
                    "POST",
                    "/channels/10/webhooks",
                    Some(json!({"name":"Build bot","avatar":"data:image/png;base64,AAA"})),
                ),
                ("DELETE", "/webhooks/77", None),
            ]
            .into_iter()
            .enumerate()
            {
                let request = &requests[index].1;
                assert_eq!(request.method, method);
                assert_eq!(request.url, format!("https://discord.com/api/v9{path}"));
                assert_eq!(
                    request
                        .body
                        .as_ref()
                        .map(|b| serde_json::from_slice::<serde_json::Value>(b).unwrap()),
                    body
                );
            }
        }
    }

    #[tokio::test]
    async fn channel_webhook_validation_rejects_bad_input() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.channel_webhooks(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_channel_webhook(0, "Build bot".into(), None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.create_channel_webhook(10, String::new(), None).await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_channel_webhook(10, "n".repeat(101), None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_channel_webhook(10, "two\nlines".into(), None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_channel_webhook(10, "Build bot".into(), Some(String::new()))
                .await,
            Err(Error::InvalidImage)
        ));
        assert!(matches!(
            client.delete_webhook(0).await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn guild_webhooks_list_across_channels_and_modify_sends_only_the_changed_fields() {
        let webhook = json!({
            "id":"77",
            "name":"Build bot",
            "channel_id":"10",
            "guild_id":"5",
            "token":"abc123"
        });
        let (client, fake) = client(vec![
            response(200, json!([webhook.clone()]), &[]),
            response(200, webhook.clone(), &[]),
            response(200, webhook.clone(), &[]),
        ]);
        let listed = client.guild_webhooks(5).await.unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].id.0, 77);
        assert_eq!(listed[0].channel_id.map(|id| id.0), Some(10));
        // The guild-wide list is the only place a webhook reports its guild.
        assert_eq!(listed[0].guild_id.map(|id| id.0), Some(5));
        client
            .modify_webhook(77, Some("Renamed".into()), None, None)
            .await
            .unwrap();
        client
            .modify_webhook(77, None, Some(11), None)
            .await
            .unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            for (index, (method, path, body)) in [
                ("GET", "/guilds/5/webhooks", None),
                ("PATCH", "/webhooks/77", Some(json!({"name":"Renamed"}))),
                ("PATCH", "/webhooks/77", Some(json!({"channel_id":"11"}))),
            ]
            .into_iter()
            .enumerate()
            {
                let request = &requests[index].1;
                assert_eq!(request.method, method);
                assert_eq!(request.url, format!("https://discord.com/api/v9{path}"));
                assert_eq!(
                    request
                        .body
                        .as_ref()
                        .map(|b| serde_json::from_slice::<serde_json::Value>(b).unwrap()),
                    body
                );
            }
        }
    }

    #[tokio::test]
    async fn guild_webhook_validation_rejects_bad_input() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.guild_webhooks(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.modify_webhook(0, Some("x".into()), None, None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_webhook(77, Some(String::new()), None, None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client.modify_webhook(77, None, Some(0), None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_webhook(77, None, None, Some(String::new()))
                .await,
            Err(Error::InvalidImage)
        ));
        // A call that changes nothing is refused rather than sending an empty body.
        assert!(matches!(
            client.modify_webhook(77, None, None, None).await,
            Err(Error::InvalidName)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn guild_bans_page_with_a_before_cursor_and_validate_the_limit() {
        let bans = json!([
            {"user":{"id":"2","username":"two","global_name":"Two"},"reason":"spam"},
            {"user":{"id":"3","username":"three"}}
        ]);
        let (client, fake) = client(vec![response(200, bans, &[])]);
        let page = client.guild_bans(5, 100, Some(9)).await.unwrap();
        assert_eq!(page.len(), 2);
        assert_eq!(page[0].user.id.0, 2);
        assert_eq!(page[0].reason.as_deref(), Some("spam"));
        assert_eq!(page[1].reason, None);
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/guilds/5/bans?limit=100&before=9"
            );
        }
        assert!(matches!(
            client.guild_bans(5, 0, None).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.guild_bans(5, 1001, None).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.guild_bans(0, 100, None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.guild_bans(5, 100, Some(0)).await,
            Err(Error::InvalidId)
        ));
    }

    #[tokio::test]
    async fn role_member_counts_read_the_map_and_skip_a_non_numeric_key() {
        let (client, fake) = client(vec![response(
            200,
            json!({"4": 7, "5": 0, "not-a-role": 3}),
            &[],
        )]);
        let counts = client.guild_role_member_counts(2).await.unwrap();
        assert_eq!(counts.get(&4), Some(&7));
        // A role nobody holds is reported as zero, not omitted.
        assert_eq!(counts.get(&5), Some(&0));
        assert_eq!(counts.len(), 2);
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/guilds/2/roles/member-counts"
            );
        }
        assert!(matches!(
            client.guild_role_member_counts(0).await,
            Err(Error::InvalidId)
        ));
    }

    #[tokio::test]
    async fn audit_log_pages_with_a_before_cursor_and_projects_users() {
        let page = json!({
            "audit_log_entries":[
                {"id":"900","action_type":20,"user_id":"2","target_id":"7","reason":"spam"},
                {"id":"899","action_type":10,"user_id":"3","target_id":"8"}
            ],
            "users":[{"id":"2","username":"two"},{"id":"3","username":"three"}],
            "webhooks":[],"integrations":[],"threads":[]
        });
        let (client, fake) = client(vec![response(200, page, &[])]);
        let log = client
            .guild_audit_log(
                5,
                50,
                &AuditLogFilter {
                    before: Some(901),
                    ..AuditLogFilter::default()
                },
            )
            .await
            .unwrap();
        assert_eq!(log.audit_log_entries.len(), 2);
        assert_eq!(log.audit_log_entries[0].action_type, 20);
        assert_eq!(log.audit_log_entries[0].user_id.map(|id| id.0), Some(2));
        assert_eq!(log.audit_log_entries[0].target_id.as_deref(), Some("7"));
        assert_eq!(log.audit_log_entries[0].reason.as_deref(), Some("spam"));
        assert_eq!(log.audit_log_entries[1].reason, None);
        assert_eq!(log.users.len(), 2);
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(
                requests[0].1.url,
                "https://discord.com/api/v9/guilds/5/audit-logs?limit=50&before=901"
            );
        }
        let none = AuditLogFilter::default();
        assert!(matches!(
            client.guild_audit_log(5, 0, &none).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.guild_audit_log(5, 101, &none).await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client.guild_audit_log(0, 50, &none).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .guild_audit_log(
                    5,
                    50,
                    &AuditLogFilter {
                        before: Some(0),
                        ..AuditLogFilter::default()
                    }
                )
                .await,
            Err(Error::InvalidId)
        ));
    }

    #[tokio::test]
    async fn audit_log_encodes_every_filter_and_omits_absent_ones() {
        let page =
            json!({"audit_log_entries":[],"users":[],"webhooks":[],"integrations":[],"threads":[]});
        let (client, fake) = client(vec![
            response(200, page.clone(), &[]),
            response(200, page, &[]),
        ]);
        client
            .guild_audit_log(
                5,
                25,
                &AuditLogFilter {
                    user_id: Some(2),
                    action_type: Some(72),
                    before: Some(900),
                    after: Some(800),
                },
            )
            .await
            .unwrap();
        client
            .guild_audit_log(5, 25, &AuditLogFilter::default())
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/audit-logs?limit=25&user_id=2&action_type=72&before=900&after=800"
        );
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/guilds/5/audit-logs?limit=25"
        );
    }

    #[tokio::test]
    async fn audit_log_rejects_an_impossible_filter_before_transport() {
        let (client, fake) = client(vec![]);
        for filter in [
            AuditLogFilter {
                user_id: Some(0),
                ..AuditLogFilter::default()
            },
            AuditLogFilter {
                action_type: Some(0),
                ..AuditLogFilter::default()
            },
            AuditLogFilter {
                action_type: Some(MAX_AUDIT_ACTION_TYPE + 1),
                ..AuditLogFilter::default()
            },
            AuditLogFilter {
                after: Some(0),
                ..AuditLogFilter::default()
            },
        ] {
            assert!(matches!(
                client.guild_audit_log(5, 50, &filter).await,
                Err(Error::InvalidId) | Err(Error::InvalidLimit)
            ));
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn audit_log_entries_keep_changes_and_options() {
        let page = json!({
            "audit_log_entries":[
                {
                    "id":"900","action_type":20,"user_id":"2","target_id":"7",
                    "changes":[
                        {"key":"name","old_value":"old","new_value":"new"},
                        {"key":"color","old_value":0,"new_value":16711680},
                        {"key":"permissions","new_value":"8"}
                    ],
                    "options":{"channel_id":"3","count":"5"}
                },
                {"id":"899","action_type":10,"user_id":"3","target_id":"8"}
            ],
            "users":[]
        });
        let (client, _fake) = client(vec![response(200, page, &[])]);
        let log = client
            .guild_audit_log(5, 50, &AuditLogFilter::default())
            .await
            .unwrap();
        let changed = &log.audit_log_entries[0];
        assert_eq!(changed.changes.len(), 3);
        assert_eq!(changed.changes[0].key, "name");
        assert_eq!(changed.changes[0].old_value, Some(json!("old")));
        assert_eq!(changed.changes[0].new_value, Some(json!("new")));
        assert_eq!(changed.changes[1].key, "color");
        assert_eq!(changed.changes[1].old_value, Some(json!(0)));
        assert_eq!(changed.changes[1].new_value, Some(json!(16711680)));
        assert_eq!(changed.changes[2].key, "permissions");
        assert_eq!(changed.changes[2].old_value, None);
        assert_eq!(changed.changes[2].new_value, Some(json!("8")));
        assert_eq!(changed.options, Some(json!({"channel_id":"3","count":"5"})));
        let plain = &log.audit_log_entries[1];
        assert!(plain.changes.is_empty());
        assert_eq!(plain.options, None);
    }

    #[tokio::test]
    async fn audit_log_changes_without_a_key_are_skipped() {
        let page = json!({
            "audit_log_entries":[
                {
                    "id":"900","action_type":20,
                    "changes":[
                        {"old_value":"orphan","new_value":"orphan"},
                        {"key":"name","new_value":"kept"}
                    ]
                },
                {"id":"899","action_type":10,"changes":[{"key":"topic","new_value":"t"}]}
            ],
            "users":[]
        });
        let (client, _fake) = client(vec![response(200, page, &[])]);
        let log = client
            .guild_audit_log(5, 50, &AuditLogFilter::default())
            .await
            .unwrap();
        assert_eq!(log.audit_log_entries.len(), 2);
        assert_eq!(log.audit_log_entries[0].changes.len(), 1);
        assert_eq!(log.audit_log_entries[0].changes[0].key, "name");
        assert_eq!(
            log.audit_log_entries[0].changes[0].new_value,
            Some(json!("kept"))
        );
        assert_eq!(log.audit_log_entries[1].changes[0].key, "topic");
    }

    #[tokio::test]
    async fn guild_patch_carries_every_supplied_setting() {
        let (client, fake) = client(vec![response(200, json!({"id":"5","name":"Renamed"}), &[])]);
        let value = client
            .modify_guild(
                5,
                GuildPatch {
                    name: Some("Renamed".into()),
                    icon: Some(Some("data:image/png;base64,AAA".into())),
                    banner: Some(None),
                    splash: Some(None),
                    description: Some(Some("A place".into())),
                    verification_level: Some(2),
                    default_message_notifications: Some(1),
                    explicit_content_filter: Some(2),
                    afk_channel_id: Some(Some(7)),
                    afk_timeout: Some(300),
                    system_channel_id: Some(None),
                    system_channel_flags: Some(3),
                    mfa_level: Some(1),
                    preferred_locale: Some("en-GB".into()),
                },
            )
            .await
            .unwrap();
        assert_eq!(value["name"], json!("Renamed"));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "PATCH");
        assert_eq!(requests[0].1.url, "https://discord.com/api/v9/guilds/5");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "name": "Renamed",
                "icon": "data:image/png;base64,AAA",
                "banner": null,
                "splash": null,
                "description": "A place",
                "verification_level": 2,
                "default_message_notifications": 1,
                "explicit_content_filter": 2,
                "afk_channel_id": "7",
                "afk_timeout": 300,
                "system_channel_id": null,
                "system_channel_flags": 3,
                "mfa_level": 1,
                "preferred_locale": "en-GB"
            })
        );
    }
    #[tokio::test]
    async fn guild_patch_omits_every_absent_setting() {
        let (client, fake) = client(vec![response(200, json!({"id":"5"}), &[])]);
        client
            .modify_guild(
                5,
                GuildPatch {
                    name: Some("Only".into()),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"name": "Only"})
        );
    }
    #[tokio::test]
    async fn guild_patch_rejections_never_reach_the_transport() {
        let (client, fake) = client(vec![]);
        let rejected = [
            // An empty patch changes nothing.
            GuildPatch::default(),
            // A name is 2 to 100 characters.
            GuildPatch {
                name: Some("x".into()),
                ..Default::default()
            },
            GuildPatch {
                name: Some("x".repeat(101)),
                ..Default::default()
            },
            GuildPatch {
                name: Some("tab\there".into()),
                ..Default::default()
            },
            // An image must be a data URI.
            GuildPatch {
                icon: Some(Some("https://example.com/a.png".into())),
                ..Default::default()
            },
            // A description is at most 300 characters.
            GuildPatch {
                description: Some(Some("x".repeat(MAX_GUILD_DESCRIPTION + 1))),
                ..Default::default()
            },
            GuildPatch {
                description: Some(Some("bell\u{7}".into())),
                ..Default::default()
            },
            // Each level has its own ceiling.
            GuildPatch {
                verification_level: Some(5),
                ..Default::default()
            },
            GuildPatch {
                default_message_notifications: Some(2),
                ..Default::default()
            },
            GuildPatch {
                explicit_content_filter: Some(3),
                ..Default::default()
            },
            GuildPatch {
                system_channel_flags: Some(4),
                ..Default::default()
            },
            GuildPatch {
                mfa_level: Some(2),
                ..Default::default()
            },
            // Only Discord's five AFK timeouts are accepted.
            GuildPatch {
                afk_timeout: Some(120),
                ..Default::default()
            },
            // A channel id of zero is not a channel.
            GuildPatch {
                afk_channel_id: Some(Some(0)),
                ..Default::default()
            },
            GuildPatch {
                system_channel_id: Some(Some(0)),
                ..Default::default()
            },
            // A locale is a language tag.
            GuildPatch {
                preferred_locale: Some(String::new()),
                ..Default::default()
            },
            GuildPatch {
                preferred_locale: Some("en GB".into()),
                ..Default::default()
            },
        ];
        for patch in rejected {
            assert!(matches!(
                client.modify_guild(5, patch).await,
                Err(Error::InvalidName)
                    | Err(Error::InvalidGuildSettings)
                    | Err(Error::InvalidImage)
                    | Err(Error::InvalidId)
                    | Err(Error::InvalidProfile)
            ));
        }
        // A zero guild is rejected before the body is even built.
        assert!(matches!(
            client
                .modify_guild(
                    0,
                    GuildPatch {
                        name: Some("Fine".into()),
                        ..Default::default()
                    }
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
    #[tokio::test]
    async fn guild_patch_accepts_every_afk_timeout_preset() {
        for timeout in AFK_TIMEOUTS {
            let (client, fake) = client(vec![response(200, json!({"id":"5"}), &[])]);
            client
                .modify_guild(
                    5,
                    GuildPatch {
                        afk_timeout: Some(timeout),
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            let requests = fake.requests.lock().unwrap();
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"afk_timeout": timeout})
            );
        }
    }
    #[tokio::test]
    async fn channel_edit_create_and_delete_validate_and_use_expected_routes() {
        let channel = |name: &str| json!({"id":"10","type":0,"name":name,"guild_id":"5","topic":"topic","position":2});
        let (client, fake) = client(vec![
            response(200, channel("renamed"), &[]),
            response(200, channel("new"), &[]),
            response(204, json!(null), &[]),
        ]);
        let edited = client
            .edit_channel(
                10,
                Some("renamed".into()),
                Some(None),
                Some(30),
                Some(false),
            )
            .await
            .unwrap();
        assert_eq!(edited.name.as_deref(), Some("renamed"));
        let created = client
            .create_guild_channel(5, "new".into(), 0, Some(4), Some("topic".into()), None)
            .await
            .unwrap();
        assert_eq!(created.id.0, 10);
        client.delete_channel(10).await.unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(requests[0].1.method, "PATCH");
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"name":"renamed","topic":null,"rate_limit_per_user":30,"nsfw":false})
            );
            assert_eq!(requests[1].1.method, "POST");
            assert_eq!(
                requests[1].1.url,
                "https://discord.com/api/v9/guilds/5/channels"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"name":"new","type":0,"parent_id":"4","topic":"topic"})
            );
            assert_eq!(requests[2].1.method, "DELETE");
        }
        assert!(matches!(
            client.edit_channel(10, None, None, None, None).await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client
                .edit_channel(10, None, None, Some(21_601), None)
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client
                .create_guild_channel(5, "".into(), 0, None, None, None)
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_guild_channel(5, "x".into(), 1, None, None, None)
                .await,
            Err(Error::InvalidChannelSettings)
        ));
    }
    #[tokio::test]
    async fn create_guild_channel_carries_a_region_only_for_a_voice_or_stage_channel() {
        let (client, fake) = client(vec![
            response(
                200,
                json!({"id":"10","type":2,"name":"Voice","guild_id":"5","rtc_region":"us-east"}),
                &[],
            ),
            response(
                200,
                json!({"id":"11","type":13,"name":"Stage","guild_id":"5"}),
                &[],
            ),
        ]);
        let voice = client
            .create_guild_channel(5, "Voice".into(), 2, None, None, Some("us-east".into()))
            .await
            .unwrap();
        assert_eq!(voice.rtc_region.as_deref(), Some("us-east"));
        // A stage channel is creatable and takes a region too.
        client
            .create_guild_channel(5, "Stage".into(), 13, None, None, Some("eu-central".into()))
            .await
            .unwrap();
        {
            let requests = fake.requests.lock().unwrap();
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"name":"Voice","type":2,"rtc_region":"us-east"})
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                    .unwrap(),
                json!({"name":"Stage","type":13,"rtc_region":"eu-central"})
            );
        }
        // A region on a text channel is refused before the transport.
        assert!(matches!(
            client
                .create_guild_channel(5, "Text".into(), 0, None, None, Some("us-east".into()))
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        // A malformed region id is refused too.
        assert!(matches!(
            client
                .create_guild_channel(5, "Voice".into(), 2, None, None, Some("US East".into()))
                .await,
            Err(Error::InvalidName)
        ));
        assert_eq!(fake.requests.lock().unwrap().len(), 2);
    }
    #[tokio::test]
    async fn channel_responses_project_slowmode_and_default_it_to_zero() {
        let (client, _fake) = client(vec![response(
            200,
            json!([
                {"id":"10","type":0,"name":"slow","guild_id":"5","rate_limit_per_user":30},
                {"id":"11","type":0,"name":"fast","guild_id":"5"}
            ]),
            &[],
        )]);
        let channels = client.guild_channels(5).await.unwrap();
        assert_eq!(channels[0].rate_limit_per_user, 30);
        assert_eq!(channels[1].rate_limit_per_user, 0);
    }

    #[tokio::test]
    async fn guild_emoji_and_sticker_lists_use_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(
                200,
                json!([
                    {"id":"55","name":"blob","animated":true},
                    {"id":"56","name":"wave","available":false}
                ]),
                &[],
            ),
            response(
                200,
                json!([
                    {"id":"77","name":"Wave","format_type":4,"available":true},
                    {"id":"78","name":"Gone","format_type":1,"available":false}
                ]),
                &[],
            ),
            response(
                200,
                json!({"id":"100","channel_id":"10","author":{"id":"1","username":"me"},"content":"","timestamp":"2026-01-01T00:00:00Z","sticker_items":[{"id":"77","name":"Wave","format_type":4}]}),
                &[],
            ),
        ]);
        let emojis = client.guild_emojis(5).await.unwrap();
        assert_eq!(emojis.len(), 2);
        assert_eq!(emojis[0].token(), "<a:blob:55>");
        assert!(!emojis[1].available);
        let stickers = client.guild_stickers(5).await.unwrap();
        assert_eq!(stickers.len(), 1, "unavailable stickers are dropped");
        assert_eq!(stickers[0].id.0, 77);
        let message = client.send_sticker(10, 77, "n1".into()).await.unwrap();
        assert_eq!(message.sticker_items[0].id.0, 77);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/emojis"
        );
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/guilds/5/stickers"
        );
        assert_eq!(requests[2].1.method, "POST");
        assert_eq!(
            requests[2].1.url,
            "https://discord.com/api/v9/channels/10/messages"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[2].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"sticker_ids":["77"],"nonce":"n1","enforce_nonce":true})
        );
    }

    #[tokio::test]
    async fn sticker_packs_fill_in_the_pack_id_and_drop_unusable_rows() {
        let (client, fake) = client(vec![response(
            200,
            json!({
                "sticker_packs": [
                    {
                        "id": "5",
                        "name": "Friends",
                        "description": "Wave at people",
                        "stickers": [
                            {"id": "4", "name": "Wave", "format_type": 1, "tags": "hi"},
                            {"id": "0", "name": "Broken", "format_type": 1},
                            {"id": "6", "name": "", "format_type": 1}
                        ]
                    },
                    {"id": "0", "name": "No id", "stickers": []},
                    {"id": "7", "name": "", "stickers": []}
                ]
            }),
            &[],
        )]);
        let packs = client.sticker_packs().await.unwrap();
        assert_eq!(packs.len(), 1, "a pack without an id or name is dropped");
        let pack = &packs[0];
        assert_eq!(pack.id.0, 5);
        assert_eq!(pack.name, "Friends");
        assert_eq!(pack.description.as_deref(), Some("Wave at people"));
        assert_eq!(
            pack.stickers.len(),
            1,
            "a sticker without an id or name is dropped"
        );
        assert_eq!(pack.stickers[0].id.0, 4);
        assert_eq!(
            pack.stickers[0].pack_id,
            Some(pack.id),
            "the pack id is filled in"
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/sticker-packs"
        );
        assert_eq!(requests[0].1.body, None);
    }

    fn automod_rule_payload() -> serde_json::Value {
        json!({
            "id":"7",
            "guild_id":"5",
            "name":"No spam",
            "creator_id":"1",
            "event_type":1,
            "trigger_type":1,
            "trigger_metadata":{"keyword_filter":["bad"],"mention_total_limit":3},
            "actions":[{"type":1},{"type":3,"metadata":{"duration_seconds":60}}],
            "enabled":true,
            "exempt_roles":["8"],
            "exempt_channels":["9"]
        })
    }

    #[tokio::test]
    async fn automod_rules_list_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(200, json!([automod_rule_payload()]), &[])]);
        let rules = client.automod_rules(5).await.unwrap();
        assert_eq!(rules.len(), 1);
        let rule = &rules[0];
        assert_eq!(rule.id.0, 7);
        assert_eq!(rule.guild_id, Some(pc_model::Snowflake(5)));
        assert_eq!(rule.creator_id, Some(pc_model::Snowflake(1)));
        assert_eq!(rule.trigger_metadata.keyword_filter, ["bad"]);
        assert_eq!(rule.trigger_metadata.mention_total_limit, Some(3));
        assert_eq!(rule.actions[0].kind, 1);
        assert_eq!(
            rule.actions[1].metadata.as_ref().unwrap().duration_seconds,
            Some(60)
        );
        assert_eq!(rule.exempt_roles, [pc_model::Snowflake(8)]);
        assert_eq!(rule.exempt_channels, [pc_model::Snowflake(9)]);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/auto-moderation/rules"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn create_automod_rule_builds_the_expected_keyword_body() {
        let (client, fake) = client(vec![response(200, automod_rule_payload(), &[])]);
        let rule = client
            .create_automod_rule(
                5,
                "No spam".into(),
                1,
                1,
                vec!["bad".into()],
                vec![],
                vec![],
                vec![],
                None,
                true,
                Some(9),
                None,
                vec![8],
                vec![9],
                true,
            )
            .await
            .unwrap();
        assert_eq!(rule.id.0, 7);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/auto-moderation/rules"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "name":"No spam",
                "event_type":1,
                "trigger_type":1,
                "trigger_metadata":{"keyword_filter":["bad"]},
                "actions":[{"type":1},{"type":2,"metadata":{"channel_id":"9"}}],
                "enabled":true,
                "exempt_roles":["8"],
                "exempt_channels":["9"]
            })
        );
    }

    #[tokio::test]
    async fn create_automod_rule_builds_the_expected_mention_spam_body() {
        let (client, fake) = client(vec![response(200, automod_rule_payload(), &[])]);
        let rule = client
            .create_automod_rule(
                5,
                "Too many mentions".into(),
                1,
                5,
                vec![],
                vec![],
                vec![],
                vec![],
                Some(3),
                false,
                None,
                Some(60),
                vec![],
                vec![],
                false,
            )
            .await
            .unwrap();
        assert_eq!(rule.id.0, 7);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/auto-moderation/rules"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "name":"Too many mentions",
                "event_type":1,
                "trigger_type":5,
                "trigger_metadata":{"mention_total_limit":3},
                "actions":[{"type":3,"metadata":{"duration_seconds":60}}],
                "enabled":false,
                "exempt_roles":[],
                "exempt_channels":[]
            })
        );
    }

    #[tokio::test]
    async fn create_automod_rule_rejects_zero_ids() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .create_automod_rule(
                    0,
                    "No spam".into(),
                    1,
                    1,
                    vec!["bad".into()],
                    vec![],
                    vec![],
                    vec![],
                    None,
                    true,
                    Some(9),
                    None,
                    vec![8],
                    vec![9],
                    true,
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_automod_rule(
                    5,
                    "No spam".into(),
                    1,
                    1,
                    vec!["bad".into()],
                    vec![],
                    vec![],
                    vec![],
                    None,
                    true,
                    Some(0),
                    None,
                    vec![8],
                    vec![9],
                    true,
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_automod_rule(
                    5,
                    "No spam".into(),
                    1,
                    1,
                    vec!["bad".into()],
                    vec![],
                    vec![],
                    vec![],
                    None,
                    true,
                    Some(9),
                    None,
                    vec![0],
                    vec![9],
                    true,
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_automod_rule(
                    5,
                    "No spam".into(),
                    1,
                    1,
                    vec!["bad".into()],
                    vec![],
                    vec![],
                    vec![],
                    None,
                    true,
                    Some(9),
                    None,
                    vec![8],
                    vec![0],
                    true,
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_automod_rule_rejects_bad_names() {
        let (client, fake) = client(vec![]);
        for bad in [String::new(), "a".repeat(101), "bad\nname".into()] {
            assert!(
                matches!(
                    client
                        .create_automod_rule(
                            5,
                            bad.clone(),
                            1,
                            1,
                            vec!["bad".into()],
                            vec![],
                            vec![],
                            vec![],
                            None,
                            true,
                            Some(9),
                            None,
                            vec![8],
                            vec![9],
                            true,
                        )
                        .await,
                    Err(Error::InvalidName)
                ),
                "{bad:?} must be rejected"
            );
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_automod_rule_rejects_bad_event_types() {
        let (client, fake) = client(vec![]);
        for bad in [0, 3] {
            assert!(
                matches!(
                    client
                        .create_automod_rule(
                            5,
                            "No spam".into(),
                            bad,
                            1,
                            vec!["bad".into()],
                            vec![],
                            vec![],
                            vec![],
                            None,
                            true,
                            Some(9),
                            None,
                            vec![8],
                            vec![9],
                            true,
                        )
                        .await,
                    Err(Error::InvalidChannelSettings)
                ),
                "event type {bad} must be rejected"
            );
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_automod_rule_rejects_bad_trigger_types() {
        let (client, fake) = client(vec![]);
        for bad in [0, 7] {
            assert!(
                matches!(
                    client
                        .create_automod_rule(
                            5,
                            "No spam".into(),
                            1,
                            bad,
                            vec!["bad".into()],
                            vec![],
                            vec![],
                            vec![],
                            None,
                            true,
                            Some(9),
                            None,
                            vec![8],
                            vec![9],
                            true,
                        )
                        .await,
                    Err(Error::InvalidChannelSettings)
                ),
                "trigger type {bad} must be rejected"
            );
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_automod_rule_rejects_a_keyword_rule_without_patterns() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .create_automod_rule(
                    5,
                    "No spam".into(),
                    1,
                    1,
                    vec![],
                    vec![],
                    vec![],
                    vec![],
                    None,
                    true,
                    Some(9),
                    None,
                    vec![8],
                    vec![9],
                    true,
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_automod_rule_rejects_a_mention_rule_without_a_limit() {
        let (client, fake) = client(vec![]);
        for bad in [None, Some(0), Some(101)] {
            assert!(
                matches!(
                    client
                        .create_automod_rule(
                            5,
                            "Too many mentions".into(),
                            1,
                            5,
                            vec![],
                            vec![],
                            vec![],
                            vec![],
                            bad,
                            true,
                            Some(9),
                            None,
                            vec![8],
                            vec![9],
                            true,
                        )
                        .await,
                    Err(Error::InvalidChannelSettings)
                ),
                "mention limit {bad:?} must be rejected"
            );
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_automod_rule_rejects_overlong_trigger_metadata() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .create_automod_rule(
                    5,
                    "No spam".into(),
                    1,
                    1,
                    vec!["a".repeat(61)],
                    vec![],
                    vec![],
                    vec![],
                    None,
                    true,
                    Some(9),
                    None,
                    vec![8],
                    vec![9],
                    true,
                )
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_automod_rule(
                    5,
                    "No spam".into(),
                    1,
                    1,
                    vec![],
                    vec!["a".repeat(261)],
                    vec![],
                    vec![],
                    None,
                    true,
                    Some(9),
                    None,
                    vec![8],
                    vec![9],
                    true,
                )
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .create_automod_rule(
                    5,
                    "No spam".into(),
                    1,
                    1,
                    vec!["bad".into()],
                    vec![],
                    vec![],
                    vec!["a".repeat(61)],
                    None,
                    true,
                    Some(9),
                    None,
                    vec![8],
                    vec![9],
                    true,
                )
                .await,
            Err(Error::InvalidName)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_automod_rule_rejects_bad_timeouts() {
        let (client, fake) = client(vec![]);
        for bad in [59, 2_419_201] {
            assert!(
                matches!(
                    client
                        .create_automod_rule(
                            5,
                            "No spam".into(),
                            1,
                            1,
                            vec!["bad".into()],
                            vec![],
                            vec![],
                            vec![],
                            None,
                            true,
                            Some(9),
                            Some(bad),
                            vec![8],
                            vec![9],
                            true,
                        )
                        .await,
                    Err(Error::InvalidTimeout)
                ),
                "timeout {bad} must be rejected"
            );
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_automod_rule_rejects_a_rule_without_actions() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .create_automod_rule(
                    5,
                    "No spam".into(),
                    1,
                    1,
                    vec!["bad".into()],
                    vec![],
                    vec![],
                    vec![],
                    None,
                    false,
                    None,
                    None,
                    vec![8],
                    vec![9],
                    true,
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn modify_automod_rule_builds_the_expected_body() {
        let (client, fake) = client(vec![
            response(200, automod_rule_payload(), &[]),
            response(200, automod_rule_payload(), &[]),
        ]);
        let both = client
            .modify_automod_rule(5, 7, Some(false), Some("Staff".into()))
            .await
            .unwrap();
        assert_eq!(both.id.0, 7);
        let enabled_only = client
            .modify_automod_rule(5, 7, Some(true), None)
            .await
            .unwrap();
        assert_eq!(enabled_only.id.0, 7);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for (index, body) in [
            json!({"enabled":false,"name":"Staff"}),
            json!({"enabled":true}),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[index].1;
            assert_eq!(request.method, "PATCH");
            assert_eq!(
                request.url,
                "https://discord.com/api/v9/guilds/5/auto-moderation/rules/7"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(request.body.as_ref().unwrap())
                    .unwrap(),
                body
            );
        }
    }

    #[tokio::test]
    async fn delete_automod_rule_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(204, json!(null), &[])]);
        client.delete_automod_rule(5, 7).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "DELETE");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/auto-moderation/rules/7"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn automod_validation_rejects_bad_input() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.automod_rules(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.modify_automod_rule(0, 7, Some(true), None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.modify_automod_rule(5, 0, Some(true), None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.modify_automod_rule(5, 7, None, None).await,
            Err(Error::InvalidChannelSettings)
        ));
        for bad in [String::new(), "a".repeat(101), "bad\nname".into()] {
            assert!(
                matches!(
                    client
                        .modify_automod_rule(5, 7, Some(true), Some(bad.clone()))
                        .await,
                    Err(Error::InvalidName)
                ),
                "{bad:?} must be rejected"
            );
        }
        assert!(matches!(
            client.delete_automod_rule(0, 7).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.delete_automod_rule(5, 0).await,
            Err(Error::InvalidId)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    fn soundboard_sound_payload() -> serde_json::Value {
        json!({
            "id":"7",
            "guild_id":"5",
            "name":"Airhorn",
            "volume":0.5,
            "emoji_id":"8",
            "emoji_name":"📣",
            "available":true,
            "user_id":"1"
        })
    }

    #[test]
    fn shared_validation_fixture_matches_rust_validators() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/validation-cases.json");
        let fixture: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        let cases = fixture["cases"].as_array().unwrap();
        assert!(!cases.is_empty());
        for case in cases {
            let rule = case["rule"].as_str().unwrap();
            let input = case["input"].as_str().unwrap();
            let expected = case["valid"].as_bool().unwrap();
            let actual = match rule {
                "soundboard_name" => validate_soundboard_name(input).is_ok(),
                "sticker_name" => validate_sticker_name(input).is_ok(),
                "sticker_tags" => validate_sticker_tags(input).is_ok(),
                "welcome_description" => validate_welcome_description(input).is_ok(),
                "welcome_channel_description" => {
                    validate_welcome_channel_description(input).is_ok()
                }
                _ if rule.starts_with("screening_") => continue,
                other => panic!("unknown validation rule {other}"),
            };
            assert_eq!(
                actual,
                expected,
                "{rule} disagrees for input of {} graphemes",
                grapheme_count(input)
            );
        }
        // Emoji and scheduled-event names have no Swift validator to share the
        // fixture with (the Swift editor trims before sending); pin the Rust
        // trim/grapheme semantics directly.
        assert!(validate_emoji_name(" blob ").is_ok());
        assert!(validate_emoji_name("a".repeat(33).as_str()).is_err());
        let family = "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}\u{200d}\u{1f466}";
        assert!(validate_scheduled_event_name(&family.repeat(100)).is_ok());
        assert!(validate_scheduled_event_name(&family.repeat(101)).is_err());
        assert!(validate_scheduled_event_name("   ").is_err());
        assert!(validate_scheduled_event_name(" Launch ").is_ok());
    }

    #[tokio::test]
    async fn default_soundboard_sounds_use_expected_wire_contract() {
        let (client, fake) = client(vec![response(
            200,
            json!([soundboard_sound_payload(), {"id":"9","name":"Bare"}]),
            &[],
        )]);
        let sounds = client.default_soundboard_sounds().await.unwrap();
        assert_eq!(sounds.len(), 2);
        assert_eq!(sounds[0].id.0, 7);
        assert_eq!(sounds[0].guild_id, Some(pc_model::Snowflake(5)));
        assert_eq!(sounds[0].volume, Some(0.5));
        assert_eq!(sounds[0].emoji_id, Some(pc_model::Snowflake(8)));
        assert_eq!(sounds[0].emoji_name.as_deref(), Some("📣"));
        assert!(sounds[0].available);
        assert_eq!(sounds[0].user_id, Some(pc_model::Snowflake(1)));
        assert_eq!(sounds[1].name, "Bare");
        assert_eq!(sounds[1].guild_id, None);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/soundboard-default-sounds"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn guild_soundboard_sounds_use_expected_wire_contract() {
        let (client, fake) = client(vec![response(
            200,
            json!([soundboard_sound_payload()]),
            &[],
        )]);
        let sounds = client.guild_soundboard_sounds(5).await.unwrap();
        assert_eq!(sounds.len(), 1);
        assert_eq!(sounds[0].id.0, 7);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/soundboard-sounds"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn create_guild_soundboard_sound_builds_the_expected_body() {
        let (client, fake) = client(vec![
            response(200, soundboard_sound_payload(), &[]),
            response(200, soundboard_sound_payload(), &[]),
        ]);
        let full = client
            .create_guild_soundboard_sound(
                5,
                "Airhorn".into(),
                "data:audio/ogg;base64,AAA".into(),
                Some(0.5),
                Some(8),
                Some("📣".into()),
            )
            .await
            .unwrap();
        assert_eq!(full.id.0, 7);
        let bare = client
            .create_guild_soundboard_sound(
                5,
                "Airhorn".into(),
                "data:audio/ogg;base64,AAA".into(),
                None,
                None,
                None,
            )
            .await
            .unwrap();
        assert_eq!(bare.id.0, 7);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for (index, body) in [
            json!({
                "name":"Airhorn",
                "sound":"data:audio/ogg;base64,AAA",
                "volume":0.5,
                "emoji_id":"8",
                "emoji_name":"📣"
            }),
            json!({"name":"Airhorn","sound":"data:audio/ogg;base64,AAA"}),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[index].1;
            assert_eq!(request.method, "POST");
            assert_eq!(
                request.url,
                "https://discord.com/api/v9/guilds/5/soundboard-sounds"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(request.body.as_ref().unwrap())
                    .unwrap(),
                body
            );
        }
    }

    #[tokio::test]
    async fn modify_guild_soundboard_sound_builds_the_expected_body() {
        let (client, fake) = client(vec![
            response(200, soundboard_sound_payload(), &[]),
            response(200, soundboard_sound_payload(), &[]),
        ]);
        let both = client
            .modify_guild_soundboard_sound(5, 7, Some("Loud".into()), Some(1.0), None, None)
            .await
            .unwrap();
        assert_eq!(both.id.0, 7);
        let emoji = client
            .modify_guild_soundboard_sound(5, 7, None, None, Some(8), Some("📣".into()))
            .await
            .unwrap();
        assert_eq!(emoji.id.0, 7);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for (index, body) in [
            json!({"name":"Loud","volume":1.0}),
            json!({"emoji_id":"8","emoji_name":"📣"}),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[index].1;
            assert_eq!(request.method, "PATCH");
            assert_eq!(
                request.url,
                "https://discord.com/api/v9/guilds/5/soundboard-sounds/7"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(request.body.as_ref().unwrap())
                    .unwrap(),
                body
            );
        }
    }

    #[tokio::test]
    async fn delete_guild_soundboard_sound_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(204, json!(null), &[])]);
        client.delete_guild_soundboard_sound(5, 7).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "DELETE");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/soundboard-sounds/7"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn send_soundboard_sound_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(204, json!(null), &[])]);
        client.send_soundboard_sound(10, 7).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/10/send-soundboard-sound"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"sound_id":"7"})
        );
    }

    #[tokio::test]
    async fn soundboard_validation_rejects_bad_input() {
        let (client, fake) = client(vec![]);
        let audio = || "data:audio/ogg;base64,AAA".to_string();
        assert!(matches!(
            client.guild_soundboard_sounds(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_guild_soundboard_sound(0, "Airhorn".into(), audio(), None, None, None)
                .await,
            Err(Error::InvalidId)
        ));
        for bad in [String::new(), "a".repeat(33), "bad\nname".into()] {
            assert!(
                matches!(
                    client
                        .create_guild_soundboard_sound(5, bad.clone(), audio(), None, None, None)
                        .await,
                    Err(Error::InvalidName)
                ),
                "{bad:?} must be rejected"
            );
            assert!(
                matches!(
                    client
                        .modify_guild_soundboard_sound(5, 7, Some(bad.clone()), None, None, None)
                        .await,
                    Err(Error::InvalidName)
                ),
                "{bad:?} must be rejected"
            );
        }
        for bad in [
            String::new(),
            "data:image/png;base64,AAA".into(),
            "data:audio/;base64,AAA".into(),
            "data:audio/ogg,AAA".into(),
            "AAA".into(),
        ] {
            assert!(
                matches!(
                    client
                        .create_guild_soundboard_sound(
                            5,
                            "Airhorn".into(),
                            bad.clone(),
                            None,
                            None,
                            None
                        )
                        .await,
                    Err(Error::InvalidAudio)
                ),
                "{bad:?} must be rejected"
            );
        }
        for bad in [-0.1, 1.1, f64::NAN] {
            assert!(
                matches!(
                    client
                        .create_guild_soundboard_sound(
                            5,
                            "Airhorn".into(),
                            audio(),
                            Some(bad),
                            None,
                            None
                        )
                        .await,
                    Err(Error::InvalidChannelSettings)
                ),
                "{bad:?} must be rejected"
            );
            assert!(
                matches!(
                    client
                        .modify_guild_soundboard_sound(5, 7, None, Some(bad), None, None)
                        .await,
                    Err(Error::InvalidChannelSettings)
                ),
                "{bad:?} must be rejected"
            );
        }
        assert!(matches!(
            client
                .create_guild_soundboard_sound(5, "Airhorn".into(), audio(), None, Some(0), None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .create_guild_soundboard_sound(
                    5,
                    "Airhorn".into(),
                    audio(),
                    None,
                    None,
                    Some("e".repeat(65))
                )
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .modify_guild_soundboard_sound(5, 7, None, None, None, Some("e".repeat(65)))
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .modify_guild_soundboard_sound(0, 7, Some("Loud".into()), None, None, None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_soundboard_sound(5, 0, Some("Loud".into()), None, None, None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_soundboard_sound(5, 7, None, None, None, None)
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client.delete_guild_soundboard_sound(0, 7).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.delete_guild_soundboard_sound(5, 0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.send_soundboard_sound(0, 7).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.send_soundboard_sound(10, 0).await,
            Err(Error::InvalidId)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    fn scheduled_event_payload() -> serde_json::Value {
        json!({
            "id":"7",
            "guild_id":"5",
            "channel_id":"3",
            "creator_id":"1",
            "name":"Launch",
            "description":"Bring snacks",
            "scheduled_start_time":"2026-05-01T18:00:00Z",
            "scheduled_end_time":"2026-05-01T20:00:00Z",
            "privacy_level":2,
            "status":1,
            "entity_type":2,
            "user_count":4,
            "image":"abc"
        })
    }

    #[tokio::test]
    async fn guild_scheduled_events_list_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(200, json!([scheduled_event_payload()]), &[])]);
        let events = client.guild_scheduled_events(5).await.unwrap();
        assert_eq!(events.len(), 1);
        let event = &events[0];
        assert_eq!(event.id.0, 7);
        assert_eq!(event.guild_id, Some(pc_model::Snowflake(5)));
        assert_eq!(event.channel_id, Some(pc_model::Snowflake(3)));
        assert_eq!(event.creator_id, Some(pc_model::Snowflake(1)));
        assert_eq!(event.name, "Launch");
        assert_eq!(event.description.as_deref(), Some("Bring snacks"));
        assert_eq!(
            event.scheduled_start_time.as_deref(),
            Some("2026-05-01T18:00:00Z")
        );
        assert_eq!(
            event.scheduled_end_time.as_deref(),
            Some("2026-05-01T20:00:00Z")
        );
        assert_eq!(
            (event.privacy_level, event.status, event.entity_type),
            (2, 1, 2)
        );
        assert_eq!(event.user_count, Some(4));
        assert_eq!(event.image.as_deref(), Some("abc"));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/scheduled-events"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn create_guild_scheduled_event_builds_the_expected_body() {
        let (client, fake) = client(vec![
            response(200, scheduled_event_payload(), &[]),
            response(200, scheduled_event_payload(), &[]),
        ]);
        let voice = client
            .create_guild_scheduled_event(
                5,
                "Launch".into(),
                Some("Bring snacks\nand a friend".into()),
                "2026-05-01T18:00:00Z".into(),
                Some("2026-05-01T20:00:00Z".into()),
                2,
                Some(3),
                None,
                None,
                None,
            )
            .await
            .unwrap();
        assert_eq!(voice.id.0, 7);
        let external = client
            .create_guild_scheduled_event(
                5,
                "Meetup".into(),
                None,
                "2026-05-01T18:00:00.500+02:00".into(),
                None,
                3,
                None,
                Some("The park".into()),
                None,
                None,
            )
            .await
            .unwrap();
        assert_eq!(external.id.0, 7);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for (index, body) in [
            json!({
                "name":"Launch",
                "description":"Bring snacks\nand a friend",
                "scheduled_start_time":"2026-05-01T18:00:00Z",
                "scheduled_end_time":"2026-05-01T20:00:00Z",
                "privacy_level":2,
                "entity_type":2,
                "channel_id":"3"
            }),
            json!({
                "name":"Meetup",
                "scheduled_start_time":"2026-05-01T18:00:00.500+02:00",
                "privacy_level":2,
                "entity_type":3,
                "entity_metadata":{"location":"The park"}
            }),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[index].1;
            assert_eq!(request.method, "POST");
            assert_eq!(
                request.url,
                "https://discord.com/api/v9/guilds/5/scheduled-events"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(request.body.as_ref().unwrap())
                    .unwrap(),
                body
            );
        }
    }

    #[tokio::test]
    async fn a_scheduled_event_cover_image_is_sent_and_can_be_cleared() {
        let (client, fake) = client(vec![
            response(200, scheduled_event_payload(), &[]),
            response(200, scheduled_event_payload(), &[]),
        ]);
        let cover = "data:image/png;base64,AAAA";
        client
            .create_guild_scheduled_event(
                5,
                "Launch".into(),
                None,
                "2026-05-01T18:00:00Z".into(),
                None,
                2,
                Some(3),
                None,
                Some(cover.into()),
                None,
            )
            .await
            .unwrap();
        client
            .modify_guild_scheduled_event(
                5, 7, None, None, None, None, None, None, None, None, true, None,
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "name":"Launch",
                "scheduled_start_time":"2026-05-01T18:00:00Z",
                "privacy_level":2,
                "entity_type":2,
                "channel_id":"3",
                "image":cover
            })
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                .unwrap(),
            json!({ "image": null }),
            "clearing sends an explicit null, not an absent key"
        );
    }
    #[tokio::test]
    async fn a_scheduled_event_cover_image_is_validated_before_transport() {
        let (client, fake) = client(vec![]);
        let start = "2026-05-01T18:00:00Z";
        assert!(matches!(
            client
                .create_guild_scheduled_event(
                    5,
                    "Launch".into(),
                    None,
                    start.into(),
                    None,
                    2,
                    Some(3),
                    None,
                    Some("not-a-data-uri".into()),
                    None,
                )
                .await,
            Err(Error::InvalidImage)
        ));
        assert!(matches!(
            client
                .modify_guild_scheduled_event(
                    5,
                    7,
                    None,
                    None,
                    None,
                    None,
                    None,
                    None,
                    None,
                    Some("not-a-data-uri".into()),
                    false,
                    None,
                )
                .await,
            Err(Error::InvalidImage)
        ));
        assert!(
            matches!(
                client
                    .modify_guild_scheduled_event(
                        5,
                        7,
                        None,
                        None,
                        None,
                        None,
                        None,
                        None,
                        None,
                        Some("data:image/png;base64,AAAA".into()),
                        true,
                        None,
                    )
                    .await,
                Err(Error::InvalidImage)
            ),
            "setting and clearing at once is refused"
        );
        assert_eq!(
            fake.requests.lock().unwrap().len(),
            0,
            "rejected input never reaches the transport"
        );
    }
    #[tokio::test]
    async fn modify_guild_scheduled_event_builds_the_expected_body() {
        let (client, fake) = client(vec![
            response(200, scheduled_event_payload(), &[]),
            response(200, scheduled_event_payload(), &[]),
        ]);
        let renamed = client
            .modify_guild_scheduled_event(
                5,
                7,
                Some("Renamed".into()),
                Some("New blurb".into()),
                Some("2026-05-01T18:00:00Z".into()),
                Some("2026-05-01T20:00:00Z".into()),
                Some(2),
                Some(3),
                Some("The park".into()),
                None,
                false,
                None,
            )
            .await
            .unwrap();
        assert_eq!(renamed.id.0, 7);
        let cancelled = client
            .modify_guild_scheduled_event(
                5,
                7,
                None,
                None,
                None,
                None,
                Some(4),
                None,
                None,
                None,
                false,
                None,
            )
            .await
            .unwrap();
        assert_eq!(cancelled.id.0, 7);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for (index, body) in [
            json!({
                "name":"Renamed",
                "description":"New blurb",
                "scheduled_start_time":"2026-05-01T18:00:00Z",
                "scheduled_end_time":"2026-05-01T20:00:00Z",
                "status":2,
                "channel_id":"3",
                "entity_metadata":{"location":"The park"}
            }),
            json!({"status":4}),
        ]
        .into_iter()
        .enumerate()
        {
            let request = &requests[index].1;
            assert_eq!(request.method, "PATCH");
            assert_eq!(
                request.url,
                "https://discord.com/api/v9/guilds/5/scheduled-events/7"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(request.body.as_ref().unwrap())
                    .unwrap(),
                body
            );
        }
    }

    #[tokio::test]
    async fn delete_guild_scheduled_event_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(204, json!(null), &[])]);
        client.delete_guild_scheduled_event(5, 7).await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "DELETE");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn a_recurrence_rule_rides_the_create_and_modify_bodies() {
        let (client, fake) = client(vec![
            response(200, scheduled_event_payload(), &[]),
            response(200, scheduled_event_payload(), &[]),
        ]);
        let rule = pc_model::RecurrenceRule {
            start: "2026-05-01T18:00:00Z".into(),
            end: Some("2026-08-01T18:00:00Z".into()),
            frequency: 2,
            interval: 1,
            by_weekday: vec![0, 2],
            by_n_weekday: vec![pc_model::NWeekday { n: 2, day: 1 }],
            by_month: vec![],
            by_month_day: vec![],
            by_year_day: vec![],
            count: Some(10),
        };
        client
            .create_guild_scheduled_event(
                5,
                "Weekly".into(),
                None,
                "2026-05-01T18:00:00Z".into(),
                None,
                2,
                Some(3),
                None,
                None,
                Some(rule.clone()),
            )
            .await
            .unwrap();
        client
            .modify_guild_scheduled_event(
                5,
                7,
                None,
                None,
                None,
                None,
                None,
                None,
                None,
                None,
                false,
                Some(rule),
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for (index, method) in ["POST", "PATCH"].into_iter().enumerate() {
            assert_eq!(requests[index].1.method, method);
            let body: serde_json::Value =
                serde_json::from_slice(requests[index].1.body.as_ref().unwrap()).unwrap();
            assert_eq!(
                body["recurrence_rule"],
                json!({
                    "start":"2026-05-01T18:00:00Z",
                    "end":"2026-08-01T18:00:00Z",
                    "frequency":2,
                    "interval":1,
                    "by_weekday":[0,2],
                    "by_n_weekday":[{"n":2,"day":1}],
                    "by_month":[],
                    "by_month_day":[],
                    "by_year_day":[],
                    "count":10
                })
            );
        }
    }

    #[tokio::test]
    async fn a_malformed_recurrence_rule_never_reaches_the_transport() {
        let (client, fake) = client(vec![]);
        let base = pc_model::RecurrenceRule {
            start: "2026-05-01T18:00:00Z".into(),
            end: None,
            frequency: 2,
            interval: 1,
            by_weekday: vec![],
            by_n_weekday: vec![],
            by_month: vec![],
            by_month_day: vec![],
            by_year_day: vec![],
            count: None,
        };
        let broken = [
            // A frequency Discord does not define.
            pc_model::RecurrenceRule {
                frequency: 4,
                ..base.clone()
            },
            // Every zero units is not a schedule.
            pc_model::RecurrenceRule {
                interval: 0,
                ..base.clone()
            },
            // Sunday is 6, so 7 names no weekday.
            pc_model::RecurrenceRule {
                by_weekday: vec![7],
                ..base.clone()
            },
            // Month 13 does not exist.
            pc_model::RecurrenceRule {
                by_month: vec![13],
                ..base.clone()
            },
            // Day zero is neither the first nor the last of a month.
            pc_model::RecurrenceRule {
                by_month_day: vec![0],
                ..base.clone()
            },
            // An end before the start is not a window.
            pc_model::RecurrenceRule {
                end: Some("2026-04-01T18:00:00Z".into()),
                ..base.clone()
            },
            // A start that is not an ISO-8601 timestamp.
            pc_model::RecurrenceRule {
                start: "tomorrow".into(),
                ..base.clone()
            },
        ];
        for rule in broken {
            assert!(matches!(
                client
                    .create_guild_scheduled_event(
                        5,
                        "Weekly".into(),
                        None,
                        "2026-05-01T18:00:00Z".into(),
                        None,
                        2,
                        Some(3),
                        None,
                        None,
                        Some(rule),
                    )
                    .await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn scheduled_event_exceptions_use_the_expected_wire_contract() {
        let exception = json!({
            "event_id":"7",
            "scheduled_start_time":"2026-05-08T18:00:00Z",
            "scheduled_end_time":"2026-05-08T20:00:00Z",
            "is_canceled":false
        });
        let (client, fake) = client(vec![
            response(200, json!([exception]), &[]),
            response(200, exception.clone(), &[]),
            response(200, exception, &[]),
            response(204, json!(null), &[]),
        ]);
        let listed = client.guild_scheduled_event_exceptions(5, 7).await.unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].event_id.0, 7);
        assert_eq!(
            listed[0].scheduled_start_time.as_deref(),
            Some("2026-05-08T18:00:00Z")
        );
        assert!(!listed[0].is_canceled);
        let moved = client
            .create_guild_scheduled_event_exception(
                5,
                7,
                Some("2026-05-08T18:00:00Z".into()),
                Some("2026-05-08T20:00:00Z".into()),
                false,
            )
            .await
            .unwrap();
        assert_eq!(moved.event_id.0, 7);
        client
            .modify_guild_scheduled_event_exception(5, 7, 11, None, None, true)
            .await
            .unwrap();
        client
            .delete_guild_scheduled_event_exception(5, 7, 11)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 4);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7/exceptions"
        );
        assert_eq!(requests[0].1.body, None);
        assert_eq!(requests[1].1.method, "POST");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "scheduled_start_time":"2026-05-08T18:00:00Z",
                "scheduled_end_time":"2026-05-08T20:00:00Z",
                "is_canceled":false
            })
        );
        assert_eq!(requests[2].1.method, "PATCH");
        assert_eq!(
            requests[2].1.url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7/exceptions/11"
        );
        // A cancelled occurrence names no time at all.
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[2].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"is_canceled":true})
        );
        assert_eq!(requests[3].1.method, "DELETE");
        assert_eq!(
            requests[3].1.url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7/exceptions/11"
        );
    }

    #[tokio::test]
    async fn a_half_specified_exception_never_reaches_the_transport() {
        let (client, fake) = client(vec![]);
        // A cancelled occurrence must not carry a time.
        assert!(matches!(
            client
                .create_guild_scheduled_event_exception(
                    5,
                    7,
                    Some("2026-05-08T18:00:00Z".into()),
                    None,
                    true,
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        // A moved occurrence must carry a start.
        assert!(matches!(
            client
                .create_guild_scheduled_event_exception(5, 7, None, None, false)
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        // An end before the start is not a window.
        assert!(matches!(
            client
                .create_guild_scheduled_event_exception(
                    5,
                    7,
                    Some("2026-05-08T18:00:00Z".into()),
                    Some("2026-05-08T17:00:00Z".into()),
                    false,
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        // Zero names no event.
        assert!(matches!(
            client
                .delete_guild_scheduled_event_exception(5, 0, 11)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn guild_scheduled_event_users_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(
            200,
            json!([{"id":"9","username":"ali","global_name":"Ali","avatar":"abc","bot":false}]),
            &[],
        )]);
        let users = client.guild_scheduled_event_users(5, 7).await.unwrap();
        assert_eq!(users.len(), 1);
        assert_eq!(users[0].id.0, 9);
        assert_eq!(users[0].username, "ali");
        assert_eq!(users[0].global_name.as_deref(), Some("Ali"));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7/users?limit=100&with_member=false"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn scheduled_event_validation_rejects_bad_input() {
        let (client, fake) = client(vec![]);
        let create = |guild: u64,
                      name: &str,
                      description: Option<&str>,
                      start: &str,
                      end: Option<&str>,
                      entity_type: u8,
                      channel: Option<u64>,
                      location: Option<&str>| {
            let client = &client;
            let name = name.to_string();
            let description = description.map(str::to_string);
            let start = start.to_string();
            let end = end.map(str::to_string);
            let location = location.map(str::to_string);
            async move {
                client
                    .create_guild_scheduled_event(
                        guild,
                        name,
                        description,
                        start,
                        end,
                        entity_type,
                        channel,
                        location,
                        None,
                        None,
                    )
                    .await
            }
        };
        let start = "2026-05-01T18:00:00Z";
        assert!(matches!(
            create(0, "Launch", None, start, None, 2, Some(3), None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            create(5, "Launch", None, start, None, 2, Some(0), None).await,
            Err(Error::InvalidId)
        ));
        for bad in [String::new(), "a".repeat(101), "bad\nname".into()] {
            assert!(
                matches!(
                    create(5, &bad, None, start, None, 2, Some(3), None).await,
                    Err(Error::InvalidName)
                ),
                "{bad:?} must be rejected"
            );
        }
        for bad in ["a".repeat(1001), "bad\u{7}blurb".into()] {
            assert!(
                matches!(
                    create(5, "Launch", Some(&bad), start, None, 2, Some(3), None).await,
                    Err(Error::InvalidName)
                ),
                "{bad:?} must be rejected"
            );
        }
        for bad in [0, 4] {
            assert!(matches!(
                create(5, "Launch", None, start, None, bad, Some(3), None).await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        for bad in [
            "",
            "2026-05-01",
            "2026-05-01 18:00:00",
            "2026-05-01T18:00:00.",
            "2026-05-01T18:00:00+0200",
            "2026-05-01T18:00:00Z ",
        ] {
            assert!(
                matches!(
                    create(5, "Launch", None, bad, None, 2, Some(3), None).await,
                    Err(Error::InvalidChannelSettings)
                ),
                "{bad:?} must be rejected"
            );
        }
        assert!(matches!(
            create(
                5,
                "Launch",
                None,
                start,
                Some("2026-05-01T17:00:00Z"),
                2,
                Some(3),
                None
            )
            .await,
            Err(Error::InvalidChannelSettings)
        ));
        for entity_type in [1, 2] {
            assert!(matches!(
                create(5, "Launch", None, start, None, entity_type, None, None).await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        assert!(matches!(
            create(5, "Launch", None, start, None, 3, Some(3), Some("The park")).await,
            Err(Error::InvalidChannelSettings)
        ));
        for location in [None, Some("")] {
            assert!(matches!(
                create(5, "Launch", None, start, None, 3, None, location).await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        assert!(matches!(
            client.guild_scheduled_events(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_scheduled_event(
                    0, 7, None, None, None, None, None, None, None, None, false, None,
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_scheduled_event(
                    5, 0, None, None, None, None, None, None, None, None, false, None,
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_scheduled_event(
                    5, 7, None, None, None, None, None, None, None, None, false, None,
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        for bad in [0, 5] {
            assert!(matches!(
                client
                    .modify_guild_scheduled_event(
                        5,
                        7,
                        None,
                        None,
                        None,
                        None,
                        Some(bad),
                        None,
                        None,
                        None,
                        false,
                        None,
                    )
                    .await,
                Err(Error::InvalidChannelSettings)
            ));
        }
        assert!(matches!(
            client
                .modify_guild_scheduled_event(
                    5,
                    7,
                    None,
                    None,
                    Some(start.into()),
                    Some("2026-05-01T17:00:00Z".into()),
                    None,
                    None,
                    None,
                    None,
                    false,
                    None,
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client
                .modify_guild_scheduled_event(
                    5,
                    7,
                    None,
                    None,
                    None,
                    None,
                    None,
                    Some(0),
                    None,
                    None,
                    false,
                    None,
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.delete_guild_scheduled_event(0, 7).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.delete_guild_scheduled_event(5, 0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.guild_scheduled_event_users(0, 7).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.guild_scheduled_event_users(5, 0).await,
            Err(Error::InvalidId)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    fn welcome_screen_payload() -> serde_json::Value {
        json!({
            "guild_id":"5",
            "description":"Start here",
            "welcome_channels":[
                {"channel_id":"3","description":"Read the rules","emoji_id":"4","emoji_name":"wave"},
                {"channel_id":"6","description":"Say hi"}
            ]
        })
    }

    fn welcome_channel(id: u64, description: &str) -> pc_model::WelcomeChannel {
        pc_model::WelcomeChannel {
            channel_id: pc_model::Snowflake(id),
            description: description.into(),
            emoji_id: None,
            emoji_name: None,
        }
    }

    #[tokio::test]
    async fn guild_welcome_screen_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(200, welcome_screen_payload(), &[])]);
        let screen = client.guild_welcome_screen(5).await.unwrap();
        assert_eq!(screen.guild_id, Some(pc_model::Snowflake(5)));
        assert_eq!(screen.description.as_deref(), Some("Start here"));
        assert_eq!(screen.welcome_channels.len(), 2);
        assert_eq!(
            screen.welcome_channels[0].channel_id,
            pc_model::Snowflake(3)
        );
        assert_eq!(
            screen.welcome_channels[0].emoji_id,
            Some(pc_model::Snowflake(4))
        );
        assert_eq!(
            screen.welcome_channels[0].emoji_name.as_deref(),
            Some("wave")
        );
        assert_eq!(screen.welcome_channels[1].emoji_id, None);
        assert_eq!(screen.welcome_channels[1].emoji_name, None);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/welcome-screen"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn modify_guild_welcome_screen_builds_the_expected_body() {
        let (client, fake) = client(vec![
            response(200, welcome_screen_payload(), &[]),
            response(200, welcome_screen_payload(), &[]),
            response(200, welcome_screen_payload(), &[]),
        ]);
        let channels = vec![
            pc_model::WelcomeChannel {
                channel_id: pc_model::Snowflake(3),
                description: "Read the rules".into(),
                emoji_id: Some(pc_model::Snowflake(4)),
                emoji_name: Some("wave".into()),
            },
            welcome_channel(6, "Say hi"),
        ];
        client
            .modify_guild_welcome_screen(
                5,
                Some("Start here\nand say hi".into()),
                channels.clone(),
                true,
            )
            .await
            .unwrap();
        // A disabled screen keeps its description and channels for a later re-enable.
        client
            .modify_guild_welcome_screen(5, Some("Start here\nand say hi".into()), channels, false)
            .await
            .unwrap();
        // Both length limits are inclusive.
        let longest = "a".repeat(140);
        client
            .modify_guild_welcome_screen(
                5,
                Some(longest.clone()),
                vec![welcome_channel(7, &"b".repeat(42))],
                false,
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        for (index, enabled) in [(0, true), (1, false)] {
            assert_eq!(requests[index].1.method, "PATCH");
            assert_eq!(
                requests[index].1.url,
                "https://discord.com/api/v9/guilds/5/welcome-screen"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(
                    requests[index].1.body.as_ref().unwrap()
                )
                .unwrap(),
                json!({
                    "description":"Start here\nand say hi",
                    "welcome_channels":[
                        {"channel_id":"3","description":"Read the rules","emoji_id":"4","emoji_name":"wave"},
                        {"channel_id":"6","description":"Say hi"}
                    ],
                    "enabled":enabled
                })
            );
        }
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[2].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "description":longest,
                "welcome_channels":[{"channel_id":"7","description":"b".repeat(42)}],
                "enabled":false
            })
        );
    }

    #[tokio::test]
    async fn welcome_screen_rejects_invalid_input_before_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.guild_welcome_screen(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_welcome_screen(0, None, vec![], true)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_welcome_screen(5, None, vec![welcome_channel(0, "Hi")], true)
                .await,
            Err(Error::InvalidId)
        ));
        for description in ["a".repeat(141), "bad\u{7}text".into()] {
            assert!(matches!(
                client
                    .modify_guild_welcome_screen(5, Some(description), vec![], true)
                    .await,
                Err(Error::InvalidName)
            ));
        }
        for description in ["b".repeat(43), "two\nlines".into()] {
            assert!(matches!(
                client
                    .modify_guild_welcome_screen(
                        5,
                        None,
                        vec![welcome_channel(3, &description)],
                        true
                    )
                    .await,
                Err(Error::InvalidName)
            ));
        }
        let six: Vec<_> = (1..=6).map(|id| welcome_channel(id, "Hi")).collect();
        assert!(matches!(
            client.modify_guild_welcome_screen(5, None, six, true).await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client
                .modify_guild_welcome_screen(
                    5,
                    None,
                    vec![welcome_channel(3, "One"), welcome_channel(3, "Two")],
                    true
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    fn application_command_payload() -> serde_json::Value {
        json!({
            "id":"7",
            "application_id":"5",
            "guild_id":"3",
            "name":"moderate",
            "description":"Moderate a member",
            "type":2,
            "options":[{
                "name":"target",
                "description":"Who to moderate",
                "type":6,
                "required":true,
                "options":[{
                    "name":"reason",
                    "description":"Why",
                    "type":3,
                    "choices":[{"name":"Spam","value":"spam"}]
                }]
            }],
            "integration_types":[0],
            "contexts":[0,1]
        })
    }

    /// One index entry: Discord sends each command as a JSON string, not an object.
    fn command_index_entry(
        id: &str,
        name: &str,
        kind: u8,
        guild: Option<&str>,
        contexts: &[u8],
        nsfw: bool,
    ) -> serde_json::Value {
        let mut command = json!({
            "id": id,
            "application_id": "5",
            "name": name,
            "description": "Does a thing",
            "type": kind,
            "contexts": contexts,
            "nsfw": nsfw,
        });
        if let Some(guild) = guild {
            command["guild_id"] = json!(guild);
        }
        json!(command.to_string())
    }

    #[tokio::test]
    async fn application_command_index_reads_a_guild_channel_in_one_request() {
        let (client, fake) = client(vec![response(
            200,
            json!({
                "applications": [{"id":"5","name":"Moderation"}],
                "application_commands": [
                    command_index_entry("1", "ban", 1, Some("3"), &[0], false),
                    command_index_entry("2", "userinfo", 2, None, &[0, 1], false),
                    command_index_entry("3", "nsfw-only", 1, None, &[0], true),
                    command_index_entry("4", "elsewhere", 1, Some("9"), &[0], false),
                    command_index_entry("5", "dm-only", 1, None, &[1], false),
                    command_index_entry("6", "global", 1, None, &[], false),
                ]
            }),
            &[],
        )]);
        let commands = client.application_command_index(11, Some(3)).await.unwrap();
        let names: Vec<&str> = commands.iter().map(|c| c.name.as_str()).collect();
        assert_eq!(names, vec!["ban", "global"]);
        assert_eq!(fake.requests.lock().unwrap()[0].1.method, "GET");
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/guilds/3/application-command-index"
        );
    }

    #[tokio::test]
    async fn application_command_index_reads_a_direct_message_by_channel() {
        let (client, fake) = client(vec![response(
            200,
            json!({
                "application_commands": [
                    command_index_entry("1", "guild-only", 1, None, &[0], false),
                    command_index_entry("2", "dm-ok", 1, None, &[1], false),
                ]
            }),
            &[],
        )]);
        let commands = client.application_command_index(11, None).await.unwrap();
        assert_eq!(commands.len(), 1);
        assert_eq!(commands[0].name, "dm-ok");
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/channels/11/application-command-index"
        );
    }

    #[tokio::test]
    async fn application_command_index_survives_a_malformed_entry() {
        let (client, _fake) = client(vec![response(
            200,
            json!({
                "application_commands": [
                    "not json at all",
                    command_index_entry("1", "fine", 1, None, &[], false),
                ]
            }),
            &[],
        )]);
        let commands = client.application_command_index(11, None).await.unwrap();
        assert_eq!(commands.len(), 1);
        assert_eq!(commands[0].name, "fine");
    }

    #[tokio::test]
    async fn application_command_index_rejects_bad_ids_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(client.application_command_index(0, None).await.is_err());
        assert!(client.application_command_index(11, Some(0)).await.is_err());
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn global_application_commands_use_expected_wire_contract() {
        let (client, fake) = client(vec![response(
            200,
            json!([application_command_payload()]),
            &[],
        )]);
        let commands = client.global_application_commands(5).await.unwrap();
        assert_eq!(commands.len(), 1);
        let command = &commands[0];
        assert_eq!(command.id, pc_model::Snowflake(7));
        assert_eq!(command.application_id, Some(pc_model::Snowflake(5)));
        assert_eq!(command.guild_id, Some(pc_model::Snowflake(3)));
        assert_eq!(command.name, "moderate");
        assert_eq!(command.description, "Moderate a member");
        assert_eq!(command.kind, 2);
        assert_eq!(command.integration_types, [0]);
        assert_eq!(command.contexts, [0, 1]);
        assert_eq!(command.options[0].kind, 6);
        assert!(command.options[0].required);
        assert_eq!(command.options[0].options[0].kind, 3);
        assert_eq!(
            command.options[0].options[0].choices[0].value,
            json!("spam")
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/applications/5/commands"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn guild_application_commands_use_expected_wire_contract() {
        let (client, fake) = client(vec![response(
            200,
            json!([application_command_payload()]),
            &[],
        )]);
        let commands = client.guild_application_commands(5, 3).await.unwrap();
        assert_eq!(commands.len(), 1);
        assert_eq!(commands[0].id, pc_model::Snowflake(7));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/applications/5/guilds/3/commands"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn invoke_application_command_builds_the_expected_body() {
        let (client, fake) = client(vec![
            response(200, json!({"type":4,"data":{"content":"done"}}), &[]),
            response(200, json!({"type":5}), &[]),
        ]);
        let body = client
            .invoke_application_command(5, Some(3), 10, 7, json!([{"name":"target","value":"9"}]))
            .await
            .unwrap();
        assert_eq!(body["type"], 4);
        assert_eq!(body["data"]["content"], "done");
        // A DM invocation omits `guild_id` rather than sending null.
        let ack = client
            .invoke_application_command(5, None, 10, 7, json!([]))
            .await
            .unwrap();
        assert_eq!(ack["type"], 5);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for request in requests.iter() {
            assert_eq!(request.1.method, "POST");
            assert_eq!(request.1.url, "https://discord.com/api/v9/interactions");
        }
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "type":2,
                "application_id":"5",
                "guild_id":"3",
                "channel_id":"10",
                "data":{"id":"7","type":1,"options":[{"name":"target","value":"9"}]}
            })
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "type":2,
                "application_id":"5",
                "channel_id":"10",
                "data":{"id":"7","type":1,"options":[]}
            })
        );
    }

    #[tokio::test]
    async fn autocomplete_builds_the_expected_body_and_reads_the_choices() {
        let (client, fake) = client(vec![response(
            200,
            json!({"type":8,"data":{"choices":[
                {"name":"alpha","value":"a"},
                {"name":"beta","value":2},
                {"name":"gamma","value":true}
            ]}}),
            &[],
        )]);
        let choices = client
            .autocomplete_application_command(
                5,
                Some(3),
                10,
                7,
                json!([{"name": "target", "value": "9"}]),
                "query",
                json!("al"),
            )
            .await
            .unwrap();
        assert_eq!(choices.len(), 3);
        assert_eq!(choices[0].name, "alpha");
        assert_eq!(choices[0].value, json!("a"));
        assert_eq!(choices[1].value, json!(2));
        assert_eq!(choices[2].value, json!(true));

        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(requests[0].1.url, "https://discord.com/api/v9/interactions");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "type":4,
                "application_id":"5",
                "guild_id":"3",
                "channel_id":"10",
                "data":{
                    "id":"7",
                    "type":1,
                    "options":[{"name":"target","value":"9"}],
                    "focused":{"name":"query","value":"al"}
                }
            })
        );
    }

    #[tokio::test]
    async fn autocomplete_omits_the_guild_and_tolerates_an_empty_answer() {
        let (client, fake) = client(vec![
            response(200, json!({"type":8,"data":{"choices":[]}}), &[]),
            response(200, json!({"type":8}), &[]),
        ]);
        let empty = client
            .autocomplete_application_command(5, None, 10, 7, json!([]), "query", json!(""))
            .await
            .unwrap();
        assert!(empty.is_empty());

        let missing = client
            .autocomplete_application_command(5, None, 10, 7, json!([]), "query", json!(""))
            .await
            .unwrap();
        assert!(
            missing.is_empty(),
            "a response without choices is not an error"
        );

        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body.get("guild_id"), None, "a DM omits guild_id");
        assert_eq!(body["type"], 4);
    }

    #[tokio::test]
    async fn autocomplete_rejections_never_reach_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .autocomplete_application_command(0, None, 10, 7, json!([]), "q", json!(""))
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .autocomplete_application_command(5, None, 0, 7, json!([]), "q", json!(""))
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .autocomplete_application_command(5, None, 10, 0, json!([]), "q", json!(""))
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .autocomplete_application_command(5, None, 10, 7, json!({}), "q", json!(""))
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client
                .autocomplete_application_command(5, None, 10, 7, json!([]), "", json!(""))
                .await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client
                .autocomplete_application_command(
                    5,
                    None,
                    10,
                    7,
                    json!([]),
                    &"x".repeat(101),
                    json!("")
                )
                .await,
            Err(Error::InvalidName)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn application_command_rejections_never_reach_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.global_application_commands(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.guild_application_commands(0, 3).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.guild_application_commands(5, 0).await,
            Err(Error::InvalidId)
        ));
        for (application, guild, channel, command) in [
            (0, None, 10, 7),
            (5, Some(0), 10, 7),
            (5, None, 0, 7),
            (5, None, 10, 0),
        ] {
            assert!(
                matches!(
                    client
                        .invoke_application_command(application, guild, channel, command, json!([]))
                        .await,
                    Err(Error::InvalidId)
                ),
                "{application}/{guild:?}/{channel}/{command} must be rejected"
            );
        }
        for bad in [json!({}), json!("x"), json!(null), json!(1)] {
            assert!(
                matches!(
                    client
                        .invoke_application_command(5, None, 10, 7, bad.clone())
                        .await,
                    Err(Error::InvalidChannelSettings)
                ),
                "{bad:?} must be rejected"
            );
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    fn guild_template_payload() -> serde_json::Value {
        json!({
            "code":"hgM48av5Q69A",
            "name":"Friends & Family",
            "description":"A cozy server",
            "usage_count":49605,
            "creator_id":"132837293881950208",
            "created_at":"2020-04-02T21:10:38+00:00",
            "source_guild_id":"197038834917228544",
            "is_dirty":false,
            "serialized_source_guild":{
                "name":"Friends & Family",
                "roles":[{"id":"1","name":"@everyone","permissions":"104324673"}],
                "channels":[{"id":"2","name":"general","type":0}]
            }
        })
    }

    #[tokio::test]
    async fn guild_template_uses_expected_route_and_projects_the_template() {
        let (client, fake) = client(vec![response(200, guild_template_payload(), &[])]);
        let template = client.guild_template("hgM48av5Q69A".into()).await.unwrap();
        assert_eq!(template.code, "hgM48av5Q69A");
        assert_eq!(template.name, "Friends & Family");
        assert_eq!(template.description.as_deref(), Some("A cozy server"));
        assert_eq!(template.usage_count, 49_605);
        assert_eq!(
            template.creator_id,
            pc_model::Snowflake(132_837_293_881_950_208)
        );
        assert_eq!(template.created_at, "2020-04-02T21:10:38+00:00");
        assert_eq!(
            template.source_guild_id,
            pc_model::Snowflake(197_038_834_917_228_544)
        );
        assert_eq!(template.is_dirty, Some(false));
        assert_eq!(
            template.roles,
            json!([{"id":"1","name":"@everyone","permissions":"104324673"}])
        );
        assert_eq!(
            template.channels,
            json!([{"id":"2","name":"general","type":0}])
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/templates/hgM48av5Q69A"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn guild_templates_uses_expected_route_and_projects_every_template() {
        let mut second = guild_template_payload();
        second["code"] = json!("second");
        second["name"] = json!("Second");
        second["description"] = json!(null);
        second["is_dirty"] = json!(true);
        second["serialized_source_guild"] = json!({"name":"Second"});
        let (client, fake) = client(vec![response(
            200,
            json!([guild_template_payload(), second]),
            &[],
        )]);
        let templates = client.guild_templates(5).await.unwrap();
        assert_eq!(templates.len(), 2);
        assert_eq!(templates[0].code, "hgM48av5Q69A");
        assert_eq!(templates[0].roles.as_array().unwrap().len(), 1);
        assert_eq!(templates[1].code, "second");
        assert_eq!(templates[1].description, None);
        assert_eq!(templates[1].is_dirty, Some(true));
        assert_eq!(templates[1].roles, json!([]));
        assert_eq!(templates[1].channels, json!([]));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/templates"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn create_guild_posts_the_blank_template_and_reads_the_new_id() {
        let (client, fake) = client(vec![
            response(201, json!({"id":"99","name":"New"}), &[]),
            response(201, json!({"id":100,"name":"Plain"}), &[]),
        ]);
        assert_eq!(
            client
                .create_guild("New", Some("data:image/png;base64,AAA"))
                .await
                .unwrap(),
            99
        );
        assert_eq!(client.create_guild("Plain", None).await.unwrap(), 100);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for (index, body) in [
            json!({"name":"New","icon":"data:image/png;base64,AAA",
                   "system_channel_id":null,"channels":[],
                   "guild_template_code":BLANK_GUILD_TEMPLATE}),
            json!({"name":"Plain","system_channel_id":null,"channels":[],
                   "guild_template_code":BLANK_GUILD_TEMPLATE}),
        ]
        .into_iter()
        .enumerate()
        {
            assert_eq!(requests[index].1.method, "POST");
            assert_eq!(requests[index].1.url, "https://discord.com/api/v9/guilds");
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(
                    requests[index].1.body.as_ref().unwrap()
                )
                .unwrap(),
                body
            );
        }
    }

    #[tokio::test]
    async fn create_guild_rejects_bad_input_before_the_transport() {
        let (client, fake) = client(vec![response(201, json!({"id":"99"}), &[])]);
        // The name is trimmed, and the ceiling is characters rather than bytes.
        let at_limit = "ą".repeat(100);
        assert_eq!(client.create_guild(&at_limit, None).await.unwrap(), 99);
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
        {
            let requests = fake.requests.lock().unwrap();
            let body: serde_json::Value =
                serde_json::from_slice(requests[0].1.body.as_ref().unwrap()).unwrap();
            assert_eq!(body["name"], json!(at_limit));
        }
        // A guild name is at least two characters, unlike a channel name.
        for name in ["", " ", "a", "  a  "] {
            assert!(matches!(
                client.create_guild(name, None).await,
                Err(Error::InvalidName)
            ));
        }
        assert!(matches!(
            client.create_guild(&"a".repeat(101), None).await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client.create_guild("bell\u{7}", None).await,
            Err(Error::InvalidName)
        ));
        assert!(matches!(
            client.create_guild("New", Some("not-an-image")).await,
            Err(Error::InvalidImage)
        ));
        // Nothing reached the transport for the eight refusals.
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn create_guild_rejects_a_body_without_a_usable_id() {
        let (client, _fake) = client(vec![
            response(201, json!({"name":"New"}), &[]),
            response(201, json!({"id":"0"}), &[]),
        ]);
        assert!(matches!(
            client.create_guild("New", None).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.create_guild("New", None).await,
            Err(Error::InvalidId)
        ));
    }

    #[tokio::test]
    async fn create_guild_from_template_posts_the_body_and_reads_the_new_id() {
        let (client, fake) = client(vec![
            response(201, json!({"id":"99","name":"New"}), &[]),
            response(201, json!({"id":100,"name":"Plain"}), &[]),
        ]);
        assert_eq!(
            client
                .create_guild_from_template(
                    "hgM48av5Q69A".into(),
                    "New".into(),
                    Some("data:image/png;base64,AAA".into())
                )
                .await
                .unwrap(),
            99
        );
        assert_eq!(
            client
                .create_guild_from_template("hgM48av5Q69A".into(), "Plain".into(), None)
                .await
                .unwrap(),
            100
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for (index, body) in [
            json!({"name":"New","icon":"data:image/png;base64,AAA"}),
            json!({"name":"Plain"}),
        ]
        .into_iter()
        .enumerate()
        {
            assert_eq!(requests[index].1.method, "POST");
            assert_eq!(
                requests[index].1.url,
                "https://discord.com/api/v9/guilds/templates/hgM48av5Q69A"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(
                    requests[index].1.body.as_ref().unwrap()
                )
                .unwrap(),
                body
            );
        }
    }

    #[tokio::test]
    async fn guild_template_rejects_bad_codes_before_the_transport() {
        let (client, fake) = client(vec![]);
        for code in [
            String::new(),
            "a".repeat(65),
            "bad code".into(),
            "bad/code".into(),
            "zły".into(),
        ] {
            assert!(
                matches!(
                    client.guild_template(code.clone()).await,
                    Err(Error::InvalidName)
                ),
                "{code:?} must be rejected"
            );
            assert!(
                matches!(
                    client
                        .create_guild_from_template(code.clone(), "New".into(), None)
                        .await,
                    Err(Error::InvalidName)
                ),
                "{code:?} must be rejected"
            );
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn guild_templates_rejects_a_zero_guild_before_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.guild_templates(0).await,
            Err(Error::InvalidId)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_guild_from_template_rejects_bad_input_before_the_transport() {
        let (client, fake) = client(vec![]);
        for name in [String::new(), "a".repeat(101), "bad\nname".into()] {
            assert!(
                matches!(
                    client
                        .create_guild_from_template("code".into(), name.clone(), None)
                        .await,
                    Err(Error::InvalidName)
                ),
                "{name:?} must be rejected"
            );
        }
        for icon in [
            String::new(),
            "not-a-data-uri".into(),
            "data:image/png;base64,AAA\u{7}".into(),
        ] {
            assert!(
                matches!(
                    client
                        .create_guild_from_template("code".into(), "New".into(), Some(icon.clone()))
                        .await,
                    Err(Error::InvalidImage)
                ),
                "{icon:?} must be rejected"
            );
        }
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn create_guild_from_template_rejects_a_body_without_a_usable_id() {
        let (client, fake) = client(vec![
            response(201, json!({"name":"New"}), &[]),
            response(201, json!({"id":"0"}), &[]),
            response(201, json!({"id":"not-a-number"}), &[]),
            response(201, json!({"id":null}), &[]),
        ]);
        for _ in 0..4 {
            assert!(matches!(
                client
                    .create_guild_from_template("code".into(), "New".into(), None)
                    .await,
                Err(Error::InvalidId)
            ));
        }
        assert_eq!(fake.requests.lock().unwrap().len(), 4);
    }

    fn onboarding_payload() -> serde_json::Value {
        json!({
            "guild_id":"5",
            "enabled":true,
            "default_channel_ids":["3","4"],
            "mode":1,
            "responses":["10"],
            "prompts":[{
                "id":"9",
                "title":"What brings you here?",
                "single_select":true,
                "required":true,
                "in_onboarding":true,
                "options":[
                    {
                        "id":"10",
                        "title":"Gaming",
                        "description":"Find a squad",
                        "channel_ids":["3"],
                        "role_ids":["7"],
                        "emoji_id":"8",
                        "emoji_name":"game"
                    },
                    {"id":"11","title":"Music","description":"Share tracks"}
                ]
            }]
        })
    }

    fn onboarding_option(
        id: u64,
        title: &str,
        description: Option<&str>,
    ) -> OnboardingPromptOption {
        OnboardingPromptOption {
            id: Some(pc_model::Snowflake(id)),
            title: title.into(),
            description: description.map(str::to_owned),
            channel_ids: vec![],
            role_ids: vec![],
            emoji_id: None,
            emoji_name: None,
        }
    }

    fn onboarding_prompt(title: &str, options: Vec<OnboardingPromptOption>) -> OnboardingPrompt {
        OnboardingPrompt {
            id: Some(pc_model::Snowflake(9)),
            title: title.into(),
            single_select: true,
            required: true,
            in_onboarding: true,
            options,
        }
    }

    #[tokio::test]
    async fn guild_onboarding_uses_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(200, onboarding_payload(), &[]),
            response(404, json!({"code":10004,"message":"Unknown Guild"}), &[]),
        ]);
        let onboarding = client.guild_onboarding(5).await.unwrap().unwrap();
        assert_eq!(onboarding.guild_id, pc_model::Snowflake(5));
        assert!(onboarding.enabled);
        assert_eq!(
            onboarding.default_channel_ids,
            vec![pc_model::Snowflake(3), pc_model::Snowflake(4)]
        );
        assert_eq!(onboarding.mode, 1);
        assert_eq!(onboarding.prompts.len(), 1);
        let prompt = &onboarding.prompts[0];
        assert_eq!(prompt.id, Some(pc_model::Snowflake(9)));
        assert_eq!(prompt.title, "What brings you here?");
        assert!(prompt.single_select);
        assert!(prompt.required);
        assert!(prompt.in_onboarding);
        assert_eq!(prompt.options.len(), 2);
        assert_eq!(prompt.options[0].title, "Gaming");
        assert_eq!(
            prompt.options[0].description.as_deref(),
            Some("Find a squad")
        );
        assert_eq!(prompt.options[0].channel_ids, vec![pc_model::Snowflake(3)]);
        assert_eq!(prompt.options[0].role_ids, vec![pc_model::Snowflake(7)]);
        assert_eq!(prompt.options[0].emoji_id, Some(pc_model::Snowflake(8)));
        assert_eq!(prompt.options[0].emoji_name.as_deref(), Some("game"));
        assert_eq!(prompt.options[1].channel_ids, vec![]);
        assert_eq!(prompt.options[1].emoji_id, None);
        // The member's earlier picks come back with the form, so a reopened sheet can show them.
        assert_eq!(onboarding.responses, vec![pc_model::Snowflake(10)]);
        // A guild without onboarding is the normal case, not a failure.
        assert!(client.guild_onboarding(5).await.unwrap().is_none());
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/onboarding"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn modify_guild_onboarding_builds_the_expected_body() {
        let (client, fake) = client(vec![response(200, onboarding_payload(), &[])]);
        let prompts = vec![onboarding_prompt(
            "What brings you here?",
            vec![
                OnboardingPromptOption {
                    id: Some(pc_model::Snowflake(10)),
                    title: "Gaming".into(),
                    description: Some("Find a squad".into()),
                    channel_ids: vec![pc_model::Snowflake(3)],
                    role_ids: vec![pc_model::Snowflake(7)],
                    emoji_id: Some(pc_model::Snowflake(8)),
                    emoji_name: Some("game".into()),
                },
                onboarding_option(11, "Music", Some("Share tracks")),
            ],
        )];
        let onboarding = client
            .modify_guild_onboarding(5, true, vec![3, 4], prompts, 1)
            .await
            .unwrap();
        assert_eq!(onboarding.guild_id, pc_model::Snowflake(5));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "PUT");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/onboarding"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "enabled":true,
                "default_channel_ids":["3","4"],
                "mode":1,
                "prompts":[{
                    "id":"9",
                    "title":"What brings you here?",
                    "single_select":true,
                    "required":true,
                    "in_onboarding":true,
                    "options":[
                        {
                            "id":"10",
                            "title":"Gaming",
                            "description":"Find a squad",
                            "channel_ids":["3"],
                            "role_ids":["7"],
                            "emoji_id":"8",
                            "emoji_name":"game"
                        },
                        {
                            "id":"11",
                            "title":"Music",
                            "description":"Share tracks",
                            "channel_ids":[],
                            "role_ids":[]
                        }
                    ]
                }]
            })
        );
    }

    #[tokio::test]
    async fn submit_guild_onboarding_reads_the_form_then_posts_the_answers() {
        let (client, fake) = client(vec![
            response(200, onboarding_payload(), &[]),
            response(204, json!(null), &[]),
        ]);
        client
            .submit_guild_onboarding(
                5,
                vec![OnboardingAnswer {
                    prompt_id: 9,
                    option_ids: vec![10],
                }],
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/onboarding"
        );
        assert_eq!(requests[1].1.method, "POST");
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/guilds/5/onboarding-responses"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["onboarding_responses"], json!(["10"]));
        // Every prompt and option the member was shown is stamped, not only the chosen one.
        let prompts_seen = body["onboarding_prompts_seen"].as_object().unwrap();
        assert_eq!(prompts_seen.len(), 1);
        let stamp = prompts_seen["9"].as_u64().unwrap();
        assert!(stamp > 0);
        let options_seen = body["onboarding_responses_seen"].as_object().unwrap();
        assert_eq!(options_seen.len(), 2);
        assert_eq!(options_seen["10"].as_u64(), Some(stamp));
        assert_eq!(options_seen["11"].as_u64(), Some(stamp));
    }

    #[tokio::test]
    async fn submit_guild_onboarding_ignores_an_answer_with_no_options() {
        let (client, fake) = client(vec![
            response(200, onboarding_payload(), &[]),
            response(204, json!(null), &[]),
        ]);
        client
            .submit_guild_onboarding(
                5,
                vec![
                    OnboardingAnswer {
                        prompt_id: 9,
                        option_ids: vec![11],
                    },
                    // A skipped optional prompt arrives as an empty answer and is dropped.
                    OnboardingAnswer {
                        prompt_id: 9,
                        option_ids: vec![],
                    },
                ],
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        let body: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["onboarding_responses"], json!(["11"]));
    }

    #[tokio::test]
    async fn submit_guild_onboarding_rejects_answers_the_form_does_not_offer() {
        let cases: Vec<(Vec<OnboardingAnswer>, Error)> = vec![
            (
                vec![OnboardingAnswer {
                    prompt_id: 99,
                    option_ids: vec![10],
                }],
                Error::InvalidId,
            ),
            (
                vec![OnboardingAnswer {
                    prompt_id: 9,
                    option_ids: vec![99],
                }],
                Error::InvalidId,
            ),
            (
                vec![OnboardingAnswer {
                    prompt_id: 9,
                    option_ids: vec![10, 11],
                }],
                Error::InvalidChannelSettings,
            ),
            (vec![], Error::InvalidChannelSettings),
            (
                vec![
                    OnboardingAnswer {
                        prompt_id: 9,
                        option_ids: vec![10],
                    },
                    OnboardingAnswer {
                        prompt_id: 9,
                        option_ids: vec![11],
                    },
                ],
                Error::InvalidChannelSettings,
            ),
            (
                vec![OnboardingAnswer {
                    prompt_id: 0,
                    option_ids: vec![10],
                }],
                Error::InvalidId,
            ),
        ];
        for (answers, expected) in cases {
            let (client, fake) = client(vec![response(200, onboarding_payload(), &[])]);
            let error = client
                .submit_guild_onboarding(5, answers)
                .await
                .unwrap_err();
            assert_eq!(error.to_string(), expected.to_string());
            // Only the form read reached the transport; nothing was posted.
            assert_eq!(fake.requests.lock().unwrap().len(), 1);
        }
    }

    #[tokio::test]
    async fn submit_guild_onboarding_refuses_a_guild_with_nothing_to_answer() {
        {
            let (client, fake) = client(vec![response(
                404,
                json!({"code":10004,"message":"Unknown Guild"}),
                &[],
            )]);
            assert_eq!(
                client
                    .submit_guild_onboarding(5, vec![])
                    .await
                    .unwrap_err()
                    .to_string(),
                Error::InvalidChannelSettings.to_string()
            );
            assert_eq!(fake.requests.lock().unwrap().len(), 1);
        }

        let mut disabled = onboarding_payload();
        disabled["enabled"] = json!(false);
        let (client, fake) = client(vec![response(200, disabled, &[])]);
        assert_eq!(
            client
                .submit_guild_onboarding(5, vec![])
                .await
                .unwrap_err()
                .to_string(),
            Error::InvalidChannelSettings.to_string()
        );
        assert_eq!(fake.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn guild_integrations_uses_expected_wire_contract() {
        let (client, fake) = client(vec![response(
            200,
            json!([
                {
                    "id":"7",
                    "name":"Twitch",
                    "type":"twitch",
                    "enabled":true,
                    "account":{"id":"8","name":"streamer"},
                    "syncing":true,
                    "role_connections":false
                },
                {"id":"9","name":"YouTube","type":"youtube"}
            ]),
            &[],
        )]);
        let integrations = client.guild_integrations(5).await.unwrap();
        assert_eq!(integrations.len(), 2);
        assert_eq!(integrations[0].id, pc_model::Snowflake(7));
        assert_eq!(integrations[0].name, "Twitch");
        assert_eq!(integrations[0].kind, "twitch");
        assert!(integrations[0].enabled);
        assert!(integrations[0].syncing);
        assert!(!integrations[0].role_connections);
        let account = integrations[0].account.as_ref().unwrap();
        assert_eq!(account.id, pc_model::Snowflake(8));
        assert_eq!(account.name, "streamer");
        // A field Discord omits reads as absent rather than failing the list.
        assert!(integrations[1].account.is_none());
        assert!(!integrations[1].enabled);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/integrations"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[test]
    fn iso_millis_reads_every_shape_discord_sends() {
        // 2026-05-01T18:00:00Z
        assert_eq!(iso_millis("2026-05-01T18:00:00Z"), Some(1_777_658_400_000));
        assert_eq!(
            iso_millis("2026-05-01T18:00:00.000000+00:00"),
            Some(1_777_658_400_000)
        );
        assert_eq!(
            iso_millis("2026-05-01T18:00:00.123Z"),
            Some(1_777_658_400_123)
        );
        assert_eq!(
            iso_millis("2026-05-01T18:00:00.1Z"),
            Some(1_777_658_400_100)
        );
        // A positive offset means the instant is earlier than the wall clock reads.
        assert_eq!(
            iso_millis("2026-05-01T20:00:00+02:00"),
            Some(1_777_658_400_000)
        );
        assert_eq!(
            iso_millis("2026-05-01T16:00:00-02:00"),
            Some(1_777_658_400_000)
        );
        assert_eq!(
            iso_millis("2026-05-01T20:00:00+0200"),
            Some(1_777_658_400_000)
        );
        // The epoch itself, so a zero is not mistaken for a failure.
        assert_eq!(iso_millis("1970-01-01T00:00:00Z"), Some(0));
        // A bare time carries no offset, so it is read as UTC rather than refused.
        assert_eq!(iso_millis("2026-05-01T18:00:00"), Some(1_777_658_400_000));
        for bad in [
            "",
            "2026-05-01",
            "2026-13-01T18:00:00Z",
            "2026-05-01T25:00:00Z",
            "2026-05-01T18:00:00.Z",
            "2026-05-01T18:00:00+2:00",
            "not-a-date-at-all!!",
        ] {
            assert_eq!(iso_millis(bad), None, "{bad} should not parse");
        }
    }

    #[tokio::test]
    async fn member_search_sends_every_filter_and_reads_the_cursor() {
        let mut rows = Vec::new();
        for index in 0..100u64 {
            rows.push(json!({
                "member": {
                    "roles": ["5"],
                    "joined_at": "2026-05-01T18:00:00.000000+00:00",
                    "user": {"id": (100 + index).to_string(), "username": "u"}
                }
            }));
        }
        let (client, fake) = client(vec![response(
            200,
            json!({
                "guild_id": "5",
                "members": rows,
                "page_result_count": 100,
                "total_result_count": 250
            }),
            &[],
        )]);
        let page = client
            .member_search(
                5,
                &MemberSearchQuery {
                    query: "maya".into(),
                    role_ids: vec![5, 6],
                    joined_after_ms: Some(1_700_000_000_000),
                    sort: 2,
                    after: Some(MemberSearchCursor {
                        user_id: 9,
                        joined_at_ms: 1_600_000_000_000,
                    }),
                },
            )
            .await
            .unwrap();
        assert_eq!(page.members.len(), 100);
        assert_eq!(page.total, 250);
        let next = page.next.expect("a full page has a cursor");
        assert_eq!(next.user_id, 199);
        assert_eq!(next.joined_at_ms, 1_777_658_400_000);
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/members-search"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "limit": 100,
                "sort": 2,
                "or_query": {"usernames": {"or_query": ["maya"]}},
                "and_query": {
                    "role_ids": {"and_query": ["5", "6"]},
                    "guild_joined_at": {"range": {"gte": 1_700_000_000_000i64}}
                },
                "after": {"user_id": "9", "guild_joined_at": 1_600_000_000_000i64}
            })
        );
    }

    #[tokio::test]
    async fn member_search_omits_absent_filters_and_stops_paging_on_a_short_page() {
        let (client, fake) = client(vec![response(
            200,
            json!({
                "guild_id": "5",
                "members": [{"member": {"user": {"id": "7", "username": "u"}}}],
                "page_result_count": 1,
                "total_result_count": 1
            }),
            &[],
        )]);
        let page = client
            .member_search(5, &MemberSearchQuery::default())
            .await
            .unwrap();
        assert_eq!(page.members.len(), 1);
        assert_eq!(page.total, 1);
        assert_eq!(page.next, None, "a short page is the last one");
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"limit": 100, "sort": 1})
        );
    }

    #[tokio::test]
    async fn member_search_rejects_bad_input_before_transport() {
        let (client, fake) = client(vec![]);
        let base = MemberSearchQuery::default();
        assert!(matches!(
            client.member_search(0, &base).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .member_search(
                    5,
                    &MemberSearchQuery {
                        sort: 0,
                        ..base.clone()
                    }
                )
                .await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client
                .member_search(
                    5,
                    &MemberSearchQuery {
                        sort: 5,
                        ..base.clone()
                    }
                )
                .await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client
                .member_search(
                    5,
                    &MemberSearchQuery {
                        role_ids: vec![5, 5],
                        ..base.clone()
                    }
                )
                .await,
            Err(Error::InvalidRolePositions)
        ));
        assert!(matches!(
            client
                .member_search(
                    5,
                    &MemberSearchQuery {
                        role_ids: vec![0],
                        ..base.clone()
                    }
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .member_search(
                    5,
                    &MemberSearchQuery {
                        joined_after_ms: Some(-1),
                        ..base.clone()
                    }
                )
                .await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client
                .member_search(
                    5,
                    &MemberSearchQuery {
                        after: Some(MemberSearchCursor {
                            user_id: 0,
                            joined_at_ms: 1
                        }),
                        ..base.clone()
                    }
                )
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .member_search(
                    5,
                    &MemberSearchQuery {
                        query: "x".repeat(101),
                        ..base.clone()
                    }
                )
                .await,
            Err(Error::InvalidLimit)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn deleting_an_integration_uses_the_guild_route_and_rejects_zero_ids() {
        let (client, fake) = client(vec![response(204, json!(null), &[])]);
        client.delete_guild_integration(5, 7).await.unwrap();
        assert_eq!(
            client
                .delete_guild_integration(0, 7)
                .await
                .unwrap_err()
                .to_string(),
            "invalid ID"
        );
        assert_eq!(
            client
                .delete_guild_integration(5, 0)
                .await
                .unwrap_err()
                .to_string(),
            "invalid ID"
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            requests.len(),
            1,
            "a rejected id never reaches the transport"
        );
        assert_eq!(requests[0].1.method, "DELETE");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/integrations/7"
        );
        assert_eq!(requests[0].1.body, None);
    }

    #[tokio::test]
    async fn guild_join_requests_use_expected_wire_contract() {
        let page = json!([
            {
                "id":"req_abc-1",
                "guild_id":"5",
                "user_id":"9",
                "created_at":"2026-05-01T18:00:00Z",
                "application_status":"SUBMITTED",
                "form_responses":[
                    {"field_type":"TERMS","label":"Rules","values":["I agree"]},
                    {"field_type":"TEXT_INPUT","label":"Why?","values":["To talk"]}
                ],
                "user":{"id":"9","username":"applicant","discriminator":"0"}
            },
            {"id":"req_2","application_status":"SUBMITTED"}
        ]);
        let (client, fake) = client(vec![response(200, page, &[])]);
        let requests = client
            .guild_join_requests(5, JoinRequestStatus::Submitted, None, None)
            .await
            .unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].id, "req_abc-1");
        assert_eq!(requests[0].guild_id, Some(pc_model::Snowflake(5)));
        assert_eq!(requests[0].user_id, Some(pc_model::Snowflake(9)));
        assert_eq!(
            requests[0].created_at.as_deref(),
            Some("2026-05-01T18:00:00Z")
        );
        assert_eq!(requests[0].application_status, "SUBMITTED");
        assert_eq!(requests[0].form_responses.len(), 2);
        assert_eq!(requests[0].form_responses[0].field_type, "TERMS");
        assert_eq!(requests[0].form_responses[0].label, "Rules");
        assert_eq!(requests[0].form_responses[0].values, ["I agree"]);
        assert_eq!(
            requests[0].user.as_ref().map(|user| user.id),
            Some(pc_model::Snowflake(9))
        );
        // A request with only an id and a status still parses.
        assert_eq!(requests[1].id, "req_2");
        assert_eq!(requests[1].user_id, None);
        assert!(requests[1].form_responses.is_empty());
        assert!(requests[1].user.is_none());
        let sent = fake.requests.lock().unwrap();
        assert_eq!(sent.len(), 1);
        assert_eq!(sent[0].1.method, "GET");
        assert_eq!(
            sent[0].1.url,
            "https://discord.com/api/v9/guilds/5/requests?status=SUBMITTED&limit=100"
        );
        assert_eq!(sent[0].1.body, None);
    }

    #[tokio::test]
    async fn guild_join_requests_page_forward_and_honour_the_limit() {
        let (client, fake) = client(vec![
            response(200, json!([]), &[]),
            response(200, json!([]), &[]),
        ]);
        client
            .guild_join_requests(5, JoinRequestStatus::Approved, Some(25), Some("req_9"))
            .await
            .unwrap();
        client
            .guild_join_requests(5, JoinRequestStatus::Rejected, Some(100), None)
            .await
            .unwrap();
        let sent = fake.requests.lock().unwrap();
        assert_eq!(
            sent[0].1.url,
            "https://discord.com/api/v9/guilds/5/requests?status=APPROVED&limit=25&after=req_9"
        );
        assert_eq!(
            sent[1].1.url,
            "https://discord.com/api/v9/guilds/5/requests?status=REJECTED&limit=100"
        );
    }

    #[tokio::test]
    async fn guild_join_request_actions_use_expected_wire_contract() {
        let updated = json!({"id":"req_1","application_status":"APPROVED","actioned_at":"2026-05-02T09:00:00Z"});
        let (client, fake) = client(vec![
            response(200, updated.clone(), &[]),
            response(200, updated, &[]),
            response(200, json!({"id":"req_1"}), &[]),
            response(204, json!(null), &[]),
        ]);
        let one = client.guild_join_request(5, "req_1").await.unwrap();
        assert_eq!(one.id, "req_1");
        let approved = client
            .action_guild_join_request(5, "req_1", JoinRequestAction::Approve)
            .await
            .unwrap();
        assert_eq!(approved.application_status, "APPROVED");
        assert_eq!(
            approved.actioned_at.as_deref(),
            Some("2026-05-02T09:00:00Z")
        );
        client
            .action_guild_join_request(5, "req_1", JoinRequestAction::Reject)
            .await
            .unwrap();
        client.delete_guild_join_request(5, "req_1").await.unwrap();
        let sent = fake.requests.lock().unwrap();
        assert_eq!(sent.len(), 4);
        assert_eq!(sent[0].1.method, "GET");
        assert_eq!(
            sent[0].1.url,
            "https://discord.com/api/v9/guilds/5/requests/req_1"
        );
        assert_eq!(sent[1].1.method, "PATCH");
        assert_eq!(
            sent[1].1.url,
            "https://discord.com/api/v9/guilds/5/requests/req_1"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(sent[1].1.body.as_ref().unwrap()).unwrap(),
            json!({"action":"APPROVED"})
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(sent[2].1.body.as_ref().unwrap()).unwrap(),
            json!({"action":"REJECTED"})
        );
        assert_eq!(sent[3].1.method, "DELETE");
        assert_eq!(sent[3].1.body, None);
    }

    #[tokio::test]
    async fn join_request_validation_never_reaches_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .guild_join_requests(0, JoinRequestStatus::Submitted, None, None)
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .guild_join_requests(5, JoinRequestStatus::Submitted, Some(0), None)
                .await,
            Err(Error::InvalidLimit)
        ));
        assert!(matches!(
            client
                .guild_join_requests(5, JoinRequestStatus::Submitted, Some(101), None)
                .await,
            Err(Error::InvalidLimit)
        ));
        // An id outside the URL-safe set is rejected rather than escaped into the path.
        for bad in ["", "req 1", "req/1", "req?1", "req#1", "req\n1"] {
            assert!(matches!(
                client.guild_join_request(5, bad).await,
                Err(Error::InvalidId)
            ));
            assert!(matches!(
                client
                    .action_guild_join_request(5, bad, JoinRequestAction::Approve)
                    .await,
                Err(Error::InvalidId)
            ));
            assert!(matches!(
                client.delete_guild_join_request(5, bad).await,
                Err(Error::InvalidId)
            ));
            assert!(matches!(
                client
                    .guild_join_requests(5, JoinRequestStatus::Submitted, None, Some(bad))
                    .await,
                Err(Error::InvalidId)
            ));
        }
        assert!(matches!(
            client.guild_join_request(5, &"a".repeat(65)).await,
            Err(Error::InvalidId)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn join_request_status_round_trips_through_its_wire_word() {
        for status in [
            JoinRequestStatus::Submitted,
            JoinRequestStatus::Approved,
            JoinRequestStatus::Rejected,
        ] {
            assert_eq!(JoinRequestStatus::parse(status.wire()), Some(status));
        }
        assert_eq!(JoinRequestStatus::parse("PENDING"), None);
        assert_eq!(JoinRequestAction::Approve.wire(), "APPROVED");
        assert_eq!(JoinRequestAction::Reject.wire(), "REJECTED");
    }

    #[tokio::test]
    async fn guild_vanity_url_uses_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(200, json!({"code":"panecord","uses":42}), &[]),
            response(200, json!({"code":"new-code","uses":0}), &[]),
            response(200, json!({"uses":0}), &[]),
        ]);
        let current = client.guild_vanity_url(5).await.unwrap();
        assert_eq!(current.code.as_deref(), Some("panecord"));
        assert_eq!(current.uses, 42);

        let changed = client.modify_guild_vanity_url(5, "new-code").await.unwrap();
        assert_eq!(changed.code.as_deref(), Some("new-code"));
        assert_eq!(changed.uses, 0);

        // A guild that has never claimed one reports no code rather than failing.
        let none = client.guild_vanity_url(5).await.unwrap();
        assert_eq!(none.code, None);
        assert_eq!(none.uses, 0);

        let sent = fake.requests.lock().unwrap();
        assert_eq!(sent.len(), 3);
        assert_eq!(sent[0].1.method, "GET");
        assert_eq!(
            sent[0].1.url,
            "https://discord.com/api/v9/guilds/5/vanity-url"
        );
        assert_eq!(sent[0].1.body, None);
        assert_eq!(sent[1].1.method, "PATCH");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(sent[1].1.body.as_ref().unwrap()).unwrap(),
            json!({"code":"new-code"})
        );
    }

    #[tokio::test]
    async fn vanity_code_validation_never_reaches_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.guild_vanity_url(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.modify_guild_vanity_url(0, "abc").await,
            Err(Error::InvalidId)
        ));
        // Too short, too long, uppercase, a space, a leading or trailing hyphen, a doubled
        // hyphen and a non-ASCII letter are all rejected.
        for bad in [
            "",
            "ab",
            &"a".repeat(33),
            "PaneCord",
            "pane cord",
            "-pane",
            "pane-",
            "pa--ne",
            "pane_cord",
            "pane.cord",
            "panećord",
        ] {
            assert!(
                matches!(
                    client.modify_guild_vanity_url(5, bad).await,
                    Err(Error::InvalidInviteCode)
                ),
                "{bad} should be rejected"
            );
        }
        // The shortest and longest legal codes pass validation and reach the transport.
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn onboarding_and_integration_validation_never_reaches_the_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.guild_onboarding(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client.guild_integrations(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .modify_guild_onboarding(0, true, vec![], vec![], 0)
                .await,
            Err(Error::InvalidId)
        ));
        // A prompt needs a title and at least one option.
        for prompt in [
            onboarding_prompt(
                "",
                vec![onboarding_option(10, "Gaming", Some("Find a squad"))],
            ),
            onboarding_prompt("What brings you here?", vec![]),
        ] {
            assert!(matches!(
                client
                    .modify_guild_onboarding(5, true, vec![], vec![prompt], 0)
                    .await,
                Err(Error::InvalidName) | Err(Error::InvalidChannelSettings)
            ));
        }
        // An option needs a title and a description.
        for option in [
            onboarding_option(10, "", Some("Find a squad")),
            onboarding_option(10, "Gaming", None),
            onboarding_option(10, "Gaming", Some("   ")),
        ] {
            assert!(matches!(
                client
                    .modify_guild_onboarding(
                        5,
                        true,
                        vec![],
                        vec![onboarding_prompt("Pick one", vec![option])],
                        0
                    )
                    .await,
                Err(Error::InvalidName)
            ));
        }
        // Both counts have ceilings.
        let too_many_prompts: Vec<_> = (0..=MAX_ONBOARDING_PROMPTS)
            .map(|index| {
                onboarding_prompt(
                    &format!("Prompt {index}"),
                    vec![onboarding_option(10, "Gaming", Some("Find a squad"))],
                )
            })
            .collect();
        assert!(matches!(
            client
                .modify_guild_onboarding(5, true, vec![], too_many_prompts, 0)
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        let too_many_options: Vec<_> = (0..=MAX_ONBOARDING_OPTIONS)
            .map(|index| onboarding_option(10 + index as u64, "Gaming", Some("Find a squad")))
            .collect();
        assert!(matches!(
            client
                .modify_guild_onboarding(
                    5,
                    true,
                    vec![],
                    vec![onboarding_prompt("Pick one", too_many_options)],
                    0
                )
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        // The default channel list has a ceiling and every id has to be usable.
        let too_many_channels: Vec<u64> =
            (1..=MAX_ONBOARDING_DEFAULT_CHANNELS as u64 + 1).collect();
        assert!(matches!(
            client
                .modify_guild_onboarding(5, true, too_many_channels, vec![], 0)
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(matches!(
            client
                .modify_guild_onboarding(5, true, vec![0], vec![], 0)
                .await,
            Err(Error::InvalidId)
        ));
        // 0 default, 1 advanced.
        assert!(matches!(
            client
                .modify_guild_onboarding(5, true, vec![], vec![], 2)
                .await,
            Err(Error::InvalidChannelSettings)
        ));
        assert!(
            fake.requests.lock().unwrap().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    #[tokio::test]
    async fn every_request_describes_the_client() {
        let (client, fake) = client(vec![response(
            200,
            serde_json::json!({"id":"1","username":"me"}),
            &[],
        )]);
        client.current_user().await.unwrap();
        let requests = fake.requests.lock().unwrap();
        let headers = &requests[0].1.headers;
        let header = |name: &str| {
            headers
                .iter()
                .find(|header| header.name == name)
                .map(|header| header.value.clone())
        };
        assert_eq!(
            header("User-Agent").as_deref(),
            Some(pc_identity::user_agent().as_str())
        );
        assert_eq!(
            header("X-Discord-Locale").as_deref(),
            Some(pc_identity::discord_locale())
        );
        assert_eq!(
            header("X-Discord-Timezone").as_deref(),
            Some(pc_identity::timezone())
        );
        assert!(header("sec-ch-ua").is_some());
        assert!(header("Origin").is_none(), "a read carries no Origin");
        let encoded = header("X-Super-Properties").expect("no super properties");
        use base64::Engine;
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(encoded)
            .expect("not base64");
        let properties: serde_json::Value = serde_json::from_slice(&decoded).expect("not json");
        assert_eq!(properties, client.identity().properties());
        assert_eq!(properties["browser"], "Discord Client");
    }

    #[tokio::test]
    async fn a_supplied_identity_replaces_the_machines_own() {
        let (client, fake) = client(vec![response(
            200,
            serde_json::json!({"id":"1","username":"me"}),
            &[],
        )]);
        let identity = pc_identity::Identity {
            os: "Linux",
            os_arch: "arm64",
            system_locale: "de-DE".into(),
            launch_id: "00000000-0000-4000-8000-000000000000".into(),
        };
        let client = client.with_identity(Arc::new(identity.clone()));
        client.current_user().await.unwrap();
        let requests = fake.requests.lock().unwrap();
        let encoded = requests[0]
            .1
            .headers
            .iter()
            .find(|header| header.name == "X-Super-Properties")
            .map(|header| header.value.clone())
            .expect("no super properties");
        use base64::Engine;
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(encoded)
            .expect("not base64");
        let properties: serde_json::Value = serde_json::from_slice(&decoded).expect("not json");
        assert_eq!(properties, identity.properties());
        assert_eq!(properties["client_version"], pc_identity::desktop_version());
        assert_eq!(properties["system_locale"], "de-DE");
        assert_eq!(
            properties["client_launch_id"],
            "00000000-0000-4000-8000-000000000000"
        );
    }

    #[tokio::test]
    async fn logging_out_describes_the_client_too() {
        let (client, fake) = client(vec![response(204, serde_json::json!({}), &[])]);
        client.logout().await;
        let requests = fake.requests.lock().unwrap();
        let names: Vec<&str> = requests[0]
            .1
            .headers
            .iter()
            .map(|header| header.name.as_str())
            .collect();
        assert!(names.contains(&"X-Super-Properties"), "{names:?}");
        assert!(names.contains(&"User-Agent"), "{names:?}");
    }

    fn context_header(request: &HttpRequest) -> Option<String> {
        request
            .headers
            .iter()
            .find(|header| header.name == "X-Context-Properties")
            .map(|header| header.value.clone())
    }

    fn decoded_location(header: &str) -> serde_json::Value {
        use base64::Engine;
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(header)
            .expect("not base64");
        serde_json::from_slice(&decoded).expect("not json")
    }

    #[tokio::test]
    async fn a_composed_message_says_it_came_from_the_composer() {
        let (client, fake) = client(vec![response(
            200,
            serde_json::json!({"id":"1","channel_id":"2","author":{"id":"3"},"timestamp":"2024-01-01T00:00:00+00:00","content":"hi"}),
            &[],
        )]);
        client
            .send_message(2, "hi".into(), "n".into(), None, false, false)
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        let header = context_header(&requests[0].1).expect("no context header");
        assert_eq!(
            decoded_location(&header),
            serde_json::json!({"location":"chat_input"})
        );
    }

    #[tokio::test]
    async fn a_forwarded_message_says_it_was_forwarded() {
        let (client, fake) = client(vec![response(
            200,
            serde_json::json!({"id":"1","channel_id":"2","author":{"id":"3"},"timestamp":"2024-01-01T00:00:00+00:00","content":""}),
            &[],
        )]);
        client
            .forward_message(2, 10, 20, None, "n".into())
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        let header = context_header(&requests[0].1).expect("no context header");
        assert_eq!(
            decoded_location(&header),
            serde_json::json!({"location":"forwarding"})
        );
    }

    #[tokio::test]
    async fn a_request_that_creates_no_message_carries_no_context() {
        let (client, fake) = client(vec![response(
            200,
            serde_json::json!({"id":"1","username":"me"}),
            &[],
        )]);
        client.current_user().await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(context_header(&requests[0].1), None);
    }
}
