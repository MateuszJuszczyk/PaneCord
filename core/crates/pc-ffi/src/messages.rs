//! Projection of wire messages (`pc_model::Message`) into the UI records sent over UniFFI:
//! CDN URLs, mention names, reply/forward previews, embed de-duplication, components tree.
use base64::{Engine, engine::general_purpose::STANDARD};
use pc_model::{
    Attachment, Component, Embed, EmbedMedia, Message, MessageType, StickerFormat, StickerItem,
    attachment_flags, message_flags, reference_kind,
};

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct MessageAuthor {
    pub id: u64,
    pub username: String,
    /// Guild nick, then global name, then username.
    pub display_name: String,
    pub avatar_url: Option<String>,
    pub bot: bool,
    /// The author's equipped display name style, so a message row paints the same name the
    /// member list and the profile card do. Absent when the author has none, or when the
    /// payload's colours were unusable.
    pub name_style: Option<crate::NameStyleView>,
    /// The author's equipped nameplate, so a message row draws the same backdrop the profile
    /// card does. Absent when the author has none, or when the artwork path was unusable.
    pub nameplate: Option<crate::NameplateView>,
    /// The author's server tag, drawn after the name in a message header.
    #[uniffi(default = None)]
    pub guild_tag: Option<crate::GuildTagView>,
    /// The equipped decoration on the message author, if Discord provided a valid preset.
    #[uniffi(default = None)]
    pub avatar_decoration: Option<crate::AvatarDecorationView>,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct AttachmentView {
    pub id: u64,
    pub filename: String,
    pub url: String,
    pub proxy_url: String,
    pub content_type: Option<String>,
    pub size: u64,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub description: Option<String>,
    pub flags: u64,
    pub is_spoiler: bool,
    pub is_animated: bool,
    pub duration_secs: Option<f64>,
    /// Decoded voice-message waveform (one byte per sample, 0–255).
    pub waveform: Vec<u8>,
    /// Base64 thumbhash, when Discord provides one.
    pub placeholder: Option<String>,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct EmbedMediaView {
    pub url: String,
    pub proxy_url: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub content_type: Option<String>,
    /// A moving picture, such as a GIF someone linked to.
    pub is_animated: bool,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct EmbedAuthorView {
    pub name: String,
    pub url: Option<String>,
    pub icon_url: Option<String>,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct EmbedFooterView {
    pub text: String,
    pub icon_url: Option<String>,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct EmbedFieldView {
    pub name: String,
    pub value: String,
    pub inline: bool,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct EmbedView {
    /// `rich`, `image`, `video`, `gifv`, `link`, `article`, … (informational only).
    pub kind: String,
    pub url: Option<String>,
    pub title: Option<String>,
    pub description: Option<String>,
    /// 0xRRGGBB.
    pub color: Option<u32>,
    pub timestamp_ms: Option<i64>,
    pub provider_name: Option<String>,
    pub provider_url: Option<String>,
    pub author: Option<EmbedAuthorView>,
    pub footer: Option<EmbedFooterView>,
    pub fields: Vec<EmbedFieldView>,
    pub thumbnail: Option<EmbedMediaView>,
    pub image: Option<EmbedMediaView>,
    pub video: Option<EmbedMediaView>,
    /// The audio file of an `audio` embed.
    pub audio: Option<EmbedMediaView>,
    /// All images of embeds sharing this embed's URL (≥ 2 means "show a grid").
    pub images: Vec<EmbedMediaView>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EmojiView {
    pub id: Option<u64>,
    pub name: String,
    pub animated: bool,
    pub url: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReactionView {
    pub emoji: EmojiView,
    pub count: u32,
    pub normal_count: u32,
    pub burst_count: u32,
    pub me: bool,
    pub me_burst: bool,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct StickerView {
    pub id: u64,
    pub name: String,
    /// None when the sticker has no description.
    pub description: Option<String>,
    /// Empty when the sticker has no tags.
    pub tags: String,
    /// 1 PNG, 2 APNG, 3 Lottie, 4 GIF.
    pub format: u8,
    /// None for unknown formats. A Lottie sticker is a JSON file.
    pub url: Option<String>,
}
/// One global sticker pack. Packs are not tied to a guild, so they are the only stickers a
/// direct message can send.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct StickerPackView {
    pub id: u64,
    pub name: String,
    /// None when the pack has no description.
    pub description: Option<String>,
    pub stickers: Vec<StickerView>,
}
/// One guild custom emoji for the picker.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildEmojiView {
    pub id: u64,
    pub name: String,
    pub animated: bool,
    /// False once the guild lost the boost level; the picker shows it disabled.
    pub available: bool,
    /// None when the emoji is unavailable.
    pub url: Option<String>,
    /// `<:name:id>` or `<a:name:id>`, the token that sends this emoji.
    pub token: String,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ReplyState {
    Present,
    Deleted,
    Unknown,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReplyView {
    pub message_id: Option<u64>,
    pub state: ReplyState,
    pub author_id: Option<u64>,
    pub author_name: Option<String>,
    pub author_avatar_url: Option<String>,
    /// Single-line plain text with mentions and emoji resolved.
    pub excerpt: String,
    pub has_media: bool,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ForwardView {
    pub poll_json: Option<String>,
    pub content: String,
    pub timestamp_ms: Option<i64>,
    pub edited: bool,
    pub attachments: Vec<AttachmentView>,
    pub embeds: Vec<EmbedView>,
    pub stickers: Vec<StickerView>,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MentionKind {
    User,
    Role,
    Channel,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MentionView {
    pub kind: MentionKind,
    pub id: u64,
    /// Name without the `@`/`#` prefix.
    pub name: String,
    pub color: Option<u32>,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ComponentMediaView {
    pub url: String,
    pub proxy_url: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub content_type: Option<String>,
    pub description: Option<String>,
    pub spoiler: bool,
}
/// One node of the components tree, flattened in pre-order (`parent` indexes this list).
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ComponentView {
    pub parent: Option<u32>,
    /// Discord component type (17 container, 10 text, 9 section, 11 thumbnail, 12 gallery,
    /// 13 file, 14 separator, 1 action row, 2 button).
    pub kind: u8,
    /// True for a section's accessory (thumbnail or button).
    pub accessory: bool,
    pub content: Option<String>,
    pub accent_color: Option<u32>,
    pub spoiler: bool,
    pub media: Vec<ComponentMediaView>,
    pub divider: bool,
    /// 1 small, 2 large.
    pub spacing: u8,
    pub label: Option<String>,
    pub url: Option<String>,
    pub style: u8,
    pub disabled: bool,
    /// For FILE components: index into the message's `attachments`.
    pub attachment_index: Option<u32>,
    /// The id a button press or a select pick posts back. Absent for a link button.
    pub custom_id: Option<String>,
    /// The text a select shows when nothing is picked.
    pub placeholder: Option<String>,
    /// How many options a select requires and allows.
    pub min_values: Option<u8>,
    pub max_values: Option<u8>,
    /// The choices a string select offers; empty for the guild-resolved kinds.
    pub options: Vec<SelectOptionView>,
    /// The emoji a button shows.
    pub emoji: Option<EmojiView>,
}
/// One choice of a string select.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SelectOptionView {
    pub label: String,
    pub value: String,
    pub description: Option<String>,
    pub emoji: Option<EmojiView>,
    pub default: bool,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct MessageView {
    pub poll_json: Option<String>,
    pub id: u64,
    pub channel_id: u64,
    pub guild_id: Option<u64>,
    pub interaction_application_id: Option<u64>,
    pub author: MessageAuthor,
    pub content: String,
    pub timestamp_ms: i64,
    pub edited_ms: Option<i64>,
    pub nonce: Option<String>,
    /// Discord message type (0 default, 7 join, 19 reply, …).
    pub kind: u8,
    pub flags: u64,
    /// Templated text for system messages (joins, pins, boosts, …).
    pub system_text: Option<String>,
    /// Recipient identified by a group membership event, independently of any text mentions.
    #[uniffi(default = None)]
    pub system_recipient: Option<MentionView>,
    /// The content is just the URL of its only image/gifv embed: show the media only.
    pub hide_content: bool,
    pub mentions_everyone: bool,
    pub mentions_me: bool,
    pub attachments: Vec<AttachmentView>,
    /// Empty when the message has SUPPRESS_EMBEDS. De-duplicated by URL.
    pub embeds: Vec<EmbedView>,
    pub reactions: Vec<ReactionView>,
    pub stickers: Vec<StickerView>,
    pub reply: Option<ReplyView>,
    pub forward: Option<ForwardView>,
    /// Server pin state when known.
    pub pinned: bool,
    /// The body is meant to be spoken. Discord's `/tts` command sets it.
    pub tts: bool,
    /// Names for every `<@id>`, `<@&id>` and `<#id>` in content, embeds and the forward.
    pub mentions: Vec<MentionView>,
    /// Every `<:name:id>` / `<a:name:id>` in content, embeds and the forward.
    pub custom_emoji: Vec<EmojiView>,
    pub components: Vec<ComponentView>,
}

pub(crate) fn timestamp_ms(value: &str) -> Option<i64> {
    time::OffsetDateTime::parse(value, &time::format_description::well_known::Rfc3339)
        .ok()
        .and_then(|d| i64::try_from(d.unix_timestamp_nanos() / 1_000_000).ok())
}
pub(crate) fn asset_hash(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 128
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || c == b'_')
}
pub(crate) fn avatar_url(id: u64, hash: Option<&str>) -> Option<String> {
    Some(match hash.filter(|v| asset_hash(v)) {
        Some(hash) => format!("https://cdn.discordapp.com/avatars/{id}/{hash}.webp?size=128"),
        None => format!(
            "https://cdn.discordapp.com/embed/avatars/{}.png",
            (id >> 22) % 6
        ),
    })
}
fn member_avatar_url(guild: u64, user: u64, hash: &str) -> Option<String> {
    asset_hash(hash).then(|| {
        format!(
            "https://cdn.discordapp.com/guilds/{guild}/users/{user}/avatars/{hash}.webp?size=128"
        )
    })
}
/// Emoji image; 96 px covers 48 pt jumbo emoji on Retina and is shared by all sizes.
pub(crate) fn emoji_url(id: u64, animated: bool) -> String {
    if animated {
        format!("https://cdn.discordapp.com/emojis/{id}.webp?size=96&animated=true")
    } else {
        format!("https://cdn.discordapp.com/emojis/{id}.webp?size=96")
    }
}
pub(crate) fn sticker_url(id: u64, format: StickerFormat) -> Option<String> {
    match format {
        StickerFormat::Png | StickerFormat::Apng => Some(format!(
            "https://cdn.discordapp.com/stickers/{id}.png?size=320"
        )),
        StickerFormat::Gif => Some(format!(
            "https://media.discordapp.net/stickers/{id}.gif?size=320"
        )),
        // Not a picture: a description of one, which the app draws itself.
        StickerFormat::Lottie => Some(format!("https://cdn.discordapp.com/stickers/{id}.json")),
        StickerFormat::Unknown(_) => None,
    }
}

/// Inline tokens Discord encodes in message text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Token {
    User(u64),
    Role(u64),
    Channel(u64),
    Emoji {
        name: String,
        id: u64,
        animated: bool,
    },
}
/// Finds `<@id>`, `<@!id>`, `<@&id>`, `<#id>`, `<:name:id>` and `<a:name:id>`, with byte ranges.
pub(crate) fn tokens(content: &str) -> Vec<(std::ops::Range<usize>, Token)> {
    let mut out = Vec::new();
    let bytes = content.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        let Some(len) = content[i + 1..].find('>').filter(|l| *l <= 100) else {
            i += 1;
            continue;
        };
        let inner = &content[i + 1..i + 1 + len];
        let id = |s: &str| {
            s.parse::<u64>()
                .ok()
                .filter(|_| !s.is_empty() && s.len() <= 20)
        };
        let token = if let Some(rest) = inner.strip_prefix("@&") {
            id(rest).map(Token::Role)
        } else if let Some(rest) = inner.strip_prefix('@') {
            id(rest.strip_prefix('!').unwrap_or(rest)).map(Token::User)
        } else if let Some(rest) = inner.strip_prefix('#') {
            id(rest).map(Token::Channel)
        } else {
            let (animated, rest) = match inner.strip_prefix("a:") {
                Some(rest) => (true, rest),
                None => (false, inner.strip_prefix(':').unwrap_or("\u{0}")),
            };
            rest.rsplit_once(':').and_then(|(name, raw)| {
                let valid = !name.is_empty()
                    && name.len() <= 32
                    && name.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_');
                valid.then_some(())?;
                id(raw).map(|id| Token::Emoji {
                    name: name.to_owned(),
                    id,
                    animated,
                })
            })
        };
        match token {
            Some(token) => {
                out.push((i..i + len + 2, token));
                i += len + 2;
            }
            None => i += 1,
        }
    }
    out
}

/// Context for resolving names. Reads shared stores without cloning them.
pub(crate) struct Projector<'a> {
    pub navigation: &'a pc_store::NavigationStore,
    pub account: &'a pc_account::AccountState,
}
impl Projector<'_> {
    fn self_id(&self) -> Option<u64> {
        self.navigation.user_id()
    }
    fn mentions_recipient(&self, message: &Message) -> bool {
        let Some(me) = self.self_id() else {
            return false;
        };
        if me == message.author.id.0 {
            return false;
        }
        if message.mention_everyone || message.mentions.iter().any(|user| user.id.0 == me) {
            return true;
        }
        if message.mention_roles.is_empty() {
            return false;
        }
        let channel = message.channel_id.0.to_string();
        // REST history can omit guild_id. Only use membership for a known guild.
        let guild = message
            .guild_id
            .map(|id| id.0.to_string())
            .or_else(|| self.account.channel_guild(&channel));
        guild.is_some_and(|guild| {
            self.account.with_guild_notifications(
                &guild,
                &channel,
                Some(&me.to_string()),
                |context| {
                    context.mentions_recipient_role(message.mention_roles.iter().map(|role| role.0))
                },
            )
        })
    }
    fn user_name(&self, id: u64, mentions: &[pc_model::User]) -> Option<String> {
        if let Some(user) = mentions.iter().find(|u| u.id.0 == id) {
            return Some(
                user.member
                    .as_ref()
                    .and_then(|m| m.nick.clone())
                    .or_else(|| user.global_name.clone())
                    .unwrap_or_else(|| user.username.clone()),
            );
        }
        let user = self.account.user(&id.to_string())?;
        user.display_name.or(user.username)
    }
    fn mention(&self, token: &Token, mentions: &[pc_model::User]) -> Option<MentionView> {
        Some(match token {
            Token::User(id) => MentionView {
                kind: MentionKind::User,
                id: *id,
                name: self
                    .user_name(*id, mentions)
                    .unwrap_or_else(|| "unknown-user".into()),
                color: None,
            },
            Token::Role(id) => {
                let role = self.navigation.role(*id);
                MentionView {
                    kind: MentionKind::Role,
                    id: *id,
                    name: role
                        .as_ref()
                        .map_or_else(|| "unknown-role".into(), |r| r.name.clone()),
                    color: role.map(|r| r.color & 0xFF_FFFF).filter(|c| *c != 0),
                }
            }
            Token::Channel(id) => MentionView {
                kind: MentionKind::Channel,
                id: *id,
                name: self
                    .navigation
                    .channel_name(*id)
                    .unwrap_or_else(|| "unknown".into()),
                color: None,
            },
            Token::Emoji { .. } => return None,
        })
    }
    /// Single-line plain text for previews.
    fn plain(&self, content: &str, mentions: &[pc_model::User]) -> String {
        let mut out = String::with_capacity(content.len());
        let mut last = 0;
        for (range, token) in tokens(content) {
            out.push_str(&content[last..range.start]);
            match &token {
                Token::Emoji { name, .. } => {
                    out.push(':');
                    out.push_str(name);
                    out.push(':');
                }
                other => {
                    if let Some(m) = self.mention(other, mentions) {
                        out.push(if m.kind == MentionKind::Channel {
                            '#'
                        } else {
                            '@'
                        });
                        out.push_str(&m.name);
                    }
                }
            }
            last = range.end;
        }
        out.push_str(&content[last..]);
        let line = out.split_whitespace().collect::<Vec<_>>().join(" ");
        match line.char_indices().nth(200) {
            Some((cut, _)) => format!("{}…", &line[..cut]),
            None => line,
        }
    }
    fn author(&self, message: &Message) -> MessageAuthor {
        let user = &message.author;
        let member = message.member.as_ref().or(user.member.as_ref());
        let avatar = member
            .and_then(|m| m.avatar.as_deref())
            .zip(message.guild_id)
            .and_then(|(hash, guild)| member_avatar_url(guild.0, user.id.0, hash))
            .or_else(|| avatar_url(user.id.0, user.avatar.as_deref()));
        MessageAuthor {
            id: user.id.0,
            username: user.username.clone(),
            display_name: member
                .and_then(|m| m.nick.clone())
                .or_else(|| user.global_name.clone())
                .unwrap_or_else(|| user.username.clone()),
            avatar_url: avatar,
            bot: user.bot,
            name_style: user
                .display_name_styles
                .as_ref()
                .and_then(crate::wire_name_style),
            guild_tag: crate::wire_guild_tag(user),
            nameplate: user
                .collectibles
                .as_ref()
                .and_then(|collectibles| collectibles.nameplate.as_ref())
                .and_then(crate::wire_nameplate),
            avatar_decoration: user.avatar_decoration_data.as_ref().and_then(|decoration| {
                crate::project_decoration(&pc_account::AvatarDecoration {
                    asset: decoration.asset.clone(),
                    sku: decoration
                        .sku_id
                        .map(|sku| sku.0.to_string())
                        .unwrap_or_default(),
                    expires_at: decoration.expires_at,
                })
            }),
        }
    }

    pub fn project(&self, message: &Message) -> MessageView {
        let author = self.author(message);
        let attachments: Vec<AttachmentView> = message.attachments.iter().map(attachment).collect();
        let embeds = if message.has_flag(message_flags::SUPPRESS_EMBEDS) {
            vec![]
        } else {
            project_embeds(&message.embeds)
        };
        let hide_content = attachments.is_empty()
            && embeds.len() == 1
            && matches!(embeds[0].kind.as_str(), "image" | "gifv")
            && embeds[0].url.as_deref() == Some(message.content.trim())
            && !message.content.trim().is_empty();
        let reference = message.message_reference.as_ref();
        let forward = reference
            .filter(|r| r.kind == reference_kind::FORWARD)
            .and_then(|_| message.message_snapshots.first())
            .map(|s| {
                let s = &s.message;
                ForwardView {
                    poll_json: s.poll.as_ref().and_then(|p| serde_json::to_string(p).ok()),
                    content: s.content.clone(),
                    timestamp_ms: s.timestamp.as_deref().and_then(timestamp_ms),
                    edited: s.edited_timestamp.is_some(),
                    attachments: s.attachments.iter().map(attachment).collect(),
                    embeds: if s.flags & message_flags::SUPPRESS_EMBEDS != 0 {
                        vec![]
                    } else {
                        project_embeds(&s.embeds)
                    },
                    stickers: s.sticker_items.iter().map(sticker).collect(),
                }
            });
        let reply = reference
            .filter(|r| r.kind == reference_kind::DEFAULT)
            .filter(|_| message.kind == MessageType::Reply || message.referenced_message.is_some())
            .map(|r| self.reply(r.message_id.map(|id| id.0), &message.referenced_message));

        // Collect every token from the texts the UI renders with the mention table.
        let mut texts: Vec<&str> = vec![&message.content];
        for e in &message.embeds {
            texts.extend(e.description.as_deref());
            texts.extend(e.title.as_deref());
            texts.extend(e.fields.iter().map(|f| f.value.as_str()));
        }
        if let Some(s) = message.message_snapshots.first() {
            texts.push(&s.message.content);
        }
        let mut components_text = Vec::new();
        collect_component_text(&message.components, &mut components_text);
        texts.extend(components_text.iter().map(String::as_str));
        let mut mention_users = message.mentions.clone();
        if let Some(s) = message.message_snapshots.first() {
            mention_users.extend(s.message.mentions.iter().cloned());
        }
        let mut mentions: Vec<MentionView> = Vec::new();
        let mut custom_emoji: Vec<EmojiView> = Vec::new();
        for text in texts {
            for (_, token) in tokens(text) {
                match token {
                    Token::Emoji { name, id, animated } => {
                        if !custom_emoji.iter().any(|e| e.id == Some(id)) {
                            custom_emoji.push(EmojiView {
                                id: Some(id),
                                name,
                                animated,
                                url: Some(emoji_url(id, animated)),
                            });
                        }
                    }
                    other => {
                        if let Some(m) = self.mention(&other, &mention_users)
                            && !mentions.iter().any(|x| x.kind == m.kind && x.id == m.id)
                        {
                            mentions.push(m);
                        }
                    }
                }
            }
        }
        let mentions_me = self.mentions_recipient(message);
        let mut components = Vec::new();
        flatten_components(
            &message.components,
            None,
            false,
            &message.attachments,
            &mut components,
        );
        MessageView {
            poll_json: message
                .poll
                .as_ref()
                .and_then(|p| serde_json::to_string(p).ok()),
            id: message.id.0,
            channel_id: message.channel_id.0,
            guild_id: message.guild_id.map(|g| g.0),
            interaction_application_id: message
                .application_id
                .or_else(|| message.webhook_id.is_none().then_some(message.author.id))
                .map(|id| id.0)
                .filter(|id| *id != 0),
            system_text: system_text(message, &author.display_name, self),
            system_recipient: match message.kind {
                MessageType::RecipientAdd | MessageType::RecipientRemove => {
                    message.mentions.first().map(|user| MentionView {
                        kind: MentionKind::User,
                        id: user.id.0,
                        name: self
                            .user_name(user.id.0, &message.mentions)
                            .unwrap_or_default(),
                        color: None,
                    })
                }
                _ => None,
            },
            author,
            content: message.content.clone(),
            timestamp_ms: timestamp_ms(&message.timestamp)
                .unwrap_or(message.id.timestamp_ms() as i64),
            edited_ms: message.edited_timestamp.as_deref().and_then(timestamp_ms),
            nonce: message.nonce.as_ref().and_then(|v| match v {
                serde_json::Value::String(s) => Some(s.clone()),
                serde_json::Value::Number(n) => Some(n.to_string()),
                _ => None,
            }),
            kind: message.kind.into(),
            flags: message.flags,
            hide_content,
            mentions_everyone: message.mention_everyone,
            mentions_me,
            attachments,
            embeds,
            reactions: message
                .reactions
                .iter()
                .map(|r| {
                    let details = r.details();
                    ReactionView {
                        emoji: EmojiView {
                            id: r.emoji.id.map(|id| id.0),
                            name: r.emoji.name.clone().unwrap_or_default(),
                            animated: r.emoji.animated,
                            url: r.emoji.id.map(|id| emoji_url(id.0, r.emoji.animated)),
                        },
                        count: u32::try_from(r.count).unwrap_or(u32::MAX),
                        normal_count: u32::try_from(details.normal).unwrap_or(u32::MAX),
                        burst_count: u32::try_from(details.burst).unwrap_or(u32::MAX),
                        me: r.me,
                        me_burst: r.me_burst,
                    }
                })
                .collect(),
            stickers: message.sticker_items.iter().map(sticker).collect(),
            reply,
            forward,
            pinned: message.pinned,
            tts: message.tts,
            mentions,
            custom_emoji,
            components,
        }
    }
    fn reply(&self, id: Option<u64>, referenced: &Option<Option<Box<Message>>>) -> ReplyView {
        match referenced {
            Some(Some(m)) => {
                let author = self.author(m);
                let excerpt = self.plain(&m.content, &m.mentions);
                ReplyView {
                    message_id: Some(m.id.0),
                    state: ReplyState::Present,
                    author_id: Some(author.id),
                    author_name: Some(author.display_name),
                    author_avatar_url: author.avatar_url,
                    has_media: !m.attachments.is_empty()
                        || !m.embeds.is_empty()
                        || !m.sticker_items.is_empty(),
                    excerpt,
                }
            }
            Some(None) => ReplyView {
                message_id: id,
                state: ReplyState::Deleted,
                author_id: None,
                author_name: None,
                author_avatar_url: None,
                excerpt: String::new(),
                has_media: false,
            },
            None => ReplyView {
                message_id: id,
                state: ReplyState::Unknown,
                author_id: None,
                author_name: None,
                author_avatar_url: None,
                excerpt: String::new(),
                has_media: false,
            },
        }
    }
}

fn dimension(v: Option<u64>) -> Option<u32> {
    v.and_then(|v| u32::try_from(v).ok()).filter(|v| *v > 0)
}
fn attachment(a: &Attachment) -> AttachmentView {
    let content_type = a.content_type.clone();
    AttachmentView {
        id: a.id.0,
        filename: a.filename.clone(),
        url: a.url.clone(),
        proxy_url: a.proxy_url.clone(),
        is_animated: a.has_flag(attachment_flags::IS_ANIMATED)
            || content_type.as_deref() == Some("image/gif")
            || (content_type.is_none() && is_gif_link(&a.filename)),
        content_type,
        size: a.size,
        width: dimension(a.width),
        height: dimension(a.height),
        description: a.description.clone(),
        flags: a.flags.unwrap_or(0),
        is_spoiler: a.is_spoiler(),
        duration_secs: a.duration_secs.filter(|d| d.is_finite() && *d >= 0.0),
        waveform: a
            .waveform
            .as_deref()
            .and_then(|w| STANDARD.decode(w).ok())
            .unwrap_or_default(),
        placeholder: a.placeholder.clone(),
    }
}
fn sticker(s: &StickerItem) -> StickerView {
    StickerView {
        id: s.id.0,
        name: s.name.clone(),
        description: None,
        tags: String::new(),
        format: s.format_type.into(),
        url: sticker_url(s.id.0, s.format_type),
    }
}
pub(crate) fn guild_emoji(e: &pc_model::GuildEmoji) -> GuildEmojiView {
    GuildEmojiView {
        id: e.id.0,
        name: e.name.clone(),
        animated: e.animated,
        available: e.available,
        url: e.available.then(|| emoji_url(e.id.0, e.animated)),
        token: e.token(),
    }
}
pub(crate) fn guild_sticker(s: &pc_model::Sticker) -> StickerView {
    StickerView {
        id: s.id.0,
        name: s.name.clone(),
        description: s.description.clone().filter(|d| !d.is_empty()),
        tags: s.tags.clone(),
        format: s.format_type.into(),
        url: sticker_url(s.id.0, s.format_type),
    }
}
pub(crate) fn sticker_pack(p: &pc_model::StickerPack) -> StickerPackView {
    StickerPackView {
        id: p.id.0,
        name: p.name.clone(),
        description: p.description.clone().filter(|d| !d.is_empty()),
        stickers: p.stickers.iter().map(guild_sticker).collect(),
    }
}
fn media(m: &EmbedMedia) -> Option<EmbedMediaView> {
    (!m.url.is_empty() || m.proxy_url.is_some()).then(|| EmbedMediaView {
        url: m.url.clone(),
        proxy_url: m.proxy_url.clone(),
        width: dimension(m.width),
        height: dimension(m.height),
        content_type: m.content_type.clone(),
        is_animated: m.flags.unwrap_or(0) & attachment_flags::IS_ANIMATED != 0
            || m.content_type.as_deref() == Some("image/gif")
            || is_gif_link(&m.url),
    })
}
/// Older attachments and embeds carry neither a content type nor flags, so the file name has to tell.
fn is_gif_link(url: &str) -> bool {
    let path = url.split(['?', '#']).next().unwrap_or(url);
    path.len() > 4
        && path.is_char_boundary(path.len() - 4)
        && path[path.len() - 4..].eq_ignore_ascii_case(".gif")
}
fn non_empty(v: &Option<String>) -> Option<String> {
    v.clone().filter(|s| !s.trim().is_empty())
}
/// Embeds sharing a URL are merged into the first one; their images form its grid.
fn project_embeds(source: &[Embed]) -> Vec<EmbedView> {
    let mut out: Vec<EmbedView> = Vec::new();
    for e in source {
        let image = e.image.as_ref().and_then(media);
        if let Some(url) = e.url.as_deref()
            && let Some(first) = out.iter_mut().find(|x| x.url.as_deref() == Some(url))
        {
            first.images.extend(image);
            continue;
        }
        out.push(EmbedView {
            kind: e.kind.clone().unwrap_or_else(|| "rich".into()),
            url: non_empty(&e.url),
            title: non_empty(&e.title),
            description: non_empty(&e.description),
            color: e.color.map(|c| (c & 0xFF_FFFF) as u32),
            timestamp_ms: e.timestamp.as_deref().and_then(timestamp_ms),
            provider_name: e.provider.as_ref().and_then(|p| non_empty(&p.name)),
            provider_url: e.provider.as_ref().and_then(|p| non_empty(&p.url)),
            author: e
                .author
                .as_ref()
                .filter(|a| !a.name.is_empty())
                .map(|a| EmbedAuthorView {
                    name: a.name.clone(),
                    url: non_empty(&a.url),
                    icon_url: non_empty(&a.proxy_icon_url).or_else(|| non_empty(&a.icon_url)),
                }),
            footer: e
                .footer
                .as_ref()
                .filter(|f| !f.text.is_empty())
                .map(|f| EmbedFooterView {
                    text: f.text.clone(),
                    icon_url: non_empty(&f.proxy_icon_url).or_else(|| non_empty(&f.icon_url)),
                }),
            fields: e
                .fields
                .iter()
                .take(25)
                .map(|f| EmbedFieldView {
                    name: f.name.clone(),
                    value: f.value.clone(),
                    inline: f.inline,
                })
                .collect(),
            thumbnail: e.thumbnail.as_ref().and_then(media),
            images: image.iter().cloned().collect(),
            image,
            video: e.video.as_ref().and_then(media),
            audio: e.audio.as_ref().and_then(media),
        });
    }
    out
}
fn collect_component_text(components: &[Component], out: &mut Vec<String>) {
    for c in components {
        out.extend(c.content.clone());
        collect_component_text(&c.components, out);
        if let Some(a) = &c.accessory {
            collect_component_text(std::slice::from_ref(a), out);
        }
    }
}
fn component_media(
    m: &pc_model::UnfurledMedia,
    description: Option<String>,
    spoiler: bool,
) -> ComponentMediaView {
    ComponentMediaView {
        url: m.url.clone(),
        proxy_url: m.proxy_url.clone(),
        width: dimension(m.width),
        height: dimension(m.height),
        content_type: m.content_type.clone(),
        description,
        spoiler,
    }
}
fn emoji_view(emoji: &pc_model::Emoji) -> EmojiView {
    EmojiView {
        id: emoji.id.map(|id| id.0),
        name: emoji.name.clone().unwrap_or_default(),
        animated: emoji.animated,
        url: emoji
            .id
            .map(|id| emoji_url(id.0, emoji.animated))
            .filter(|_| emoji.name.is_some()),
    }
}
fn select_option(option: &pc_model::SelectOption) -> SelectOptionView {
    SelectOptionView {
        label: option.label.clone(),
        value: option.value.clone(),
        description: option.description.clone().filter(|text| !text.is_empty()),
        emoji: option.emoji.as_ref().map(emoji_view),
        default: option.default,
    }
}
fn flatten_components(
    components: &[Component],
    parent: Option<u32>,
    accessory: bool,
    attachments: &[Attachment],
    out: &mut Vec<ComponentView>,
) {
    for c in components {
        if out.len() >= 256 {
            return;
        }
        let index = u32::try_from(out.len()).unwrap_or(u32::MAX);
        let mut media = Vec::new();
        if let Some(m) = &c.media {
            media.push(component_media(m, c.description.clone(), c.spoiler));
        }
        for item in &c.items {
            media.push(component_media(
                &item.media,
                item.description.clone(),
                item.spoiler,
            ));
        }
        let attachment_index = c.file.as_ref().and_then(|f| {
            let name = f.url.strip_prefix("attachment://")?;
            attachments
                .iter()
                .position(|a| a.filename == name)
                .and_then(|i| u32::try_from(i).ok())
        });
        out.push(ComponentView {
            parent,
            kind: c.kind,
            accessory,
            content: c.content.clone(),
            accent_color: c.accent_color.map(|c| (c & 0xFF_FFFF) as u32),
            spoiler: c.spoiler,
            media,
            divider: c.divider.unwrap_or(true),
            spacing: c.spacing.unwrap_or(1),
            label: c.label.clone(),
            url: c.url.clone(),
            style: c.style.unwrap_or(0),
            disabled: c.disabled,
            attachment_index,
            custom_id: c.custom_id.clone().filter(|id| !id.is_empty()),
            placeholder: c.placeholder.clone().filter(|text| !text.is_empty()),
            min_values: c.min_values,
            max_values: c.max_values,
            options: c.options.iter().map(select_option).collect(),
            emoji: c.emoji.as_ref().map(emoji_view),
        });
        flatten_components(&c.components, Some(index), false, attachments, out);
        if let Some(a) = &c.accessory {
            flatten_components(std::slice::from_ref(a), Some(index), true, attachments, out);
        }
    }
}

/// The official client's 13 join messages, picked by `timestamp_ms % 13`.
const JOIN_MESSAGES: [&str; 13] = [
    "{} joined the party.",
    "{} is here.",
    "Welcome, {}. We hope you brought pizza.",
    "A wild {} appeared.",
    "{} just landed.",
    "{} just slid into the server.",
    "{} just showed up!",
    "Welcome {}. Say hi!",
    "{} hopped into the server.",
    "Everyone welcome {}!",
    "Glad you're here, {}.",
    "Good to see you, {}.",
    "Yay you made it, {}!",
];
fn system_text(message: &Message, author: &str, p: &Projector<'_>) -> Option<String> {
    let target = || {
        message
            .mentions
            .first()
            .and_then(|u| p.user_name(u.id.0, &message.mentions))
            .unwrap_or_else(|| "someone".into())
    };
    Some(match message.kind {
        MessageType::RecipientAdd => format!("{author} added {} to the group.", target()),
        MessageType::RecipientRemove => {
            if message.mentions.first().map(|u| u.id) == Some(message.author.id) {
                format!("{author} left the group.")
            } else {
                format!("{author} removed {} from the group.", target())
            }
        }
        MessageType::Call => format!("{author} started a call."),
        MessageType::ChannelNameChange => {
            format!("{author} changed the channel name: {}", message.content)
        }
        MessageType::ChannelIconChange => format!("{author} changed the channel icon."),
        MessageType::ChannelPinnedMessage => {
            format!("{author} pinned a message to this channel.")
        }
        MessageType::UserJoin => {
            let ms = timestamp_ms(&message.timestamp).unwrap_or(0).max(0) as usize;
            JOIN_MESSAGES[ms % JOIN_MESSAGES.len()].replace("{}", author)
        }
        MessageType::GuildBoost => format!("{author} just boosted the server!"),
        MessageType::GuildBoostTier1 => {
            format!("{author} just boosted the server! The server has achieved Level 1!")
        }
        MessageType::GuildBoostTier2 => {
            format!("{author} just boosted the server! The server has achieved Level 2!")
        }
        MessageType::GuildBoostTier3 => {
            format!("{author} just boosted the server! The server has achieved Level 3!")
        }
        MessageType::ChannelFollowAdd => {
            format!("{author} has added {} to this channel.", message.content)
        }
        MessageType::ThreadCreated => format!("{author} started a thread: {}", message.content),
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn fixture(text: &str) -> Message {
        serde_json::from_str(text).unwrap()
    }
    fn projector() -> (pc_store::NavigationStore, pc_account::AccountState) {
        let navigation = pc_store::NavigationStore::default();
        let hub = pc_store::ChangeHub::default();
        navigation
            .apply_ready(
                serde_json::json!({"user":{"id":"1000000000000000001"},"guilds":[{"id":"1100000000000000001","name":"G","channels":[{"id":"1200000000000000001","type":0,"name":"general"}],"roles":[{"id":"1600000000000000001","name":"Mods","color":3066993},{"id":"1600000000000000002","name":"Plain","color":0}]}]}),
                &hub,
            )
            .unwrap();
        (navigation, pc_account::AccountState::default())
    }
    #[test]
    fn custom_emoji_and_mention_tokens() {
        let t = tokens(
            "hi <@123> <@!124> <@&5> <#6> <:blob_wave:77> <a:dance:78> <:bad name:1> <@x> <t:1:R> <:x:>",
        );
        let kinds: Vec<_> = t.iter().map(|(_, t)| t.clone()).collect();
        assert_eq!(
            kinds,
            vec![
                Token::User(123),
                Token::User(124),
                Token::Role(5),
                Token::Channel(6),
                Token::Emoji {
                    name: "blob_wave".into(),
                    id: 77,
                    animated: false
                },
                Token::Emoji {
                    name: "dance".into(),
                    id: 78,
                    animated: true
                },
            ]
        );
        assert_eq!(&"hi <@123>"[t[0].0.clone()], "<@123>");
        assert!(tokens("<<<>>> < @1> é<:é:1>").is_empty());
    }
    #[test]
    fn image_attachment_and_reactions() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let v = p.project(&fixture(include_str!(
            "../../pc-model/tests/fixtures/image_attachment.json"
        )));
        assert_eq!(v.author.display_name, "Ali");
        assert_eq!(
            v.author.avatar_url.as_deref(),
            Some(
                "https://cdn.discordapp.com/avatars/1000000000000000001/a_0123456789abcdef0123456789abcdef.webp?size=128"
            )
        );
        assert_eq!(v.attachments.len(), 3);
        assert_eq!(
            (v.attachments[0].width, v.attachments[0].height),
            (Some(1600), Some(900))
        );
        assert!(v.attachments[1].is_spoiler && v.attachments[1].is_animated);
        assert_eq!(v.attachments[2].waveform.len(), 15);
        assert_eq!(v.reactions[0].burst_count, 1);
        assert!(v.reactions[0].me);
        assert_eq!(
            v.reactions[1].emoji.url.as_deref(),
            Some(
                "https://cdn.discordapp.com/emojis/1400000000000000001.webp?size=96&animated=true"
            )
        );
        assert!(v.reply.is_none() && v.forward.is_none());
    }
    /// Files uploaded some years ago have no content type.
    #[test]
    fn an_uploaded_gif_without_a_type_is_known_by_its_name() {
        let moves = |value: serde_json::Value| {
            let mut file = serde_json::json!({"id":"1","size":1,"url":"https://a.example/f","proxy_url":"https://a.example/f"});
            file.as_object_mut()
                .unwrap()
                .extend(value.as_object().unwrap().clone());
            attachment(&serde_json::from_value(file).unwrap()).is_animated
        };
        assert!(moves(serde_json::json!({"filename":"rabbit.GIF"})));
        assert!(!moves(serde_json::json!({"filename":"rabbit.png"})));
        assert!(!moves(
            serde_json::json!({"filename":"rabbit.gif","content_type":"image/png"})
        ));
    }

    #[test]
    fn animated_embed_pictures_are_marked() {
        let picture = |value: serde_json::Value| {
            media(&serde_json::from_value(value).unwrap())
                .unwrap()
                .is_animated
        };
        let link = "https://cdn.discordapp.com/attachments/1/2/cat.GIF?ex=1&is=2";
        assert!(picture(serde_json::json!({ "url": link })));
        assert!(picture(
            serde_json::json!({"url":"https://a.example/cat.webp","flags":32})
        ));
        assert!(picture(
            serde_json::json!({"url":"https://a.example/cat","content_type":"image/gif"})
        ));
        assert!(!picture(
            serde_json::json!({"url":"https://a.example/cat.png?name=x.gif"})
        ));
        assert!(!picture(serde_json::json!({"url":"https://a.example/gif"})));
    }
    #[test]
    fn audio_embed_projects_its_media() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let mut m = fixture(include_str!(
            "../../pc-model/tests/fixtures/youtube_embed.json"
        ));
        m.embeds[0].audio = Some(EmbedMedia {
            url: "https://example.com/a.mp3".into(),
            proxy_url: Some("https://media.discordapp.net/a.mp3".into()),
            ..Default::default()
        });
        let view = p.project(&m);
        let audio = view.embeds[0].audio.as_ref().unwrap();
        assert_eq!(
            audio.proxy_url.as_deref(),
            Some("https://media.discordapp.net/a.mp3")
        );
    }
    #[test]
    fn embeds_gifv_youtube_and_suppression() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let tenor = p.project(&fixture(include_str!(
            "../../pc-model/tests/fixtures/tenor_gifv.json"
        )));
        assert!(tenor.hide_content);
        assert_eq!(tenor.embeds[0].kind, "gifv");
        assert!(tenor.embeds[0].video.as_ref().unwrap().proxy_url.is_some());
        let mut yt = fixture(include_str!(
            "../../pc-model/tests/fixtures/youtube_embed.json"
        ));
        let view = p.project(&yt);
        assert!(!view.hide_content);
        assert_eq!(view.embeds[0].provider_name.as_deref(), Some("YouTube"));
        assert_eq!(view.embeds[0].color, Some(0xFF0000));
        // Second embed with the same URL contributes its image to the first one's grid.
        let mut extra = yt.embeds[0].clone();
        extra.image = Some(EmbedMedia {
            url: "https://example.com/2.png".into(),
            ..Default::default()
        });
        yt.embeds[0].image = Some(EmbedMedia {
            url: "https://example.com/1.png".into(),
            ..Default::default()
        });
        yt.embeds.push(extra);
        let view = p.project(&yt);
        assert_eq!(view.embeds.len(), 1);
        assert_eq!(view.embeds[0].images.len(), 2);
        yt.flags |= message_flags::SUPPRESS_EMBEDS;
        assert!(p.project(&yt).embeds.is_empty());
    }
    #[test]
    fn history_recognizes_broadcasts_and_current_guild_role_mentions() {
        let (navigation, account) = projector();
        account
            .apply_ready(serde_json::json!({
                "user":{"id":"1000000000000000001"},
                "guilds":[{"id":"11","channels":[{"id":"21","type":0}]},{"id":"12"}],
                "merged_members":[
                    [{"user_id":"1000000000000000001","roles":["31"]}],
                    [{"user_id":"1000000000000000001","roles":["32"]}]
                ]
            }))
            .unwrap();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let mut message: Message = serde_json::from_value(serde_json::json!({
            "id":"45","channel_id":"21","author":{"id":"9","username":"other"},
            "timestamp":"2026-01-01T00:00:00Z","mention_roles":["31"]
        }))
        .unwrap();
        assert!(p.project(&message).mentions_me);
        message.mention_roles = vec![pc_model::Snowflake(32)];
        assert!(!p.project(&message).mentions_me);
        message.guild_id = Some(pc_model::Snowflake(12));
        assert!(p.project(&message).mentions_me);
        message.mention_roles.clear();
        message.mention_everyone = true;
        assert!(p.project(&message).mentions_me);
        message.author.id = pc_model::Snowflake(1_000_000_000_000_000_001);
        assert!(!p.project(&message).mentions_me);
    }

    #[test]
    fn stickers_reply_forward_mentions_components() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let s = p.project(&fixture(include_str!(
            "../../pc-model/tests/fixtures/sticker.json"
        )));
        let urls: Vec<_> = s.stickers.iter().map(|s| s.url.clone()).collect();
        assert_eq!(
            urls,
            vec![
                Some("https://cdn.discordapp.com/stickers/1500000000000000001.png?size=320".into()),
                Some(
                    "https://media.discordapp.net/stickers/1500000000000000002.gif?size=320".into()
                ),
                Some("https://cdn.discordapp.com/stickers/1500000000000000003.json".into()),
                None
            ]
        );
        let mut raw: serde_json::Value =
            serde_json::from_str(include_str!("../../pc-model/tests/fixtures/reply.json")).unwrap();
        raw["content"] = "<@&1600000000000000001> <@&1600000000000000002> <#1200000000000000001> <@1000000000000000001> <:wave:9>".into();
        let r = p.project(&serde_json::from_value(raw.clone()).unwrap());
        let reply = r.reply.as_ref().unwrap();
        assert_eq!(reply.state, ReplyState::Present);
        assert_eq!(reply.author_name.as_deref(), Some("Alice"));
        assert_eq!(reply.excerpt, "look :blobwave: at #general");
        assert!(r.mentions_me);
        let names: Vec<_> = r
            .mentions
            .iter()
            .map(|m| (m.kind, m.name.as_str(), m.color))
            .collect();
        assert_eq!(
            names,
            vec![
                (MentionKind::Role, "Mods", Some(3066993)),
                (MentionKind::Role, "Plain", None),
                (MentionKind::Channel, "general", None),
                (MentionKind::User, "Ali", None),
            ]
        );
        assert_eq!(r.custom_emoji[0].name, "wave");
        raw["referenced_message"] = serde_json::Value::Null;
        let deleted = p.project(&serde_json::from_value(raw.clone()).unwrap());
        assert_eq!(deleted.reply.unwrap().state, ReplyState::Deleted);
        raw.as_object_mut().unwrap().remove("referenced_message");
        let unknown = p.project(&serde_json::from_value(raw).unwrap());
        assert_eq!(unknown.reply.unwrap().state, ReplyState::Unknown);

        let f = p.project(&fixture(include_str!(
            "../../pc-model/tests/fixtures/forward.json"
        )));
        let forward = f.forward.unwrap();
        assert_eq!(forward.content, "forwarded text");
        assert_eq!(forward.attachments[0].width, Some(800));
        assert!(f.reply.is_none());

        let c = p.project(&fixture(include_str!(
            "../../pc-model/tests/fixtures/components_v2.json"
        )));
        let kinds: Vec<_> = c
            .components
            .iter()
            .map(|c| (c.kind, c.parent, c.accessory))
            .collect();
        assert_eq!(kinds[0], (17, None, false));
        assert_eq!(kinds[1], (10, Some(0), false));
        assert!(kinds.contains(&(11, Some(2), true)));
        let file = c.components.iter().find(|c| c.kind == 13).unwrap();
        assert_eq!(file.attachment_index, Some(0));
        let gallery = c.components.iter().find(|c| c.kind == 12).unwrap();
        assert_eq!(gallery.media.len(), 2);
        assert!(gallery.media[1].spoiler);
    }
    #[test]
    fn webhook_components_address_the_application_that_owns_the_message() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let mut wire: serde_json::Value =
            serde_json::from_str(include_str!("../../pc-model/tests/fixtures/sticker.json"))
                .unwrap();
        wire["webhook_id"] = serde_json::json!("51");
        wire["application_id"] = serde_json::json!("72");
        let message = serde_json::from_value(wire.clone()).unwrap();
        assert_eq!(p.project(&message).interaction_application_id, Some(72));
        wire.as_object_mut().unwrap().remove("application_id");
        let message = serde_json::from_value(wire).unwrap();
        assert_eq!(p.project(&message).interaction_application_id, None);
    }
    #[test]
    fn action_rows_keep_their_custom_ids_and_select_options() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let mut m = fixture(include_str!("../../pc-model/tests/fixtures/sticker.json"));
        m.components = serde_json::from_value(serde_json::json!([
            {"type": 1, "components": [
                {"type": 2, "style": 1, "label": "Yes", "custom_id": "vote:yes"},
                {"type": 2, "style": 5, "label": "Docs", "url": "https://example.com"},
                {"type": 2, "style": 2, "label": "Off", "custom_id": "off", "disabled": true}
            ]},
            {"type": 1, "components": [
                {"type": 3, "custom_id": "pick", "placeholder": "Choose",
                 "min_values": 1, "max_values": 2, "options": [
                    {"label": "One", "value": "1", "description": "first",
                     "emoji": {"name": "🎉"}, "default": true},
                    {"label": "Two", "value": "2"}
                 ]}
            ]}
        ]))
        .unwrap();
        let view = p.project(&m);
        let rows: Vec<_> = view.components.iter().filter(|c| c.kind == 1).collect();
        assert_eq!(rows.len(), 2);
        let buttons: Vec<_> = view.components.iter().filter(|c| c.kind == 2).collect();
        assert_eq!(buttons.len(), 3);
        assert_eq!(buttons[0].custom_id.as_deref(), Some("vote:yes"));
        assert!(buttons[1].custom_id.is_none(), "a link button has no id");
        assert_eq!(buttons[1].url.as_deref(), Some("https://example.com"));
        assert!(buttons[2].disabled);
        let select = view.components.iter().find(|c| c.kind == 3).unwrap();
        assert_eq!(select.custom_id.as_deref(), Some("pick"));
        assert_eq!(select.placeholder.as_deref(), Some("Choose"));
        assert_eq!(select.min_values, Some(1));
        assert_eq!(select.max_values, Some(2));
        assert_eq!(select.options.len(), 2);
        assert_eq!(select.options[0].label, "One");
        assert_eq!(select.options[0].value, "1");
        assert_eq!(select.options[0].description.as_deref(), Some("first"));
        assert!(select.options[0].default);
        assert_eq!(
            select.options[0].emoji.as_ref().map(|e| e.name.as_str()),
            Some("🎉")
        );
        assert!(!select.options[1].default);
        assert!(select.options[1].emoji.is_none());
    }
    #[test]
    fn an_empty_custom_id_and_placeholder_are_dropped() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let mut m = fixture(include_str!("../../pc-model/tests/fixtures/sticker.json"));
        m.components = serde_json::from_value(serde_json::json!([
            {"type": 1, "components": [
                {"type": 3, "custom_id": "", "placeholder": "", "options": []}
            ]}
        ]))
        .unwrap();
        let view = p.project(&m);
        let select = view.components.iter().find(|c| c.kind == 3).unwrap();
        assert!(select.custom_id.is_none());
        assert!(select.placeholder.is_none());
        assert!(select.options.is_empty());
        assert!(select.min_values.is_none());
    }
    #[test]
    fn system_messages() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let mut m = fixture(include_str!("../../pc-model/tests/fixtures/sticker.json"));
        m.kind = MessageType::UserJoin;
        m.timestamp = "1970-01-01T00:00:00.001Z".into();
        assert_eq!(p.project(&m).system_text.as_deref(), Some("bob is here."));
        m.kind = MessageType::RecipientAdd;
        m.content = "<@999>".into();
        m.mentions = vec![
            serde_json::from_value(serde_json::json!({"id":"72","username":"target"})).unwrap(),
        ];
        let recipient = p.project(&m).system_recipient.unwrap();
        assert_eq!((recipient.id, recipient.name.as_str()), (72, "target"));
        m.kind = MessageType::ChannelPinnedMessage;
        assert!(p.project(&m).system_text.unwrap().contains("pinned"));
        m.kind = MessageType::Default;
        assert!(p.project(&m).system_text.is_none());
    }

    fn styled(text: &str) -> Message {
        fixture(&format!(
            r#"{{"id":"1300000000000000001","channel_id":"1200000000000000001","guild_id":"1100000000000000001","content":"hi","timestamp":"2024-01-01T00:00:00+00:00","author":{text}}}"#
        ))
    }
    #[test]
    fn a_message_author_carries_only_a_valid_avatar_decoration() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let author = p
            .project(&styled(
                r#"{"id":"1000000000000000001","username":"ali","global_name":"Ali","avatar":"a1b2c3","avatar_decoration_data":{"asset":"a_0123456789abcdef","sku_id":"7","expires_at":4102444800}}"#,
            ))
            .author;
        assert_eq!(author.display_name, "Ali");
        assert_eq!(
            author.avatar_url.as_deref(),
            Some("https://cdn.discordapp.com/avatars/1000000000000000001/a1b2c3.webp?size=128")
        );
        let decoration = author.avatar_decoration.expect("valid preset");
        assert_eq!(decoration.asset, "a_0123456789abcdef");
        assert_eq!(decoration.sku, 7);
        assert_eq!(decoration.expires_at, Some(4_102_444_800));
        assert!(decoration.animated);
        assert_eq!(
            decoration.url,
            "https://cdn.discordapp.com/avatar-decoration-presets/a_0123456789abcdef.png"
        );
        for author in [
            r#"{"id":"1000000000000000001","username":"ali"}"#,
            r#"{"id":"1000000000000000001","username":"ali","avatar_decoration_data":{"asset":"../invalid","sku_id":"7"}}"#,
        ] {
            assert_eq!(p.project(&styled(author)).author.avatar_decoration, None);
        }
    }
    #[test]
    fn a_message_author_carries_the_equipped_name_style() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let v = p.project(&styled(
            r#"{"id":"1000000000000000001","username":"ali","display_name_styles":{"font_id":3,"effect_id":2,"colors":[16711680,65280]}}"#,
        ));
        let style = v.author.name_style.expect("no style");
        assert_eq!(style.font, 3);
        assert_eq!(style.effect, crate::NameEffectView::Gradient);
        assert_eq!(style.colors, vec![0xff0000, 0x00ff00]);
    }
    #[test]
    fn a_message_author_carries_a_valid_server_tag() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let v = p.project(&styled(
            r#"{"id":"1000000000000000001","username":"ali","primary_guild":{"identity_guild_id":"42","identity_enabled":true,"tag":"SRN","badge":"abc123"}}"#,
        ));
        let tag = v.author.guild_tag.expect("no tag");
        assert_eq!((tag.guild_id, tag.tag.as_str()), (42, "SRN"));
        assert_eq!(
            tag.badge_url.as_deref(),
            Some("https://cdn.discordapp.com/clan-badges/42/abc123.png?size=64")
        );
        for bad in [
            r#"{"identity_guild_id":"42","identity_enabled":false,"tag":"SRN"}"#,
            r#"{"identity_guild_id":"42","identity_enabled":true,"tag":"TOOLONG"}"#,
            r#"{"identity_enabled":true,"tag":"SRN"}"#,
            r#""not an object""#,
        ] {
            let v = p.project(&styled(&format!(
                r#"{{"id":"1000000000000000001","username":"ali","primary_guild":{bad}}}"#
            )));
            assert_eq!(v.author.guild_tag, None, "for {bad}");
        }
        let legacy = p.project(&styled(
            r#"{"id":"1000000000000000001","username":"ali","clan":{"identity_guild_id":"9","identity_enabled":true,"tag":"OLD","badge":"../x"}}"#,
        ));
        let tag = legacy.author.guild_tag.expect("legacy clan");
        assert_eq!((tag.tag.as_str(), tag.badge_url), ("OLD", None));
    }
    #[test]
    fn a_message_author_carries_the_equipped_nameplate() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let v = p.project(&styled(
            r#"{"id":"1000000000000000001","username":"ali","collectibles":{"nameplate":{"asset":"nameplates/aurora/","sku_id":"1400000000000000001","label":"Aurora","palette":"sky"}}}"#,
        ));
        let nameplate = v.author.nameplate.expect("no nameplate");
        assert_eq!(nameplate.asset, "nameplates/aurora/");
        assert_eq!(nameplate.sku, 1_400_000_000_000_000_001);
        assert_eq!(nameplate.label, "Aurora");
        assert_eq!(nameplate.palette, crate::NameplatePaletteView::Sky);
        assert_eq!(
            nameplate.url,
            "https://cdn.discordapp.com/assets/collectibles/nameplates/aurora/static.png"
        );
        assert_eq!(
            nameplate.animated_url.as_deref(),
            Some(
                "https://cdn.discordapp.com/media/v1/collectibles-shop/1400000000000000001/animated"
            )
        );
    }
    #[test]
    fn an_author_without_a_nameplate_has_none() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let v = p.project(&styled(r#"{"id":"1000000000000000001","username":"ali"}"#));
        assert_eq!(v.author.nameplate, None);
        let v = p.project(&styled(
            r#"{"id":"1000000000000000001","username":"ali","collectibles":{}}"#,
        ));
        assert_eq!(v.author.nameplate, None);
    }
    #[test]
    fn an_unusable_nameplate_is_dropped_rather_than_drawn() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        // An asset that escapes the prefix, one with no folder, and one with no SKU at all.
        for nameplate in [
            r#"{"asset":"../etc/","sku_id":"1"}"#,
            r#"{"asset":"nameplates/","sku_id":"1"}"#,
            r#"{"asset":"nameplates/aurora/"}"#,
            r#"{"asset":"nameplates/aurora/","sku_id":""}"#,
        ] {
            let v = p.project(&styled(&format!(
                r#"{{"id":"1000000000000000001","username":"ali","collectibles":{{"nameplate":{nameplate}}}}}"#
            )));
            assert_eq!(v.author.nameplate, None, "for {nameplate}");
        }
    }
    #[test]
    fn a_nameplate_with_no_shop_entry_keeps_its_still_artwork() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let v = p.project(&styled(
            r#"{"id":"1000000000000000001","username":"ali","collectibles":{"nameplate":{"asset":"nameplates/aurora/","sku_id":"0"}}}"#,
        ));
        let nameplate = v.author.nameplate.expect("no nameplate");
        assert_eq!(nameplate.sku, 0);
        // The shop serves the animated artwork per SKU, so a zero SKU has none.
        assert_eq!(nameplate.animated_url, None);
        assert!(nameplate.url.ends_with("/nameplates/aurora/static.png"));
    }
    #[test]
    fn an_unknown_palette_keeps_the_artwork_without_a_tint() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let v = p.project(&styled(
            r#"{"id":"1000000000000000001","username":"ali","collectibles":{"nameplate":{"asset":"nameplates/aurora/","sku_id":"7","palette":"chartreuse"}}}"#,
        ));
        let nameplate = v.author.nameplate.expect("no nameplate");
        assert_eq!(nameplate.palette, crate::NameplatePaletteView::None);
        assert_eq!(nameplate.label, "");
    }
    #[test]
    fn an_author_without_a_style_has_none() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let v = p.project(&styled(r#"{"id":"1000000000000000001","username":"ali"}"#));
        assert_eq!(v.author.name_style, None);
    }
    #[test]
    fn an_unusable_style_is_dropped_rather_than_drawn() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        // No colours, and a colour past 0xRRGGBB: neither can be painted.
        for style in [
            r#"{"font_id":1,"effect_id":1,"colors":[]}"#,
            r#"{"font_id":1,"effect_id":1,"colors":[16777216]}"#,
            r#"{"font_id":1,"effect_id":1,"colors":[1,2,3,4,5]}"#,
        ] {
            let v = p.project(&styled(&format!(
                r#"{{"id":"1000000000000000001","username":"ali","display_name_styles":{style}}}"#
            )));
            assert_eq!(v.author.name_style, None, "for {style}");
        }
    }
    #[test]
    fn a_spoken_message_carries_the_flag() {
        let (navigation, account) = projector();
        let p = Projector {
            navigation: &navigation,
            account: &account,
        };
        let spoken = p.project(&fixture(
            r#"{"id":"1300000000000000001","channel_id":"1200000000000000001","content":"hi","timestamp":"2024-01-01T00:00:00+00:00","tts":true,"author":{"id":"1000000000000000001","username":"ali"}}"#,
        ));
        assert!(spoken.tts);
        let plain = p.project(&fixture(
            r#"{"id":"1300000000000000001","channel_id":"1200000000000000001","content":"hi","timestamp":"2024-01-01T00:00:00+00:00","author":{"id":"1000000000000000001","username":"ali"}}"#,
        ));
        assert!(!plain.tts);
    }
}

#[cfg(test)]
mod poll_bridge_tests {
    #[test]
    fn poll_json_preserves_unknown_and_zero_results() {
        let input = r#"{"question":{"text":"Pick"},"answers":[{"answer_id":1,"poll_media":{"text":"A"}}],"expiry":null,"allow_multiselect":false,"layout_type":1,"results":{"is_finalized":false,"answer_counts":[{"id":1,"count":0,"me_voted":true}]}}"#;
        let poll: pc_model::Poll = serde_json::from_str(input).unwrap();
        let json = serde_json::to_string(&poll).unwrap();
        let decoded: pc_model::Poll = serde_json::from_str(&json).unwrap();
        assert_eq!(decoded, poll);
        assert_eq!(decoded.results.unwrap().unwrap().answer_counts[0].count, 0);
    }
}
