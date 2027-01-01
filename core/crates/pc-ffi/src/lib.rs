use pc_model::locks::LockRecover;
use std::sync::{Arc, Mutex, OnceLock};
static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
fn rt() -> &'static tokio::runtime::Runtime {
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("panecord-core")
            .enable_all()
            .build()
            .unwrap()
    })
}

uniffi::setup_scaffolding!();

mod account_profile;
mod account_security;
mod captcha;
mod catalog;
pub use captcha::CaptchaSolution;
mod attachment_upload;
pub use attachment_upload::{AttachmentTransfer, AttachmentUploadObserver, UploadBodyProgress};
mod connections;
mod diagnostics;
mod disk;
mod gif_favorites;
mod gif_search;
mod guild_preview;
mod messages;
mod voice;
mod voice_quality;
mod voice_regions;
pub use voice::{VoiceAccess, VoicePcmFrame, VoiceSnapshot, VoiceVideoState};
mod emoji_frecency;
mod forum_actions;
mod forum_activity;
mod navigation_admin;
pub use forum_activity::ForumPostActivity;
mod guild_folders;
mod guild_notifications;
mod guild_settings;
mod interactions;
mod invites;
mod poll_actions;
mod poll_refresh;
mod presence;
mod privacy_settings;
mod profile_extras;
mod prune;
mod reports;
mod rpc_ipc;
mod screening;
mod thread_admin;
mod voice_settings;
mod widget;
pub use messages::*;
use messages::{Projector, asset_hash, avatar_url};

#[derive(Clone, uniffi::Record)]
pub struct UploadFile {
    pub filename: String,
    pub bytes: Vec<u8>,
    #[uniffi(default = None)]
    pub duration_secs: Option<f64>,
    #[uniffi(default = None)]
    pub waveform: Option<String>,
}

#[derive(Clone, uniffi::Record)]
pub struct HttpHeader {
    pub name: String,
    pub value: String,
}
#[derive(uniffi::Record)]
pub struct HttpRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<HttpHeader>,
    pub body: Option<Vec<u8>>,
    pub timeout_ms: Option<u32>,
    #[uniffi(default = None)]
    pub response_limit: Option<u32>,
    #[uniffi(default = None)]
    pub upload_progress: Option<Arc<UploadBodyProgress>>,
}
#[derive(uniffi::Record)]
pub struct HttpResponse {
    pub status: u16,
    pub headers: Vec<HttpHeader>,
    pub body: Vec<u8>,
}
#[derive(uniffi::Record)]
pub struct ClientConfig {
    pub locale: String,
    pub cache_dir: String,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ConnectionState {
    Disconnected,
    Connecting,
    Connected,
    Resuming,
    Reconnecting,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct Badge {
    pub channel_or_guild: u64,
    pub unread: bool,
    pub mentions: u32,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ChannelNotificationSettingsView {
    pub known: bool,
    pub message_notifications: Option<u64>,
    pub muted: Option<bool>,
    pub mute_config: Option<ChannelMuteConfig>,
    pub suppress_everyone: Option<bool>,
    pub suppress_roles: Option<bool>,
    pub guild_message_notifications: Option<u64>,
    pub guild_muted: Option<bool>,
}

/// One channel override's mute window. `end_time` is an ISO 8601 timestamp;
/// `None` clears the window while keeping the override.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ChannelMuteConfig {
    pub selected_time_window: u64,
    pub end_time: Option<String>,
}

fn channel_mute_config(config: ChannelMuteConfig) -> pc_http::ChannelMuteConfig {
    pc_http::ChannelMuteConfig {
        selected_time_window: config.selected_time_window,
        end_time: config.end_time,
    }
}

/// Who may send the account a direct message.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct FriendSourceFlagsView {
    pub all: bool,
    pub mutual_guilds: bool,
    pub mutual_friends: bool,
}

/// One account settings update. Only the supplied fields change.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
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
    pub friend_source_flags: Option<FriendSourceFlagsView>,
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

fn user_settings_patch(patch: UserSettingsPatch) -> pc_http::UserSettingsPatch {
    pc_http::UserSettingsPatch {
        status: patch.status,
        custom_status_text: patch.custom_status_text,
        custom_status_emoji: patch.custom_status_emoji,
        clear_custom_status: patch.clear_custom_status,
        theme: patch.theme,
        locale: patch.locale,
        message_display_compact: patch.message_display_compact,
        inline_attachment_media: patch.inline_attachment_media,
        render_embeds: patch.render_embeds,
        gif_auto_play: patch.gif_auto_play,
        animate_emoji: patch.animate_emoji,
        explicit_content_filter: patch.explicit_content_filter,
        friend_source_flags: patch
            .friend_source_flags
            .map(|flags| pc_http::FriendSourceFlags {
                all: flags.all,
                mutual_guilds: flags.mutual_guilds,
                mutual_friends: flags.mutual_friends,
            }),
        default_guilds_restricted: patch.default_guilds_restricted,
        restricted_guilds: patch.restricted_guilds,
        allow_accessibility_detection: patch.allow_accessibility_detection,
        detect_platform_accounts: patch.detect_platform_accounts,
        passwordless: patch.passwordless,
        contact_sync_enabled: patch.contact_sync_enabled,
        activity_joining_restricted: patch.activity_joining_restricted,
        view_nsfw_guilds: patch.view_nsfw_guilds,
        view_nsfw_commands: patch.view_nsfw_commands,
        developer_mode: patch.developer_mode,
        disable_games_tab: patch.disable_games_tab,
        enable_tts_command: patch.enable_tts_command,
        stream_notifications_enabled: patch.stream_notifications_enabled,
        show_current_game: patch.show_current_game,
    }
}

fn project_channel_notifications(
    snapshot: &pc_account::AccountSnapshot,
    guild: u64,
    channel: u64,
) -> ChannelNotificationSettingsView {
    let settings = snapshot.guild_notifications.get(&guild.to_string());
    let channel_settings = settings.and_then(|g| g.channel_overrides.get(&channel.to_string()));
    ChannelNotificationSettingsView {
        known: settings.is_some(),
        message_notifications: channel_settings
            .and_then(|c| c.message_notifications.map(|v| v.raw())),
        muted: channel_settings.and_then(|c| c.muted),
        mute_config: channel_settings
            .and_then(|c| c.mute_config.as_ref())
            .map(|c| ChannelMuteConfig {
                selected_time_window: c.selected_time_window,
                end_time: c.end_time.clone(),
            }),
        suppress_everyone: channel_settings.and_then(|c| c.suppress_everyone),
        suppress_roles: channel_settings.and_then(|c| c.suppress_roles),
        guild_message_notifications: settings
            .and_then(|g| g.message_notifications.map(|v| v.raw())),
        guild_muted: settings.and_then(|g| g.muted),
    }
}

/// One result per requested channel; `known` distinguishes a missing entry from empty fields.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ChannelReadStateView {
    pub channel_id: u64,
    pub known: bool,
    pub last_message_id: Option<u64>,
    pub mention_count: Option<u64>,
    pub flags: Option<u64>,
    pub last_pin_timestamp: Option<String>,
    pub last_viewed: Option<u64>,
}
fn project_read_state(
    channel_id: u64,
    state: Option<pc_account::ChannelReadState>,
) -> ChannelReadStateView {
    let known = state.is_some();
    let state = state.unwrap_or_default();
    ChannelReadStateView {
        channel_id,
        known,
        last_message_id: state.last_message_id.and_then(|id| id.parse().ok()),
        mention_count: state.mention_count,
        flags: state.flags,
        last_pin_timestamp: state.last_pin_timestamp,
        last_viewed: state.last_viewed,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SearchSort {
    Relevance,
    Timestamp,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SortOrder {
    Descending,
    Ascending,
}

impl From<SearchSort> for pc_http::SearchSort {
    fn from(value: SearchSort) -> Self {
        match value {
            SearchSort::Relevance => Self::Relevance,
            SearchSort::Timestamp => Self::Timestamp,
        }
    }
}

impl From<SortOrder> for pc_http::SortOrder {
    fn from(value: SortOrder) -> Self {
        match value {
            SortOrder::Descending => Self::Descending,
            SortOrder::Ascending => Self::Ascending,
        }
    }
}

#[derive(uniffi::Record)]
pub struct SearchRequest {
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
    pub mention: Option<u64>,
    pub link: Option<String>,
    pub embed_type: Option<String>,
    pub attachment_filename: Option<String>,
    pub attachment_extension: Option<String>,
    pub include_nsfw: Option<bool>,
    pub slop: Option<u32>,
}

fn search_query(request: SearchRequest) -> pc_http::SearchQuery {
    pc_http::SearchQuery {
        content: request.content,
        author_ids: request.author_ids,
        channel_ids: request.channel_ids,
        has: request.has,
        min_id: request.min_id,
        max_id: request.max_id,
        offset: request.offset,
        sort_by: request.sort_by.map(Into::into),
        sort_order: request.sort_order.map(Into::into),
        pinned: request.pinned,
        mention: request.mention,
        link: request.link,
        embed_type: request.embed_type,
        attachment_filename: request.attachment_filename,
        attachment_extension: request.attachment_extension,
        include_nsfw: request.include_nsfw,
        slop: request.slop,
    }
}
#[derive(uniffi::Record)]
pub struct HistoryPage {
    pub messages: Vec<MessageView>,
    /// Exclusive cursor from the wire page, before gateway tombstones are removed.
    pub next_before: Option<u64>,
}

#[derive(uniffi::Record)]
pub struct SearchPage {
    pub total_results: u64,
    pub consumed_count: u32,
    pub messages: Vec<MessageView>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum MessageOp {
    Upsert { message: MessageView },
    Remove { id: u64 },
    PendingResolved { nonce: String, message: MessageView },
    PendingFailed { nonce: String, error: String },
    WindowReplaced,
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct TypingStateUpdate {
    pub user: u64,
    pub active: bool,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NotificationView {
    pub channel: u64,
    pub message: u64,
    pub guild: Option<u64>,
    pub author: u64,
    pub author_name: String,
    pub content: String,
    pub mentions_me: bool,
    /// By name, and not only as part of everyone or of a role.
    pub mentions_directly: bool,
    /// Pinged everyone or a role in a place the account muted, or whose pings it suppressed.
    pub is_quiet: bool,
    pub is_dm: bool,
    pub desktop_eligible: bool,
}

/// One emoji burst somebody sent into a voice channel. A burst is drawn once and never
/// stored, so this record only ever travels inside a change.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct VoiceChannelEffectView {
    pub channel: u64,
    pub user: u64,
    pub emoji_id: Option<u64>,
    pub emoji_name: Option<String>,
    pub animation_type: u8,
    pub animation_id: u32,
    pub sound_id: Option<u64>,
    pub sound_volume: Option<f64>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum Change {
    Reset,
    Connection {
        state: ConnectionState,
    },
    GuildListInvalidated,
    AccountInvalidated,
    UsersChanged {
        ids: Vec<u64>,
        all: bool,
    },
    ReadStatesChanged {
        ids: Vec<u64>,
        all: bool,
    },
    PrivateChannelsChanged,
    ChannelListInvalidated {
        guild: Option<u64>,
    },
    ChannelsChanged {
        guild: u64,
    },
    MembersChanged {
        guild: u64,
        complete: bool,
    },
    /// The selected channel's member list (opcode 14 slots) changed.
    MemberListChanged {
        guild: u64,
    },
    /// A guild's emoji or stickers changed, so a picker that cached the old list is stale.
    GuildEmojisChanged {
        guild: u64,
    },
    /// A guild's scheduled events changed, so a list read over REST is stale.
    ScheduledEventsChanged {
        guild: u64,
    },
    /// A direct-message call started, changed or ended. A private call has no guild, so
    /// nothing else in the batch would tell a listener to re-read it.
    CallsChanged,
    /// Somebody sent an emoji burst into a voice channel. The burst is drawn once, so the
    /// change carries it rather than pointing at stored state.
    VoiceChannelEffect {
        effect: VoiceChannelEffectView,
    },
    Badges {
        entries: Vec<Badge>,
    },
    Messages {
        channel: u64,
        ops: Vec<MessageOp>,
    },
    Typing {
        channel: u64,
        users: Vec<u64>,
    },
    TypingState {
        channel: u64,
        generation: u64,
        updates: Vec<TypingStateUpdate>,
    },
    Notification {
        event: NotificationView,
    },
    TokenRefreshed {
        token: String,
    },
    SessionInvalid {
        reason: String,
    },
    AuthInvalid,
    ForumPostActivity {
        activity: ForumPostActivity,
    },
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ChangeBatch {
    pub epoch: u32,
    pub seq: u64,
    pub changes: Vec<Change>,
}

#[derive(uniffi::Enum)]
pub enum WsFrame {
    Text { text: String },
    Binary { data: Vec<u8> },
}
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum TransportError {
    #[error("network: {message}")]
    Network { message: String },
    #[error("timeout")]
    Timeout,
    #[error("cancelled")]
    Cancelled,
    #[error("closed {code}: {reason}")]
    Closed { code: u16, reason: String },
    #[error("too large")]
    TooLarge,
}
impl From<uniffi::UnexpectedUniFFICallbackError> for TransportError {
    fn from(e: uniffi::UnexpectedUniFFICallbackError) -> Self {
        Self::Network {
            message: e.to_string(),
        }
    }
}
impl From<TransportError> for pc_transport::TransportError {
    fn from(e: TransportError) -> Self {
        match e {
            TransportError::Network { message } => Self::Network { message },
            TransportError::Timeout => Self::Timeout,
            TransportError::Cancelled => Self::Cancelled,
            TransportError::Closed { code, reason } => Self::Closed { code, reason },
            TransportError::TooLarge => Self::TooLarge,
        }
    }
}
impl From<pc_transport::TransportError> for TransportError {
    fn from(e: pc_transport::TransportError) -> Self {
        match e {
            pc_transport::TransportError::Network { message } => Self::Network { message },
            pc_transport::TransportError::Timeout => Self::Timeout,
            pc_transport::TransportError::Cancelled => Self::Cancelled,
            pc_transport::TransportError::Closed { code, reason } => Self::Closed { code, reason },
            pc_transport::TransportError::TooLarge => Self::TooLarge,
        }
    }
}
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    #[error("http {status}: {message}")]
    Http {
        status: u16,
        code: Option<u32>,
        message: String,
    },
    #[error("rate limited")]
    RateLimited { retry_after_ms: u64, global: bool },
    #[error("captcha required")]
    CaptchaRequired {
        sitekey: String,
        rqdata: Option<String>,
        rqtoken: Option<String>,
        session_id: Option<String>,
    },
    #[error("auth invalid")]
    AuthInvalid,
    #[error("network: {message}")]
    Network { message: String },
    #[error("cancelled")]
    Cancelled,
    #[error("invalid state: {message}")]
    InvalidState { message: String },
    #[error("this person is not accepting messages from you")]
    NotMessageable,
    #[error("opening direct messages too fast")]
    OpeningDmsTooFast { retry_after_ms: u64 },
    #[error("not implemented")]
    NotImplemented,
}
#[uniffi::export(foreign)]
#[async_trait::async_trait]
pub trait HttpTransport: Send + Sync {
    async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError>;
}
#[uniffi::export(foreign)]
#[async_trait::async_trait]
pub trait WsConnection: Send + Sync {
    async fn receive(&self) -> Result<WsFrame, TransportError>;
    async fn send(&self, frame: WsFrame) -> Result<(), TransportError>;
    fn close(&self, code: u16, reason: String);
}
#[derive(uniffi::Object)]
pub struct WsConnectionHandle {
    pub connection: Arc<dyn WsConnection>,
}
#[uniffi::export]
impl WsConnectionHandle {
    #[uniffi::constructor]
    pub fn new(connection: Arc<dyn WsConnection>) -> Arc<Self> {
        Arc::new(Self { connection })
    }
}
#[uniffi::export(foreign)]
#[async_trait::async_trait]
pub trait WsTransport: Send + Sync {
    async fn connect(
        &self,
        url: String,
        headers: Vec<HttpHeader>,
        max_message_bytes: u32,
    ) -> Result<Arc<WsConnectionHandle>, TransportError>;
}

pub struct ForeignHttp(pub Arc<dyn HttpTransport>);
pub struct ForeignWs(pub Arc<dyn WsTransport>);
struct ForeignConn(Arc<dyn WsConnection>);
impl From<pc_transport::HttpHeader> for HttpHeader {
    fn from(h: pc_transport::HttpHeader) -> Self {
        Self {
            name: h.name,
            value: h.value,
        }
    }
}
impl From<HttpHeader> for pc_transport::HttpHeader {
    fn from(h: HttpHeader) -> Self {
        Self {
            name: h.name,
            value: h.value,
        }
    }
}
#[async_trait::async_trait]
impl pc_transport::Http for ForeignHttp {
    async fn send(
        &self,
        req: pc_transport::HttpRequest,
    ) -> Result<pc_transport::HttpResponse, pc_transport::TransportError> {
        Ok(self.0.send(req.into()).await?.into())
    }
    async fn send_upload(
        &self,
        req: pc_transport::HttpRequest,
        progress: pc_transport::BodyProgress,
    ) -> Result<pc_transport::HttpResponse, pc_transport::TransportError> {
        let mut req: HttpRequest = req.into();
        req.upload_progress = Some(Arc::new(UploadBodyProgress(progress)));
        Ok(self.0.send(req).await?.into())
    }
}
impl From<pc_transport::HttpRequest> for HttpRequest {
    fn from(req: pc_transport::HttpRequest) -> Self {
        Self {
            method: req.method,
            url: req.url,
            headers: req.headers.into_iter().map(Into::into).collect(),
            body: req.body,
            timeout_ms: req.timeout_ms,
            response_limit: req.response_limit,
            upload_progress: None,
        }
    }
}
impl From<HttpResponse> for pc_transport::HttpResponse {
    fn from(r: HttpResponse) -> Self {
        Self {
            status: r.status,
            headers: r.headers.into_iter().map(Into::into).collect(),
            body: r.body,
        }
    }
}
#[async_trait::async_trait]
impl pc_transport::WsConn for ForeignConn {
    async fn receive(&self) -> Result<pc_transport::WsFrame, pc_transport::TransportError> {
        Ok(match self.0.receive().await? {
            WsFrame::Text { text } => pc_transport::WsFrame::Text(text),
            WsFrame::Binary { data } => pc_transport::WsFrame::Binary(data),
        })
    }
    async fn send(&self, frame: pc_transport::WsFrame) -> Result<(), pc_transport::TransportError> {
        self.0
            .send(match frame {
                pc_transport::WsFrame::Text(text) => WsFrame::Text { text },
                pc_transport::WsFrame::Binary(data) => WsFrame::Binary { data },
            })
            .await
            .map_err(Into::into)
    }
    fn close(&self, code: u16, reason: &str) {
        self.0.close(code, reason.to_owned());
    }
}
#[async_trait::async_trait]
impl pc_transport::WsConnector for ForeignWs {
    async fn connect(
        &self,
        url: &str,
        headers: &[pc_transport::HttpHeader],
        max_message_bytes: u32,
    ) -> Result<Arc<dyn pc_transport::WsConn>, pc_transport::TransportError> {
        let h = self
            .0
            .connect(
                url.to_owned(),
                headers.iter().cloned().map(Into::into).collect(),
                max_message_bytes,
            )
            .await?;
        Ok(Arc::new(ForeignConn(h.connection.clone())))
    }
}
#[derive(uniffi::Object)]
pub struct PaneClient {
    _config: ClientConfig,
    hub: Arc<pc_store::ChangeHub>,
    http: Arc<dyn pc_transport::Http>,
    /// The one sign-in client for this launch: its preparatory asks (web build,
    /// fingerprint) are made once, not once per submit.
    login: Arc<pc_auth::login::LoginClient>,
    ws: Arc<dyn pc_transport::WsConnector>,
    navigation: Arc<pc_store::NavigationStore>,
    account: Arc<pc_account::AccountState>,
    projection_barrier: Arc<Mutex<()>>,
    lifecycle: Mutex<Lifecycle>,
    selection: tokio::sync::watch::Sender<Option<(u64, u64)>>,
    /// The thread whose participant list is open, subscribed through the gateway.
    thread_roster: tokio::sync::watch::Sender<Option<u64>>,
    /// How far the member list has been scrolled, subscribed through the gateway.
    member_window: tokio::sync::watch::Sender<Option<pc_gateway::MemberWindow>>,
    selection_lock: Mutex<()>,
    wake: tokio::sync::watch::Sender<u64>,
    rest: Mutex<Option<Arc<pc_http::HttpClient>>>,
    open_channels: Arc<Mutex<std::collections::HashMap<u64, u64>>>,
    next_channel_generation: std::sync::atomic::AtomicU64,
    messages: Arc<Mutex<pc_store::MessageCache>>,
    narrow_account: Arc<std::sync::atomic::AtomicBool>,
    voice: Arc<voice::VoiceCoordinator>,
    gateway_ready: Arc<std::sync::atomic::AtomicBool>,
    member_nonce: std::sync::atomic::AtomicU64,
    cache: Option<Arc<pc_cache::CacheStore>>,
    /// The signed-in account's own database and its writer, opened by `start` once
    /// the token names the account.
    account_cache: std::sync::OnceLock<(Arc<pc_cache::CacheStore>, disk::DiskWriter)>,
    cached_startup: std::sync::atomic::AtomicBool,
    /// False when this session's cache owner change failed: the session then runs
    /// cache-less instead of reading a database whose owner is uncertain.
    cache_enabled: Arc<std::sync::atomic::AtomicBool>,
    /// Serializes shutdown so a second call waits for the first instead of racing it;
    /// `shutdown_done` makes repeats no-ops.
    shutdown_gate: Arc<tokio::sync::Mutex<()>>,
    shutdown_done: Arc<std::sync::atomic::AtomicBool>,
    /// Serializes RPC IPC start/stop/shutdown so two callers cannot both believe they
    /// own the server (or orphan one socket while replacing another).
    rpc_gate: Mutex<()>,
    diagnostics: Arc<diagnostics::Diagnostics>,
    /// The running local Rich Presence IPC server, if the app started it. Dropping the
    /// client stops it and removes its socket.
    rpc: Mutex<Option<rpc_ipc::RpcIpcServer>>,
}
#[derive(Default)]
struct Lifecycle {
    closed: bool,
    session: Option<SessionTask>,
}
struct SessionTask {
    stop: tokio::sync::watch::Sender<bool>,
    task: tokio::task::JoinHandle<()>,
    voice_commands: tokio::sync::mpsc::Sender<Vec<pc_gateway::VoiceCommand>>,
    presence_commands: Arc<presence::SessionPresence>,
    member_requests: tokio::sync::watch::Sender<Option<pc_gateway::MemberRequest>>,
}
impl Drop for PaneClient {
    fn drop(&mut self) {
        // No new cache write may be accepted once the owner is going away; queued
        // work still drains on the writer thread before its senders are gone.
        if let Some((_, disk)) = self.account_cache.get() {
            disk.seal();
        }
        if let Some(rest) = self.rest.get_mut().unwrap().take() {
            rest.cancel();
        }
        if let Some(session) = self.lifecycle.get_mut().unwrap().session.take() {
            let _ = session.stop.send(true);
        }
        if let Some(server) = self.rpc.get_mut().unwrap().take() {
            drop(server.shutdown());
        }
        self.voice.reset();
        self.hub.shutdown();
    }
}
#[derive(Clone, uniffi::Record)]
pub struct GuildSummary {
    pub id: u64,
    pub name: String,
}
#[derive(Clone, uniffi::Record)]
pub struct ChannelSummary {
    pub id: u64,
    pub guild_id: Option<u64>,
    pub name: String,
    pub kind: u8,
}
#[derive(Clone, uniffi::Record)]
pub struct NavigationSnapshot {
    pub epoch: u32,
    pub seq: u64,
    pub user_id: Option<u64>,
    pub guilds: Vec<GuildSummary>,
    pub channels: Vec<ChannelSummary>,
}
#[derive(Clone, uniffi::Record)]
pub struct MemberView {
    pub user_id: u64,
    pub user: Option<AccountUser>,
    pub nick: Option<String>,
    pub guild_avatar_url: Option<String>,
    pub role_ids: Vec<u64>,
    /// ISO 8601 deadline from a member response. The gateway projection does not carry
    /// it, so a directory member reports `None` even when it is timed out.
    pub timeout_until: Option<String>,
    /// Server mute and deafen; `None` when the member payload omits them.
    pub mute: Option<bool>,
    pub deaf: Option<bool>,
    /// Discord's member flags. Bit 1 is COMPLETED_ONBOARDING and bit 2 is
    /// BYPASSES_VERIFICATION; either means the member owes no screening form.
    pub flags: Option<u64>,
}
#[derive(Clone, uniffi::Record)]
pub struct VoiceStateView {
    pub user_id: u64,
    pub channel_id: Option<u64>,
    pub guild_id: Option<u64>,
    pub session_id: Option<String>,
    pub mute: Option<bool>,
    pub deaf: Option<bool>,
    pub self_mute: Option<bool>,
    pub self_deaf: Option<bool>,
    pub suppress: Option<bool>,
    /// When the user asked for the microphone on a stage channel, as an ISO 8601 string.
    pub request_to_speak: Option<String>,
    /// Microphone activity reported by the speaking opcode.
    pub speaking: bool,
    /// Soundboard activity reported by the speaking opcode.
    pub speaking_soundboard: bool,
    /// Camera activity reported by the voice state.
    pub self_video: bool,
    /// Screen-share activity reported by the voice state.
    pub self_stream: bool,
}
#[derive(Clone, uniffi::Record)]
pub struct MemberRole {
    pub id: u64,
    pub name: Option<String>,
    pub color: Option<u64>,
    pub position: Option<i64>,
    pub hoist: Option<bool>,
    pub mentionable: Option<bool>,
    pub managed: Option<bool>,
}
/// One channel webhook. `token` is a credential: it is carried so the UI can build a
/// webhook URL, and must never be logged or shown unmasked.
#[derive(Clone, uniffi::Record)]
pub struct WebhookView {
    pub id: u64,
    /// Empty when Discord reports no name.
    pub name: String,
    /// The channel the webhook posts into.
    pub channel_id: u64,
    /// Set on the guild-wide list, where a webhook may belong to any channel.
    pub guild_id: Option<u64>,
    pub token: Option<String>,
    /// None when the webhook has no avatar.
    pub avatar_url: Option<String>,
    /// The user that created the webhook, when Discord reports one.
    pub user: Option<AccountUser>,
    /// Set when an application owns the webhook instead of a user.
    pub application_id: Option<u64>,
}
pub(crate) fn project_webhook(value: &pc_http::Webhook) -> WebhookView {
    WebhookView {
        id: value.id.0,
        name: value.name.clone().unwrap_or_default(),
        channel_id: value.channel_id.map(|id| id.0).unwrap_or_default(),
        guild_id: value.guild_id.map(|id| id.0),
        token: value.token.clone(),
        avatar_url: value
            .avatar
            .as_deref()
            .filter(|hash| asset_hash(hash))
            .and_then(|hash| avatar_url(value.id.0, Some(hash))),
        user: value.user.clone().map(AccountUser::from),
        application_id: value.application_id.map(|id| id.0),
    }
}
#[derive(Clone, uniffi::Record)]
pub struct InvitePreview {
    pub code: String,
    pub guild_id: Option<u64>,
    pub guild_name: Option<String>,
    pub guild_icon_url: Option<String>,
    pub guild_description: Option<String>,
    pub channel_id: Option<u64>,
    pub channel_name: Option<String>,
    pub inviter: Option<AccountUser>,
    pub member_count: Option<u64>,
    pub presence_count: Option<u64>,
    pub expires_at: Option<String>,
}
#[derive(Clone, uniffi::Record)]
pub struct JoinedGuild {
    pub id: u64,
    pub name: String,
}
#[derive(Clone, uniffi::Record)]
pub struct MutualGuildView {
    pub id: u64,
    pub name: Option<String>,
    pub nick: Option<String>,
}
#[derive(Clone, uniffi::Record)]
pub struct ConnectedAccountView {
    pub kind: String,
    pub id: String,
    pub name: Option<String>,
    pub verified: bool,
}
/// One layer of a profile effect, positioned on a 450 x 880 canvas.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EffectLayerView {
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
    /// The authored size, or 0 when the layer omits it.
    pub width: u16,
    pub height: u16,
}
/// One equipped profile effect: the layers to paint, ordered back to front.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProfileEffectView {
    pub sku: u64,
    pub layers: Vec<EffectLayerView>,
}
/// What one frame layer draws.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FrameLayerKindView {
    /// Pinned to the top or bottom edge, overflowing outward.
    Staple,
    /// Spans the card height, aligned by its anchor.
    Rail,
    /// Tiled down the full card height.
    Border,
}
/// Where a frame layer sits vertically.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum FrameAnchorView {
    Top,
    Bottom,
    Center,
}
/// One decoration piece of a profile frame.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FrameLayerView {
    /// The catalog layer id, which also names its artwork.
    pub id: u64,
    pub kind: FrameLayerKindView,
    /// Front layers cover the card; back layers sit behind it.
    pub front: bool,
    pub anchor: FrameAnchorView,
    /// Whether the layer stretches with the card width.
    pub responsive: bool,
}
/// One equipped profile frame: the decoration drawn around a profile card.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProfileFrameView {
    pub sku: u64,
    /// The catalog label, empty when the product omits one.
    pub label: String,
    /// The card width the layer geometry is authored for.
    pub inner_width: u32,
    /// How far the decoration reaches beyond the card, in authored units.
    pub overflow_top: u32,
    pub overflow_bottom: u32,
    pub overflow_horizontal: u32,
    pub layers: Vec<FrameLayerView>,
}
/// The canvas profile effects are authored on.
pub const EFFECT_CANVAS_WIDTH: u16 = pc_http::EFFECT_CANVAS[0];
pub const EFFECT_CANVAS_HEIGHT: u16 = pc_http::EFFECT_CANVAS[1];
fn project_frame(value: pc_http::ProfileFrame) -> ProfileFrameView {
    ProfileFrameView {
        sku: value.sku,
        label: value.label,
        inner_width: value.inner_width,
        overflow_top: value.overflow_top,
        overflow_bottom: value.overflow_bottom,
        overflow_horizontal: value.overflow_horizontal,
        layers: value
            .layers
            .into_iter()
            .map(|layer| FrameLayerView {
                id: layer.id,
                kind: match layer.kind {
                    pc_http::FrameLayerKind::Staple => FrameLayerKindView::Staple,
                    pc_http::FrameLayerKind::Rail => FrameLayerKindView::Rail,
                    pc_http::FrameLayerKind::Border => FrameLayerKindView::Border,
                },
                front: layer.front,
                anchor: match layer.anchor {
                    pc_http::FrameAnchor::Top => FrameAnchorView::Top,
                    pc_http::FrameAnchor::Bottom => FrameAnchorView::Bottom,
                    pc_http::FrameAnchor::Center => FrameAnchorView::Center,
                },
                responsive: layer.responsive,
            })
            .collect(),
    }
}
fn project_effect(value: pc_http::ProfileEffect) -> ProfileEffectView {
    ProfileEffectView {
        sku: value.sku,
        layers: value
            .layers
            .into_iter()
            .map(|layer| EffectLayerView {
                url: layer.url,
                z: layer.z,
                start_ms: layer.start_ms,
                duration_ms: layer.duration_ms,
                loop_delay_ms: layer.loop_delay_ms,
                looping: layer.looping,
                x: layer.x,
                y: layer.y,
                width: layer.width.unwrap_or(0),
                height: layer.height.unwrap_or(0),
            })
            .collect(),
    }
}
#[derive(Clone, uniffi::Record)]
pub struct UserProfileView {
    pub user: AccountUser,
    pub bio: Option<String>,
    pub pronouns: Option<String>,
    pub accent_color: Option<u64>,
    pub banner_url: Option<String>,
    pub guild_id: Option<u64>,
    pub guild_name: Option<String>,
    pub guild_nick: Option<String>,
    pub guild_avatar_url: Option<String>,
    pub guild_bio: Option<String>,
    pub guild_role_ids: Vec<u64>,
    pub mutual_guilds: Vec<MutualGuildView>,
    pub mutual_friends: Vec<AccountUser>,
    pub mutual_friends_count: Option<u64>,
    pub connected_accounts: Vec<ConnectedAccountView>,
    /// The profile effect SKU this profile has equipped, if any. The artwork is fetched
    /// separately, because the catalog is a second request.
    pub profile_effect_sku: Option<u64>,
    /// The profile frame SKU this profile has equipped, if any. Its artwork is fetched
    /// separately, from the same catalog route as the effect.
    pub profile_frame_sku: Option<u64>,
    /// Nitro profile theme: primary (top) and accent (bottom) card colours as 0xRRGGBB.
    /// Empty when the user has no theme.
    pub theme_colors: Vec<u64>,
    /// Profile Privacy withheld details from this viewer.
    #[uniffi(default = false)]
    pub is_private: bool,
    /// Which sections the response left out. A missing section is unavailable, which is
    /// different from an empty one.
    #[uniffi(default = true)]
    pub profile_details_available: bool,
    #[uniffi(default = true)]
    pub mutuals_available: bool,
    #[uniffi(default = true)]
    pub connections_available: bool,
    /// The game boards on the profile, in the order Discord sent them.
    #[uniffi(default = [])]
    pub board: Vec<profile_extras::ProfileBoardView>,
}
fn project_invite(value: pc_http::InviteInfo) -> InvitePreview {
    InvitePreview {
        code: value.code,
        guild_id: value.guild.as_ref().map(|g| g.id.0),
        guild_name: value.guild.as_ref().map(|g| g.name.clone()),
        guild_icon_url: value
            .guild
            .as_ref()
            .and_then(|g| g.icon.as_deref())
            .filter(|hash| asset_hash(hash))
            .map(|hash| {
                format!(
                    "https://cdn.discordapp.com/icons/{}/{hash}.webp?size=128",
                    value.guild.as_ref().map_or(0, |g| g.id.0)
                )
            }),
        guild_description: value.guild.as_ref().and_then(|g| g.description.clone()),
        channel_id: value.channel.as_ref().map(|c| c.id.0),
        channel_name: value.channel.as_ref().and_then(|c| c.name.clone()),
        inviter: value.inviter.map(Into::into),
        member_count: value.approximate_member_count,
        presence_count: value.approximate_presence_count,
        expires_at: value.expires_at,
    }
}
fn project_fetched_member(guild: u64, value: pc_http::GuildMember) -> Option<MemberView> {
    let user = value.user?;
    let user_id = user.id.0;
    Some(MemberView {
        user_id,
        user: Some(user.into()),
        nick: value.nick,
        guild_avatar_url: value
            .avatar
            .as_deref()
            .filter(|hash| asset_hash(hash))
            .map(|hash| {
                format!(
                    "https://cdn.discordapp.com/guilds/{guild}/users/{user_id}/avatars/{hash}.webp?size=128"
                )
            }),
        role_ids: value.roles.into_iter().map(|id| id.0).collect(),
        timeout_until: value.communication_disabled_until,
        mute: value.mute,
        deaf: value.deaf,
        flags: value.flags,
    })
}
fn project_profile(
    value: pc_http::UserProfileResponse,
    requested_guild: Option<u64>,
) -> UserProfileView {
    let user_id = value.user.id.0;
    let profile_effect_sku = value.profile_effect_sku();
    let profile_frame_sku = value.profile_frame_sku();
    let is_private = value.private;
    let board = profile_extras::project_board(&value.widgets);
    let profile_details_available = value.user_profile.is_some();
    let mutuals_available = value.mutual_guilds.is_some() && value.mutual_friends.is_some();
    let connections_available = value.connected_accounts.is_some();
    let details = value.user_profile.unwrap_or_default();
    let guild_id = requested_guild.filter(|_| {
        value.guild_member.is_some()
            || value.guild_member_profile.is_some()
            || value.guild.is_some()
    });
    let guild_member = value
        .guild_member
        .filter(|_| guild_id.is_some())
        .unwrap_or_default();
    let guild_details = value
        .guild_member_profile
        .filter(|_| guild_id.is_some())
        .map(|m| m.details)
        .unwrap_or_default();
    let server_banner = guild_details.banner.as_deref().or(guild_member.banner.as_deref())
        .filter(|hash| asset_hash(hash)).zip(guild_id).map(|(hash, guild)| {
            format!("https://cdn.discordapp.com/guilds/{guild}/users/{user_id}/banners/{hash}.webp?size=600")
        });
    UserProfileView {
        user: value.user.into(),
        bio: details.bio,
        pronouns: guild_details.pronouns.filter(|s| !s.trim().is_empty()).or(details.pronouns),
        accent_color: guild_details.accent_color.or(details.accent_color),
        theme_colors: guild_details
            .theme_colors
            .filter(|colors| colors.len() >= 2)
            .or_else(|| details.theme_colors.filter(|colors| colors.len() >= 2))
            .unwrap_or_default(),
        banner_url: server_banner.or_else(|| details
            .banner
            .as_deref()
            .filter(|hash| asset_hash(hash))
            .map(|hash| {
                format!("https://cdn.discordapp.com/banners/{user_id}/{hash}.webp?size=600")
            })),
        guild_id,
        guild_name: value.guild.as_ref().map(|g| g.name.clone()),
        guild_nick: guild_member.nick,
        guild_avatar_url: guild_member
            .avatar
            .as_deref()
            .filter(|hash| asset_hash(hash))
            .and_then(|hash| {
                guild_id.map(|guild| {
                    format!(
                        "https://cdn.discordapp.com/guilds/{guild}/users/{user_id}/avatars/{hash}.webp?size=128"
                    )
                })
            }),
        guild_bio: guild_details.bio.or(guild_member.bio),
        guild_role_ids: guild_member.roles.into_iter().map(|id| id.0).collect(),
        mutual_guilds: value
            .mutual_guilds
            .unwrap_or_default()
            .into_iter()
            .map(|g| MutualGuildView {
                id: g.id.0,
                name: None,
                nick: g.nick,
            })
            .collect(),
        mutual_friends: value
            .mutual_friends
            .unwrap_or_default()
            .into_iter()
            .map(Into::into)
            .collect(),
        mutual_friends_count: value.mutual_friends_count,
        profile_effect_sku,
        profile_frame_sku,
        is_private,
        profile_details_available,
        mutuals_available,
        connections_available,
        board,
        connected_accounts: value
            .connected_accounts
            .unwrap_or_default()
            .into_iter()
            .map(|a| ConnectedAccountView {
                kind: a.kind,
                id: a.id,
                name: a.name,
                verified: a.verified,
            })
            .collect(),
    }
}
fn group_dm_icon_url(id: u64, hash: Option<&str>) -> Option<String> {
    let hash = hash.filter(|hash| asset_hash(hash))?;
    (id != 0).then(|| format!("https://cdn.discordapp.com/channel-icons/{id}/{hash}.png"))
}
/// Minimal private-channel payload for the account projection. Only supplied
/// fields are included so previously known recipient profiles survive.
fn private_channel_payload(channel: &pc_model::Channel) -> serde_json::Value {
    let mut payload = serde_json::json!({"id": channel.id.0, "type": u8::from(channel.kind)});
    if let Some(name) = &channel.name {
        payload["name"] = serde_json::json!(name);
    }
    if channel.kind == pc_model::ChannelType::Dm
        && let Some(pending) = channel.is_message_request
    {
        payload["is_message_request"] = serde_json::json!(pending);
    }
    if channel.kind == pc_model::ChannelType::GroupDm
        && let Some(icon) = &channel.icon
    {
        payload["icon"] = serde_json::json!(icon);
    }
    if !channel.recipients.is_empty() {
        payload["recipients"] = serde_json::Value::Array(
            channel
                .recipients
                .iter()
                .map(|user| {
                    let mut value = serde_json::json!({"id": user.id.0});
                    if !user.username.is_empty() {
                        value["username"] = serde_json::json!(user.username);
                    }
                    if let Some(name) = &user.global_name {
                        value["global_name"] = serde_json::json!(name);
                    }
                    if let Some(avatar) = &user.avatar {
                        value["avatar"] = serde_json::json!(avatar);
                    }
                    if user.bot {
                        value["bot"] = serde_json::json!(true);
                    }
                    value
                })
                .collect(),
        );
    }
    payload
}

fn private_channel_response(
    mut channel: pc_model::Channel,
    account: &pc_account::AccountState,
) -> AccountChannel {
    match channel.kind {
        pc_model::ChannelType::Dm if channel.is_message_request.is_none() => {
            channel.is_message_request = account
                .private_channel(&channel.id.0.to_string())
                .filter(|known| known.kind == Some(1))
                .map(|known| known.is_message_request);
        }
        pc_model::ChannelType::GroupDm if channel.icon.is_none() => {
            channel.icon = account
                .private_channel(&channel.id.0.to_string())
                .filter(|known| known.kind == Some(3))
                .and_then(|known| known.icon);
        }
        _ => {}
    }
    channel.into()
}
#[derive(Clone, uniffi::Enum)]
// A slot is either a full member projection or a group header; boxing the member would
// change the generated Swift shape for no measurable gain.
#[allow(clippy::large_enum_variant)]
pub enum MemberSlotItem {
    Member { member: MemberView },
    Group { id: String, count: u64 },
}
#[derive(Clone, uniffi::Record)]
pub struct MemberSlot {
    pub index: u32,
    pub item: MemberSlotItem,
}
#[derive(Clone, uniffi::Record)]
pub struct MemberListSnapshot {
    pub guild_id: u64,
    pub channel_id: u64,
    pub list_id: Option<String>,
    pub loading: bool,
    pub partial: bool,
    pub slot_limit: u32,
    pub member_count: Option<u64>,
    pub online_count: Option<u64>,
    pub slots: Vec<MemberSlot>,
    /// Members loaded earlier whose rows are no longer subscribed.
    pub retained: Vec<MemberView>,
    /// Rows exist past what was asked for.
    pub has_more: bool,
    /// Rows asked for while scrolling have not arrived yet.
    pub loading_more: bool,
}
#[derive(Clone, uniffi::Record)]
pub struct GuildMembersSnapshot {
    pub guild_id: u64,
    pub known_members: Vec<MemberView>,
    pub roles: Option<Vec<MemberRole>>,
    pub partial: bool,
}
fn project_member(s: &pc_account::AccountSnapshot, guild: u64, id: &str) -> Option<MemberView> {
    let user_id = id.parse().ok()?;
    let m = s.members.get(&guild.to_string()).and_then(|m| m.get(id));
    Some(MemberView { user_id, user: s.users.get(id).and_then(project_user),
        nick: m.and_then(|m| m.nick.clone()),
        guild_avatar_url: m.and_then(|m| m.avatar.as_deref()).filter(|h| asset_hash(h)).map(|h| format!("https://cdn.discordapp.com/guilds/{guild}/users/{user_id}/avatars/{h}.webp?size=128")),
        role_ids: m.map(|m| m.role_ids.iter().flatten().filter_map(|r| r.parse().ok()).collect()).unwrap_or_default(),
        timeout_until: None,
        mute: m.and_then(|m| m.mute),
        deaf: m.and_then(|m| m.deaf),
        flags: None })
}
fn project_voice_state(state: &pc_account::VoiceState) -> Option<VoiceStateView> {
    Some(VoiceStateView {
        user_id: state.user_id.parse().ok()?,
        channel_id: state.channel_id.as_deref().and_then(|id| id.parse().ok()),
        guild_id: state.guild_id.as_deref().and_then(|id| id.parse().ok()),
        session_id: state.session_id.clone(),
        mute: state.mute,
        deaf: state.deaf,
        self_mute: state.self_mute,
        self_deaf: state.self_deaf,
        suppress: state.suppress,
        request_to_speak: state.request_to_speak.clone(),
        speaking: state.speaking,
        speaking_soundboard: state.speaking_soundboard,
        self_video: state.self_video,
        self_stream: state.self_stream,
    })
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct StreamView {
    pub stream_key: String,
    pub guild_id: Option<u64>,
    pub channel_id: Option<u64>,
    pub user_id: Option<u64>,
    /// How many people are watching, as the last stream update reported. Absent means
    /// Discord has not said, which is not the same as nobody watching.
    pub viewer_count: Option<u64>,
    /// True while the sharer paused the stream. Absent means Discord has not said.
    pub paused: Option<bool>,
}
fn project_stream(stream: &pc_account::Stream) -> StreamView {
    StreamView {
        stream_key: stream.stream_key.clone(),
        guild_id: stream.guild_id.as_deref().and_then(|id| id.parse().ok()),
        channel_id: stream.channel_id.as_deref().and_then(|id| id.parse().ok()),
        user_id: stream.user_id.as_deref().and_then(|id| id.parse().ok()),
        viewer_count: stream.viewer_count,
        paused: stream.paused,
    }
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ThreadMemberView {
    pub user_id: u64,
    pub join_timestamp: Option<String>,
    pub flags: Option<u64>,
    #[uniffi(default = None)]
    pub display_name: Option<String>,
}
/// Who is in one thread. `member_count` is Discord's own total, which can exceed the
/// members it listed, so the two are kept apart rather than derived from each other.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ThreadRosterView {
    pub thread_id: u64,
    pub member_count: Option<u64>,
    pub members: Vec<ThreadMemberView>,
}
fn project_thread_roster(thread: u64, roster: &pc_account::ThreadRoster) -> ThreadRosterView {
    ThreadRosterView {
        thread_id: thread,
        member_count: roster.member_count,
        members: roster
            .members
            .iter()
            .filter_map(|member| {
                Some(ThreadMemberView {
                    user_id: member.user_id.as_deref()?.parse().ok()?,
                    join_timestamp: member.join_timestamp.clone(),
                    flags: member.flags,
                    display_name: member.display_name.clone(),
                })
            })
            .collect(),
    }
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CallView {
    pub channel_id: u64,
    /// Users Discord is ringing, in the order it named them.
    pub ringing: Vec<u64>,
    /// Discord reports a call it cannot describe, such as one in a channel this account may
    /// no longer see.
    pub unavailable: bool,
}
fn project_call(call: &pc_account::Call) -> Option<CallView> {
    Some(CallView {
        channel_id: call.channel_id.parse().ok()?,
        ringing: call
            .ringing
            .iter()
            .filter_map(|id| id.parse().ok())
            .collect(),
        unavailable: call.unavailable,
    })
}
fn project_member_list(s: &pc_account::AccountSnapshot) -> Option<MemberListSnapshot> {
    let list = s.selected_member_list.as_ref()?;
    let guild_id = list.guild_id.parse().ok()?;
    Some(MemberListSnapshot {
        guild_id,
        channel_id: list.channel_id.parse().ok()?,
        list_id: list.list_id.clone(),
        loading: list.list_id.is_none(),
        partial: true,
        slot_limit: pc_account::MEMBER_LIST_LIMIT as u32,
        member_count: list.member_count,
        online_count: list.online_count,
        retained: list
            .retained
            .iter()
            .filter_map(|id| project_member(s, guild_id, id))
            .collect(),
        has_more: list.has_more(),
        loading_more: list.chunk > 0 && !list.chunk_loaded(),
        slots: list
            .items
            .iter()
            .filter_map(|(index, item)| {
                Some(MemberSlot {
                    index: u32::try_from(*index).ok()?,
                    item: match item {
                        pc_account::MemberListItem::Member(id) => MemberSlotItem::Member {
                            member: project_member(s, guild_id, id)?,
                        },
                        pc_account::MemberListItem::Group { id, count } => MemberSlotItem::Group {
                            id: id.clone(),
                            count: *count,
                        },
                    },
                })
            })
            .collect(),
    })
}
/// Cache snapshot key holding the installation ID Discord issued this device.
const INSTALLATION_SNAPSHOT_KEY: &str = "device_installation_id";
/// Cache snapshot key holding the last gateway connect time, in Unix milliseconds.
const LAST_CONNECT_SNAPSHOT_KEY: &str = "last_gateway_connect_ms";
/// Minimum gap between gateway connects across launches. A burst of debug restarts
/// must not present as a burst of fresh sessions; within one launch the Gateway's own
/// reconnect backoff governs.
const MIN_CONNECT_GAP_MS: u64 = 10_000;

fn unix_ms_now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| {
            elapsed.as_millis().min(u64::MAX as u128) as u64
        })
}

#[uniffi::export]
impl PaneClient {
    #[uniffi::constructor]
    pub fn new(
        config: ClientConfig,
        http: Arc<dyn HttpTransport>,
        ws: Arc<dyn WsTransport>,
    ) -> Arc<Self> {
        Self::build(
            config,
            Arc::new(ForeignHttp(http)),
            Arc::new(ForeignWs(ws)),
            "external",
        )
    }
}

impl PaneClient {
    fn build(
        config: ClientConfig,
        http: Arc<dyn pc_transport::Http>,
        ws: Arc<dyn pc_transport::WsConnector>,
        transport: &'static str,
    ) -> Arc<Self> {
        let cache = if config.cache_dir.trim().is_empty() {
            None
        } else {
            pc_cache::CacheStore::open_device(&config.cache_dir)
                .ok()
                .map(Arc::new)
        };
        let navigation = Arc::new(pc_store::NavigationStore::default());
        let account = Arc::new(pc_account::AccountState::default());
        // Only the device installation id is restored here. Account/navigation
        // snapshots are NOT restored at build time: the token (and therefore the
        // cache owner) is only known at `start`, and a prewarmed client must never
        // surface another account's projection before that check. `start` restores
        // the pair atomically once the owner matches.
        if let Some(id) = cache
            .as_ref()
            .and_then(|cache| cache.get_snapshot(INSTALLATION_SNAPSHOT_KEY))
        {
            pc_identity::set_installation_id(&id);
        }
        let cache_enabled = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let diagnostics = diagnostics::Diagnostics::for_transport(transport);
        let login = Arc::new(pc_auth::login::LoginClient::new(http.clone()));
        Arc::new(Self {
            _config: config,
            hub: Arc::new(pc_store::ChangeHub::default()),
            http,
            login,
            ws,
            navigation,
            account,
            projection_barrier: Arc::new(Mutex::new(())),
            lifecycle: Mutex::new(Lifecycle::default()),
            selection: tokio::sync::watch::channel(None).0,
            thread_roster: tokio::sync::watch::channel(None).0,
            member_window: pc_gateway::member_window_requests().0,
            selection_lock: Mutex::new(()),
            wake: tokio::sync::watch::channel(0).0,
            rest: Mutex::new(None),
            open_channels: Arc::new(Mutex::new(std::collections::HashMap::new())),
            next_channel_generation: std::sync::atomic::AtomicU64::new(1),
            messages: Arc::new(Mutex::new(pc_store::MessageCache::default())),
            narrow_account: Arc::new(std::sync::atomic::AtomicBool::new(false)),
            voice: Arc::new(voice::VoiceCoordinator::with_diagnostics(
                diagnostics.clone(),
            )),
            gateway_ready: Arc::new(std::sync::atomic::AtomicBool::new(false)),
            member_nonce: std::sync::atomic::AtomicU64::new(1),
            cache,
            account_cache: Default::default(),
            cached_startup: std::sync::atomic::AtomicBool::new(false),
            cache_enabled,
            shutdown_gate: Arc::new(tokio::sync::Mutex::new(())),
            shutdown_done: Arc::new(std::sync::atomic::AtomicBool::new(false)),
            rpc_gate: Mutex::new(()),
            diagnostics,
            rpc: Mutex::new(None),
        })
    }

    /// Restores the cached account/navigation pair, but only when both halves are
    /// present, within size, and name the same user. A partial or mismatched pair is
    /// rejected whole: neither projection is touched, so the session starts empty
    /// instead of pairing a new account with a previous one's navigation.
    /// Opens the database of the account `token` names and binds it. Returns whether
    /// this same token wrote it last.
    fn open_account_cache(&self, token: &str) -> Result<bool, pc_cache::Error> {
        let hash = token_hash(token);
        let user_id = token_user_id(token);
        let key = user_id.map_or_else(|| hash.clone(), |id| id.to_string());
        let binding = pc_cache::CacheStore::open_account(&self._config.cache_dir, &key, user_id)
            .and_then(|cache| {
                let cache = Arc::new(cache);
                let same_token = cache.bind_session(&hash)?;
                let disk = disk::DiskWriter::start(
                    cache.clone(),
                    self.cache_enabled.clone(),
                    self.diagnostics.clone(),
                );
                // Called once, by `start` under the lifecycle lock.
                let _ = self.account_cache.set((cache, disk));
                Ok(same_token)
            });
        self.cache_enabled
            .store(binding.is_ok(), std::sync::atomic::Ordering::SeqCst);
        binding
    }

    fn restore_cached_pair(&self) -> bool {
        let Some((cache, _)) = self.account_cache.get() else {
            return false;
        };
        if !self.cache_enabled.load(std::sync::atomic::Ordering::SeqCst) {
            return false;
        }
        let Some((acc_json, nav_json, owner_id)) = cache.ready_pair() else {
            return false;
        };
        if acc_json.len() > pc_cache::MAX_SNAPSHOT_BYTES
            || nav_json.len() > pc_cache::MAX_SNAPSHOT_BYTES
        {
            return false;
        }
        let Ok(value) = serde_json::from_str::<serde_json::Value>(&acc_json) else {
            return false;
        };
        let account_user = value
            .get("user")
            .and_then(|user| user.get("id"))
            .and_then(serde_json::Value::as_str)
            .and_then(|id| id.parse::<u64>().ok());
        let Ok(snapshot) = serde_json::from_str::<pc_store::NavigationSnapshot>(&nav_json) else {
            return false;
        };
        if account_user.is_none()
            || account_user == Some(0)
            || snapshot.user_id != account_user
            || owner_id.is_some_and(|id| id.parse::<u64>().ok() != account_user)
        {
            return false;
        }
        if self.account.apply_ready(value).is_err() {
            return false;
        }
        self.navigation.restore(snapshot);
        self.cached_startup
            .store(true, std::sync::atomic::Ordering::SeqCst);
        true
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    pub fn start(&self, token: String) -> Result<(), CoreError> {
        let mut lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || lifecycle.session.is_some() {
            return Err(CoreError::InvalidState {
                message: "Client already started or shut down".into(),
            });
        }
        if token.trim().is_empty() {
            return Err(CoreError::AuthInvalid);
        }
        if self.cache.is_some() {
            let binding = self.open_account_cache(&token);
            if binding.is_err() {
                self.diagnostics.record("cache", "owner_change_failed");
            }
            if !matches!(binding, Ok(true)) || !self.restore_cached_pair() {
                self.navigation.restore(Default::default());
                self.account.restore(Default::default());
                self.messages.lock_recover().reset();
            }
        }
        self.diagnostics.record("start", "started");
        // One identity for REST and the Gateway alike, so a launch presents one client.
        let identity = Arc::new(pc_identity::Identity::new());
        *self.rest.lock_recover() = Some(Arc::new(
            pc_http::HttpClient::new(self.http.clone(), token.clone())
                .with_identity(identity.clone()),
        ));
        let (stop, receiver) = tokio::sync::watch::channel(false);
        let selection = self.selection.subscribe();
        let forum_selection = selection.clone();
        let thread_roster = self.thread_roster.subscribe();
        let member_window = self.member_window.subscribe();
        let window_reset = self.member_window.clone();
        let wake = self.wake.subscribe();
        let ws = self.ws.clone();
        let hub = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        let projection_barrier = self.projection_barrier.clone();
        let open_channels = self.open_channels.clone();
        let message_cache = self.messages.clone();
        let narrow_account = self.narrow_account.clone();
        let disk = self.account_cache.get().map(|(_, disk)| disk.clone());
        let session_rest = self.rest.lock_recover().clone().unwrap();
        let mut settings_stop = receiver.clone();
        let (voice_commands, voice_receiver) = tokio::sync::mpsc::channel(16);
        let voice_access_commands = voice_commands.clone();
        let (presence_sender, presence_receiver) = pc_gateway::presence_commands();
        let presence_commands = presence::SessionPresence::new(presence_sender);
        let gateway_presence = presence_commands.clone();
        let (member_requests, member_receiver) = pc_gateway::member_requests();
        let voice = self.voice.clone();
        let gateway_ready = self.gateway_ready.clone();
        let login = self.login.clone();
        let device_cache = self.cache.clone();
        let ready_owner = token_hash(&token);
        let session_diag = self.diagnostics.clone();
        let task = rt().spawn(async move {
            let (settings_tx, mut settings_rx) = tokio::sync::mpsc::channel(1);
            let mut settings_task: Option<tokio::task::JoinHandle<()>> = None;
            let poll_refresh = poll_refresh::PollRefresher::new(session_rest.clone(), message_cache.clone(), open_channels.clone(), hub.clone());
            let mut projection_valid = false;
            let (tx, mut rx) = tokio::sync::mpsc::channel(64);
            // Learn the current web build, as the desktop client does from its own
            // `/app` load — beside the connection, never in front of it: a slow page
            // must not hold the Gateway (or a blocked transport) hostage. The first
            // identify may still carry the built-in number; every request after the
            // refresh carries the current one. Bounded inside.
            let mut background = tokio::task::JoinSet::new();
            {
                let cache = device_cache.clone();
                background.spawn(async move {
                    login.ensure_build_number().await;
                    login.ensure_desktop_version().await;
                    if let Some(id) = login.ensure_installation().await
                        && let Some(cache) = &cache
                    {
                        let _ = cache.put_snapshot(INSTALLATION_SNAPSHOT_KEY, &id);
                    }
                });
            }
            // A fresh launch seconds after the last one waits out the minimum gap, so
            // debug restart loops do not present as a burst of new sessions. Written
            // through the cache when there is one; without one there is nothing to
            // persist across launches and nothing to throttle.
            if let Some(cache) = &device_cache {
                let now = unix_ms_now();
                let gap = cache
                    .get_snapshot(LAST_CONNECT_SNAPSHOT_KEY)
                    .and_then(|value| value.parse::<u64>().ok())
                    .filter(|last| *last <= now)
                    .map_or(0, |last| MIN_CONNECT_GAP_MS.saturating_sub(now - last));
                if gap > 0 {
                    // Shutdown during the gap ends the launch instead of waiting it
                    // out: sign-out must never hang on the throttle.
                    tokio::select! {
                        biased;
                        _ = async {
                            loop {
                                if *settings_stop.borrow() { break; }
                                if settings_stop.changed().await.is_err() { break; }
                            }
                        } => {
                            background.shutdown().await;
                            return;
                        },
                        _ = tokio::time::sleep(std::time::Duration::from_millis(gap)) => {}
                    }
                }
                let _ = cache.put_snapshot(LAST_CONNECT_SNAPSHOT_KEY, &unix_ms_now().to_string());
            }
            let gateway = rt().spawn(pc_gateway::run_with_thread_rosters(
                ws,
                token,
                identity.identify_properties(),
                tx,
                receiver,
                selection,
                wake,
                voice_receiver,
                presence_receiver,
                member_receiver,
                thread_roster,
                member_window,
            ));
            loop {
                let event = tokio::select! {
                    biased;
                    _ = async {
                        loop {
                            if *settings_stop.borrow() { break; }
                            if settings_stop.changed().await.is_err() { break; }
                        }
                    } => break,
                    event = rx.recv() => match event { Some(event) => event, None => break },
                    Some((epoch, settings)) = settings_rx.recv() => {
                        // Apply on the projection owner, serially with READY and dispatches.
                        if navigation.epoch() == epoch {
                            let _ = account.apply_dispatch("USER_SETTINGS_PROTO_UPDATE", serde_json::json!({"settings":settings,"partial":false}));
                            gateway_presence.settings(&account, false, false);
                            hub.push(pc_store::Change::AccountInvalidated);
                        }
                        continue;
                    }
                };
                use pc_gateway::Event;
                match event {
                    Event::StreamStart(result) => session_diag.record("go_live", match result {
                        pc_gateway::StreamStart::Filtered => "start_filtered",
                        pc_gateway::StreamStart::Written => "socket_written",
                        pc_gateway::StreamStart::WriteFailed => "socket_write_failed",
                    }),
                    Event::Connecting { resuming } => {
                        projection_valid &= resuming;
                        hub.push(pc_store::Change::Connection {
                            state: if resuming {
                                pc_store::ConnectionState::Resuming
                            } else {
                                pc_store::ConnectionState::Connecting
                            },
                        });
                    }
                    // READY/RESUMED arriving is not readiness: `Connected` is published
                    // exactly once, after the projection below confirms both halves.
                    Event::Ready => {
                        gateway_ready.store(false, std::sync::atomic::Ordering::Release);
                        session_diag.record("gateway", "ready_announced");
                    }
                    Event::Disconnected => {
                        gateway_ready.store(false, std::sync::atomic::Ordering::Release);
                        // Keep an established RTC voice session alive across transient
                        // gateway disconnects/resumes, while clearing any unconnected
                        // handshake that depended on the dropped gateway connection.
                        voice.reset_unconnected();
                        hub.push(pc_store::Change::Connection { state: pc_store::ConnectionState::Reconnecting });
                    }
                    Event::SessionInvalid => { gateway_ready.store(false, std::sync::atomic::Ordering::Release); voice.reset(); }
                    Event::ProjectionReady(ack) => {
                        // Both projections must name the same user: a RESUMED with no
                        // decoded READY, or a half-applied pair, confirms nothing and
                        // the gateway keeps its ready-gated sends closed.
                        let ids_match = account
                            .with_snapshot(|snapshot| snapshot.current_user_id.clone())
                            .zip(navigation.user_id())
                            .is_some_and(|(live, cached)| live.parse::<u64>() == Ok(cached));
                        let confirmed = projection_valid && ids_match;
                        gateway_ready.store(confirmed, std::sync::atomic::Ordering::Release);
                        session_diag.record(
                            "gateway",
                            if confirmed { "projection_ok" } else { "projection_failed" },
                        );
                        if ack.send(if confirmed { Ok(()) } else { Err(()) }).is_ok() && confirmed {
                            voice.flush_after_resume(&voice_access_commands);
                            hub.push(pc_store::Change::Connection { state: pc_store::ConnectionState::Connected });
                        } else {
                            gateway_ready.store(false, std::sync::atomic::Ordering::Release);
                        }
                    }
                    Event::Dispatch(payload) if payload.t.as_deref() == Some("READY") => {
                        voice.reset();
                        projection_valid = false;
                        let store = navigation.clone();
                        let changes = hub.clone();
                        let projection = account.clone();
                        let barrier = projection_barrier.clone();
                        let ready_messages = message_cache.clone();
                        let ready_disk = disk.clone();
                        let ready_owner = ready_owner.clone();
                        let cancelled = settings_stop.clone();
                        let window = window_reset.clone();
                        match rt()
                            .spawn_blocking(move || {
                                let _barrier = barrier.lock_recover();
                                // Decode the fallible navigation half without publishing
                                // a reset or mutating the previous account.
                                let applied = (|| -> Result<(), String> {
                                    let mut snapshot = pc_store::NavigationStore::default()
                                        .apply_ready_ref(&payload.d, &pc_store::ChangeHub::default())
                                        .map_err(|_| "Invalid READY navigation".to_owned())?;
                                    let user_id = snapshot.user_id.filter(|id| *id != 0).ok_or("Invalid READY user")?;
                                    if *cancelled.borrow() { return Err("Stopped".into()); }
                                    projection.apply_ready_ref(&payload.d)?;
                                    // The list starts at the top again, and so must its ranges.
                                    window.send_replace(None);
                                    if !projection.with_snapshot(|s| s.current_user_id.as_deref().and_then(|id| id.parse().ok()) == Some(user_id)) {
                                        return Err("Invalid READY account".into());
                                    }
                                    let mut messages = ready_messages.lock_recover();
                                    messages.reset();
                                    changes.reset_epoch(|epoch, seq| {
                                        snapshot.epoch = epoch;
                                        snapshot.seq = seq;
                                        store.restore(snapshot.clone());
                                    });
                                    drop(messages);
                                    if let Some(disk) = &ready_disk {
                                        disk.submit(disk::DiskOp::Ready {
                                            owner: ready_owner,
                                            account: payload.d,
                                            navigation: Box::new(snapshot),
                                        });
                                    }
                                    Ok(())
                                })();
                                if applied.is_err() {
                                    projection.restore(Default::default());
                                    store.restore(Default::default());
                                    ready_messages.lock_recover().reset();
                                }
                                applied
                            })
                            .await
                        {
                            Ok(Ok(())) => {
                                projection_valid = true;
                                gateway_presence.settings(&account, false, false);
                                if let Some(task) = settings_task.take() { task.abort(); }
                                if account.with_snapshot(|s| s.guild_folders.is_empty() && !s.guilds.is_empty()) {
                                    let rest = session_rest.clone();
                                    let results = settings_tx.clone();
                                    let epoch = navigation.epoch();
                                    settings_task = Some(rt().spawn(async move {
                                        if let Ok(settings) = rest.user_settings().await {
                                            let _ = results.send((epoch, settings)).await;
                                        }
                                    }));
                                }

                                hub.push(pc_store::Change::GuildListInvalidated);
                            }
                            _ => session_diag.record("gateway", "decode_failed"),
                        }
                    }
                    Event::Dispatch(_) if !projection_valid => continue,
                    Event::Dispatch(payload) => {
                        if let Some(kind) = payload.t.as_deref() {
                            let voice_moved = voice.dispatch(kind, &payload.d);
                            let is_dm = payload
                                .d
                                .get("channel_id")
                                .and_then(serde_json::Value::as_str)
                                .is_some_and(|id| account.has_private_channel(id));
                            if let Some(event) =
                                notification_event(&account, kind, &payload.d, navigation.user_id(), is_dm)
                            {
                                hub.push(pc_store::Change::Notification { event });
                            }
                            // A burst is drawn once and never stored, so it rides the change.
                            if let Some(effect) = voice_channel_effect(kind, &payload.d) {
                                hub.push(pc_store::Change::VoiceChannelEffect { effect });
                            }
                            let ping = message_ping(&account, kind, &payload.d, navigation.user_id(), is_dm);
                            let changed_guild = channel_change_guild(&account, kind, &payload.d);
                            let narrow = account_delta(&account, kind, &payload.d);
                            // Sparse thread updates/deletes and unarchives depend on prior state.
                            let selected = *forum_selection.borrow();
                            let forum_activity = forum_activity::from_dispatch(&account, selected, kind, &payload.d);
                            let visibility_changes = if kind == "THREAD_LIST_SYNC" {
                                forum_activity::visibility_changes(&account, selected, &payload.d).collect::<Vec<_>>()
                            } else {
                                Vec::new()
                            };
                            let applied = account.apply_dispatch_ref(kind, &payload.d).is_ok();
                            if applied {
                                if voice_moved {
                                    voice.recheck_moved_channel(&account, &voice_access_commands);
                                }
                                voice.permissions_changed(&account, &voice_access_commands, kind);
                            }
                            if applied && matches!(kind, "USER_SETTINGS_UPDATE" | "USER_SETTINGS_PROTO_UPDATE") {
                                gateway_presence.settings(&account, payload.d.get("status").is_some(), payload.d.get("custom_status").is_some());
                            }
                            let represented = applied && narrow_account.load(std::sync::atomic::Ordering::Relaxed)
                                && (narrow_event_fully_represented(kind, &narrow)
                                    || (kind == "READY_SUPPLEMENTAL"
                                        && ready_supplemental_represented(&payload.d, &narrow)));
                            if applied {
                                if let Some(guild) = changed_guild {
                                    hub.push(pc_store::Change::ChannelsChanged { guild });
                                }
                                for change in narrow { hub.push(change); }
                                if let Some((channel, message)) = ping
                                    && account.record_ping(channel, message)
                                {
                                    hub.push(pc_store::Change::ReadStatesChanged {
                                        ids: vec![channel],
                                        all: false,
                                    });
                                }
                                let selection = forum_selection.borrow();
                                if *selection == selected {
                                    for activity in forum_activity.into_iter().chain(visibility_changes) {
                                        hub.push(pc_store::Change::ForumPostActivity { activity });
                                    }
                                }
                            }
                            if matches!(kind, "GUILD_EMOJIS_UPDATE" | "GUILD_STICKERS_UPDATE")
                                && let Some(guild) = payload
                                    .d
                                    .get("guild_id")
                                    .and_then(serde_json::Value::as_str)
                                    .and_then(|id| id.parse::<u64>().ok())
                            {
                                hub.push(pc_store::Change::GuildEmojisChanged { guild });
                            }
                            if matches!(
                                kind,
                                "GUILD_SCHEDULED_EVENT_CREATE"
                                    | "GUILD_SCHEDULED_EVENT_UPDATE"
                                    | "GUILD_SCHEDULED_EVENT_DELETE"
                                    | "GUILD_SCHEDULED_EVENT_EXCEPTIONS_CREATE"
                                    | "GUILD_SCHEDULED_EVENT_EXCEPTIONS_UPDATE"
                                    | "GUILD_SCHEDULED_EVENT_EXCEPTIONS_DELETE"
                            ) && let Some(guild) = payload
                                .d
                                .get("guild_id")
                                .and_then(serde_json::Value::as_str)
                                .and_then(|id| id.parse::<u64>().ok())
                            {
                                hub.push(pc_store::Change::ScheduledEventsChanged { guild });
                            }
                            if kind == "GUILD_MEMBER_LIST_UPDATE"
                                && let Some(guild) = payload
                                    .d
                                    .get("guild_id")
                                    .and_then(serde_json::Value::as_str)
                                    .and_then(|id| id.parse::<u64>().ok())
                            {
                                hub.push(pc_store::Change::MemberListChanged { guild });
                            }
                            if kind == "GUILD_MEMBERS_CHUNK"
                                && let Some(guild) = payload
                                    .d
                                    .get("guild_id")
                                    .and_then(serde_json::Value::as_str)
                                    .and_then(|id| id.parse::<u64>().ok())
                            {
                                let complete = account
                                    .member_sync(&guild.to_string())
                                    .is_some_and(|sync| sync.complete);
                                hub.push(pc_store::Change::MembersChanged { guild, complete });
                            }
                            if !represented && (matches!(
                                kind,
                                "GUILD_MEMBER_LIST_UPDATE"
                                    | "GUILD_MEMBER_ADD"
                                    | "GUILD_MEMBER_UPDATE"
                                    | "GUILD_MEMBER_REMOVE"
                                    | "READY_SUPPLEMENTAL"
                                    | "PRESENCE_UPDATE"
                                    | "USER_UPDATE"
                                    | "SESSIONS_REPLACE"
                                    | "USER_SETTINGS_UPDATE"
                                    | "USER_GUILD_SETTINGS_UPDATE"
                                    | "USER_SETTINGS_PROTO_UPDATE"
                                    | "CHANNEL_CREATE"
                                    | "CHANNEL_UPDATE"
                                    | "CHANNEL_DELETE"
                                    | "GUILD_CREATE"
                                    | "GUILD_UPDATE"
                                    | "GUILD_DELETE"
                                    | "GUILD_EMOJIS_UPDATE"
                                    | "GUILD_STICKERS_UPDATE"
                                    | "THREAD_LIST_SYNC"
                                    | "THREAD_MEMBERS_UPDATE"
                                    | "THREAD_MEMBER_UPDATE"
                                    | "THREAD_MEMBER_LIST_UPDATE"
                                    | "STREAM_UPDATE"
                            ) || (kind == "MESSAGE_CREATE"
                                && payload
                                    .d
                                    .get("guild_id")
                                    .is_none_or(serde_json::Value::is_null))
                                || !matches!(kind, "MESSAGE_CREATE" | "MESSAGE_UPDATE" | "MESSAGE_DELETE" | "MESSAGE_DELETE_BULK" | "MESSAGE_REACTION_ADD" | "MESSAGE_REACTION_REMOVE" | "MESSAGE_REACTION_REMOVE_ALL" | "MESSAGE_REACTION_REMOVE_EMOJI" | "TYPING_START" | "VOICE_CHANNEL_EFFECT_SEND"))
                            {
                                hub.push(pc_store::Change::AccountInvalidated);
                            }
                        }
                        if let Some(kind) = payload.t.as_deref() {
                            let open = open_channels.lock_recover();
                            if let Some(change) = typing_state_change(kind, &payload.d, navigation.user_id(), &open) {
                                hub.push(change);
                            }
                        }
                        // Message events for open channels go through the cache, so partial
                        // updates (late embeds, reactions) reach the UI as full upserts.
                        // Most message events belong to channels nobody has open; skip them
                        // before the typed parse rather than after it.
                        let closed_channel = payload
                            .d
                            .get("channel_id")
                            .and_then(serde_json::Value::as_str)
                            .and_then(|id| id.parse::<u64>().ok())
                            .is_some_and(|id| !open_channels.lock_recover().contains_key(&id));
                        if let Some(kind) = payload.t.as_deref()
                            && kind.starts_with("MESSAGE_")
                            && !closed_channel
                            && let Ok(event) =
                                pc_model::GatewayEvent::from_dispatch(kind, payload.d)
                            && let Some(channel) = event.channel_id().map(|c| c.0)
                            && open_channels.lock_recover().contains_key(&channel)
                        {
                            let poll_message = match &event { pc_model::GatewayEvent::PollVote {message_id, ..} => Some(message_id.0), _ => None };
                            let user = navigation.user_id();
                            let mut messages = message_cache.lock_recover();
                            let ops = messages.apply(event, user);
                            if !ops.is_empty() {
                                if let Some(disk) = &disk {
                                    let mut upserts = Vec::new();
                                    let mut removes = Vec::new();
                                    for op in &ops {
                                        match op {
                                            pc_store::MessageOp::Upsert { message } => {
                                                if let Ok(json) = serde_json::to_string(message.as_ref()) {
                                                    upserts.push((message.id.0, json));
                                                }
                                            }
                                            pc_store::MessageOp::Remove { id } => removes.push(*id),
                                            _ => {}
                                        }
                                    }
                                    disk.submit(disk::DiskOp::Messages { channel, upserts, removes });
                                }
                                drop(messages);
                                hub.push(pc_store::Change::Messages { channel, ops });
                                if let Some(message) = poll_message
                                    && let Some(incarnation) = open_channels.lock_recover().get(&channel).copied() {
                                    poll_refresh.request(channel, message, incarnation);
                                }
                            }
                        }
                    }
                }
            }
            gateway_ready.store(false, std::sync::atomic::Ordering::Release);
            voice.reset();
            background.shutdown().await;
            if let Some(task) = settings_task {
                task.abort();
                let _ = task.await;
            }
            session_rest.cancel();
            match gateway.await {
                Ok(Err(pc_gateway::Error::Cancelled)) => {}
                Ok(Err(pc_gateway::Error::AuthInvalid)) => {
                    session_diag.record_event(diagnostics::DiagEvent {
                        rel_ms: 0,
                        phase: "gateway",
                        attempt: None,
                        transport: "",
                        status: None,
                        close: "auth_invalid",
                        queue_len: 0,
                        outcome: "stopped",
                    });
                    hub.push(pc_store::Change::AuthInvalid)
                }
                Ok(Err(pc_gateway::Error::InvalidSession)) => {
                    // The gateway loop spent its invalid-session budget and stopped on
                    // purpose: say so, and do not let anything quietly restart it.
                    // The wording carries no server text, only the category.
                    session_diag.record_event(diagnostics::DiagEvent {
                        rel_ms: 0,
                        phase: "gateway",
                        attempt: Some(3),
                        transport: "",
                        status: None,
                        close: "invalid_session",
                        queue_len: 0,
                        outcome: "stopped",
                    });
                    hub.push(pc_store::Change::SessionInvalid {
                        reason: "Gateway stopped after repeated session rejection. \
                                 Sign in again to reconnect."
                            .into(),
                    })
                }
                Ok(Err(pc_gateway::Error::RateLimited)) => {
                    session_diag.record("gateway", "rate_limited");
                    hub.push(pc_store::Change::SessionInvalid {
                        reason: "rate_limited_4008".into(),
                    })
                }
                Ok(Err(pc_gateway::Error::Configuration(code))) => {
                    session_diag.record_event(diagnostics::DiagEvent {
                        rel_ms: 0,
                        phase: "gateway",
                        attempt: None,
                        transport: "",
                        status: Some(code),
                        close: "configuration",
                        queue_len: 0,
                        outcome: "stopped",
                    });
                    hub.push(pc_store::Change::SessionInvalid {
                        reason: format!("Gateway configuration rejected ({code})"),
                    })
                }
                Ok(Err(pc_gateway::Error::Protocol)) => {
                    session_diag.record_event(diagnostics::DiagEvent {
                        rel_ms: 0,
                        phase: "gateway",
                        attempt: None,
                        transport: "",
                        status: None,
                        close: "protocol",
                        queue_len: 0,
                        outcome: "stopped",
                    });
                    hub.push(pc_store::Change::SessionInvalid {
                        reason: "Gateway protocol error".into(),
                    })
                }
                Ok(Err(_)) | Err(_) => hub.push(pc_store::Change::SessionInvalid {
                    reason: "Gateway session stopped".into(),
                }),
                _ => {}
            }
            hub.push(pc_store::Change::Connection {
                state: pc_store::ConnectionState::Disconnected,
            });
        });
        lifecycle.session = Some(SessionTask {
            stop,
            task,
            voice_commands,
            presence_commands,
            member_requests,
        });
        Ok(())
    }
    pub fn select_member_list(&self, guild_id: u64, channel_id: u64) {
        let _guard = self.selection_lock.lock_recover();
        if self
            .account
            .select_member_list(&guild_id.to_string(), &channel_id.to_string())
        {
            // A new list starts at the top again.
            self.member_window.send_replace(None);
        }
        self.selection.send_replace(Some((guild_id, channel_id)));
        self.hub
            .push(pc_store::Change::MemberListChanged { guild: guild_id });
    }
    /// Subscribes the next rows of the selected member list; `retry` asks again for rows
    /// that never arrived. Does nothing when there is nothing to ask for.
    pub fn request_more_members(&self, retry: bool) {
        let _guard = self.selection_lock.lock_recover();
        let Some((channel, chunk, attempt)) = self.account.request_member_chunk(retry) else {
            return;
        };
        let Ok(channel_id) = channel.parse() else {
            return;
        };
        self.member_window
            .send_replace(Some(pc_gateway::MemberWindow {
                channel_id,
                chunk,
                attempt,
            }));
    }
    pub fn clear_member_list(&self) {
        let _guard = self.selection_lock.lock_recover();
        self.account.clear_member_list();
        self.selection.send_replace(None);
    }
    /// Missing users are omitted; callers can detect them by ID.
    pub fn projected_users(&self, ids: Vec<u64>) -> Vec<AccountUser> {
        self.account
            .users(&ids.iter().map(u64::to_string).collect::<Vec<_>>())
            .iter()
            .filter_map(project_user)
            .collect()
    }
    /// A single atomic read of relationships and any known profiles.
    pub fn projected_relationships(&self) -> Vec<AccountRelationship> {
        project_relationships(&self.account.relationships_snapshot())
    }
    pub fn projected_private_channels(&self) -> Vec<AccountChannel> {
        project_account(&self.account.private_channel_snapshot()).private_channels
    }
    pub fn member_list(&self) -> Option<MemberListSnapshot> {
        project_member_list(&self.account.member_list_snapshot())
    }
    /// Participants of one voice channel, ordered by user id. A guild of zero means a
    /// direct-message call, whose participants carry no guild.
    pub fn voice_states(&self, guild: u64, channel: u64) -> Vec<VoiceStateView> {
        let microphones = self.voice.microphone_states(guild, channel);
        let guild = (guild != 0).then(|| guild.to_string());
        self.account
            .voice_states(&channel.to_string())
            .iter()
            .filter(|state| state.guild_id == guild)
            .filter_map(project_voice_state)
            .map(|mut participant| {
                if let Some(speaking) = microphones.get(&participant.user_id) {
                    participant.speaking = *speaking;
                }
                participant
            })
            .collect()
    }
    /// Live screen shares in one voice channel. A private call does not set `self_stream` on
    /// its participants, so this is the only signal that someone is streaming there.
    pub fn channel_streams(&self, channel: u64) -> Vec<StreamView> {
        self.account
            .channel_streams(&channel.to_string())
            .iter()
            .map(project_stream)
            .collect()
    }
    /// Who is in one thread, or nil when the gateway has not named its roster. Only
    /// `THREAD_MEMBER_LIST_UPDATE` carries other members; the per-channel `member` object
    /// names the account alone.
    pub fn thread_roster(&self, thread: u64) -> Option<ThreadRosterView> {
        let roster = self.account.thread_roster(&thread.to_string())?;
        Some(project_thread_roster(thread, &roster))
    }
    /// Live direct-message calls, ordered by channel id.
    pub fn dm_calls(&self) -> Vec<CallView> {
        self.account
            .calls()
            .iter()
            .filter_map(project_call)
            .collect()
    }
    pub fn dm_call(&self, channel: u64) -> Option<CallView> {
        project_call(&self.account.call(&channel.to_string())?)
    }
    /// Request the complete guild member directory through gateway opcode 8.
    /// Chunks are merged into the account projection; `guild_members` reports
    /// `partial` until every chunk arrives.
    pub fn request_guild_members(&self, guild_id: u64) -> Result<(), CoreError> {
        if guild_id == 0 {
            return Err(CoreError::InvalidState {
                message: "Expected a guild ID".into(),
            });
        }
        let lifecycle = self.lifecycle.lock_recover();
        let session = lifecycle.session.as_ref().ok_or(CoreError::InvalidState {
            message: "Not connected".into(),
        })?;
        let nonce = format!(
            "{guild_id}-{}",
            self.member_nonce
                .fetch_add(1, std::sync::atomic::Ordering::Relaxed)
        );
        self.account
            .mark_member_sync_requested(&guild_id.to_string(), nonce.clone());
        session
            .member_requests
            .send_replace(Some(pc_gateway::MemberRequest {
                guild_id: std::num::NonZeroU64::new(guild_id).unwrap(),
                query: String::new(),
                limit: 0,
                nonce,
            }));
        Ok(())
    }
    pub fn guild_members(&self, guild_id: u64) -> GuildMembersSnapshot {
        self.account.with_snapshot(|s| {
            let complete = s
                .member_syncs
                .get(&guild_id.to_string())
                .is_some_and(|sync| sync.complete && !sync.truncated);
            GuildMembersSnapshot {
                guild_id,
                partial: !complete,
                known_members: s
                    .members
                    .get(&guild_id.to_string())
                    .into_iter()
                    .flat_map(|m| m.keys())
                    .filter_map(|id| project_member(s, guild_id, id))
                    .collect(),
                roles: project_guild_roles(s, guild_id),
            }
        })
    }
    /// One guild's roles, without projecting its members.
    pub fn guild_roles(&self, guild_id: u64) -> Option<Vec<MemberRole>> {
        self.account
            .with_snapshot(|s| project_guild_roles(s, guild_id))
    }
    pub fn account_projection(&self) -> AccountProjection {
        self.account.with_snapshot(project_account)
    }
    /// The signed-in user's id, without projecting the account or navigation.
    pub fn current_user_id(&self) -> Option<u64> {
        self.navigation.user_id().or_else(|| {
            self.account
                .with_snapshot(|s| s.current_user_id.as_deref().and_then(|id| id.parse().ok()))
        })
    }
    /// The account's private notes about other users, sorted by user id. Same data as
    /// `AccountProjection.notes`, without projecting the rest of the account.
    pub fn projected_user_notes(&self) -> Vec<UserNoteView> {
        self.account.with_snapshot(project_notes)
    }
    /// Every known guild channel the quick switcher can list, read under one account lock.
    /// Guilds follow the account's guild order; channels follow the sidebar order.
    pub fn quick_switcher_channels(&self) -> Vec<QuickSwitcherChannelView> {
        self.account.with_snapshot(project_quick_switcher)
    }
    /// The signed-in account's Nitro tier (`premium_type`: 0 none, 1 Classic, 2 Nitro,
    /// 3 Basic), or `None` before the gateway reports it.
    pub fn account_premium_type(&self) -> Option<u8> {
        self.account.with_snapshot(|snapshot| snapshot.premium_type)
    }
    pub fn projected_guild_channels(&self, guild: u64) -> Option<GuildChannelListing> {
        let guild_key = guild.to_string();
        // One lock for channels and streams; streams are grouped only when any exist.
        let (channels, list_received, mut streams, private) = self.account.with_snapshot(|s| {
            let channels = s.guild_channels(&guild_key)?;
            let mut streams: std::collections::HashMap<u64, Vec<StreamView>> = Default::default();
            if let Some(known) = s.guild_channels.get(&guild_key) {
                for stream in s.streams.values() {
                    if let Some(id) = stream.channel_id.as_deref()
                        && known.contains_key(id)
                        && let Ok(channel) = id.parse()
                    {
                        streams
                            .entry(channel)
                            .or_default()
                            .push(project_stream(stream));
                    }
                }
            }
            Some((
                channels,
                s.channel_lists_received.contains(&guild_key),
                streams,
                s.guild_private_channels(&guild_key),
            ))
        })?;
        Some(GuildChannelListing {
            guild_id: guild,
            list_received,
            channels: channels
                .into_iter()
                .filter_map(project_guild_channel)
                .map(|mut channel| {
                    channel.live_streams = streams.remove(&channel.id).unwrap_or_default();
                    channel.is_private = private.contains(&channel.id.to_string());
                    channel
                })
                .collect(),
        })
    }
    pub fn guild_channel_visibilities(&self, guild: u64) -> Option<Vec<ChannelVisibilityEntry>> {
        project_channel_visibilities(&self.account, guild)
    }
    /// Whether the signed-in account holds one permission bit in one channel, with channel
    /// overwrites applied. `Unknown` means the projection is incomplete, so a caller must
    /// not read it as granted.
    pub fn channel_permission(&self, channel: u64, bit: u64) -> ChannelVisibility {
        let Some(guild) = self.account.channel_guild(&channel.to_string()) else {
            return ChannelVisibility::Unknown;
        };
        match self
            .account
            .current_user_channel_permission(&guild, &channel.to_string(), bit)
        {
            pc_account::permissions::Visibility::Allowed => ChannelVisibility::Allowed,
            pc_account::permissions::Visibility::Denied => ChannelVisibility::Denied,
            pc_account::permissions::Visibility::Unknown => ChannelVisibility::Unknown,
        }
    }
    /// Permission overwrites the gateway projected for one channel, or `None` when it sent
    /// none for it. An editor must not treat that as an empty list: saving one role's
    /// permissions replaces all of them, so it would drop the ones it could not see.
    pub fn channel_permission_overwrites(
        &self,
        channel: u64,
    ) -> Option<Vec<PermissionOverwriteView>> {
        project_permission_overwrites(&self.account, channel)
    }
    /// Channels where the current user holds MANAGE_MESSAGES. Channels with an
    /// incomplete permission projection are omitted rather than assumed granted.
    pub fn guild_manageable_channels(&self, guild: u64) -> Option<Vec<u64>> {
        Some(
            self.account
                .guild_manageable_channels(&guild.to_string())?
                .iter()
                .filter_map(|id| id.parse().ok())
                .collect(),
        )
    }
    pub fn projected_user(&self, id: u64) -> Option<AccountUser> {
        self.account
            .user(&id.to_string())
            .as_ref()
            .and_then(project_user)
    }
    pub fn navigation_snapshot(&self) -> NavigationSnapshot {
        let snapshot = self.navigation.snapshot();
        NavigationSnapshot {
            epoch: snapshot.epoch,
            seq: snapshot.seq,
            user_id: snapshot.user_id,
            guilds: snapshot
                .guilds
                .into_iter()
                .map(|g| GuildSummary {
                    id: g.id,
                    name: g.name,
                })
                .collect(),
            channels: snapshot
                .channels
                .into_iter()
                .map(|c| ChannelSummary {
                    id: c.id,
                    guild_id: c.guild_id,
                    name: c.name,
                    kind: c.kind,
                })
                .collect(),
        }
    }
    pub fn begin_qr_login(&self) -> Arc<QrLogin> {
        QrLogin::start(self.ws.clone(), self.http.clone())
    }
    pub fn open_channel(&self, channel: u64) {
        let token = self
            .next_channel_generation
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        self.open_channels.lock_recover().insert(channel, token);
    }
    pub fn channel_typing_generation(&self, channel: u64) -> Option<u64> {
        self.open_channels.lock_recover().get(&channel).copied()
    }
    pub fn close_channel(&self, channel: u64) {
        let mut open = self.open_channels.lock_recover();
        open.remove(&channel);
        self.hub.clear_typing(channel);
        // Closed channels miss events; a stale merge base would show wrong reactions.
        self.messages.lock_recover().forget_channel(channel);
    }
    /// At most 256 IDs per call, preserving input order and duplicates.
    pub fn channel_read_states(
        &self,
        ids: Vec<u64>,
    ) -> Result<Vec<ChannelReadStateView>, CoreError> {
        if ids.len() > 256 {
            return Err(CoreError::InvalidState {
                message: "At most 256 channel IDs per call".into(),
            });
        }
        Ok(self.account.with_snapshot(|s| {
            ids.into_iter()
                .map(|id| project_read_state(id, s.read_states.get(&id.to_string()).cloned()))
                .collect()
        }))
    }
    /// Unread pings of every guild that has any, so a server the app has not opened yet can
    /// still show its count.
    pub fn guild_mention_counts(&self) -> Vec<GuildMentionCount> {
        self.account
            .guild_mention_counts()
            .into_iter()
            .filter_map(|(guild, count)| {
                Some(GuildMentionCount {
                    guild: guild.parse().ok()?,
                    count,
                })
            })
            .collect()
    }
    /// Acknowledge several channels in one go, so "mark all as read" reaches Discord instead
    /// of only clearing the local badge. Returns how many channels were acknowledged; a
    /// failure part-way leaves the earlier chunks applied.
    pub async fn acknowledge_bulk(&self, states: Vec<ReadStateInput>) -> Result<u32, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        let pairs: Vec<(u64, u64)> = states
            .into_iter()
            .map(|state| (state.channel_id, state.message_id))
            .collect();
        rt().spawn(async move {
            let count = rest
                .acknowledge_bulk(&pairs)
                .await
                .map_err(|e| rest_error(e, &changes))?;
            publish_acknowledged(&account, &changes, &pairs);
            Ok(count as u32)
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Marks a channel unread from the message after `cursor` (manual acknowledge).
    pub async fn mark_unread(
        &self,
        channel: u64,
        cursor: u64,
        mention_count: u32,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.mark_unread(channel, cursor, mention_count)
                .await
                .map_err(|e| rest_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn acknowledge_message(&self, channel: u64, message: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            rest.acknowledge_message(channel, message)
                .await
                .map_err(|e| rest_error(e, &changes))?;
            publish_acknowledged(&account, &changes, &[(channel, message)]);
            Ok(())
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn account_user(&self) -> Result<AccountUser, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let user = rest
                .current_user()
                .await
                .map_err(|error| rest_error(error, &changes))?;
            let id = user.id.0;
            if let Ok(value) = serde_json::to_value(&user) {
                let _ = account.apply_dispatch("USER_UPDATE", value);
                changes.push(pc_store::Change::AccountInvalidated);
            }
            Ok(account
                .with_snapshot(|s| s.user(&id.to_string()).and_then(project_user))
                .unwrap_or_else(|| user.into()))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Modify the authenticated user's profile. Only the supplied fields change.
    pub async fn modify_current_user(
        &self,
        username: Option<String>,
        global_name: Option<String>,
        avatar: Option<String>,
        clear_avatar: bool,
    ) -> Result<AccountUser, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let user = rest
                .modify_current_user(username, global_name, avatar, clear_avatar)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            let id = user.id.0;
            // A projection miss must not fail the write.
            let _ = account.apply_dispatch(
                "USER_UPDATE",
                serde_json::to_value(&user).unwrap_or_default(),
            );
            changes.push(pc_store::Change::AccountInvalidated);
            Ok(account
                .with_snapshot(|s| s.user(&id.to_string()).and_then(project_user))
                .unwrap_or_else(|| user.into()))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Modify only the supplied account settings.
    pub async fn modify_user_settings(&self, patch: UserSettingsPatch) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        let presence = self
            .lifecycle
            .lock_recover()
            .session
            .as_ref()
            .map(|s| s.presence_commands.clone());
        rt().spawn(async move {
            let patch = user_settings_patch(patch);
            let body = patch.body().map_err(|error| rest_error(error, &changes))?;
            rest.modify_user_settings_body(body.clone())
                .await
                .map_err(|error| rest_error(error, &changes))?;
            // A projection miss must not fail the write.
            let has_status = body.get("status").is_some();
            let has_custom = body.get("custom_status").is_some();
            let _ = account.apply_dispatch("USER_SETTINGS_UPDATE", body);
            if let Some(presence) = presence {
                presence.settings(&account, has_status, has_custom);
            }
            changes.push(pc_store::Change::AccountInvalidated);
            Ok(())
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Every place the account is signed in.
    pub async fn active_sessions(&self) -> Result<Vec<ActiveSessionView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.active_sessions()
                .await
                .map(|sessions| sessions.into_iter().map(project_active_session).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// End one signed-in session. The id is the hash the session list reports.
    pub async fn revoke_session(&self, session: String) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.revoke_session(&session)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Every application the account has authorized.
    pub async fn authorized_applications(
        &self,
    ) -> Result<Vec<AuthorizedApplicationView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.authorized_applications()
                .await
                .map(|apps| {
                    apps.into_iter()
                        .map(project_authorized_application)
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Revoke one authorized application.
    pub async fn revoke_authorized_application(&self, id: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.revoke_authorized_application(id)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Every application the client can launch as an embedded activity.
    pub async fn embedded_applications(
        &self,
        guild: Option<u64>,
    ) -> Result<Vec<EmbeddedApplicationView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.embedded_applications(guild)
                .await
                .map(|apps| apps.into_iter().map(project_embedded_application).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Create the invite that launches one embedded activity in a channel.
    pub async fn create_activity_invite(
        &self,
        channel: u64,
        application: u64,
        max_age: u32,
        max_uses: u32,
    ) -> Result<ActivityInviteView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_activity_invite(channel, application, max_age, max_uses)
                .await
                .map(project_activity_invite)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn read_channel_notifications(
        &self,
        guild: u64,
        channel: u64,
    ) -> Result<ChannelNotificationSettingsView, CoreError> {
        let _rest = self.rest_client()?;
        let account = self.account.clone();
        rt().spawn(async move {
            Ok(account.with_snapshot(|s| project_channel_notifications(s, guild, channel)))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    #[allow(clippy::too_many_arguments)]
    pub async fn update_channel_notifications(
        &self,
        guild: u64,
        channel: u64,
        message_notifications: Option<u64>,
        muted: Option<bool>,
        mute_config: Option<ChannelMuteConfig>,
        clear_mute_config: bool,
        suppress_everyone: Option<bool>,
        suppress_roles: Option<bool>,
    ) -> Result<ChannelNotificationSettingsView, CoreError> {
        if message_notifications.is_some_and(|level| level > 3) {
            return Err(CoreError::InvalidState {
                message: "notification level must be between 0 and 3".into(),
            });
        }
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let value = rest
                .update_channel_notifications(
                    guild,
                    channel,
                    message_notifications.map(pc_account::NotificationLevel::from_raw),
                    muted,
                    mute_config.map(channel_mute_config),
                    clear_mute_config,
                    suppress_everyone,
                    suppress_roles,
                )
                .await
                .map_err(|error| rest_error(error, &changes))?;
            let id = value.get("guild_id").and_then(|v| {
                if v.is_null() {
                    return Some(0);
                }
                v.as_str()
                    .and_then(|s| s.parse::<u64>().ok())
                    .or_else(|| v.as_u64())
            });
            if id != Some(guild) {
                return Err(CoreError::InvalidState {
                    message: "invalid guild settings response".into(),
                });
            }
            account
                .apply_dispatch("USER_GUILD_SETTINGS_UPDATE", value)
                .map_err(|_| CoreError::InvalidState {
                    message: "invalid guild settings response".into(),
                })?;
            changes.push(pc_store::Change::AccountInvalidated);
            Ok(account.with_snapshot(|s| project_channel_notifications(s, guild, channel)))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Submit one explicit relationship action against the authenticated account.
    pub async fn relationship_action(
        &self,
        user_id: u64,
        action: RelationshipAction,
        captcha: Option<CaptchaSolution>,
    ) -> Result<(), CoreError> {
        let (own_id, incoming) = self.account.with_snapshot(|snapshot| {
            (
                snapshot
                    .current_user()
                    .and_then(|u| u.id.parse::<u64>().ok()),
                snapshot.relationships.values().any(|r| {
                    r.user_id == user_id.to_string() && r.kind.is_some_and(|k| k.raw() == 3)
                }),
            )
        });
        let own_id = own_id.ok_or_else(|| CoreError::InvalidState {
            message: "Authenticated user is unavailable".into(),
        })?;
        if matches!(action, RelationshipAction::Accept) && !incoming {
            return Err(CoreError::InvalidState {
                message: "The incoming request is no longer available".into(),
            });
        }
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let result = match action {
                RelationshipAction::Add => {
                    captcha::scoped(captcha, rest.send_friend_request(own_id, user_id)).await
                }
                RelationshipAction::Accept => {
                    captcha::scoped(captcha, rest.accept_friend_request(own_id, user_id)).await
                }
                RelationshipAction::Remove => rest.remove_relationship(own_id, user_id).await,
                RelationshipAction::Block => rest.block_user(own_id, user_id).await,
                RelationshipAction::Ignore => rest.ignore_user(own_id, user_id).await,
                RelationshipAction::Unignore => rest.unignore_user(own_id, user_id).await,
            };
            result.map_err(|e| rest_error(e, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Set or clear the account's private note about one user. An empty note clears it.
    /// Returns the note the server stored.
    pub async fn set_user_note(&self, user_id: u64, note: String) -> Result<String, CoreError> {
        let own_id = self
            .account
            .with_snapshot(|s| s.current_user().and_then(|u| u.id.parse::<u64>().ok()))
            .ok_or_else(|| CoreError::InvalidState {
                message: "Authenticated user is unavailable".into(),
            })?;
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        let stored = rt()
            .spawn(async move {
                rest.set_user_note(own_id, user_id, &note)
                    .await
                    .map_err(|e| rest_error(e, &changes))
            })
            .await
            .map_err(|_| CoreError::Cancelled)??;
        // The gateway also sends USER_NOTE_UPDATE, but applying it here keeps the
        // projection current without waiting for the round trip.
        let _ = account.apply_dispatch(
            "USER_NOTE_UPDATE",
            serde_json::json!({"id": user_id.to_string(), "note": stored}),
        );
        self.hub.push(pc_store::Change::AccountInvalidated);
        Ok(stored)
    }
    /// Open a single DM without sending a message.
    pub async fn open_dm(
        &self,
        user_id: u64,
        captcha: Option<CaptchaSolution>,
    ) -> Result<AccountChannel, CoreError> {
        let (epoch, own_id) = {
            let _barrier = self.projection_barrier.lock_recover();
            let own_id = self
                .account
                .with_snapshot(|s| s.current_user().and_then(|u| u.id.parse::<u64>().ok()))
                .ok_or_else(|| CoreError::InvalidState {
                    message: "Authenticated user is unavailable".into(),
                })?;
            (self.navigation.epoch(), own_id)
        };
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let channel = rt()
            .spawn(async move {
                captcha::scoped(captcha, rest.open_dm(own_id, user_id))
                    .await
                    .map_err(|e| rest_error(e, &changes))
            })
            .await
            .map_err(|_| CoreError::Cancelled)??;
        if !channel.recipients.is_empty()
            && (channel.recipients.len() != 1 || channel.recipients[0].id.0 != user_id)
        {
            return Err(CoreError::InvalidState {
                message: "The returned conversation does not match this user".into(),
            });
        }
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return Err(CoreError::Cancelled);
        }
        self.account
            .apply_dispatch("CHANNEL_CREATE", private_channel_payload(&channel))
            .map_err(|_| CoreError::InvalidState {
                message: "Invalid conversation response".into(),
            })?;
        self.hub.push(pc_store::Change::PrivateChannelsChanged);
        Ok(private_channel_response(channel, &self.account))
    }
    pub async fn private_channels(&self) -> Result<Vec<AccountChannel>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            rest.private_channels()
                .await
                .map(|v| {
                    v.into_iter()
                        .map(|channel| private_channel_response(channel, &account))
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn guild_channels(&self, guild: u64) -> Result<Vec<AccountChannel>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_channels(guild)
                .await
                .map(|v| v.into_iter().map(Into::into).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Guild custom emoji for the picker. Unavailable emoji are included but flagged.
    pub async fn guild_emojis(&self, guild: u64) -> Result<Vec<GuildEmojiView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_emojis(guild)
                .await
                .map(|emojis| emojis.iter().map(messages::guild_emoji).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Create one guild emoji. `image` is a base64 data URI.
    pub async fn create_guild_emoji(
        &self,
        guild: u64,
        name: String,
        image: String,
        roles: Option<Vec<u64>>,
    ) -> Result<GuildEmojiView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_guild_emoji(guild, name, image, roles)
                .await
                .map(|emoji| messages::guild_emoji(&emoji))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Modify one guild emoji. At least one field is required.
    pub async fn modify_guild_emoji(
        &self,
        guild: u64,
        emoji: u64,
        name: Option<String>,
        roles: Option<Vec<u64>>,
    ) -> Result<GuildEmojiView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_guild_emoji(guild, emoji, name, roles)
                .await
                .map(|emoji| messages::guild_emoji(&emoji))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Delete one guild emoji.
    pub async fn delete_guild_emoji(&self, guild: u64, emoji: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_guild_emoji(guild, emoji)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Guild stickers that can be sent. Unavailable stickers are dropped by the transport.
    pub async fn guild_stickers(&self, guild: u64) -> Result<Vec<StickerView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_stickers(guild)
                .await
                .map(|stickers| stickers.iter().map(messages::guild_sticker).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Global sticker packs. Packs are not tied to a guild, so they are the only stickers a
    /// direct message can send.
    pub async fn sticker_packs(&self) -> Result<Vec<messages::StickerPackView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.sticker_packs()
                .await
                .map(|packs| packs.iter().map(messages::sticker_pack).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// One sticker by id, from any guild or pack. An unavailable sticker is still returned;
    /// the caller decides whether to offer it.
    pub async fn sticker(&self, sticker: u64) -> Result<messages::StickerView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.sticker(sticker)
                .await
                .map(|sticker| messages::guild_sticker(&sticker))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Preview image for a live stream key, or `None` when the CDN address is not one we accept.
    pub async fn stream_preview(&self, key: String) -> Result<Option<String>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            match rest.stream_preview(&key).await {
                Ok(url) => Ok(Some(url)),
                Err(pc_http::Error::InvalidResponse) => Ok(None),
                Err(error) => Err(rest_error(error, &changes)),
            }
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Create one guild sticker. `image` is a base64 data URI.
    pub async fn create_guild_sticker(
        &self,
        guild: u64,
        name: String,
        description: String,
        tags: String,
        image: String,
    ) -> Result<StickerView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_guild_sticker(guild, name, description, tags, image)
                .await
                .map(|sticker| messages::guild_sticker(&sticker))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Modify one guild sticker. At least one field is required.
    pub async fn modify_guild_sticker(
        &self,
        guild: u64,
        sticker: u64,
        name: Option<String>,
        description: Option<String>,
        tags: Option<String>,
    ) -> Result<StickerView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_guild_sticker(guild, sticker, name, description, tags)
                .await
                .map(|sticker| messages::guild_sticker(&sticker))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Delete one guild sticker.
    pub async fn delete_guild_sticker(&self, guild: u64, sticker: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_guild_sticker(guild, sticker)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// List the sounds the default soundboard offers.
    pub async fn default_soundboard_sounds(&self) -> Result<Vec<SoundboardSoundView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.default_soundboard_sounds()
                .await
                .map(|sounds| sounds.into_iter().map(project_soundboard_sound).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// List one guild's soundboard sounds.
    pub async fn guild_soundboard_sounds(
        &self,
        guild: u64,
    ) -> Result<Vec<SoundboardSoundView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_soundboard_sounds(guild)
                .await
                .map(|sounds| sounds.into_iter().map(project_soundboard_sound).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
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
    ) -> Result<SoundboardSoundView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_guild_soundboard_sound(guild, name, sound, volume, emoji_id, emoji_name)
                .await
                .map(project_soundboard_sound)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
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
    ) -> Result<SoundboardSoundView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_guild_soundboard_sound(guild, sound, name, volume, emoji_id, emoji_name)
                .await
                .map(project_soundboard_sound)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Delete one guild soundboard sound.
    pub async fn delete_guild_soundboard_sound(
        &self,
        guild: u64,
        sound: u64,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_guild_soundboard_sound(guild, sound)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Play one sound in a voice channel the caller is connected to.
    pub async fn send_soundboard_sound(&self, channel: u64, sound: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.send_soundboard_sound(channel, sound)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Signal typing in one channel. The caller owns debouncing.
    pub async fn send_typing(&self, channel: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.send_typing(channel)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Pin or unpin one message. Gateway/history remain authoritative for the pin list.
    pub async fn set_message_pin(
        &self,
        channel: u64,
        message: u64,
        pinned: bool,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_pin(channel, message, pinned)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Forward one loaded message into another channel. The server builds the snapshot.
    pub async fn forward_message(
        &self,
        target_channel: u64,
        source_channel: u64,
        source_message: u64,
        guild_id: Option<u64>,
        nonce: String,
    ) -> Result<MessageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let message = rest
                .forward_message(
                    target_channel,
                    source_channel,
                    source_message,
                    guild_id,
                    nonce,
                )
                .await
                .map_err(|error| rest_error(error, &changes))?;
            Ok(Projector {
                navigation: &navigation,
                account: &account,
            }
            .project(&message))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Publish one announcement message to every channel that follows it.
    pub async fn crosspost_message(
        &self,
        channel: u64,
        message: u64,
    ) -> Result<MessageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let message = rest
                .crosspost_message(channel, message)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            Ok(Projector {
                navigation: &navigation,
                account: &account,
            }
            .project(&message))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Follow one announcement channel into a target channel.
    pub async fn follow_announcement_channel(
        &self,
        channel: u64,
        webhook_channel: u64,
    ) -> Result<FollowedChannelView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.follow_announcement_channel(channel, webhook_channel)
                .await
                .map(project_followed_channel)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Every channel that follows this announcement channel.
    pub async fn channel_followers(
        &self,
        channel: u64,
    ) -> Result<Vec<ChannelFollowerView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.channel_followers(channel)
                .await
                .map(|followers| {
                    followers
                        .into_iter()
                        .map(project_channel_follower)
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Stop one channel from following this announcement channel.
    pub async fn unfollow_channel(&self, channel: u64, webhook: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.unfollow_channel(channel, webhook)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Resolve an invite without joining.
    pub async fn invite_preview(&self, code: String) -> Result<InvitePreview, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.invite_info(&code)
                .await
                .map(project_invite)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Join a guild through an invite. Gateway GUILD_CREATE remains authoritative.
    pub async fn join_invite(
        &self,
        code: String,
        captcha: Option<CaptchaSolution>,
    ) -> Result<JoinedGuild, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let hub = self.hub.clone();
        rt().spawn(async move {
            let guild = captcha::scoped(captcha, rest.join_invite(&code))
                .await
                .map_err(|error| rest_error(error, &changes))?;
            hub.push(pc_store::Change::GuildListInvalidated);
            Ok(JoinedGuild {
                id: guild.id.0,
                name: guild.name,
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Leave one guild.
    pub async fn leave_guild(&self, guild: u64) -> Result<(), CoreError> {
        let epoch = self.navigation.epoch();
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.leave_guild(guild)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)??;
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return Err(CoreError::Cancelled);
        }
        let _ = self
            .account
            .apply_dispatch("GUILD_DELETE", serde_json::json!({"id": guild.to_string()}));
        self.hub.push(pc_store::Change::GuildListInvalidated);
        Ok(())
    }
    /// Read a user's profile, optionally scoped to one guild.
    pub async fn user_profile(
        &self,
        user: u64,
        guild: Option<u64>,
    ) -> Result<UserProfileView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.user_profile(user, guild)
                .await
                .map(|value| project_profile(value, guild))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The catalog artwork for one profile effect, or `None` when the catalog has no usable
    /// effect for that SKU. A refused or missing product is not an error.
    pub async fn profile_effect(&self, sku: u64) -> Result<Option<ProfileEffectView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.profile_effect(sku)
                .await
                .map(|effect| effect.map(project_effect))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The catalog artwork for one profile frame, or `None` when the catalog has no usable frame
    /// for that SKU. A refused or missing product is not an error.
    pub async fn profile_frame(&self, sku: u64) -> Result<Option<ProfileFrameView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.profile_frame(sku)
                .await
                .map(|frame| frame.map(project_frame))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Create a group conversation with 1–9 other users.
    pub async fn create_group_dm(&self, recipients: Vec<u64>) -> Result<AccountChannel, CoreError> {
        let (epoch, own_id) = {
            let _barrier = self.projection_barrier.lock_recover();
            let own_id = self
                .account
                .with_snapshot(|s| s.current_user().and_then(|u| u.id.parse::<u64>().ok()))
                .ok_or_else(|| CoreError::InvalidState {
                    message: "Authenticated user is unavailable".into(),
                })?;
            (self.navigation.epoch(), own_id)
        };
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let channel = rt()
            .spawn(async move {
                rest.create_group_dm(own_id, &recipients)
                    .await
                    .map_err(|error| rest_error(error, &changes))
            })
            .await
            .map_err(|_| CoreError::Cancelled)??;
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return Err(CoreError::Cancelled);
        }
        self.account
            .apply_dispatch("CHANNEL_CREATE", private_channel_payload(&channel))
            .map_err(|_| CoreError::InvalidState {
                message: "Invalid conversation response".into(),
            })?;
        self.hub.push(pc_store::Change::PrivateChannelsChanged);
        Ok(channel.into())
    }
    /// Rename a group conversation and/or replace its icon. `clear_*` removes a field.
    pub async fn edit_group_dm(
        &self,
        channel: u64,
        name: Option<String>,
        clear_name: bool,
        icon: Option<String>,
        clear_icon: bool,
    ) -> Result<AccountChannel, CoreError> {
        if (name.is_some() && clear_name) || (icon.is_some() && clear_icon) {
            return Err(CoreError::InvalidState {
                message: "A field cannot be set and cleared at once".into(),
            });
        }
        let name = match (name, clear_name) {
            (Some(value), false) => Some(Some(value)),
            (None, true) => Some(None),
            _ => None,
        };
        let icon = match (icon, clear_icon) {
            (Some(value), false) => Some(Some(value)),
            (None, true) => Some(None),
            _ => None,
        };
        if name.is_none() && icon.is_none() {
            return Err(CoreError::InvalidState {
                message: "No group conversation change was supplied".into(),
            });
        }
        let is_setting_icon = icon.as_ref().is_some_and(Option::is_some);
        let epoch = self.navigation.epoch();
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let channel = rt()
            .spawn(async move {
                rest.edit_group_dm(channel, name, icon)
                    .await
                    .map_err(|error| rest_error(error, &changes))
            })
            .await
            .map_err(|_| CoreError::Cancelled)??;
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return Err(CoreError::Cancelled);
        }
        if is_setting_icon && group_dm_icon_url(channel.id.0, channel.icon.as_deref()).is_none() {
            return Err(CoreError::InvalidState {
                message: "Discord did not confirm the group icon change".into(),
            });
        }
        let mut payload = private_channel_payload(&channel);
        if clear_icon && channel.icon.is_none() {
            payload["icon"] = serde_json::Value::Null;
        }
        self.account
            .apply_dispatch("CHANNEL_UPDATE", payload)
            .map_err(|_| CoreError::InvalidState {
                message: "Invalid conversation response".into(),
            })?;
        self.hub.push(pc_store::Change::PrivateChannelsChanged);
        Ok(private_channel_response(channel, &self.account))
    }
    /// Add one recipient to a group conversation.
    pub async fn add_group_recipient(&self, channel: u64, user: u64) -> Result<(), CoreError> {
        let epoch = self.navigation.epoch();
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.add_group_recipient(channel, user)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)??;
        if !self.apply_recipient_change(channel, user, true, epoch) {
            return Err(CoreError::Cancelled);
        }
        Ok(())
    }
    /// Remove one recipient from a group conversation.
    pub async fn remove_group_recipient(&self, channel: u64, user: u64) -> Result<(), CoreError> {
        let epoch = self.navigation.epoch();
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.remove_group_recipient(channel, user)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)??;
        if !self.apply_recipient_change(channel, user, false, epoch) {
            return Err(CoreError::Cancelled);
        }
        Ok(())
    }
    /// Leave a group direct message without deleting it for the other recipients.
    pub async fn leave_group_dm(&self, channel: u64) -> Result<(), CoreError> {
        let epoch = self.navigation.epoch();
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.leave_group_dm(channel)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)??;
        self.remove_private_channel(channel, epoch)
    }
    pub async fn leave_channel(&self, channel: u64) -> Result<(), CoreError> {
        let epoch = self.navigation.epoch();
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.leave_channel(channel)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)??;
        self.remove_private_channel(channel, epoch)
    }
    /// Accept a currently pending one-to-one message request for the active account.
    pub async fn accept_message_request(&self, channel: u64) -> Result<(), CoreError> {
        let id = channel.to_string();
        let (epoch, rest) = {
            let _barrier = self.projection_barrier.lock_recover();
            let lifecycle = self.lifecycle.lock_recover();
            if lifecycle.closed {
                return Err(CoreError::Cancelled);
            }
            let navigation = self.navigation.snapshot();
            let rest = self.rest_client()?;
            if channel == 0
                || navigation.user_id.is_none_or(|user| user == 0)
                || !self
                    .account
                    .private_channel(&id)
                    .is_some_and(|channel| channel.kind == Some(1) && channel.is_message_request)
            {
                return Err(CoreError::InvalidState {
                    message: "No pending message request for this conversation".into(),
                });
            }
            (navigation.epoch, rest)
        };
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.accept_message_request(channel)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)??;
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return Err(CoreError::Cancelled);
        }
        if self.account.clear_message_request(&id) {
            self.hub.push(pc_store::Change::PrivateChannelsChanged);
        }
        Ok(())
    }
    /// Fetch one guild member with the user object.
    pub async fn guild_member(
        &self,
        guild: u64,
        user: u64,
    ) -> Result<Option<MemberView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_member(guild, user)
                .await
                .map(|member| project_fetched_member(guild, member))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Search guild members by name.
    pub async fn search_guild_members(
        &self,
        guild: u64,
        query: String,
        limit: u32,
    ) -> Result<Vec<MemberView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.search_guild_members(guild, &query, limit)
                .await
                .map(|members| {
                    members
                        .into_iter()
                        .filter_map(|member| project_fetched_member(guild, member))
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Search guild members through the route that also filters by role and join date and
    /// reports a total. The older `search_guild_members` above only takes a name and a limit.
    pub async fn member_search(
        &self,
        guild: u64,
        request: MemberSearchRequest,
    ) -> Result<MemberSearchPageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let query: pc_http::MemberSearchQuery = request.into();
        rt().spawn(async move {
            rest.member_search(guild, &query)
                .await
                .map(|page| MemberSearchPageView {
                    members: page
                        .members
                        .into_iter()
                        .filter_map(|member| project_fetched_member(guild, member))
                        .collect(),
                    total: page.total,
                    next_user_id: page.next.map(|cursor| cursor.user_id),
                    next_joined_at_ms: page.next.map(|cursor| cursor.joined_at_ms),
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Change one member's nickname and/or roles.
    pub async fn modify_guild_member(
        &self,
        guild: u64,
        user: u64,
        nick: Option<String>,
        clear_nick: bool,
        roles: Option<Vec<u64>>,
    ) -> Result<MemberView, CoreError> {
        if nick.is_some() && clear_nick {
            return Err(CoreError::InvalidState {
                message: "A nickname cannot be set and cleared at once".into(),
            });
        }
        let nick = match (nick, clear_nick) {
            (Some(value), false) => Some(Some(value)),
            (None, true) => Some(None),
            _ => None,
        };
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let member = rest
                .modify_guild_member(guild, user, nick, roles)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            project_fetched_member(guild, member).ok_or_else(|| CoreError::InvalidState {
                message: "The member response did not include a user".into(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Time a member out until `until` (ISO 8601), or clear the timeout with `None`.
    pub async fn timeout_guild_member(
        &self,
        guild: u64,
        user: u64,
        until: Option<String>,
    ) -> Result<MemberView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let member = rest
                .timeout_guild_member(guild, user, until)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            project_fetched_member(guild, member).ok_or_else(|| CoreError::InvalidState {
                message: "The member response did not include a user".into(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Server-mute and/or server-deafen one member. At least one flag is required.
    pub async fn set_member_voice_state(
        &self,
        guild: u64,
        user: u64,
        mute: Option<bool>,
        deaf: Option<bool>,
    ) -> Result<MemberView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let member = rest
                .set_member_voice_state(guild, user, mute, deaf)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            project_fetched_member(guild, member).ok_or_else(|| CoreError::InvalidState {
                message: "The member response did not include a user".into(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Move one member to another voice channel, or disconnect them with `None`.
    ///
    /// This is the member route, not the voice-state route: Discord documents the move as
    /// a `channel_id` on the member, and the voice-state route only accepts the account's
    /// own state.
    pub async fn move_member_voice(
        &self,
        guild: u64,
        user: u64,
        channel: Option<u64>,
    ) -> Result<MemberView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let member = rest
                .move_member_voice(guild, user, channel)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            project_fetched_member(guild, member).ok_or_else(|| CoreError::InvalidState {
                message: "The member response did not include a user".into(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Turn your own camera on or off. Discord negotiates screen sharing over the
    /// voice websocket, so there is no REST route for it.
    pub async fn set_self_video(&self, guild: u64, self_video: bool) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_self_video(guild, self_video)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Set the line shown under a voice channel, or clear it with `None`.
    pub async fn set_voice_channel_status(
        &self,
        channel: u64,
        status: Option<String>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_voice_channel_status(channel, status.as_deref())
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Send one emoji burst into a voice channel. `emoji_id` names a custom emoji and
    /// `emoji_name` a unicode one; exactly one of them is required.
    pub async fn send_voice_channel_effect(
        &self,
        channel: u64,
        emoji_id: Option<u64>,
        emoji_name: Option<String>,
        animation_id: u32,
    ) -> Result<(), CoreError> {
        let effect = pc_http::VoiceChannelEffect {
            emoji_id,
            emoji_name,
            animation_type: pc_http::VOICE_EFFECT_BASIC,
            animation_id,
        };
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.send_voice_channel_effect(channel, &effect)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Ask for the microphone on a stage channel, or withdraw the request with `None`.
    pub async fn request_to_speak(
        &self,
        guild: u64,
        channel: u64,
        timestamp: Option<String>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.request_to_speak(guild, channel, timestamp)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Clear one member's request to speak, which is how a moderator grants the microphone.
    pub async fn request_to_speak_for(
        &self,
        guild: u64,
        channel: u64,
        user: u64,
        timestamp: Option<String>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.request_to_speak_for(guild, channel, user, timestamp)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Move one member between the audience and the speakers of a stage channel.
    /// `suppressed` true puts them in the audience, false makes them a speaker.
    pub async fn set_voice_suppressed(
        &self,
        guild: u64,
        user: u64,
        suppressed: bool,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_voice_suppressed(guild, user, suppressed)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Move the signed-in member between the audience and the speakers of a stage channel.
    /// Suppressing yourself always works (declining an invite); unsuppressing yourself
    /// accepts an open invite or, with `MUTE_MEMBERS`, makes you a speaker.
    pub async fn set_self_voice_suppressed(
        &self,
        guild: u64,
        suppressed: bool,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_self_voice_suppressed(guild, suppressed)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Remove one member from a guild.
    pub async fn kick_guild_member(&self, guild: u64, user: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.kick_guild_member(guild, user)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Add one role to one member, leaving their other roles alone.
    pub async fn add_guild_member_role(
        &self,
        guild: u64,
        user: u64,
        role: u64,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.add_guild_member_role(guild, user, role)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Remove one role from one member, leaving their other roles alone.
    pub async fn remove_guild_member_role(
        &self,
        guild: u64,
        user: u64,
        role: u64,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.remove_guild_member_role(guild, user, role)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Ban one user from a guild.
    pub async fn ban_guild_member(
        &self,
        guild: u64,
        user: u64,
        delete_message_seconds: Option<u32>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.ban_guild_member(guild, user, delete_message_seconds)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Remove a guild ban.
    pub async fn unban_guild_member(&self, guild: u64, user: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.unban_guild_member(guild, user)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Create one guild role. Every field is optional.
    pub async fn create_guild_role(
        &self,
        guild: u64,
        name: Option<String>,
        color: Option<u64>,
        hoist: Option<bool>,
        mentionable: Option<bool>,
    ) -> Result<GuildRoleView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_guild_role(guild, name, color, hoist, mentionable)
                .await
                .map(project_guild_role)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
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
    ) -> Result<GuildRoleView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_guild_role(guild, role, name, color, hoist, mentionable, permissions)
                .await
                .map(project_guild_role)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Delete one guild role.
    pub async fn delete_guild_role(&self, guild: u64, role: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_guild_role(guild, role)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Reorder guild roles. The response is the guild's full role list.
    pub async fn modify_guild_role_positions(
        &self,
        guild: u64,
        positions: Vec<GuildRolePosition>,
    ) -> Result<Vec<GuildRoleView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let positions = positions
                .into_iter()
                .map(|entry| (entry.id, entry.position))
                .collect();
            rest.modify_guild_role_positions(guild, positions)
                .await
                .map(|roles| roles.into_iter().map(project_guild_role).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// How many members each role has, highest role id first.
    pub async fn guild_role_member_counts(
        &self,
        guild: u64,
    ) -> Result<Vec<RoleMemberCountView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_role_member_counts(guild)
                .await
                .map(|counts| {
                    counts
                        .into_iter()
                        .map(|(role_id, count)| RoleMemberCountView { role_id, count })
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// List one guild's AutoModeration rules.
    pub async fn automod_rules(&self, guild: u64) -> Result<Vec<AutoModRuleView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.automod_rules(guild)
                .await
                .map(|rules| rules.into_iter().map(project_automod_rule).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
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
    ) -> Result<AutoModRuleView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_automod_rule(
                guild,
                name,
                event_type,
                trigger_type,
                keyword_filter,
                regex_patterns,
                presets,
                allow_list,
                mention_limit,
                block_message,
                alert_channel,
                timeout_seconds,
                exempt_roles,
                exempt_channels,
                enabled,
            )
            .await
            .map(project_automod_rule)
            .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Enable or disable one rule, and optionally rename it. At least one field is required.
    pub async fn modify_automod_rule(
        &self,
        guild: u64,
        rule: u64,
        enabled: Option<bool>,
        name: Option<String>,
    ) -> Result<AutoModRuleView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_automod_rule(guild, rule, enabled, name)
                .await
                .map(project_automod_rule)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Delete one rule.
    pub async fn delete_automod_rule(&self, guild: u64, rule: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_automod_rule(guild, rule)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// List one guild's scheduled events.
    pub async fn guild_scheduled_events(
        &self,
        guild: u64,
    ) -> Result<Vec<ScheduledEventView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_scheduled_events(guild)
                .await
                .map(|events| {
                    events
                        .into_iter()
                        .map(project_scheduled_event)
                        .collect::<Vec<_>>()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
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
        recurrence_rule: Option<RecurrenceRuleView>,
    ) -> Result<ScheduledEventView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_guild_scheduled_event(
                guild,
                name,
                description,
                scheduled_start_time,
                scheduled_end_time,
                entity_type,
                channel,
                location,
                image,
                recurrence_rule.map(into_recurrence_rule),
            )
            .await
            .map(project_scheduled_event)
            .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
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
        recurrence_rule: Option<RecurrenceRuleView>,
    ) -> Result<ScheduledEventView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_guild_scheduled_event(
                guild,
                event,
                name,
                description,
                scheduled_start_time,
                scheduled_end_time,
                status,
                channel,
                location,
                image,
                clear_image,
                recurrence_rule.map(into_recurrence_rule),
            )
            .await
            .map(project_scheduled_event)
            .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Delete one event.
    pub async fn delete_guild_scheduled_event(
        &self,
        guild: u64,
        event: u64,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_guild_scheduled_event(guild, event)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The occurrences of a recurring event that were cancelled or moved.
    pub async fn guild_scheduled_event_exceptions(
        &self,
        guild: u64,
        event: u64,
    ) -> Result<Vec<ScheduledEventExceptionView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_scheduled_event_exceptions(guild, event)
                .await
                .map(|list| {
                    list.into_iter()
                        .map(project_scheduled_event_exception)
                        .collect::<Vec<_>>()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Cancel one occurrence of a recurring event, or move it to a new time.
    pub async fn create_guild_scheduled_event_exception(
        &self,
        guild: u64,
        event: u64,
        scheduled_start_time: Option<String>,
        scheduled_end_time: Option<String>,
        is_canceled: bool,
    ) -> Result<ScheduledEventExceptionView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_guild_scheduled_event_exception(
                guild,
                event,
                scheduled_start_time,
                scheduled_end_time,
                is_canceled,
            )
            .await
            .map(project_scheduled_event_exception)
            .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Change one existing exception.
    pub async fn modify_guild_scheduled_event_exception(
        &self,
        guild: u64,
        event: u64,
        exception: u64,
        scheduled_start_time: Option<String>,
        scheduled_end_time: Option<String>,
        is_canceled: bool,
    ) -> Result<ScheduledEventExceptionView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_guild_scheduled_event_exception(
                guild,
                event,
                exception,
                scheduled_start_time,
                scheduled_end_time,
                is_canceled,
            )
            .await
            .map(project_scheduled_event_exception)
            .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Drop one exception, which puts the occurrence back on its original schedule.
    pub async fn delete_guild_scheduled_event_exception(
        &self,
        guild: u64,
        event: u64,
        exception: u64,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_guild_scheduled_event_exception(guild, event, exception)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// List the users interested in one event.
    pub async fn guild_scheduled_event_users(
        &self,
        guild: u64,
        event: u64,
    ) -> Result<Vec<AccountUser>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_scheduled_event_users(guild, event)
                .await
                .map(|users| users.into_iter().map(AccountUser::from).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Read one guild's welcome screen. A guild without one returns an empty screen.
    pub async fn guild_welcome_screen(&self, guild: u64) -> Result<WelcomeScreenView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_welcome_screen(guild)
                .await
                .map(project_welcome_screen)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Replace one guild's welcome screen. An empty description and no channels disables it.
    pub async fn modify_guild_welcome_screen(
        &self,
        guild: u64,
        description: Option<String>,
        channels: Vec<WelcomeChannelView>,
        enabled: bool,
    ) -> Result<WelcomeScreenView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let channels = channels
                .into_iter()
                .map(|channel| pc_model::WelcomeChannel {
                    channel_id: pc_model::Snowflake(channel.channel_id),
                    description: channel.description,
                    emoji_id: channel.emoji_id.map(pc_model::Snowflake),
                    emoji_name: channel.emoji_name,
                })
                .collect();
            rest.modify_guild_welcome_screen(guild, description, channels, enabled)
                .await
                .map(project_welcome_screen)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The guild's discovery metadata, or `None` when the guild is not discoverable.
    pub async fn guild_discovery(
        &self,
        guild: u64,
    ) -> Result<Option<GuildDiscoveryView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_discovery(guild)
                .await
                .map(|discovery| discovery.map(project_guild_discovery))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The discovery categories the guild is listed under.
    pub async fn guild_discovery_categories(
        &self,
        guild: u64,
    ) -> Result<Vec<DiscoveryCategoryView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_discovery_categories(guild)
                .await
                .map(|categories| {
                    categories
                        .into_iter()
                        .map(project_discovery_category)
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The guilds a discovery category lists, with the paging the route accepts.
    pub async fn discovery_guilds(
        &self,
        category: u64,
        offset: Option<u64>,
        limit: Option<u64>,
    ) -> Result<Vec<DiscoveryGuildView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.discovery_guilds(category, offset, limit)
                .await
                .map(|guilds| guilds.into_iter().map(project_discovery_guild).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Whether the guild satisfies the requirements to be listed.
    pub async fn guild_discovery_valid(&self, guild: u64) -> Result<bool, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_discovery_valid(guild)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The guild's onboarding configuration, or `None` when the guild has none.
    pub async fn guild_onboarding(
        &self,
        guild: u64,
    ) -> Result<Option<GuildOnboardingView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_onboarding(guild)
                .await
                .map(|onboarding| onboarding.map(project_guild_onboarding))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Replace the guild's onboarding configuration.
    pub async fn modify_guild_onboarding(
        &self,
        guild: u64,
        enabled: bool,
        default_channel_ids: Vec<u64>,
        prompts: Vec<OnboardingPromptView>,
        mode: u8,
    ) -> Result<GuildOnboardingView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let prompts = prompts
                .into_iter()
                .map(|prompt| pc_http::OnboardingPrompt {
                    id: prompt.id.map(pc_model::Snowflake),
                    title: prompt.title,
                    single_select: prompt.single_select,
                    required: prompt.required,
                    in_onboarding: prompt.in_onboarding,
                    options: prompt
                        .options
                        .into_iter()
                        .map(|option| pc_http::OnboardingPromptOption {
                            id: option.id.map(pc_model::Snowflake),
                            title: option.title,
                            description: option.description,
                            channel_ids: option
                                .channel_ids
                                .into_iter()
                                .map(pc_model::Snowflake)
                                .collect(),
                            role_ids: option
                                .role_ids
                                .into_iter()
                                .map(pc_model::Snowflake)
                                .collect(),
                            emoji_id: option.emoji_id.map(pc_model::Snowflake),
                            emoji_name: option.emoji_name,
                        })
                        .collect(),
                })
                .collect();
            rest.modify_guild_onboarding(guild, enabled, default_channel_ids, prompts, mode)
                .await
                .map(project_guild_onboarding)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Answer the guild's onboarding prompts as the current member. The core reads the form
    /// first, so an unknown prompt or option is refused before anything is sent.
    pub async fn submit_guild_onboarding(
        &self,
        guild: u64,
        answers: Vec<OnboardingAnswerView>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let answers = answers
                .into_iter()
                .map(|answer| pc_http::OnboardingAnswer {
                    prompt_id: answer.prompt_id,
                    option_ids: answer.option_ids,
                })
                .collect();
            rest.submit_guild_onboarding(guild, answers)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Every integration the guild has. Discord does not let a client add one.
    /// Remove one integration from the guild. Discord does not let a client add one, so this
    /// is the only write the surface has.
    pub async fn delete_guild_integration(
        &self,
        guild: u64,
        integration: u64,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_guild_integration(guild, integration)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn guild_integrations(
        &self,
        guild: u64,
    ) -> Result<Vec<GuildIntegrationView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_integrations(guild)
                .await
                .map(|integrations| {
                    integrations
                        .into_iter()
                        .map(project_guild_integration)
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// One guild's vanity invite. A guild that has never claimed one reports no code.
    pub async fn guild_vanity_url(&self, guild: u64) -> Result<GuildVanityUrlView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_vanity_url(guild)
                .await
                .map(project_guild_vanity_url)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Claim or change one guild's vanity code.
    pub async fn modify_guild_vanity_url(
        &self,
        guild: u64,
        code: String,
    ) -> Result<GuildVanityUrlView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_guild_vanity_url(guild, &code)
                .await
                .map(project_guild_vanity_url)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// One page of join requests in the given status. `after` pages forward by request id.
    pub async fn guild_join_requests(
        &self,
        guild: u64,
        status: JoinRequestStatusView,
        limit: Option<u32>,
        after: Option<String>,
    ) -> Result<Vec<GuildJoinRequestView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_join_requests(guild, status.into(), limit, after.as_deref())
                .await
                .map(|requests| {
                    requests
                        .into_iter()
                        .map(project_join_request)
                        .collect::<Vec<_>>()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Read one join request.
    pub async fn guild_join_request(
        &self,
        guild: u64,
        request: String,
    ) -> Result<GuildJoinRequestView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_join_request(guild, &request)
                .await
                .map(project_join_request)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Approve or reject one join request and return the updated request.
    pub async fn action_guild_join_request(
        &self,
        guild: u64,
        request: String,
        action: JoinRequestActionView,
    ) -> Result<GuildJoinRequestView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.action_guild_join_request(guild, &request, action.into())
                .await
                .map(project_join_request)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Delete one join request, which withdraws it without an approval or a rejection.
    pub async fn delete_guild_join_request(
        &self,
        guild: u64,
        request: String,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_guild_join_request(guild, &request)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// One guild template by its code.
    pub async fn guild_template(&self, code: String) -> Result<GuildTemplateView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_template(code)
                .await
                .map(project_guild_template)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Every template the guild has.
    pub async fn guild_templates(&self, guild: u64) -> Result<Vec<GuildTemplateView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_templates(guild)
                .await
                .map(|templates| templates.into_iter().map(project_guild_template).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Create a guild from a template. Returns the new guild's id.
    pub async fn create_guild_from_template(
        &self,
        code: String,
        name: String,
        icon: Option<String>,
    ) -> Result<u64, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_guild_from_template(code, name, icon)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Create a guild from scratch. Returns the new guild's id; the guild itself arrives
    /// through the gateway, so nothing is projected here.
    pub async fn create_guild(&self, name: String, icon: Option<String>) -> Result<u64, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_guild(&name, icon.as_deref())
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Read the stage instance of one stage channel, if it is live.
    pub async fn stage_instance(
        &self,
        channel: u64,
    ) -> Result<Option<StageInstanceView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.stage_instance(channel)
                .await
                .map(|instance| instance.map(project_stage_instance))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Start a stage instance in one stage channel.
    pub async fn create_stage_instance(
        &self,
        channel: u64,
        topic: String,
        privacy_level: Option<u8>,
        send_start_notification: Option<bool>,
    ) -> Result<StageInstanceView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_stage_instance(channel, topic, privacy_level, send_start_notification)
                .await
                .map(project_stage_instance)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Modify the topic or privacy level of one stage instance.
    pub async fn modify_stage_instance(
        &self,
        channel: u64,
        topic: Option<String>,
        privacy_level: Option<u8>,
    ) -> Result<StageInstanceView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_stage_instance(channel, topic, privacy_level)
                .await
                .map(project_stage_instance)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// End the stage instance of one stage channel.
    pub async fn delete_stage_instance(&self, channel: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_stage_instance(channel)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// List the global commands of one application.
    pub async fn global_application_commands(
        &self,
        application: u64,
    ) -> Result<Vec<ApplicationCommandView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.global_application_commands(application)
                .await
                .map(|commands| {
                    commands
                        .into_iter()
                        .map(project_application_command)
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The badge catalog of one user, or of the authenticated account when `user` is `None`.
    pub async fn user_badges(&self, user: Option<u64>) -> Result<Vec<UserBadgeView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.user_badges(user)
                .await
                .map(|badges| badges.into_iter().map(project_user_badge).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn editable_badges(&self) -> Result<Vec<UserBadgeView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.editable_badges()
                .await
                .map(|badges| badges.into_iter().map(project_user_badge).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Ring the other side of a direct-message call. `recipient` names one member of a group
    /// conversation; `None` rings everyone in it.
    pub async fn ring_call(&self, channel: u64, recipient: Option<u64>) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.ring_call(channel, recipient)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Stop ringing a direct-message call.
    pub async fn stop_ringing(&self, channel: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.stop_ringing(channel)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Write the account's own badge display settings.
    pub async fn save_badge_settings(
        &self,
        settings: BadgeSettingsView,
    ) -> Result<BadgeSettingsView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.save_badge_settings(badge_settings(settings))
                .await
                .map(project_badge_settings)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The public profile of one guild: its description, brand colour, badges and counts.
    pub async fn guild_profile(&self, guild: u64) -> Result<GuildProfileView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_profile(guild)
                .await
                .map(project_guild_profile)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Every command available in one channel, in a single request. A guild channel passes
    /// its guild; a direct message passes `None` and is resolved by channel alone.
    pub async fn application_command_index(
        &self,
        channel: u64,
        guild: Option<u64>,
    ) -> Result<Vec<ApplicationCommandView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.application_command_index(channel, guild)
                .await
                .map(|commands| {
                    commands
                        .into_iter()
                        .map(project_application_command)
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// List the commands one application registered in one guild.
    pub async fn guild_application_commands(
        &self,
        application: u64,
        guild: u64,
    ) -> Result<Vec<ApplicationCommandView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_application_commands(application, guild)
                .await
                .map(|commands| {
                    commands
                        .into_iter()
                        .map(project_application_command)
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Invoke one command. `options_json` is a JSON array; the response body comes back
    /// as compact JSON.
    pub async fn invoke_application_command(
        &self,
        application: u64,
        guild: Option<u64>,
        channel: u64,
        command: u64,
        options_json: String,
    ) -> Result<String, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let options: serde_json::Value =
            serde_json::from_str(&options_json).map_err(|_| CoreError::InvalidState {
                message: "invalid command options".into(),
            })?;
        rt().spawn(async move {
            rest.invoke_application_command(application, guild, channel, command, options)
                .await
                .map(|body| body.to_string())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Ask an application for autocomplete suggestions for one focused option.
    /// `options_json` is a JSON array of the options already filled in; `value_json` is the
    /// focused option's current text. The returned choices keep their JSON value as text.
    #[allow(clippy::too_many_arguments)]
    pub async fn autocomplete_application_command(
        &self,
        application: u64,
        guild: Option<u64>,
        channel: u64,
        command: u64,
        options_json: String,
        focused: String,
        value_json: String,
    ) -> Result<Vec<CommandChoiceView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let options: serde_json::Value =
            serde_json::from_str(&options_json).map_err(|_| CoreError::InvalidState {
                message: "invalid command options".into(),
            })?;
        let value: serde_json::Value =
            serde_json::from_str(&value_json).map_err(|_| CoreError::InvalidState {
                message: "invalid autocomplete value".into(),
            })?;
        rt().spawn(async move {
            rest.autocomplete_application_command(
                application,
                guild,
                channel,
                command,
                options,
                &focused,
                value,
            )
            .await
            .map(|choices| {
                choices
                    .into_iter()
                    .map(|choice| CommandChoiceView {
                        name: choice.name,
                        value: command_choice_text(&choice.value),
                    })
                    .collect()
            })
            .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// One page of guild bans, newest first. `before` is the last user ID of the
    /// previous page.
    pub async fn guild_bans(
        &self,
        guild: u64,
        limit: u32,
        before: Option<u64>,
    ) -> Result<Vec<GuildBanView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_bans(guild, limit, before)
                .await
                .map(|bans| {
                    bans.into_iter()
                        .map(|ban| GuildBanView {
                            user: ban.user.into(),
                            reason: ban.reason,
                        })
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// One page of the guild audit log, newest first. Every filter is optional; `before`
    /// is the last entry ID of the previous page.
    pub async fn guild_audit_log(
        &self,
        guild: u64,
        limit: u32,
        filter: AuditLogFilterView,
    ) -> Result<AuditLogPageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_audit_log(guild, limit, &filter.into())
                .await
                .map(|page| AuditLogPageView {
                    entries: page
                        .audit_log_entries
                        .into_iter()
                        .map(project_audit_log_entry)
                        .collect(),
                    users: page.users.into_iter().map(Into::into).collect(),
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Edit one guild channel's basic settings. `clear_topic` removes the topic.
    pub async fn edit_channel(
        &self,
        channel: u64,
        name: Option<String>,
        topic: Option<String>,
        clear_topic: bool,
        slowmode: Option<u32>,
        nsfw: Option<bool>,
    ) -> Result<AccountChannel, CoreError> {
        if topic.is_some() && clear_topic {
            return Err(CoreError::InvalidState {
                message: "A topic cannot be set and cleared at once".into(),
            });
        }
        let topic = match (topic, clear_topic) {
            (Some(value), false) => Some(Some(value)),
            (None, true) => Some(None),
            _ => None,
        };
        let epoch = self.navigation.epoch();
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let channel = rt()
            .spawn(async move {
                rest.edit_channel(channel, name, topic, slowmode, nsfw)
                    .await
                    .map_err(|error| rest_error(error, &changes))
            })
            .await
            .map_err(|_| CoreError::Cancelled)??;
        let channel = pc_model::Channel {
            nsfw: channel.nsfw.or(nsfw),
            ..channel
        };
        let guild = channel.guild_id.map(|id| id.0);
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return Err(CoreError::Cancelled);
        }
        if let Some(guild) = guild {
            let _ = self.account.apply_dispatch(
                "CHANNEL_UPDATE",
                serde_json::to_value(&channel).unwrap_or_default(),
            );
            self.hub.push(pc_store::Change::ChannelsChanged { guild });
        }
        Ok(channel.into())
    }
    /// Create one guild channel.
    pub async fn create_guild_channel(
        &self,
        guild: u64,
        name: String,
        kind: u32,
        parent: Option<u64>,
        topic: Option<String>,
        region: Option<String>,
    ) -> Result<AccountChannel, CoreError> {
        let kind = u8::try_from(kind).map_err(|_| CoreError::InvalidState {
            message: "Invalid channel kind".into(),
        })?;
        let epoch = self.navigation.epoch();
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let channel = rt()
            .spawn(async move {
                rest.create_guild_channel(guild, name, kind, parent, topic, region)
                    .await
                    .map_err(|error| rest_error(error, &changes))
            })
            .await
            .map_err(|_| CoreError::Cancelled)??;
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return Err(CoreError::Cancelled);
        }
        let _ = self.account.apply_dispatch(
            "CHANNEL_CREATE",
            serde_json::to_value(&channel).unwrap_or_default(),
        );
        self.hub.push(pc_store::Change::ChannelsChanged { guild });
        Ok(channel.into())
    }
    /// Delete one guild channel or thread.
    pub async fn delete_channel(&self, channel: u64) -> Result<(), CoreError> {
        let guild = self.account.with_snapshot(|s| {
            s.guild_channels
                .iter()
                .find(|(_, channels)| channels.contains_key(&channel.to_string()))
                .and_then(|(guild, _)| guild.parse::<u64>().ok())
        });
        let epoch = self.navigation.epoch();
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_channel(channel)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)??;
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return Err(CoreError::Cancelled);
        }
        let _ = self.account.apply_dispatch(
            "CHANNEL_DELETE",
            serde_json::json!({"id": channel.to_string()}),
        );
        if let Some(guild) = guild {
            self.hub.push(pc_store::Change::ChannelsChanged { guild });
        }
        Ok(())
    }
    /// Replace one channel permission overwrite. `kind` is 0 for a role and 1 for
    /// a member; at least one of `allow` and `deny` must be supplied.
    pub async fn set_channel_permission_overwrite(
        &self,
        channel: u64,
        target: u64,
        kind: u64,
        allow: Option<String>,
        deny: Option<String>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_channel_permission_overwrite(channel, target, kind, allow, deny)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Remove one channel permission overwrite.
    pub async fn delete_channel_permission_overwrite(
        &self,
        channel: u64,
        target: u64,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_channel_permission_overwrite(channel, target)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The webhooks a channel owns. The token is a credential and is never logged.
    pub async fn channel_webhooks(&self, channel: u64) -> Result<Vec<WebhookView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.channel_webhooks(channel)
                .await
                .map(|webhooks| webhooks.iter().map(project_webhook).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Create one channel webhook. `avatar` is a base64 data URI.
    pub async fn create_channel_webhook(
        &self,
        channel: u64,
        name: String,
        avatar: Option<String>,
    ) -> Result<WebhookView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_channel_webhook(channel, name, avatar)
                .await
                .map(|webhook| project_webhook(&webhook))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Delete one webhook.
    pub async fn delete_webhook(&self, webhook: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_webhook(webhook)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Every webhook in a guild, across all its channels. The token is a credential and is
    /// never logged.
    pub async fn guild_webhooks(&self, guild: u64) -> Result<Vec<WebhookView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_webhooks(guild)
                .await
                .map(|webhooks| webhooks.iter().map(project_webhook).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Rename a webhook, move it to another channel, or replace its avatar. Every field is
    /// optional and an absent one is left alone.
    pub async fn modify_webhook(
        &self,
        webhook: u64,
        name: Option<String>,
        channel: Option<u64>,
        avatar: Option<String>,
    ) -> Result<WebhookView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.modify_webhook(webhook, name, channel, avatar)
                .await
                .map(|webhook| project_webhook(&webhook))
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Explicit membership mutation; callers must validate the thread's guild and parent context.
    pub async fn thread_membership(
        &self,
        thread: u64,
        kind: u32,
        join: bool,
    ) -> Result<(), CoreError> {
        if thread == 0 || ![10, 11, 12].contains(&kind) {
            return Err(CoreError::InvalidState {
                message: "Expected a thread".into(),
            });
        }
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let result = if join {
                rest.join_thread(thread).await
            } else {
                rest.leave_thread(thread).await
            };
            result.map_err(|error| match error {
                pc_http::thread_actions::ThreadActionError::InvalidInput => {
                    CoreError::InvalidState {
                        message: "Invalid thread".into(),
                    }
                }
                pc_http::thread_actions::ThreadActionError::Http(error) => {
                    rest_error(error, &changes)
                }
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Create a thread from a message in a confirmed guild text or announcement parent.
    pub async fn create_thread_from_message(
        &self,
        parent: u64,
        parent_kind: u32,
        message: u64,
        name: String,
        archive: Option<u16>,
        slowmode: Option<u32>,
    ) -> Result<AccountChannel, CoreError> {
        let kind = match parent_kind {
            0 => pc_http::thread_actions::ThreadParent::Text,
            5 => pc_http::thread_actions::ThreadParent::Announcement,
            _ => {
                return Err(CoreError::InvalidState {
                    message: "Expected a text or announcement parent".into(),
                });
            }
        };
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.create_thread_from_message(parent, kind, message, &name, archive, slowmode)
                .await
                .map(Into::into)
                .map_err(|error| match error {
                    pc_http::thread_actions::ThreadActionError::InvalidInput => {
                        CoreError::InvalidState {
                            message: "Invalid thread creation".into(),
                        }
                    }
                    pc_http::thread_actions::ThreadActionError::Http(error) => {
                        rest_error(error, &changes)
                    }
                })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// One explicit edit at a time. Server permissions and response are authoritative.
    pub async fn edit_thread(
        &self,
        thread: u64,
        kind: u32,
        name: Option<String>,
        archived: Option<bool>,
    ) -> Result<AccountChannel, CoreError> {
        if thread == 0 || ![10, 11, 12].contains(&kind) || name.is_some() == archived.is_some() {
            return Err(CoreError::InvalidState {
                message: "Expected one edit for a thread".into(),
            });
        }
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            let result = match (name, archived) {
                (Some(name), None) => rest.rename_thread(thread, &name).await,
                (None, Some(value)) => rest.archive_thread(thread, value).await,
                _ => unreachable!(),
            };
            result.map(Into::into).map_err(|error| match error {
                pc_http::thread_actions::ThreadActionError::InvalidInput => {
                    CoreError::InvalidState {
                        message: "Invalid thread edit".into(),
                    }
                }
                pc_http::thread_actions::ThreadActionError::Http(error) => {
                    rest_error(error, &changes)
                }
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn active_threads(
        &self,
        guild: u64,
        parent: u64,
    ) -> Result<Vec<AccountChannel>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.active_threads(guild, parent)
                .await
                .map(|v| v.into_iter().map(Into::into).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn public_archived_threads(
        &self,
        parent: u64,
        before: Option<String>,
        limit: u32,
    ) -> Result<ArchivedThreadPageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.public_archived_threads(parent, before.as_deref(), limit)
                .await
                .map(Into::into)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn joined_private_archived_threads(
        &self,
        parent: u64,
        before: Option<u64>,
        limit: u32,
    ) -> Result<ArchivedThreadPageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.joined_private_archived_threads(parent, before, limit)
                .await
                .map(Into::into)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The newest cached page for a channel, read from disk without any network request.
    /// Empty when nothing is cached. Callers show it, then reconcile with `channel_messages`.
    pub async fn cached_channel_messages(&self, channel: u64, limit: u32) -> Vec<MessageView> {
        // A session whose cache owner change failed reads no history at all: the
        // database may still hold the previous account's rows.
        if !self.cache_enabled.load(std::sync::atomic::Ordering::SeqCst) {
            return Vec::new();
        }
        let Some(disk) = self.account_cache.get().map(|(cache, _)| cache.clone()) else {
            return Vec::new();
        };
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn_blocking(move || {
            let projector = Projector {
                navigation: &navigation,
                account: &account,
            };
            disk.messages(channel, limit as usize)
                .into_iter()
                .filter_map(|(_, json)| serde_json::from_str::<pc_model::Message>(&json).ok())
                .map(|m| projector.project(&m))
                .collect()
        })
        .await
        .unwrap_or_default()
    }
    pub async fn channel_history_page(
        &self,
        channel: u64,
        before: Option<u64>,
        limit: u32,
    ) -> Result<HistoryPage, CoreError> {
        self.message_snapshot(channel, MessageCursor::Before(before), limit)
            .await
    }
    pub async fn channel_messages(
        &self,
        channel: u64,
        before: Option<u64>,
        limit: u32,
    ) -> Result<Vec<MessageView>, CoreError> {
        self.message_snapshot(channel, MessageCursor::Before(before), limit)
            .await
            .map(|page| page.messages)
    }
    pub async fn channel_messages_after(
        &self,
        channel: u64,
        after: u64,
        limit: u32,
    ) -> Result<Vec<MessageView>, CoreError> {
        self.message_snapshot(channel, MessageCursor::After(after), limit)
            .await
            .map(|page| page.messages)
    }
    pub async fn channel_messages_around(
        &self,
        channel: u64,
        around: u64,
        limit: u32,
    ) -> Result<Vec<MessageView>, CoreError> {
        self.message_snapshot(channel, MessageCursor::Around(around), limit)
            .await
            .map(|page| page.messages)
    }
    pub async fn search_messages(
        &self,
        id: u64,
        guild: bool,
        query: SearchRequest,
    ) -> Result<SearchPage, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let query = search_query(query);
            let page = if guild {
                rest.search_guild(id, &query).await
            } else {
                rest.search_channel(id, &query).await
            }
            .map_err(|e| rest_error(e, &changes))?;
            let projector = Projector {
                navigation: &navigation,
                account: &account,
            };
            Ok(SearchPage {
                total_results: page.total_results,
                consumed_count: page.messages.len() as u32,
                messages: page
                    .messages
                    .iter()
                    .flatten()
                    .filter(|m| m.hit)
                    .map(|m| projector.project(&m.message))
                    .collect(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn channel_pins(&self, channel: u64) -> Result<Vec<MessageView>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let messages = rest
                .pins(channel)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            let projector = Projector {
                navigation: &navigation,
                account: &account,
            };
            Ok(messages
                .iter()
                .map(|message| projector.project(message))
                .collect())
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Pin one message in a channel.
    pub async fn pin_message(&self, channel: u64, message: u64) -> Result<(), CoreError> {
        if channel == 0 || message == 0 {
            return Err(CoreError::InvalidState {
                message: "Expected a channel and message ID".into(),
            });
        }
        self.set_message_pin(channel, message, true).await
    }
    /// Unpin one message in a channel.
    pub async fn unpin_message(&self, channel: u64, message: u64) -> Result<(), CoreError> {
        if channel == 0 || message == 0 {
            return Err(CoreError::InvalidState {
                message: "Expected a channel and message ID".into(),
            });
        }
        self.set_message_pin(channel, message, false).await
    }
    pub async fn send_chat_message(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
        silent: bool,
        tts: bool,
    ) -> Result<MessageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let message = rest
                .send_message(channel, content, nonce, reply_to, silent, tts)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            Ok(Projector {
                navigation: &navigation,
                account: &account,
            }
            .project(&message))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Send one sticker. Discord rejects content alongside `sticker_ids`.
    pub async fn send_sticker(
        &self,
        channel: u64,
        sticker: u64,
        nonce: String,
    ) -> Result<MessageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let message = rest
                .send_sticker(channel, sticker, nonce)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            Ok(Projector {
                navigation: &navigation,
                account: &account,
            }
            .project(&message))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    #[allow(clippy::too_many_arguments)]
    pub async fn send_chat_message_with_attachments(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
        files: Vec<UploadFile>,
        silent: bool,
        tts: bool,
    ) -> Result<MessageView, CoreError> {
        self.send_attachment_batch(
            channel, content, nonce, reply_to, files, silent, tts, false, None,
        )
        .await
    }
    /// Send attachments through the staged upload: ask Discord where to put each file, PUT
    /// the bytes to that address, then send the message that names the stored files. This is
    /// the path for files larger than the one-shot multipart ceiling.
    #[allow(clippy::too_many_arguments)]
    pub async fn send_chat_message_with_large_attachments(
        &self,
        channel: u64,
        content: String,
        nonce: String,
        reply_to: Option<u64>,
        files: Vec<UploadFile>,
        silent: bool,
        tts: bool,
    ) -> Result<MessageView, CoreError> {
        self.send_attachment_batch(
            channel, content, nonce, reply_to, files, silent, tts, true, None,
        )
        .await
    }
    pub async fn edit_chat_message(
        &self,
        channel: u64,
        message: u64,
        content: String,
    ) -> Result<MessageView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let message = rest
                .edit_message(channel, message, content)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            Ok(Projector {
                navigation: &navigation,
                account: &account,
            }
            .project(&message))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn delete_chat_message(&self, channel: u64, message: u64) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.delete_message(channel, message)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Delete several messages in one request. Returns how many ids were sent, which is
    /// what the caller asked for; Discord answers with no body.
    pub async fn bulk_delete_messages(
        &self,
        channel: u64,
        ids: Vec<u64>,
    ) -> Result<u32, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.bulk_delete_messages(channel, &ids)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            Ok(ids.len() as u32)
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn set_reaction(
        &self,
        channel: u64,
        message: u64,
        emoji: String,
        add: bool,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_reaction(channel, message, emoji, add)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Add or remove the account's super (burst) reaction with one emoji.
    pub async fn set_burst_reaction(
        &self,
        channel: u64,
        message: u64,
        emoji: String,
        add: bool,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_burst_reaction(channel, message, emoji, add)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Send a friend request to the account with this username.
    pub async fn send_friend_request_by_username(&self, username: String) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.send_friend_request_by_username(&username)
                .await
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// The users who reacted with one emoji, newest first. `after` pages past the last id
    /// of the previous page.
    pub async fn reaction_users(
        &self,
        channel: u64,
        message: u64,
        emoji: String,
        after: Option<u64>,
        limit: u32,
    ) -> Result<Vec<AccountUser>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.reaction_users(channel, message, emoji, after, limit)
                .await
                .map(|users| users.into_iter().map(AccountUser::from).collect())
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// Re-signs expired Discord attachment URLs (`POST /attachments/refresh-urls`, batches of
    /// 50). Only `https://cdn.discordapp.com/attachments/…` and `ephemeral-attachments` URLs
    /// are sent; anything else is ignored.
    pub async fn refresh_attachment_urls(
        &self,
        urls: Vec<String>,
    ) -> Result<Vec<RefreshedUrl>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let mut accepted: Vec<String> = Vec::new();
        for url in urls {
            if is_attachment_url(&url) && !accepted.contains(&url) {
                accepted.push(url);
            }
        }
        if accepted.is_empty() {
            return Ok(vec![]);
        }
        rt().spawn(async move {
            rest.refresh_attachment_urls(&accepted)
                .await
                .map(|pairs| {
                    pairs
                        .into_iter()
                        .filter(|(_, refreshed)| is_attachment_url(refreshed))
                        .map(|(original, refreshed)| RefreshedUrl {
                            original,
                            refreshed,
                        })
                        .collect()
                })
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub fn enable_narrow_account_changes(&self) {
        self.narrow_account
            .store(true, std::sync::atomic::Ordering::Relaxed);
    }
    pub async fn next_changes(&self) -> Option<ChangeBatch> {
        let hub = self.hub.clone();
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let batch = hub.next().await?;
            let projector = Projector {
                navigation: &navigation,
                account: &account,
            };
            Some(ChangeBatch {
                epoch: batch.epoch,
                seq: batch.seq,
                changes: batch
                    .changes
                    .into_iter()
                    .map(|c| convert_change(c, &projector))
                    .collect(),
            })
        })
        .await
        .ok()
        .flatten()
    }
    pub fn cancel_requests(&self) {
        if let Some(rest) = self.rest.lock_recover().as_ref() {
            rest.cancel();
        }
    }
    pub async fn shutdown(&self, logout: bool) {
        // One owner: concurrent or repeated shutdowns queue behind the first and
        // then find the work already done, instead of racing a second clear/logout.
        let gate = self.shutdown_gate.clone().lock_owned().await;
        if self
            .shutdown_done
            .swap(true, std::sync::atomic::Ordering::SeqCst)
        {
            return;
        }
        // RPC IPC stops first, under the same gate its start and stop take, so no
        // accepted connection can publish once the session below is gone.
        let rpc_task = {
            let _rpc = self.rpc_gate.lock_recover();
            self.rpc
                .lock_recover()
                .take()
                .map(|server| server.shutdown())
        };
        let (session, rest) = {
            let mut lifecycle = self.lifecycle.lock_recover();
            lifecycle.closed = true;
            let rest = self.rest.lock_recover().take();
            if let Some(rest) = &rest {
                rest.cancel();
            }
            (lifecycle.session.take(), rest)
        };
        self.gateway_ready
            .store(false, std::sync::atomic::Ordering::Release);
        let leave_batch = self.voice.take_leave_and_reset();
        // Close the cache to new writes before waiting on the network, so the final
        // clear cannot be overtaken by a write queued while logout is in flight.
        if let Some((_, disk)) = self.account_cache.get() {
            disk.seal();
        }
        let hub = self.hub.clone();
        // A prewarmed or failed session never owned the database and must not clear it.
        let owned_cache = self
            .cache_enabled
            .swap(false, std::sync::atomic::Ordering::SeqCst);
        let disk = self.account_cache.get().map(|(_, disk)| disk.clone());
        let diag = self.diagnostics.clone();
        let _ = rt()
            .spawn(async move {
                // Keep ownership even if the FFI caller cancels its wait.
                let _gate = gate;
                if let Some(session) = &session {
                    if !leave_batch.is_empty()
                        && let Ok(Ok(permit)) = tokio::time::timeout(
                            std::time::Duration::from_millis(250),
                            session.voice_commands.reserve(),
                        )
                        .await
                    {
                        permit.send(leave_batch);
                    }
                    let _ = session.stop.send(true);
                }
                if let Some(disk) = disk {
                    let result =
                        tokio::task::spawn_blocking(move || disk.finish(logout && owned_cache))
                            .await;
                    if !matches!(result, Ok(Ok(()))) {
                        diag.record(
                            "cache",
                            if logout {
                                "clear_failed"
                            } else {
                                "flush_failed"
                            },
                        );
                    }
                }
                if let Some(session) = session {
                    let _ = session.task.await;
                }
                if let Some(task) = rpc_task {
                    let _ = task.await;
                }
                if logout && let Some(rest) = rest {
                    // The outcome is recorded, never claimed beyond what the
                    // server answered. Local cleanup has already completed.
                    let outcome = rest.logout().await;
                    let (word, status) = match outcome {
                        pc_http::LogoutOutcome::Confirmed => ("confirmed", None),
                        pc_http::LogoutOutcome::Rejected(code) => ("rejected", Some(code)),
                        pc_http::LogoutOutcome::Unknown => ("unknown", None),
                    };
                    diag.record_event(diagnostics::DiagEvent {
                        rel_ms: 0,
                        phase: "logout",
                        attempt: None,
                        transport: "",
                        status,
                        close: "",
                        queue_len: 0,
                        outcome: word,
                    });
                }
                hub.shutdown();
                diag.record("shutdown", "done");
            })
            .await;
    }
    /// Set the authenticated user's presence. `custom_status` replaces the custom
    /// status activity; `None` clears it. The gateway sends the latest value on READY
    /// and after every reconnect.
    pub fn set_presence(
        &self,
        status: String,
        custom_status: Option<String>,
    ) -> Result<(), CoreError> {
        if !matches!(status.as_str(), "online" | "idle" | "dnd" | "invisible") {
            return Err(CoreError::InvalidState {
                message: "invalid presence status".into(),
            });
        }
        let custom = match custom_status {
            Some(text) => {
                let text = text.trim();
                if text.is_empty() {
                    None
                } else {
                    if text.chars().count() > 128 || text.chars().any(char::is_control) {
                        return Err(CoreError::InvalidState {
                            message: "custom status must be 1–128 printable characters".into(),
                        });
                    }
                    Some(serde_json::json!({"type":4,"state":text,"name":"Custom Status"}))
                }
            }
            None => None,
        };
        let lifecycle = self.lifecycle.lock_recover();
        let session = lifecycle.session.as_ref().ok_or(CoreError::InvalidState {
            message: "Not connected".into(),
        })?;
        session.presence_commands.manual(status, custom);
        Ok(())
    }
    pub fn system_event(&self, event: SystemEvent) {
        if matches!(event, SystemEvent::DidWake | SystemEvent::NetworkChanged) {
            self.wake
                .send_modify(|generation| *generation = generation.wrapping_add(1));
        }
    }
    pub fn version(&self) -> String {
        env!("CARGO_PKG_VERSION").to_owned()
    }
    /// Deletes the cached history of every account on disk. The running session is
    /// unaffected.
    pub fn clear_message_cache(&self) -> Result<(), CoreError> {
        let Some((_, cache)) = self.account_cache.get() else {
            return Ok(());
        };
        if !self.cache_enabled.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(CoreError::InvalidState {
                message: "No active cache owner".into(),
            });
        }
        cache.clear_content().map_err(|_| CoreError::InvalidState {
            message: "Message cache could not be cleared".into(),
        })
    }
    /// True when this client restored account/navigation data from the cache.
    /// Also false once `start` discarded a cache that belonged to another account, and when
    /// the cached account projection has no current user.
    pub fn has_cached_startup(&self) -> bool {
        // Both projections must name the same user; two half-present snapshots from
        // different accounts never count as a cached startup.
        self.cached_startup
            .load(std::sync::atomic::Ordering::SeqCst)
            && self.navigation.user_id().is_some_and(|nav| {
                self.account.with_snapshot(|snapshot| {
                    snapshot
                        .current_user_id
                        .as_deref()
                        .and_then(|id| id.parse::<u64>().ok())
                        == Some(nav)
                })
            })
    }
    /// Drains this session's bounded diagnostic ring (category words only, at most
    /// 200 entries, in memory only) as a JSON array. Exported on demand: the caller
    /// previews the text before anything leaves the app, and nothing is sent by the
    /// client itself.
    pub fn take_session_diagnostics(&self) -> String {
        self.diagnostics.take()
    }
    pub async fn debug_gateway_hello(&self) -> Result<u64, CoreError> {
        let ws = self.ws.clone();
        rt().spawn(async move {
            pc_gateway::probe(&*ws)
                .await
                .map_err(|_| CoreError::Network {
                    message: "Gateway HELLO probe failed".into(),
                })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn debug_http_status(&self, url: String) -> Result<u16, CoreError> {
        let parsed = url::Url::parse(&url).map_err(|_| CoreError::Network {
            message: "Probe requires credential-free HTTPS URL".into(),
        })?;
        if parsed.scheme() != "https"
            || parsed.host_str().is_none()
            || !parsed.username().is_empty()
            || parsed.password().is_some()
        {
            return Err(CoreError::Network {
                message: "Probe requires credential-free HTTPS URL".into(),
            });
        }
        let http = self.http.clone();
        rt().spawn(async move {
            http.send(pc_transport::HttpRequest {
                method: "GET".into(),
                url,
                headers: vec![],
                body: None,
                timeout_ms: None,
                response_limit: None,
            })
            .await
            .map(|r| r.status)
            .map_err(|e| CoreError::Network {
                message: e.to_string(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    /// One password submit against Discord's own sign-in route. The answer is either a session
    /// token or the second step the account requires.
    pub async fn login(
        &self,
        login: String,
        password: String,
        captcha: Option<CaptchaSolution>,
    ) -> Result<LoginOutcome, LoginFailure> {
        let client = self.login.clone();
        let answer = captcha.map(pc_auth::login::CaptchaAnswer::from);
        rt().spawn(async move {
            client
                .login_with_captcha(&login, &password, answer.as_ref())
                .await
        })
        .await
        .map_err(|_| LoginFailure::Cancelled)?
        .map(LoginOutcome::from)
        .map_err(LoginFailure::from)
    }
    /// One second-factor code for the ticket the password step returned.
    pub async fn submit_mfa(
        &self,
        prompt: MfaPrompt,
        method: MfaMethod,
        code: String,
    ) -> Result<String, LoginFailure> {
        let client = self.login.clone();
        let challenge = prompt.into();
        rt().spawn(async move { client.mfa(&challenge, method.into(), &code).await })
            .await
            .map_err(|_| LoginFailure::Cancelled)?
            .map_err(LoginFailure::from)
    }
    /// Ask Discord to text the account's phone a code for this ticket.
    pub async fn send_mfa_sms(&self, prompt: MfaPrompt) -> Result<(), LoginFailure> {
        let client = self.login.clone();
        let challenge = prompt.into();
        rt().spawn(async move { client.send_sms(&challenge).await })
            .await
            .map_err(|_| LoginFailure::Cancelled)?
            .map_err(LoginFailure::from)
    }
    pub async fn connect(&self, token: String) -> Result<(), CoreError> {
        self.start(token)
    }
}
#[derive(uniffi::Enum)]
pub enum QrLoginEvent {
    QrCode { url: String },
    PendingApproval { username: String },
    Completed { token: String },
    Failed { message: String },
    RateLimited { seconds: u32 },
}
/// The second factor a sign-in challenge offers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MfaMethod {
    Totp,
    Sms,
    Backup,
}
impl From<MfaMethod> for pc_auth::login::MfaMethod {
    fn from(method: MfaMethod) -> Self {
        match method {
            MfaMethod::Totp => Self::Totp,
            MfaMethod::Sms => Self::Sms,
            MfaMethod::Backup => Self::Backup,
        }
    }
}
/// The second step a password submit asked for, carried back so the code step can answer it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MfaPrompt {
    pub ticket: String,
    pub instance: Option<String>,
    pub totp: bool,
    pub sms: bool,
    pub backup: bool,
}
impl From<pc_auth::login::MfaChallenge> for MfaPrompt {
    fn from(challenge: pc_auth::login::MfaChallenge) -> Self {
        Self {
            ticket: challenge.ticket,
            instance: challenge.instance,
            totp: challenge.totp,
            sms: challenge.sms,
            backup: challenge.backup,
        }
    }
}
impl From<MfaPrompt> for pc_auth::login::MfaChallenge {
    fn from(prompt: MfaPrompt) -> Self {
        Self {
            ticket: prompt.ticket,
            instance: prompt.instance,
            totp: prompt.totp,
            sms: prompt.sms,
            backup: prompt.backup,
        }
    }
}
/// What one password submit produced.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum LoginOutcome {
    Token { token: String },
    Mfa { prompt: MfaPrompt },
}
impl From<pc_auth::login::LoginStep> for LoginOutcome {
    fn from(step: pc_auth::login::LoginStep) -> Self {
        match step {
            pc_auth::login::LoginStep::Token(token) => Self::Token { token },
            pc_auth::login::LoginStep::Mfa(challenge) => Self::Mfa {
                prompt: challenge.into(),
            },
        }
    }
}
/// Why a sign-in step did not produce a session. Every variant is a fixed label: no remote
/// text and no credential ever reaches the UI through this type.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum LoginFailure {
    #[error("login or password is invalid")]
    InvalidLogin,
    #[error("new login location")]
    NewLocation,
    #[error("password reset required")]
    PasswordReset,
    #[error("code not accepted")]
    InvalidCode,
    #[error("sign-in took too long")]
    TicketExpired,
    #[error("unsupported second factor")]
    UnsupportedMfa,
    #[error("account step required")]
    RequiredAction,
    #[error("verification required")]
    CaptchaRequired {
        sitekey: String,
        rqdata: Option<String>,
        rqtoken: Option<String>,
        session_id: Option<String>,
    },
    #[error("sign-in restricted")]
    Restricted,
    #[error("request blocked")]
    Blocked,
    #[error("rate limited for {seconds} seconds")]
    RateLimited { seconds: u32 },
    #[error("network error")]
    Network,
    #[error("discord answered with HTTP {status}")]
    Rejected { status: u16 },
    #[error("unexpected sign-in response")]
    UnexpectedResponse,
    #[error("cancelled")]
    Cancelled,
}
impl From<pc_auth::login::LoginError> for LoginFailure {
    fn from(error: pc_auth::login::LoginError) -> Self {
        use pc_auth::login::LoginError as E;
        match error {
            E::InvalidLogin => Self::InvalidLogin,
            E::NewLocation => Self::NewLocation,
            E::PasswordReset => Self::PasswordReset,
            E::InvalidCode => Self::InvalidCode,
            E::TicketExpired => Self::TicketExpired,
            E::UnsupportedMfa => Self::UnsupportedMfa,
            E::RequiredAction => Self::RequiredAction,
            E::CaptchaRequired(challenge) => Self::CaptchaRequired {
                sitekey: challenge.sitekey,
                rqdata: challenge.rqdata,
                rqtoken: challenge.rqtoken,
                session_id: challenge.session_id,
            },
            E::Restricted => Self::Restricted,
            E::Blocked => Self::Blocked,
            E::RateLimited(seconds) => Self::RateLimited { seconds },
            E::Network => Self::Network,
            E::Rejected(status) => Self::Rejected { status },
            E::Protocol => Self::UnexpectedResponse,
        }
    }
}
#[derive(uniffi::Object)]
pub struct QrLogin {
    events: Arc<tokio::sync::Mutex<tokio::sync::mpsc::Receiver<QrLoginEvent>>>,
    stop: tokio::sync::watch::Sender<bool>,
}
impl QrLogin {
    fn start(
        ws: Arc<dyn pc_transport::WsConnector>,
        http: Arc<dyn pc_transport::Http>,
    ) -> Arc<Self> {
        let (tx, rx) = tokio::sync::mpsc::channel(8);
        let (stop, receiver) = tokio::sync::watch::channel(false);
        let login = Arc::new(Self {
            events: Arc::new(tokio::sync::Mutex::new(rx)),
            stop,
        });
        rt().spawn(async move {
            let (events,mut received)=tokio::sync::mpsc::channel(4);
            let task=rt().spawn(pc_auth::run(ws,http,events,receiver));
            while let Some(event)=received.recv().await {
                let event=match event {
                    pc_auth::AuthEvent::QrCode { url }=>QrLoginEvent::QrCode { url },
                    pc_auth::AuthEvent::PendingApproval { username }=>QrLoginEvent::PendingApproval { username },
                };
                if tx.send(event).await.is_err() { break; }
            }
            let event=match task.await {
                Ok(Ok(token))=>QrLoginEvent::Completed { token },
                Ok(Err(pc_auth::AuthError::RateLimited(seconds)))=>QrLoginEvent::RateLimited { seconds },
                Ok(Err(pc_auth::AuthError::Timeout))=>QrLoginEvent::Failed { message:"Kod QR wygasł. Wygeneruj nowy kod.".into() },
                Ok(Err(pc_auth::AuthError::Cancelled))=>QrLoginEvent::Failed { message:"Logowanie zostało anulowane.".into() },
                Ok(Err(pc_auth::AuthError::CaptchaRequired))=>QrLoginEvent::Failed { message:"Discord wymaga dodatkowej weryfikacji. Otwórz oficjalną aplikację, a potem spróbuj ponownie.".into() },
                _=>QrLoginEvent::Failed { message:"Nie udało się połączyć z Discordem. Spróbuj ponownie.".into() },
            };
            let _=tx.send(event).await;
        });
        login
    }
}
impl Drop for QrLogin {
    fn drop(&mut self) {
        let _ = self.stop.send(true);
    }
}
#[uniffi::export(async_runtime = "tokio")]
impl QrLogin {
    pub fn cancel(&self) {
        let _ = self.stop.send(true);
    }
    pub async fn next_event(&self) -> Option<QrLoginEvent> {
        let events = self.events.clone();
        rt().spawn(async move { events.lock().await.recv().await })
            .await
            .ok()
            .flatten()
    }
}
enum MessageCursor {
    Before(Option<u64>),
    After(u64),
    Around(u64),
}

impl PaneClient {
    async fn message_snapshot(
        &self,
        channel: u64,
        cursor: MessageCursor,
        limit: u32,
    ) -> Result<HistoryPage, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let cache = self.messages.clone();
        let disk_cache = self
            .account_cache
            .get()
            .map(|(cache, _)| cache.clone())
            .filter(|_| self.cache_enabled.load(std::sync::atomic::Ordering::SeqCst));
        let disk = self.account_cache.get().map(|(_, disk)| disk.clone());
        let navigation = self.navigation.clone();
        let account = self.account.clone();
        let open_channels = self.open_channels.clone();
        let ticket = cache.lock_recover().begin_snapshot(channel);
        rt().spawn(async move {
            let projector = Projector {
                navigation: &navigation,
                account: &account,
            };
            let page = match cursor {
                MessageCursor::Before(before) => rest.messages(channel, before, limit).await,
                MessageCursor::After(after) => rest.messages_after(channel, after, limit).await,
                MessageCursor::Around(around) => rest.messages_around(channel, around, limit).await,
            };
            let page = match page {
                Ok(page) => page,
                Err(pc_http::Error::Transport) => {
                    // A latest-page cache cannot answer a cursor-relative request.
                    if matches!(cursor, MessageCursor::Before(None))
                        && let Some(disk) = &disk_cache
                    {
                        let cached: Vec<pc_model::Message> = disk
                            .messages(channel, limit as usize)
                            .into_iter()
                            .filter_map(|(_, json)| serde_json::from_str(&json).ok())
                            .collect();
                        if !cached.is_empty() {
                            if !cache.lock_recover().is_current(ticket) {
                                return Err(CoreError::Cancelled);
                            }
                            return Ok(HistoryPage {
                                next_before: cached.first().map(|m| m.id.0),
                                messages: cached.iter().map(|m| projector.project(m)).collect(),
                            });
                        }
                    }
                    return Err(CoreError::Network {
                        message: "Request could not be completed".into(),
                    });
                }
                Err(error) => return Err(rest_error(error, &changes)),
            };
            // Keep the merge and disk admission ordered with gateway mutations.
            // Never persist the raw REST page: it may predate a deletion or edit.
            let open = open_channels.lock_recover();
            let mut messages = cache.lock_recover();
            if !messages.is_current(ticket) {
                return Err(CoreError::Cancelled);
            }
            let next_before = if page.len() == limit as usize {
                page.iter().map(|m| m.id.0).min()
            } else {
                None
            };
            let page = messages.merge_snapshot(ticket, page, open.contains_key(&channel));
            if let Some(disk) = &disk {
                let upserts = page
                    .iter()
                    .filter_map(|m| serde_json::to_string(m).ok().map(|json| (m.id.0, json)))
                    .collect();
                disk.submit(disk::DiskOp::Messages {
                    channel,
                    upserts,
                    removes: vec![],
                });
            }
            drop(messages);
            drop(open);
            Ok(HistoryPage {
                messages: page.iter().map(|m| projector.project(m)).collect(),
                next_before,
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    fn remove_private_channel(&self, channel: u64, epoch: u32) -> Result<(), CoreError> {
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return Err(CoreError::Cancelled);
        }
        let _ = self.account.apply_dispatch(
            "CHANNEL_DELETE",
            serde_json::json!({"id": channel.to_string()}),
        );
        self.hub.push(pc_store::Change::PrivateChannelsChanged);
        Ok(())
    }
    fn apply_recipient_change(&self, channel: u64, user: u64, added: bool, epoch: u32) -> bool {
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.epoch() != epoch {
            return false;
        }
        let mut payload = serde_json::json!({
            "channel_id": channel.to_string(),
            "user": {"id": user.to_string()},
        });
        if let Some(known) = self.account.user(&user.to_string()) {
            let entry = payload["user"].as_object_mut().unwrap();
            if let Some(name) = known.username {
                entry.insert("username".into(), serde_json::json!(name));
            }
            if let Some(name) = known.display_name {
                entry.insert("global_name".into(), serde_json::json!(name));
            }
            if let Some(avatar) = known.avatar {
                entry.insert("avatar".into(), serde_json::json!(avatar));
            }
            if known.bot == Some(true) {
                entry.insert("bot".into(), serde_json::json!(true));
            }
        }
        let kind = if added {
            "CHANNEL_RECIPIENT_ADD"
        } else {
            "CHANNEL_RECIPIENT_REMOVE"
        };
        let _ = self.account.apply_dispatch(kind, payload);
        self.hub.push(pc_store::Change::PrivateChannelsChanged);
        true
    }
    fn rest_client(&self) -> Result<Arc<pc_http::HttpClient>, CoreError> {
        self.rest
            .lock_recover()
            .clone()
            .ok_or(CoreError::InvalidState {
                message: "Not signed in".into(),
            })
    }
}
/// The user id a token names: its first dot-separated part is the id in base64.
fn token_user_id(token: &str) -> Option<u64> {
    use base64::Engine;
    let mut parts = token.split('.');
    let id = parts.next()?;
    if parts.count() != 2 {
        return None;
    }
    let bytes = base64::engine::general_purpose::STANDARD_NO_PAD
        .decode(id.trim_end_matches('='))
        .ok()?;
    std::str::from_utf8(&bytes)
        .ok()?
        .parse()
        .ok()
        .filter(|id| *id != 0)
}
/// Deletes a forgotten account's cached history.
#[uniffi::export]
pub fn remove_account_cache(cache_dir: String, user_id: u64) -> Result<(), CoreError> {
    pc_cache::remove_account(&cache_dir, user_id).map_err(|_| CoreError::InvalidState {
        message: "Account cache could not be removed".into(),
    })
}
fn token_hash(token: &str) -> String {
    use sha2::{Digest, Sha256};
    let mut hasher = Sha256::new();
    hasher.update(token.as_bytes());
    format!("{:x}", hasher.finalize())
}
fn rest_error(error: pc_http::Error, changes: &pc_store::ChangeHub) -> CoreError {
    match error {
        pc_http::Error::AuthInvalid { .. } => {
            changes.push(pc_store::Change::AuthInvalid);
            CoreError::AuthInvalid
        }
        pc_http::Error::Cancelled => CoreError::Cancelled,
        pc_http::Error::CaptchaRequired {
            sitekey,
            rqdata,
            rqtoken,
            session_id,
        } => CoreError::CaptchaRequired {
            sitekey,
            rqdata,
            rqtoken,
            session_id,
        },
        pc_http::Error::RateLimited {
            retry_after_ms,
            global,
            ..
        } => CoreError::RateLimited {
            retry_after_ms,
            global,
        },
        pc_http::Error::Http {
            status,
            code,
            message,
        } => CoreError::Http {
            status,
            code: code.and_then(|v| u32::try_from(v).ok()),
            message,
        },
        pc_http::Error::Transport => CoreError::Network {
            message: "Request could not be completed".into(),
        },
        pc_http::Error::NotMessageable => CoreError::NotMessageable,
        pc_http::Error::OpeningDmsTooFast { retry_after_ms } => {
            CoreError::OpeningDmsTooFast { retry_after_ms }
        }
        other => CoreError::InvalidState {
            message: other.to_string(),
        },
    }
}
#[derive(Clone, Copy, uniffi::Enum)]
pub enum RelationshipAction {
    Add,
    Accept,
    Remove,
    Block,
    /// Hide this user's messages without blocking them.
    Ignore,
    /// Stop hiding this user's messages.
    Unignore,
}

/// One level of a tiered badge.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct UserBadgeTierView {
    pub key: String,
    pub name: Option<String>,
    pub icon_url: Option<String>,
    pub milestone_text: Option<String>,
}

/// One badge from a user's badge catalog.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct UserBadgeView {
    pub badge_id: u32,
    pub name: Option<String>,
    pub description: Option<String>,
    pub owned: bool,
    pub hidden: bool,
    pub is_earnable: bool,
    pub icon_url: Option<String>,
    /// 1 common through 4 legendary.
    pub rarity: Option<u8>,
    pub current_tier: Option<String>,
    pub next_tier: Option<String>,
    pub info_label: Option<String>,
    pub tiers: Vec<UserBadgeTierView>,
    pub progress_current: Option<f64>,
    pub progress_threshold: Option<f64>,
    pub progress_label: Option<String>,
    /// Unix milliseconds.
    pub obtained_at_ms: Option<i64>,
}

/// Discord sends the date as ISO-8601 text or as Unix seconds or milliseconds.
fn badge_date_ms(value: &str) -> Option<i64> {
    match value.parse::<i64>() {
        Ok(number) if number > 100_000_000_000 => Some(number),
        Ok(number) if number > 0 => number.checked_mul(1000),
        Ok(_) => None,
        Err(_) => messages::timestamp_ms(value),
    }
}

pub(crate) fn project_user_badge(value: pc_http::UserBadge) -> UserBadgeView {
    UserBadgeView {
        badge_id: value.badge_id,
        name: value.name,
        description: value.description,
        owned: value.owned,
        hidden: value.hidden,
        is_earnable: value.is_earnable,
        icon_url: value.icon_url,
        rarity: value.rarity,
        current_tier: value.current_tier,
        next_tier: value.next_tier,
        info_label: value.info_label,
        tiers: value
            .tiers
            .into_iter()
            .map(|tier| UserBadgeTierView {
                key: tier.key,
                name: tier.name,
                icon_url: tier.icon_url,
                milestone_text: tier.milestone_text,
            })
            .collect(),
        progress_current: value.progress.as_ref().map(|progress| progress.current),
        progress_threshold: value.progress.as_ref().map(|progress| progress.threshold),
        progress_label: value.progress.and_then(|progress| progress.label),
        obtained_at_ms: value.obtained_at.as_deref().and_then(badge_date_ms),
    }
}

/// The account's own badge display settings: the visible order and the hidden set.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct BadgeSettingsView {
    pub order: Vec<u32>,
    pub hidden: Vec<u32>,
}

pub(crate) fn project_badge_settings(value: pc_http::BadgeSettings) -> BadgeSettingsView {
    BadgeSettingsView {
        order: value.order,
        hidden: value.hidden,
    }
}

fn badge_settings(value: BadgeSettingsView) -> pc_http::BadgeSettings {
    pc_http::BadgeSettings {
        order: value.order,
        hidden: value.hidden,
    }
}

/// One badge on a guild profile.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildProfileTraitView {
    pub label: String,
    pub emoji_name: Option<String>,
    pub emoji_id: Option<u64>,
    pub emoji_animated: bool,
    pub position: u8,
}

/// The public card of a guild: description, brand colour, badges and counts.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildProfileView {
    pub id: u64,
    pub name: String,
    pub icon_hash: Option<String>,
    pub description: Option<String>,
    /// `0xRRGGBB`, decoded from the `#rrggbb` string Discord sends.
    pub brand_color: Option<u32>,
    pub traits: Vec<GuildProfileTraitView>,
    pub online_count: Option<u64>,
    pub member_count: Option<u64>,
}

pub(crate) fn project_guild_profile(value: pc_http::GuildProfile) -> GuildProfileView {
    GuildProfileView {
        id: value.id.0,
        name: value.name,
        icon_hash: value.icon_hash,
        description: value.description,
        brand_color: value.brand_color,
        traits: value
            .traits
            .into_iter()
            .map(|t| GuildProfileTraitView {
                label: t.label,
                emoji_name: t.emoji_name,
                emoji_id: t.emoji_id.map(|id| id.0),
                emoji_animated: t.emoji_animated,
                position: t.position,
            })
            .collect(),
        online_count: value.online_count,
        member_count: value.member_count,
    }
}

#[derive(Clone, uniffi::Record)]
pub struct AccountRelationship {
    pub user_id: u64,
    pub kind: Option<u64>,
    pub nickname: Option<String>,
    /// The account hides this user's messages without blocking them.
    pub ignored: bool,
    pub user: Option<AccountUser>,
}

fn project_relationships(snapshot: &pc_account::AccountSnapshot) -> Vec<AccountRelationship> {
    let mut result: Vec<_> = snapshot
        .relationships
        .values()
        .filter_map(|relationship| {
            Some(AccountRelationship {
                user_id: relationship.user_id.parse().ok()?,
                kind: relationship.kind.map(|kind| kind.raw()),
                nickname: relationship.nickname.clone(),
                ignored: relationship.ignored,
                user: snapshot
                    .users
                    .get(&relationship.user_id)
                    .and_then(project_user),
            })
        })
        .collect();
    result.sort_by_key(|relationship| relationship.user_id);
    result
}

#[derive(Clone, uniffi::Record)]
pub struct GuildBanView {
    pub user: AccountUser,
    pub reason: Option<String>,
}
#[derive(Clone, uniffi::Record)]
pub struct GuildRoleView {
    pub id: u64,
    pub name: String,
    pub color: u64,
    pub hoist: bool,
    pub position: i64,
    pub permissions: String,
    pub mentionable: bool,
    pub managed: bool,
}
/// How many members one role has. A role nobody holds is reported as zero; a role Discord
/// omits from the answer has no entry at all.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct RoleMemberCountView {
    pub role_id: u64,
    pub count: u64,
}
#[derive(Clone, uniffi::Record)]
pub struct GuildRolePosition {
    pub id: u64,
    pub position: i64,
}
fn project_guild_role(value: pc_http::GuildRole) -> GuildRoleView {
    GuildRoleView {
        id: value.id.0,
        name: value.name,
        color: value.color,
        hoist: value.hoist,
        position: value.position,
        permissions: value.permissions,
        mentionable: value.mentionable,
        managed: value.managed,
    }
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SessionClientInfoView {
    pub client: String,
    pub os: String,
    pub platform: String,
    pub location: String,
}

/// One place the account is signed in. The id is an opaque hash, not a snowflake.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActiveSessionView {
    pub id: String,
    pub client_info: Option<SessionClientInfoView>,
    /// Discord does not report which session made the request, so this is false
    /// unless the core was told otherwise.
    pub current: bool,
}

/// One application the account has authorized. No credential crosses this boundary.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AuthorizedApplicationView {
    pub id: u64,
    pub name: String,
    /// The icon hash, not a URL.
    pub icon: Option<String>,
    pub description: String,
    pub scopes: Vec<String>,
    pub is_bot: bool,
}

fn project_active_session(value: pc_http::ActiveSession) -> ActiveSessionView {
    ActiveSessionView {
        id: value.id,
        client_info: value.client_info.map(|info| SessionClientInfoView {
            client: info.client,
            os: info.os,
            platform: info.platform,
            location: info.location,
        }),
        current: value.current,
    }
}

fn project_authorized_application(
    value: pc_http::AuthorizedApplication,
) -> AuthorizedApplicationView {
    AuthorizedApplicationView {
        id: value.id.0,
        name: value.name,
        icon: value.icon,
        description: value.description,
        scopes: value.scopes,
        is_bot: value.bot.is_some(),
    }
}

/// One application the client can launch as an embedded activity.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct EmbeddedApplicationView {
    pub id: u64,
    pub name: String,
    /// The icon hash, not a URL.
    pub icon: Option<String>,
    pub description: String,
    pub summary: String,
    pub bot_public: bool,
}

/// The invite that launches an embedded activity. Discord echoes the application
/// back as a partial object, so the id is absent when it omits that echo.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActivityInviteView {
    pub code: String,
    pub application_id: Option<u64>,
}

fn project_embedded_application(value: pc_http::EmbeddedApplication) -> EmbeddedApplicationView {
    EmbeddedApplicationView {
        id: value.id.0,
        name: value.name,
        icon: value.icon,
        description: value.description,
        summary: value.summary,
        bot_public: value.bot_public,
    }
}

fn project_activity_invite(value: pc_http::ActivityInvite) -> ActivityInviteView {
    ActivityInviteView {
        application_id: value.target_application_id(),
        code: value.code,
    }
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AutoModTriggerMetadataView {
    pub keyword_filter: Vec<String>,
    pub regex_patterns: Vec<String>,
    pub presets: Vec<u8>,
    pub allow_list: Vec<String>,
    pub mention_total_limit: Option<u64>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AutoModActionMetadataView {
    pub channel_id: Option<u64>,
    pub duration_seconds: Option<u64>,
    pub custom_message: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AutoModActionView {
    pub kind: u8,
    pub metadata: Option<AutoModActionMetadataView>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AutoModRuleView {
    pub id: u64,
    pub guild_id: Option<u64>,
    pub name: String,
    pub creator_id: Option<u64>,
    pub event_type: u8,
    pub trigger_type: u8,
    pub trigger_metadata: AutoModTriggerMetadataView,
    pub actions: Vec<AutoModActionView>,
    pub enabled: bool,
    pub exempt_roles: Vec<u64>,
    pub exempt_channels: Vec<u64>,
}
fn project_automod_rule(value: pc_model::AutoModRule) -> AutoModRuleView {
    AutoModRuleView {
        id: value.id.0,
        guild_id: value.guild_id.map(|id| id.0),
        name: value.name,
        creator_id: value.creator_id.map(|id| id.0),
        event_type: value.event_type,
        trigger_type: value.trigger_type,
        trigger_metadata: AutoModTriggerMetadataView {
            keyword_filter: value.trigger_metadata.keyword_filter,
            regex_patterns: value.trigger_metadata.regex_patterns,
            presets: value.trigger_metadata.presets,
            allow_list: value.trigger_metadata.allow_list,
            mention_total_limit: value.trigger_metadata.mention_total_limit,
        },
        actions: value
            .actions
            .into_iter()
            .map(|action| AutoModActionView {
                kind: action.kind,
                metadata: action.metadata.map(|metadata| AutoModActionMetadataView {
                    channel_id: metadata.channel_id.map(|id| id.0),
                    duration_seconds: metadata.duration_seconds,
                    custom_message: metadata.custom_message,
                }),
            })
            .collect(),
        enabled: value.enabled,
        exempt_roles: value.exempt_roles.into_iter().map(|id| id.0).collect(),
        exempt_channels: value.exempt_channels.into_iter().map(|id| id.0).collect(),
    }
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ScheduledEventMetadataView {
    pub location: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ScheduledEventView {
    pub id: u64,
    pub guild_id: Option<u64>,
    pub channel_id: Option<u64>,
    pub creator_id: Option<u64>,
    pub name: String,
    pub description: Option<String>,
    pub scheduled_start_time: Option<String>,
    pub scheduled_end_time: Option<String>,
    pub privacy_level: u8,
    pub status: u8,
    pub entity_type: u8,
    pub entity_metadata: Option<ScheduledEventMetadataView>,
    pub user_count: Option<u64>,
    pub image: Option<String>,
    /// Present only on a recurring event.
    pub recurrence_rule: Option<RecurrenceRuleView>,
    /// The occurrences that were cancelled or moved. Empty for a one-off event.
    pub exceptions: Vec<ScheduledEventExceptionView>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct RecurrenceRuleView {
    pub start: String,
    pub end: Option<String>,
    /// 0 yearly, 1 monthly, 2 weekly, 3 daily.
    pub frequency: u8,
    pub interval: u8,
    /// 0 Monday through 6 Sunday.
    pub by_weekday: Vec<u8>,
    pub by_n_weekday: Vec<NWeekdayView>,
    pub by_month: Vec<u8>,
    pub by_month_day: Vec<i8>,
    pub by_year_day: Vec<i16>,
    pub count: Option<u8>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NWeekdayView {
    pub n: i8,
    pub day: u8,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ScheduledEventExceptionView {
    pub event_id: u64,
    pub scheduled_start_time: Option<String>,
    pub scheduled_end_time: Option<String>,
    pub is_canceled: bool,
}
pub(crate) fn project_recurrence_rule(value: pc_model::RecurrenceRule) -> RecurrenceRuleView {
    RecurrenceRuleView {
        start: value.start,
        end: value.end,
        frequency: value.frequency,
        interval: value.interval,
        by_weekday: value.by_weekday,
        by_n_weekday: value
            .by_n_weekday
            .into_iter()
            .map(|entry| NWeekdayView {
                n: entry.n,
                day: entry.day,
            })
            .collect(),
        by_month: value.by_month,
        by_month_day: value.by_month_day,
        by_year_day: value.by_year_day,
        count: value.count,
    }
}
pub(crate) fn into_recurrence_rule(value: RecurrenceRuleView) -> pc_model::RecurrenceRule {
    pc_model::RecurrenceRule {
        start: value.start,
        end: value.end,
        frequency: value.frequency,
        interval: value.interval,
        by_weekday: value.by_weekday,
        by_n_weekday: value
            .by_n_weekday
            .into_iter()
            .map(|entry| pc_model::NWeekday {
                n: entry.n,
                day: entry.day,
            })
            .collect(),
        by_month: value.by_month,
        by_month_day: value.by_month_day,
        by_year_day: value.by_year_day,
        count: value.count,
    }
}
pub(crate) fn project_scheduled_event_exception(
    value: pc_model::ScheduledEventException,
) -> ScheduledEventExceptionView {
    ScheduledEventExceptionView {
        event_id: value.event_id.0,
        scheduled_start_time: value.scheduled_start_time,
        scheduled_end_time: value.scheduled_end_time,
        is_canceled: value.is_canceled,
    }
}
pub(crate) fn project_scheduled_event(value: pc_model::ScheduledEvent) -> ScheduledEventView {
    ScheduledEventView {
        id: value.id.0,
        guild_id: value.guild_id.map(|id| id.0),
        channel_id: value.channel_id.map(|id| id.0),
        creator_id: value.creator_id.map(|id| id.0),
        name: value.name,
        description: value.description,
        scheduled_start_time: value.scheduled_start_time,
        scheduled_end_time: value.scheduled_end_time,
        privacy_level: value.privacy_level,
        status: value.status,
        entity_type: value.entity_type,
        entity_metadata: value
            .entity_metadata
            .map(|metadata| ScheduledEventMetadataView {
                location: metadata.location,
            }),
        user_count: value.user_count,
        image: value.image,
        recurrence_rule: value.recurrence_rule.map(project_recurrence_rule),
        exceptions: value
            .guild_scheduled_event_exceptions
            .into_iter()
            .map(project_scheduled_event_exception)
            .collect(),
    }
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WelcomeChannelView {
    pub channel_id: u64,
    pub description: String,
    pub emoji_id: Option<u64>,
    pub emoji_name: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WelcomeScreenView {
    pub guild_id: Option<u64>,
    pub description: Option<String>,
    pub welcome_channels: Vec<WelcomeChannelView>,
}
pub(crate) fn project_welcome_screen(value: pc_model::WelcomeScreen) -> WelcomeScreenView {
    WelcomeScreenView {
        guild_id: value.guild_id.map(|id| id.0),
        description: value.description,
        welcome_channels: value
            .welcome_channels
            .into_iter()
            .map(|channel| WelcomeChannelView {
                channel_id: channel.channel_id.0,
                description: channel.description,
                emoji_id: channel.emoji_id.map(|id| id.0),
                emoji_name: channel.emoji_name,
            })
            .collect(),
    }
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct StageInstanceView {
    pub id: u64,
    pub guild_id: Option<u64>,
    pub channel_id: Option<u64>,
    pub topic: String,
    /// 1 live, 2 scheduled to end.
    pub privacy_level: u8,
    /// 0 not disclosed, 1 disclosed.
    pub discoverable_disabled: bool,
    pub guild_scheduled_event_id: Option<u64>,
}
pub(crate) fn project_stage_instance(value: pc_model::StageInstance) -> StageInstanceView {
    StageInstanceView {
        id: value.id.0,
        guild_id: value.guild_id.map(|id| id.0),
        channel_id: value.channel_id.map(|id| id.0),
        topic: value.topic,
        privacy_level: value.privacy_level,
        discoverable_disabled: value.discoverable_disabled,
        guild_scheduled_event_id: value.guild_scheduled_event_id.map(|id| id.0),
    }
}
/// A guild's discovery metadata. Only the guild id is always present.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildDiscoveryView {
    pub guild_id: u64,
    pub primary_category_id: Option<u64>,
    pub keywords: Vec<String>,
    pub emoji_discoverable: bool,
    pub custom_browse_enabled: bool,
    pub custom_browse_description: Option<String>,
    pub custom_browse_primary_color: Option<String>,
    pub custom_browse_secondary_color: Option<String>,
    pub custom_browse_banner: Option<String>,
    pub custom_browse_emoji: Option<String>,
    pub custom_browse_emoji_id: Option<u64>,
    pub custom_browse_emoji_name: Option<String>,
    pub custom_browse_emoji_animated: bool,
}
pub(crate) fn project_guild_discovery(value: pc_http::GuildDiscovery) -> GuildDiscoveryView {
    GuildDiscoveryView {
        guild_id: value.guild_id.0,
        primary_category_id: value.primary_category_id,
        keywords: value.keywords,
        emoji_discoverable: value.emoji_discoverable,
        custom_browse_enabled: value.custom_browse_enabled,
        custom_browse_description: value.custom_browse_description,
        custom_browse_primary_color: value.custom_browse_primary_color,
        custom_browse_secondary_color: value.custom_browse_secondary_color,
        custom_browse_banner: value.custom_browse_banner,
        custom_browse_emoji: value.custom_browse_emoji,
        custom_browse_emoji_id: value.custom_browse_emoji_id.map(|id| id.0),
        custom_browse_emoji_name: value.custom_browse_emoji_name,
        custom_browse_emoji_animated: value.custom_browse_emoji_animated,
    }
}
/// One discovery category. Category ids are small integers, not snowflakes.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct DiscoveryCategoryView {
    pub id: u64,
    pub name: String,
    pub primary: bool,
}
pub(crate) fn project_discovery_category(
    value: pc_http::DiscoveryCategory,
) -> DiscoveryCategoryView {
    DiscoveryCategoryView {
        id: value.id,
        name: value.name,
        primary: value.primary,
    }
}
/// One guild as listed by a discovery category.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct DiscoveryGuildView {
    pub id: u64,
    pub name: String,
    pub icon: Option<String>,
    pub description: Option<String>,
    pub approximate_member_count: Option<u64>,
    pub approximate_presence_count: Option<u64>,
    pub verified: bool,
    pub partnered: bool,
    pub primary_category_id: Option<u64>,
}
pub(crate) fn project_discovery_guild(value: pc_http::DiscoveryGuild) -> DiscoveryGuildView {
    DiscoveryGuildView {
        id: value.id.0,
        name: value.name,
        icon: value.icon,
        description: value.description,
        approximate_member_count: value.approximate_member_count,
        approximate_presence_count: value.approximate_presence_count,
        verified: value.verified,
        partnered: value.partnered,
        primary_category_id: value.primary_category_id,
    }
}
/// One option of an onboarding prompt. Discord requires a title and a description when
/// the configuration is written back.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct OnboardingPromptOptionView {
    pub id: Option<u64>,
    pub title: String,
    pub description: Option<String>,
    pub channel_ids: Vec<u64>,
    pub role_ids: Vec<u64>,
    pub emoji_id: Option<u64>,
    pub emoji_name: Option<String>,
}
pub(crate) fn project_onboarding_prompt_option(
    value: pc_http::OnboardingPromptOption,
) -> OnboardingPromptOptionView {
    OnboardingPromptOptionView {
        id: value.id.map(|id| id.0),
        title: value.title,
        description: value.description,
        channel_ids: value.channel_ids.into_iter().map(|id| id.0).collect(),
        role_ids: value.role_ids.into_iter().map(|id| id.0).collect(),
        emoji_id: value.emoji_id.map(|id| id.0),
        emoji_name: value.emoji_name,
    }
}
/// One onboarding prompt: a question with the options a new member picks from.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct OnboardingPromptView {
    pub id: Option<u64>,
    pub title: String,
    pub single_select: bool,
    pub required: bool,
    pub in_onboarding: bool,
    pub options: Vec<OnboardingPromptOptionView>,
}
pub(crate) fn project_onboarding_prompt(value: pc_http::OnboardingPrompt) -> OnboardingPromptView {
    OnboardingPromptView {
        id: value.id.map(|id| id.0),
        title: value.title,
        single_select: value.single_select,
        required: value.required,
        in_onboarding: value.in_onboarding,
        options: value
            .options
            .into_iter()
            .map(project_onboarding_prompt_option)
            .collect(),
    }
}
/// A guild's onboarding configuration. Discord reports none for a guild without one.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildOnboardingView {
    pub guild_id: u64,
    pub enabled: bool,
    pub default_channel_ids: Vec<u64>,
    pub prompts: Vec<OnboardingPromptView>,
    /// The option ids this member already picked, so a reopened form can show them.
    pub responses: Vec<u64>,
    /// 0 default, 1 advanced.
    pub mode: u8,
}
pub(crate) fn project_guild_onboarding(value: pc_http::GuildOnboarding) -> GuildOnboardingView {
    GuildOnboardingView {
        guild_id: value.guild_id.0,
        enabled: value.enabled,
        default_channel_ids: value
            .default_channel_ids
            .into_iter()
            .map(|id| id.0)
            .collect(),
        prompts: value
            .prompts
            .into_iter()
            .map(project_onboarding_prompt)
            .collect(),
        responses: value.responses.into_iter().map(|id| id.0).collect(),
        mode: value.mode,
    }
}
/// One onboarding prompt the member answered, with the options they picked. A prompt left
/// unanswered is absent, and an answer carrying no options is ignored.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct OnboardingAnswerView {
    pub prompt_id: u64,
    pub option_ids: Vec<u64>,
}
/// The account an integration belongs to.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct IntegrationAccountView {
    pub id: u64,
    pub name: String,
}
/// One guild integration. Discord does not let a client add one, so this is read-only.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildIntegrationView {
    pub id: u64,
    pub name: String,
    /// Discord's integration type, such as "twitch" or "youtube".
    pub kind: String,
    pub enabled: bool,
    pub account: Option<IntegrationAccountView>,
    pub syncing: bool,
    pub role_connections: bool,
}
pub(crate) fn project_guild_integration(value: pc_http::GuildIntegration) -> GuildIntegrationView {
    GuildIntegrationView {
        id: value.id.0,
        name: value.name,
        kind: value.kind,
        enabled: value.enabled,
        account: value.account.map(|account| IntegrationAccountView {
            id: account.id.0,
            name: account.name,
        }),
        syncing: value.syncing,
        role_connections: value.role_connections,
    }
}
/// One answer on a join request's application form.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct JoinRequestFormResponseView {
    /// `TERMS`, `TEXT_INPUT`, `PARAGRAPH` or `MULTIPLE_CHOICE`.
    pub field_type: String,
    pub label: String,
    pub values: Vec<String>,
}
/// One request to join a guild that requires approval. Discord identifies it by an
/// opaque string, so the id stays a string here too. `AccountUser` carries no `Debug`
/// or `PartialEq`, so this record cannot derive them either.
#[derive(Clone, uniffi::Record)]
pub struct GuildJoinRequestView {
    pub id: String,
    pub guild_id: Option<u64>,
    pub user_id: Option<u64>,
    pub created_at: Option<String>,
    pub actioned_at: Option<String>,
    pub actioned_by_user_id: Option<u64>,
    pub interview_channel_id: Option<u64>,
    /// `SUBMITTED`, `APPROVED` or `REJECTED`.
    pub application_status: String,
    pub form_responses: Vec<JoinRequestFormResponseView>,
    pub user: Option<AccountUser>,
}
/// The status a join request is filtered by.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum JoinRequestStatusView {
    Submitted,
    Approved,
    Rejected,
}
impl From<JoinRequestStatusView> for pc_http::JoinRequestStatus {
    fn from(value: JoinRequestStatusView) -> Self {
        match value {
            JoinRequestStatusView::Submitted => Self::Submitted,
            JoinRequestStatusView::Approved => Self::Approved,
            JoinRequestStatusView::Rejected => Self::Rejected,
        }
    }
}
/// What a moderator does with one join request.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum JoinRequestActionView {
    Approve,
    Reject,
}
impl From<JoinRequestActionView> for pc_http::JoinRequestAction {
    fn from(value: JoinRequestActionView) -> Self {
        match value {
            JoinRequestActionView::Approve => Self::Approve,
            JoinRequestActionView::Reject => Self::Reject,
        }
    }
}
pub(crate) fn project_join_request(value: pc_http::GuildJoinRequest) -> GuildJoinRequestView {
    GuildJoinRequestView {
        id: value.id,
        guild_id: value.guild_id.map(|id| id.0),
        user_id: value.user_id.map(|id| id.0),
        created_at: value.created_at,
        actioned_at: value.actioned_at,
        actioned_by_user_id: value.actioned_by_user_id.map(|id| id.0),
        interview_channel_id: value.interview_channel_id.map(|id| id.0),
        application_status: value.application_status,
        form_responses: value
            .form_responses
            .into_iter()
            .map(|response| JoinRequestFormResponseView {
                field_type: response.field_type,
                label: response.label,
                values: response.values,
            })
            .collect(),
        user: value.user.map(AccountUser::from),
    }
}
/// One guild's vanity invite. `code` is absent for a guild that has never claimed one.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildVanityUrlView {
    pub code: Option<String>,
    pub uses: u64,
}
pub(crate) fn project_guild_vanity_url(value: pc_http::GuildVanityUrl) -> GuildVanityUrlView {
    GuildVanityUrlView {
        code: value.code,
        uses: value.uses,
    }
}
/// One guild template. The role and channel lists stay serialized JSON because
/// the client never interprets them.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildTemplateView {
    pub code: String,
    pub name: String,
    pub description: Option<String>,
    pub usage_count: u64,
    pub creator_id: u64,
    pub created_at: String,
    pub source_guild_id: u64,
    pub is_dirty: Option<bool>,
    pub roles_json: String,
    pub channels_json: String,
}
pub(crate) fn project_guild_template(value: pc_http::GuildTemplate) -> GuildTemplateView {
    GuildTemplateView {
        code: value.code,
        name: value.name,
        description: value.description,
        usage_count: value.usage_count,
        creator_id: value.creator_id.0,
        created_at: value.created_at,
        source_guild_id: value.source_guild_id.0,
        is_dirty: value.is_dirty,
        roles_json: value.roles.to_string(),
        channels_json: value.channels.to_string(),
    }
}
/// One announcement channel followed into a target channel through a webhook.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct FollowedChannelView {
    pub channel_id: u64,
    pub webhook_id: u64,
}
pub(crate) fn project_followed_channel(value: pc_model::FollowedChannel) -> FollowedChannelView {
    FollowedChannelView {
        channel_id: value.channel_id.0,
        webhook_id: value.webhook_id.0,
    }
}
/// One channel that follows an announcement channel. The webhook id is what undoes the follow.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ChannelFollowerView {
    /// The webhook that republishes into the follower channel.
    pub webhook_id: u64,
    /// The channel the announcement is republished into, or 0 when the payload omits it.
    pub channel_id: u64,
    /// The guild the follower channel belongs to, or 0 when the payload omits it.
    pub guild_id: u64,
    /// The webhook name, or nil when the payload omits it.
    pub name: Option<String>,
}
pub(crate) fn project_channel_follower(value: pc_http::ChannelFollower) -> ChannelFollowerView {
    ChannelFollowerView {
        webhook_id: value.id.0,
        channel_id: value.channel_id.map_or(0, |id| id.0),
        guild_id: value.guild_id.map_or(0, |id| id.0),
        name: value.name,
    }
}
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SoundboardSoundView {
    pub id: u64,
    pub guild_id: Option<u64>,
    pub name: String,
    pub volume: Option<f64>,
    pub emoji_id: Option<u64>,
    pub emoji_name: Option<String>,
    pub available: bool,
    pub user_id: Option<u64>,
}
pub(crate) fn project_soundboard_sound(value: pc_model::SoundboardSound) -> SoundboardSoundView {
    SoundboardSoundView {
        id: value.id.0,
        guild_id: value.guild_id.map(|id| id.0),
        name: value.name,
        volume: value.volume,
        emoji_id: value.emoji_id.map(|id| id.0),
        emoji_name: value.emoji_name,
        available: value.available,
        user_id: value.user_id.map(|id| id.0),
    }
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CommandChoiceView {
    pub name: String,
    /// The choice value rendered as text: a string loses its quotes, a number or
    /// boolean keeps its literal form.
    pub value: String,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CommandOptionView {
    pub name: String,
    pub description: String,
    /// 3 string, 4 integer, 5 boolean, 6 user, 7 channel, 8 role,
    /// 9 mentionable, 10 number, 11 attachment.
    pub kind: u8,
    pub required: bool,
    pub options: Vec<CommandOptionView>,
    pub choices: Vec<CommandChoiceView>,
    /// Whether the application answers autocomplete requests for this option.
    pub autocomplete: bool,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ApplicationCommandView {
    pub id: u64,
    pub application_id: Option<u64>,
    pub guild_id: Option<u64>,
    pub name: String,
    pub description: String,
    /// 1 chat input, 2 user context, 3 message context.
    pub kind: u8,
    pub options: Vec<CommandOptionView>,
    /// 0 guild install, 1 user install.
    pub integration_types: Vec<u8>,
    pub contexts: Vec<u8>,
}
fn command_choice_text(value: &serde_json::Value) -> String {
    match value {
        serde_json::Value::String(text) => text.clone(),
        other => other.to_string(),
    }
}
pub(crate) fn project_application_command(
    value: pc_model::ApplicationCommand,
) -> ApplicationCommandView {
    ApplicationCommandView {
        id: value.id.0,
        application_id: value.application_id.map(|id| id.0),
        guild_id: value.guild_id.map(|id| id.0),
        name: value.name,
        description: value.description,
        kind: value.kind,
        options: value
            .options
            .into_iter()
            .map(project_command_option)
            .collect(),
        integration_types: value.integration_types,
        contexts: value.contexts,
    }
}
fn project_command_option(value: pc_model::CommandOption) -> CommandOptionView {
    CommandOptionView {
        name: value.name,
        description: value.description,
        kind: value.kind,
        required: value.required,
        options: value
            .options
            .into_iter()
            .map(project_command_option)
            .collect(),
        choices: value
            .choices
            .into_iter()
            .map(|choice| CommandChoiceView {
                name: choice.name,
                value: command_choice_text(&choice.value),
            })
            .collect(),
        autocomplete: value.autocomplete,
    }
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AuditLogChangeView {
    pub key: String,
    /// The previous value rendered as text, or None when the field was created.
    pub old_value: Option<String>,
    /// The new value rendered as text, or None when the field was removed.
    pub new_value: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AuditLogEntryView {
    pub id: u64,
    pub action_type: u64,
    pub user_id: Option<u64>,
    pub target_id: Option<String>,
    pub reason: Option<String>,
    pub changes: Vec<AuditLogChangeView>,
    pub options: Option<String>,
}
/// Render one audit log JSON value as text: a string loses its quotes, a number
/// or boolean keeps its literal form, and an array or object keeps its compact
/// JSON. `null` has no text.
fn audit_log_value_text(value: &serde_json::Value) -> Option<String> {
    match value {
        serde_json::Value::Null => None,
        serde_json::Value::String(text) => Some(text.clone()),
        serde_json::Value::Bool(flag) => Some(flag.to_string()),
        serde_json::Value::Number(number) => Some(number.to_string()),
        other => Some(other.to_string()),
    }
}
pub(crate) fn project_audit_log_entry(entry: pc_http::AuditLogEntry) -> AuditLogEntryView {
    AuditLogEntryView {
        id: entry.id.0,
        action_type: entry.action_type,
        user_id: entry.user_id.map(|id| id.0),
        target_id: entry.target_id,
        reason: entry.reason,
        changes: entry
            .changes
            .into_iter()
            .map(|change| AuditLogChangeView {
                key: change.key,
                old_value: change.old_value.as_ref().and_then(audit_log_value_text),
                new_value: change.new_value.as_ref().and_then(audit_log_value_text),
            })
            .collect(),
        options: entry.options.as_ref().and_then(audit_log_value_text),
    }
}
/// The filters `POST /guilds/{guild}/members-search` accepts. An empty `query` means no name
/// filter and an empty `role_ids` means no role filter.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct MemberSearchRequest {
    pub query: String,
    pub role_ids: Vec<u64>,
    /// Only members who joined at or after this instant, in milliseconds since the epoch.
    pub joined_after_ms: Option<i64>,
    /// Discord's sort order, `1..=4`. `1` is the default.
    pub sort: u8,
    /// Pagination cursor: the last member of the previous page.
    pub after_user_id: Option<u64>,
    pub after_joined_at_ms: Option<i64>,
}
impl From<MemberSearchRequest> for pc_http::MemberSearchQuery {
    fn from(request: MemberSearchRequest) -> Self {
        Self {
            query: request.query,
            role_ids: request.role_ids,
            joined_after_ms: request.joined_after_ms,
            sort: request.sort,
            // Both halves travel together; a lone half is dropped rather than guessed at.
            after: request.after_user_id.zip(request.after_joined_at_ms).map(
                |(user_id, joined_at_ms)| pc_http::MemberSearchCursor {
                    user_id,
                    joined_at_ms,
                },
            ),
        }
    }
}
/// One page of a member search.
#[derive(Clone, uniffi::Record)]
pub struct MemberSearchPageView {
    pub members: Vec<MemberView>,
    /// How many members match in total, not just on this page.
    pub total: u64,
    /// Where the next page starts, or `None` when this is the last one.
    pub next_user_id: Option<u64>,
    pub next_joined_at_ms: Option<i64>,
}
/// One channel to acknowledge in a bulk request: the channel and the message to mark read.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReadStateInput {
    pub channel_id: u64,
    pub message_id: u64,
}
/// The audit log's server-side filters. An absent field is left out of the query rather
/// than sent empty, and `before` with `after` asks for the entries between the two ids.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct AuditLogFilterView {
    pub user_id: Option<u64>,
    pub action_type: Option<u16>,
    pub before: Option<u64>,
    pub after: Option<u64>,
}
impl From<AuditLogFilterView> for pc_http::AuditLogFilter {
    fn from(view: AuditLogFilterView) -> Self {
        Self {
            user_id: view.user_id,
            action_type: view.action_type,
            before: view.before,
            after: view.after,
        }
    }
}
#[derive(Clone, uniffi::Record)]
pub struct AuditLogPageView {
    pub entries: Vec<AuditLogEntryView>,
    pub users: Vec<AccountUser>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActivityEmojiView {
    pub name: String,
    pub id: Option<String>,
    pub animated: Option<bool>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActivityAssetsView {
    pub large_image: Option<String>,
    pub large_text: Option<String>,
    pub small_image: Option<String>,
    pub small_text: Option<String>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActivityTimestampsView {
    /// Milliseconds since the Unix epoch.
    pub start: Option<u64>,
    pub end: Option<u64>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActivityPartyView {
    pub id: Option<String>,
    pub current: Option<u64>,
    pub max: Option<u64>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActivityButtonView {
    pub label: String,
    pub url: String,
}
/// One activity with the full Rich Presence payload. `text` is the same one-line
/// summary `AccountUser.activities` carries, so both lists stay index-aligned.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActivityView {
    pub text: String,
    pub kind: Option<u64>,
    pub name: Option<String>,
    pub state: Option<String>,
    pub details: Option<String>,
    pub url: Option<String>,
    pub emoji: Option<ActivityEmojiView>,
    pub assets: Option<ActivityAssetsView>,
    pub timestamps: Option<ActivityTimestampsView>,
    pub party: Option<ActivityPartyView>,
    pub buttons: Vec<ActivityButtonView>,
    /// The track a Listening to Spotify activity is playing, for an "open in Spotify" link.
    #[uniffi(default = None)]
    pub spotify_track_id: Option<String>,
}
/// Resolves an activity image key to a URL: Spotify album art, Discord's media proxy, or an
/// application asset. A key that cannot be resolved is passed through, and draws a placeholder.
fn activity_image(key: &str, application_id: Option<&str>) -> String {
    let safe = |s: &str| {
        !s.is_empty()
            && s.len() <= 256
            && s.bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
    };
    if let Some(hash) = key.strip_prefix("spotify:") {
        if safe(hash) {
            return format!("https://i.scdn.co/image/{hash}");
        }
    } else if let Some(path) = key.strip_prefix("mp:") {
        if path.starts_with("external/")
            && path.len() <= 1024
            && !path.bytes().any(|b| b.is_ascii_control() || b == b'\\')
        {
            return format!("https://media.discordapp.net/{path}");
        }
    } else if let Some(app) = application_id.and_then(|id| id.parse::<u64>().ok())
        && app != 0
        && !key.is_empty()
        && key.len() <= 32
        && key.bytes().all(|b| b.is_ascii_digit())
    {
        return format!("https://cdn.discordapp.com/app-assets/{app}/{key}.png?size=128");
    }
    key.to_owned()
}
/// One equipped avatar decoration, already resolved to a CDN address.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct AvatarDecorationView {
    /// The preset hash, which is also the cache key.
    pub asset: String,
    /// The shop SKU, or 0 when the payload carried none.
    pub sku: u64,
    /// The preset image. `a_` presets are animated.
    pub url: String,
    pub animated: bool,
    /// Seconds since the Unix epoch, or absent for a permanent decoration.
    pub expires_at: Option<u64>,
}
/// The decoration preset image. Discord paints it 1.2x the avatar it surrounds.
pub(crate) fn decoration_url(asset: &str) -> String {
    format!("https://cdn.discordapp.com/avatar-decoration-presets/{asset}.png")
}
fn project_decoration(value: &pc_account::AvatarDecoration) -> Option<AvatarDecorationView> {
    value.valid().then(|| AvatarDecorationView {
        asset: value.asset.clone(),
        sku: value.sku.parse().unwrap_or(0),
        url: decoration_url(&value.asset),
        animated: value.animated(),
        expires_at: value.expires_at,
    })
}
/// The named background tint of a nameplate. `None` draws no gradient.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum NameplatePaletteView {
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
impl From<pc_account::NameplatePalette> for NameplatePaletteView {
    fn from(value: pc_account::NameplatePalette) -> Self {
        match value {
            pc_account::NameplatePalette::None => Self::None,
            pc_account::NameplatePalette::Crimson => Self::Crimson,
            pc_account::NameplatePalette::Berry => Self::Berry,
            pc_account::NameplatePalette::Sky => Self::Sky,
            pc_account::NameplatePalette::Teal => Self::Teal,
            pc_account::NameplatePalette::Forest => Self::Forest,
            pc_account::NameplatePalette::BubbleGum => Self::BubbleGum,
            pc_account::NameplatePalette::Violet => Self::Violet,
            pc_account::NameplatePalette::Cobalt => Self::Cobalt,
            pc_account::NameplatePalette::Clover => Self::Clover,
            pc_account::NameplatePalette::Lemon => Self::Lemon,
            pc_account::NameplatePalette::White => Self::White,
            pc_account::NameplatePalette::Black => Self::Black,
        }
    }
}
/// The official client's display name effects. An unknown effect draws as a solid colour.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum NameEffectView {
    Solid,
    Gradient,
    Neon,
    Toon,
    Pop,
    Glow,
    Prism,
    Gummy,
}
impl From<pc_account::NameEffect> for NameEffectView {
    fn from(value: pc_account::NameEffect) -> Self {
        match value {
            pc_account::NameEffect::Solid => Self::Solid,
            pc_account::NameEffect::Gradient => Self::Gradient,
            pc_account::NameEffect::Neon => Self::Neon,
            pc_account::NameEffect::Toon => Self::Toon,
            pc_account::NameEffect::Pop => Self::Pop,
            pc_account::NameEffect::Glow => Self::Glow,
            pc_account::NameEffect::Prism => Self::Prism,
            pc_account::NameEffect::Gummy => Self::Gummy,
        }
    }
}
/// One equipped display name style: a font, an effect and up to four 0xRRGGBB colours.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NameStyleView {
    /// The client's font ID, or 0 for the default font.
    pub font: u32,
    pub effect: NameEffectView,
    /// 0xRRGGBB colours, one to four.
    pub colors: Vec<u32>,
}
fn project_name_style(value: &pc_account::NameStyle) -> Option<NameStyleView> {
    value.valid().then(|| NameStyleView {
        font: value.font,
        effect: value.effect.into(),
        colors: value.colors.clone(),
    })
}
/// Reads a display name style from the shared wire type. The account path parses its own
/// payload, so this converts first and then applies the same validation: a message author and
/// the profile card must agree on which styles are drawable.
fn wire_name_style(value: &pc_model::NameStyle) -> Option<NameStyleView> {
    let colors: Vec<u32> = value
        .colors
        .as_deref()
        .unwrap_or_default()
        .iter()
        .filter_map(|color| u32::try_from(*color).ok())
        .collect();
    project_name_style(&pc_account::NameStyle {
        font: value.font_id.unwrap_or(0),
        effect: pc_account::NameEffect::from_id(value.effect_id.unwrap_or(0)),
        colors,
    })
}
/// A server tag next to a name: the tag text, its issuing server and the badge artwork.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildTagView {
    pub guild_id: u64,
    pub tag: String,
    /// The badge artwork on Discord's CDN, when the tag has a usable badge hash.
    pub badge_url: Option<String>,
}
fn project_guild_tag(value: &pc_account::GuildTag) -> GuildTagView {
    GuildTagView {
        guild_id: value.guild,
        tag: value.tag.clone(),
        badge_url: value.badge.as_ref().map(|hash| {
            format!(
                "https://cdn.discordapp.com/clan-badges/{}/{hash}.png?size=64",
                value.guild
            )
        }),
    }
}
/// Reads a server tag from the shared wire type, applying the same validation as the account
/// path so a message author and a member row agree on which tags are drawable.
pub(crate) fn wire_guild_tag(user: &pc_model::User) -> Option<GuildTagView> {
    let wire = user.primary_guild.as_ref().or(user.clan.as_ref())?;
    pc_account::GuildTag::from_parts(
        wire.identity_guild_id.map(|id| id.0),
        wire.identity_enabled,
        wire.tag.as_deref(),
        wire.badge.as_deref(),
    )
    .as_ref()
    .map(project_guild_tag)
}
/// One equipped nameplate, already resolved to CDN addresses.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NameplateView {
    /// The asset folder path, which is also the cache key.
    pub asset: String,
    /// The shop SKU, or 0 when the payload carried none.
    pub sku: u64,
    /// The accessibility description, or an empty string when the payload carried none.
    pub label: String,
    pub palette: NameplatePaletteView,
    /// The still artwork.
    pub url: String,
    /// The animated artwork, or absent when the SKU is unknown.
    pub animated_url: Option<String>,
    /// Seconds since the Unix epoch, or absent for a permanent nameplate.
    pub expires_at: Option<u64>,
}
/// The still nameplate artwork. The asset is a folder path, so it is appended segment by segment.
pub(crate) fn nameplate_url(asset: &str) -> String {
    format!(
        "https://cdn.discordapp.com/assets/collectibles/{}/static.png",
        asset.trim_end_matches('/')
    )
}
/// The animated nameplate artwork, which the shop serves per SKU.
pub(crate) fn nameplate_animated_url(sku: u64) -> Option<String> {
    (sku != 0)
        .then(|| format!("https://cdn.discordapp.com/media/v1/collectibles-shop/{sku}/animated"))
}
/// Reads a nameplate from the shared wire type. The account path parses its own payload, so
/// this converts first and then applies the same validation: a message author and the profile
/// card must agree on which artwork is drawable.
fn wire_nameplate(value: &pc_model::Nameplate) -> Option<NameplateView> {
    project_nameplate(&pc_account::Nameplate {
        asset: value.asset.clone(),
        sku: value
            .sku_id
            .map(|sku| sku.0.to_string())
            .unwrap_or_default(),
        label: value.label.clone().unwrap_or_default(),
        palette: value
            .palette
            .as_deref()
            .and_then(pc_account::NameplatePalette::parse)
            .unwrap_or_default(),
        expires_at: value.expires_at,
    })
}
fn project_nameplate(value: &pc_account::Nameplate) -> Option<NameplateView> {
    let sku = value.sku.parse().unwrap_or(0);
    value.valid().then(|| NameplateView {
        asset: value.asset.clone(),
        sku,
        label: value.label.clone(),
        palette: value.palette.into(),
        url: nameplate_url(&value.asset),
        animated_url: nameplate_animated_url(sku),
        expires_at: value.expires_at,
    })
}
#[derive(Clone, uniffi::Record)]
pub struct AccountUser {
    pub id: u64,
    pub username: String,
    pub display_name: String,
    pub bot: bool,
    pub avatar_url: Option<String>,
    pub status: Option<String>,
    pub activities: Vec<String>,
    /// The same activities as `activities`, with images, timers, party and buttons.
    pub activity_views: Vec<ActivityView>,
    /// The avatar decoration this user has equipped, if any.
    pub avatar_decoration: Option<AvatarDecorationView>,
    /// The nameplate this user has equipped, if any.
    pub nameplate: Option<NameplateView>,
    /// The Nitro display name style this user has equipped, if any.
    pub name_style: Option<NameStyleView>,
    /// The server tag this user wears, if any.
    #[uniffi(default = None)]
    pub guild_tag: Option<GuildTagView>,
}
impl From<pc_model::User> for AccountUser {
    fn from(v: pc_model::User) -> Self {
        let guild_tag = wire_guild_tag(&v);
        Self {
            id: v.id.0,
            display_name: v.global_name.unwrap_or_else(|| v.username.clone()),
            username: v.username,
            bot: v.bot,
            avatar_url: avatar_url(v.id.0, v.avatar.as_deref()),
            status: None,
            activities: vec![],
            activity_views: vec![],
            avatar_decoration: None,
            nameplate: None,
            name_style: None,
            guild_tag,
        }
    }
}
// Only suppress the legacy fallback when every account-facing effect is represented.
fn narrow_event_fully_represented(kind: &str, changes: &[pc_store::Change]) -> bool {
    match kind {
        // Slot changes reach Swift as MemberListChanged; users as UsersChanged.
        "GUILD_MEMBER_LIST_UPDATE" => changes
            .iter()
            .any(|c| matches!(c, pc_store::Change::UsersChanged { .. })),
        "PRESENCE_UPDATE" | "USER_UPDATE" => changes
            .iter()
            .any(|c| matches!(c, pc_store::Change::UsersChanged { all: false, .. })),
        "CHANNEL_CREATE" | "CHANNEL_UPDATE" | "CHANNEL_DELETE" | "MESSAGE_CREATE" => changes
            .iter()
            .any(|c| matches!(c, pc_store::Change::PrivateChannelsChanged)),
        // A call event carries the whole call, so re-reading the call list is enough.
        "CALL_CREATE" | "CALL_UPDATE" | "CALL_DELETE" => changes
            .iter()
            .any(|c| matches!(c, pc_store::Change::CallsChanged)),
        _ => false,
    }
}
/// READY_SUPPLEMENTAL carries presences (reported as all users changed), lazy private
/// channels (PrivateChannelsChanged) and voice states. No narrow change names voice
/// states, so only a supplement without any keeps the broad refresh away.
fn ready_supplemental_represented(v: &serde_json::Value, changes: &[pc_store::Change]) -> bool {
    let has_voice = |v: &serde_json::Value| {
        v.get("voice_states")
            .and_then(serde_json::Value::as_array)
            .is_some_and(|a| !a.is_empty())
    };
    let voice = has_voice(v)
        || v.get("guilds")
            .and_then(serde_json::Value::as_array)
            .is_some_and(|guilds| guilds.iter().any(has_voice));
    let users = changes
        .iter()
        .any(|c| matches!(c, pc_store::Change::UsersChanged { all: true, .. }));
    let private = v.get("lazy_private_channels").is_none()
        || changes
            .iter()
            .any(|c| matches!(c, pc_store::Change::PrivateChannelsChanged));
    !voice && users && private
}
/// Shows an accepted acknowledgement at once. Discord sends no event when its own marker was
/// already there, so waiting for one could leave the channel unread until the next launch.
fn publish_acknowledged(
    account: &pc_account::AccountState,
    changes: &pc_store::ChangeHub,
    acknowledged: &[(u64, u64)],
) {
    for (channel, message) in acknowledged {
        account.acknowledge(*channel, *message);
    }
    changes.push(pc_store::Change::ReadStatesChanged {
        ids: acknowledged.iter().map(|(channel, _)| *channel).collect(),
        all: false,
    });
}
// Classification uses the pre-mutation projection for sparse private channel events.
fn account_delta(
    account: &pc_account::AccountState,
    kind: &str,
    v: &serde_json::Value,
) -> Vec<pc_store::Change> {
    let mut changes = Vec::new();
    if matches!(kind, "MESSAGE_ACK" | "CHANNEL_DELETE" | "THREAD_DELETE") {
        let key = if kind == "MESSAGE_ACK" {
            "channel_id"
        } else {
            "id"
        };
        if let Some(id) = v
            .get(key)
            .and_then(|id| id.as_str())
            .and_then(|id| id.parse().ok())
        {
            changes.push(pc_store::Change::ReadStatesChanged {
                ids: vec![id],
                all: false,
            });
        } else {
            changes.push(pc_store::Change::ReadStatesChanged {
                ids: vec![],
                all: true,
            });
        }
    } else if kind == "GUILD_DELETE" && v.get("unavailable").and_then(|v| v.as_bool()) != Some(true)
    {
        changes.push(pc_store::Change::ReadStatesChanged {
            ids: vec![],
            all: true,
        });
    }
    if kind == "MESSAGE_CREATE"
        && account.message_reads_channel(v)
        && let Some(id) = v
            .get("channel_id")
            .and_then(|id| id.as_str())
            .and_then(|id| id.parse().ok())
    {
        changes.push(pc_store::Change::ReadStatesChanged {
            ids: vec![id],
            all: false,
        });
    }
    let user_id = match kind {
        "PRESENCE_UPDATE" => v
            .get("user")
            .and_then(|u| u.get("id"))
            .or_else(|| v.get("user_id")),
        "USER_UPDATE" => v.get("id"),
        "GUILD_MEMBER_ADD" | "GUILD_MEMBER_UPDATE" => v.get("user").and_then(|u| u.get("id")),
        "MESSAGE_CREATE" => v.get("author").and_then(|u| u.get("id")),
        _ => None,
    };
    if let Some(id) = user_id
        .and_then(|id| id.as_str())
        .and_then(|id| id.parse().ok())
    {
        changes.push(pc_store::Change::UsersChanged {
            ids: vec![id],
            all: false,
        });
    }
    if matches!(
        kind,
        "READY_SUPPLEMENTAL" | "SESSIONS_REPLACE" | "GUILD_MEMBER_LIST_UPDATE"
    ) {
        changes.push(pc_store::Change::UsersChanged {
            ids: vec![],
            all: true,
        });
    }
    if matches!(kind, "CALL_CREATE" | "CALL_UPDATE" | "CALL_DELETE") {
        changes.push(pc_store::Change::CallsChanged);
    }
    let id = if kind == "MESSAGE_CREATE" {
        v.get("channel_id")
    } else {
        v.get("id")
    }
    .and_then(|id| id.as_str());
    let private = id.is_some_and(|id| account.has_private_channel(id))
        || (matches!(kind, "CHANNEL_CREATE" | "CHANNEL_UPDATE")
            && v.get("guild_id").is_none_or(serde_json::Value::is_null)
            && matches!(v.get("type").and_then(|t| t.as_u64()), Some(1 | 3)));
    if (private
        && matches!(
            kind,
            "CHANNEL_CREATE" | "CHANNEL_UPDATE" | "CHANNEL_DELETE" | "MESSAGE_CREATE"
        ))
        || (kind == "READY_SUPPLEMENTAL" && v.get("lazy_private_channels").is_some())
    {
        changes.push(pc_store::Change::PrivateChannelsChanged);
    }
    changes
}

fn notification_mute_active(
    muted: Option<bool>,
    window: Option<&pc_account::ChannelMuteConfig>,
) -> bool {
    if muted != Some(true) {
        return false;
    }
    window
        .and_then(|w| w.end_time.as_deref())
        .and_then(|end| {
            time::OffsetDateTime::parse(end, &time::format_description::well_known::Rfc3339).ok()
        })
        .is_none_or(|end| end > time::OffsetDateTime::now_utc())
}

/// A direct or group conversation notifies unless its own override mutes or narrows it.
fn direct_allows_desktop_notification(
    channel: Option<&pc_account::ChannelNotificationSettings>,
    ping: bool,
) -> bool {
    use pc_account::NotificationLevel;
    let Some(channel) = channel else {
        return true;
    };
    if notification_mute_active(channel.muted, channel.mute_config.as_ref()) {
        return false;
    }
    match channel.message_notifications {
        Some(NotificationLevel::Nothing) => false,
        Some(NotificationLevel::Mentions) => ping,
        _ => true,
    }
}

/// The `@everyone` and role pings that are left once the server's, category's and channel's own
/// suppression settings are applied.
fn unsuppressed_pings(
    context: &pc_account::GuildNotificationContext<'_>,
    broadcast: bool,
    role: bool,
) -> (bool, bool) {
    let overrides = [context.channel, context.category].into_iter().flatten();
    let everyone_off = context.guild.and_then(|g| g.suppress_everyone) == Some(true)
        || overrides.clone().any(|c| c.suppress_everyone == Some(true));
    let roles_off = context.guild.and_then(|g| g.suppress_roles) == Some(true)
        || overrides.clone().any(|c| c.suppress_roles == Some(true));
    (broadcast && !everyone_off, role && !roles_off)
}

/// Whether the settings silence a ping, by the same rules as on the desktop. A mention of the
/// account itself never is: the inbox is where it can still be found.
fn is_quiet_mention(
    context: &pc_account::GuildNotificationContext<'_>,
    personal: bool,
    broadcast: bool,
    role: bool,
) -> bool {
    if personal || !(broadcast || role) {
        return false;
    }
    let muted = [context.channel, context.category]
        .into_iter()
        .flatten()
        .any(|c| notification_mute_active(c.muted, c.mute_config.as_ref()));
    let guild_muted = context
        .guild
        .is_some_and(|g| notification_mute_active(g.muted, g.mute_config.as_ref()));
    let (broadcast_ping, role_ping) = unsuppressed_pings(context, broadcast, role);
    muted || !(broadcast_ping || role_ping && !guild_muted)
}

fn guild_allows_desktop_notification(
    context: &pc_account::GuildNotificationContext<'_>,
    personal: bool,
    broadcast: bool,
    role: bool,
) -> bool {
    use pc_account::NotificationLevel;
    let Some(settings) = context.guild else {
        return true;
    };
    let overrides = [context.channel, context.category].into_iter().flatten();
    if overrides
        .clone()
        .any(|c| notification_mute_active(c.muted, c.mute_config.as_ref()))
    {
        return false;
    }
    let (broadcast_ping, role_ping) = unsuppressed_pings(context, broadcast, role);
    if notification_mute_active(settings.muted, settings.mute_config.as_ref()) && !broadcast_ping {
        return false;
    }
    let ping = personal || broadcast_ping || role_ping;
    if (broadcast || role) && !ping {
        return false;
    }
    let level = overrides
        .filter_map(|c| c.message_notifications)
        .find(|level| *level != NotificationLevel::Inherit)
        .or(settings.message_notifications);
    match level {
        Some(NotificationLevel::Nothing) => false,
        Some(NotificationLevel::Mentions) => ping,
        _ => true,
    }
}

/// The channel and message when a new message adds to the red count: every message in a
/// conversation that is not muted, and in a server a ping its settings do not suppress. A muted
/// server or channel still counts pings, as Discord does.
fn message_ping(
    account: &pc_account::AccountState,
    kind: &str,
    data: &serde_json::Value,
    own: Option<u64>,
    is_dm: bool,
) -> Option<(u64, u64)> {
    fn id(value: &serde_json::Value, key: &str) -> Option<u64> {
        value.get(key)?.as_str()?.parse().ok()
    }
    if kind != "MESSAGE_CREATE" {
        return None;
    }
    let me = own?;
    let author = id(data.get("author")?, "id")?;
    if author == me || account.is_silenced(author) {
        return None;
    }
    let (channel, message) = (id(data, "channel_id")?, id(data, "id")?);
    let personal = data
        .get("mentions")
        .and_then(serde_json::Value::as_array)
        .is_some_and(|users| users.iter().any(|user| id(user, "id") == Some(me)));
    let broadcast = data
        .get("mention_everyone")
        .and_then(serde_json::Value::as_bool)
        == Some(true);
    let pings = match id(data, "guild_id").filter(|_| !is_dm) {
        Some(guild) => {
            let roles = data
                .get("mention_roles")
                .and_then(serde_json::Value::as_array)
                .map(Vec::as_slice)
                .unwrap_or_default();
            personal
                || account.with_guild_notifications(
                    &guild.to_string(),
                    &channel.to_string(),
                    Some(&me.to_string()),
                    |context| {
                        let role = context.mentions_recipient_role(
                            roles
                                .iter()
                                .filter_map(|value| value.as_str()?.parse().ok()),
                        );
                        let (broadcast, role) = unsuppressed_pings(&context, broadcast, role);
                        broadcast || role
                    },
                )
        }
        None => {
            personal
                || account.with_guild_notifications(
                    pc_account::DIRECT_NOTIFICATIONS,
                    &channel.to_string(),
                    None,
                    |context| {
                        !context.channel.is_some_and(|c| {
                            notification_mute_active(c.muted, c.mute_config.as_ref())
                        })
                    },
                )
        }
    };
    pings.then_some((channel, message))
}

fn notification_event(
    account: &pc_account::AccountState,
    kind: &str,
    data: &serde_json::Value,
    own: Option<u64>,
    is_dm: bool,
) -> Option<pc_store::Notification> {
    if kind != "MESSAGE_CREATE" {
        return None;
    }
    fn id(value: &serde_json::Value, key: &str) -> Option<u64> {
        value.get(key)?.as_str()?.parse().ok()
    }
    let message = id(data, "id")?;
    let channel = id(data, "channel_id")?;
    let author = data.get("author")?;
    let author_id = id(author, "id")?;
    if own == Some(author_id) {
        return None;
    }
    let author_name: String = author
        .get("global_name")
        .and_then(serde_json::Value::as_str)
        .or_else(|| author.get("username").and_then(serde_json::Value::as_str))
        .unwrap_or("Unknown user")
        .chars()
        .filter(|c| !c.is_control())
        .take(80)
        .collect();
    let broadcast = data
        .get("mention_everyone")
        .and_then(serde_json::Value::as_bool)
        == Some(true);
    let personal = own.is_some_and(|me| {
        data.get("mentions")
            .and_then(serde_json::Value::as_array)
            .is_some_and(|users| users.iter().any(|user| id(user, "id") == Some(me)))
    });
    let guild = id(data, "guild_id");
    let (role, desktop_eligible, is_quiet) = if let Some(guild) = guild.filter(|_| !is_dm) {
        let mentioned_roles = data
            .get("mention_roles")
            .and_then(serde_json::Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or_default();
        let recipient = own
            .filter(|_| !mentioned_roles.is_empty())
            .map(|id| id.to_string());
        account.with_guild_notifications(
            &guild.to_string(),
            &channel.to_string(),
            recipient.as_deref(),
            |context| {
                let role = context.mentions_recipient_role(
                    mentioned_roles
                        .iter()
                        .filter_map(|value| value.as_str()?.parse().ok()),
                );
                (
                    role,
                    guild_allows_desktop_notification(&context, personal, broadcast, role),
                    is_quiet_mention(&context, personal, broadcast, role),
                )
            },
        )
    } else {
        let allowed = account.with_guild_notifications(
            pc_account::DIRECT_NOTIFICATIONS,
            &channel.to_string(),
            None,
            |context| direct_allows_desktop_notification(context.channel, personal || broadcast),
        );
        (false, allowed, false)
    };
    let content: String = pc_markdown::parse(
        data.get("content")
            .and_then(serde_json::Value::as_str)
            .unwrap_or(""),
    )
    .plain_text()
    .chars()
    .map(|c| if c == '\n' || c == '\r' { ' ' } else { c })
    .filter(|c| !c.is_control())
    .take(200)
    .collect();
    Some(pc_store::Notification {
        channel,
        message,
        guild,
        author: author_id,
        author_name,
        content,
        mentions_me: personal || broadcast || role,
        mentions_directly: personal,
        is_quiet,
        desktop_eligible,
        is_dm,
    })
}

fn voice_channel_effect(
    kind: &str,
    data: &serde_json::Value,
) -> Option<pc_store::VoiceChannelEffect> {
    if kind != "VOICE_CHANNEL_EFFECT_SEND" {
        return None;
    }
    fn id(value: &serde_json::Value, key: &str) -> Option<u64> {
        value.get(key)?.as_str()?.parse().ok()
    }
    let channel = id(data, "channel_id")?;
    let user = id(data, "user_id")?;
    // The emoji is a nested object; a burst without one names nothing to draw.
    let emoji = data.get("emoji")?;
    let emoji_id = id(emoji, "id");
    let emoji_name: Option<String> = emoji
        .get("name")
        .and_then(serde_json::Value::as_str)
        .filter(|name| !name.is_empty())
        .map(|name| name.chars().filter(|c| !c.is_control()).take(64).collect());
    if emoji_id.is_none() && emoji_name.is_none() {
        return None;
    }
    Some(pc_store::VoiceChannelEffect {
        channel,
        user,
        emoji_id,
        emoji_name,
        animation_type: data
            .get("animation_type")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(1)
            .min(1) as u8,
        animation_id: data
            .get("animation_id")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(0)
            .min(u32::MAX as u64) as u32,
        sound_id: id(data, "sound_id"),
        sound_volume: data
            .get("sound_volume")
            .and_then(serde_json::Value::as_f64)
            .filter(|volume| volume.is_finite()),
    })
}

fn typing_state_change(
    kind: &str,
    data: &serde_json::Value,
    own: Option<u64>,
    open: &std::collections::HashMap<u64, u64>,
) -> Option<pc_store::Change> {
    let active = match kind {
        "TYPING_START" => true,
        "MESSAGE_CREATE" => false,
        _ => return None,
    };
    let channel = data.get("channel_id")?.as_str()?.parse().ok()?;
    let user: u64 = if active {
        data.get("user_id")?
    } else {
        data.get("author")?.get("id")?
    }
    .as_str()?
    .parse()
    .ok()?;
    if own.is_none_or(|id| id == user) {
        return None;
    }
    Some(pc_store::Change::TypingState {
        channel,
        generation: *open.get(&channel)?,
        updates: vec![pc_store::TypingUpdate { user, active }],
    })
}

fn channel_change_guild(
    account: &pc_account::AccountState,
    kind: &str,
    data: &serde_json::Value,
) -> Option<u64> {
    let id = |key| data.get(key).and_then(serde_json::Value::as_str);
    match kind {
        "GUILD_CREATE" | "GUILD_UPDATE" | "GUILD_DELETE" => id("id")?.parse().ok(),
        "CHANNEL_CREATE"
        | "CHANNEL_UPDATE"
        | "CHANNEL_DELETE"
        | "THREAD_CREATE"
        | "THREAD_UPDATE"
        | "THREAD_DELETE"
        | "THREAD_LIST_SYNC"
        | "THREAD_MEMBERS_UPDATE"
        | "THREAD_MEMBER_UPDATE"
        | "THREAD_MEMBER_LIST_UPDATE"
        | "VOICE_CHANNEL_START_TIME_UPDATE"
        | "VOICE_CHANNEL_STATUS_UPDATE"
        | "CHANNEL_INFO" => id("guild_id")
            .map(str::to_owned)
            .or_else(|| account.channel_guild(id("id")?))?
            .parse()
            .ok(),
        // A stream update names only the stream key, so the guild comes from the stream the
        // create already recorded.
        "STREAM_UPDATE" => account
            .stream(id("stream_key")?)?
            .guild_id
            .as_deref()?
            .parse()
            .ok(),
        // A stream starting or ending changes which voice channels show a LIVE badge. The key
        // names the guild (`guild:<guild>:<channel>:<user>`); a private call's key has none.
        "STREAM_CREATE" | "STREAM_DELETE" => {
            let mut parts = id("stream_key")?.split(':');
            (parts.next()? == "guild").then_some(())?;
            parts.next()?.parse().ok()
        }
        "MESSAGE_CREATE" => id("guild_id")?.parse().ok(),
        "GUILD_ROLE_CREATE" | "GUILD_ROLE_UPDATE" | "GUILD_ROLE_DELETE" => {
            id("guild_id")?.parse().ok()
        }
        "GUILD_MEMBER_ADD"
        | "GUILD_MEMBER_UPDATE"
        | "GUILD_MEMBER_REMOVE"
        | "GUILD_MEMBER_LIST_UPDATE"
            if account.affects_current_member_visibility(kind, data) =>
        {
            id("guild_id")?.parse().ok()
        }
        _ => None,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ChannelVisibility {
    Allowed,
    Denied,
    Unknown,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ChannelVisibilityEntry {
    pub channel_id: u64,
    pub visibility: ChannelVisibility,
}
fn project_channel_visibilities(
    account: &pc_account::AccountState,
    guild: u64,
) -> Option<Vec<ChannelVisibilityEntry>> {
    Some(
        account
            .guild_channel_visibilities(&guild.to_string())?
            .into_iter()
            .filter_map(|(id, visibility)| {
                Some(ChannelVisibilityEntry {
                    channel_id: id.parse().ok()?,
                    visibility: match visibility {
                        pc_account::permissions::Visibility::Allowed => ChannelVisibility::Allowed,
                        pc_account::permissions::Visibility::Denied => ChannelVisibility::Denied,
                        pc_account::permissions::Visibility::Unknown => ChannelVisibility::Unknown,
                    },
                })
            })
            .collect(),
    )
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PermissionOverwriteView {
    pub target: u64,
    /// 0 for a role, 1 for a member.
    pub kind: u64,
    pub allow: Option<String>,
    pub deny: Option<String>,
}
fn project_permission_overwrites(
    account: &pc_account::AccountState,
    channel: u64,
) -> Option<Vec<PermissionOverwriteView>> {
    account.with_snapshot(|snapshot| {
        snapshot
            .guild_channels
            .values()
            .find_map(|channels| channels.get(&channel.to_string()))?
            .permission_overwrites
            .as_ref()
            .map(|overwrites| {
                overwrites
                    .iter()
                    .filter_map(|overwrite| {
                        Some(PermissionOverwriteView {
                            target: overwrite.id.parse().ok()?,
                            kind: overwrite.kind,
                            allow: overwrite.allow.clone(),
                            deny: overwrite.deny.clone(),
                        })
                    })
                    .collect()
            })
    })
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildMentionCount {
    pub guild: u64,
    pub count: u64,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildChannelListing {
    pub guild_id: u64,
    pub list_received: bool,
    pub channels: Vec<ProjectedGuildChannel>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProjectedGuildChannel {
    pub id: u64,
    pub guild_id: u64,
    pub kind: Option<u64>,
    pub name: Option<String>,
    pub position: Option<i64>,
    pub parent_id: Option<u64>,
    pub topic: Option<String>,
    pub nsfw: Option<bool>,
    /// Per-user send cooldown in seconds; absent when the gateway omits it.
    pub rate_limit_per_user: Option<u64>,
    pub last_message_id: Option<u64>,
    pub flags: Option<u64>,
    pub owner_id: Option<u64>,
    pub thread_metadata: Option<ProjectedThreadMetadata>,
    /// The current account's own membership of a thread. Absent means it is not a member.
    pub thread_member: Option<ProjectedThreadMember>,
    /// Unix seconds at which this voice channel's current session started. Absent means the
    /// channel is empty or Discord has not said.
    pub voice_start_time: Option<u64>,
    /// The short status line under a voice channel's name. Absent means the channel has
    /// none, which is also what an empty status means.
    pub voice_status: Option<String>,
    /// Live screen shares in this voice channel, for the sidebar's LIVE badge.
    #[uniffi(default = [])]
    pub live_streams: Vec<StreamView>,
    /// Closed to `@everyone`, so the sidebar draws a lock. False also when not known.
    #[uniffi(default = false)]
    pub is_private: bool,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProjectedThreadMember {
    pub user_id: Option<u64>,
    pub join_timestamp: Option<String>,
    pub flags: Option<u64>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ProjectedThreadMetadata {
    pub archived: Option<bool>,
    pub auto_archive_duration: Option<u64>,
    pub archive_timestamp: Option<String>,
    pub locked: Option<bool>,
    pub invitable: Option<bool>,
    pub create_timestamp: Option<String>,
}
fn project_guild_channel(c: pc_account::GuildChannel) -> Option<ProjectedGuildChannel> {
    Some(ProjectedGuildChannel {
        id: c.id.parse().ok()?,
        guild_id: c.guild_id.parse().ok()?,
        kind: c.kind,
        name: c.name,
        position: c.position,
        parent_id: c.parent_id.and_then(|id| id.parse().ok()),
        topic: c.topic,
        nsfw: c.nsfw,
        rate_limit_per_user: c.rate_limit_per_user,
        last_message_id: c.last_message_id.and_then(|id| id.parse().ok()),
        flags: c.flags,
        owner_id: c.owner_id.and_then(|id| id.parse().ok()),
        thread_metadata: c.thread_metadata.map(|m| ProjectedThreadMetadata {
            archived: m.archived,
            auto_archive_duration: m.auto_archive_duration,
            archive_timestamp: m.archive_timestamp,
            locked: m.locked,
            invitable: m.invitable,
            create_timestamp: m.create_timestamp,
        }),
        thread_member: c.member.map(|m| ProjectedThreadMember {
            user_id: m.user_id.and_then(|id| id.parse().ok()),
            join_timestamp: m.join_timestamp,
            flags: m.flags,
        }),
        voice_start_time: c.voice_start_time,
        voice_status: c.voice_status,
        live_streams: Vec::new(),
        is_private: false,
    })
}
#[derive(Clone, uniffi::Record)]
pub struct ArchivedThreadView {
    pub channel: AccountChannel,
    pub archive_timestamp: Option<String>,
}
#[derive(Clone, uniffi::Record)]
pub struct ArchivedThreadPageView {
    pub threads: Vec<ArchivedThreadView>,
    pub has_more: bool,
}
impl From<pc_http::ArchivedThreadsPage> for ArchivedThreadPageView {
    fn from(page: pc_http::ArchivedThreadsPage) -> Self {
        Self {
            has_more: page.has_more,
            threads: page
                .threads
                .into_iter()
                .map(|thread| {
                    let mut channel: AccountChannel = thread.channel.into();
                    if let Some(metadata) = thread.thread_metadata.as_ref() {
                        channel.thread_archived = metadata.archived.or(channel.thread_archived);
                    }
                    ArchivedThreadView {
                        channel,
                        archive_timestamp: thread.thread_metadata.and_then(|m| m.archive_timestamp),
                    }
                })
                .collect(),
        }
    }
}
#[derive(Clone, uniffi::Record)]
pub struct AccountChannel {
    pub thread_archived: Option<bool>,
    pub last_message_id: Option<u64>,
    pub message_count: Option<u32>,
    pub id: u64,
    pub guild_id: Option<u64>,
    pub name: String,
    pub kind: u8,
    pub parent_id: Option<u64>,
    pub position: i32,
    pub topic: Option<String>,
    pub nsfw: Option<bool>,
    /// Per-user send cooldown in seconds. Zero means slowmode is off.
    pub slowmode: u32,
    pub recipients: Vec<AccountUser>,
    /// The forum tags applied to a post. Empty for every channel that is not a forum post.
    pub applied_tags: Vec<u64>,
    /// The RTP region a voice or stage channel is pinned to. Absent means Discord picks
    /// the closest region for each call.
    pub rtc_region: Option<String>,
    /// Whether the signed-in account is a member of this thread.
    pub is_thread_member: bool,
    /// A one-to-one DM waiting for current-account consent.
    #[uniffi(default = false)]
    pub is_message_request: bool,
    /// The group's custom icon, when one is set.
    #[uniffi(default = None)]
    pub icon_url: Option<String>,
    /// Whether a thread is locked. Absent when the response did not say.
    #[uniffi(default = None)]
    pub thread_locked: Option<bool>,
    /// Who started a thread.
    #[uniffi(default = None)]
    pub thread_owner_id: Option<u64>,
}
impl From<pc_model::Channel> for AccountChannel {
    fn from(v: pc_model::Channel) -> Self {
        Self {
            thread_archived: v.thread_metadata.as_ref().and_then(|m| m.archived),
            thread_locked: v.thread_metadata.as_ref().and_then(|m| m.locked),
            thread_owner_id: v.owner_id.map(|id| id.0),
            last_message_id: v.last_message_id.map(|id| id.0),
            message_count: v.message_count,
            id: v.id.0,
            guild_id: v.guild_id.map(|v| v.0),
            name: v.name.unwrap_or_default(),
            kind: v.kind.into(),
            parent_id: v.parent_id.map(|v| v.0),
            position: v.position,
            topic: v.topic,
            nsfw: v.nsfw,
            slowmode: v.rate_limit_per_user,
            recipients: v.recipients.into_iter().map(Into::into).collect(),
            applied_tags: v.applied_tags.into_iter().map(|t| t.0).collect(),
            rtc_region: v.rtc_region,
            is_thread_member: v.member.is_some(),
            is_message_request: v.guild_id.is_none()
                && v.kind == pc_model::ChannelType::Dm
                && v.is_message_request == Some(true),
            icon_url: if v.guild_id.is_none() && v.kind == pc_model::ChannelType::GroupDm {
                group_dm_icon_url(v.id.0, v.icon.as_deref())
            } else {
                None
            },
        }
    }
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct RefreshedUrl {
    pub original: String,
    pub refreshed: String,
}
fn is_attachment_url(url: &str) -> bool {
    [
        "https://cdn.discordapp.com/attachments/",
        "https://cdn.discordapp.com/ephemeral-attachments/",
    ]
    .iter()
    .any(|prefix| url.starts_with(prefix))
        && !url.contains('@')
}
fn project_user(user: &pc_account::User) -> Option<AccountUser> {
    let id = user.id.parse().ok()?;
    let username = user
        .username
        .clone()
        .unwrap_or_else(|| "Unknown user".into());
    Some(AccountUser {
        id,
        display_name: user
            .display_name
            .clone()
            .unwrap_or_else(|| username.clone()),
        username,
        bot: user.bot.unwrap_or(false),
        avatar_url: avatar_url(id, user.avatar.as_deref()),
        status: user.status.clone(),
        activities: user.activities.iter().filter_map(activity_text).collect(),
        activity_views: user
            .activities
            .iter()
            .filter_map(project_activity)
            .collect(),
        avatar_decoration: user.avatar_decoration.as_ref().and_then(project_decoration),
        nameplate: user.nameplate.as_ref().and_then(project_nameplate),
        name_style: user.name_style.as_ref().and_then(project_name_style),
        guild_tag: user.guild_tag.as_ref().map(project_guild_tag),
    })
}
fn activity_text(a: &pc_account::Activity) -> Option<String> {
    let text = if a.kind == Some(4) {
        a.state.clone()
    } else {
        a.name
            .as_ref()
            .filter(|name| !name.is_empty())
            .map(|name| match a.kind {
                Some(0) => format!("Playing {name}"),
                Some(1) => format!("Streaming {name}"),
                Some(2) => format!("Listening to {name}"),
                Some(3) => format!("Watching {name}"),
                Some(5) => format!("Competing in {name}"),
                _ => name.clone(),
            })
    };
    text.filter(|v| !v.is_empty())
}
fn project_activity(a: &pc_account::Activity) -> Option<ActivityView> {
    Some(ActivityView {
        text: activity_text(a)?,
        kind: a.kind,
        name: a.name.clone(),
        state: a.state.clone(),
        details: a.details.clone(),
        url: a.url.clone(),
        emoji: a.emoji.as_ref().map(|e| ActivityEmojiView {
            name: e.name.clone(),
            id: e.id.clone(),
            animated: e.animated,
        }),
        assets: a.assets.as_ref().map(|x| ActivityAssetsView {
            large_image: x
                .large_image
                .as_deref()
                .map(|key| activity_image(key, a.application_id.as_deref())),
            large_text: x.large_text.clone(),
            small_image: x
                .small_image
                .as_deref()
                .map(|key| activity_image(key, a.application_id.as_deref())),
            small_text: x.small_text.clone(),
        }),
        timestamps: a.timestamps.as_ref().map(|x| ActivityTimestampsView {
            start: x.start,
            end: x.end,
        }),
        party: a.party.as_ref().map(|x| ActivityPartyView {
            id: x.id.clone(),
            current: x.current,
            max: x.max,
        }),
        buttons: a
            .buttons
            .iter()
            .map(|b| ActivityButtonView {
                label: b.label.clone(),
                url: b.url.clone(),
            })
            .collect(),
        spotify_track_id: a
            .sync_id
            .clone()
            .filter(|_| a.kind == Some(2) && a.name.as_deref() == Some("Spotify"))
            .filter(|id| id.len() <= 64 && id.bytes().all(|b| b.is_ascii_alphanumeric())),
    })
}
#[derive(Clone, uniffi::Record)]
pub struct AccountGuild {
    pub id: u64,
    pub name: String,
    pub icon_url: Option<String>,
}
#[derive(Clone, uniffi::Record)]
pub struct AccountFolder {
    pub id: Option<u64>,
    pub name: Option<String>,
    pub color: Option<u32>,
    pub guild_ids: Vec<u64>,
}
#[derive(Clone, uniffi::Record)]
pub struct AccountProjection {
    pub user: Option<AccountUser>,
    pub guilds: Vec<AccountGuild>,
    pub folders: Vec<AccountFolder>,
    pub private_channels: Vec<AccountChannel>,
    /// Applications the account has commands for, sorted ascending.
    pub application_ids: Vec<u64>,
    /// Account preferences as last reported by the gateway.
    pub settings: UserSettingsView,
    /// Private notes the account keeps about other users, sorted by user id.
    pub notes: Vec<UserNoteView>,
}
/// One private note the account keeps about another user.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct UserNoteView {
    pub user_id: u64,
    pub note: String,
}
fn project_notes(snapshot: &pc_account::AccountSnapshot) -> Vec<UserNoteView> {
    let mut notes: Vec<UserNoteView> = snapshot
        .notes
        .iter()
        .filter_map(|(id, note)| {
            Some(UserNoteView {
                user_id: id.parse().ok()?,
                note: note.clone(),
            })
        })
        .collect();
    notes.sort_by_key(|n| n.user_id);
    notes
}
/// One guild channel as the quick switcher lists it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct QuickSwitcherChannelView {
    pub guild_id: u64,
    pub channel_id: u64,
    pub name: Option<String>,
    /// Raw Discord channel type.
    pub kind: Option<u64>,
    pub parent_id: Option<u64>,
    pub topic: Option<String>,
    pub position: Option<i64>,
    /// VIEW_CHANNEL for the signed-in account; `Unknown` while the projection is incomplete.
    pub visibility: ChannelVisibility,
}
fn project_quick_switcher(s: &pc_account::AccountSnapshot) -> Vec<QuickSwitcherChannelView> {
    let mut out = Vec::new();
    // Guild positions first, then any guild they do not name, in id order.
    let mut guilds: Vec<&str> = s
        .guild_positions
        .iter()
        .map(String::as_str)
        .filter(|id| s.guilds.contains_key(*id))
        .collect();
    let named: std::collections::HashSet<&str> = guilds.iter().copied().collect();
    guilds.extend(
        s.guilds
            .keys()
            .map(String::as_str)
            .filter(|id| !named.contains(id)),
    );
    for guild in guilds {
        let Ok(guild_id) = guild.parse::<u64>() else {
            continue;
        };
        let Some(channels) = s.guild_channels(guild) else {
            continue;
        };
        let visibility: std::collections::HashMap<String, pc_account::permissions::Visibility> = s
            .guild_channel_visibilities(guild)
            .unwrap_or_default()
            .into_iter()
            .collect();
        out.extend(channels.into_iter().filter_map(|c| {
            Some(QuickSwitcherChannelView {
                guild_id,
                channel_id: c.id.parse().ok()?,
                visibility: match visibility.get(&c.id) {
                    Some(pc_account::permissions::Visibility::Allowed) => {
                        ChannelVisibility::Allowed
                    }
                    Some(pc_account::permissions::Visibility::Denied) => ChannelVisibility::Denied,
                    _ => ChannelVisibility::Unknown,
                },
                name: c.name,
                kind: c.kind,
                parent_id: c.parent_id.and_then(|id| id.parse().ok()),
                topic: c.topic,
                position: c.position,
            })
        }));
    }
    out
}
/// The account preferences the client can change. A field is `None` until the gateway
/// reports it.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct UserSettingsView {
    pub theme: Option<String>,
    pub locale: Option<String>,
    pub message_display_compact: Option<bool>,
    pub inline_attachment_media: Option<bool>,
    pub render_embeds: Option<bool>,
    pub gif_auto_play: Option<bool>,
    pub animate_emoji: Option<bool>,
    pub explicit_content_filter: Option<u8>,
    pub friend_source_flags: Option<FriendSourceFlagsView>,
    pub default_guilds_restricted: Option<bool>,
    pub restricted_guilds: Vec<u64>,
    pub filter_requests: Option<bool>,
    pub unfiltered_guilds: Vec<u64>,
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
fn project_user_settings(settings: &pc_account::UserSettings) -> UserSettingsView {
    UserSettingsView {
        theme: settings.theme.clone(),
        locale: settings.locale.clone(),
        message_display_compact: settings.message_display_compact,
        inline_attachment_media: settings.inline_attachment_media,
        render_embeds: settings.render_embeds,
        gif_auto_play: settings.gif_auto_play,
        animate_emoji: settings.animate_emoji,
        explicit_content_filter: settings.explicit_content_filter,
        friend_source_flags: settings
            .friend_source_flags
            .map(|flags| FriendSourceFlagsView {
                all: flags.all,
                mutual_guilds: flags.mutual_guilds,
                mutual_friends: flags.mutual_friends,
            }),
        default_guilds_restricted: settings.default_guilds_restricted,
        restricted_guilds: settings.restricted_guilds.clone().unwrap_or_default(),
        filter_requests: settings.filter_requests,
        unfiltered_guilds: settings.unfiltered_guilds.clone().unwrap_or_default(),
        allow_accessibility_detection: settings.allow_accessibility_detection,
        detect_platform_accounts: settings.detect_platform_accounts,
        passwordless: settings.passwordless,
        contact_sync_enabled: settings.contact_sync_enabled,
        activity_joining_restricted: settings.activity_joining_restricted,
        view_nsfw_guilds: settings.view_nsfw_guilds,
        view_nsfw_commands: settings.view_nsfw_commands,
        developer_mode: settings.developer_mode,
        disable_games_tab: settings.disable_games_tab,
        enable_tts_command: settings.enable_tts_command,
        stream_notifications_enabled: settings.stream_notifications_enabled,
        show_current_game: settings.show_current_game,
    }
}
fn project_guild_roles(s: &pc_account::AccountSnapshot, guild_id: u64) -> Option<Vec<MemberRole>> {
    s.guilds
        .get(&guild_id.to_string())
        .and_then(|g| g.roles.as_ref())
        .map(|rs| {
            rs.iter()
                .filter_map(|r| {
                    Some(MemberRole {
                        id: r.id.parse().ok()?,
                        name: r.name.clone(),
                        color: r.color,
                        position: r.position,
                        hoist: r.hoist,
                        mentionable: r.mentionable,
                        managed: r.managed,
                    })
                })
                .collect()
        })
}
fn project_account(snapshot: &pc_account::AccountSnapshot) -> AccountProjection {
    let guilds =
        snapshot
            .guilds
            .values()
            .filter_map(|g| {
                let id = g.id.parse().ok()?;
                Some(AccountGuild {
                    id,
                    name: g.name.clone().unwrap_or_default(),
                    icon_url: g.icon.as_deref().filter(|h| asset_hash(h)).map(|h| {
                        format!("https://cdn.discordapp.com/icons/{id}/{h}.webp?size=128")
                    }),
                })
            })
            .collect();
    let mut folders: Vec<AccountFolder> = snapshot
        .guild_folders
        .iter()
        .map(|f| AccountFolder {
            id: f.id.as_deref().and_then(|id| id.parse().ok()),
            name: f.name.clone(),
            color: f.color.and_then(|v| u32::try_from(v).ok()),
            guild_ids: f
                .guild_ids
                .iter()
                .filter_map(|id| id.parse().ok())
                .collect(),
        })
        .collect();
    let seen: std::collections::HashSet<_> = folders
        .iter()
        .flat_map(|f| f.guild_ids.iter().copied())
        .collect();
    for id in &snapshot.guild_positions {
        if let Ok(id) = id.parse()
            && !seen.contains(&id)
        {
            folders.push(AccountFolder {
                id: None,
                name: None,
                color: None,
                guild_ids: vec![id],
            });
        }
    }
    let private_channels = snapshot
        .private_channels
        .iter()
        .filter_map(|c| {
            let id = c.id.parse().ok()?;
            Some(AccountChannel {
                thread_archived: None,
                last_message_id: c.last_message_id.as_ref().and_then(|id| id.parse().ok()),
                message_count: None,
                id,
                guild_id: None,
                name: c.name.clone().unwrap_or_default(),
                kind: c.kind.unwrap_or(1) as u8,
                parent_id: None,
                position: 0,
                topic: None,
                nsfw: None,
                slowmode: 0,
                recipients: c
                    .recipient_ids
                    .iter()
                    .filter_map(|id| match snapshot.contact(id) {
                        Some(user) => project_user(&user),
                        None if c.kind == Some(3) => project_user(&pc_account::User {
                            id: id.clone(),
                            ..Default::default()
                        }),
                        None => None,
                    })
                    .collect(),
                applied_tags: Vec::new(),
                rtc_region: None,
                is_thread_member: false,
                is_message_request: c.kind == Some(1) && c.is_message_request,
                icon_url: if c.kind == Some(3) {
                    group_dm_icon_url(id, c.icon.as_deref())
                } else {
                    None
                },
                thread_locked: None,
                thread_owner_id: None,
            })
        })
        .collect();
    AccountProjection {
        user: snapshot.current_user().and_then(project_user),
        guilds,
        folders,
        private_channels,
        application_ids: snapshot.application_ids(),
        settings: project_user_settings(snapshot.user_settings()),
        notes: project_notes(snapshot),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn guild_role_view_maps_ids_and_flags() {
        let view = project_guild_role(pc_http::GuildRole {
            id: pc_model::Snowflake(7),
            name: "Mods".into(),
            color: 0xFF0000,
            hoist: true,
            position: 3,
            permissions: "8".into(),
            mentionable: false,
            managed: true,
        });
        assert_eq!(view.id, 7);
        assert_eq!(view.name, "Mods");
        assert_eq!(view.color, 0xFF0000);
        assert!(view.hoist);
        assert_eq!(view.position, 3);
        assert_eq!(view.permissions, "8");
        assert!(!view.mentionable);
        assert!(view.managed);
    }
    #[test]
    fn search_request_maps_every_filter_to_the_http_query() {
        let query = search_query(SearchRequest {
            content: Some("hello".into()),
            author_ids: vec![1],
            channel_ids: vec![2],
            has: vec!["image".into()],
            min_id: Some(3),
            max_id: Some(4),
            offset: 25,
            sort_by: Some(SearchSort::Timestamp),
            sort_order: Some(SortOrder::Ascending),
            pinned: Some(true),
            mention: Some(5),
            link: Some("example.com".into()),
            embed_type: Some("video".into()),
            attachment_filename: Some("a.png".into()),
            attachment_extension: Some("png".into()),
            include_nsfw: Some(true),
            slop: Some(1),
        });
        assert_eq!(query.content.as_deref(), Some("hello"));
        assert_eq!(query.author_ids, vec![1]);
        assert_eq!(query.channel_ids, vec![2]);
        assert_eq!(query.has, vec!["image".to_string()]);
        assert_eq!(query.min_id, Some(3));
        assert_eq!(query.max_id, Some(4));
        assert_eq!(query.offset, 25);
        assert_eq!(query.sort_by, Some(pc_http::SearchSort::Timestamp));
        assert_eq!(query.sort_order, Some(pc_http::SortOrder::Ascending));
        assert_eq!(query.pinned, Some(true));
        assert_eq!(query.mention, Some(5));
        assert_eq!(query.link.as_deref(), Some("example.com"));
        assert_eq!(query.embed_type.as_deref(), Some("video"));
        assert_eq!(query.attachment_filename.as_deref(), Some("a.png"));
        assert_eq!(query.attachment_extension.as_deref(), Some("png"));
        assert_eq!(query.include_nsfw, Some(true));
        assert_eq!(query.slop, Some(1));
        let absent = search_query(SearchRequest {
            content: None,
            author_ids: vec![],
            channel_ids: vec![],
            has: vec![],
            min_id: None,
            max_id: None,
            offset: 0,
            sort_by: None,
            sort_order: None,
            pinned: None,
            mention: None,
            link: None,
            embed_type: None,
            attachment_filename: None,
            attachment_extension: None,
            include_nsfw: None,
            slop: None,
        });
        assert_eq!(absent.sort_by, None);
        assert_eq!(absent.sort_order, None);
        assert_eq!(absent.pinned, None);
        assert_eq!(absent.mention, None);
        assert_eq!(absent.link, None);
        assert_eq!(absent.embed_type, None);
        assert_eq!(absent.attachment_filename, None);
        assert_eq!(absent.attachment_extension, None);
        assert_eq!(absent.include_nsfw, None);
        assert_eq!(absent.slop, None);
    }
    #[test]
    fn guild_profile_artwork_uses_the_requested_server_without_a_guild_object() {
        let wire: pc_http::UserProfileResponse = serde_json::from_value(serde_json::json!({
            "user":{"id":"2","username":"two"},
            "user_profile":{"bio":"global","banner":"global_hash","pronouns":"global pronouns"},
            "guild_member":{"avatar":"server_avatar"},
            "guild_member_profile":{"guild_id":"5","bio":"server","banner":"server_hash","pronouns":"server pronouns"}
        })).unwrap();
        let global = project_profile(wire.clone(), None);
        assert!(
            global
                .banner_url
                .unwrap()
                .contains("/banners/2/global_hash.webp")
        );
        assert!(global.guild_avatar_url.is_none());
        let server = project_profile(wire, Some(5));
        assert!(
            server
                .banner_url
                .unwrap()
                .contains("/guilds/5/users/2/banners/server_hash.webp")
        );
        assert!(
            server
                .guild_avatar_url
                .unwrap()
                .contains("/guilds/5/users/2/avatars/server_avatar.webp")
        );
        assert_eq!(server.guild_bio.as_deref(), Some("server"));
        assert_eq!(server.pronouns.as_deref(), Some("server pronouns"));
    }

    #[test]
    fn profile_theme_colors_prefer_the_server_theme_and_need_both_colors() {
        let wire: pc_http::UserProfileResponse = serde_json::from_value(serde_json::json!({
            "user":{"id":"2","username":"two"},
            "user_profile":{"theme_colors":[1, 2]},
            "guild_member_profile":{"guild_id":"5","theme_colors":[3, 4]}
        }))
        .unwrap();
        assert_eq!(project_profile(wire.clone(), None).theme_colors, vec![1, 2]);
        assert_eq!(project_profile(wire, Some(5)).theme_colors, vec![3, 4]);
        let partial: pc_http::UserProfileResponse = serde_json::from_value(serde_json::json!({
            "user":{"id":"2","username":"two"},
            "user_profile":{"theme_colors":[1]}
        }))
        .unwrap();
        assert!(project_profile(partial, None).theme_colors.is_empty());
    }

    #[test]
    fn invite_profile_and_member_projections_keep_optional_data_explicit() {
        let user = |id: u64, name: &str| pc_model::User {
            id: pc_model::Snowflake(id),
            username: name.into(),
            global_name: None,
            avatar: None,
            bot: false,
            member: None,
            avatar_decoration_data: None,
            collectibles: None,
            display_name_styles: None,
            primary_guild: None,
            clan: None,
        };
        let invite = project_invite(pc_http::InviteInfo {
            code: "abc".into(),
            guild: Some(pc_http::InviteGuild {
                id: pc_model::Snowflake(5),
                name: "Server".into(),
                icon: Some("hash_1".into()),
                description: Some("desc".into()),
            }),
            channel: Some(pc_http::InviteChannel {
                id: pc_model::Snowflake(6),
                name: Some("general".into()),
                kind: Some(0),
            }),
            inviter: Some(user(7, "inviter")),
            approximate_member_count: Some(42),
            approximate_presence_count: None,
            expires_at: Some("2026-02-01T00:00:00Z".into()),
        });
        assert_eq!(invite.guild_id, Some(5));
        assert_eq!(invite.guild_name.as_deref(), Some("Server"));
        assert!(
            invite
                .guild_icon_url
                .as_deref()
                .unwrap()
                .contains("/icons/5/hash_1.webp")
        );
        assert_eq!(invite.inviter.as_ref().unwrap().id, 7);
        assert_eq!(invite.presence_count, None);
        let profile = project_profile(
            pc_http::UserProfileResponse {
                user: user(2, "two"),
                user_profile: Some(pc_http::UserProfileDetails {
                    bio: Some("bio".into()),
                    pronouns: Some("they/them".into()),
                    accent_color: Some(0x123456),
                    banner: Some("banner_hash".into()),
                    theme_colors: None,
                }),
                guild_member_profile: None,
                guild_member: Some(pc_http::ProfileGuildMember {
                    nick: Some("nick".into()),
                    avatar: Some("guild_hash".into()),
                    banner: None,
                    bio: Some("server bio".into()),
                    roles: vec![pc_model::Snowflake(7)],
                    joined_at: None,
                }),
                guild: Some(pc_http::InviteGuild {
                    id: pc_model::Snowflake(5),
                    name: "Server".into(),
                    icon: None,
                    description: None,
                }),
                mutual_guilds: Some(vec![pc_http::MutualGuild {
                    id: pc_model::Snowflake(5),
                    nick: Some("there".into()),
                }]),
                mutual_friends: Some(vec![user(3, "three")]),
                mutual_friends_count: Some(1),
                connected_accounts: Some(vec![pc_http::ConnectedAccount {
                    kind: "github".into(),
                    id: "x".into(),
                    name: Some("x".into()),
                    verified: true,
                }]),
                collectibles: Some(vec![
                    pc_http::ProfileCollectible {
                        sku_id: pc_model::Snowflake(20),
                        kind: pc_http::PROFILE_EFFECT_KIND,
                        expires_at: None,
                    },
                    pc_http::ProfileCollectible {
                        sku_id: pc_model::Snowflake(30),
                        kind: pc_http::PROFILE_FRAME_KIND,
                        expires_at: None,
                    },
                ]),
                profile_effect: None,
                private: false,
                widgets: Vec::new(),
            },
            Some(5),
        );
        assert_eq!(profile.user.id, 2);
        assert_eq!(profile.profile_effect_sku, Some(20));
        assert_eq!(profile.profile_frame_sku, Some(30));
        assert_eq!(profile.bio.as_deref(), Some("bio"));
        assert_eq!(profile.guild_nick.as_deref(), Some("nick"));
        assert_eq!(profile.guild_role_ids, vec![7]);
        assert!(
            profile
                .banner_url
                .as_deref()
                .unwrap()
                .contains("/banners/2/banner_hash.webp")
        );
        assert!(
            profile
                .guild_avatar_url
                .as_deref()
                .unwrap()
                .contains("/guilds/5/users/2/avatars/guild_hash.webp")
        );
        assert_eq!(profile.mutual_friends.len(), 1);
        assert!(profile.connected_accounts[0].verified);
        let member = project_fetched_member(
            5,
            pc_http::GuildMember {
                nick: Some("nick".into()),
                avatar: Some("guild_hash".into()),
                roles: vec![pc_model::Snowflake(7), pc_model::Snowflake(8)],
                joined_at: None,
                premium_since: None,
                communication_disabled_until: None,
                mute: Some(true),
                deaf: None,
                flags: Some(2),
                user: Some(user(2, "two")),
            },
        )
        .unwrap();
        assert_eq!(member.user_id, 2);
        assert_eq!(member.role_ids, vec![7, 8]);
        assert_eq!(member.mute, Some(true));
        assert_eq!(member.deaf, None);
        assert!(
            member
                .guild_avatar_url
                .as_deref()
                .unwrap()
                .contains("/guilds/5/users/2/avatars/guild_hash.webp")
        );
        assert!(
            project_fetched_member(
                5,
                pc_http::GuildMember {
                    nick: None,
                    avatar: None,
                    roles: vec![],
                    joined_at: None,
                    premium_since: None,
                    communication_disabled_until: None,
                    mute: None,
                    deaf: None,
                    flags: None,
                    user: None,
                }
            )
            .is_none()
        );
        let payload = private_channel_payload(&pc_model::Channel {
            thread_metadata: None,
            last_message_id: None,
            message_count: None,
            id: pc_model::Snowflake(9),
            kind: pc_model::ChannelType::GroupDm,
            is_message_request: None,
            name: Some("Group".into()),
            icon: None,
            guild_id: None,
            parent_id: None,
            position: 0,
            topic: None,
            nsfw: None,
            rate_limit_per_user: 0,
            recipients: vec![user(2, "two")],
            applied_tags: Vec::new(),
            rtc_region: None,
            member: None,
            owner_id: None,
        });
        assert_eq!(payload["id"], 9);
        assert_eq!(payload["type"], 3);
        assert_eq!(payload["name"], "Group");
        assert_eq!(payload["recipients"][0]["id"], 2);
    }
    #[test]
    fn rest_channel_preserves_age_restriction() {
        for expected in [Some(true), Some(false), None] {
            let mut payload = serde_json::json!({"id": "42", "type": 15, "name": "forum"});
            if let Some(nsfw) = expected {
                payload["nsfw"] = serde_json::json!(nsfw);
            }
            let rest_channel: pc_model::Channel = serde_json::from_value(payload).unwrap();
            let patch = serde_json::to_value(&rest_channel).unwrap();
            assert_eq!(
                patch.get("nsfw").and_then(serde_json::Value::as_bool),
                expected
            );
            assert_eq!(patch.get("nsfw").is_some(), expected.is_some());
            assert_eq!(AccountChannel::from(rest_channel).nsfw, expected);
        }
    }
    #[test]
    fn read_state_projection_and_event_classification() {
        let unknown = project_read_state(3, None);
        assert!(!unknown.known);
        assert_eq!(unknown.mention_count, None);
        let view = project_read_state(
            3,
            Some(pc_account::ChannelReadState {
                last_message_id: Some("42".into()),
                mention_count: Some(7),
                flags: Some(128),
                last_pin_timestamp: Some("date".into()),
                last_viewed: Some(9),
                pings: vec![],
            }),
        );
        assert!(view.known);
        assert_eq!(
            (
                view.last_message_id,
                view.mention_count,
                view.flags,
                view.last_viewed
            ),
            (Some(42), Some(7), Some(128), Some(9))
        );
        let account = pc_account::AccountState::default();
        for (kind, payload) in [
            ("MESSAGE_ACK", serde_json::json!({"channel_id":"3"})),
            ("THREAD_DELETE", serde_json::json!({"id":"3"})),
            ("CHANNEL_DELETE", serde_json::json!({"id":"3"})),
        ] {
            assert!(account_delta(&account, kind, &payload).contains(
                &pc_store::Change::ReadStatesChanged {
                    ids: vec![3],
                    all: false
                }
            ));
        }
        assert!(
            account_delta(&account, "GUILD_DELETE", &serde_json::json!({"id":"2"})).contains(
                &pc_store::Change::ReadStatesChanged {
                    ids: vec![],
                    all: true
                }
            )
        );
    }
    struct ControlledSocket {
        frames: tokio::sync::Mutex<tokio::sync::mpsc::UnboundedReceiver<WsFrame>>,
        sent: Option<tokio::sync::mpsc::UnboundedSender<WsFrame>>,
    }
    #[async_trait::async_trait]
    impl WsConnection for ControlledSocket {
        async fn receive(&self) -> Result<WsFrame, TransportError> {
            Ok(self.frames.lock().await.recv().await.unwrap())
        }
        async fn send(&self, frame: WsFrame) -> Result<(), TransportError> {
            if let Some(sent) = &self.sent {
                let _ = sent.send(frame);
            }
            Ok(())
        }
        fn close(&self, _: u16, _: String) {}
    }
    struct ControlledTransport(Arc<ControlledSocket>);
    #[async_trait::async_trait]
    impl WsTransport for ControlledTransport {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            Ok(WsConnectionHandle::new(self.0.clone()))
        }
    }
    #[tokio::test]
    async fn detected_game_uses_existing_gateway_and_clears_on_exit() {
        let (frames, receiver) = tokio::sync::mpsc::unbounded_channel();
        let (out, mut sent) = tokio::sync::mpsc::unbounded_channel();
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: String::new(),
            },
            Arc::new(Http),
            Arc::new(ControlledTransport(Arc::new(ControlledSocket {
                frames: tokio::sync::Mutex::new(receiver),
                sent: Some(out),
            }))),
        );
        let emit = |value: serde_json::Value| {
            frames
                .send(WsFrame::Text {
                    text: value.to_string(),
                })
                .unwrap()
        };
        emit(serde_json::json!({"op":10,"d":{"heartbeat_interval":41250}}));
        emit(
            serde_json::json!({"op":0,"s":1,"t":"READY","d":{"session_id":"fixture","user":{"id":"1"},"guilds":[],"user_settings":{"status":"idle","show_current_game":true,"custom_status":{"text":"Busy"}}}}),
        );
        client.start("fixture-token".into()).unwrap();
        async fn presence(
            sent: &mut tokio::sync::mpsc::UnboundedReceiver<WsFrame>,
        ) -> serde_json::Value {
            tokio::time::timeout(std::time::Duration::from_secs(3), async {
                loop {
                    if let Some(WsFrame::Text { text }) = sent.recv().await {
                        let frame: serde_json::Value = serde_json::from_str(&text).unwrap();
                        if frame["op"] == 3 {
                            return frame["d"].clone();
                        }
                    }
                }
            })
            .await
            .unwrap()
        }
        client.set_detected_game(1, Some("Chess".into())).unwrap();
        let game = serde_json::json!({"name":"Chess","type":0});
        let custom = serde_json::json!({"name":"Custom Status","type":4,"state":"Busy"});
        let first = presence(&mut sent).await;
        assert_eq!(first["status"], "idle");
        assert_eq!(first["activities"], serde_json::json!([game, custom]));
        client
            .set_presence("dnd".into(), Some("Quiet".into()))
            .unwrap();
        let second = presence(&mut sent).await;
        assert_eq!(second["status"], "dnd");
        assert_eq!(second["activities"][0], game);
        client.set_detected_game(1, None).unwrap();
        let cleared = presence(&mut sent).await;
        assert_eq!(cleared["status"], "dnd");
        assert_eq!(
            cleared["activities"],
            serde_json::json!([{"name":"Custom Status","type":4,"state":"Quiet"}])
        );
        client.shutdown(false).await;
        assert!(client.set_detected_game(1, Some("Chess".into())).is_err());
    }
    struct HistoryGate {
        entered: tokio::sync::Notify,
        request: Mutex<Option<HttpRequest>>,
        response: tokio::sync::Mutex<Option<tokio::sync::oneshot::Receiver<Vec<u8>>>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for HistoryGate {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            if !request.url.contains("/messages")
                && !request.url.contains("/threads/archived/")
                && !request.url.contains("/threads/search?")
                && !request.url.contains("/relationships/")
                && !request.url.contains("/thread-members/@me")
                && !request.url.ends_with("/recipients/@me")
                && !request.url.ends_with("/users/@me/channels")
            {
                return Ok(HttpResponse {
                    status: 200,
                    headers: vec![],
                    body: b"{}".to_vec(),
                });
            }
            *self.request.lock_recover() = Some(request);
            let response = self.response.lock().await.take().unwrap();
            self.entered.notify_one();
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: response.await.unwrap(),
            })
        }
    }
    #[tokio::test]
    async fn around_response_after_gateway_delete_stays_deleted() {
        let (frames, receiver) = tokio::sync::mpsc::unbounded_channel();
        let (release, response) = tokio::sync::oneshot::channel();
        let http = Arc::new(HistoryGate {
            entered: tokio::sync::Notify::new(),
            request: Mutex::new(None),
            response: tokio::sync::Mutex::new(Some(response)),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(ControlledTransport(Arc::new(ControlledSocket {
                frames: tokio::sync::Mutex::new(receiver),
                sent: None,
            }))),
        );
        let emit = |value: serde_json::Value| {
            frames
                .send(WsFrame::Text {
                    text: value.to_string(),
                })
                .unwrap()
        };
        emit(serde_json::json!({"op":10,"d":{"heartbeat_interval":41250}}));
        emit(
            serde_json::json!({"op":0,"s":1,"t":"READY","d":{"session_id":"test","user":{"id":"1"},"guilds":[]}}),
        );
        client.open_channel(3);
        client.start("fixture-token".into()).unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop {
                if client
                    .next_changes()
                    .await
                    .unwrap()
                    .changes
                    .contains(&Change::GuildListInvalidated)
                {
                    break;
                }
            }
        })
        .await
        .unwrap();
        let initial: pc_model::Message = serde_json::from_slice(&fixture_page())
            .map(|v: Vec<pc_model::Message>| v.into_iter().next().unwrap())
            .unwrap();
        client.messages.lock_recover().insert(initial.clone());
        let mut second = initial;
        second.id = pc_model::Snowflake(11);
        client.messages.lock_recover().insert(second);
        let request_client = client.clone();
        let request =
            tokio::spawn(async move { request_client.channel_messages_around(3, 10, 100).await });
        http.entered.notified().await;
        {
            let request = http.request.lock_recover();
            let request = request.as_ref().unwrap();
            assert!(request.url.contains("limit=100"));
            assert!(request.url.contains("around=10"));
            assert!(request.headers.iter().any(
                |h| h.name.eq_ignore_ascii_case("authorization") && h.value == "fixture-token"
            ));
        }
        emit(
            serde_json::json!({"op":0,"s":2,"t":"MESSAGE_UPDATE","d":{"id":"11","channel_id":"3","content":"fresh"}}),
        );
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop { if client.next_changes().await.unwrap().changes.iter().any(|c| matches!(c, Change::Messages { ops, .. } if ops.iter().any(|op| matches!(op, MessageOp::Upsert { message } if message.id == 11 && message.content == "fresh")))) { break; } }
        }).await.unwrap();
        emit(
            serde_json::json!({"op":0,"s":3,"t":"MESSAGE_DELETE","d":{"id":"10","channel_id":"3"}}),
        );
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop { if client.next_changes().await.unwrap().changes.iter().any(|c| matches!(c, Change::Messages { ops, .. } if ops.contains(&MessageOp::Remove { id: 10 }))) { break; } }
        }).await.unwrap();
        release.send(serde_json::to_vec(&serde_json::json!([
            {"id":"10","channel_id":"3","author":{"id":"1","username":"fixture"},"content":"stale","timestamp":"2026-11-09T10:00:00Z"},
            {"id":"11","channel_id":"3","author":{"id":"1","username":"fixture"},"content":"stale","timestamp":"2026-11-09T10:00:00Z"}
        ])).unwrap()).unwrap();
        let page = request.await.unwrap().unwrap();
        assert_eq!(page.len(), 1);
        assert_eq!(page[0].content, "fresh");
        assert!(client.messages.lock_recover().get(3, 10).is_none());
        let (release, response) = tokio::sync::oneshot::channel();
        *http.response.lock().await = Some(response);
        let request_client = client.clone();
        let request =
            tokio::spawn(async move { request_client.channel_messages_around(3, 10, 50).await });
        http.entered.notified().await;
        emit(
            serde_json::json!({"op":0,"s":4,"t":"READY","d":{"session_id":"test2","user":{"id":"1"},"guilds":[]}}),
        );
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop {
                if client
                    .next_changes()
                    .await
                    .unwrap()
                    .changes
                    .contains(&Change::GuildListInvalidated)
                {
                    break;
                }
            }
        })
        .await
        .unwrap();
        release.send(fixture_page()).unwrap();
        assert!(matches!(request.await.unwrap(), Err(CoreError::Cancelled)));
        client.shutdown(false).await;
    }
    fn gated_client() -> (
        Arc<PaneClient>,
        Arc<HistoryGate>,
        tokio::sync::oneshot::Sender<Vec<u8>>,
    ) {
        let (release, response) = tokio::sync::oneshot::channel();
        let http = Arc::new(HistoryGate {
            entered: tokio::sync::Notify::new(),
            request: Mutex::new(None),
            response: tokio::sync::Mutex::new(Some(response)),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http, release)
    }

    #[tokio::test]
    async fn message_request_consent_is_scoped_and_fences_stale_completions() {
        for (remove, reset) in [(false, false), (true, false), (false, true)] {
            let (client, http, release) = gated_client();
            client
                .account
                .apply_ready(serde_json::json!({"user":{"id":"1"},"private_channels":[
                    {"id":"20","type":1,"is_message_request":true},
                    {"id":"21","type":1},{"id":"22","type":3,"is_message_request":true},
                ]}))
                .unwrap();
            assert!(matches!(
                client.accept_message_request(20).await,
                Err(CoreError::InvalidState { .. })
            ));
            client.navigation.restore(pc_store::NavigationSnapshot {
                epoch: 1,
                user_id: Some(1),
                ..Default::default()
            });
            for other in [0, 21, 22, 23] {
                assert!(matches!(
                    client.accept_message_request(other).await,
                    Err(CoreError::InvalidState { .. })
                ));
            }
            assert!(http.request.lock_recover().is_none());
            let caller = client.clone();
            let request = tokio::spawn(async move { caller.accept_message_request(20).await });
            tokio::time::timeout(std::time::Duration::from_secs(2), http.entered.notified())
                .await
                .unwrap();
            assert!(
                client
                    .account
                    .private_channel("20")
                    .unwrap()
                    .is_message_request
            );
            {
                let held = http.request.lock_recover();
                let request = held.as_ref().unwrap();
                assert_eq!(request.method, "PUT");
                assert!(request.url.ends_with("/channels/20/recipients/@me"));
            }
            if remove {
                client
                    .account
                    .apply_dispatch("CHANNEL_DELETE", serde_json::json!({"id":"20"}))
                    .unwrap();
            }
            if reset {
                client.navigation.restore(pc_store::NavigationSnapshot {
                    epoch: 2,
                    user_id: Some(1),
                    ..Default::default()
                });
            }
            release.send(Vec::new()).unwrap();
            let result = request.await.unwrap();
            if reset {
                assert!(matches!(result, Err(CoreError::Cancelled)));
                assert!(
                    client
                        .account
                        .private_channel("20")
                        .unwrap()
                        .is_message_request
                );
            } else {
                result.unwrap();
                if remove {
                    assert!(client.account.private_channel("20").is_none());
                } else {
                    assert!(
                        !client
                            .account
                            .private_channel("20")
                            .unwrap()
                            .is_message_request
                    );
                    let change = tokio::time::timeout(
                        std::time::Duration::from_secs(2),
                        client.next_changes(),
                    )
                    .await
                    .unwrap()
                    .unwrap();
                    assert!(change.changes.contains(&Change::PrivateChannelsChanged));
                }
            }
            assert!(client.account.snapshot().relationships.is_empty());
            client.shutdown(false).await;
        }
    }

    #[tokio::test]
    async fn private_channel_metadata_survives_partial_rest_responses_and_clears_group_icon_on_request()
     {
        let http = Arc::new(FixedHttp {
            status: 200,
            body: br#"{"id":"22","type":3,"name":"Renamed"}"#,
            calls: Default::default(),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: String::new(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
            .account
            .apply_ready(serde_json::json!({"user":{"id":"1"},"private_channels":[
                {"id":"20","type":1,"is_message_request":true,"icon":"foreign_kind"},
                {"id":"22","type":3,"icon":"a_safe_hash","is_message_request":true},
                {"id":"23","type":3,"icon":"../unsafe"},
            ]}))
            .unwrap();
        let projected = client.projected_private_channels();
        let direct = projected.iter().find(|channel| channel.id == 20).unwrap();
        assert!(direct.is_message_request);
        assert!(direct.icon_url.is_none());
        let group = projected.iter().find(|channel| channel.id == 22).unwrap();
        assert!(!group.is_message_request);
        let expected = Some("https://cdn.discordapp.com/channel-icons/22/a_safe_hash.png");
        assert_eq!(group.icon_url.as_deref(), expected);
        assert!(
            projected
                .iter()
                .find(|channel| channel.id == 23)
                .unwrap()
                .icon_url
                .is_none()
        );

        let partial_dm: pc_model::Channel =
            serde_json::from_value(serde_json::json!({"id":"20","type":1})).unwrap();
        assert!(
            private_channel_payload(&partial_dm)
                .get("is_message_request")
                .is_none()
        );
        assert!(private_channel_response(partial_dm, &client.account).is_message_request);
        let renamed = client
            .edit_group_dm(22, Some("Renamed".into()), false, None, false)
            .await
            .unwrap();
        assert_eq!(renamed.icon_url.as_deref(), expected);
        let unconfirmed = client
            .edit_group_dm(
                22,
                None,
                false,
                Some("data:image/png;base64,AAA".into()),
                false,
            )
            .await;
        assert!(matches!(unconfirmed, Err(CoreError::InvalidState { .. })));
        assert_eq!(
            client
                .account
                .private_channel("22")
                .unwrap()
                .icon
                .as_deref(),
            Some("a_safe_hash")
        );
        let cleared = client
            .edit_group_dm(22, None, false, None, true)
            .await
            .unwrap();
        assert!(cleared.icon_url.is_none());
        assert!(client.account.private_channel("22").unwrap().icon.is_none());
        assert_eq!(http.calls.load(std::sync::atomic::Ordering::SeqCst), 3);
        client.shutdown(false).await;
    }
    #[tokio::test]
    async fn opened_dm_is_projected_and_old_epoch_is_rejected() {
        for reset in [false, true] {
            let (client, http, release) = gated_client();
            client
                .account
                .apply_ready(serde_json::json!({"user":{"id":"1","username":"me"}}))
                .unwrap();
            client
                .account
                .apply_dispatch(
                    "USER_UPDATE",
                    serde_json::json!({"id":"2","avatar":"abc","global_name":"Known Friend"}),
                )
                .unwrap();
            let caller = client.clone();
            let request = tokio::spawn(async move { caller.open_dm(2, None).await });
            tokio::time::timeout(std::time::Duration::from_secs(2), http.entered.notified())
                .await
                .unwrap();
            if reset {
                let _barrier = client.projection_barrier.lock_recover();
                let ready = serde_json::json!({"user":{"id":"1","username":"me"},"guilds":[]});
                client.account.apply_ready(ready.clone()).unwrap();
                client.navigation.apply_ready(ready, &client.hub).unwrap();
            }
            release.send(serde_json::to_vec(&serde_json::json!({"id":"9","type":1,"recipients":[{"id":"2","username":"friend"}]})).unwrap()).unwrap();
            let result = request.await.unwrap();
            if reset {
                assert!(matches!(result, Err(CoreError::Cancelled)));
                assert!(client.projected_private_channels().is_empty());
            } else {
                assert_eq!(result.unwrap().id, 9);
                let channels = client.projected_private_channels();
                assert_eq!(channels.len(), 1);
                assert_eq!(channels[0].id, 9);
                assert_eq!(channels[0].recipients[0].id, 2);
                assert_eq!(
                    client.account.user("2").unwrap().avatar.as_deref(),
                    Some("abc")
                );
            }
            client.shutdown(false).await;
        }
    }
    #[tokio::test]
    async fn relationship_accept_requires_current_incoming_and_authenticated_user() {
        let (client, http, release) = gated_client();
        client.account.apply_ready(serde_json::json!({"user":{"id":"1","username":"me"},"relationships":[{"id":"2","type":3}]})).unwrap();
        let caller = client.clone();
        let request = tokio::spawn(async move {
            caller
                .relationship_action(2, RelationshipAction::Accept, None)
                .await
        });
        http.entered.notified().await;
        assert!(
            http.request
                .lock_recover()
                .as_ref()
                .unwrap()
                .url
                .ends_with("/users/@me/relationships/2")
        );
        release.send(b"null".to_vec()).unwrap();
        request.await.unwrap().unwrap();
        client
            .account
            .apply_dispatch("RELATIONSHIP_ADD", serde_json::json!({"id":"2","type":4}))
            .unwrap();
        assert!(matches!(
            client
                .relationship_action(2, RelationshipAction::Accept, None)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
    }
    struct NoteHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for NoteHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let note = serde_json::from_slice::<serde_json::Value>(request.body.as_ref().unwrap())
                .unwrap()
                .get("note")
                .and_then(|v| v.as_str())
                .unwrap_or_default()
                .to_owned();
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&serde_json::json!({"note": note})).unwrap(),
            })
        }
    }
    #[tokio::test]
    async fn a_user_note_is_written_and_applied_to_the_projection() {
        let http = Arc::new(NoteHttp {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
            .account
            .apply_ready(serde_json::json!({"user":{"id":"1","username":"me"}}))
            .unwrap();
        assert_eq!(
            client
                .set_user_note(2, "owes me a coffee".into())
                .await
                .unwrap(),
            "owes me a coffee"
        );
        assert_eq!(
            client.account.snapshot().note("2"),
            Some("owes me a coffee")
        );
        assert_eq!(
            project_account(&client.account.snapshot()).notes,
            vec![UserNoteView {
                user_id: 2,
                note: "owes me a coffee".into()
            }]
        );
        assert_eq!(client.set_user_note(2, String::new()).await.unwrap(), "");
        assert_eq!(client.account.snapshot().note("2"), None);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].method, "PUT");
        assert!(requests[0].url.ends_with("/users/@me/notes/2"));
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"note": "owes me a coffee"})
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"note": ""})
        );
    }
    struct MoveVoiceHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for MoveVoiceHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body: serde_json::Value =
                serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&serde_json::json!({
                    "nick": "two",
                    "roles": [],
                    "channel_id": body.get("channel_id").cloned().unwrap_or_default(),
                    "user": {"id": "2", "username": "two"}
                }))
                .unwrap(),
            })
        }
    }
    #[tokio::test]
    async fn moving_a_member_sends_the_channel_and_projects_the_member() {
        let http = Arc::new(MoveVoiceHttp {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let moved = client.move_member_voice(5, 2, Some(9)).await.unwrap();
        assert_eq!(moved.user.as_ref().unwrap().id, 2);
        let disconnected = client.move_member_voice(5, 2, None).await.unwrap();
        assert_eq!(disconnected.user.as_ref().unwrap().id, 2);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].method, "PATCH");
        assert!(requests[0].url.ends_with("/guilds/5/members/2"));
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"channel_id": "9"})
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"channel_id": null})
        );
    }
    struct ThreadEditHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for ThreadEditHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body: serde_json::Value =
                serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
            let name = body
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("original");
            let archived = body
                .get("archived")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            self.requests.lock_recover().push(request);
            Ok(HttpResponse { status: 200, headers: vec![], body: serde_json::to_vec(&serde_json::json!({"id":"3","parent_id":"1","guild_id":"2","type":11,"name":name,"thread_metadata":{"archived":archived}})).unwrap() })
        }
    }
    #[tokio::test]
    async fn thread_edit_bridge_validates_partial_payloads_and_projects_archive_state() {
        let http = Arc::new(ThreadEditHttp {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        for (id, kind, name, archived) in [
            (0, 11, Some("x".into()), None),
            (3, 0, Some("x".into()), None),
            (3, 11, None, None),
            (3, 11, Some("x".into()), Some(true)),
            (3, 11, Some("".into()), None),
        ] {
            assert!(client.edit_thread(id, kind, name, archived).await.is_err());
        }
        assert!(http.requests.lock_recover().is_empty());
        let result = client
            .edit_thread(3, 11, Some("renamed".into()), None)
            .await
            .unwrap();
        assert_eq!(result.name, "renamed");
        assert_eq!(result.thread_archived, Some(false));
        assert_eq!(
            client
                .edit_thread(3, 11, None, Some(true))
                .await
                .unwrap()
                .thread_archived,
            Some(true)
        );
        assert_eq!(
            client
                .edit_thread(3, 11, None, Some(false))
                .await
                .unwrap()
                .thread_archived,
            Some(false)
        );
        {
            let requests = http.requests.lock_recover();
            assert_eq!(requests.len(), 3);
            for (request, expected) in requests.iter().zip([
                serde_json::json!({"name":"renamed"}),
                serde_json::json!({"archived":true}),
                serde_json::json!({"archived":false}),
            ]) {
                assert_eq!(request.method, "PATCH");
                assert!(request.url.ends_with("/channels/3"));
                assert_eq!(
                    serde_json::from_slice::<serde_json::Value>(request.body.as_ref().unwrap())
                        .unwrap(),
                    expected
                );
            }
        }
        client.shutdown(false).await;
        let page: pc_http::ArchivedThreadsPage = serde_json::from_value(serde_json::json!({"threads":[{"id":"3","type":11,"thread_metadata":{"archived":true,"archive_timestamp":"2026-01-01"}}],"has_more":false})).unwrap();
        let view: ArchivedThreadPageView = page.into();
        assert_eq!(view.threads[0].channel.thread_archived, Some(true));
        let unknown: AccountChannel =
            serde_json::from_value::<pc_model::Channel>(serde_json::json!({"id":"3","type":11}))
                .unwrap()
                .into();
        assert_eq!(unknown.thread_archived, None);
    }
    #[tokio::test]
    async fn create_from_message_bridge_validates_and_sends_partial_body() {
        let http = Arc::new(ThreadEditHttp {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        for (parent, kind, message, name, archive, slowmode) in [
            (0, 0, 2, "ok", None, None),
            (1, 0, 0, "ok", None, None),
            (1, 11, 2, "ok", None, None),
            (1, 15, 2, "ok", None, None),
            (1, 1, 2, "ok", None, None),
            (1, 0, 2, "", None, None),
            (1, 0, 2, "ok", Some(61), None),
            (1, 0, 2, "ok", None, Some(21601)),
        ] {
            assert!(
                client
                    .create_thread_from_message(
                        parent,
                        kind,
                        message,
                        name.into(),
                        archive,
                        slowmode
                    )
                    .await
                    .is_err()
            );
        }
        assert!(http.requests.lock_recover().is_empty());
        let result = client
            .create_thread_from_message(1, 5, 2, "hello".into(), Some(60), None)
            .await
            .unwrap();
        assert_eq!(result.id, 3);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "POST");
        assert!(requests[0].url.ends_with("/channels/1/messages/2/threads"));
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"name":"hello","auto_archive_duration":60})
        );
    }
    struct ThreadFailureHttp {
        status: Option<u16>,
        calls: std::sync::atomic::AtomicUsize,
    }
    #[async_trait::async_trait]
    impl HttpTransport for ThreadFailureHttp {
        async fn send(&self, _: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            let Some(status) = self.status else {
                return Err(TransportError::Network {
                    message: "fixture-token".into(),
                });
            };
            Ok(HttpResponse {
                status,
                headers: vec![],
                body: br#"{"message":"fixture-token","retry_after":0}"#.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn thread_membership_errors_are_mapped_redacted_and_never_replayed() {
        for (status, create) in [None, Some(401), Some(403), Some(429)]
            .into_iter()
            .flat_map(|status| [false, true].map(|create| (status, create)))
        {
            let http = Arc::new(ThreadFailureHttp {
                status,
                calls: Default::default(),
            });
            let client = PaneClient::new(
                ClientConfig {
                    locale: "en".into(),
                    cache_dir: "".into(),
                },
                http.clone(),
                Arc::new(Ws),
            );
            *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
                client.http.clone(),
                "fixture-token".into(),
            )));
            assert!(client.thread_membership(0, 11, true).await.is_err());
            assert_eq!(http.calls.load(std::sync::atomic::Ordering::SeqCst), 0);
            let error = if create {
                client
                    .create_thread_from_message(1, 0, 2, "hello".into(), None, None)
                    .await
                    .err()
                    .unwrap()
            } else {
                client.thread_membership(3, 11, true).await.unwrap_err()
            };
            assert!(!format!("{error:?} {error}").contains("fixture-token"));
            match status {
                None => assert!(matches!(error, CoreError::Network { .. })),
                Some(401) => assert!(matches!(error, CoreError::AuthInvalid)),
                Some(403) => assert!(matches!(error, CoreError::Http { status: 403, .. })),
                Some(429) => assert!(matches!(error, CoreError::RateLimited { .. })),
                _ => unreachable!(),
            }
            assert_eq!(http.calls.load(std::sync::atomic::Ordering::SeqCst), 1);
            client.shutdown(false).await;
        }
    }
    /// Answers every request with one fixed body and counts the calls.
    struct FixedHttp {
        status: u16,
        body: &'static [u8],
        calls: std::sync::atomic::AtomicUsize,
    }
    #[async_trait::async_trait]
    impl HttpTransport for FixedHttp {
        async fn send(&self, _: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Ok(HttpResponse {
                status: self.status,
                headers: vec![],
                body: self.body.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn documented_restrictions_reach_the_bridge_as_their_own_errors() {
        for (body, opening) in [
            (
                &br#"{"message":"fixture-token","code":40003,"retry_after":120.0}"#[..],
                true,
            ),
            (&br#"{"message":"fixture-token","code":50007}"#[..], false),
        ] {
            let http = Arc::new(FixedHttp {
                status: 403,
                body,
                calls: Default::default(),
            });
            let client = PaneClient::new(
                ClientConfig {
                    locale: "en".into(),
                    cache_dir: "".into(),
                },
                http.clone(),
                Arc::new(Ws),
            );
            *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
                client.http.clone(),
                "fixture-token".into(),
            )));
            client
                .account
                .apply_ready(serde_json::json!({"user":{"id":"1","username":"me"}}))
                .unwrap();
            let error = match client.open_dm(2, None).await {
                Err(error) => error,
                Ok(_) => panic!("a documented restriction must not open a conversation"),
            };
            if opening {
                assert!(matches!(
                    error,
                    CoreError::OpeningDmsTooFast {
                        retry_after_ms: 120_000
                    }
                ));
            } else {
                assert!(matches!(error, CoreError::NotMessageable));
            }
            assert!(!format!("{error:?} {error}").contains("fixture-token"));
            assert_eq!(http.calls.load(std::sync::atomic::Ordering::SeqCst), 1);
            client.shutdown(false).await;
        }
    }
    #[tokio::test]
    async fn thread_membership_bridge_routes_and_rejects_non_threads() {
        for join in [true, false] {
            let (client, http, release) = gated_client();
            assert!(matches!(
                client.thread_membership(3, 0, join).await,
                Err(CoreError::InvalidState { .. })
            ));
            let caller = client.clone();
            let request = tokio::spawn(async move { caller.thread_membership(3, 11, join).await });
            tokio::time::timeout(std::time::Duration::from_secs(2), http.entered.notified())
                .await
                .unwrap();
            {
                let held = http.request.lock_recover();
                let req = held.as_ref().unwrap();
                assert!(req.url.ends_with("/channels/3/thread-members/@me"));
                assert_eq!(req.method, if join { "PUT" } else { "DELETE" });
            }
            release.send(b"null".to_vec()).unwrap();
            request.await.unwrap().unwrap();
            client.shutdown(false).await;
        }
    }
    #[tokio::test]
    async fn active_forum_posts_bridge_checks_scope_and_projects_metadata() {
        let (client, http, release) = gated_client();
        client
            .account
            .apply_ready(serde_json::json!({
                "user": {"id": "1"},
                "guilds": [
                    {"id": "10", "channels": [{"id": "20", "type": 15}, {"id": "21", "type": 0}]},
                    {"id": "11", "channels": []}
                ]
            }))
            .unwrap();
        for (guild, parent, offset) in [(11, 20, 0), (10, 21, 0), (10, 20, 200)] {
            assert!(matches!(
                client.active_forum_posts(guild, parent, offset).await,
                Err(CoreError::InvalidState { .. })
            ));
        }
        assert!(http.request.lock_recover().is_none());

        let caller = client.clone();
        let request = tokio::spawn(async move { caller.active_forum_posts(10, 20, 4).await });
        tokio::time::timeout(std::time::Duration::from_secs(2), http.entered.notified())
            .await
            .unwrap();
        {
            let held = http.request.lock_recover();
            let request = held.as_ref().unwrap();
            assert_eq!(request.method, "GET");
            assert!(request.url.ends_with("/channels/20/threads/search?archived=false&sort_by=last_message_time&sort_order=desc&limit=25&offset=4"));
        }
        release.send(serde_json::to_vec(&serde_json::json!({
            "threads": [{"id": "30", "parent_id": "20", "name": "first", "type": 11,
                         "last_message_id": "45", "message_count": 0, "applied_tags": ["60"]}],
            "members": [{"id": "30", "user_id": "1"}], "has_more": true,
        })).unwrap()).unwrap();
        let page = request.await.unwrap().unwrap();
        assert_eq!(page.next_offset, Some(5));
        let [post] = page.threads.as_slice() else {
            panic!("expected one forum post")
        };
        assert_eq!(post.id, 30);
        assert_eq!(post.guild_id, Some(10));
        assert_eq!(post.parent_id, Some(20));
        assert_eq!(post.last_message_id, Some(45));
        assert_eq!(post.message_count, Some(0));
        assert_eq!(post.applied_tags, [60]);
        assert!(post.is_thread_member);
        client.shutdown(false).await;
    }
    #[tokio::test]
    async fn active_forum_posts_bridge_rejects_unconfirmed_parent_before_searching() {
        for body in [
            &br#"{"id":"20","guild_id":"11","type":15}"#[..],
            &br#"{"id":"20","guild_id":"10","type":0}"#[..],
        ] {
            let http = Arc::new(FixedHttp {
                status: 200,
                body,
                calls: Default::default(),
            });
            let client = PaneClient::new(
                ClientConfig {
                    locale: "en".into(),
                    cache_dir: String::new(),
                },
                http.clone(),
                Arc::new(Ws),
            );
            *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
                client.http.clone(),
                "fixture-token".into(),
            )));
            assert!(matches!(
                client.active_forum_posts(10, 20, 0).await,
                Err(CoreError::InvalidState { .. })
            ));
            assert_eq!(http.calls.load(std::sync::atomic::Ordering::SeqCst), 1);
            client.shutdown(false).await;
        }
    }
    #[tokio::test]
    async fn archived_thread_bridge_preserves_order_metadata_and_routes() {
        for private in [false, true] {
            let (client, http, release) = gated_client();
            let caller = client.clone();
            let request = tokio::spawn(async move {
                if private {
                    caller
                        .joined_private_archived_threads(3, Some(90), 50)
                        .await
                } else {
                    caller
                        .public_archived_threads(3, Some("2026-01-02T00:00:00Z".into()), 50)
                        .await
                }
            });
            tokio::time::timeout(std::time::Duration::from_secs(2), http.entered.notified())
                .await
                .unwrap();
            {
                let held = http.request.lock_recover();
                let req = held.as_ref().unwrap();
                assert!(req.url.contains(if private {
                    "/users/@me/threads/archived/private"
                } else {
                    "/threads/archived/public"
                }));
                assert!(
                    req.headers
                        .iter()
                        .any(|h| h.name.eq_ignore_ascii_case("authorization")
                            && h.value == "fixture-token")
                );
            }
            release.send(serde_json::to_vec(&serde_json::json!({"threads":[
                {"id":"80","type":11,"name":"first","parent_id":"3","last_message_id":"99","message_count":6,"thread_metadata":{"archive_timestamp":"2026-01-01T00:00:00Z"}},
                {"id":"70","type":11,"name":"second","parent_id":"3","message_count":0},
                {"id":"60","type":11,"name":"third","parent_id":"3"}
            ],"members":[{"id":"80","user_id":"1"}],"has_more":true})).unwrap()).unwrap();
            let page = request.await.unwrap().unwrap();
            assert!(page.has_more);
            assert_eq!(
                page.threads
                    .iter()
                    .map(|t| t.channel.id)
                    .collect::<Vec<_>>(),
                vec![80, 70, 60]
            );
            assert_eq!(
                page.threads[0].archive_timestamp.as_deref(),
                Some("2026-01-01T00:00:00Z")
            );
            assert_eq!(page.threads[1].archive_timestamp, None);
            assert_eq!(page.threads[0].channel.last_message_id, Some(99));
            assert_eq!(page.threads[1].channel.last_message_id, None);
            assert_eq!(page.threads[0].channel.message_count, Some(6));
            assert_eq!(page.threads[1].channel.message_count, Some(0));
            assert_eq!(page.threads[2].channel.message_count, None);
            assert!(page.threads[0].channel.is_thread_member);
            assert!(!page.threads[1].channel.is_thread_member);
            client.shutdown(false).await;
        }
    }
    fn fixture_page() -> Vec<u8> {
        serde_json::to_vec(&serde_json::json!([{"id":"10","channel_id":"3","author":{"id":"1","username":"fixture"},"content":"stale","timestamp":"2026-11-09T10:00:00Z"}])).unwrap()
    }
    #[tokio::test]
    async fn reopened_history_is_cancelled_instead_of_reporting_an_empty_channel() {
        let (client, http, release) = gated_client();
        client.open_channel(3);
        let reader = client.clone();
        let request = tokio::spawn(async move { reader.channel_history_page(3, None, 50).await });
        http.entered.notified().await;
        client.close_channel(3);
        client.open_channel(3);
        release.send(fixture_page()).unwrap();
        assert!(matches!(request.await.unwrap(), Err(CoreError::Cancelled)));
    }

    #[tokio::test]
    async fn reopened_after_page_is_cancelled_instead_of_reporting_an_empty_channel() {
        let (client, http, release) = gated_client();
        client.open_channel(3);
        let reader = client.clone();
        let request = tokio::spawn(async move { reader.channel_messages_after(3, 10, 50).await });
        http.entered.notified().await;
        client.close_channel(3);
        client.open_channel(3);
        release.send(fixture_page()).unwrap();
        assert!(matches!(request.await.unwrap(), Err(CoreError::Cancelled)));
    }

    #[tokio::test]
    async fn leaving_a_group_updates_the_projection_without_gateway_echo() {
        let (client, http, release) = gated_client();
        client.account.apply_ready(serde_json::json!({"user":{"id":"1","username":"me"},"guilds":[],"private_channels":[{"id":"3","type":3,"recipient_ids":["2","4"]}]})).unwrap();
        assert_eq!(client.projected_private_channels()[0].recipients.len(), 2);
        let writer = client.clone();
        let request = tokio::spawn(async move { writer.leave_group_dm(3).await });
        http.entered.notified().await;
        assert!(
            http.request
                .lock_recover()
                .as_ref()
                .unwrap()
                .url
                .ends_with("/channels/3/recipients/@me")
        );
        release.send(b"{}".to_vec()).unwrap();
        request.await.unwrap().unwrap();
        assert!(client.projected_private_channels().is_empty());
    }

    #[tokio::test]
    async fn around_closed_and_reset_requests_are_discarded() {
        for reset in [false, true] {
            let (client, http, release) = gated_client();
            client.open_channel(3);
            let request_client = client.clone();
            let request =
                tokio::spawn(
                    async move { request_client.channel_messages_around(3, 10, 50).await },
                );
            http.entered.notified().await;
            if reset {
                client.messages.lock_recover().reset();
            } else {
                client.close_channel(3);
                client.open_channel(3);
            }
            release.send(fixture_page()).unwrap();
            assert!(matches!(request.await.unwrap(), Err(CoreError::Cancelled)));
            assert!(client.messages.lock_recover().get(3, 10).is_none());
        }
    }
    #[tokio::test]
    async fn around_cancellation_interrupts_transport() {
        let (client, http, _release) = gated_client();
        let request_client = client.clone();
        let request =
            tokio::spawn(async move { request_client.channel_messages_around(3, 10, 50).await });
        http.entered.notified().await;
        client.cancel_requests();
        assert!(matches!(request.await.unwrap(), Err(CoreError::Cancelled)));
    }
    struct MessagePageHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for MessagePageHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: br#"[{"id":"12","channel_id":"10","author":{"id":"2","username":"them"},"content":"later","timestamp":"2026-01-01T00:00:00Z"},{"id":"11","channel_id":"10","author":{"id":"2","username":"them"},"content":"earlier","timestamp":"2026-01-01T00:00:00Z"}]"#.to_vec(),
            })
        }
    }
    fn message_page_client(http: Arc<MessagePageHttp>) -> Arc<PaneClient> {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http,
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
    }
    #[tokio::test]
    async fn stale_history_cannot_restore_a_deleted_message_on_disk() {
        let dir = std::env::temp_dir().join(format!("panecord-deleted-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: dir.to_string_lossy().into_owned(),
            },
            Arc::new(MessagePageHttp {
                requests: Mutex::new(vec![]),
            }),
            Arc::new(Ws),
        );
        client.open_account_cache("test").unwrap();
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client.open_channel(10);
        let delete = pc_model::GatewayEvent::from_dispatch(
            "MESSAGE_DELETE",
            serde_json::json!({"channel_id":"10", "id":"11"}),
        )
        .unwrap();
        client.messages.lock_recover().apply(delete, None);
        let history = client.channel_history_page(10, None, 2).await.unwrap();
        assert_eq!(history.next_before, Some(11));
        let live = history.messages;
        assert_eq!(live.iter().map(|m| m.id).collect::<Vec<_>>(), [12]);
        client.account_cache.get().unwrap().1.flush();
        let cached = client.cached_channel_messages(10, 50).await;
        assert_eq!(cached.iter().map(|m| m.id).collect::<Vec<_>>(), [12]);
        client.shutdown(false).await;
        let _ = std::fs::remove_dir_all(dir);
    }

    #[tokio::test]
    async fn channel_messages_after_requests_the_after_cursor_and_projects_views() {
        let http = Arc::new(MessagePageHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = message_page_client(http.clone());
        let page = client.channel_messages_after(10, 10, 50).await.unwrap();
        assert_eq!(page.iter().map(|m| m.id).collect::<Vec<_>>(), [11, 12]);
        assert_eq!(page[0].content, "earlier");
        assert_eq!(page[1].content, "later");
        assert_eq!(page[0].channel_id, 10);
        assert_eq!(page[0].author.id, 2);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/channels/10/messages?limit=50&after=10"
        );
        assert!(requests[0].body.is_none());
        assert!(
            requests[0]
                .headers
                .iter()
                .any(|h| h.name.eq_ignore_ascii_case("authorization") && h.value == "fixture-token")
        );
    }
    #[tokio::test]
    async fn channel_messages_around_requests_the_around_cursor_and_projects_views() {
        let http = Arc::new(MessagePageHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = message_page_client(http.clone());
        let page = client.channel_messages_around(10, 11, 25).await.unwrap();
        assert_eq!(page.iter().map(|m| m.id).collect::<Vec<_>>(), [11, 12]);
        assert_eq!(page[0].content, "earlier");
        assert_eq!(page[1].content, "later");
        assert_eq!(page[0].channel_id, 10);
        assert_eq!(page[0].author.id, 2);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/channels/10/messages?limit=25&around=11"
        );
        assert!(requests[0].body.is_none());
        assert!(
            requests[0]
                .headers
                .iter()
                .any(|h| h.name.eq_ignore_ascii_case("authorization") && h.value == "fixture-token")
        );
    }
    #[tokio::test]
    async fn upload_bridge_preserves_payload_and_cancellation() {
        let files = || {
            vec![UploadFile {
                filename: "fixture.txt".into(),
                bytes: b"file bytes".to_vec(),
                duration_secs: None,
                waveform: None,
            }]
        };
        let (client, http, release) = gated_client();
        let sending = client.clone();
        let data = files();
        let request = tokio::spawn(async move {
            sending
                .send_chat_message_with_attachments(
                    3,
                    "caption".into(),
                    "99".into(),
                    Some(7),
                    data,
                    false,
                    false,
                )
                .await
        });
        http.entered.notified().await;
        {
            let guard = http.request.lock_recover();
            let sent = guard.as_ref().unwrap();
            assert!(sent.url.ends_with("/channels/3/messages"));
            assert!(sent.headers.iter().any(
                |h| h.name.eq_ignore_ascii_case("authorization") && h.value == "fixture-token"
            ));
            let body = String::from_utf8_lossy(sent.body.as_ref().unwrap());
            assert!(body.contains("fixture.txt") && body.contains("file bytes"));
            assert!(body.contains("\"nonce\":\"99\"") && body.contains("\"message_id\":\"7\""));
        }
        release.send(br#"{"id":"10","channel_id":"3","content":"caption","author":{"id":"1","username":"fixture"},"timestamp":"2026-11-09T10:00:00Z"}"#.to_vec()).unwrap();
        assert_eq!(request.await.unwrap().unwrap().content, "caption");
        let (client, http, _release) = gated_client();
        let sending = client.clone();
        let data = files();
        let request = tokio::spawn(async move {
            sending
                .send_chat_message_with_attachments(
                    3,
                    "".into(),
                    "100".into(),
                    None,
                    data,
                    false,
                    false,
                )
                .await
        });
        http.entered.notified().await;
        client.cancel_requests();
        assert!(matches!(request.await.unwrap(), Err(CoreError::Cancelled)));
    }

    #[test]
    fn gateway_notifications_use_ready_settings_and_confirmed_updates() {
        let account = pc_account::AccountState::default();
        let event = |channel: &str, personal: bool, broadcast: bool, is_dm: bool| {
            let mentions = if personal {
                serde_json::json!([{"id":"1"}])
            } else {
                serde_json::json!([])
            };
            let data = serde_json::json!({"guild_id":"10","channel_id":channel,"id":"30","author":{"id":"2"},
                                          "mentions":mentions, "mention_everyone":broadcast});
            notification_event(&account, "MESSAGE_CREATE", &data, Some(1), is_dm).unwrap()
        };
        assert!(event("20", false, false, false).desktop_eligible);
        account
            .apply_ready(serde_json::json!({"user_guild_settings":{"entries":[{
                "guild_id":"10", "message_notifications":1, "channel_overrides":[
                    {"channel_id":"20","message_notifications":0},
                    {"channel_id":"21","message_notifications":2},
                    {"channel_id":"22","message_notifications":3},
                    {"channel_id":"23","message_notifications":99},
                    {"channel_id":"24","muted":true}
                ]
            }]}}))
            .unwrap();
        assert!(event("20", false, false, false).desktop_eligible);
        assert!(!event("21", true, false, false).desktop_eligible);
        assert!(!event("22", false, false, false).desktop_eligible);
        assert!(event("22", true, false, false).desktop_eligible);
        assert!(event("23", false, false, false).desktop_eligible);
        assert!(!event("24", true, true, false).desktop_eligible);
        // A muted channel keeps quiet about everyone, but not about the account itself.
        assert!(event("24", false, true, false).is_quiet);
        let direct = event("24", true, true, false);
        assert!(direct.mentions_directly && !direct.is_quiet);
        assert!(!event("24", false, false, false).is_quiet);
        assert!(!event("22", false, true, false).is_quiet);
        account
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                serde_json::json!({
                    "guild_id":"10", "muted":true
                }),
            )
            .unwrap();
        assert!(!event("20", false, false, false).desktop_eligible);
        assert!(!event("22", true, false, false).desktop_eligible);
        assert!(event("22", false, true, false).desktop_eligible);
        assert!(!event("22", false, true, false).is_quiet);
        assert!(event("24", true, false, true).desktop_eligible);
        assert!(!event("24", true, false, true).is_quiet);
        account
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                serde_json::json!({
                    "guild_id":"10", "suppress_everyone":true
                }),
            )
            .unwrap();
        let suppressed = event("22", false, true, false);
        assert!(!suppressed.desktop_eligible);
        assert!(suppressed.mentions_me && suppressed.is_quiet);
        account
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                serde_json::json!({
                    "guild_id":"10", "muted":false
                }),
            )
            .unwrap();
        assert!(event("22", true, true, false).desktop_eligible);
    }

    #[test]
    fn gateway_notifications_match_own_guild_roles_before_desktop_suppression() {
        use serde_json::json;
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({
                "user":{"id":"1"},
                "guilds":[{"id":"10","channels":[{"id":"50","type":4},
                    {"id":"20","type":0,"parent_id":"50"}]},{"id":"11"}],
                "merged_members":[
                    [{"user_id":"1","roles":["40"]},{"user_id":"2","roles":["41"]}],
                    [{"user_id":"1","roles":["42"]}]
                ],
                "user_guild_settings":{"entries":[{"guild_id":"10","message_notifications":1}]}
            }))
            .unwrap();
        let event = |roles, personal, broadcast| {
            let data = json!({
                "guild_id":"10","channel_id":"20","id":"30","author":{"id":"2"},
                "mention_roles":roles,"mentions":if personal { json!([{"id":"1"}]) } else { json!([]) },
                "mention_everyone":broadcast
            });
            let event =
                notification_event(&account, "MESSAGE_CREATE", &data, Some(1), false).unwrap();
            (event.mentions_me, event.desktop_eligible)
        };
        assert_eq!(event(json!(["41", "42"]), false, false), (false, false));
        assert_eq!(event(json!(["41", "40"]), false, false), (true, true));

        account
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({
                    "guild_id":"10", "suppress_roles":true
                }),
            )
            .unwrap();
        assert_eq!(event(json!(["40"]), false, false), (true, false));
        assert_eq!(event(json!(["40"]), true, false), (true, true));
        assert_eq!(event(json!(["40"]), false, true), (true, true));

        account
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({
                    "guild_id":"10", "suppress_roles":false, "suppress_everyone":true,
                    "channel_overrides":[{"channel_id":"20","suppress_roles":true}]
                }),
            )
            .unwrap();
        assert_eq!(event(json!(["40"]), false, true), (true, false));
        account
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({
                    "guild_id":"10","channel_overrides":[{"channel_id":"20","suppress_roles":false}]
                }),
            )
            .unwrap();
        assert_eq!(event(json!(["40"]), false, true), (true, true));

        for roles in [json!(null), json!(["40"]), json!([]), json!(["40"])] {
            account
                .apply_dispatch(
                    "GUILD_MEMBER_UPDATE",
                    json!({
                        "guild_id":"10","user":{"id":"1"},"roles":roles
                    }),
                )
                .unwrap();
            let matches = roles == json!(["40"]);
            assert_eq!(event(json!(["40"]), false, false), (matches, matches));
        }
        account
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({
                    "guild_id":"10","message_notifications":0,
                    "channel_overrides":[{"channel_id":"50","suppress_roles":true}]
                }),
            )
            .unwrap();
        assert_eq!(event(json!(["40"]), false, false), (true, false));
        assert_eq!(event(json!(["42"]), false, false), (false, true));
        assert_eq!(event(json!(["40"]), true, false), (true, true));
    }

    #[test]
    fn gateway_notifications_inherit_only_from_a_known_category_in_the_same_guild() {
        use serde_json::json;
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({
                "guilds":[{"id":"10","channels":[{"id":"50","type":4},
                    {"id":"20","type":0,"parent_id":"50"},{"id":"21","type":0,"parent_id":"50"},
                    {"id":"22","type":0,"parent_id":"50"},{"id":"23","type":0,"parent_id":"51"}],
                    "threads":[{"id":"24","type":11,"parent_id":"20"}]},
                    {"id":"11","channels":[{"id":"51","type":4}]}],
                "user_guild_settings":{"entries":[{"guild_id":"10","message_notifications":2,
                    "channel_overrides":[{"channel_id":"50","message_notifications":0},
                        {"channel_id":"20","message_notifications":1},
                        {"channel_id":"21","message_notifications":3},
                        {"channel_id":"51","message_notifications":0}]}]}
            }))
            .unwrap();
        let eligible = |channel: &str, personal: bool| {
            let data = json!({
                "guild_id":"10","channel_id":channel,"id":"30","author":{"id":"2"},
                "mentions":if personal { json!([{"id":"1"}]) } else { json!([]) }
            });
            notification_event(&account, "MESSAGE_CREATE", &data, Some(1), false)
                .unwrap()
                .desktop_eligible
        };
        assert!(!eligible("20", false));
        assert!(eligible("20", true));
        assert!(eligible("21", false));
        assert!(eligible("22", false));
        assert!(!eligible("23", true));
        assert!(!eligible("24", true));

        account
            .apply_dispatch(
                "USER_GUILD_SETTINGS_UPDATE",
                json!({
                    "guild_id":"10","channel_overrides":[{"channel_id":"50","muted":true}]
                }),
            )
            .unwrap();
        assert!(!eligible("20", true));
        account.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({
            "guild_id":"10","channel_overrides":[{"channel_id":"50","muted":true,
                "mute_config":{"selected_time_window":3600,"end_time":"2000-01-01T10:00:00Z"}}]
        })).unwrap();
        assert!(eligible("20", true));
        account
            .apply_dispatch(
                "CHANNEL_UPDATE",
                json!({
                    "guild_id":"10","id":"21","parent_id":null
                }),
            )
            .unwrap();
        assert!(!eligible("21", true));
    }

    #[test]
    fn notification_mutes_end_at_the_server_deadline() {
        let window = |end: &str| pc_account::ChannelMuteConfig {
            selected_time_window: 3600,
            end_time: Some(end.into()),
        };
        assert!(!notification_mute_active(
            Some(true),
            Some(&window("2000-01-01T10:00:00Z"))
        ));
        assert!(notification_mute_active(
            Some(true),
            Some(&window("2999-01-01T10:00:00Z"))
        ));
        assert!(notification_mute_active(Some(true), None));
        assert!(!notification_mute_active(
            Some(false),
            Some(&window("2999-01-01T10:00:00Z"))
        ));
    }

    #[test]
    fn muted_direct_and_group_messages_never_notify() {
        use serde_json::json;
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({"user_guild_settings":{"entries":[{"guild_id":null,
                "channel_overrides":[
                    {"channel_id":"20","muted":true},
                    {"channel_id":"21","muted":true,
                        "mute_config":{"selected_time_window":900,"end_time":"2020-01-01T00:00:00+00:00"}},
                    {"channel_id":"22","message_notifications":1}
                ]}]}}))
            .unwrap();
        let eligible = |channel: &str, mentioned: bool| {
            let data = json!({"channel_id":channel,"id":"30","author":{"id":"2"},
                "mentions":if mentioned { json!([{"id":"1"}]) } else { json!([]) }});
            notification_event(&account, "MESSAGE_CREATE", &data, Some(1), true)
                .unwrap()
                .desktop_eligible
        };
        assert!(!eligible("20", false));
        assert!(!eligible("20", true));
        assert!(
            eligible("21", false),
            "an expired timed mute notifies again"
        );
        assert!(!eligible("22", false));
        assert!(eligible("22", true));
        assert!(eligible("23", false));
    }

    #[test]
    fn notification_events_skip_self_and_track_dm_and_mentions() {
        let account = pc_account::AccountState::default();
        let base = serde_json::json!({
            "id":"10","channel_id":"20","guild_id":"30",
            "author":{"id":"2","username":"two"},
            "content":"hello\nworld",
            "mentions":[]
        });
        let event = notification_event(&account, "MESSAGE_CREATE", &base, Some(1), false).unwrap();
        assert_eq!(
            (event.channel, event.message, event.guild),
            (20, 10, Some(30))
        );
        assert_eq!(event.author, 2);
        assert_eq!(event.author_name, "two");
        assert_eq!(event.content, "hello world");
        assert!(!event.mentions_me);
        assert!(!event.is_dm);
        let mut mention = base.clone();
        mention["mentions"] = serde_json::json!([{"id":"1"}]);
        assert!(
            notification_event(&account, "MESSAGE_CREATE", &mention, Some(1), true)
                .unwrap()
                .mentions_me
        );
        assert!(
            notification_event(&account, "MESSAGE_CREATE", &mention, Some(1), true)
                .unwrap()
                .is_dm
        );
        let mut everyone = base.clone();
        everyone["mention_everyone"] = serde_json::json!(true);
        assert!(
            notification_event(&account, "MESSAGE_CREATE", &everyone, Some(1), false)
                .unwrap()
                .mentions_me
        );
        let mut own = base.clone();
        own["author"]["id"] = serde_json::json!("1");
        assert!(notification_event(&account, "MESSAGE_CREATE", &own, Some(1), false).is_none());
        assert!(notification_event(&account, "MESSAGE_UPDATE", &base, Some(1), false).is_none());
    }

    #[test]
    fn a_voice_channel_effect_names_one_emoji_and_its_animation() {
        let unicode = serde_json::json!({
            "channel_id":"20","user_id":"2","guild_id":"30",
            "emoji":{"id":null,"name":"🎉","animated":false},
            "animation_type":1,"animation_id":3
        });
        let effect = voice_channel_effect("VOICE_CHANNEL_EFFECT_SEND", &unicode).unwrap();
        assert_eq!((effect.channel, effect.user), (20, 2));
        assert_eq!(effect.emoji_id, None);
        assert_eq!(effect.emoji_name.as_deref(), Some("🎉"));
        assert_eq!((effect.animation_type, effect.animation_id), (1, 3));
        assert_eq!(effect.sound_id, None);
        assert_eq!(effect.sound_volume, None);

        // A custom emoji carries its id and no name, and the burst may ride a sound.
        let custom = serde_json::json!({
            "channel_id":"20","user_id":"2",
            "emoji":{"id":"9","name":"party","animated":true},
            "animation_type":0,"animation_id":0,
            "sound_id":"7","sound_volume":0.5
        });
        let effect = voice_channel_effect("VOICE_CHANNEL_EFFECT_SEND", &custom).unwrap();
        assert_eq!(effect.emoji_id, Some(9));
        assert_eq!(effect.emoji_name.as_deref(), Some("party"));
        assert_eq!(effect.animation_type, 0);
        assert_eq!(effect.sound_id, Some(7));
        assert_eq!(effect.sound_volume, Some(0.5));

        // A burst with no emoji names nothing to draw, and another event is not a burst.
        let empty =
            serde_json::json!({"channel_id":"20","user_id":"2","emoji":{"id":null,"name":""}});
        assert!(voice_channel_effect("VOICE_CHANNEL_EFFECT_SEND", &empty).is_none());
        let nameless = serde_json::json!({"channel_id":"20","user_id":"2"});
        assert!(voice_channel_effect("VOICE_CHANNEL_EFFECT_SEND", &nameless).is_none());
        assert!(voice_channel_effect("TYPING_START", &unicode).is_none());
        // A missing animation falls back to the basic style rather than refusing the burst.
        let bare = serde_json::json!({"channel_id":"20","user_id":"2","emoji":{"name":"🎉"}});
        let effect = voice_channel_effect("VOICE_CHANNEL_EFFECT_SEND", &bare).unwrap();
        assert_eq!((effect.animation_type, effect.animation_id), (1, 0));
    }

    #[test]
    fn typing_dispatch_distinguishes_create_from_edit_and_excludes_self() {
        let open = std::collections::HashMap::from([(3, 7)]);
        let start = serde_json::json!({"channel_id":"3","user_id":"2"});
        let created = serde_json::json!({"channel_id":"3","author":{"id":"2"}});
        assert!(
            matches!(typing_state_change("TYPING_START", &start, Some(1), &open), Some(pc_store::Change::TypingState { generation: 7, updates, .. }) if updates == vec![pc_store::TypingUpdate { user: 2, active: true }])
        );
        assert!(
            matches!(typing_state_change("MESSAGE_CREATE", &created, Some(1), &open), Some(pc_store::Change::TypingState { updates, .. }) if updates == vec![pc_store::TypingUpdate { user: 2, active: false }])
        );
        assert!(typing_state_change("MESSAGE_UPDATE", &created, Some(1), &open).is_none());
        assert!(typing_state_change("TYPING_START", &start, Some(2), &open).is_none());
        assert!(
            typing_state_change("TYPING_START", &start, Some(1), &Default::default()).is_none()
        );
    }
    #[tokio::test]
    async fn delivered_typing_batch_is_stale_after_same_channel_reopens() {
        let (client, _, _) = gated_client();
        client.open_channel(3);
        let first = client.channel_typing_generation(3).unwrap();
        client.hub.push(pc_store::Change::TypingState {
            channel: 3,
            generation: first,
            updates: vec![pc_store::TypingUpdate {
                user: 2,
                active: true,
            }],
        });
        let delivered = client.next_changes().await.unwrap();
        client.close_channel(3);
        assert!(client.channel_typing_generation(3).is_none());
        client.open_channel(3);
        let second = client.channel_typing_generation(3).unwrap();
        assert_ne!(first, second);
        assert!(
            delivered.changes.iter().any(
                |v| matches!(v, Change::TypingState { generation, .. } if *generation != second)
            )
        );
    }

    #[tokio::test]
    async fn acknowledgement_auth_success_and_cancel() {
        let (client, http, release) = gated_client();
        let request_client = client.clone();
        let request = tokio::spawn(async move { request_client.acknowledge_message(3, 10).await });
        http.entered.notified().await;
        {
            let guard = http.request.lock_recover();
            let sent = guard.as_ref().unwrap();
            assert!(sent.url.ends_with("/channels/3/messages/10/ack"));
            assert!(sent.headers.iter().any(
                |h| h.name.eq_ignore_ascii_case("authorization") && h.value == "fixture-token"
            ));
        }
        release.send(b"{}".to_vec()).unwrap();
        assert!(request.await.unwrap().is_ok());
        // The accepted acknowledgement shows without waiting for a gateway event.
        let state = &client.channel_read_states(vec![3]).unwrap()[0];
        assert_eq!(
            (state.last_message_id, state.mention_count),
            (Some(10), Some(0))
        );
        assert!(client.channel_read_states(vec![1; 257]).is_err());
        let (client, http, _release) = gated_client();
        let request_client = client.clone();
        let request = tokio::spawn(async move { request_client.acknowledge_message(3, 10).await });
        http.entered.notified().await;
        client.cancel_requests();
        assert!(matches!(request.await.unwrap(), Err(CoreError::Cancelled)));
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(ErrorHttp),
            Arc::new(Ws),
        );
        assert!(matches!(
            client.acknowledge_message(3, 10).await,
            Err(CoreError::InvalidState { .. })
        ));
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        assert!(matches!(
            client.acknowledge_message(3, 10).await,
            Err(CoreError::AuthInvalid)
        ));
    }
    struct ErrorHttp;
    #[async_trait::async_trait]
    impl HttpTransport for ErrorHttp {
        async fn send(&self, _: HttpRequest) -> Result<HttpResponse, TransportError> {
            Ok(HttpResponse {
                status: 401,
                headers: vec![],
                body: b"{}".to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn around_maps_auth_error() {
        let http = Arc::new(ErrorHttp);
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http,
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        assert!(matches!(
            client.channel_messages_around(3, 10, 50).await,
            Err(CoreError::AuthInvalid)
        ));
    }
    struct Http;
    #[async_trait::async_trait]
    impl HttpTransport for Http {
        async fn send(&self, _: HttpRequest) -> Result<HttpResponse, TransportError> {
            Ok(HttpResponse {
                status: 204,
                headers: vec![],
                body: vec![],
            })
        }
    }
    struct FailingHttp;
    #[async_trait::async_trait]
    impl HttpTransport for FailingHttp {
        async fn send(&self, _: HttpRequest) -> Result<HttpResponse, TransportError> {
            Err(TransportError::Timeout)
        }
    }
    struct PickerHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for PickerHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.url.ends_with("/guilds/5/emojis") {
                r#"[{"id":"55","name":"blob","animated":true},{"id":"56","name":"wave","available":false}]"#
            } else if request.url.ends_with("/guilds/5/stickers") {
                r#"[{"id":"77","name":"Wave","format_type":4,"available":true},{"id":"78","name":"Gone","format_type":1,"available":false}]"#
            } else {
                r#"{"id":"100","channel_id":"10","author":{"id":"1","username":"me"},"content":"","timestamp":"2026-01-01T00:00:00Z","sticker_items":[{"id":"77","name":"Wave","format_type":4}]}"#
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.as_bytes().to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn emoji_and_sticker_picker_bridge_projects_tokens_and_sends_stickers() {
        let http = Arc::new(PickerHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let emojis = client.guild_emojis(5).await.unwrap();
        assert_eq!(emojis.len(), 2);
        assert_eq!(emojis[0].token, "<a:blob:55>");
        assert_eq!(
            emojis[0].url.as_deref(),
            Some("https://cdn.discordapp.com/emojis/55.webp?size=96&animated=true")
        );
        assert!(!emojis[1].available);
        assert_eq!(emojis[1].url, None, "unavailable emoji has no image");
        let stickers = client.guild_stickers(5).await.unwrap();
        assert_eq!(stickers.len(), 1, "unavailable stickers are dropped");
        assert_eq!(
            stickers[0].url.as_deref(),
            Some("https://media.discordapp.net/stickers/77.gif?size=320")
        );
        let message = client.send_sticker(10, 77, "n1".into()).await.unwrap();
        assert_eq!(message.stickers.len(), 1);
        assert_eq!(message.stickers[0].id, 77);
        let requests = http.requests.lock_recover();
        assert_eq!(requests[2].method, "POST");
        assert_eq!(
            requests[2].url,
            "https://discord.com/api/v9/channels/10/messages"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[2].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"sticker_ids":["77"],"nonce":"n1","enforce_nonce":true})
        );
    }
    struct StickerPackHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for StickerPackHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: br#"{"sticker_packs":[{"id":"5","name":"Friends","description":"Wave","stickers":[{"id":"4","name":"Wave","format_type":1}]}]}"#
                    .to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn sticker_packs_reach_the_wire_and_project_their_stickers() {
        let http = Arc::new(StickerPackHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let packs = client.sticker_packs().await.unwrap();
        assert_eq!(packs.len(), 1);
        assert_eq!(packs[0].id, 5);
        assert_eq!(packs[0].name, "Friends");
        assert_eq!(packs[0].description.as_deref(), Some("Wave"));
        assert_eq!(packs[0].stickers.len(), 1);
        assert_eq!(packs[0].stickers[0].id, 4);
        assert_eq!(
            packs[0].stickers[0].url.as_deref(),
            Some("https://cdn.discordapp.com/stickers/4.png?size=320")
        );
        let requests = http.requests.lock_recover();
        assert_eq!(requests[0].url, "https://discord.com/api/v9/sticker-packs");
    }
    struct StickerLookupHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
        answers: std::sync::Mutex<Vec<(u16, Vec<u8>)>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for StickerLookupHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            let mut answers = self.answers.lock_recover();
            let (status, body) = answers.remove(0);
            Ok(HttpResponse {
                status,
                headers: vec![],
                body,
            })
        }
    }
    fn sticker_lookup(answers: Vec<(u16, Vec<u8>)>) -> (Arc<PaneClient>, Arc<StickerLookupHttp>) {
        let http = Arc::new(StickerLookupHttp {
            requests: std::sync::Mutex::new(vec![]),
            answers: std::sync::Mutex::new(answers),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    #[tokio::test]
    async fn a_sticker_is_fetched_by_id_and_projected() {
        let (client, http) = sticker_lookup(vec![(
            200,
            br#"{"id":"77","name":"Wave","description":"","tags":"wave","format_type":1}"#.to_vec(),
        )]);
        let sticker = client.sticker(77).await.unwrap();
        assert_eq!(sticker.id, 77);
        assert_eq!(sticker.name, "Wave");
        assert_eq!(sticker.description, None, "an empty description is dropped");
        assert_eq!(sticker.tags, "wave");
        assert_eq!(
            sticker.url.as_deref(),
            Some("https://cdn.discordapp.com/stickers/77.png?size=320")
        );
        let requests = http.requests.lock_recover();
        assert_eq!(requests[0].method, "GET");
        assert_eq!(requests[0].url, "https://discord.com/api/v9/stickers/77");
    }
    #[tokio::test]
    async fn a_stream_preview_is_fetched_and_an_unusable_address_is_none() {
        let (client, http) = sticker_lookup(vec![
            (
                200,
                br#"{"url":"https://cdn.discordapp.com/streams/guild:1:2:3/0123456789abcdef0123456789abcdef.png"}"#
                    .to_vec(),
            ),
            (
                200,
                br#"{"url":"https://example.com/streams/guild:1:2:3/0123456789abcdef0123456789abcdef.png"}"#
                    .to_vec(),
            ),
        ]);
        let url = client.stream_preview("guild:1:2:3".into()).await.unwrap();
        assert_eq!(
            url.as_deref(),
            Some(
                "https://cdn.discordapp.com/streams/guild:1:2:3/0123456789abcdef0123456789abcdef.png"
            )
        );
        let rejected = client.stream_preview("guild:1:2:3".into()).await.unwrap();
        assert_eq!(rejected, None, "a foreign host is not a preview we accept");
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/streams/guild:1:2:3/preview"
        );
    }
    struct SignInHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
        answers: std::sync::Mutex<Vec<(u16, Vec<u8>)>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for SignInHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            // The opening asks before a submit are answered by route; the script holds
            // only the sign-in steps themselves.
            let routed: Option<(u16, Vec<u8>)> = if request.url.contains("/api/updates/") {
                Some((200, br#"{"name":"0.0.423"}"#.to_vec()))
            } else if request.url == "https://discord.com/app" {
                Some((200, b"<html>fixture</html>".to_vec()))
            } else if request.url.contains("/apex/") {
                Some((200, br#"{"installation":"fixture-installation"}"#.to_vec()))
            } else if request.url.contains("/experiments?") {
                Some((200, br#"{"fingerprint":"fixture-fingerprint"}"#.to_vec()))
            } else if request.url.ends_with("/auth/location-metadata") {
                Some((204, Vec::new()))
            } else {
                None
            };
            self.requests.lock_recover().push(request);
            let (status, body) = match routed {
                Some(answer) => answer,
                None => {
                    let mut answers = self.answers.lock_recover();
                    if answers.is_empty() {
                        return Err(TransportError::Cancelled);
                    }
                    answers.remove(0)
                }
            };
            Ok(HttpResponse {
                status,
                headers: vec![],
                body,
            })
        }
    }
    fn sign_in(answers: Vec<(u16, Vec<u8>)>) -> (Arc<PaneClient>, Arc<SignInHttp>) {
        let http = Arc::new(SignInHttp {
            requests: std::sync::Mutex::new(vec![]),
            answers: std::sync::Mutex::new(answers),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        (client, http)
    }
    #[tokio::test]
    async fn sign_in_returns_the_token_or_the_second_step() {
        let (client, http) = sign_in(vec![
            (
                200,
                br#"{"mfa":true,"ticket":"fixture-ticket","login_instance_id":"fixture-instance","totp":true,"backup":true}"#
                    .to_vec(),
            ),
            (200, br#"{"token":"fixture-token"}"#.to_vec()),
        ]);
        let outcome = client
            .login("a@example.com".into(), "hunter2".into(), None)
            .await
            .unwrap();
        let LoginOutcome::Mfa { prompt } = outcome else {
            panic!("expected a second step");
        };
        assert_eq!(prompt.ticket, "fixture-ticket");
        assert_eq!(prompt.instance.as_deref(), Some("fixture-instance"));
        assert!(prompt.totp && !prompt.sms && prompt.backup);
        let token = client
            .submit_mfa(prompt, MfaMethod::Totp, "123 456".into())
            .await
            .unwrap();
        assert_eq!(token, "fixture-token");
        let requests = http.requests.lock_recover();
        assert!(
            requests
                .iter()
                .any(|r| r.url == "https://discord.com/api/v9/auth/login")
        );
        let mfa_request = requests
            .iter()
            .find(|r| r.url == "https://discord.com/api/v9/auth/mfa/totp")
            .expect("the second factor was submitted");
        // The sign-in routes are anonymous: no session token is ever attached.
        assert!(
            !mfa_request
                .headers
                .iter()
                .any(|header| header.name.eq_ignore_ascii_case("authorization"))
        );
        let body: serde_json::Value =
            serde_json::from_slice(mfa_request.body.as_deref().unwrap()).unwrap();
        assert_eq!(body["code"], serde_json::json!("123456"));
        assert_eq!(body["ticket"], serde_json::json!("fixture-ticket"));
        assert_eq!(
            body["login_instance_id"],
            serde_json::json!("fixture-instance")
        );
    }
    #[test]
    fn the_chromium_factory_builds_a_client() {
        let http = Arc::new(SignInHttp {
            requests: std::sync::Mutex::new(vec![]),
            answers: std::sync::Mutex::new(vec![]),
        });
        let config = || ClientConfig {
            locale: "en".into(),
            cache_dir: "".into(),
        };
        for (proxy, expected) in [
            (None, "chromium"),
            (Some("http://127.0.0.1:9"), "chromium"),
            (Some("socks5h://[::1]:9"), "chromium"),
            (Some("http://["), "external_fallback"),
        ] {
            let client = create_pane_client(
                config(),
                http.clone(),
                Arc::new(Ws),
                proxy.map(str::to_owned),
            );
            assert_eq!(client.current_user_id(), None);
            client.diagnostics.record("factory", "ready");
            let report: serde_json::Value =
                serde_json::from_str(&client.take_session_diagnostics()).unwrap();
            assert_eq!(report[0]["transport"], expected);
        }
    }

    #[tokio::test]
    async fn a_refused_sign_in_reports_a_fixed_label() {
        let (client, _) = sign_in(vec![(
            400,
            br#"{"errors":{"login":{"_errors":[{"code":"INVALID_LOGIN"}]}}}"#.to_vec(),
        )]);
        assert_eq!(
            client
                .login("a@example.com".into(), "hunter2".into(), None)
                .await
                .unwrap_err(),
            LoginFailure::InvalidLogin
        );
        let (client, _) = sign_in(vec![(
            400,
            br#"{"captcha_key":["fixture"],"captcha_sitekey":"fixture-sitekey"}"#.to_vec(),
        )]);
        assert_eq!(
            client
                .login("a@example.com".into(), "hunter2".into(), None)
                .await
                .unwrap_err(),
            LoginFailure::CaptchaRequired {
                sitekey: "fixture-sitekey".into(),
                rqdata: None,
                rqtoken: None,
                session_id: None,
            }
        );
        let (client, _) = sign_in(vec![]);
        assert_eq!(
            client
                .login("a@example.com".into(), "hunter2".into(), None)
                .await
                .unwrap_err(),
            LoginFailure::Network
        );
    }
    struct DecorationHttp;
    #[async_trait::async_trait]
    impl HttpTransport for DecorationHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body: &[u8] = if request.url.ends_with("/users/@me") {
                br#"{"id":"1","username":"fixture","global_name":"Fixture User","avatar":"a1b2c3","avatar_decoration_data":{"asset":"a_0123456789abcdef","sku_id":"7","expires_at":null}}"#
            } else {
                b"[]"
            };
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn an_equipped_decoration_reaches_the_projected_user_as_a_url() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(DecorationHttp),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let user = client.account_user().await.unwrap();
        let decoration = user.avatar_decoration.unwrap();
        assert_eq!(decoration.asset, "a_0123456789abcdef");
        assert_eq!(decoration.sku, 7);
        assert!(decoration.animated);
        assert_eq!(decoration.expires_at, None);
        assert_eq!(
            decoration.url,
            "https://cdn.discordapp.com/avatar-decoration-presets/a_0123456789abcdef.png"
        );
        // The avatar itself is unchanged by the decoration.
        assert_eq!(
            user.avatar_url.as_deref(),
            Some("https://cdn.discordapp.com/avatars/1/a1b2c3.webp?size=128")
        );
    }
    #[test]
    fn a_decoration_asset_that_is_not_a_preset_hash_never_becomes_a_url() {
        for asset in ["", "../evil", "a/b", "a b", &"a".repeat(129)] {
            let value = pc_account::AvatarDecoration {
                asset: asset.into(),
                sku: "7".into(),
                expires_at: None,
            };
            assert!(project_decoration(&value).is_none(), "{asset:?}");
        }
        let valid = pc_account::AvatarDecoration {
            asset: "0123456789abcdef".into(),
            sku: "not-a-number".into(),
            expires_at: Some(4_102_444_800),
        };
        let view = project_decoration(&valid).unwrap();
        assert_eq!(view.sku, 0);
        assert!(!view.animated);
        assert_eq!(view.expires_at, Some(4_102_444_800));
    }
    struct NameplateHttp;
    #[async_trait::async_trait]
    impl HttpTransport for NameplateHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body: &[u8] = if request.url.ends_with("/users/@me") {
                br#"{"id":"1","username":"fixture","global_name":"Fixture User","avatar":"a1b2c3","collectibles":{"nameplate":{"asset":"nameplates/nameplates_v3/bonsai/","sku_id":"12","label":"Bonsai","palette":"bubble_gum","expires_at":null}}}"#
            } else {
                b"[]"
            };
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn an_equipped_nameplate_reaches_the_projected_user_as_urls() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(NameplateHttp),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let user = client.account_user().await.unwrap();
        let nameplate = user.nameplate.unwrap();
        assert_eq!(nameplate.asset, "nameplates/nameplates_v3/bonsai/");
        assert_eq!(nameplate.sku, 12);
        assert_eq!(nameplate.label, "Bonsai");
        assert_eq!(nameplate.palette, NameplatePaletteView::BubbleGum);
        assert_eq!(nameplate.expires_at, None);
        assert_eq!(
            nameplate.url,
            "https://cdn.discordapp.com/assets/collectibles/nameplates/nameplates_v3/bonsai/static.png"
        );
        assert_eq!(
            nameplate.animated_url.as_deref(),
            Some("https://cdn.discordapp.com/media/v1/collectibles-shop/12/animated")
        );
        // The avatar itself is unchanged by the nameplate.
        assert_eq!(
            user.avatar_url.as_deref(),
            Some("https://cdn.discordapp.com/avatars/1/a1b2c3.webp?size=128")
        );
    }
    #[test]
    fn a_nameplate_asset_that_is_not_a_folder_path_never_becomes_a_url() {
        for asset in [
            "",
            "nameplates/",
            "nameplates",
            "nameplates/v1/bonsai",
            "/nameplates/v1/bonsai/",
            "nameplates/../bonsai/",
            "nameplates/v1/bonsai/?x=1/",
            "collectibles/v1/bonsai/",
        ] {
            let value = pc_account::Nameplate {
                asset: asset.into(),
                sku: "12".into(),
                label: "Bonsai".into(),
                palette: pc_account::NameplatePalette::Sky,
                expires_at: None,
            };
            assert!(project_nameplate(&value).is_none(), "{asset:?}");
        }
        // A SKU that is not a number is not a usable nameplate: the animated artwork is keyed
        // by it, so the whole cosmetic is dropped rather than half-projected.
        let unnumbered = pc_account::Nameplate {
            asset: "nameplates/v1/bonsai/".into(),
            sku: "not-a-number".into(),
            label: "Bonsai".into(),
            palette: pc_account::NameplatePalette::Sky,
            expires_at: None,
        };
        assert!(project_nameplate(&unnumbered).is_none());
        let valid = pc_account::Nameplate {
            asset: "nameplates/v1/bonsai/".into(),
            sku: "0".into(),
            label: String::new(),
            palette: pc_account::NameplatePalette::None,
            expires_at: Some(4_102_444_800),
        };
        let view = project_nameplate(&valid).unwrap();
        assert_eq!(view.sku, 0);
        assert_eq!(view.palette, NameplatePaletteView::None);
        assert_eq!(view.expires_at, Some(4_102_444_800));
        // An unknown SKU has no animated artwork, so the still image is the only address.
        assert_eq!(view.animated_url, None);
        assert_eq!(
            view.url,
            "https://cdn.discordapp.com/assets/collectibles/nameplates/v1/bonsai/static.png"
        );
    }
    #[test]
    fn every_nameplate_palette_reaches_the_projection() {
        for (name, expected) in [
            ("none", NameplatePaletteView::None),
            ("crimson", NameplatePaletteView::Crimson),
            ("berry", NameplatePaletteView::Berry),
            ("sky", NameplatePaletteView::Sky),
            ("teal", NameplatePaletteView::Teal),
            ("forest", NameplatePaletteView::Forest),
            ("bubble_gum", NameplatePaletteView::BubbleGum),
            ("violet", NameplatePaletteView::Violet),
            ("cobalt", NameplatePaletteView::Cobalt),
            ("clover", NameplatePaletteView::Clover),
            ("lemon", NameplatePaletteView::Lemon),
            ("white", NameplatePaletteView::White),
            ("black", NameplatePaletteView::Black),
        ] {
            let value = pc_account::Nameplate {
                asset: "nameplates/v1/bonsai/".into(),
                sku: "12".into(),
                label: "Bonsai".into(),
                palette: pc_account::NameplatePalette::parse(name).unwrap(),
                expires_at: None,
            };
            assert_eq!(
                project_nameplate(&value).unwrap().palette,
                expected,
                "{name}"
            );
        }
    }
    struct NameStyleHttp;
    #[async_trait::async_trait]
    impl HttpTransport for NameStyleHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body: &[u8] = if request.url.ends_with("/users/@me") {
                br#"{"id":"1","username":"fixture","global_name":"Fixture User","avatar":"a1b2c3","display_name_styles":{"font_id":3,"effect_id":2,"colors":[16711680,65280]}}"#
            } else {
                b"[]"
            };
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn an_equipped_name_style_reaches_the_projected_user() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(NameStyleHttp),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let user = client.account_user().await.unwrap();
        let style = user.name_style.unwrap();
        assert_eq!(style.font, 3);
        assert_eq!(style.effect, NameEffectView::Gradient);
        assert_eq!(style.colors, [0xff0000, 0x00ff00]);
        // The avatar itself is unchanged by the style.
        assert_eq!(
            user.avatar_url.as_deref(),
            Some("https://cdn.discordapp.com/avatars/1/a1b2c3.webp?size=128")
        );
    }
    #[test]
    fn a_name_style_without_a_usable_colour_never_reaches_the_projection() {
        for colors in [vec![], vec![1, 2, 3, 4, 5], vec![0x100_0000]] {
            let value = pc_account::NameStyle {
                font: 3,
                effect: pc_account::NameEffect::Gradient,
                colors,
            };
            assert!(project_name_style(&value).is_none(), "{value:?}");
        }
        let valid = pc_account::NameStyle {
            font: 0,
            effect: pc_account::NameEffect::Solid,
            colors: vec![0xff_ffff],
        };
        let view = project_name_style(&valid).unwrap();
        assert_eq!(view.font, 0);
        assert_eq!(view.effect, NameEffectView::Solid);
        assert_eq!(view.colors, [0xff_ffff]);
    }
    #[test]
    fn every_name_effect_reaches_the_projection() {
        for (effect, expected) in [
            (pc_account::NameEffect::Solid, NameEffectView::Solid),
            (pc_account::NameEffect::Gradient, NameEffectView::Gradient),
            (pc_account::NameEffect::Neon, NameEffectView::Neon),
            (pc_account::NameEffect::Toon, NameEffectView::Toon),
            (pc_account::NameEffect::Pop, NameEffectView::Pop),
            (pc_account::NameEffect::Glow, NameEffectView::Glow),
            (pc_account::NameEffect::Prism, NameEffectView::Prism),
            (pc_account::NameEffect::Gummy, NameEffectView::Gummy),
        ] {
            let value = pc_account::NameStyle {
                font: 1,
                effect,
                colors: vec![1],
            };
            assert_eq!(project_name_style(&value).unwrap().effect, expected);
        }
    }
    struct EffectHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for EffectHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body: &[u8] = if request.url.contains("/collectibles-products/") {
                br#"{"sku_id":"20","items":[{"type":1,"sku_id":"20","effects":[{"src":"https://cdn.discordapp.com/assets/content/bbb","loop":true,"duration":2000,"start":5146,"loopDelay":4000,"position":{"x":0,"y":0},"zIndex":101},{"src":"https://cdn.discordapp.com/assets/content/aaa","zIndex":100}]}]}"#
            } else {
                b"{}"
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn a_profile_effect_reaches_the_projection_with_ordered_layers() {
        let http = Arc::new(EffectHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let effect = client.profile_effect(20).await.unwrap().unwrap();
        assert_eq!(effect.sku, 20);
        assert_eq!(effect.layers.len(), 2);
        assert_eq!(effect.layers[0].z, 100);
        assert_eq!(
            effect.layers[0].url,
            "https://cdn.discordapp.com/assets/content/aaa"
        );
        assert_eq!(effect.layers[1].z, 101);
        assert!(effect.layers[1].looping);
        assert_eq!(effect.layers[1].start_ms, 5146);
        assert_eq!(effect.layers[1].loop_delay_ms, 4000);
        // A layer that omits its size reports 0 rather than a guessed canvas.
        assert_eq!((effect.layers[0].width, effect.layers[0].height), (0, 0));
        assert_eq!(
            http.requests.lock_recover()[0].url,
            "https://discord.com/api/v9/collectibles-products/20"
        );
    }
    #[test]
    fn the_effect_canvas_is_the_authored_one() {
        assert_eq!((EFFECT_CANVAS_WIDTH, EFFECT_CANVAS_HEIGHT), (450, 880));
    }
    struct FrameHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for FrameHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body: &[u8] = if request.url.contains("/collectibles-products/") {
                br##"{"sku_id":"30","items":[{"type":3,"sku_id":"30","label":"Gilded","inner_width":1200,"overflow_top":40,"overflow_bottom":24,"overflow_horizontal":12,"layers":[{"id":"1","type":"staple","order":"front","anchor":"top"},{"id":"2","type":"rail","order":"back","anchor":"bottom","responsive":true},{"id":"3","type":"border","order":"front"}]}]}"##
            } else {
                b"{}"
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn a_profile_frame_reaches_the_projection_with_its_geometry() {
        let http = Arc::new(FrameHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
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
        assert_eq!(frame.layers.len(), 3);
        assert_eq!(frame.layers[0].kind, FrameLayerKindView::Staple);
        assert_eq!(frame.layers[0].anchor, FrameAnchorView::Top);
        assert!(frame.layers[0].front);
        assert_eq!(frame.layers[1].kind, FrameLayerKindView::Rail);
        assert_eq!(frame.layers[1].anchor, FrameAnchorView::Bottom);
        assert!(!frame.layers[1].front);
        assert!(frame.layers[1].responsive);
        assert_eq!(frame.layers[2].kind, FrameLayerKindView::Border);
        assert_eq!(frame.layers[2].anchor, FrameAnchorView::Center);
        assert_eq!(
            http.requests.lock_recover()[0].url,
            "https://discord.com/api/v9/collectibles-products/30"
        );
    }
    struct EmojiWriteHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for EmojiWriteHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.method == "DELETE" {
                "{}".to_string()
            } else {
                r#"{"id":"55","name":"blob","animated":true,"available":true,"managed":false}"#
                    .to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    #[tokio::test]
    async fn guild_emoji_writes_project_the_response_and_map_errors() {
        let http = Arc::new(EmojiWriteHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let created = client
            .create_guild_emoji(
                5,
                "blob".into(),
                "data:image/png;base64,AAA".into(),
                Some(vec![7]),
            )
            .await
            .unwrap();
        assert_eq!(created.id, 55);
        assert_eq!(created.name, "blob");
        assert!(created.animated);
        assert!(created.available);
        assert_eq!(created.token, "<a:blob:55>");
        assert_eq!(
            created.url.as_deref(),
            Some("https://cdn.discordapp.com/emojis/55.webp?size=96&animated=true")
        );
        let modified = client
            .modify_guild_emoji(5, 55, Some("wave".into()), None)
            .await
            .unwrap();
        assert_eq!(modified.id, 55);
        client.delete_guild_emoji(5, 55).await.unwrap();
        assert!(matches!(
            client
                .create_guild_emoji(5, "a".into(), "data:image/png;base64,AAA".into(), None)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            3,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "POST");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/emojis"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"name":"blob","image":"data:image/png;base64,AAA","roles":["7"]})
        );
        assert_eq!(requests[1].method, "PATCH");
        assert_eq!(
            requests[1].url,
            "https://discord.com/api/v9/guilds/5/emojis/55"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"name":"wave"})
        );
        assert_eq!(requests[2].method, "DELETE");
        assert_eq!(
            requests[2].url,
            "https://discord.com/api/v9/guilds/5/emojis/55"
        );
    }
    struct StickerWriteHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for StickerWriteHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.method == "DELETE" {
                "{}".to_string()
            } else {
                r#"{"id":"77","name":"Wave","description":"a wave","tags":"👋","format_type":4,"available":true,"guild_id":"5"}"#
                    .to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    #[tokio::test]
    async fn guild_sticker_writes_project_the_response_and_map_errors() {
        let http = Arc::new(StickerWriteHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let created = client
            .create_guild_sticker(
                5,
                "Wave".into(),
                "a wave".into(),
                "👋".into(),
                "data:image/png;base64,AAA".into(),
            )
            .await
            .unwrap();
        assert_eq!(created.id, 77);
        assert_eq!(created.name, "Wave");
        assert_eq!(created.description.as_deref(), Some("a wave"));
        assert_eq!(created.tags, "👋");
        assert_eq!(created.format, 4);
        assert_eq!(
            created.url.as_deref(),
            Some("https://media.discordapp.net/stickers/77.gif?size=320")
        );
        let modified = client
            .modify_guild_sticker(5, 77, Some("Wave 2".into()), None, Some(":wave:".into()))
            .await
            .unwrap();
        assert_eq!(modified.id, 77);
        client.delete_guild_sticker(5, 77).await.unwrap();
        assert!(matches!(
            client
                .create_guild_sticker(
                    5,
                    "W".into(),
                    String::new(),
                    "👋".into(),
                    "data:image/png;base64,AAA".into()
                )
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            3,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "POST");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/stickers"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "name":"Wave",
                "description":"a wave",
                "tags":"👋",
                "file":"data:image/png;base64,AAA"
            })
        );
        assert_eq!(requests[1].method, "PATCH");
        assert_eq!(
            requests[1].url,
            "https://discord.com/api/v9/guilds/5/stickers/77"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"name":"Wave 2","tags":":wave:"})
        );
        assert_eq!(requests[2].method, "DELETE");
        assert_eq!(
            requests[2].url,
            "https://discord.com/api/v9/guilds/5/stickers/77"
        );
    }
    struct WebhookWriteHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for WebhookWriteHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.method == "DELETE" {
                "{}".to_string()
            } else if request.method == "GET" {
                r#"[{"id":"77","name":"Build bot","channel_id":"10","token":"abc123","avatar":"a1b2c3","user":{"id":"2","username":"two","global_name":"Two"},"application_id":"9"}]"#
                    .to_string()
            } else {
                r#"{"id":"77","name":"Build bot","channel_id":"10","token":"abc123"}"#.to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    #[tokio::test]
    async fn channel_webhook_routes_project_the_response_and_map_errors() {
        let http = Arc::new(WebhookWriteHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let listed = client.channel_webhooks(10).await.unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].id, 77);
        assert_eq!(listed[0].name, "Build bot");
        assert_eq!(listed[0].channel_id, 10);
        assert_eq!(listed[0].token.as_deref(), Some("abc123"));
        assert_eq!(
            listed[0].avatar_url.as_deref(),
            Some("https://cdn.discordapp.com/avatars/77/a1b2c3.webp?size=128")
        );
        assert_eq!(listed[0].user.as_ref().map(|u| u.id), Some(2));
        assert_eq!(listed[0].application_id, Some(9));
        let created = client
            .create_channel_webhook(10, "Build bot".into(), None)
            .await
            .unwrap();
        assert_eq!(created.id, 77);
        assert_eq!(created.token.as_deref(), Some("abc123"));
        assert_eq!(created.avatar_url, None);
        client.delete_webhook(77).await.unwrap();
        assert!(matches!(
            client.create_channel_webhook(10, String::new(), None).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.channel_webhooks(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.delete_webhook(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            3,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/channels/10/webhooks"
        );
        assert_eq!(requests[1].method, "POST");
        assert_eq!(
            requests[1].url,
            "https://discord.com/api/v9/channels/10/webhooks"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"name":"Build bot"})
        );
        assert_eq!(requests[2].method, "DELETE");
        assert_eq!(requests[2].url, "https://discord.com/api/v9/webhooks/77");
    }
    struct GuildWebhookHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for GuildWebhookHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.method == "GET" {
                r#"[{"id":"77","name":"Build bot","channel_id":"10","guild_id":"5","token":"abc123"},{"id":"78","name":"Deploy bot","channel_id":"11","guild_id":"5"}]"#
                    .to_string()
            } else {
                r#"{"id":"77","name":"Build bot 2","channel_id":"11","guild_id":"5","token":"abc123"}"#
                    .to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    #[tokio::test]
    async fn guild_webhooks_list_across_channels_and_modify_projects_the_result() {
        let http = Arc::new(GuildWebhookHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let listed = client.guild_webhooks(5).await.unwrap();
        assert_eq!(listed.len(), 2);
        assert_eq!(listed[0].id, 77);
        assert_eq!(listed[0].channel_id, 10);
        assert_eq!(listed[0].guild_id, Some(5));
        assert_eq!(listed[0].token.as_deref(), Some("abc123"));
        assert_eq!(listed[1].id, 78);
        assert_eq!(listed[1].channel_id, 11);
        assert_eq!(listed[1].token, None);
        let modified = client
            .modify_webhook(77, Some("Build bot 2".into()), Some(11), None)
            .await
            .unwrap();
        assert_eq!(modified.id, 77);
        assert_eq!(modified.name, "Build bot 2");
        assert_eq!(modified.channel_id, 11);
        assert_eq!(modified.guild_id, Some(5));
        assert!(matches!(
            client.guild_webhooks(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.modify_webhook(77, None, None, None).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            2,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/webhooks"
        );
        assert_eq!(requests[1].method, "PATCH");
        assert_eq!(requests[1].url, "https://discord.com/api/v9/webhooks/77");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"name":"Build bot 2","channel_id":"11"})
        );
    }
    struct RoleWriteHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for RoleWriteHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: r#"{"id":"7","name":"Staff","color":65280,"hoist":false,"position":3,"permissions":"1024","mentionable":true,"managed":false}"#
                    .as_bytes()
                    .to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn guild_role_permissions_pass_through_to_the_patch_body() {
        let http = Arc::new(RoleWriteHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let modified = client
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
        assert_eq!(modified.id, 7);
        assert_eq!(modified.permissions, "1024");
        client
            .modify_guild_role(5, 7, None, None, None, None, Some("0".into()))
            .await
            .unwrap();
        assert!(matches!(
            client
                .modify_guild_role(5, 7, None, None, None, None, Some("nope".into()))
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            2,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "PATCH");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/roles/7"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "name":"Staff",
                "color":65280,
                "hoist":false,
                "mentionable":true,
                "permissions":"1024"
            })
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"permissions":"0"})
        );
    }
    struct ProfileWriteHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for ProfileWriteHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.url.ends_with("/users/@me/settings") {
                r#"{"status":"idle"}"#.to_string()
            } else {
                r#"{"id":"1","username":"new_name","global_name":"New Name","avatar":"abc"}"#
                    .to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn profile_client() -> (Arc<PaneClient>, Arc<ProfileWriteHttp>) {
        let http = Arc::new(ProfileWriteHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
            .account
            .apply_ready(serde_json::json!({"user":{"id":"1","username":"me"}}))
            .unwrap();
        (client, http)
    }
    #[tokio::test]
    async fn profile_write_patches_the_user_and_projects_the_result() {
        let (client, http) = profile_client();
        let user = client
            .modify_current_user(
                Some("new_name".into()),
                None,
                Some("data:image/png;base64,AAA".into()),
                false,
            )
            .await
            .unwrap();
        assert_eq!(user.id, 1);
        assert_eq!(user.username, "new_name");
        assert_eq!(user.display_name, "New Name");
        assert!(
            user.avatar_url
                .as_deref()
                .unwrap()
                .contains("/avatars/1/abc.webp")
        );
        assert!(matches!(
            client
                .modify_current_user(Some("Bad Name".into()), None, None, false)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "PATCH");
        assert_eq!(requests[0].url, "https://discord.com/api/v9/users/@me");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"username":"new_name","avatar":"data:image/png;base64,AAA"})
        );
    }
    #[tokio::test]
    async fn settings_write_patches_the_body_it_folds_into_the_projection() {
        let (client, http) = profile_client();
        client
            .modify_user_settings(UserSettingsPatch {
                status: Some("idle".into()),
                custom_status_text: Some("brb".into()),
                ..Default::default()
            })
            .await
            .unwrap();
        let snapshot = client.account.snapshot();
        let user = snapshot.user("1").unwrap();
        assert_eq!(user.status.as_deref(), Some("idle"));
        assert_eq!(user.activities[0].state.as_deref(), Some("brb"));
        assert!(matches!(
            client
                .modify_user_settings(UserSettingsPatch {
                    status: Some("away".into()),
                    ..Default::default()
                })
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "PATCH");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/users/@me/settings"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"status":"idle","custom_status":{"text":"brb"}})
        );
    }
    #[tokio::test]
    async fn cold_start_reads_cached_account_navigation_and_messages() {
        use std::sync::atomic::{AtomicU64, Ordering};
        static NEXT: AtomicU64 = AtomicU64::new(1);
        let dir = std::env::temp_dir().join(format!(
            "panecord-ffi-cache-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let ready = serde_json::json!({
            "user":{"id":"1","username":"me"},
            "guilds":[{"id":"5","name":"Server","channels":[{"id":"10","name":"general","type":0}]}],
            "private_channels":[]
        });
        let message = serde_json::json!({
            "id":"100","channel_id":"10","author":{"id":"1","username":"me"},
            "content":"cached","timestamp":"2026-01-01T00:00:00Z"
        });
        {
            let client = PaneClient::new(
                ClientConfig {
                    locale: "en".into(),
                    cache_dir: dir.to_string_lossy().into_owned(),
                },
                Arc::new(FailingHttp),
                Arc::new(Ws),
            );
            client.account.apply_ready(ready.clone()).unwrap();
            client
                .navigation
                .apply_ready(ready.clone(), &client.hub)
                .unwrap();
            let cache = pc_cache::CacheStore::open_account(
                dir.to_str().unwrap(),
                &token_hash("token"),
                None,
            )
            .unwrap();
            cache.put_snapshot("account", &ready.to_string()).unwrap();
            cache
                .put_snapshot(
                    "navigation",
                    &serde_json::to_string(&client.navigation.snapshot()).unwrap(),
                )
                .unwrap();
            cache.set_account_hash(&token_hash("token")).unwrap();
            cache.upsert_message(10, 100, &message.to_string()).unwrap();
        }
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: dir.to_string_lossy().into_owned(),
            },
            Arc::new(FailingHttp),
            Arc::new(Ws),
        );
        assert!(client.account_projection().guilds.is_empty());
        assert!(client.navigation_snapshot().guilds.is_empty());
        assert!(client.cached_channel_messages(10, 50).await.is_empty());
        client.start("token".into()).unwrap();
        assert!(client.has_cached_startup());
        assert_eq!(client.account_projection().guilds.len(), 1);
        assert_eq!(client.navigation_snapshot().guilds.len(), 1);
        let messages = client.channel_messages(10, None, 50).await.unwrap();
        assert_eq!(messages.len(), 1);
        assert_eq!(messages[0].content, "cached");
        for page in [
            client.channel_messages(10, Some(50), 50).await,
            client.channel_messages_after(10, 150, 50).await,
            client.channel_messages_around(10, 500, 50).await,
        ] {
            assert!(matches!(page, Err(CoreError::Network { .. })));
        }
        client.shutdown(false).await;
        let _ = std::fs::remove_dir_all(dir);
    }
    #[tokio::test]
    async fn typing_and_pin_bridge_use_the_authenticated_client() {
        let http = Arc::new(Http);
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http,
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client.send_typing(3).await.unwrap();
        client.set_message_pin(3, 10, true).await.unwrap();
        client.set_message_pin(3, 10, false).await.unwrap();
        assert!(matches!(
            client.send_typing(0).await,
            Err(CoreError::InvalidState { .. })
        ));
    }
    #[test]
    fn guild_members_reports_partial_until_sync_completes() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        client
            .account
            .apply_ready(serde_json::json!({"guilds":[{"id":"5"}]}))
            .unwrap();
        assert!(client.guild_members(5).partial);
        client
            .account
            .mark_member_sync_requested("5", "nonce".into());
        assert!(client.guild_members(5).partial);
        client
            .account
            .apply_dispatch(
                "GUILD_MEMBERS_CHUNK",
                serde_json::json!({
                    "guild_id":"5","nonce":"nonce","chunk_index":0,"chunk_count":1,
                    "members":[{"user":{"id":"2","username":"two"}}]
                }),
            )
            .unwrap();
        let snapshot = client.guild_members(5);
        assert!(!snapshot.partial);
        assert_eq!(snapshot.known_members.len(), 1);
        assert_eq!(snapshot.known_members[0].user_id, 2);
    }
    struct Ws;
    #[async_trait::async_trait]
    impl WsTransport for Ws {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            Err(TransportError::Closed {
                code: 1006,
                reason: "fake".into(),
            })
        }
    }
    struct Script(std::sync::Mutex<std::collections::VecDeque<WsFrame>>);
    #[async_trait::async_trait]
    impl WsConnection for Script {
        async fn receive(&self) -> Result<WsFrame, TransportError> {
            self.0
                .lock_recover()
                .pop_front()
                .ok_or(TransportError::Cancelled)
        }
        async fn send(&self, _: WsFrame) -> Result<(), TransportError> {
            Ok(())
        }
        fn close(&self, _: u16, _: String) {}
    }
    struct ScriptTransport;
    #[async_trait::async_trait]
    impl WsTransport for ScriptTransport {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            Ok(WsConnectionHandle::new(Arc::new(Script(
                std::sync::Mutex::new(
                    [
                        WsFrame::Text { text: "one".into() },
                        WsFrame::Binary { data: vec![2] },
                    ]
                    .into(),
                ),
            ))))
        }
    }
    #[tokio::test]
    async fn foreign_socket_order() {
        use pc_transport::WsConnector;
        let conn = ForeignWs(Arc::new(ScriptTransport))
            .connect("ws://test", &[], 1024)
            .await
            .unwrap();
        let mut socket =
            pc_transport::GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
        assert_eq!(
            socket.recv().await.unwrap().unwrap(),
            pc_transport::WsFrame::Text("one".into())
        );
        assert_eq!(
            socket.recv().await.unwrap().unwrap(),
            pc_transport::WsFrame::Binary(vec![2])
        );
    }
    struct ReadyTransport;
    struct ReadyConnection(std::sync::Mutex<std::collections::VecDeque<WsFrame>>);
    #[async_trait::async_trait]
    impl WsConnection for ReadyConnection {
        async fn receive(&self) -> Result<WsFrame, TransportError> {
            let next = self.0.lock_recover().pop_front();
            match next {
                Some(frame) => Ok(frame),
                None => std::future::pending().await,
            }
        }
        async fn send(&self, _: WsFrame) -> Result<(), TransportError> {
            Ok(())
        }
        fn close(&self, _: u16, _: String) {}
    }
    #[async_trait::async_trait]
    impl WsTransport for ReadyTransport {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            let frames = [
                serde_json::json!({"op":10,"d":{"heartbeat_interval":41250}}),
                serde_json::json!({"op":0,"s":1,"t":"READY","d":{"session_id":"test","user":{"id":"1"},"guilds":[{"id":"2","name":"Guild","channels":[{"id":"3","name":"general","type":0}]}]}}),
            ].into_iter().map(|v| WsFrame::Text { text:v.to_string() }).collect();
            Ok(WsConnectionHandle::new(Arc::new(ReadyConnection(
                Mutex::new(frames),
            ))))
        }
    }
    struct PendingSettings {
        entered: tokio::sync::Notify,
        dropped: Arc<tokio::sync::Notify>,
    }
    struct NotifyOnDrop(Arc<tokio::sync::Notify>);
    impl Drop for NotifyOnDrop {
        fn drop(&mut self) {
            self.0.notify_one();
        }
    }
    #[async_trait::async_trait]
    impl HttpTransport for PendingSettings {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            // Concurrent startup requests must not satisfy the settings barrier.
            if !request.url.ends_with("/users/@me/settings-proto/1") {
                return Ok(HttpResponse {
                    status: 200,
                    headers: vec![],
                    body: Vec::new(),
                });
            }
            let _guard = NotifyOnDrop(self.dropped.clone());
            self.entered.notify_one();
            std::future::pending().await
        }
    }
    #[tokio::test]
    async fn broken_ready_and_cold_resumed_never_publish_or_expose_private_fields() {
        struct Broken(&'static str);
        #[async_trait::async_trait]
        impl WsTransport for Broken {
            async fn connect(
                &self,
                _: String,
                _: Vec<HttpHeader>,
                _: u32,
            ) -> Result<Arc<WsConnectionHandle>, TransportError> {
                let frames = [
                    serde_json::json!({"op":10,"d":{"heartbeat_interval":41250}}),
                    serde_json::json!({"op":0,"s":1,"t":self.0,"d":{
                        "session_id":"fixture-session-private",
                        "user":{"id":"888888881","username":"fixture-name"},
                        "guilds":[{"id":"invalid","channels":[{"id":"888888882"}]}],
                        "url":"https://example.invalid/private","token":"fake-credential",
                        "cookie":"fake-cookie","qr":"fake-code","sdp":"fake-media","message":"fake-content"
                    }}),
                ].into_iter().map(|v| WsFrame::Text{text:v.to_string()}).collect();
                Ok(WsConnectionHandle::new(Arc::new(ReadyConnection(
                    Mutex::new(frames),
                ))))
            }
        }
        for kind in ["READY", "RESUMED"] {
            let client = PaneClient::new(
                ClientConfig {
                    locale: "en".into(),
                    cache_dir: String::new(),
                },
                Arc::new(Http),
                Arc::new(Broken(kind)),
            );
            client.start("fixture-session-token".into()).unwrap();
            tokio::time::timeout(std::time::Duration::from_secs(2), async {
                loop {
                    let batch = client.next_changes().await.unwrap();
                    assert!(!batch.changes.iter().any(|change| matches!(
                        change,
                        Change::AuthInvalid
                            | Change::Reset
                            | Change::Connection {
                                state: ConnectionState::Connected
                            }
                    )));
                    if batch.changes.contains(&Change::Connection {
                        state: ConnectionState::Reconnecting,
                    }) {
                        break;
                    }
                }
            })
            .await
            .unwrap();
            assert!(client.navigation_snapshot().user_id.is_none());
            assert!(
                client
                    .account
                    .with_snapshot(|s| s.current_user_id.is_none())
            );
            assert!(
                !client
                    .gateway_ready
                    .load(std::sync::atomic::Ordering::Acquire)
            );
            client.shutdown(false).await;
            let report = client.take_session_diagnostics();
            assert!(report.contains("projection_failed"));
            for forbidden in [
                "fixture-session",
                "88888888",
                "fixture-name",
                "https://",
                "fake-",
            ] {
                assert!(!report.contains(forbidden));
            }
        }
    }

    #[tokio::test]
    async fn startup_rejects_mismatched_account_navigation_and_owner_ids() {
        let dir = std::env::temp_dir().join(format!("pc-bad-pair-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        for (nav_id, owner_id) in [(2, "1"), (1, "2")] {
            let client = PaneClient::new(
                ClientConfig {
                    locale: "en".into(),
                    cache_dir: dir.to_string_lossy().into_owned(),
                },
                Arc::new(FailingHttp),
                Arc::new(Ws),
            );
            let hash = token_hash("fixture");
            let cache =
                pc_cache::CacheStore::open_account(dir.to_str().unwrap(), &hash, None).unwrap();
            cache.replace_owner(&hash, None).unwrap();
            let navigation = pc_store::NavigationSnapshot {
                user_id: Some(nav_id),
                ..Default::default()
            };
            cache
                .write_ready(
                    &hash,
                    Some(owner_id),
                    r#"{"user":{"id":"1"}}"#,
                    &serde_json::to_string(&navigation).unwrap(),
                )
                .unwrap();
            client.start("fixture".into()).unwrap();
            assert!(!client.has_cached_startup());
            assert!(client.navigation_snapshot().user_id.is_none());
            assert!(
                client
                    .account
                    .with_snapshot(|s| s.current_user_id.is_none())
            );
            client.shutdown(false).await;
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[tokio::test]
    async fn pending_settings_does_not_block_ready_or_shutdown() {
        let http = Arc::new(PendingSettings {
            entered: tokio::sync::Notify::new(),
            dropped: Arc::new(tokio::sync::Notify::new()),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(MessageFlowTransport),
        );
        client.open_channel(3);
        client.start("fixture-token".into()).unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(2), http.entered.notified())
            .await
            .unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            let mut guilds = false;
            let mut connected = 0;
            let mut message = false;
            loop {
                let batch = client.next_changes().await.unwrap();
                connected += batch
                    .changes
                    .iter()
                    .filter(|change| {
                        matches!(
                            change,
                            Change::Connection {
                                state: ConnectionState::Connected
                            }
                        )
                    })
                    .count();
                guilds |= batch.changes.contains(&Change::GuildListInvalidated);
                message |= batch
                    .changes
                    .iter()
                    .any(|change| matches!(change, Change::Messages { channel: 3, .. }));
                if guilds && message {
                    assert_eq!(connected, 1);
                    break;
                }
            }
        })
        .await
        .expect("settings HTTP blocked READY projection");
        tokio::time::timeout(std::time::Duration::from_secs(2), client.shutdown(false))
            .await
            .unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(2), http.dropped.notified())
            .await
            .unwrap();
    }

    #[tokio::test]
    async fn ready_reaches_snapshot_and_shutdown_is_terminal() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(ReadyTransport),
        );
        assert!(matches!(
            client.start("".into()),
            Err(CoreError::AuthInvalid)
        ));
        let stale: pc_model::Message = serde_json::from_value(serde_json::json!({"id":"10","channel_id":"3","author":{"id":"1","username":"fixture"},"content":"stale","timestamp":"2026-11-09T10:00:00Z"})).unwrap();
        client.messages.lock_recover().insert(stale);
        let ticket = client.messages.lock_recover().begin_snapshot(3);
        client.start("fixture-token".into()).unwrap();
        assert!(matches!(
            client.start("again".into()),
            Err(CoreError::InvalidState { .. })
        ));
        let batch = tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop {
                let batch = client.next_changes().await.unwrap();
                if batch.changes.contains(&Change::Reset) {
                    break batch;
                }
            }
        })
        .await
        .unwrap();
        let snapshot = client.navigation_snapshot();
        {
            let mut messages = client.messages.lock_recover();
            assert!(messages.is_empty());
            assert!(messages.merge_snapshot(ticket, vec![], true).is_empty());
        }
        assert_eq!(snapshot.user_id, Some(1));
        assert_eq!(snapshot.epoch, batch.epoch);
        assert!(snapshot.seq <= batch.seq);
        assert_eq!(snapshot.guilds[0].name, "Guild");
        assert_eq!(snapshot.channels[0].guild_id, Some(2));
        client.shutdown(false).await;
        while client.next_changes().await.is_some() {}
        assert!(matches!(
            client.start("again".into()),
            Err(CoreError::InvalidState { .. })
        ));
    }
    #[tokio::test]
    async fn local_logout_precedes_http_and_cancelled_wait_keeps_shutdown_owned() {
        #[derive(Default)]
        struct Logout {
            entered: tokio::sync::Notify,
            release: tokio::sync::Notify,
        }
        #[async_trait::async_trait]
        impl HttpTransport for Logout {
            async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
                if request.url.ends_with("/auth/logout") {
                    self.entered.notify_one();
                    self.release.notified().await;
                }
                Ok(HttpResponse {
                    status: 204,
                    headers: vec![],
                    body: vec![],
                })
            }
        }
        let dir = std::env::temp_dir().join(format!("pc-logout-{}", std::process::id()));
        let http = Arc::new(Logout::default());
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: dir.to_string_lossy().into_owned(),
            },
            http.clone(),
            Arc::new(ReadyTransport),
        );
        client.start("fake-account-secret".into()).unwrap();
        client
            .cache
            .as_ref()
            .unwrap()
            .upsert_message(5, 1, "private-message")
            .unwrap();
        let owner = client.clone();
        let waiter = tokio::spawn(async move { owner.shutdown(true).await });
        tokio::time::timeout(std::time::Duration::from_secs(2), http.entered.notified())
            .await
            .unwrap();
        waiter.abort();
        let _ = waiter.await;
        assert!(client.shutdown_gate.try_lock().is_err());
        let reopened = pc_cache::CacheStore::open_account(
            dir.to_str().unwrap(),
            &token_hash("fake-account-secret"),
            None,
        )
        .unwrap();
        assert!(reopened.account_hash().is_none());
        assert!(reopened.messages(5, 10).is_empty());
        reopened.bind_session("next").unwrap();
        reopened.upsert_message(5, 2, "new").unwrap();
        http.release.notify_one();
        client.shutdown(true).await;
        assert_eq!(reopened.messages(5, 10), vec![(2, "new".into())]);
        let report = client.take_session_diagnostics();
        assert_eq!(report.matches("confirmed").count(), 1);
        for private in [
            "fake-account-secret",
            "private-message",
            "https://",
            "Authorization",
            "/auth/logout",
        ] {
            assert!(!report.contains(private));
        }
        let _ = std::fs::remove_dir_all(dir);
    }

    #[tokio::test]
    async fn ready_writes_cache_for_offline_start() {
        use std::sync::atomic::{AtomicU64, Ordering};
        static NEXT: AtomicU64 = AtomicU64::new(1);
        let dir = std::env::temp_dir().join(format!(
            "panecord-ffi-ready-cache-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&dir);
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: dir.to_string_lossy().into_owned(),
            },
            Arc::new(Http),
            Arc::new(ReadyTransport),
        );
        client.start("fixture-token".into()).unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            loop {
                let batch = client.next_changes().await.unwrap();
                if batch.changes.contains(&Change::GuildListInvalidated) {
                    break;
                }
            }
        })
        .await
        .unwrap();
        // Cache writes are asynchronous; wait for the writer to drain.
        client.account_cache.get().unwrap().1.flush();
        let cache = &client.account_cache.get().unwrap().0;
        assert!(cache.get_snapshot("account").is_some());
        assert!(cache.get_snapshot("navigation").is_some());
        client.shutdown(false).await;
        let restored = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: dir.to_string_lossy().into_owned(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        assert!(restored.account_projection().guilds.is_empty());
        assert!(restored.navigation_snapshot().guilds.is_empty());
        restored.start("fixture-token".into()).unwrap();
        assert!(restored.has_cached_startup());
        assert!(!restored.account_projection().guilds.is_empty());
        assert!(!restored.navigation_snapshot().guilds.is_empty());
        restored.shutdown(false).await;
        let _ = std::fs::remove_dir_all(dir);
    }
    struct MessageFlowTransport;
    #[async_trait::async_trait]
    impl WsTransport for MessageFlowTransport {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            let message = serde_json::json!({"id":"10","channel_id":"3","guild_id":"2","author":{"id":"7","username":"bob"},"content":"https://example.com","timestamp":"2026-11-09T10:00:00Z"});
            let frames = [
                serde_json::json!({"op":10,"d":{"heartbeat_interval":41250}}),
                serde_json::json!({"op":0,"s":1,"t":"READY","d":{"session_id":"test","user":{"id":"1"},"guilds":[{"id":"2","name":"Guild","channels":[{"id":"3","name":"general","type":0}]}]}}),
                serde_json::json!({"op":0,"s":2,"t":"MESSAGE_CREATE","d":message}),
                serde_json::json!({"op":0,"s":3,"t":"MESSAGE_CREATE","d":{"id":"11","channel_id":"99","author":{"id":"7"},"timestamp":"2026-11-09T10:00:00Z"}}),
                serde_json::json!({"op":0,"s":4,"t":"MESSAGE_UPDATE","d":{"id":"10","channel_id":"3","embeds":[{"type":"link","url":"https://example.com","title":"Example"}]}}),
                serde_json::json!({"op":0,"s":5,"t":"MESSAGE_REACTION_ADD","d":{"user_id":"1","channel_id":"3","message_id":"10","emoji":{"id":"55","name":"blob","animated":true}}}),
                serde_json::json!({"op":0,"s":6,"t":"MESSAGE_DELETE","d":{"id":"10","channel_id":"3"}}),
            ]
            .into_iter()
            .map(|v| WsFrame::Text {
                text: v.to_string(),
            })
            .collect();
            Ok(WsConnectionHandle::new(Arc::new(ReadyConnection(
                Mutex::new(frames),
            ))))
        }
    }
    #[test]
    fn relationship_view_keeps_sparse_and_unknown_records_and_refreshes_presence() {
        let account = pc_account::AccountState::default();
        account
            .apply_dispatch("RELATIONSHIP_ADD", serde_json::json!({"id":"2","type":99}))
            .unwrap();
        account
            .apply_dispatch(
                "RELATIONSHIP_ADD",
                serde_json::json!({"id":"3","user":{"id":"3","username":"fixture"},"type":1}),
            )
            .unwrap();
        let initial = project_relationships(&account.relationships_snapshot());
        assert_eq!(initial.len(), 2);
        assert_eq!(initial[0].kind, Some(99));
        assert!(initial[0].user.is_none());
        account
            .apply_dispatch(
                "RELATIONSHIP_UPDATE",
                serde_json::json!({"id":"3","nickname":"Alias"}),
            )
            .unwrap();
        account
            .apply_dispatch(
                "PRESENCE_UPDATE",
                serde_json::json!({"user":{"id":"3"},"status":"online"}),
            )
            .unwrap();
        let refreshed = project_relationships(&account.relationships_snapshot());
        assert_eq!(refreshed[1].kind, Some(1));
        assert_eq!(refreshed[1].nickname.as_deref(), Some("Alias"));
        assert_eq!(
            refreshed[1].user.as_ref().unwrap().status.as_deref(),
            Some("online")
        );
        account
            .apply_dispatch("RELATIONSHIP_REMOVE", serde_json::json!({"id":"2"}))
            .unwrap();
        assert_eq!(
            project_relationships(&account.relationships_snapshot()).len(),
            1
        );
    }
    struct PingFlowTransport;
    #[async_trait::async_trait]
    impl WsTransport for PingFlowTransport {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            let message = |s: u64, id: &str, extra: serde_json::Value| {
                let mut d = serde_json::json!({"id":id,"author":{"id":"7","username":"bob"},"content":"hi","timestamp":"2026-11-09T10:00:00Z"});
                for (key, value) in extra.as_object().unwrap() {
                    d[key] = value.clone();
                }
                serde_json::json!({"op":0,"s":s,"t":"MESSAGE_CREATE","d":d})
            };
            let frames = [
                serde_json::json!({"op":10,"d":{"heartbeat_interval":41250}}),
                serde_json::json!({"op":0,"s":1,"t":"READY","d":{"session_id":"test","user":{"id":"1"},
                    "private_channels":[{"id":"4","type":1,"recipient_ids":["7"]}],
                    "guilds":[{"id":"2","name":"Guild","channels":[{"id":"3","name":"general","type":0}]}],
                    "read_state":{"entries":[{"id":"3","last_message_id":"5","mention_count":1}]}}}),
                message(2, "10", serde_json::json!({"channel_id":"3","guild_id":"2"})),
                message(3, "11", serde_json::json!({"channel_id":"3","guild_id":"2","mentions":[{"id":"1","username":"me"}]})),
                message(4, "12", serde_json::json!({"channel_id":"4"})),
                message(5, "13", serde_json::json!({"channel_id":"4"})),
            ]
            .into_iter()
            .map(|v| WsFrame::Text {
                text: v.to_string(),
            })
            .collect();
            Ok(WsConnectionHandle::new(Arc::new(ReadyConnection(
                Mutex::new(frames),
            ))))
        }
    }
    #[tokio::test]
    async fn received_messages_raise_the_red_counts_and_announce_it() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(PingFlowTransport),
        );
        client.start("fixture-token".into()).unwrap();
        let count = |channel| client.channel_read_states(vec![channel]).unwrap()[0].mention_count;
        let mut announced = std::collections::BTreeSet::new();
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            while count(4) != Some(2) || !announced.contains(&4) {
                for change in client.next_changes().await.unwrap().changes {
                    if let Change::ReadStatesChanged { ids, .. } = change {
                        announced.extend(ids);
                    }
                }
            }
        })
        .await
        .unwrap();
        // One ping on top of the one READY reported; the plain message adds nothing.
        assert_eq!(count(3), Some(2));
        assert!(announced.contains(&3));
        assert_eq!(
            client.guild_mention_counts(),
            vec![GuildMentionCount { guild: 2, count: 2 }]
        );
        client.shutdown(false).await;
    }
    #[tokio::test]
    async fn gateway_message_events_reach_open_channel_merged() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(MessageFlowTransport),
        );
        client.open_channel(3);
        client.start("fixture-token".into()).unwrap();
        let ops = tokio::time::timeout(std::time::Duration::from_secs(2), async {
            let mut ops = vec![];
            loop {
                for change in client.next_changes().await.unwrap().changes {
                    if let Change::Messages { channel, ops: new } = change {
                        assert_eq!(channel, 3);
                        ops.extend(new);
                    }
                }
                if ops.iter().any(|op| matches!(op, MessageOp::Remove { .. })) {
                    break ops;
                }
            }
        })
        .await
        .unwrap();
        let upserts: Vec<&MessageView> = ops
            .iter()
            .filter_map(|op| match op {
                MessageOp::Upsert { message } => Some(message),
                _ => None,
            })
            .collect();
        assert_eq!(upserts.len(), 3);
        assert!(upserts[0].embeds.is_empty());
        assert_eq!(upserts[1].content, "https://example.com");
        assert_eq!(upserts[1].embeds[0].title.as_deref(), Some("Example"));
        assert_eq!(upserts[2].embeds.len(), 1);
        assert!(upserts[2].reactions[0].me);
        assert_eq!(
            upserts[2].reactions[0].emoji.url.as_deref(),
            Some("https://cdn.discordapp.com/emojis/55.webp?size=96&animated=true")
        );
        assert_eq!(ops.last(), Some(&MessageOp::Remove { id: 10 }));
        client.shutdown(false).await;
    }

    #[tokio::test]
    async fn gateway_forum_activity_follows_member_list_selection() {
        use serde_json::json;
        let (frames, receiver) = tokio::sync::mpsc::unbounded_channel();
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: String::new(),
            },
            Arc::new(Http),
            Arc::new(ControlledTransport(Arc::new(ControlledSocket {
                frames: tokio::sync::Mutex::new(receiver),
                sent: None,
            }))),
        );
        let emit = |value: serde_json::Value| {
            frames
                .send(WsFrame::Text {
                    text: value.to_string(),
                })
                .unwrap();
        };
        let dispatch = |sequence, event, data| {
            emit(json!({"op": 0, "s": sequence, "t": event, "d": data}));
        };
        async fn until_marker(client: &PaneClient) -> Vec<Change> {
            tokio::time::timeout(std::time::Duration::from_secs(3), async {
                let mut changes = vec![];
                loop {
                    changes.extend(client.next_changes().await.unwrap().changes);
                    if changes.contains(&Change::ScheduledEventsChanged { guild: 2 }) {
                        return changes;
                    }
                }
            })
            .await
            .expect("gateway marker was not projected")
        }

        client.select_member_list(2, 3);
        client.open_channel(30);
        client.start("fixture-token".into()).unwrap();
        emit(json!({"op": 10, "d": {"heartbeat_interval": 41250}}));
        dispatch(
            1,
            "READY",
            json!({
                "session_id": "forum-fixture", "user": {"id": "1"}, "guilds": [{
                    "id": "2", "channels": [
                        {"id": "3", "type": 15}, {"id": "4", "type": 0}, {"id": "9", "type": 15}
                    ], "threads": [
                        {"id": "30", "parent_id": "3", "type": 11,
                         "thread_metadata": {"archived": true}},
                        {"id": "31", "parent_id": "9", "type": 11}
                    ]
                }]
            }),
        );
        dispatch(
            2,
            "THREAD_UPDATE",
            json!({"id": "30", "thread_metadata": {"archived": false}, "message_count": 0}),
        );
        dispatch(
            3,
            "MESSAGE_CREATE",
            json!({"id": "50", "channel_id": "31", "guild_id": "2"}),
        );
        dispatch(
            4,
            "MESSAGE_CREATE",
            json!({"id": "51", "channel_id": "30", "guild_id": "2", "author": {"id": "7"},
                   "content": "reply", "timestamp": "2026-11-09T10:00:00Z"}),
        );
        dispatch(5, "THREAD_DELETE", json!({"id": "30"}));
        dispatch(6, "GUILD_SCHEDULED_EVENT_CREATE", json!({"guild_id": "2"}));

        let changes = until_marker(&client).await;
        assert!(changes.contains(&Change::ChannelsChanged { guild: 2 }));
        assert!(changes.iter().any(|change| matches!(
            change,
            Change::Messages { channel: 30, ops } if ops.iter().any(|op| matches!(
                op, MessageOp::Upsert { message } if message.id == 51
            ))
        )));
        let activities: Vec<_> = changes
            .iter()
            .filter_map(|change| match change {
                Change::ForumPostActivity { activity } => Some(activity),
                _ => None,
            })
            .collect();
        assert_eq!(activities.len(), 3);
        assert!(
            activities.iter().all(|activity| {
                (activity.guild, activity.forum, activity.thread) == (2, 3, 30)
            })
        );
        assert_eq!(activities[0].reply_count, Some(0));
        assert_eq!(activities[0].archived, Some(false));
        assert!(activities[0].may_insert && activities[0].needs_refresh);
        assert_eq!(activities[1].latest_message, Some(51));
        assert!(activities[1].needs_refresh && !activities[1].may_insert);
        assert!(activities[2].removed);

        client.select_member_list(2, 4);
        dispatch(
            7,
            "MESSAGE_CREATE",
            json!({"id": "52", "channel_id": "32", "guild_id": "2"}),
        );
        dispatch(8, "GUILD_SCHEDULED_EVENT_CREATE", json!({"guild_id": "2"}));
        assert!(
            !until_marker(&client)
                .await
                .iter()
                .any(|change| matches!(change, Change::ForumPostActivity { .. }))
        );
        client.clear_member_list();
        dispatch(
            9,
            "THREAD_CREATE",
            json!({"id": "32", "guild_id": "2", "parent_id": "3", "type": 11}),
        );
        dispatch(10, "GUILD_SCHEDULED_EVENT_CREATE", json!({"guild_id": "2"}));
        assert!(
            !until_marker(&client)
                .await
                .iter()
                .any(|change| matches!(change, Change::ForumPostActivity { .. }))
        );
        client.shutdown(false).await;
    }

    #[tokio::test]
    async fn a_fresh_ready_restarts_member_ranges_from_the_top() {
        use serde_json::json;
        let (frames, receiver) = tokio::sync::mpsc::unbounded_channel();
        let (sent, mut outgoing) = tokio::sync::mpsc::unbounded_channel();
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: String::new(),
            },
            Arc::new(Http),
            Arc::new(ControlledTransport(Arc::new(ControlledSocket {
                frames: tokio::sync::Mutex::new(receiver),
                sent: Some(sent),
            }))),
        );
        let emit = |value: serde_json::Value| {
            frames
                .send(WsFrame::Text {
                    text: value.to_string(),
                })
                .unwrap();
        };
        let ready = |sequence| {
            emit(json!({"op": 0, "s": sequence, "t": "READY", "d": {
                "session_id": "ranges", "user": {"id": "1"},
                "guilds": [{"id": "2", "channels": [{"id": "3", "type": 0}]}]
            }}));
        };
        async fn ranges(
            outgoing: &mut tokio::sync::mpsc::UnboundedReceiver<WsFrame>,
        ) -> serde_json::Value {
            tokio::time::timeout(std::time::Duration::from_secs(3), async {
                loop {
                    let Some(WsFrame::Text { text }) = outgoing.recv().await else {
                        panic!("socket closed");
                    };
                    let value: serde_json::Value = serde_json::from_str(&text).unwrap();
                    if value["op"] == 37 {
                        return value["d"]["subscriptions"]["2"]["channels"]["3"].clone();
                    }
                }
            })
            .await
            .expect("no subscription was sent")
        }

        client.select_member_list(2, 3);
        client.start("fixture-token".into()).unwrap();
        emit(json!({"op": 10, "d": {"heartbeat_interval": 41250}}));
        ready(1);
        assert_eq!(ranges(&mut outgoing).await, json!([[0, 99]]));
        emit(
            json!({"op": 0, "s": 2, "t": "GUILD_MEMBER_LIST_UPDATE", "d": {
                "guild_id": "2", "id": "everyone", "groups": [{"id": "online", "count": 300}],
                "ops": [{"op": "SYNC", "range": [0, 0], "items": [{"member": {"user": {"id": "7"}}}]}]
            }}),
        );
        tokio::time::timeout(std::time::Duration::from_secs(3), async {
            while client
                .member_list()
                .is_none_or(|list| list.slots.is_empty())
            {
                client.next_changes().await.unwrap();
            }
        })
        .await
        .expect("the list was not projected");
        client.request_more_members(false);
        assert_eq!(ranges(&mut outgoing).await, json!([[0, 99], [100, 199]]));
        ready(3);
        assert_eq!(ranges(&mut outgoing).await, json!([[0, 99]]));
        client.shutdown(false).await;
    }

    #[test]
    fn narrow_delta_classifies_synthetic_events() {
        use serde_json::json;
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({"private_channels":[{"id":"10","type":1}]}))
            .unwrap();
        assert_eq!(
            account_delta(&account, "PRESENCE_UPDATE", &json!({"user":{"id":"2"}})),
            vec![pc_store::Change::UsersChanged {
                ids: vec![2],
                all: false
            }]
        );
        assert_eq!(
            account_delta(&account, "USER_UPDATE", &json!({"id":"3"})),
            vec![pc_store::Change::UsersChanged {
                ids: vec![3],
                all: false
            }]
        );
        assert_eq!(
            account_delta(&account, "CHANNEL_DELETE", &json!({"id":"10"})),
            vec![
                pc_store::Change::ReadStatesChanged {
                    ids: vec![10],
                    all: false
                },
                pc_store::Change::PrivateChannelsChanged
            ]
        );
        assert!(
            account_delta(
                &account,
                "CHANNEL_UPDATE",
                &json!({"id":"9","guild_id":"7"})
            )
            .is_empty()
        );
        assert!(account_delta(&account, "GUILD_UPDATE", &json!({"id":"7"})).is_empty());
        // A call event names no guild, so the call list is the only thing to re-read.
        for kind in ["CALL_CREATE", "CALL_UPDATE", "CALL_DELETE"] {
            assert_eq!(
                account_delta(&account, kind, &json!({"channel_id":"10"})),
                vec![pc_store::Change::CallsChanged]
            );
        }
        assert_eq!(
            account_delta(
                &account,
                "MESSAGE_CREATE",
                &json!({"channel_id":"10","author":{"id":"2"}})
            )
            .len(),
            2
        );
    }

    #[test]
    fn a_new_message_counts_by_the_rules_of_the_red_badge() {
        use serde_json::json;
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({
                "user":{"id":"1"},
                "relationships":[{"id":"6","type":2,"user":{"id":"6","username":"blocked"}}],
                "private_channels":[{"id":"10","type":1},{"id":"11","type":1}],
                "guilds":[{"id":"7","channels":[{"id":"20","type":0},{"id":"21","type":0}],
                           "members":[{"user":{"id":"1"},"roles":["31"]}]}],
                "user_guild_settings":{"entries":[
                    {"guild_id":null,"channel_overrides":[{"channel_id":"11","muted":true}]},
                    {"guild_id":"7","muted":true,"channel_overrides":[
                        {"channel_id":"21","suppress_everyone":true,"suppress_roles":true}]}]}
            }))
            .unwrap();
        let ping = |mut data: serde_json::Value, is_dm: bool| {
            data["id"] = json!("500");
            if data.get("author").is_none() {
                data["author"] = json!({"id":"2"});
            }
            message_ping(&account, "MESSAGE_CREATE", &data, Some(1), is_dm)
        };
        // Conversations: every message, unless muted or from someone blocked.
        assert_eq!(ping(json!({"channel_id":"10"}), true), Some((10, 500)));
        assert_eq!(ping(json!({"channel_id":"11"}), true), None);
        for author in ["1", "6"] {
            let data = json!({"channel_id":"10","author":{"id":author}});
            assert_eq!(ping(data, true), None);
        }
        // Servers: only pings, which a muted server still counts.
        let guild = |channel: &str, extra: serde_json::Value| {
            let mut data = json!({"channel_id":channel,"guild_id":"7"});
            for (key, value) in extra.as_object().unwrap() {
                data[key] = value.clone();
            }
            ping(data, false).is_some()
        };
        assert!(!guild("20", json!({})));
        assert!(guild("20", json!({"mentions":[{"id":"1"}]})));
        assert!(!guild("20", json!({"mentions":[{"id":"3"}]})));
        assert!(guild("20", json!({"mention_everyone":true})));
        assert!(guild("20", json!({"mention_roles":["31"]})));
        assert!(!guild("20", json!({"mention_roles":["32"]})));
        // Suppressed broadcasts and roles do not count; a personal ping still does.
        assert!(!guild("21", json!({"mention_everyone":true})));
        assert!(!guild("21", json!({"mention_roles":["31"]})));
        assert!(guild("21", json!({"mentions":[{"id":"1"}]})));
    }

    #[test]
    fn own_messages_announce_a_read_state_change() {
        use serde_json::json;
        let account = pc_account::AccountState::default();
        account.apply_ready(json!({"user":{"id":"1"}})).unwrap();
        let announced = |author: &str| {
            account_delta(
                &account,
                "MESSAGE_CREATE",
                &json!({"id":"5","channel_id":"10","guild_id":"7","author":{"id":author}}),
            )
            .contains(&pc_store::Change::ReadStatesChanged {
                ids: vec![10],
                all: false,
            })
        };
        assert!(announced("1"));
        assert!(!announced("2"));
    }

    #[test]
    fn a_conversation_partner_has_one_status_however_the_list_is_read() {
        use serde_json::json;
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({
                "user":{"id":"1"},
                "users":[{"id":"2","username":"away"}],
                "private_channels":[{"id":"10","type":1,"recipient_ids":["2"]}]
            }))
            .unwrap();
        let statuses = || {
            let listed = |snapshot: &pc_account::AccountSnapshot| {
                let channels = project_account(snapshot).private_channels;
                channels[0].recipients[0].status.clone()
            };
            let changed = account.users(&["2".into()]);
            [
                listed(&account.private_channel_snapshot()),
                listed(&account.snapshot()),
                project_user(&changed[0]).unwrap().status,
            ]
        };
        assert_eq!(statuses(), [None, None, None]);
        account
            .apply_dispatch(
                "READY_SUPPLEMENTAL",
                json!({"merged_presences":{"friends":[],"guilds":[]}}),
            )
            .unwrap();
        assert_eq!(statuses(), [(); 3].map(|()| Some("offline".to_owned())));
        account
            .apply_dispatch("PRESENCE_UPDATE", json!({"user":{"id":"2"},"status":"dnd"}))
            .unwrap();
        assert_eq!(statuses(), [(); 3].map(|()| Some("dnd".to_owned())));
    }

    #[test]
    fn narrow_reads_preserve_partial_metadata_and_missing_users() {
        use serde_json::json;
        let account = pc_account::AccountState::default();
        account.apply_ready(json!({"users":[{"id":"2","username":"known"}],"private_channels":[{"id":"10","type":1,"recipient_ids":["2","3"]}]})).unwrap();
        assert_eq!(account.users(&["2".into(), "3".into()]).len(), 1);
        let channels = project_account(&account.private_channel_snapshot()).private_channels;
        assert_eq!(channels.len(), 1);
        assert_eq!(channels[0].recipients.len(), 1);
        account.select_member_list("7", "8");
        let list = project_member_list(&account.member_list_snapshot()).unwrap();
        assert!(list.partial && list.loading && list.slots.is_empty());
    }

    #[test]
    fn member_projection_preserves_sparse_slots_and_presentation() {
        let state = pc_account::AccountState::default();
        state.apply_ready(serde_json::json!({"user":{"id":"1"},"guilds":[{"id":"2","roles":[{"id":"8","name":"Role","color":42}]}]})).unwrap();
        state.select_member_list("2", "3");
        assert!(project_member_list(&state.snapshot()).unwrap().loading);
        state.apply_dispatch("GUILD_MEMBER_LIST_UPDATE", serde_json::json!({"guild_id":"2","id":"x","member_count":10,"ops":[{"op":"SYNC","range":[1,2],"items":[{"group":{"id":"online","count":1}},{"member":{"user":{"id":"4","username":"Name","avatar":"userhash"},"nick":"Nick","avatar":"guildhash","roles":["8"],"presence":{"user":{"id":"4"},"status":"idle"}}}]}]})).unwrap();
        let mut snapshot = state.snapshot();
        snapshot
            .selected_member_list
            .as_mut()
            .unwrap()
            .items
            .insert(5, pc_account::MemberListItem::Member("9".into()));
        let view = project_member_list(&snapshot).unwrap();
        assert!(!view.loading && view.partial);
        assert_eq!(
            view.slots.iter().map(|s| s.index).collect::<Vec<_>>(),
            vec![1, 2, 5]
        );
        if let MemberSlotItem::Member { member } = &view.slots[1].item {
            assert_eq!(member.nick.as_deref(), Some("Nick"));
            assert!(
                member
                    .guild_avatar_url
                    .as_ref()
                    .unwrap()
                    .contains("guildhash")
            );
            assert_eq!(
                member.user.as_ref().unwrap().status.as_deref(),
                Some("idle")
            );
            assert_eq!(member.role_ids, vec![8]);
        } else {
            panic!("expected member");
        }
        if let MemberSlotItem::Member { member } = &view.slots[2].item {
            assert!(member.user.is_none());
        } else {
            panic!("expected member");
        }
        assert_eq!(
            snapshot.guilds["2"].roles.as_ref().unwrap()[0]
                .name
                .as_deref(),
            Some("Role")
        );
    }
    #[test]
    fn account_projection_exports_identity_folders_and_dm_order() {
        let state = pc_account::AccountState::default();
        state.apply_ready(serde_json::json!({"user":{"id":"1","username":"me","avatar":"my_avatar"},"users":[{"id":"2","username":"friend","avatar":"friend_avatar"}],"guilds":[{"id":"3","properties":{"name":"Server","icon":"server_icon"}}],"user_settings":{"guild_folders":[{"id":"90","name":"Folder","guild_ids":["3"]}]},"private_channels":[{"id":"4","type":1,"recipient_ids":["2"],"last_message_id":"10"},{"id":"5","type":1,"recipient_ids":["2"],"last_message_id":"20"}],"merged_presences":{"friends":[{"user_id":"2","status":"idle","activities":[{"type":0,"name":"Game"}]}]}})).unwrap();
        let snapshot = project_account(&state.snapshot());
        assert!(
            snapshot
                .user
                .unwrap()
                .avatar_url
                .unwrap()
                .contains("/avatars/1/my_avatar.webp")
        );
        assert!(
            snapshot.guilds[0]
                .icon_url
                .as_ref()
                .unwrap()
                .contains("/icons/3/server_icon.webp")
        );
        assert_eq!(snapshot.folders[0].guild_ids, vec![3]);
        assert_eq!(snapshot.private_channels[0].id, 5);
        assert_eq!(
            snapshot.private_channels[0].recipients[0].status.as_deref(),
            Some("idle")
        );
        assert_eq!(
            snapshot.private_channels[0].recipients[0].activities,
            vec!["Playing Game"]
        );
    }
    #[test]
    fn account_projection_carries_application_ids() {
        let state = pc_account::AccountState::default();
        state
            .apply_ready(serde_json::json!({"user":{"id":"1"},"application":{"id":"9"}}))
            .unwrap();
        state
            .apply_dispatch(
                "APPLICATION_COMMAND_INDEX_UPDATE",
                serde_json::json!({"application_id":"5"}),
            )
            .unwrap();
        state
            .apply_dispatch(
                "GUILD_APPLICATION_COMMAND_UPDATE",
                serde_json::json!({"guild_id":"3","application_id":"7","id":"8"}),
            )
            .unwrap();
        let snapshot = project_account(&state.snapshot());
        assert_eq!(snapshot.application_ids, vec![5, 7, 9]);
    }
    #[test]
    fn account_projection_carries_the_user_settings() {
        let state = pc_account::AccountState::default();
        state
            .apply_ready(serde_json::json!({
                "user": {"id": "1"},
                "user_settings": {
                    "theme": "light",
                    "locale": "en-GB",
                    "message_display_compact": true,
                    "inline_attachment_media": false,
                    "render_embeds": true,
                    "gif_auto_play": false,
                    "animate_emoji": true,
                    "explicit_content_filter": 2,
                    "friend_source_flags": {"all": true, "mutual_guilds": false, "mutual_friends": true},
                    "default_guilds_restricted": true,
                    "restricted_guilds": ["5", "7"],
                    "filter_requests": false,
                    "unfiltered_guilds": ["9"],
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
                }
            }))
            .unwrap();
        let snapshot = project_account(&state.snapshot());
        assert_eq!(
            snapshot.settings,
            UserSettingsView {
                theme: Some("light".into()),
                locale: Some("en-GB".into()),
                message_display_compact: Some(true),
                inline_attachment_media: Some(false),
                render_embeds: Some(true),
                gif_auto_play: Some(false),
                animate_emoji: Some(true),
                explicit_content_filter: Some(2),
                friend_source_flags: Some(FriendSourceFlagsView {
                    all: true,
                    mutual_guilds: false,
                    mutual_friends: true,
                }),
                default_guilds_restricted: Some(true),
                restricted_guilds: vec![5, 7],
                filter_requests: Some(false),
                unfiltered_guilds: vec![9],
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
            }
        );
    }
    #[test]
    fn activity_projection_carries_every_rich_presence_field() {
        let state = pc_account::AccountState::default();
        state.apply_ready(serde_json::json!({"user":{"id":"1","username":"me"},"users":[{"id":"2","username":"friend"}],"private_channels":[{"id":"4","type":1,"recipient_ids":["2"]}],"merged_presences":{"friends":[{"user_id":"2","status":"online","activities":[{"type":1,"name":"Stream","state":"In game","details":"Ranked","url":"https://twitch.tv/example","emoji":{"name":"wave","id":"9","animated":true},"assets":{"large_image":"big","large_text":"Big","small_image":"small","small_text":"Small"},"timestamps":{"start":1700000000000u64,"end":1700000600000u64},"party":{"id":"p1","size":[2,5]},"buttons":[{"label":"Join","url":"https://example.com/join"}]}]}]}})).unwrap();
        let snapshot = project_account(&state.snapshot());
        let user = &snapshot.private_channels[0].recipients[0];
        assert_eq!(user.activities, vec!["Streaming Stream"]);
        assert_eq!(
            user.activity_views,
            vec![ActivityView {
                text: "Streaming Stream".into(),
                kind: Some(1),
                name: Some("Stream".into()),
                state: Some("In game".into()),
                details: Some("Ranked".into()),
                url: Some("https://twitch.tv/example".into()),
                emoji: Some(ActivityEmojiView {
                    name: "wave".into(),
                    id: Some("9".into()),
                    animated: Some(true),
                }),
                assets: Some(ActivityAssetsView {
                    large_image: Some("big".into()),
                    large_text: Some("Big".into()),
                    small_image: Some("small".into()),
                    small_text: Some("Small".into()),
                }),
                timestamps: Some(ActivityTimestampsView {
                    start: Some(1_700_000_000_000),
                    end: Some(1_700_000_600_000),
                }),
                party: Some(ActivityPartyView {
                    id: Some("p1".into()),
                    current: Some(2),
                    max: Some(5),
                }),
                buttons: vec![ActivityButtonView {
                    label: "Join".into(),
                    url: "https://example.com/join".into(),
                }],
                spotify_track_id: None,
            }]
        );
    }
    #[test]
    fn activity_text_names_every_activity_kind() {
        let activity = |kind: u64, name: &str| pc_account::Activity {
            kind: Some(kind),
            name: Some(name.into()),
            ..Default::default()
        };
        assert_eq!(
            activity_text(&activity(0, "Game")).as_deref(),
            Some("Playing Game")
        );
        assert_eq!(
            activity_text(&activity(1, "Ranked")).as_deref(),
            Some("Streaming Ranked")
        );
        assert_eq!(
            activity_text(&activity(2, "Spotify")).as_deref(),
            Some("Listening to Spotify")
        );
        assert_eq!(
            activity_text(&activity(3, "Video")).as_deref(),
            Some("Watching Video")
        );
        assert_eq!(
            activity_text(&activity(5, "Cup")).as_deref(),
            Some("Competing in Cup")
        );
        // An unknown kind keeps the bare name rather than inventing a verb.
        assert_eq!(activity_text(&activity(9, "Odd")).as_deref(), Some("Odd"));
        // A custom status is its state, not its name.
        let custom = pc_account::Activity {
            kind: Some(4),
            name: Some("Custom Status".into()),
            state: Some("brb".into()),
            ..Default::default()
        };
        assert_eq!(activity_text(&custom).as_deref(), Some("brb"));
        // No name and no state leaves nothing to show.
        assert_eq!(
            activity_text(&pc_account::Activity {
                kind: Some(0),
                ..Default::default()
            }),
            None
        );
        // An empty name is nothing to show either, rather than a bare verb.
        assert_eq!(activity_text(&activity(0, "")), None);
    }
    #[test]
    fn activity_projection_keeps_an_activity_without_rich_presence_fields() {
        let state = pc_account::AccountState::default();
        state.apply_ready(serde_json::json!({"user":{"id":"1","username":"me"},"users":[{"id":"2","username":"friend"}],"private_channels":[{"id":"4","type":1,"recipient_ids":["2"]}],"merged_presences":{"friends":[{"user_id":"2","status":"online","activities":[{"type":0,"name":"Game"}]}]}})).unwrap();
        let snapshot = project_account(&state.snapshot());
        let user = &snapshot.private_channels[0].recipients[0];
        assert_eq!(user.activities, vec!["Playing Game"]);
        assert_eq!(
            user.activity_views,
            vec![ActivityView {
                text: "Playing Game".into(),
                kind: Some(0),
                name: Some("Game".into()),
                state: None,
                details: None,
                url: None,
                emoji: None,
                assets: None,
                timestamps: None,
                party: None,
                buttons: vec![],
                spotify_track_id: None,
            }]
        );
    }
    #[tokio::test]
    async fn client_status() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        assert!(!client.version().is_empty());
        assert_eq!(
            client
                .debug_http_status("https://example.com".into())
                .await
                .unwrap(),
            204
        );
        for url in [
            "http://example.com",
            "file:///tmp/test",
            "https://user:pass@example.com",
            "invalid",
        ] {
            assert!(client.debug_http_status(url.into()).await.is_err());
        }
        client.start("token".into()).unwrap();
        assert!(matches!(
            client.next_changes().await.unwrap().changes[0],
            Change::Connection { .. }
        ));
        client.shutdown(false).await;
        while client.next_changes().await.is_some() {}
    }
    #[test]
    fn voice_states_project_ids_and_flags_per_channel() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        client
            .account
            .apply_ready(serde_json::json!({"guilds":[{"id":"1","voice_states":[
                {"user_id":"30","channel_id":"10","session_id":"s30","mute":true,"deaf":false,
                 "self_mute":false,"self_deaf":true,"suppress":false},
                {"user_id":"4","channel_id":"10"},
                {"user_id":"5","channel_id":"11"}
            ]}]}))
            .unwrap();
        let participants = client.voice_states(1, 10);
        assert_eq!(
            participants.iter().map(|s| s.user_id).collect::<Vec<_>>(),
            vec![30, 4]
        );
        assert_eq!(participants[0].channel_id, Some(10));
        assert_eq!(participants[0].guild_id, Some(1));
        assert_eq!(participants[0].session_id.as_deref(), Some("s30"));
        assert_eq!(participants[0].mute, Some(true));
        assert_eq!(participants[0].deaf, Some(false));
        assert_eq!(participants[0].self_mute, Some(false));
        assert_eq!(participants[0].self_deaf, Some(true));
        assert_eq!(participants[0].suppress, Some(false));
        // An omitted flag stays unknown rather than defaulting to false.
        assert_eq!(participants[1].mute, None);
        assert_eq!(client.voice_states(1, 11).len(), 1);
        assert!(client.voice_states(2, 10).is_empty());
        assert!(client.voice_states(1, 12).is_empty());
    }
    #[test]
    fn channel_streams_project_the_live_screen_shares() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        client
            .account
            .apply_ready(
                serde_json::json!({"guilds":[{"id":"1","channels":[{"id":"10","type":2}]}]}),
            )
            .unwrap();
        assert!(client.channel_streams(10).is_empty());
        client
            .account
            .apply_dispatch(
                "STREAM_CREATE",
                serde_json::json!({"stream_key":"guild:1:10:30","guild_id":"1",
                                   "channel_id":"10","user_id":"30"}),
            )
            .unwrap();
        let streams = client.channel_streams(10);
        assert_eq!(streams.len(), 1);
        assert_eq!(streams[0].stream_key, "guild:1:10:30");
        assert_eq!(streams[0].guild_id, Some(1));
        assert_eq!(streams[0].channel_id, Some(10));
        assert_eq!(streams[0].user_id, Some(30));
        assert!(client.channel_streams(11).is_empty());
        let listing = client.projected_guild_channels(1).unwrap();
        assert_eq!(listing.channels[0].live_streams, streams);
        client
            .account
            .apply_dispatch(
                "STREAM_DELETE",
                serde_json::json!({"stream_key":"guild:1:10:30"}),
            )
            .unwrap();
        assert!(client.channel_streams(10).is_empty());
        let listing = client.projected_guild_channels(1).unwrap();
        assert!(listing.channels[0].live_streams.is_empty());
    }
    #[test]
    fn a_thread_roster_is_projected_from_the_member_list_update() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        client
            .account
            .apply_ready(serde_json::json!({
                "user": {"id": "1"},
                "guilds": [{"id": "1", "channels": [
                    {"id": "10", "type": 0},
                    {"id": "11", "type": 11, "parent_id": "10"}
                ]}]
            }))
            .unwrap();
        assert!(client.thread_roster(11).is_none());
        client
            .account
            .apply_dispatch(
                "THREAD_MEMBER_LIST_UPDATE",
                serde_json::json!({
                    "id": "11",
                    "guild_id": "1",
                    "member_count": 2,
                    "members": [
                        {"user_id": "1", "join_timestamp": "2026-01-01T00:00:00Z", "flags": 1},
                        {"user_id": "2"}
                    ]
                }),
            )
            .unwrap();
        let roster = client.thread_roster(11).unwrap();
        assert_eq!(roster.thread_id, 11);
        assert_eq!(roster.member_count, Some(2));
        assert_eq!(
            roster.members,
            vec![
                ThreadMemberView {
                    user_id: 1,
                    join_timestamp: Some("2026-01-01T00:00:00Z".into()),
                    flags: Some(1),
                    display_name: None,
                },
                ThreadMemberView {
                    user_id: 2,
                    join_timestamp: None,
                    flags: None,
                    display_name: None,
                },
            ]
        );
        assert!(client.thread_roster(10).is_none());
    }
    #[test]
    fn dm_calls_project_the_ringing_list_and_a_guildless_roster() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        client
            .account
            .apply_ready(serde_json::json!({"user":{"id":"1"},"private_channels":[
                {"id":"20","type":1,"recipients":[{"id":"7"}]}
            ]}))
            .unwrap();
        assert!(client.dm_calls().is_empty());
        assert!(client.dm_call(20).is_none());
        client
            .account
            .apply_dispatch(
                "CALL_CREATE",
                serde_json::json!({"channel_id":"20","ringing":["7"],
                                   "voice_states":[{"user_id":"7","channel_id":"20"}]}),
            )
            .unwrap();
        let calls = client.dm_calls();
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].channel_id, 20);
        assert_eq!(calls[0].ringing, [7]);
        assert!(!calls[0].unavailable);
        assert_eq!(client.dm_call(20).unwrap().channel_id, 20);
        // A guild of zero selects the guild-less roster a private call has.
        let roster = client.voice_states(0, 20);
        assert_eq!(roster.len(), 1);
        assert_eq!(roster[0].user_id, 7);
        assert_eq!(roster[0].guild_id, None);
        assert!(client.voice_states(1, 20).is_empty());
        client
            .account
            .apply_dispatch("CALL_DELETE", serde_json::json!({"channel_id":"20"}))
            .unwrap();
        assert!(client.dm_calls().is_empty());
        assert!(client.voice_states(0, 20).is_empty());
    }
    #[test]
    fn voice_states_project_the_speaking_flags() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        client
            .account
            .apply_ready(serde_json::json!({"guilds":[{"id":"1","voice_states":[
                {"user_id":"30","channel_id":"10"},
                {"user_id":"4","channel_id":"10"}
            ]}]}))
            .unwrap();
        let silent = client.voice_states(1, 10);
        assert!(!silent[0].speaking);
        assert!(!silent[0].speaking_soundboard);
        client
            .account
            .apply_dispatch("SPEAKING", serde_json::json!({"speaking":1,"user_id":"30"}))
            .unwrap();
        client
            .account
            .apply_dispatch("SPEAKING", serde_json::json!({"speaking":2,"user_id":"4"}))
            .unwrap();
        let participants = client.voice_states(1, 10);
        assert!(participants[0].speaking);
        assert!(!participants[0].speaking_soundboard);
        assert!(!participants[1].speaking);
        assert!(participants[1].speaking_soundboard);
    }
    #[test]
    fn voice_states_project_the_request_to_speak() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        client
            .account
            .apply_ready(serde_json::json!({"guilds":[{"id":"1","voice_states":[
                {"user_id":"30","channel_id":"10",
                 "request_to_speak_timestamp":"2024-01-02T03:04:05.000Z"},
                {"user_id":"4","channel_id":"10"}
            ]}]}))
            .unwrap();
        let participants = client.voice_states(1, 10);
        assert_eq!(
            participants[0].request_to_speak.as_deref(),
            Some("2024-01-02T03:04:05.000Z")
        );
        // A member who never asked carries no timestamp.
        assert_eq!(participants[1].request_to_speak, None);
        // A moderator clearing the timestamp drops it from the projection.
        client
            .account
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                serde_json::json!({"guild_id":"1","user_id":"30","channel_id":"10",
                                   "request_to_speak_timestamp":null}),
            )
            .unwrap();
        assert_eq!(client.voice_states(1, 10)[0].request_to_speak, None);
    }
    #[test]
    fn voice_states_project_the_camera_and_screen_share_flags() {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        client
            .account
            .apply_ready(serde_json::json!({"guilds":[{"id":"1","voice_states":[
                {"user_id":"30","channel_id":"10","self_video":true,"self_stream":true},
                {"user_id":"4","channel_id":"10","self_video":true},
                {"user_id":"5","channel_id":"10"}
            ]}]}))
            .unwrap();
        let participants = client.voice_states(1, 10);
        assert!(participants[0].self_video);
        assert!(participants[0].self_stream);
        assert!(participants[1].self_video);
        assert!(!participants[1].self_stream);
        // A member with neither flag carries both as false.
        assert!(!participants[2].self_video);
        assert!(!participants[2].self_stream);
        // A partial update that omits the flags leaves them alone.
        client
            .account
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                serde_json::json!({"guild_id":"1","user_id":"30","channel_id":"10","mute":true}),
            )
            .unwrap();
        let participants = client.voice_states(1, 10);
        assert!(participants[0].self_video);
        assert!(participants[0].self_stream);
        // An explicit false clears them.
        client
            .account
            .apply_dispatch(
                "VOICE_STATE_UPDATE",
                serde_json::json!({"guild_id":"1","user_id":"30","channel_id":"10",
                                   "self_video":false,"self_stream":false}),
            )
            .unwrap();
        let participants = client.voice_states(1, 10);
        assert!(!participants[0].self_video);
        assert!(!participants[0].self_stream);
    }
    #[test]
    fn member_view_carries_server_mute_and_deafen() {
        let state = pc_account::AccountState::default();
        state
            .apply_ready(serde_json::json!({"guilds":[{"id":"1","members":[
                {"user":{"id":"2"},"mute":true,"deaf":false},
                {"user":{"id":"3"}}
            ]}]}))
            .unwrap();
        let snapshot = state.snapshot();
        let muted = project_member(&snapshot, 1, "2").unwrap();
        assert_eq!(muted.mute, Some(true));
        assert_eq!(muted.deaf, Some(false));
        let plain = project_member(&snapshot, 1, "3").unwrap();
        assert_eq!(plain.mute, None);
        assert_eq!(plain.deaf, None);
    }

    struct PinHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
        fail: bool,
    }
    #[async_trait::async_trait]
    impl HttpTransport for PinHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            if self.fail {
                return Err(TransportError::Timeout);
            }
            Ok(HttpResponse {
                status: 204,
                headers: vec![],
                body: vec![],
            })
        }
    }
    fn pin_client(http: Arc<PinHttp>) -> Arc<PaneClient> {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http,
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
    }
    #[tokio::test]
    async fn pin_and_unpin_use_the_pin_route_and_reject_zero_ids() {
        let http = Arc::new(PinHttp {
            requests: std::sync::Mutex::new(vec![]),
            fail: false,
        });
        let client = pin_client(http.clone());
        client.pin_message(10, 20).await.unwrap();
        client.unpin_message(10, 20).await.unwrap();
        assert!(matches!(
            client.pin_message(0, 20).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.unpin_message(10, 0).await,
            Err(CoreError::InvalidState { .. })
        ));
        {
            let requests = http.requests.lock_recover();
            assert_eq!(requests.len(), 2, "rejected ids never reach the transport");
            assert_eq!(requests[0].method, "PUT");
            assert_eq!(
                requests[0].url,
                "https://discord.com/api/v9/channels/10/pins/20"
            );
            assert!(requests[0].body.is_none(), "pinning sends no body");
            assert_eq!(requests[1].method, "DELETE");
            assert_eq!(
                requests[1].url,
                "https://discord.com/api/v9/channels/10/pins/20"
            );
            assert!(requests[1].body.is_none(), "unpinning sends no body");
        }
        let offline = pin_client(Arc::new(PinHttp {
            requests: std::sync::Mutex::new(vec![]),
            fail: true,
        }));
        assert!(matches!(
            offline.pin_message(10, 20).await,
            Err(CoreError::Network { message }) if message == "Request could not be completed"
        ));
        assert!(matches!(
            offline.unpin_message(10, 20).await,
            Err(CoreError::Network { .. })
        ));
    }

    struct AnnouncementHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for AnnouncementHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.method == "DELETE" {
                String::new()
            } else if request.method == "GET" && request.url.ends_with("/followers") {
                r#"[{"id":"40","channel_id":"11","guild_id":"5","name":"news"},{"id":"41"}]"#
                    .to_string()
            } else if request.url.ends_with("/followers") {
                r#"{"channel_id":"10","webhook_id":"40"}"#.to_string()
            } else {
                r#"{"id":"30","channel_id":"10","author":{"id":"2","username":"news"},"content":"news","timestamp":"2026-01-01T00:00:00Z","flags":1}"#.to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn announcement_client() -> (Arc<PaneClient>, Arc<AnnouncementHttp>) {
        let http = Arc::new(AnnouncementHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    #[tokio::test]
    async fn followers_are_listed_and_a_follow_can_be_undone() {
        let (client, http) = announcement_client();
        let followers = client.channel_followers(10).await.unwrap();
        assert_eq!(followers.len(), 2);
        assert_eq!(
            followers[0],
            ChannelFollowerView {
                webhook_id: 40,
                channel_id: 11,
                guild_id: 5,
                name: Some("news".into())
            }
        );
        // A follower that omits its target channel and guild reports 0 rather than a guess.
        assert_eq!(
            followers[1],
            ChannelFollowerView {
                webhook_id: 41,
                channel_id: 0,
                guild_id: 0,
                name: None
            }
        );
        client.unfollow_channel(10, 40).await.unwrap();
        {
            let requests = http.requests.lock_recover();
            assert_eq!(requests.len(), 2);
            assert_eq!(requests[0].method, "GET");
            assert_eq!(
                requests[0].url,
                "https://discord.com/api/v9/channels/10/followers"
            );
            assert!(requests[0].body.is_none());
            assert_eq!(requests[1].method, "DELETE");
            assert_eq!(
                requests[1].url,
                "https://discord.com/api/v9/channels/10/followers/40"
            );
            assert!(requests[1].body.is_none());
        }
        assert!(matches!(
            client.channel_followers(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.unfollow_channel(10, 0).await,
            Err(CoreError::InvalidState { .. })
        ));
    }
    #[tokio::test]
    async fn crosspost_and_follow_use_expected_routes_and_project_views() {
        let (client, http) = announcement_client();
        let crossposted = client.crosspost_message(10, 30).await.unwrap();
        assert_eq!(crossposted.id, 30);
        assert_eq!(crossposted.channel_id, 10);
        assert_eq!(crossposted.content, "news");
        assert_eq!(crossposted.flags, 1);
        let followed = client.follow_announcement_channel(10, 11).await.unwrap();
        assert_eq!(
            followed,
            FollowedChannelView {
                channel_id: 10,
                webhook_id: 40
            }
        );
        {
            let requests = http.requests.lock_recover();
            assert_eq!(requests.len(), 2);
            assert_eq!(requests[0].method, "POST");
            assert_eq!(
                requests[0].url,
                "https://discord.com/api/v9/channels/10/messages/30/crosspost"
            );
            assert!(requests[0].body.is_none(), "crossposting sends no body");
            assert_eq!(requests[1].method, "POST");
            assert_eq!(
                requests[1].url,
                "https://discord.com/api/v9/channels/10/followers"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                    .unwrap(),
                serde_json::json!({"webhook_channel_id":"11"})
            );
        }
        assert!(matches!(
            client.crosspost_message(0, 30).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.crosspost_message(10, 0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.follow_announcement_channel(0, 11).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.follow_announcement_channel(10, 0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.follow_announcement_channel(10, 10).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert_eq!(
            http.requests.lock_recover().len(),
            2,
            "rejected ids never reach the transport"
        );
    }

    const AUTOMOD_RULE: &str = r#"{"id":"7","guild_id":"5","name":"No spam","creator_id":"1","event_type":1,"trigger_type":1,"trigger_metadata":{"keyword_filter":["bad"],"regex_patterns":["^bad$"],"presets":[1],"allow_list":["ok"],"mention_total_limit":3},"actions":[{"type":1,"metadata":{"channel_id":"9","custom_message":"blocked"}},{"type":3,"metadata":{"duration_seconds":60}}],"enabled":true,"exempt_roles":["8"],"exempt_channels":["9"]}"#;
    struct AutoModHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for AutoModHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = match request.method.as_str() {
                "GET" => format!("[{AUTOMOD_RULE}]"),
                "DELETE" => "{}".to_string(),
                _ => AUTOMOD_RULE.to_string(),
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn automod_client() -> (Arc<PaneClient>, Arc<AutoModHttp>) {
        let http = Arc::new(AutoModHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    #[tokio::test]
    async fn automod_rules_project_the_list_response() {
        let (client, http) = automod_client();
        let rules = client.automod_rules(5).await.unwrap();
        assert_eq!(rules.len(), 1);
        let rule = &rules[0];
        assert_eq!(rule.id, 7);
        assert_eq!(rule.guild_id, Some(5));
        assert_eq!(rule.name, "No spam");
        assert_eq!(rule.creator_id, Some(1));
        assert_eq!((rule.event_type, rule.trigger_type), (1, 1));
        assert_eq!(
            rule.trigger_metadata,
            AutoModTriggerMetadataView {
                keyword_filter: vec!["bad".into()],
                regex_patterns: vec!["^bad$".into()],
                presets: vec![1],
                allow_list: vec!["ok".into()],
                mention_total_limit: Some(3),
            }
        );
        assert_eq!(
            rule.actions,
            vec![
                AutoModActionView {
                    kind: 1,
                    metadata: Some(AutoModActionMetadataView {
                        channel_id: Some(9),
                        duration_seconds: None,
                        custom_message: Some("blocked".into()),
                    }),
                },
                AutoModActionView {
                    kind: 3,
                    metadata: Some(AutoModActionMetadataView {
                        channel_id: None,
                        duration_seconds: Some(60),
                        custom_message: None,
                    }),
                },
            ]
        );
        assert!(rule.enabled);
        assert_eq!(rule.exempt_roles, vec![8]);
        assert_eq!(rule.exempt_channels, vec![9]);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/auto-moderation/rules"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn create_automod_rule_sends_the_body_and_projects_the_response() {
        let (client, http) = automod_client();
        let rule = client
            .create_automod_rule(
                5,
                "No spam".into(),
                1,
                1,
                vec!["bad".into()],
                vec!["^bad$".into()],
                vec![1],
                vec!["ok".into()],
                Some(3),
                true,
                Some(9),
                Some(60),
                vec![8],
                vec![9],
                true,
            )
            .await
            .unwrap();
        assert_eq!(rule.id, 7);
        assert_eq!(rule.guild_id, Some(5));
        assert_eq!(rule.name, "No spam");
        assert_eq!(rule.creator_id, Some(1));
        assert_eq!((rule.event_type, rule.trigger_type), (1, 1));
        assert_eq!(
            rule.trigger_metadata,
            AutoModTriggerMetadataView {
                keyword_filter: vec!["bad".into()],
                regex_patterns: vec!["^bad$".into()],
                presets: vec![1],
                allow_list: vec!["ok".into()],
                mention_total_limit: Some(3),
            }
        );
        assert_eq!(
            rule.actions,
            vec![
                AutoModActionView {
                    kind: 1,
                    metadata: Some(AutoModActionMetadataView {
                        channel_id: Some(9),
                        duration_seconds: None,
                        custom_message: Some("blocked".into()),
                    }),
                },
                AutoModActionView {
                    kind: 3,
                    metadata: Some(AutoModActionMetadataView {
                        channel_id: None,
                        duration_seconds: Some(60),
                        custom_message: None,
                    }),
                },
            ]
        );
        assert!(rule.enabled);
        assert_eq!(rule.exempt_roles, vec![8]);
        assert_eq!(rule.exempt_channels, vec![9]);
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
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "POST");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/auto-moderation/rules"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "name":"No spam",
                "event_type":1,
                "trigger_type":1,
                "trigger_metadata":{
                    "keyword_filter":["bad"],
                    "regex_patterns":["^bad$"],
                    "presets":[1],
                    "allow_list":["ok"],
                    "mention_total_limit":3
                },
                "actions":[
                    {"type":1},
                    {"type":2,"metadata":{"channel_id":"9"}},
                    {"type":3,"metadata":{"duration_seconds":60}}
                ],
                "enabled":true,
                "exempt_roles":["8"],
                "exempt_channels":["9"]
            })
        );
    }
    #[tokio::test]
    async fn modify_automod_rule_projects_the_response() {
        let (client, http) = automod_client();
        let rule = client
            .modify_automod_rule(5, 7, Some(false), Some("Staff".into()))
            .await
            .unwrap();
        assert_eq!(rule.id, 7);
        assert_eq!(rule.name, "No spam");
        assert!(rule.enabled);
        assert!(matches!(
            client.modify_automod_rule(5, 7, None, None).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "PATCH");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/auto-moderation/rules/7"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"enabled":false,"name":"Staff"})
        );
    }
    #[tokio::test]
    async fn delete_automod_rule_uses_the_expected_route() {
        let (client, http) = automod_client();
        client.delete_automod_rule(5, 7).await.unwrap();
        assert!(matches!(
            client.delete_automod_rule(5, 0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "DELETE");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/auto-moderation/rules/7"
        );
        assert_eq!(requests[0].body, None);
    }

    const ACTIVE_SESSION: &str = r#"{"id":"abc123","client_info":{"client":"Discord Client","os":"macOS","platform":"desktop","location":"Amsterdam, Netherlands"}}"#;
    const AUTHORIZED_APP: &str = r#"{"id":"42","name":"PaneCord Test","icon":"hash","description":"A test app","scopes":["identify","guilds"],"bot":{"id":"43","username":"tester"}}"#;
    struct SessionsHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for SessionsHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = match request.url.as_str() {
                url if url.ends_with("/users/@me/sessions") => format!("[{ACTIVE_SESSION}]"),
                url if url.ends_with("/oauth2/tokens") => format!("[{AUTHORIZED_APP}]"),
                _ => "{}".to_string(),
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn sessions_client() -> (Arc<PaneClient>, Arc<SessionsHttp>) {
        let http = Arc::new(SessionsHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    #[tokio::test]
    async fn active_sessions_project_the_list_response() {
        let (client, http) = sessions_client();
        let sessions = client.active_sessions().await.unwrap();
        assert_eq!(sessions.len(), 1);
        assert_eq!(sessions[0].id, "abc123");
        assert_eq!(
            sessions[0].client_info,
            Some(SessionClientInfoView {
                client: "Discord Client".into(),
                os: "macOS".into(),
                platform: "desktop".into(),
                location: "Amsterdam, Netherlands".into(),
            })
        );
        assert!(!sessions[0].current);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/users/@me/sessions"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn revoke_session_uses_the_expected_route() {
        let (client, http) = sessions_client();
        client.revoke_session("abc123".into()).await.unwrap();
        assert!(matches!(
            client.revoke_session(String::new()).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "DELETE");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/users/@me/sessions/abc123"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn authorized_applications_project_the_list_response() {
        let (client, http) = sessions_client();
        let apps = client.authorized_applications().await.unwrap();
        assert_eq!(apps.len(), 1);
        assert_eq!(
            apps[0],
            AuthorizedApplicationView {
                id: 42,
                name: "PaneCord Test".into(),
                icon: Some("hash".into()),
                description: "A test app".into(),
                scopes: vec!["identify".into(), "guilds".into()],
                is_bot: true,
            }
        );
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(requests[0].url, "https://discord.com/api/v9/oauth2/tokens");
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn revoke_authorized_application_uses_the_expected_route() {
        let (client, http) = sessions_client();
        client.revoke_authorized_application(42).await.unwrap();
        assert!(matches!(
            client.revoke_authorized_application(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "DELETE");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/oauth2/tokens/42"
        );
        assert_eq!(requests[0].body, None);
    }

    const EMBEDDED_APP: &str = r#"{"id":"42","name":"Watch Together","icon":"hash","description":"Watch videos together","summary":"","bot_public":true}"#;
    const ACTIVITY_INVITE: &str = r#"{"code":"activity-code","type":2,"target_type":2,"target_application":{"id":"42","name":"Watch Together"}}"#;
    struct ActivityHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for ActivityHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = match request.url.as_str() {
                url if url.ends_with("/activities/shelf") => {
                    format!(r#"{{"applications":[{EMBEDDED_APP}]}}"#)
                }
                url if url.ends_with("/channels/10/invites") => ACTIVITY_INVITE.to_string(),
                _ => "{}".to_string(),
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn activity_client() -> (Arc<PaneClient>, Arc<ActivityHttp>) {
        let http = Arc::new(ActivityHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    #[tokio::test]
    async fn activities_project_the_shelf_and_the_created_invite() {
        let (client, http) = activity_client();
        let apps = client.embedded_applications(None).await.unwrap();
        assert_eq!(
            apps,
            vec![EmbeddedApplicationView {
                id: 42,
                name: "Watch Together".into(),
                icon: Some("hash".into()),
                description: "Watch videos together".into(),
                summary: "".into(),
                bot_public: true,
            }]
        );
        let invite = client
            .create_activity_invite(10, 42, 3600, 5)
            .await
            .unwrap();
        assert_eq!(
            invite,
            ActivityInviteView {
                code: "activity-code".into(),
                application_id: Some(42),
            }
        );
        assert!(matches!(
            client.create_activity_invite(0, 42, 3600, 5).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.create_activity_invite(10, 42, 604_801, 5).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            2,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/activities/shelf"
        );
        assert_eq!(requests[0].body, None);
        assert_eq!(requests[1].method, "POST");
        assert_eq!(
            requests[1].url,
            "https://discord.com/api/v9/channels/10/invites"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "max_age":3600,
                "max_uses":5,
                "target_type":2,
                "target_application_id":"42"
            })
        );
    }

    const SCHEDULED_EVENT: &str = r#"{"id":"7","guild_id":"5","channel_id":"3","creator_id":"1","name":"Launch","description":"Bring snacks","scheduled_start_time":"2026-05-01T18:00:00Z","scheduled_end_time":"2026-05-01T20:00:00Z","privacy_level":2,"status":1,"entity_type":2,"user_count":4,"image":"abc"}"#;
    const SCHEDULED_EVENT_USER: &str =
        r#"{"id":"9","username":"ali","global_name":"Ali","avatar":"abc","bot":false}"#;
    struct ScheduledEventHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for ScheduledEventHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.url.ends_with("/users?limit=100&with_member=false") {
                format!("[{SCHEDULED_EVENT_USER}]")
            } else if request.method == "GET" {
                format!("[{SCHEDULED_EVENT}]")
            } else if request.method == "DELETE" {
                "{}".to_string()
            } else {
                SCHEDULED_EVENT.to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn scheduled_event_client() -> (Arc<PaneClient>, Arc<ScheduledEventHttp>) {
        let http = Arc::new(ScheduledEventHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    fn expected_scheduled_event() -> ScheduledEventView {
        ScheduledEventView {
            id: 7,
            guild_id: Some(5),
            channel_id: Some(3),
            creator_id: Some(1),
            name: "Launch".into(),
            description: Some("Bring snacks".into()),
            scheduled_start_time: Some("2026-05-01T18:00:00Z".into()),
            scheduled_end_time: Some("2026-05-01T20:00:00Z".into()),
            privacy_level: 2,
            status: 1,
            entity_type: 2,
            entity_metadata: None,
            user_count: Some(4),
            image: Some("abc".into()),
            recurrence_rule: None,
            exceptions: vec![],
        }
    }
    #[tokio::test]
    async fn guild_scheduled_events_project_the_list_response() {
        let (client, http) = scheduled_event_client();
        let events = client.guild_scheduled_events(5).await.unwrap();
        assert_eq!(events, vec![expected_scheduled_event()]);
        assert!(matches!(
            client.guild_scheduled_events(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/scheduled-events"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn create_guild_scheduled_event_projects_the_response() {
        let (client, http) = scheduled_event_client();
        let event = client
            .create_guild_scheduled_event(
                5,
                "Launch".into(),
                Some("Bring snacks".into()),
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
        assert_eq!(event, expected_scheduled_event());
        assert!(matches!(
            client
                .create_guild_scheduled_event(
                    5,
                    "Launch".into(),
                    None,
                    "2026-05-01T18:00:00Z".into(),
                    None,
                    3,
                    Some(3),
                    Some("The park".into()),
                    None,
                    None,
                )
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "POST");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/scheduled-events"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "name":"Launch",
                "description":"Bring snacks",
                "scheduled_start_time":"2026-05-01T18:00:00Z",
                "scheduled_end_time":"2026-05-01T20:00:00Z",
                "privacy_level":2,
                "entity_type":2,
                "channel_id":"3"
            })
        );
    }
    #[tokio::test]
    async fn a_scheduled_event_cover_image_reaches_the_wire() {
        let (client, http) = scheduled_event_client();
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
                Some("data:image/png;base64,AAAA".into()),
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
        let requests = http.requests.lock_recover();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap()["image"],
            serde_json::json!("data:image/png;base64,AAAA")
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({ "image": null })
        );
    }
    #[tokio::test]
    async fn modify_guild_scheduled_event_projects_the_response() {
        let (client, http) = scheduled_event_client();
        let event = client
            .modify_guild_scheduled_event(
                5,
                7,
                Some("Launch".into()),
                None,
                None,
                None,
                Some(2),
                None,
                None,
                None,
                false,
                None,
            )
            .await
            .unwrap();
        assert_eq!(event, expected_scheduled_event());
        assert!(matches!(
            client
                .modify_guild_scheduled_event(
                    5, 7, None, None, None, None, None, None, None, None, false, None,
                )
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "PATCH");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"name":"Launch","status":2})
        );
    }
    #[tokio::test]
    async fn delete_guild_scheduled_event_uses_the_expected_route() {
        let (client, http) = scheduled_event_client();
        client.delete_guild_scheduled_event(5, 7).await.unwrap();
        assert!(matches!(
            client.delete_guild_scheduled_event(5, 0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "DELETE");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn guild_scheduled_event_users_project_the_list_response() {
        let (client, http) = scheduled_event_client();
        let users = client.guild_scheduled_event_users(5, 7).await.unwrap();
        assert_eq!(users.len(), 1);
        let user = &users[0];
        assert_eq!(user.id, 9);
        assert_eq!(user.username, "ali");
        assert_eq!(user.display_name, "Ali");
        assert!(!user.bot);
        assert_eq!(
            user.avatar_url.as_deref(),
            Some("https://cdn.discordapp.com/avatars/9/abc.webp?size=128")
        );
        assert_eq!(user.status, None);
        assert!(user.activities.is_empty());
        assert!(matches!(
            client.guild_scheduled_event_users(5, 0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7/users?limit=100&with_member=false"
        );
        assert_eq!(requests[0].body, None);
    }

    const WELCOME_SCREEN: &str = r#"{"guild_id":"5","description":"Start here","welcome_channels":[{"channel_id":"3","description":"Read the rules","emoji_id":"4","emoji_name":"wave"},{"channel_id":"6","description":"Say hi"}]}"#;
    struct WelcomeScreenHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for WelcomeScreenHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: WELCOME_SCREEN.as_bytes().to_vec(),
            })
        }
    }
    fn welcome_screen_client() -> (Arc<PaneClient>, Arc<WelcomeScreenHttp>) {
        let http = Arc::new(WelcomeScreenHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    fn expected_welcome_screen() -> WelcomeScreenView {
        WelcomeScreenView {
            guild_id: Some(5),
            description: Some("Start here".into()),
            welcome_channels: vec![
                WelcomeChannelView {
                    channel_id: 3,
                    description: "Read the rules".into(),
                    emoji_id: Some(4),
                    emoji_name: Some("wave".into()),
                },
                WelcomeChannelView {
                    channel_id: 6,
                    description: "Say hi".into(),
                    emoji_id: None,
                    emoji_name: None,
                },
            ],
        }
    }
    #[tokio::test]
    async fn guild_welcome_screen_projects_the_response() {
        let (client, http) = welcome_screen_client();
        let screen = client.guild_welcome_screen(5).await.unwrap();
        assert_eq!(screen, expected_welcome_screen());
        assert!(matches!(
            client.guild_welcome_screen(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/welcome-screen"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn modify_guild_welcome_screen_projects_the_response() {
        let (client, http) = welcome_screen_client();
        let screen = client
            .modify_guild_welcome_screen(
                5,
                Some("Start here".into()),
                vec![
                    WelcomeChannelView {
                        channel_id: 3,
                        description: "Read the rules".into(),
                        emoji_id: Some(4),
                        emoji_name: Some("wave".into()),
                    },
                    WelcomeChannelView {
                        channel_id: 6,
                        description: "Say hi".into(),
                        emoji_id: None,
                        emoji_name: None,
                    },
                ],
                true,
            )
            .await
            .unwrap();
        assert_eq!(screen, expected_welcome_screen());
        assert!(matches!(
            client
                .modify_guild_welcome_screen(0, None, vec![], false)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "PATCH");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/welcome-screen"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "description":"Start here",
                "welcome_channels":[
                    {"channel_id":"3","description":"Read the rules","emoji_id":"4","emoji_name":"wave"},
                    {"channel_id":"6","description":"Say hi"}
                ],
                "enabled":true
            })
        );
    }
    const AUDIT_LOG_PAGE: &str = r#"{"audit_log_entries":[{"id":"900","action_type":20,"user_id":"2","target_id":"7","reason":"spam","changes":[{"key":"name","old_value":"old","new_value":"new"},{"key":"color","old_value":0,"new_value":16711680},{"key":"hoist","old_value":false,"new_value":true},{"key":"permissions","old_value":["8","16"],"new_value":[]},{"key":"topic","old_value":null,"new_value":"hello"}],"options":{"channel_id":"3","count":"5"}}],"users":[]}"#;
    struct AuditLogHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for AuditLogHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: AUDIT_LOG_PAGE.as_bytes().to_vec(),
            })
        }
    }
    fn audit_log_client() -> (Arc<PaneClient>, Arc<AuditLogHttp>) {
        let http = Arc::new(AuditLogHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    struct MemberSearchHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for MemberSearchHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: br#"{"guild_id":"5","members":[{"member":{"roles":["5"],"joined_at":"2026-05-01T18:00:00.000000+00:00","user":{"id":"7","username":"maya","global_name":"Maya"}}}],"page_result_count":1,"total_result_count":42}"#
                    .to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn member_search_reaches_the_wire_and_projects_the_page() {
        let http = Arc::new(MemberSearchHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let page = client
            .member_search(
                5,
                MemberSearchRequest {
                    query: "maya".into(),
                    role_ids: vec![5],
                    joined_after_ms: None,
                    sort: 1,
                    after_user_id: None,
                    after_joined_at_ms: None,
                },
            )
            .await
            .unwrap();
        assert_eq!(page.total, 42);
        assert_eq!(page.members.len(), 1);
        let user = page.members[0].user.as_ref().unwrap();
        assert_eq!(user.id, 7);
        assert_eq!(user.username, "maya");
        assert_eq!(page.next_user_id, None, "a short page has no cursor");
        let requests = http.requests.lock_recover();
        assert_eq!(requests[0].method, "POST");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/members-search"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "limit": 100,
                "sort": 1,
                "or_query": {"usernames": {"or_query": ["maya"]}},
                "and_query": {"role_ids": {"and_query": ["5"]}}
            })
        );
    }
    #[test]
    fn a_lone_cursor_half_is_dropped_rather_than_guessed() {
        let only_user = pc_http::MemberSearchQuery::from(MemberSearchRequest {
            after_user_id: Some(9),
            after_joined_at_ms: None,
            ..MemberSearchRequest::default()
        });
        assert_eq!(only_user.after, None);
        let both = pc_http::MemberSearchQuery::from(MemberSearchRequest {
            after_user_id: Some(9),
            after_joined_at_ms: Some(1_600),
            ..MemberSearchRequest::default()
        });
        assert_eq!(
            both.after,
            Some(pc_http::MemberSearchCursor {
                user_id: 9,
                joined_at_ms: 1_600
            })
        );
    }
    struct IntegrationDeleteHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for IntegrationDeleteHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 204,
                headers: vec![],
                body: vec![],
            })
        }
    }
    #[tokio::test]
    async fn deleting_an_integration_reaches_the_wire_through_the_bridge() {
        let http = Arc::new(IntegrationDeleteHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client.delete_guild_integration(5, 7).await.unwrap();
        let requests = http.requests.lock_recover();
        assert_eq!(requests[0].method, "DELETE");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/integrations/7"
        );
    }
    struct BulkAckHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for BulkAckHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: b"{}".to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn bulk_acknowledge_reaches_the_wire_through_the_bridge() {
        let http = Arc::new(BulkAckHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let acked = client
            .acknowledge_bulk(vec![
                ReadStateInput {
                    channel_id: 10,
                    message_id: 100,
                },
                ReadStateInput {
                    channel_id: 11,
                    message_id: 101,
                },
            ])
            .await
            .unwrap();
        assert_eq!(acked, 2);
        let markers: Vec<_> = client
            .channel_read_states(vec![10, 11])
            .unwrap()
            .iter()
            .map(|state| state.last_message_id)
            .collect();
        assert_eq!(markers, [Some(100), Some(101)]);
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/read-states/ack-bulk"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"read_states": [
                {"channel_id": "10", "message_id": "100", "read_state_type": 0},
                {"channel_id": "11", "message_id": "101", "read_state_type": 0}
            ]})
        );
    }
    struct RoleCountHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for RoleCountHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: br#"{"4":7,"9":2,"nope":3}"#.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn role_member_counts_reach_the_wire_and_project_as_a_list() {
        let http = Arc::new(RoleCountHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let counts = client.guild_role_member_counts(5).await.unwrap();
        assert_eq!(
            counts,
            vec![
                RoleMemberCountView {
                    role_id: 4,
                    count: 7
                },
                RoleMemberCountView {
                    role_id: 9,
                    count: 2
                },
            ]
        );
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/roles/member-counts"
        );
    }
    #[test]
    fn a_discord_link_projects_every_kind() {
        let channel = parse_discord_link("https://discord.com/channels/5/7/9".into()).unwrap();
        assert_eq!(channel.kind, DiscordLinkKind::Channel);
        assert_eq!(channel.guild, Some(5));
        assert_eq!(channel.channel, Some(7));
        assert_eq!(channel.message, Some(9));
        assert_eq!(channel.user, None);
        assert_eq!(channel.invite, None);

        let dm = parse_discord_link("discord://-/channels/@me/7".into()).unwrap();
        assert_eq!(dm.kind, DiscordLinkKind::DirectMessage);
        assert_eq!(dm.guild, None);
        assert_eq!(dm.channel, Some(7));
        assert_eq!(dm.message, None);

        let user = parse_discord_link("https://discord.com/users/5".into()).unwrap();
        assert_eq!(user.kind, DiscordLinkKind::User);
        assert_eq!(user.user, Some(5));
        assert_eq!(user.channel, None);

        let guild = parse_discord_link("https://discord.com/channels/5".into()).unwrap();
        assert_eq!(guild.kind, DiscordLinkKind::Guild);
        assert_eq!(guild.guild, Some(5));
        assert_eq!(guild.channel, None);

        let invite = parse_discord_link("https://discord.gg/abc".into()).unwrap();
        assert_eq!(invite.kind, DiscordLinkKind::Invite);
        assert_eq!(invite.invite.as_deref(), Some("abc"));
        assert_eq!(invite.guild, None);

        assert_eq!(
            parse_discord_link("https://example.com/channels/5/7".into()),
            None
        );
        assert_eq!(parse_discord_link(String::new()), None);
    }
    #[test]
    fn the_client_identity_is_the_machines_own() {
        let identity = client_identity();
        assert_eq!(identity.browser, pc_identity::BROWSER);
        assert_eq!(identity.client_version, pc_identity::desktop_version());
        assert!(!identity.os.is_empty());
        assert!(!identity.os_arch.is_empty());
        assert_eq!(
            identity.system_locale.len(),
            5,
            "{}",
            identity.system_locale
        );
        assert_eq!(identity.launch_id.len(), 36, "{}", identity.launch_id);
        // One launch, one id: the About pane and the Gateway must agree.
        assert_eq!(client_identity().launch_id, identity.launch_id);
    }
    #[tokio::test]
    async fn audit_log_filters_reach_the_wire_through_the_bridge() {
        let (client, http) = audit_log_client();
        client
            .guild_audit_log(
                5,
                25,
                AuditLogFilterView {
                    user_id: Some(2),
                    action_type: Some(72),
                    before: Some(900),
                    after: Some(800),
                },
            )
            .await
            .unwrap();
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/audit-logs?limit=25&user_id=2&action_type=72&before=900&after=800"
        );
    }
    #[tokio::test]
    async fn guild_audit_log_projects_changes_and_options_as_text() {
        let (client, http) = audit_log_client();
        let page = client
            .guild_audit_log(5, 50, AuditLogFilterView::default())
            .await
            .unwrap();
        assert_eq!(page.entries.len(), 1);
        let entry = &page.entries[0];
        assert_eq!(entry.id, 900);
        assert_eq!(entry.action_type, 20);
        assert_eq!(entry.user_id, Some(2));
        assert_eq!(entry.target_id.as_deref(), Some("7"));
        assert_eq!(entry.reason.as_deref(), Some("spam"));
        assert_eq!(
            entry.changes,
            vec![
                AuditLogChangeView {
                    key: "name".into(),
                    old_value: Some("old".into()),
                    new_value: Some("new".into()),
                },
                AuditLogChangeView {
                    key: "color".into(),
                    old_value: Some("0".into()),
                    new_value: Some("16711680".into()),
                },
                AuditLogChangeView {
                    key: "hoist".into(),
                    old_value: Some("false".into()),
                    new_value: Some("true".into()),
                },
                AuditLogChangeView {
                    key: "permissions".into(),
                    old_value: Some("[\"8\",\"16\"]".into()),
                    new_value: Some("[]".into()),
                },
                AuditLogChangeView {
                    key: "topic".into(),
                    old_value: None,
                    new_value: Some("hello".into()),
                },
            ]
        );
        assert_eq!(
            entry.options.as_deref(),
            Some("{\"channel_id\":\"3\",\"count\":\"5\"}")
        );
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/audit-logs?limit=50"
        );
        assert_eq!(requests[0].body, None);
    }

    const STAGE_INSTANCE: &str = r#"{"id":"7","guild_id":"5","channel_id":"3","topic":"Launch party","privacy_level":2,"discoverable_disabled":true,"guild_scheduled_event_id":"9"}"#;
    struct StageInstanceHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for StageInstanceHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            // Channel 4 stands in for a stage channel with no live instance.
            let (status, body) = if request.url.ends_with("/stage-instances/4") {
                (
                    404,
                    r#"{"code":10067,"message":"Unknown Stage Instance"}"#.to_string(),
                )
            } else if request.method == "DELETE" {
                (204, "{}".to_string())
            } else {
                (200, STAGE_INSTANCE.to_string())
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn stage_instance_client() -> (Arc<PaneClient>, Arc<StageInstanceHttp>) {
        let http = Arc::new(StageInstanceHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    fn expected_stage_instance() -> StageInstanceView {
        StageInstanceView {
            id: 7,
            guild_id: Some(5),
            channel_id: Some(3),
            topic: "Launch party".into(),
            privacy_level: 2,
            discoverable_disabled: true,
            guild_scheduled_event_id: Some(9),
        }
    }
    #[tokio::test]
    async fn stage_instance_projects_the_response_and_maps_404_to_none() {
        let (client, http) = stage_instance_client();
        let instance = client.stage_instance(3).await.unwrap();
        assert_eq!(instance, Some(expected_stage_instance()));
        assert_eq!(client.stage_instance(4).await.unwrap(), None);
        assert!(matches!(
            client.stage_instance(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            2,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/stage-instances/3"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn a_stage_member_is_moved_between_audience_and_speakers() {
        let (client, http) = stage_instance_client();
        client.set_voice_suppressed(5, 2, false).await.unwrap();
        client.set_voice_suppressed(5, 2, true).await.unwrap();
        assert!(matches!(
            client.set_voice_suppressed(0, 2, false).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            2,
            "rejected input never reaches the transport"
        );
        for (index, suppressed) in [false, true].into_iter().enumerate() {
            assert_eq!(requests[index].method, "PATCH");
            assert_eq!(
                requests[index].url,
                "https://discord.com/api/v9/guilds/5/voice-states/2"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[index].body.as_ref().unwrap())
                    .unwrap(),
                serde_json::json!({ "suppress": suppressed })
            );
        }
    }

    #[tokio::test]
    async fn create_stage_instance_projects_the_response() {
        let (client, http) = stage_instance_client();
        let instance = client
            .create_stage_instance(3, "Launch party".into(), Some(2), Some(true))
            .await
            .unwrap();
        assert_eq!(instance, expected_stage_instance());
        assert!(matches!(
            client.create_stage_instance(3, "".into(), None, None).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "POST");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/stage-instances"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "channel_id":"3",
                "topic":"Launch party",
                "privacy_level":2,
                "send_start_notification":true
            })
        );
    }
    #[tokio::test]
    async fn modify_stage_instance_projects_the_response() {
        let (client, http) = stage_instance_client();
        let instance = client
            .modify_stage_instance(3, Some("Launch party".into()), Some(2))
            .await
            .unwrap();
        assert_eq!(instance, expected_stage_instance());
        assert!(matches!(
            client.modify_stage_instance(3, None, None).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "PATCH");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/stage-instances/3"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"topic":"Launch party","privacy_level":2})
        );
    }
    #[tokio::test]
    async fn delete_stage_instance_uses_the_expected_route() {
        let (client, http) = stage_instance_client();
        client.delete_stage_instance(3).await.unwrap();
        assert!(matches!(
            client.delete_stage_instance(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "DELETE");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/stage-instances/3"
        );
        assert_eq!(requests[0].body, None);
    }
    struct SoundboardHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for SoundboardHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.method == "GET" {
                r#"[{"id":"7","guild_id":"5","name":"Airhorn","volume":0.5,"emoji_id":"8","emoji_name":"📣","available":true,"user_id":"1"}]"#
                    .to_string()
            } else if request.method == "DELETE" {
                "{}".to_string()
            } else {
                r#"{"id":"7","guild_id":"5","name":"Airhorn","volume":0.5,"emoji_id":"8","emoji_name":"📣","available":true,"user_id":"1"}"#
                    .to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn soundboard_client() -> (Arc<PaneClient>, Arc<SoundboardHttp>) {
        let http = Arc::new(SoundboardHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    fn soundboard_view() -> SoundboardSoundView {
        SoundboardSoundView {
            id: 7,
            guild_id: Some(5),
            name: "Airhorn".into(),
            volume: Some(0.5),
            emoji_id: Some(8),
            emoji_name: Some("📣".into()),
            available: true,
            user_id: Some(1),
        }
    }
    #[tokio::test]
    async fn default_soundboard_sounds_project_the_list_response() {
        let (client, http) = soundboard_client();
        let sounds = client.default_soundboard_sounds().await.unwrap();
        assert_eq!(sounds, vec![soundboard_view()]);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/soundboard-default-sounds"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn guild_soundboard_sounds_project_the_list_response() {
        let (client, http) = soundboard_client();
        let sounds = client.guild_soundboard_sounds(5).await.unwrap();
        assert_eq!(sounds, vec![soundboard_view()]);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/soundboard-sounds"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn create_guild_soundboard_sound_projects_the_response() {
        let (client, http) = soundboard_client();
        let created = client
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
        assert_eq!(created, soundboard_view());
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "POST");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/soundboard-sounds"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "name":"Airhorn",
                "sound":"data:audio/ogg;base64,AAA",
                "volume":0.5,
                "emoji_id":"8",
                "emoji_name":"📣"
            })
        );
    }
    #[tokio::test]
    async fn modify_guild_soundboard_sound_projects_the_response() {
        let (client, http) = soundboard_client();
        let modified = client
            .modify_guild_soundboard_sound(5, 7, Some("Loud".into()), Some(1.0), None, None)
            .await
            .unwrap();
        assert_eq!(modified, soundboard_view());
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "PATCH");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/soundboard-sounds/7"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"name":"Loud","volume":1.0})
        );
    }
    #[tokio::test]
    async fn delete_guild_soundboard_sound_uses_the_sound_route() {
        let (client, http) = soundboard_client();
        client.delete_guild_soundboard_sound(5, 7).await.unwrap();
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "DELETE");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/soundboard-sounds/7"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn send_soundboard_sound_uses_the_send_route() {
        let (client, http) = soundboard_client();
        client.send_soundboard_sound(10, 7).await.unwrap();
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "POST");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/channels/10/send-soundboard-sound"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"sound_id":"7"})
        );
    }
    #[tokio::test]
    async fn soundboard_rejections_never_reach_the_transport() {
        let (client, http) = soundboard_client();
        assert!(matches!(
            client.guild_soundboard_sounds(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .create_guild_soundboard_sound(
                    5,
                    "Airhorn".into(),
                    "not-audio".into(),
                    None,
                    None,
                    None
                )
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .modify_guild_soundboard_sound(5, 7, None, None, None, None)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.delete_guild_soundboard_sound(5, 0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.send_soundboard_sound(0, 7).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(
            http.requests.lock_recover().is_empty(),
            "rejected input never reaches the transport"
        );
    }
    const APPLICATION_COMMAND: &str = r#"{"id":"7","application_id":"5","guild_id":"3","name":"moderate","description":"Moderate a member","type":2,"options":[{"name":"target","description":"Who to moderate","type":6,"required":true,"options":[{"name":"reason","description":"Why","type":3,"choices":[{"name":"Spam","value":"spam"},{"name":"Count","value":3}]}]}],"integration_types":[0],"contexts":[0,1]}"#;
    struct UserBadgesHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for UserBadgesHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: br#"{"badges":[{"badge_id":1,"name":"Staff","owned":true,"simple_icon_url":"https://cdn.example/staff.svg","rarity":5},{"badge_id":2,"name":"Beta","is_earnable":true,"current_tier":"gold"}]}"#
                    .to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn user_badges_project_the_catalog() {
        let http = Arc::new(UserBadgesHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let badges = client.user_badges(None).await.unwrap();
        assert_eq!(badges.len(), 2);
        assert_eq!(badges[0].badge_id, 1);
        assert_eq!(badges[0].name.as_deref(), Some("Staff"));
        assert!(badges[0].owned);
        assert_eq!(badges[0].rarity, Some(5));
        assert!(badges[0].icon_url.is_none());
        assert!(badges[1].is_earnable);
        assert_eq!(badges[1].current_tier.as_deref(), Some("gold"));
        assert_eq!(
            http.requests.lock_recover()[0].url,
            "https://discord.com/api/v9/users/@me/badges"
        );
        // Another user resolves by id.
        let other = client.user_badges(Some(7)).await.unwrap();
        assert_eq!(other.len(), 2);
        assert_eq!(
            http.requests.lock_recover()[1].url,
            "https://discord.com/api/v9/users/7/badges"
        );
    }
    /// Answers the three staged-upload requests in order: staging, the storage PUT, the send.
    struct StagedUploadHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for StagedUploadHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let staged = request.url.ends_with("/channels/5/attachments");
            let storage = request
                .url
                .starts_with("https://discord-attachments-uploads-prd");
            self.requests.lock_recover().push(request);
            let body = if staged {
                br#"{"attachments":[{"id":"0","upload_url":"https://discord-attachments-uploads-prd.storage.googleapis.com/a","upload_filename":"0/a.txt"}]}"#.to_vec()
            } else if storage {
                br#"{}"#.to_vec()
            } else {
                br#"{"id":"9","channel_id":"5","author":{"id":"1"},"timestamp":"2026-01-01T00:00:00Z"}"#.to_vec()
            };
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body,
            })
        }
    }
    #[tokio::test]
    async fn a_large_attachment_is_staged_uploaded_and_named() {
        let http = Arc::new(StagedUploadHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let message = client
            .send_chat_message_with_large_attachments(
                5,
                "hi".into(),
                "n".into(),
                None,
                vec![UploadFile {
                    filename: "a.txt".into(),
                    bytes: b"bytes".to_vec(),
                    duration_secs: None,
                    waveform: None,
                }],
                false,
                false,
            )
            .await
            .unwrap();
        assert_eq!(message.id, 9);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 3, "stage, upload, send");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/channels/5/attachments"
        );
        assert_eq!(requests[1].method, "PUT");
        assert_eq!(requests[1].body.as_deref(), Some(&b"bytes"[..]));
        assert_eq!(
            requests[2].url,
            "https://discord.com/api/v9/channels/5/messages"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[2].body.as_deref().unwrap()).unwrap();
        assert_eq!(body["attachments"][0]["uploaded_filename"], "0/a.txt");
    }
    struct RingHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for RingHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: br#"{}"#.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn ringing_a_direct_message_call_reaches_the_route() {
        let http = Arc::new(RingHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client.ring_call(5, Some(9)).await.unwrap();
        client.stop_ringing(5).await.unwrap();
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/channels/5/call/ring"
        );
        assert_eq!(
            requests[1].url,
            "https://discord.com/api/v9/channels/5/call/stop-ringing"
        );
    }
    #[tokio::test]
    async fn a_voice_channel_effect_reaches_the_route() {
        let http = Arc::new(RingHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
            .send_voice_channel_effect(5, None, Some("🎉".into()), 2)
            .await
            .unwrap();
        client
            .send_voice_channel_effect(5, Some(9), None, 0)
            .await
            .unwrap();
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 2);
        for (index, body) in [
            serde_json::json!({"emoji_name":"🎉","animation_type":1,"animation_id":2}),
            serde_json::json!({"emoji_id":"9","animation_type":1,"animation_id":0}),
        ]
        .into_iter()
        .enumerate()
        {
            assert_eq!(requests[index].method, "POST");
            assert_eq!(
                requests[index].url,
                "https://discord.com/api/v9/channels/5/voice-channel-effects"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(
                    requests[index].body.as_deref().unwrap()
                )
                .unwrap(),
                body
            );
        }
    }
    struct BadgeSettingsHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for BadgeSettingsHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: br#"{}"#.to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn badge_settings_round_trip_through_the_projection() {
        let http = Arc::new(BadgeSettingsHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let settings = BadgeSettingsView {
            order: vec![18, 12],
            hidden: vec![19],
        };
        let saved = client.save_badge_settings(settings.clone()).await.unwrap();
        assert_eq!(saved, settings);
        {
            let requests = http.requests.lock_recover();
            assert_eq!(requests[0].method, "PATCH");
            assert_eq!(
                requests[0].url,
                "https://discord.com/api/v9/users/@me/badges/settings"
            );
            let body: serde_json::Value =
                serde_json::from_slice(requests[0].body.as_deref().unwrap()).unwrap();
            assert_eq!(body["display_order"], serde_json::json!([18, 12]));
            assert_eq!(body["hidden_badges"], serde_json::json!([19]));
        }
        // A pinned badge never reaches the transport.
        let rejected = client
            .save_badge_settings(BadgeSettingsView {
                order: vec![pc_http::PINNED_BADGE],
                hidden: vec![],
            })
            .await;
        assert!(rejected.is_err());
        assert_eq!(http.requests.lock_recover().len(), 1);
    }
    struct GuildProfileHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for GuildProfileHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: br##"{"id":"3","name":"PaneCord","description":"Panes","brand_color_primary":"#5865F2","traits":[{"label":"Community","emoji_name":"globe","position":0}],"online_count":7,"member_count":90}"##
                    .to_vec(),
            })
        }
    }
    #[tokio::test]
    async fn guild_profile_projects_the_card() {
        let http = Arc::new(GuildProfileHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let profile = client.guild_profile(3).await.unwrap();
        assert_eq!(profile.id, 3);
        assert_eq!(profile.name, "PaneCord");
        assert_eq!(profile.description.as_deref(), Some("Panes"));
        assert_eq!(profile.brand_color, Some(0x58_65F2));
        assert_eq!(profile.online_count, Some(7));
        assert_eq!(profile.member_count, Some(90));
        assert_eq!(profile.traits.len(), 1);
        assert_eq!(profile.traits[0].label, "Community");
        assert_eq!(profile.traits[0].emoji_name.as_deref(), Some("globe"));
        assert_eq!(
            http.requests.lock_recover()[0].url,
            "https://discord.com/api/v9/guilds/3/profile"
        );
    }
    struct CommandIndexHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for CommandIndexHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            // Discord sends each index entry as a JSON string, not an object.
            let entry = serde_json::Value::String(
                r#"{"id":"7","application_id":"5","name":"ban","description":"Ban someone","type":1}"#
                    .into(),
            );
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::json!({"application_commands": [entry]})
                    .to_string()
                    .into_bytes(),
            })
        }
    }
    #[tokio::test]
    async fn application_command_index_projects_the_merged_catalog() {
        let http = Arc::new(CommandIndexHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let commands = client.application_command_index(11, Some(3)).await.unwrap();
        assert_eq!(commands.len(), 1);
        assert_eq!(commands[0].name, "ban");
        assert_eq!(commands[0].application_id, Some(5));
        assert_eq!(commands[0].kind, 1);
        assert_eq!(
            http.requests.lock_recover()[0].url,
            "https://discord.com/api/v9/guilds/3/application-command-index"
        );
        // A direct message resolves by channel alone.
        let dm = client.application_command_index(11, None).await.unwrap();
        assert_eq!(dm.len(), 1);
        assert_eq!(
            http.requests.lock_recover()[1].url,
            "https://discord.com/api/v9/channels/11/application-command-index"
        );
    }
    struct ApplicationCommandHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for ApplicationCommandHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.url.ends_with("/interactions") {
                r#"{"type":4,"data":{"content":"done"}}"#.to_string()
            } else {
                format!("[{APPLICATION_COMMAND}]")
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn application_command_client() -> (Arc<PaneClient>, Arc<ApplicationCommandHttp>) {
        let http = Arc::new(ApplicationCommandHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    fn expected_application_command() -> ApplicationCommandView {
        ApplicationCommandView {
            id: 7,
            application_id: Some(5),
            guild_id: Some(3),
            name: "moderate".into(),
            description: "Moderate a member".into(),
            kind: 2,
            options: vec![CommandOptionView {
                name: "target".into(),
                description: "Who to moderate".into(),
                kind: 6,
                required: true,
                options: vec![CommandOptionView {
                    name: "reason".into(),
                    description: "Why".into(),
                    kind: 3,
                    required: false,
                    options: vec![],
                    choices: vec![
                        CommandChoiceView {
                            name: "Spam".into(),
                            value: "spam".into(),
                        },
                        CommandChoiceView {
                            name: "Count".into(),
                            value: "3".into(),
                        },
                    ],
                    autocomplete: false,
                }],
                choices: vec![],
                autocomplete: false,
            }],
            integration_types: vec![0],
            contexts: vec![0, 1],
        }
    }
    #[tokio::test]
    async fn global_application_commands_project_the_list_response() {
        let (client, http) = application_command_client();
        let commands = client.global_application_commands(5).await.unwrap();
        assert_eq!(commands, vec![expected_application_command()]);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/applications/5/commands"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn guild_application_commands_project_the_list_response() {
        let (client, http) = application_command_client();
        let commands = client.guild_application_commands(5, 3).await.unwrap();
        assert_eq!(commands, vec![expected_application_command()]);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/applications/5/guilds/3/commands"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn invoke_application_command_round_trips_the_options_json() {
        let (client, http) = application_command_client();
        let body = client
            .invoke_application_command(
                5,
                Some(3),
                10,
                7,
                r#"[{"name":"target","value":"9"}]"#.into(),
            )
            .await
            .unwrap();
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&body).unwrap(),
            serde_json::json!({"type":4,"data":{"content":"done"}})
        );
        assert!(!body.contains(' '), "the response body is compact JSON");
        // A DM invocation omits `guild_id` rather than sending null.
        client
            .invoke_application_command(5, None, 10, 7, "[]".into())
            .await
            .unwrap();
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 2);
        for request in requests.iter() {
            assert_eq!(request.method, "POST");
            assert_eq!(request.url, "https://discord.com/api/v9/interactions");
        }
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "type":2,
                "application_id":"5",
                "guild_id":"3",
                "channel_id":"10",
                "data":{"id":"7","type":1,"options":[{"name":"target","value":"9"}]}
            })
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "type":2,
                "application_id":"5",
                "channel_id":"10",
                "data":{"id":"7","type":1,"options":[]}
            })
        );
    }
    #[tokio::test]
    async fn autocomplete_returns_the_choices_as_text() {
        struct AutocompleteHttp {
            requests: std::sync::Mutex<Vec<HttpRequest>>,
        }
        #[async_trait::async_trait]
        impl HttpTransport for AutocompleteHttp {
            async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
                self.requests.lock_recover().push(request);
                Ok(HttpResponse {
                    status: 200,
                    headers: vec![],
                    body: r#"{"type":8,"data":{"choices":[
                        {"name":"alpha","value":"a"},
                        {"name":"beta","value":2},
                        {"name":"gamma","value":true}
                    ]}}"#
                        .as_bytes()
                        .to_vec(),
                })
            }
        }
        let http = Arc::new(AutocompleteHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));

        let choices = client
            .autocomplete_application_command(
                5,
                Some(3),
                10,
                7,
                r#"[{"name":"target","value":"9"}]"#.into(),
                "query".into(),
                r#""al""#.into(),
            )
            .await
            .unwrap();
        assert_eq!(
            choices,
            vec![
                CommandChoiceView {
                    name: "alpha".into(),
                    value: "a".into()
                },
                CommandChoiceView {
                    name: "beta".into(),
                    value: "2".into()
                },
                CommandChoiceView {
                    name: "gamma".into(),
                    value: "true".into()
                },
            ]
        );

        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].url, "https://discord.com/api/v9/interactions");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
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
    async fn autocomplete_rejects_malformed_json_before_the_transport() {
        let (client, http) = application_command_client();
        assert!(matches!(
            client
                .autocomplete_application_command(
                    5,
                    None,
                    10,
                    7,
                    "not json".into(),
                    "q".into(),
                    "1".into()
                )
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .autocomplete_application_command(
                    5,
                    None,
                    10,
                    7,
                    "[]".into(),
                    "q".into(),
                    "not json".into()
                )
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(http.requests.lock_recover().is_empty());
    }
    #[tokio::test]
    async fn application_command_rejections_never_reach_the_transport() {
        let (client, http) = application_command_client();
        assert!(matches!(
            client.global_application_commands(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.guild_application_commands(5, 0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .invoke_application_command(5, None, 0, 7, "[]".into())
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        for bad in ["", "not json", "{\"name\":\"target\"}"] {
            assert!(
                matches!(
                    client
                        .invoke_application_command(5, None, 10, 7, bad.into())
                        .await,
                    Err(CoreError::InvalidState { .. })
                ),
                "{bad:?} must be rejected"
            );
        }
        assert!(
            http.requests.lock_recover().is_empty(),
            "rejected input never reaches the transport"
        );
    }

    const GUILD_DISCOVERY: &str = r##"{"guild_id":"5","primary_category_id":1,"keywords":["gaming","friends"],"emoji_discoverability_enabled":true,"custom_browse_enabled":true,"custom_browse_description":"A cozy server","custom_browse_primary_color":"#5865f2","custom_browse_secondary_color":"#57f287","custom_browse_banner":"banner_hash","custom_browse_emoji":"emoji_hash","custom_browse_emoji_id":"9","custom_browse_emoji_name":"wave","custom_browse_emoji_animated":true}"##;
    const DISCOVERY_CATEGORIES: &str =
        r#"[{"id":1,"name":"Gaming","is_primary":true},{"id":2,"name":"Music"}]"#;
    const DISCOVERY_GUILDS: &str = r#"[{"id":"7","name":"Gaming Hub","icon":"icon_hash","description":"Play together","approximate_member_count":1200,"approximate_presence_count":340,"verified":true,"partnered":false,"primary_category_id":1}]"#;
    struct DiscoveryHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for DiscoveryHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            // Guild 6 stands in for a guild that is not discoverable.
            let (status, body) = if request.url.ends_with("/guilds/6/discovery") {
                (
                    404,
                    r#"{"code":10004,"message":"Unknown Guild"}"#.to_string(),
                )
            } else if request.url.ends_with("/discovery/categories") {
                (200, DISCOVERY_CATEGORIES.to_string())
            } else if request.url.contains("/discovery/guilds?") {
                (200, DISCOVERY_GUILDS.to_string())
            } else if request.url.ends_with("/discovery") {
                (200, GUILD_DISCOVERY.to_string())
            } else {
                (200, "true".to_string())
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn discovery_client() -> (Arc<PaneClient>, Arc<DiscoveryHttp>) {
        let http = Arc::new(DiscoveryHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    fn expected_guild_discovery() -> GuildDiscoveryView {
        GuildDiscoveryView {
            guild_id: 5,
            primary_category_id: Some(1),
            keywords: vec!["gaming".into(), "friends".into()],
            emoji_discoverable: true,
            custom_browse_enabled: true,
            custom_browse_description: Some("A cozy server".into()),
            custom_browse_primary_color: Some("#5865f2".into()),
            custom_browse_secondary_color: Some("#57f287".into()),
            custom_browse_banner: Some("banner_hash".into()),
            custom_browse_emoji: Some("emoji_hash".into()),
            custom_browse_emoji_id: Some(9),
            custom_browse_emoji_name: Some("wave".into()),
            custom_browse_emoji_animated: true,
        }
    }
    #[tokio::test]
    async fn guild_discovery_projects_the_response_and_maps_404_to_none() {
        let (client, http) = discovery_client();
        let discovery = client.guild_discovery(5).await.unwrap();
        assert_eq!(discovery, Some(expected_guild_discovery()));
        assert_eq!(client.guild_discovery(6).await.unwrap(), None);
        assert!(matches!(
            client.guild_discovery(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            2,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/discovery"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn guild_discovery_categories_projects_the_response() {
        let (client, http) = discovery_client();
        let categories = client.guild_discovery_categories(5).await.unwrap();
        assert_eq!(
            categories,
            vec![
                DiscoveryCategoryView {
                    id: 1,
                    name: "Gaming".into(),
                    primary: true,
                },
                DiscoveryCategoryView {
                    id: 2,
                    name: "Music".into(),
                    primary: false,
                },
            ]
        );
        assert!(matches!(
            client.guild_discovery_categories(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/discovery/categories"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn discovery_guilds_projects_the_response() {
        let (client, http) = discovery_client();
        let guilds = client
            .discovery_guilds(1, Some(24), Some(12))
            .await
            .unwrap();
        assert_eq!(
            guilds,
            vec![DiscoveryGuildView {
                id: 7,
                name: "Gaming Hub".into(),
                icon: Some("icon_hash".into()),
                description: Some("Play together".into()),
                approximate_member_count: Some(1200),
                approximate_presence_count: Some(340),
                verified: true,
                partnered: false,
                primary_category_id: Some(1),
            }]
        );
        assert!(matches!(
            client.discovery_guilds(0, None, None).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.discovery_guilds(1, None, Some(25)).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/discovery/guilds?category_id=1&offset=24&limit=12"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn guild_discovery_valid_reads_the_boolean_body() {
        let (client, http) = discovery_client();
        assert!(client.guild_discovery_valid(5).await.unwrap());
        assert!(matches!(
            client.guild_discovery_valid(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/discovery/valid-terminal"
        );
        assert_eq!(requests[0].body, None);
    }

    const GUILD_ONBOARDING: &str = r#"{"guild_id":"5","enabled":true,"default_channel_ids":["3","4"],"mode":1,"responses":["10"],"prompts":[{"id":"9","title":"What brings you here?","single_select":true,"required":true,"in_onboarding":true,"options":[{"id":"10","title":"Gaming","description":"Find a squad","channel_ids":["3"],"role_ids":["7"],"emoji_id":"8","emoji_name":"game"}]}]}"#;
    const GUILD_INTEGRATIONS: &str = r#"[{"id":"7","name":"Twitch","type":"twitch","enabled":true,"account":{"id":"8","name":"streamer"},"syncing":true,"role_connections":false},{"id":"9","name":"YouTube","type":"youtube"}]"#;
    struct OnboardingHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for OnboardingHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            // Guild 6 stands in for a guild that has no onboarding configuration.
            let (status, body) = if request.url.ends_with("/guilds/6/onboarding") {
                (
                    404,
                    r#"{"code":10004,"message":"Unknown Guild"}"#.to_string(),
                )
            } else if request.url.ends_with("/integrations") {
                (200, GUILD_INTEGRATIONS.to_string())
            } else {
                (200, GUILD_ONBOARDING.to_string())
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn onboarding_client() -> (Arc<PaneClient>, Arc<OnboardingHttp>) {
        let http = Arc::new(OnboardingHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    fn expected_guild_onboarding() -> GuildOnboardingView {
        GuildOnboardingView {
            guild_id: 5,
            enabled: true,
            default_channel_ids: vec![3, 4],
            prompts: vec![OnboardingPromptView {
                id: Some(9),
                title: "What brings you here?".into(),
                single_select: true,
                required: true,
                in_onboarding: true,
                options: vec![OnboardingPromptOptionView {
                    id: Some(10),
                    title: "Gaming".into(),
                    description: Some("Find a squad".into()),
                    channel_ids: vec![3],
                    role_ids: vec![7],
                    emoji_id: Some(8),
                    emoji_name: Some("game".into()),
                }],
            }],
            responses: vec![10],
            mode: 1,
        }
    }
    #[tokio::test]
    async fn guild_onboarding_projects_the_response_and_maps_404_to_none() {
        let (client, http) = onboarding_client();
        assert_eq!(
            client.guild_onboarding(5).await.unwrap(),
            Some(expected_guild_onboarding())
        );
        assert_eq!(client.guild_onboarding(6).await.unwrap(), None);
        assert!(matches!(
            client.guild_onboarding(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            2,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/onboarding"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn modify_guild_onboarding_projects_the_response() {
        let (client, http) = onboarding_client();
        let prompts = vec![OnboardingPromptView {
            id: Some(9),
            title: "What brings you here?".into(),
            single_select: true,
            required: true,
            in_onboarding: true,
            options: vec![OnboardingPromptOptionView {
                id: Some(10),
                title: "Gaming".into(),
                description: Some("Find a squad".into()),
                channel_ids: vec![3],
                role_ids: vec![7],
                emoji_id: Some(8),
                emoji_name: Some("game".into()),
            }],
        }];
        assert_eq!(
            client
                .modify_guild_onboarding(5, true, vec![3, 4], prompts.clone(), 1)
                .await
                .unwrap(),
            expected_guild_onboarding()
        );
        // A prompt without options is rejected before the transport.
        let empty = vec![OnboardingPromptView {
            options: vec![],
            ..prompts[0].clone()
        }];
        assert!(matches!(
            client
                .modify_guild_onboarding(5, true, vec![], empty, 0)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .modify_guild_onboarding(0, true, vec![], prompts, 0)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "PUT");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/onboarding"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].body.as_ref().unwrap()).unwrap();
        assert_eq!(body["enabled"], serde_json::json!(true));
        assert_eq!(body["mode"], serde_json::json!(1));
        assert_eq!(body["default_channel_ids"], serde_json::json!(["3", "4"]));
        assert_eq!(body["prompts"][0]["id"], serde_json::json!("9"));
        assert_eq!(
            body["prompts"][0]["options"][0]["channel_ids"],
            serde_json::json!(["3"])
        );
        assert_eq!(
            body["prompts"][0]["options"][0]["emoji_name"],
            serde_json::json!("game")
        );
    }
    #[tokio::test]
    async fn submit_guild_onboarding_posts_the_answers_and_refuses_an_unknown_option() {
        let (client, http) = onboarding_client();
        client
            .submit_guild_onboarding(
                5,
                vec![OnboardingAnswerView {
                    prompt_id: 9,
                    option_ids: vec![10],
                }],
            )
            .await
            .unwrap();
        // An option the form does not carry is refused before the POST.
        assert!(matches!(
            client
                .submit_guild_onboarding(
                    5,
                    vec![OnboardingAnswerView {
                        prompt_id: 9,
                        option_ids: vec![99],
                    }],
                )
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        // Two form reads and one POST; the refused answer never posted.
        assert_eq!(requests.len(), 3);
        assert_eq!(requests[0].method, "GET");
        assert_eq!(requests[1].method, "POST");
        assert_eq!(
            requests[1].url,
            "https://discord.com/api/v9/guilds/5/onboarding-responses"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[1].body.as_ref().unwrap()).unwrap();
        assert_eq!(body["onboarding_responses"], serde_json::json!(["10"]));
        assert_eq!(requests[2].method, "GET");
    }
    #[tokio::test]
    async fn guild_integrations_projects_the_response() {
        let (client, http) = onboarding_client();
        assert_eq!(
            client.guild_integrations(5).await.unwrap(),
            vec![
                GuildIntegrationView {
                    id: 7,
                    name: "Twitch".into(),
                    kind: "twitch".into(),
                    enabled: true,
                    account: Some(IntegrationAccountView {
                        id: 8,
                        name: "streamer".into(),
                    }),
                    syncing: true,
                    role_connections: false,
                },
                GuildIntegrationView {
                    id: 9,
                    name: "YouTube".into(),
                    kind: "youtube".into(),
                    enabled: false,
                    account: None,
                    syncing: false,
                    role_connections: false,
                },
            ]
        );
        assert!(matches!(
            client.guild_integrations(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/integrations"
        );
        assert_eq!(requests[0].body, None);
    }

    const JOIN_REQUESTS: &str = r#"[{"id":"req_abc-1","guild_id":"5","user_id":"9","created_at":"2026-05-01T18:00:00Z","application_status":"SUBMITTED","form_responses":[{"field_type":"TERMS","label":"Rules","values":["I agree"]},{"field_type":"TEXT_INPUT","label":"Why?","values":["To talk"]}],"user":{"id":"9","username":"applicant","discriminator":"0"}},{"id":"req_2","application_status":"SUBMITTED"}]"#;
    const JOIN_REQUEST_ONE: &str = r#"{"id":"req_abc-1","guild_id":"5","user_id":"9","created_at":"2026-05-01T18:00:00Z","application_status":"SUBMITTED","form_responses":[{"field_type":"TERMS","label":"Rules","values":["I agree"]},{"field_type":"TEXT_INPUT","label":"Why?","values":["To talk"]}],"user":{"id":"9","username":"applicant","discriminator":"0"}}"#;
    const JOIN_REQUEST_APPROVED: &str = r#"{"id":"req_abc-1","guild_id":"5","user_id":"9","created_at":"2026-05-01T18:00:00Z","actioned_at":"2026-05-02T09:00:00Z","actioned_by_user_id":"1","application_status":"APPROVED","form_responses":[]}"#;
    struct JoinRequestHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for JoinRequestHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let (status, body) = if request.method == "DELETE" {
                (204, String::new())
            } else if request.method == "PATCH" {
                (200, JOIN_REQUEST_APPROVED.to_string())
            } else if request.url.contains("/requests/") {
                (200, JOIN_REQUEST_ONE.to_string())
            } else {
                (200, JOIN_REQUESTS.to_string())
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn join_request_client() -> (Arc<PaneClient>, Arc<JoinRequestHttp>) {
        let http = Arc::new(JoinRequestHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }

    #[tokio::test]
    async fn guild_join_requests_project_every_field() {
        let (client, http) = join_request_client();
        let requests = client
            .guild_join_requests(5, JoinRequestStatusView::Submitted, None, None)
            .await
            .unwrap();
        assert_eq!(requests.len(), 2);
        let first = &requests[0];
        assert_eq!(first.id, "req_abc-1");
        assert_eq!(first.guild_id, Some(5));
        assert_eq!(first.user_id, Some(9));
        assert_eq!(first.created_at.as_deref(), Some("2026-05-01T18:00:00Z"));
        assert_eq!(first.actioned_at, None);
        assert_eq!(first.actioned_by_user_id, None);
        assert_eq!(first.interview_channel_id, None);
        assert_eq!(first.application_status, "SUBMITTED");
        assert_eq!(first.form_responses.len(), 2);
        assert_eq!(first.form_responses[0].field_type, "TERMS");
        assert_eq!(first.form_responses[0].label, "Rules");
        assert_eq!(first.form_responses[0].values, ["I agree"]);
        assert_eq!(first.form_responses[1].field_type, "TEXT_INPUT");
        let user = first.user.as_ref().expect("the applicant is projected");
        assert_eq!(user.id, 9);
        assert_eq!(user.username, "applicant");
        // A request with only an id and a status still projects.
        assert_eq!(requests[1].id, "req_2");
        assert_eq!(requests[1].user_id, None);
        assert!(requests[1].form_responses.is_empty());
        assert!(requests[1].user.is_none());
        let sent = http.requests.lock_recover();
        assert_eq!(sent.len(), 1);
        assert_eq!(sent[0].method, "GET");
        assert_eq!(
            sent[0].url,
            "https://discord.com/api/v9/guilds/5/requests?status=SUBMITTED&limit=100"
        );
    }

    #[tokio::test]
    async fn guild_join_request_actions_project_the_updated_request() {
        let (client, http) = join_request_client();
        let one = client
            .guild_join_request(5, "req_abc-1".into())
            .await
            .unwrap();
        assert_eq!(one.id, "req_abc-1");
        assert_eq!(one.application_status, "SUBMITTED");

        let approved = client
            .action_guild_join_request(5, "req_abc-1".into(), JoinRequestActionView::Approve)
            .await
            .unwrap();
        assert_eq!(approved.application_status, "APPROVED");
        assert_eq!(
            approved.actioned_at.as_deref(),
            Some("2026-05-02T09:00:00Z")
        );
        assert_eq!(approved.actioned_by_user_id, Some(1));
        assert!(approved.form_responses.is_empty());

        client
            .action_guild_join_request(5, "req_abc-1".into(), JoinRequestActionView::Reject)
            .await
            .unwrap();
        client
            .delete_guild_join_request(5, "req_abc-1".into())
            .await
            .unwrap();

        let sent = http.requests.lock_recover();
        assert_eq!(sent.len(), 4);
        assert_eq!(sent[0].method, "GET");
        assert_eq!(sent[1].method, "PATCH");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(sent[1].body.as_ref().unwrap()).unwrap(),
            serde_json::json!({"action":"APPROVED"})
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(sent[2].body.as_ref().unwrap()).unwrap(),
            serde_json::json!({"action":"REJECTED"})
        );
        assert_eq!(sent[3].method, "DELETE");
        assert_eq!(sent[3].body, None);
    }

    #[tokio::test]
    async fn join_request_validation_never_reaches_the_transport() {
        let (client, http) = join_request_client();
        assert!(matches!(
            client
                .guild_join_requests(0, JoinRequestStatusView::Submitted, None, None)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .guild_join_requests(5, JoinRequestStatusView::Submitted, Some(0), None)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.guild_join_request(5, "req 1".into()).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .action_guild_join_request(5, "".into(), JoinRequestActionView::Approve)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.delete_guild_join_request(5, "req/1".into()).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(http.requests.lock_recover().is_empty());
    }

    struct VanityHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for VanityHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            // Guild 6 stands in for a guild that has never claimed a vanity code.
            let body = if request.url.contains("/guilds/6/") {
                r#"{"uses":0}"#.to_string()
            } else if request.method == "PATCH" {
                r#"{"code":"new-code","uses":0}"#.to_string()
            } else {
                r#"{"code":"panecord","uses":42}"#.to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn vanity_client() -> (Arc<PaneClient>, Arc<VanityHttp>) {
        let http = Arc::new(VanityHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }

    #[tokio::test]
    async fn guild_vanity_url_projects_the_response() {
        let (client, http) = vanity_client();
        assert_eq!(
            client.guild_vanity_url(5).await.unwrap(),
            GuildVanityUrlView {
                code: Some("panecord".into()),
                uses: 42,
            }
        );
        assert_eq!(
            client
                .modify_guild_vanity_url(5, "new-code".into())
                .await
                .unwrap(),
            GuildVanityUrlView {
                code: Some("new-code".into()),
                uses: 0,
            }
        );
        // A guild that has never claimed one reports no code rather than failing.
        assert_eq!(
            client.guild_vanity_url(6).await.unwrap(),
            GuildVanityUrlView {
                code: None,
                uses: 0,
            }
        );
        let sent = http.requests.lock_recover();
        assert_eq!(sent.len(), 3);
        assert_eq!(sent[0].method, "GET");
        assert_eq!(
            sent[0].url,
            "https://discord.com/api/v9/guilds/5/vanity-url"
        );
        assert_eq!(sent[1].method, "PATCH");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(sent[1].body.as_ref().unwrap()).unwrap(),
            serde_json::json!({"code":"new-code"})
        );
    }

    #[tokio::test]
    async fn vanity_code_validation_never_reaches_the_transport() {
        let (client, http) = vanity_client();
        assert!(matches!(
            client.guild_vanity_url(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        for bad in [
            "",
            "ab",
            "PaneCord",
            "-pane",
            "pane-",
            "pa--ne",
            "pane cord",
        ] {
            assert!(
                matches!(
                    client.modify_guild_vanity_url(5, bad.into()).await,
                    Err(CoreError::InvalidState { .. })
                ),
                "{bad} should be rejected"
            );
        }
        assert!(http.requests.lock_recover().is_empty());
    }

    struct MemberRoleHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for MemberRoleHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 204,
                headers: vec![],
                body: vec![],
            })
        }
    }
    fn member_role_client() -> (Arc<PaneClient>, Arc<MemberRoleHttp>) {
        let http = Arc::new(MemberRoleHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }

    #[tokio::test]
    async fn single_member_role_routes_reach_the_dedicated_paths() {
        let (client, http) = member_role_client();
        client.add_guild_member_role(5, 2, 7).await.unwrap();
        client.remove_guild_member_role(5, 2, 7).await.unwrap();
        {
            let sent = http.requests.lock_recover();
            assert_eq!(sent.len(), 2);
            assert_eq!(sent[0].method, "PUT");
            assert_eq!(
                sent[0].url,
                "https://discord.com/api/v9/guilds/5/members/2/roles/7"
            );
            assert_eq!(sent[1].method, "DELETE");
            assert_eq!(
                sent[1].url,
                "https://discord.com/api/v9/guilds/5/members/2/roles/7"
            );
        }
        // A zero id is rejected before the transport, on both directions.
        for (guild, user, role) in [(0, 2, 7), (5, 0, 7), (5, 2, 0)] {
            assert!(matches!(
                client.add_guild_member_role(guild, user, role).await,
                Err(CoreError::InvalidState { .. })
            ));
            assert!(matches!(
                client.remove_guild_member_role(guild, user, role).await,
                Err(CoreError::InvalidState { .. })
            ));
        }
        assert_eq!(http.requests.lock_recover().len(), 2);
    }

    const GUILD_TEMPLATE: &str = r#"{"code":"hgM48av5Q69A","name":"Friends & Family","description":"A cozy server","usage_count":49605,"creator_id":"132837293881950208","created_at":"2020-04-02T21:10:38+00:00","source_guild_id":"197038834917228544","is_dirty":false,"serialized_source_guild":{"name":"Friends & Family","roles":[{"id":"1","name":"@everyone"}],"channels":[{"id":"2","name":"general","type":0}]}}"#;
    struct TemplateHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for TemplateHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let (status, body) = if request.method == "POST" {
                (201, r#"{"id":"99","name":"New"}"#.to_string())
            } else if request.url.ends_with("/guilds/5/templates") {
                (200, format!("[{GUILD_TEMPLATE}]"))
            } else {
                (200, GUILD_TEMPLATE.to_string())
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }
    fn template_client() -> (Arc<PaneClient>, Arc<TemplateHttp>) {
        let http = Arc::new(TemplateHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }
    fn expected_guild_template() -> GuildTemplateView {
        GuildTemplateView {
            code: "hgM48av5Q69A".into(),
            name: "Friends & Family".into(),
            description: Some("A cozy server".into()),
            usage_count: 49_605,
            creator_id: 132_837_293_881_950_208,
            created_at: "2020-04-02T21:10:38+00:00".into(),
            source_guild_id: 197_038_834_917_228_544,
            is_dirty: Some(false),
            roles_json: serde_json::json!([{"id":"1","name":"@everyone"}]).to_string(),
            channels_json: serde_json::json!([{"id":"2","name":"general","type":0}]).to_string(),
        }
    }
    #[tokio::test]
    async fn guild_template_projects_the_response() {
        let (client, http) = template_client();
        assert_eq!(
            client.guild_template("hgM48av5Q69A".into()).await.unwrap(),
            expected_guild_template()
        );
        assert!(matches!(
            client.guild_template("bad code".into()).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/templates/hgM48av5Q69A"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn guild_templates_projects_every_template() {
        let (client, http) = template_client();
        assert_eq!(
            client.guild_templates(5).await.unwrap(),
            vec![expected_guild_template()]
        );
        assert!(matches!(
            client.guild_templates(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/templates"
        );
        assert_eq!(requests[0].body, None);
    }
    #[tokio::test]
    async fn create_guild_posts_the_blank_template_and_returns_the_new_id() {
        let (client, http) = template_client();
        assert_eq!(
            client
                .create_guild("New".into(), Some("data:image/png;base64,AAA".into()))
                .await
                .unwrap(),
            99
        );
        assert!(matches!(
            client.create_guild("a".into(), None).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .create_guild("New".into(), Some("not-a-data-uri".into()))
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "POST");
        assert_eq!(requests[0].url, "https://discord.com/api/v9/guilds");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "name":"New","icon":"data:image/png;base64,AAA",
                "system_channel_id":null,"channels":[],
                "guild_template_code": pc_http::BLANK_GUILD_TEMPLATE
            })
        );
    }
    #[tokio::test]
    async fn create_guild_from_template_posts_the_body_and_returns_the_new_id() {
        let (client, http) = template_client();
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
        assert!(matches!(
            client
                .create_guild_from_template("hgM48av5Q69A".into(), String::new(), None)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .create_guild_from_template(
                    "hgM48av5Q69A".into(),
                    "New".into(),
                    Some("not-a-data-uri".into())
                )
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "POST");
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/templates/hgM48av5Q69A"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"name":"New","icon":"data:image/png;base64,AAA"})
        );
    }
}

#[derive(Debug, uniffi::Enum)]
pub enum SystemEvent {
    DidWake,
    WillSleep,
    NetworkChanged,
    AppActive,
}

/// The kind of destination a Discord link names.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum DiscordLinkKind {
    Channel,
    DirectMessage,
    User,
    Guild,
    Invite,
}
/// A Discord link resolved to the values it names. Only the fields the kind uses are set.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct DiscordLinkView {
    pub kind: DiscordLinkKind,
    pub guild: Option<u64>,
    pub channel: Option<u64>,
    pub message: Option<u64>,
    pub user: Option<u64>,
    pub invite: Option<String>,
}
impl From<pc_model::links::LinkTarget> for DiscordLinkView {
    fn from(target: pc_model::links::LinkTarget) -> Self {
        let mut view = Self {
            kind: DiscordLinkKind::Channel,
            guild: None,
            channel: None,
            message: None,
            user: None,
            invite: None,
        };
        match target {
            pc_model::links::LinkTarget::Channel {
                guild,
                channel,
                message,
            } => {
                view.kind = DiscordLinkKind::Channel;
                view.guild = Some(guild);
                view.channel = Some(channel);
                view.message = message;
            }
            pc_model::links::LinkTarget::DirectMessage { channel, message } => {
                view.kind = DiscordLinkKind::DirectMessage;
                view.channel = Some(channel);
                view.message = message;
            }
            pc_model::links::LinkTarget::User { user } => {
                view.kind = DiscordLinkKind::User;
                view.user = Some(user);
            }
            pc_model::links::LinkTarget::Guild { guild } => {
                view.kind = DiscordLinkKind::Guild;
                view.guild = Some(guild);
            }
            pc_model::links::LinkTarget::Invite { code } => {
                view.kind = DiscordLinkKind::Invite;
                view.invite = Some(code);
            }
        }
        view
    }
}

/// Resolve a Discord link. `None` means the string is not a link this client can open.
#[uniffi::export]
pub fn parse_discord_link(url: String) -> Option<DiscordLinkView> {
    pc_model::links::parse_link(&url).map(Into::into)
}

/// What PaneCord tells Discord about itself, for the About pane. The machine fields are
/// read from this computer; the browser and version are the desktop profile's (see
/// `pc_identity`). None of it is a credential.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ClientIdentityView {
    /// Discord's spelling of the host operating system.
    pub os: String,
    /// The application name the presented profile reports.
    pub browser: String,
    /// The host version the presented profile reports.
    pub client_version: String,
    /// Discord's spelling of the host architecture.
    pub os_arch: String,
    /// The system locale in `xx-YY` spelling.
    pub system_locale: String,
    /// A version-4 UUID, stable for this launch.
    pub launch_id: String,
    /// The presented profile's version (see `pc_identity::PROFILE_VERSION`). A stored
    /// token issued under an older version is not presented as this profile.
    pub profile_version: u32,
}

impl From<pc_identity::Identity> for ClientIdentityView {
    fn from(identity: pc_identity::Identity) -> Self {
        Self {
            os: identity.os.to_owned(),
            browser: pc_identity::BROWSER.to_owned(),
            client_version: pc_identity::desktop_version().to_owned(),
            os_arch: identity.os_arch.to_owned(),
            system_locale: identity.system_locale,
            launch_id: identity.launch_id,
            profile_version: pc_identity::PROFILE_VERSION,
        }
    }
}

/// The identity this launch presents to Discord.
#[uniffi::export]
pub fn client_identity() -> ClientIdentityView {
    pc_identity::Identity::new().into()
}

/// Records whether the main window is focused, for the `client_app_state` the presented
/// profile reports on every request.
#[uniffi::export]
pub fn set_client_focused(focused: bool) {
    pc_identity::set_focused(focused);
}

/// How this process has presented itself since launch, for the Diagnostics report and
/// for judging behavior during soak tests. Process-lifetime only.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ActivityCountersView {
    /// Fresh Gateway identifies sent (resumes excluded).
    pub gateway_connects: u64,
    /// Voice-state updates written, paced duplicates excluded.
    pub voice_state_updates: u64,
    pub stream_starts: u64,
    pub stream_stops: u64,
    /// Typing signals successfully sent.
    pub typing_signals: u64,
    /// REST wire attempts sent, retries included.
    pub rest_requests: u64,
}

/// This process's activity counters since launch.
#[uniffi::export]
pub fn activity_counters() -> ActivityCountersView {
    let gateway = pc_gateway::gateway_activity();
    let http = pc_http::http_activity();
    ActivityCountersView {
        gateway_connects: gateway.connects,
        voice_state_updates: gateway.voice_state_updates,
        stream_starts: gateway.stream_starts,
        stream_stops: gateway.stream_stops,
        typing_signals: http.typing_signals,
        rest_requests: http.rest_requests,
    }
}

/// Uses the caller's HTTP transport for non-Discord uploads, and both
/// caller transports if Chromium construction fails. The Swift factory passes
/// the same proxy to all three paths. `None` selects system settings.
#[uniffi::export]
pub fn create_pane_client(
    config: ClientConfig,
    http: Arc<dyn HttpTransport>,
    ws: Arc<dyn WsTransport>,
    proxy_url: Option<String>,
) -> Arc<PaneClient> {
    let fallback_http: Arc<dyn pc_transport::Http> = Arc::new(ForeignHttp(http));
    let fallback_ws: Arc<dyn pc_transport::WsConnector> = Arc::new(ForeignWs(ws));
    let cookie_file = (!config.cache_dir.trim().is_empty())
        .then(|| std::path::PathBuf::from(&config.cache_dir).join("device_cookies.json"));
    match pc_transport::chromium_clients(
        proxy_url.as_deref(),
        Some(fallback_http.clone()),
        cookie_file,
    ) {
        Ok((http, ws)) => PaneClient::build(config, http, ws, "chromium"),
        Err(_) => PaneClient::build(config, fallback_http, fallback_ws, "external_fallback"),
    }
}

impl From<pc_store::Badge> for Badge {
    fn from(v: pc_store::Badge) -> Self {
        Self {
            channel_or_guild: v.channel_or_guild,
            unread: v.unread,
            mentions: v.mentions,
        }
    }
}
impl From<pc_store::ConnectionState> for ConnectionState {
    fn from(v: pc_store::ConnectionState) -> Self {
        match v {
            pc_store::ConnectionState::Disconnected => Self::Disconnected,
            pc_store::ConnectionState::Connecting => Self::Connecting,
            pc_store::ConnectionState::Connected => Self::Connected,
            pc_store::ConnectionState::Resuming => Self::Resuming,
            pc_store::ConnectionState::Reconnecting => Self::Reconnecting,
        }
    }
}
fn convert_op(v: pc_store::MessageOp, p: &Projector<'_>) -> MessageOp {
    match v {
        pc_store::MessageOp::Upsert { message } => MessageOp::Upsert {
            message: p.project(&message),
        },
        pc_store::MessageOp::Remove { id } => MessageOp::Remove { id },
        pc_store::MessageOp::PendingResolved { nonce, message } => MessageOp::PendingResolved {
            nonce,
            message: p.project(&message),
        },
        pc_store::MessageOp::PendingFailed { nonce, error } => {
            MessageOp::PendingFailed { nonce, error }
        }
        pc_store::MessageOp::WindowReplaced => MessageOp::WindowReplaced,
    }
}
fn convert_change(v: pc_store::Change, p: &Projector<'_>) -> Change {
    match v {
        pc_store::Change::Reset => Change::Reset,
        pc_store::Change::Connection { state } => Change::Connection {
            state: state.into(),
        },
        pc_store::Change::GuildListInvalidated => Change::GuildListInvalidated,
        pc_store::Change::AccountInvalidated => Change::AccountInvalidated,
        pc_store::Change::UsersChanged { ids, all } => Change::UsersChanged { ids, all },
        pc_store::Change::ReadStatesChanged { ids, all } => Change::ReadStatesChanged { ids, all },
        pc_store::Change::PrivateChannelsChanged => Change::PrivateChannelsChanged,
        pc_store::Change::CallsChanged => Change::CallsChanged,
        pc_store::Change::ChannelsChanged { guild } => Change::ChannelsChanged { guild },
        pc_store::Change::MembersChanged { guild, complete } => {
            Change::MembersChanged { guild, complete }
        }
        pc_store::Change::MemberListChanged { guild } => Change::MemberListChanged { guild },
        pc_store::Change::ChannelListInvalidated { guild } => {
            Change::ChannelListInvalidated { guild }
        }
        pc_store::Change::Badges { entries } => Change::Badges {
            entries: entries.into_iter().map(Into::into).collect(),
        },
        pc_store::Change::Messages { channel, ops } => Change::Messages {
            channel,
            ops: ops.into_iter().map(|op| convert_op(op, p)).collect(),
        },
        pc_store::Change::Typing { channel, users } => Change::Typing { channel, users },
        pc_store::Change::TypingState {
            channel,
            generation,
            updates,
        } => Change::TypingState {
            channel,
            generation,
            updates: updates
                .into_iter()
                .map(|v| TypingStateUpdate {
                    user: v.user,
                    active: v.active,
                })
                .collect(),
        },
        pc_store::Change::Notification { event } => Change::Notification {
            event: NotificationView {
                channel: event.channel,
                message: event.message,
                guild: event.guild,
                author: event.author,
                author_name: event.author_name,
                content: event.content,
                mentions_me: event.mentions_me,
                mentions_directly: event.mentions_directly,
                is_quiet: event.is_quiet,
                is_dm: event.is_dm,
                desktop_eligible: event.desktop_eligible,
            },
        },
        pc_store::Change::GuildEmojisChanged { guild } => Change::GuildEmojisChanged { guild },
        pc_store::Change::VoiceChannelEffect { effect } => Change::VoiceChannelEffect {
            effect: VoiceChannelEffectView {
                channel: effect.channel,
                user: effect.user,
                emoji_id: effect.emoji_id,
                emoji_name: effect.emoji_name,
                animation_type: effect.animation_type,
                animation_id: effect.animation_id,
                sound_id: effect.sound_id,
                sound_volume: effect.sound_volume,
            },
        },
        pc_store::Change::ForumPostActivity { activity } => Change::ForumPostActivity {
            activity: activity.into(),
        },
        pc_store::Change::ScheduledEventsChanged { guild } => {
            Change::ScheduledEventsChanged { guild }
        }
        pc_store::Change::TokenRefreshed { token } => Change::TokenRefreshed { token },
        pc_store::Change::SessionInvalid { reason } => Change::SessionInvalid { reason },
        pc_store::Change::AuthInvalid => Change::AuthInvalid,
    }
}

#[cfg(test)]
mod notification_projection_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn projects_missing_inherited_and_updated_settings() {
        let account = pc_account::AccountState::default();
        assert!(!project_channel_notifications(&account.snapshot(), 1, 2).known);
        account.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","message_notifications":1,"muted":false,"channel_overrides":[]})).unwrap();
        let inherited = project_channel_notifications(&account.snapshot(), 1, 2);
        assert!(inherited.known);
        assert_eq!(inherited.message_notifications, None);
        assert_eq!(inherited.guild_message_notifications, Some(1));
        account.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","message_notifications":99,"muted":true}]})).unwrap();
        let updated = project_channel_notifications(&account.snapshot(), 1, 2);
        assert_eq!(updated.message_notifications, Some(99));
        assert_eq!(updated.muted, Some(true));
        assert_eq!(updated.guild_muted, Some(false));
    }

    #[test]
    fn projects_the_channel_mute_window() {
        let account = pc_account::AccountState::default();
        account.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","muted":true,"mute_config":{"selected_time_window":3600,"end_time":"2024-05-01T12:00:00+00:00"},"suppress_everyone":true,"suppress_roles":false}]})).unwrap();
        let view = project_channel_notifications(&account.snapshot(), 1, 2);
        assert_eq!(
            view.mute_config,
            Some(ChannelMuteConfig {
                selected_time_window: 3600,
                end_time: Some("2024-05-01T12:00:00+00:00".into()),
            })
        );
        assert_eq!(view.suppress_everyone, Some(true));
        assert_eq!(view.suppress_roles, Some(false));
        account.apply_dispatch("USER_GUILD_SETTINGS_UPDATE", json!({"guild_id":"1","channel_overrides":[{"channel_id":"2","mute_config":{"selected_time_window":0,"end_time":null}}]})).unwrap();
        let cleared = project_channel_notifications(&account.snapshot(), 1, 2);
        assert_eq!(
            cleared.mute_config,
            Some(ChannelMuteConfig {
                selected_time_window: 0,
                end_time: None,
            })
        );
    }

    #[test]
    fn maps_mute_config_to_the_http_request() {
        let mapped = channel_mute_config(ChannelMuteConfig {
            selected_time_window: 3600,
            end_time: Some("2024-05-01T12:00:00+00:00".into()),
        });
        assert_eq!(mapped.selected_time_window, 3600);
        assert_eq!(
            mapped.end_time.as_deref(),
            Some("2024-05-01T12:00:00+00:00")
        );
        assert_eq!(
            channel_mute_config(ChannelMuteConfig::default()),
            pc_http::ChannelMuteConfig::default()
        );
    }
}

#[cfg(test)]
mod channel_bridge_tests {
    use super::*;
    use serde_json::json;

    #[tokio::test]
    async fn sparse_delete_invalidates_after_projection_and_coalesces() {
        let account = pc_account::AccountState::default();
        account.apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2","channels":[{"id":"3","type":99,"position":-1,"name":"old"}]}]})).unwrap();
        let hub = pc_store::ChangeHub::default();
        for (kind, data) in [
            ("CHANNEL_UPDATE", json!({"id":"3","name":"new"})),
            ("CHANNEL_DELETE", json!({"id":"3"})),
        ] {
            let guild = channel_change_guild(&account, kind, &data).unwrap();
            account.apply_dispatch(kind, data).unwrap();
            hub.push(pc_store::Change::ChannelsChanged { guild });
        }
        let batch = hub.next().await.unwrap();
        assert_eq!(
            batch.changes,
            vec![pc_store::Change::ChannelsChanged { guild: 2 }]
        );
        assert_eq!(account.guild_channel_listing("2"), Some((vec![], true)));
        hub.push(pc_store::Change::ChannelsChanged { guild: 2 });
        hub.push(pc_store::Change::Reset);
        assert_eq!(
            hub.next().await.unwrap().changes,
            vec![pc_store::Change::Reset]
        );
    }

    #[tokio::test]
    async fn visibility_projection_and_invalidation_follow_permission_changes() {
        let account = pc_account::AccountState::default();
        account.apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2","owner_id":"9","roles":[{"id":"2","permissions":"1024"}],"members":[{"user":{"id":"1"},"roles":[]}],"channels":[{"id":"3","type":0,"permission_overwrites":[]},{"id":"4","type":12,"parent_id":"3"}]}]})).unwrap();
        let read = || project_channel_visibilities(&account, 2).unwrap();
        assert_eq!(
            read().iter().map(|v| v.visibility).collect::<Vec<_>>(),
            vec![ChannelVisibility::Allowed, ChannelVisibility::Unknown]
        );
        assert!(project_channel_visibilities(&account, 99).is_none());
        let hub = pc_store::ChangeHub::default();
        for (kind, data, expected) in [
            (
                "GUILD_MEMBER_UPDATE",
                json!({"guild_id":"2","user":{"id":"8"},"roles":[]}),
                false,
            ),
            (
                "GUILD_MEMBER_UPDATE",
                json!({"guild_id":"2","user":{"id":"1"},"nick":"x"}),
                false,
            ),
            (
                "GUILD_MEMBER_LIST_UPDATE",
                json!({"guild_id":"2","ops":[{"op":"UPDATE","index":0,"item":{"member":{"user":{"id":"1"},"roles":null}}}]}),
                true,
            ),
            (
                "GUILD_ROLE_UPDATE",
                json!({"guild_id":"2","role":{"id":"2","permissions":"0"}}),
                true,
            ),
            (
                "CHANNEL_UPDATE",
                json!({"id":"3","permission_overwrites":null}),
                true,
            ),
            ("GUILD_UPDATE", json!({"id":"2","owner_id":null}), true),
        ] {
            let guild = channel_change_guild(&account, kind, &data);
            assert_eq!(guild.is_some(), expected);
            account.apply_dispatch(kind, data).unwrap();
            if let Some(guild) = guild {
                hub.push(pc_store::Change::ChannelsChanged { guild });
            }
        }
        assert_eq!(
            hub.next().await.unwrap().changes,
            vec![pc_store::Change::ChannelsChanged { guild: 2 }]
        );
        assert_eq!(read()[0].visibility, ChannelVisibility::Unknown);
        account
            .apply_ready(json!({"guilds":[{"id":"2","channels":[{"id":"3","type":0}]}]}))
            .unwrap();
        assert_eq!(read()[0].visibility, ChannelVisibility::Unknown);
        assert!(!account.guild_channel_listing("2").unwrap().0.is_empty());
    }

    #[test]
    fn listing_distinguishes_absence_partial_and_supplied_empty() {
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2"},{"id":"4","channels":[]}]}))
            .unwrap();
        assert!(account.guild_channel_listing("9").is_none());
        assert_eq!(account.guild_channel_listing("2"), Some((vec![], false)));
        assert_eq!(account.guild_channel_listing("4"), Some((vec![], true)));
        account.apply_dispatch("THREAD_CREATE", json!({"id":"3","guild_id":"2","type":999,"position":-2,"parent_id":"8","thread_metadata":{"archived":false}})).unwrap();
        account
            .apply_dispatch("THREAD_UPDATE", json!({"id":"3","topic":"topic"}))
            .unwrap();
        let (channels, received) = account.guild_channel_listing("2").unwrap();
        assert!(!received);
        let projected = project_guild_channel(channels[0].clone()).unwrap();
        assert_eq!(projected.kind, Some(999));
        assert_eq!(projected.position, Some(-2));
        assert_eq!(projected.parent_id, Some(8));
        assert_eq!(projected.thread_metadata.unwrap().archived, Some(false));
        account
            .apply_dispatch("GUILD_CREATE", json!({"id":"2","channels":[]}))
            .unwrap();
        assert!(account.guild_channel_listing("2").unwrap().1);
        account
            .apply_dispatch("GUILD_DELETE", json!({"id":"2"}))
            .unwrap();
        assert!(account.guild_channel_listing("2").is_none());
        account
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"4"}]}))
            .unwrap();
        assert_eq!(account.guild_channel_listing("4"), Some((vec![], false)));
    }

    #[test]
    fn thread_membership_events_refresh_the_channel_list_and_project_the_member() {
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2","channels":[
                {"id":"3","type":0},
                {"id":"4","type":11,"parent_id":"3"}
            ]}]}))
            .unwrap();
        let read = || {
            let (channels, _) = account.guild_channel_listing("2").unwrap();
            project_guild_channel(channels.into_iter().find(|c| c.id == "4").expect("thread"))
                .unwrap()
        };
        assert!(read().thread_member.is_none());
        let join = json!({"id":"4","guild_id":"2","user_id":"1",
                          "join_timestamp":"2026-01-01T00:00:00Z"});
        assert_eq!(
            channel_change_guild(&account, "THREAD_MEMBER_UPDATE", &join),
            Some(2)
        );
        account
            .apply_dispatch("THREAD_MEMBER_UPDATE", join)
            .unwrap();
        let member = read().thread_member.unwrap();
        assert_eq!(member.user_id, Some(1));
        assert_eq!(
            member.join_timestamp.as_deref(),
            Some("2026-01-01T00:00:00Z")
        );
        let leave = json!({"id":"4","guild_id":"2","removed_member_ids":["1"]});
        assert_eq!(
            channel_change_guild(&account, "THREAD_MEMBERS_UPDATE", &leave),
            Some(2)
        );
        account
            .apply_dispatch("THREAD_MEMBERS_UPDATE", leave)
            .unwrap();
        assert!(read().thread_member.is_none());
    }

    #[test]
    fn permission_overwrite_projection_skips_unparseable_targets() {
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2","channels":[
                {"id":"3","type":0,"permission_overwrites":[
                    {"id":"2","type":0,"allow":"1024","deny":"0"},
                    {"id":"1","type":1,"deny":"2048"},
                    {"id":"role","type":0,"allow":"1"}
                ]},
                {"id":"4","type":0}
            ]}]}))
            .unwrap();
        assert_eq!(
            project_permission_overwrites(&account, 3).unwrap(),
            vec![
                PermissionOverwriteView {
                    target: 2,
                    kind: 0,
                    allow: Some("1024".into()),
                    deny: Some("0".into()),
                },
                PermissionOverwriteView {
                    target: 1,
                    kind: 1,
                    allow: None,
                    deny: Some("2048".into()),
                },
            ]
        );
        // Not known is not the same as none, or an editor would save over what it cannot see.
        assert_eq!(project_permission_overwrites(&account, 4), None);
        assert_eq!(project_permission_overwrites(&account, 99), None);
        account
            .apply_dispatch(
                "CHANNEL_UPDATE",
                json!({"id":"4","guild_id":"2","permission_overwrites":[]}),
            )
            .unwrap();
        assert_eq!(project_permission_overwrites(&account, 4), Some(vec![]));
    }
}

#[cfg(test)]
mod narrow_compatibility_tests {
    use super::*;
    #[test]
    fn only_fully_represented_events_suppress_fallback() {
        let users = vec![pc_store::Change::UsersChanged {
            ids: vec![1],
            all: false,
        }];
        let private = vec![pc_store::Change::PrivateChannelsChanged];
        let calls = vec![pc_store::Change::CallsChanged];
        assert!(narrow_event_fully_represented("PRESENCE_UPDATE", &users));
        assert!(!narrow_event_fully_represented("PRESENCE_UPDATE", &[]));
        assert!(narrow_event_fully_represented("CHANNEL_DELETE", &private));
        for kind in ["CALL_CREATE", "CALL_UPDATE", "CALL_DELETE"] {
            assert!(narrow_event_fully_represented(kind, &calls));
            assert!(!narrow_event_fully_represented(kind, &private));
        }
        for kind in [
            "RELATIONSHIP_ADD",
            "RELATIONSHIP_UPDATE",
            "RELATIONSHIP_REMOVE",
            "GUILD_MEMBER_UPDATE",
            "READY_SUPPLEMENTAL",
            "USER_SETTINGS_UPDATE",
            "GUILD_UPDATE",
            "UNKNOWN",
        ] {
            assert!(!narrow_event_fully_represented(kind, &users));
            assert!(!narrow_event_fully_represented(kind, &private));
        }
    }

    #[test]
    fn ready_supplemental_without_voice_states_is_narrow() {
        let account = pc_account::AccountState::default();
        account
            .apply_ready(serde_json::json!({"user":{"id":"1"}}))
            .unwrap();
        let plain = serde_json::json!({"merged_presences":{"friends":[]},"lazy_private_channels":[{"id":"9","type":1}],"guilds":[{"id":"2","voice_states":[]}]});
        let changes = account_delta(&account, "READY_SUPPLEMENTAL", &plain);
        assert!(ready_supplemental_represented(&plain, &changes));
        let voice = serde_json::json!({"guilds":[{"id":"2","voice_states":[{"user_id":"3","channel_id":"4"}]}]});
        let changes = account_delta(&account, "READY_SUPPLEMENTAL", &voice);
        assert!(!ready_supplemental_represented(&voice, &changes));
    }
}

#[cfg(test)]
mod bulk_delete_bridge_tests {
    use super::*;
    use std::sync::Mutex;

    struct DeleteHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for DeleteHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 204,
                headers: vec![],
                body: vec![],
            })
        }
    }

    struct Ws;

    #[async_trait::async_trait]
    impl WsTransport for Ws {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            unreachable!("offline bulk-delete fixture must not connect")
        }
    }

    fn client_with(http: Arc<dyn HttpTransport>) -> Arc<PaneClient> {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http,
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
    }

    fn offline_client() -> Arc<PaneClient> {
        client_with(Arc::new(DeleteHttp {
            requests: Mutex::new(Vec::new()),
        }))
    }

    #[tokio::test]
    async fn clearing_the_member_list_does_not_invalidate_the_account() {
        let client = offline_client();
        client.select_member_list(2, 3);
        assert_eq!(
            client.hub.next().await.unwrap().changes,
            vec![pc_store::Change::MemberListChanged { guild: 2 }]
        );
        client.clear_member_list();
        client.hub.push(pc_store::Change::CallsChanged);
        assert_eq!(
            client.hub.next().await.unwrap().changes,
            vec![pc_store::Change::CallsChanged]
        );
    }

    #[test]
    fn lightweight_getters_read_without_projecting_the_account() {
        let client = offline_client();
        assert_eq!(client.current_user_id(), None);
        client
            .account
            .apply_ready(serde_json::json!({
                "user":{"id":"1"},
                "notes":{"7":"seven","3":"three"},
                "guild_folders":[],
                "guilds":[
                    {"id":"20","channels":[{"id":"201","type":0,"name":"b","position":1},{"id":"200","type":4,"name":"cat","position":0}]},
                    {"id":"10","channels":[{"id":"101","type":0,"name":"a","topic":"t","parent_id":"100"}]}
                ]
            }))
            .unwrap();
        assert_eq!(client.current_user_id(), Some(1));
        assert_eq!(
            client.projected_user_notes(),
            vec![
                UserNoteView {
                    user_id: 3,
                    note: "three".into()
                },
                UserNoteView {
                    user_id: 7,
                    note: "seven".into()
                },
            ]
        );
        assert_eq!(
            client.projected_user_notes(),
            client.account_projection().notes
        );
        let channels = client.quick_switcher_channels();
        let ids: Vec<(u64, u64)> = channels
            .iter()
            .map(|c| (c.guild_id, c.channel_id))
            .collect();
        assert_eq!(ids, [(10, 101), (20, 200), (20, 201)]);
        assert_eq!(channels[0].topic.as_deref(), Some("t"));
        assert_eq!(channels[0].parent_id, Some(100));
        assert_eq!(client.channel_read_states(vec![101, 999]).unwrap().len(), 2);
    }

    #[tokio::test]
    async fn bulk_delete_sends_every_id_and_reports_the_count() {
        let http = Arc::new(DeleteHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with(http.clone());
        let count = client
            .bulk_delete_messages(10, vec![11, 12, 13])
            .await
            .unwrap();
        assert_eq!(count, 3);
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "POST");
        assert!(
            requests[0]
                .url
                .ends_with("/channels/10/messages/bulk-delete")
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"messages": ["11", "12", "13"]})
        );
    }

    #[tokio::test]
    async fn bulk_delete_rejects_bad_input_before_transport() {
        let http = Arc::new(DeleteHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with(http.clone());
        assert!(matches!(
            client.bulk_delete_messages(10, vec![11]).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.bulk_delete_messages(10, vec![11, 11]).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.bulk_delete_messages(0, vec![11, 12]).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(http.requests.lock_recover().is_empty());
    }
}

#[cfg(test)]
mod reaction_user_tests {
    use super::*;
    struct ReactionHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for ReactionHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: r#"[{"id":"2","username":"two","global_name":"Two","avatar":"a1b2c3"},{"id":"3","username":"three","bot":true}]"#
                    .as_bytes()
                    .to_vec(),
            })
        }
    }
    struct Ws;
    #[async_trait::async_trait]
    impl WsTransport for Ws {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            unreachable!("offline reaction fixture must not connect")
        }
    }
    #[tokio::test]
    async fn reaction_users_project_and_page() {
        let http = Arc::new(ReactionHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let users = client
            .reaction_users(10, 12, "👍".into(), None, 25)
            .await
            .unwrap();
        assert_eq!(users.len(), 2);
        assert_eq!(users[0].id, 2);
        assert_eq!(users[0].display_name, "Two");
        assert_eq!(
            users[0].avatar_url.as_deref(),
            Some("https://cdn.discordapp.com/avatars/2/a1b2c3.webp?size=128")
        );
        assert_eq!(users[1].id, 3);
        assert_eq!(
            users[1].display_name, "three",
            "a missing global name falls back"
        );
        assert!(users[1].bot);
        assert!(matches!(
            client.reaction_users(0, 12, "👍".into(), None, 25).await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(
            requests.len(),
            1,
            "rejected input never reaches the transport"
        );
        assert_eq!(requests[0].method, "GET");
        assert!(
            requests[0]
                .url
                .ends_with("/channels/10/messages/12/reactions/%F0%9F%91%8D?limit=25")
        );
    }
}

#[cfg(test)]
mod live_stream_badge_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn stream_start_and_stop_refresh_the_guild_whose_channel_shows_the_badge() {
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2","channels":[
                {"id":"3","type":2}]}]}))
            .unwrap();
        let key = json!({"stream_key":"guild:2:3:9"});
        assert_eq!(
            channel_change_guild(&account, "STREAM_CREATE", &key),
            Some(2)
        );
        assert_eq!(
            channel_change_guild(&account, "STREAM_DELETE", &key),
            Some(2)
        );
        let call = json!({"stream_key":"call:3:9"});
        assert_eq!(channel_change_guild(&account, "STREAM_CREATE", &call), None);
        assert_eq!(
            channel_change_guild(
                &account,
                "STREAM_CREATE",
                &json!({"stream_key":"guild:x:3:9"})
            ),
            None
        );
    }
}

#[cfg(test)]
mod voice_start_time_projection_tests {
    use super::*;
    use serde_json::json;

    fn account() -> pc_account::AccountState {
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2","channels":[
                {"id":"3","type":2},{"id":"4","type":2}]}]}))
            .unwrap();
        account
    }

    fn start_of(account: &pc_account::AccountState, channel: &str) -> Option<u64> {
        let (channels, _) = account.guild_channel_listing("2").unwrap();
        project_guild_channel(channels.into_iter().find(|c| c.id == channel).unwrap())
            .unwrap()
            .voice_start_time
    }

    #[test]
    fn a_start_time_update_reaches_the_projection_and_refreshes_its_guild() {
        let account = account();
        assert_eq!(start_of(&account, "3"), None);
        let update = json!({"id":"3","guild_id":"2","voice_start_time":1_700_000_000});
        assert_eq!(
            channel_change_guild(&account, "VOICE_CHANNEL_START_TIME_UPDATE", &update),
            Some(2)
        );
        account
            .apply_dispatch("VOICE_CHANNEL_START_TIME_UPDATE", update)
            .unwrap();
        assert_eq!(start_of(&account, "3"), Some(1_700_000_000));
        assert_eq!(start_of(&account, "4"), None);
    }

    #[test]
    fn channel_info_reaches_the_projection_and_refreshes_its_guild() {
        let account = account();
        let info = json!({"guild_id":"2","channels":[
            {"id":"3","voice_start_time":1_700_000_100},
            {"id":"4","voice_start_time":1_700_000_200}]});
        assert_eq!(
            channel_change_guild(&account, "CHANNEL_INFO", &info),
            Some(2)
        );
        account.apply_dispatch("CHANNEL_INFO", info).unwrap();
        assert_eq!(start_of(&account, "3"), Some(1_700_000_100));
        assert_eq!(start_of(&account, "4"), Some(1_700_000_200));
    }

    #[test]
    fn a_start_time_update_without_a_guild_falls_back_to_the_channel_owner() {
        let account = account();
        let update = json!({"id":"3","voice_start_time":7});
        assert_eq!(
            channel_change_guild(&account, "VOICE_CHANNEL_START_TIME_UPDATE", &update),
            Some(2)
        );
        // An unknown channel names no guild at all.
        assert_eq!(
            channel_change_guild(
                &account,
                "VOICE_CHANNEL_START_TIME_UPDATE",
                &json!({"id":"99","voice_start_time":7})
            ),
            None
        );
    }
}

#[cfg(test)]
mod voice_status_projection_tests {
    use super::*;
    use serde_json::json;

    fn account() -> pc_account::AccountState {
        let account = pc_account::AccountState::default();
        account
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{"id":"2","channels":[
                {"id":"3","type":2,"status":"Playing something loud"},
                {"id":"4","type":2,"status":""},
                {"id":"5","type":2}]}]}))
            .unwrap();
        account
    }

    fn status_of(account: &pc_account::AccountState, channel: &str) -> Option<String> {
        let (channels, _) = account.guild_channel_listing("2").unwrap();
        project_guild_channel(channels.into_iter().find(|c| c.id == channel).unwrap())
            .unwrap()
            .voice_status
    }

    #[test]
    fn a_status_update_reaches_the_projection_and_refreshes_its_guild() {
        let account = account();
        assert_eq!(
            status_of(&account, "3").as_deref(),
            Some("Playing something loud")
        );
        // An empty status is stored as absent, so the UI has one case to draw.
        assert_eq!(status_of(&account, "4"), None);
        assert_eq!(status_of(&account, "5"), None);
        let update = json!({"id":"5","guild_id":"2","status":"Watching a film"});
        assert_eq!(
            channel_change_guild(&account, "VOICE_CHANNEL_STATUS_UPDATE", &update),
            Some(2)
        );
        account
            .apply_dispatch("VOICE_CHANNEL_STATUS_UPDATE", update)
            .unwrap();
        assert_eq!(status_of(&account, "5").as_deref(), Some("Watching a film"));
        // Clearing arrives as an empty string and drops the line.
        account
            .apply_dispatch(
                "VOICE_CHANNEL_STATUS_UPDATE",
                json!({"id":"5","guild_id":"2","status":""}),
            )
            .unwrap();
        assert_eq!(status_of(&account, "5"), None);
    }

    #[test]
    fn a_status_update_without_a_guild_falls_back_to_the_channel_owner() {
        let account = account();
        assert_eq!(
            channel_change_guild(
                &account,
                "VOICE_CHANNEL_STATUS_UPDATE",
                &json!({"id":"3","status":"x"})
            ),
            Some(2)
        );
        assert_eq!(
            channel_change_guild(
                &account,
                "VOICE_CHANNEL_STATUS_UPDATE",
                &json!({"id":"99","status":"x"})
            ),
            None
        );
    }

    struct Ws;

    #[async_trait::async_trait]
    impl WsTransport for Ws {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            unreachable!("offline voice status fixture must not connect")
        }
    }

    struct StatusHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for StatusHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: b"{}".to_vec(),
            })
        }
    }

    #[tokio::test]
    async fn setting_a_status_puts_the_text_and_clears_it_with_an_empty_string() {
        let http = Arc::new(StatusHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
            .set_voice_channel_status(5, Some("Playing something loud".into()))
            .await
            .unwrap();
        client.set_voice_channel_status(5, None).await.unwrap();
        // Over-long input is refused before it reaches the transport.
        assert!(matches!(
            client
                .set_voice_channel_status(5, Some("x".repeat(501)))
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 2, "rejected input never reaches the wire");
        for (index, body) in [
            json!({"status":"Playing something loud"}),
            json!({"status":""}),
        ]
        .into_iter()
        .enumerate()
        {
            assert_eq!(requests[index].method, "PUT");
            assert_eq!(
                requests[index].url,
                "https://discord.com/api/v9/channels/5/voice-status"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(requests[index].body.as_ref().unwrap())
                    .unwrap(),
                body
            );
        }
    }
}

#[cfg(test)]
mod channel_permission_tests {
    use super::*;
    use serde_json::json;

    /// `MUTE_MEMBERS` is what grants the microphone on a stage channel.
    const MUTE_MEMBERS: u64 = 1 << 22;

    struct OfflineHttp;
    #[async_trait::async_trait]
    impl HttpTransport for OfflineHttp {
        async fn send(&self, _: HttpRequest) -> Result<HttpResponse, TransportError> {
            unreachable!("offline permission fixture must not send")
        }
    }
    struct OfflineWs;
    #[async_trait::async_trait]
    impl WsTransport for OfflineWs {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            unreachable!("offline permission fixture must not connect")
        }
    }
    fn client() -> Arc<PaneClient> {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(OfflineHttp),
            Arc::new(OfflineWs),
        );
        client
            .account
            .apply_ready(json!({"user":{"id":"1"},"guilds":[{
                "id":"2","owner_id":"9",
                "roles":[{"id":"2","permissions":"0"},{"id":"3","permissions":"4194304"}],
                "members":[{"user":{"id":"1"},"roles":["3"]}],
                "channels":[{"id":"4","type":13,"permission_overwrites":[]}]
            }]}))
            .unwrap();
        client
    }

    #[test]
    fn a_channel_permission_is_read_with_overwrites_applied() {
        let client = client();
        assert_eq!(
            client.channel_permission(4, MUTE_MEMBERS),
            ChannelVisibility::Allowed
        );
        assert_eq!(
            client.channel_permission(4, 1 << 1),
            ChannelVisibility::Denied
        );
        client
            .account
            .apply_dispatch(
                "CHANNEL_UPDATE",
                json!({"id":"4","permission_overwrites":[
                    {"id":"3","type":0,"deny":"4194304","allow":"0"}]}),
            )
            .unwrap();
        assert_eq!(
            client.channel_permission(4, MUTE_MEMBERS),
            ChannelVisibility::Denied
        );
    }

    #[test]
    fn an_unknown_channel_is_unknown_never_granted() {
        let client = client();
        assert_eq!(
            client.channel_permission(99, MUTE_MEMBERS),
            ChannelVisibility::Unknown
        );
    }
}

#[cfg(test)]
mod scheduled_event_recurrence_tests {
    use super::*;

    const RECURRING: &str = r#"{"id":"7","guild_id":"5","channel_id":"3","name":"Weekly",
        "scheduled_start_time":"2026-05-01T18:00:00Z","privacy_level":2,"status":1,
        "entity_type":2,
        "recurrence_rule":{"start":"2026-05-01T18:00:00Z","end":"2026-08-01T18:00:00Z",
            "frequency":2,"interval":1,"by_weekday":[0,2],
            "by_n_weekday":[{"n":2,"day":1}],"by_month":[],"by_month_day":[],
            "by_year_day":[],"count":10},
        "guild_scheduled_event_exceptions":[
            {"event_id":"7","scheduled_start_time":"2026-05-08T18:00:00Z",
             "scheduled_end_time":"2026-05-08T20:00:00Z","is_canceled":false},
            {"event_id":"7","is_canceled":true}]}"#;

    const EXCEPTION: &str = r#"{"event_id":"7","scheduled_start_time":"2026-05-08T18:00:00Z",
        "scheduled_end_time":"2026-05-08T20:00:00Z","is_canceled":false}"#;

    struct Ws;

    #[async_trait::async_trait]
    impl WsTransport for Ws {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            unreachable!("offline recurrence fixture must not connect")
        }
    }

    struct RecurrenceHttp {
        requests: std::sync::Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for RecurrenceHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body = if request.method == "GET" {
                format!("[{EXCEPTION}]")
            } else if request.method == "DELETE" {
                "{}".to_string()
            } else {
                EXCEPTION.to_string()
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: body.into_bytes(),
            })
        }
    }

    fn client() -> (Arc<PaneClient>, Arc<RecurrenceHttp>) {
        let http = Arc::new(RecurrenceHttp {
            requests: std::sync::Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        (client, http)
    }

    #[test]
    fn a_recurring_event_projects_its_rule_and_its_exceptions() {
        let event: pc_model::ScheduledEvent = serde_json::from_str(RECURRING).unwrap();
        let view = project_scheduled_event(event);
        let rule = view
            .recurrence_rule
            .expect("a recurring event carries a rule");
        assert_eq!(rule.start, "2026-05-01T18:00:00Z");
        assert_eq!(rule.end.as_deref(), Some("2026-08-01T18:00:00Z"));
        assert_eq!(rule.frequency, 2);
        assert_eq!(rule.interval, 1);
        assert_eq!(rule.by_weekday, vec![0, 2]);
        assert_eq!(rule.by_n_weekday, vec![NWeekdayView { n: 2, day: 1 }]);
        assert_eq!(rule.count, Some(10));
        assert_eq!(view.exceptions.len(), 2);
        assert_eq!(view.exceptions[0].event_id, 7);
        assert_eq!(
            view.exceptions[0].scheduled_start_time.as_deref(),
            Some("2026-05-08T18:00:00Z")
        );
        assert!(!view.exceptions[0].is_canceled);
        // A cancelled occurrence names no time at all.
        assert_eq!(view.exceptions[1].scheduled_start_time, None);
        assert!(view.exceptions[1].is_canceled);
    }

    #[test]
    fn a_one_off_event_projects_no_rule_and_no_exceptions() {
        let event: pc_model::ScheduledEvent = serde_json::from_str(
            r#"{"id":"7","name":"Launch","privacy_level":2,"status":1,"entity_type":2}"#,
        )
        .unwrap();
        let view = project_scheduled_event(event);
        assert_eq!(view.recurrence_rule, None);
        assert!(view.exceptions.is_empty());
    }

    #[test]
    fn a_rule_survives_the_round_trip_through_the_view() {
        let rule = RecurrenceRuleView {
            start: "2026-05-01T18:00:00Z".into(),
            end: None,
            frequency: 3,
            interval: 2,
            by_weekday: vec![1],
            by_n_weekday: vec![NWeekdayView { n: -1, day: 4 }],
            by_month: vec![5],
            by_month_day: vec![-1],
            by_year_day: vec![],
            count: None,
        };
        let model = into_recurrence_rule(rule.clone());
        assert_eq!(model.frequency, 3);
        assert_eq!(model.interval, 2);
        assert_eq!(
            model.by_n_weekday,
            vec![pc_model::NWeekday { n: -1, day: 4 }]
        );
        assert_eq!(model.by_month_day, vec![-1]);
        assert_eq!(project_recurrence_rule(model), rule);
    }

    #[tokio::test]
    async fn the_exception_routes_project_and_use_the_expected_paths() {
        let (client, http) = client();
        let listed = client.guild_scheduled_event_exceptions(5, 7).await.unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].event_id, 7);
        let created = client
            .create_guild_scheduled_event_exception(
                5,
                7,
                Some("2026-05-08T18:00:00Z".into()),
                Some("2026-05-08T20:00:00Z".into()),
                false,
            )
            .await
            .unwrap();
        assert_eq!(created.event_id, 7);
        client
            .modify_guild_scheduled_event_exception(5, 7, 11, None, None, true)
            .await
            .unwrap();
        client
            .delete_guild_scheduled_event_exception(5, 7, 11)
            .await
            .unwrap();
        let requests = http.requests.lock_recover();
        assert_eq!(requests.len(), 4);
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7/exceptions"
        );
        assert_eq!(requests[1].method, "POST");
        assert_eq!(requests[2].method, "PATCH");
        assert_eq!(
            requests[2].url,
            "https://discord.com/api/v9/guilds/5/scheduled-events/7/exceptions/11"
        );
        assert_eq!(requests[3].method, "DELETE");
    }
}

#[cfg(test)]
mod profile_availability_tests {
    use super::*;

    fn project(json: serde_json::Value) -> UserProfileView {
        let wire: pc_http::UserProfileResponse = serde_json::from_value(json).unwrap();
        project_profile(wire, None)
    }

    #[test]
    fn a_missing_section_is_unavailable_and_an_empty_one_is_not() {
        let full = project(serde_json::json!({
            "user":{"id":"1","username":"a"},
            "user_profile":{"bio":"x"},
            "mutual_guilds":[], "mutual_friends":[], "connected_accounts":[]
        }));
        assert!(
            full.profile_details_available && full.mutuals_available && full.connections_available
        );
        assert!(!full.is_private);
        let partial = project(serde_json::json!({
            "user":{"id":"1","username":"a"},
            "mutual_guilds":null, "mutual_friends":[]
        }));
        assert!(!partial.profile_details_available);
        assert!(!partial.mutuals_available);
        assert!(!partial.connections_available);
    }

    #[test]
    fn the_private_flag_and_boards_reach_the_view() {
        let view = project(serde_json::json!({
            "user":{"id":"1","username":"a"},
            "user_profile":{},
            "private": true,
            "widgets":[{"data":{"type":"favorite_games","games":[{"game_id":"9"}]}}]
        }));
        assert!(view.is_private);
        assert_eq!(view.board.len(), 1);
        assert_eq!(view.board[0].games[0].game_id, 9);
    }

    #[test]
    fn the_profile_user_keeps_a_valid_server_tag() {
        let view = project(serde_json::json!({
            "user":{"id":"1","username":"a","primary_guild":{"identity_guild_id":"5","identity_enabled":true,"tag":"HI"}},
            "user_profile":{}
        }));
        assert_eq!(view.user.guild_tag.unwrap().tag, "HI");
    }
}

#[cfg(test)]
mod activity_projection_tests {
    use super::*;

    #[test]
    fn activity_images_resolve_per_source_and_spotify_exposes_its_track() {
        let spotify = pc_account::Activity {
            kind: Some(2),
            name: Some("Spotify".into()),
            details: Some("Song".into()),
            sync_id: Some("4uLU6hMCjMI75M1A2tKUQC".into()),
            assets: Some(pc_account::ActivityAssets {
                large_image: Some("spotify:ab67616d0000b273abc".into()),
                ..Default::default()
            }),
            ..Default::default()
        };
        let view = project_activity(&spotify).unwrap();
        assert_eq!(
            view.assets.unwrap().large_image.as_deref(),
            Some("https://i.scdn.co/image/ab67616d0000b273abc")
        );
        assert_eq!(
            view.spotify_track_id.as_deref(),
            Some("4uLU6hMCjMI75M1A2tKUQC")
        );

        let game = pc_account::Activity {
            kind: Some(0),
            name: Some("Game".into()),
            application_id: Some("77".into()),
            sync_id: Some("abc".into()),
            assets: Some(pc_account::ActivityAssets {
                large_image: Some("123".into()),
                small_image: Some("mp:external/x/https/a.png".into()),
                ..Default::default()
            }),
            ..Default::default()
        };
        let view = project_activity(&game).unwrap();
        let assets = view.assets.unwrap();
        assert_eq!(
            assets.large_image.as_deref(),
            Some("https://cdn.discordapp.com/app-assets/77/123.png?size=128")
        );
        assert_eq!(
            assets.small_image.as_deref(),
            Some("https://media.discordapp.net/external/x/https/a.png")
        );
        assert_eq!(view.spotify_track_id, None);
        assert_eq!(activity_image("big", Some("77")), "big");
    }
}
