//! The local Discord Rich Presence IPC server: the Unix sockets the official desktop
//! client listens on (`discord-ipc-0` … `-9` under the first of `XDG_RUNTIME_DIR`,
//! `TMPDIR`, `TMP`, `TEMP`, else `/tmp`), speaking its framing — a little-endian opcode
//! and length, then JSON — with `HANDSHAKE`, `FRAME`, `CLOSE`, `PING` and `PONG`.
//!
//! Only presence is served. `SET_ACTIVITY` is the one command answered; everything else
//! gets an `ERROR` frame, because the authenticated RPC commands (voice, guilds, chat)
//! need an OAuth authorization flow this app does not run. A connecting game's activity
//! is resolved the way the desktop client resolves it — the registered application name
//! (`GET /oauth2/applications/{id}/rpc`), uploaded asset names
//! (`GET /oauth2/applications/{id}/assets`), and external image URLs through the media
//! proxy (`POST /applications/{id}/external-assets`) — then published through the same
//! presence slot as the settings-pane custom activity, below it and above the detected
//! game, beside Spotify. Disconnecting (or clearing with a null activity) removes it.
//!
//! Wire shapes follow Discord's RPC documentation (`docs.discord.com/developers/topics/rpc`)
//! and the desktop client's own behaviour as documented by Discord Userdoccers.

use std::{
    collections::{HashMap, VecDeque},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use pc_model::locks::LockRecover;
use serde_json::{Value, json};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

use crate::{
    CoreError, PaneClient,
    presence::{CustomActivityButtonView, CustomActivityView, resolved_activity_json},
};

const OPCODE_HANDSHAKE: u32 = 0;
const OPCODE_FRAME: u32 = 1;
const OPCODE_CLOSE: u32 = 2;
const OPCODE_PING: u32 = 3;
const OPCODE_PONG: u32 = 4;

/// The largest packet accepted from a local client. Real SET_ACTIVITY frames are a few
/// hundred bytes; anything far beyond that is a misbehaving or hostile local process.
const MAX_PACKET: usize = 64 * 1024;
/// Maximum simultaneous local RPC socket connections served by one client.
const MAX_CONNECTIONS: usize = 32;
/// How long a client has to finish its handshake after connecting.
const HANDSHAKE_WAIT: Duration = Duration::from_secs(10);
/// How long asset and application lookups may take before the activity is refused.
const RESOLVE_WAIT: Duration = Duration::from_secs(15);
/// How long writing a single frame to a local client may block before dropping it.
const WRITE_WAIT: Duration = Duration::from_secs(5);
/// How long probing an existing `discord-ipc-N` socket for a live listener may wait.
const PROBE_WAIT: Duration = Duration::from_millis(500);
/// Maximum distinct application asset tables retained in memory.
const MAX_ASSET_APPS: usize = 64;
/// Cooldown before retrying a failed `/oauth2/applications/{id}/assets` lookup.
const ASSET_FAILURE_TTL: Duration = Duration::from_secs(60);

/// The signed-in user as the READY dispatch reports it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RpcUser {
    pub id: String,
    pub username: String,
    pub discriminator: String,
    pub avatar: Option<String>,
    pub bot: bool,
}

impl RpcUser {
    fn from_account_user(user: &pc_account::User) -> Option<Self> {
        let id = user.id.trim().to_string();
        if id.is_empty() || !id.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        let username = user
            .username
            .as_deref()
            .map(str::trim)
            .filter(|name| !name.is_empty())
            .unwrap_or(&id)
            .to_string();
        Some(Self {
            id,
            username,
            // Accounts migrated off discriminators report "0", as the desktop client does.
            discriminator: "0".to_string(),
            avatar: user.avatar.clone().filter(|avatar| !avatar.is_empty()),
            bot: user.bot.unwrap_or(false),
        })
    }

    pub(crate) fn current(account: &pc_account::AccountState) -> Option<Self> {
        account
            .with_snapshot(|snapshot| snapshot.current_user().and_then(RpcUser::from_account_user))
    }

    fn json(&self) -> Value {
        json!({
            "id": self.id,
            "username": self.username,
            "discriminator": self.discriminator,
            "avatar": self.avatar,
            "bot": self.bot,
        })
    }
}

/// Everything a connection handler needs from the signed-in session. The REST client
/// resolves application names and assets; `user` reads the current account projection;
/// `publish` puts the newest activity into the presence slot (or clears it).
pub struct RpcContext {
    rest: Arc<pc_http::HttpClient>,
    hub: Arc<pc_store::ChangeHub>,
    user: Arc<dyn Fn() -> Option<RpcUser> + Send + Sync>,
    publish: Arc<dyn Fn(Option<Value>) + Send + Sync>,
    /// Cleared when the server stops: handlers that finish resolving an activity
    /// afterwards must not publish into a session that is already gone.
    alive: Arc<Mutex<bool>>,
    /// Keeps a fixture client alive in tests: dropping a `PaneClient` cancels its REST
    /// client, which would fail every lookup below. Always `None` in production, where
    /// the client owns the server rather than the other way round.
    #[allow(dead_code)]
    owner: Option<Arc<PaneClient>>,
}

enum AssetCacheEntry {
    Found(Arc<HashMap<String, String>>),
    Failed(Instant),
}

enum AssetLookup {
    Found(Arc<HashMap<String, String>>),
    Failed,
}

/// The activities of the connected games, in the order they last set one. The newest
/// setter is the one shown, mirroring the desktop client when several games connect.
#[derive(Default)]
struct RpcState {
    active: Mutex<Vec<(u64, Value)>>,
    /// Uploaded asset lookup per application, bounded with negative caching for failures.
    assets: Mutex<AssetCache>,
}

#[derive(Default)]
struct AssetCache {
    entries: HashMap<u64, AssetCacheEntry>,
    order: VecDeque<u64>,
}

impl AssetCache {
    fn get(&mut self, application: u64, now: Instant) -> Option<AssetLookup> {
        match self.entries.get(&application)? {
            AssetCacheEntry::Found(map) => Some(AssetLookup::Found(map.clone())),
            AssetCacheEntry::Failed(until) => {
                if now < *until {
                    Some(AssetLookup::Failed)
                } else {
                    self.entries.remove(&application);
                    self.order.retain(|id| *id != application);
                    None
                }
            }
        }
    }

    fn insert(&mut self, application: u64, entry: AssetCacheEntry) {
        if self.entries.contains_key(&application) {
            self.order.retain(|id| *id != application);
        } else {
            while self.entries.len() >= MAX_ASSET_APPS {
                if let Some(oldest) = self.order.pop_front() {
                    self.entries.remove(&oldest);
                } else {
                    self.entries.clear();
                    break;
                }
            }
        }
        self.entries.insert(application, entry);
        self.order.push_back(application);
    }
}

impl RpcState {
    fn set(&self, connection: u64, activity: Option<Value>) {
        let mut active = self.active.lock_recover();
        active.retain(|(id, _)| *id != connection);
        if let Some(activity) = activity {
            active.push((connection, activity));
        }
    }

    fn shown(&self) -> Option<Value> {
        self.active
            .lock_recover()
            .last()
            .map(|(_, value)| value.clone())
    }

    fn remove(&self, connection: u64) {
        self.active
            .lock_recover()
            .retain(|(id, _)| *id != connection);
    }

    fn cached_assets(&self, application: u64) -> Option<AssetLookup> {
        self.assets.lock_recover().get(application, Instant::now())
    }

    fn cache_assets(&self, application: u64, map: Arc<HashMap<String, String>>) {
        self.assets
            .lock_recover()
            .insert(application, AssetCacheEntry::Found(map));
    }

    fn cache_assets_failure(&self, application: u64) {
        self.assets.lock_recover().insert(
            application,
            AssetCacheEntry::Failed(Instant::now() + ASSET_FAILURE_TTL),
        );
    }
}

fn snowflake(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 20
        && value.bytes().all(|b| b.is_ascii_digit())
        && value.parse::<u64>().is_ok_and(|id| id > 0)
}

/// Keeps partial framing across reads: a header or payload can arrive in pieces.
#[derive(Default)]
struct Packets {
    header: [u8; 8],
    header_read: usize,
    payload: Vec<u8>,
    payload_read: usize,
}

impl Packets {
    async fn read<S>(&mut self, stream: &mut S) -> Result<(u32, Vec<u8>), String>
    where
        S: AsyncRead + Unpin,
    {
        while self.header_read < self.header.len() {
            let read = stream
                .read(&mut self.header[self.header_read..])
                .await
                .map_err(|error| error.to_string())?;
            if read == 0 {
                return Err("RPC client disconnected".to_string());
            }
            self.header_read += read;
        }
        let opcode = u32::from_le_bytes(self.header[..4].try_into().unwrap());
        let size = u32::from_le_bytes(self.header[4..].try_into().unwrap()) as usize;
        if size > MAX_PACKET {
            return Err("RPC packet too large".to_string());
        }
        self.payload.resize(size, 0);
        while self.payload_read < size {
            let read = stream
                .read(&mut self.payload[self.payload_read..])
                .await
                .map_err(|error| error.to_string())?;
            if read == 0 {
                return Err("RPC client disconnected".to_string());
            }
            self.payload_read += read;
        }
        self.header_read = 0;
        self.payload_read = 0;
        Ok((opcode, std::mem::take(&mut self.payload)))
    }
}

async fn write_frame_with_timeout<S>(
    stream: &mut S,
    opcode: u32,
    payload: &[u8],
    wait: Duration,
) -> Result<(), String>
where
    S: AsyncWrite + Unpin,
{
    let mut frame = Vec::with_capacity(8 + payload.len());
    frame.extend_from_slice(&opcode.to_le_bytes());
    frame.extend_from_slice(&(payload.len() as u32).to_le_bytes());
    frame.extend_from_slice(payload);
    tokio::time::timeout(wait, stream.write_all(&frame))
        .await
        .map_err(|_| "RPC write timed out".to_string())?
        .map_err(|error| error.to_string())
}

async fn write_frame<S>(stream: &mut S, opcode: u32, payload: &[u8]) -> Result<(), String>
where
    S: AsyncWrite + Unpin,
{
    write_frame_with_timeout(stream, opcode, payload, WRITE_WAIT).await
}

async fn send_json<S>(stream: &mut S, opcode: u32, value: &Value) -> Result<(), String>
where
    S: AsyncWrite + Unpin,
{
    write_frame(stream, opcode, value.to_string().as_bytes()).await
}

fn error_frame(cmd: &Value, nonce: &Value, code: i64, message: &str) -> Value {
    json!({
        "cmd": cmd,
        "nonce": nonce,
        "evt": "ERROR",
        "data": {"code": code, "message": message.chars().take(256).collect::<String>()},
    })
}

/// Normalizes one image address a game gave for an asset field. A returned `Some` is the
/// value the draft carries: an asset id after lookup, an `mp:` key as sent, or an HTTPS
/// URL the media proxy still has to resolve. `None` drops the image (its hover text goes
/// with it in the draft, exactly as an unknown uploaded name behaves on the desktop).
fn classify_image(value: &str, assets: Option<&HashMap<String, String>>) -> Option<String> {
    let value = value.trim();
    if value.is_empty() {
        return None;
    }
    if value.starts_with("mp:") && value.len() <= 512 {
        return Some(value.to_string());
    }
    if snowflake(value) {
        return Some(value.to_string());
    }
    if is_url_like(value) {
        return https_url(value);
    }
    // A bare name is an uploaded asset key; without a lookup answer it cannot be shown.
    assets.and_then(|map| map.get(value)).cloned()
}

/// Whether an asset value is meant as an address rather than an uploaded asset name.
fn is_url_like(value: &str) -> bool {
    value.starts_with("http://") || value.starts_with("https://") || value.contains('/')
}

/// Turns an address a game gave into the HTTPS URL the media-proxy route accepts. Bare
/// `host/path` addresses (which the embedded SDK accepts) gain the scheme; anything with
/// whitespace, controls, or an over-long body is not a usable image address.
fn https_url(value: &str) -> Option<String> {
    if value.len() > 512 || value.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return None;
    }
    if let Some(rest) = value.strip_prefix("https://") {
        let host = rest.split('/').next().unwrap_or_default();
        return (!host.is_empty() && !host.contains('@')).then(|| value.to_string());
    }
    if let Some(rest) = value.strip_prefix("http://") {
        let host = rest.split('/').next().unwrap_or_default();
        return (!host.is_empty() && !host.contains('@')).then(|| format!("https://{rest}"));
    }
    // A bare host/path: a dot must appear before the first slash.
    let host = value.split('/').next().unwrap_or_default();
    (value.contains('/') && host.contains('.') && !host.contains('@'))
        .then(|| format!("https://{value}"))
}

fn text_field(input: &Value, key: &str) -> Result<Option<String>, String> {
    match input.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(value) => value
            .as_str()
            .map(|text| Some(text.to_string()))
            .ok_or_else(|| format!("invalid {key}")),
    }
}

/// RPC timestamps arrive in seconds; some modern SDKs already send milliseconds.
fn timestamp_ms(value: &Value) -> Result<i64, String> {
    let raw = value
        .as_i64()
        .ok_or_else(|| "invalid timestamp".to_string())?;
    if raw <= 0 {
        return Err("invalid timestamp".to_string());
    }
    if raw < 1_000_000_000_000 {
        raw.checked_mul(1000)
            .ok_or_else(|| "invalid timestamp".to_string())
    } else {
        Ok(raw)
    }
}

/// Converts one SET_ACTIVITY activity object into the wire shape the gateway slot stores,
/// resolving names and URLs through the maps the caller fetched. Fields Discord does not
/// take from a game (a spoofed `application_id`, injected `metadata`, `id`) are dropped.
fn normalize_activity(
    input: &Value,
    application: u64,
    application_name: &str,
    assets: Option<&HashMap<String, String>>,
) -> Result<(CustomActivityView, Value), String> {
    let input = input
        .as_object()
        .ok_or_else(|| "activity must be an object".to_string())?;
    let kind = match input.get("type") {
        None | Some(Value::Null) => 0_u64,
        Some(value) => value
            .as_u64()
            .ok_or_else(|| "invalid activity type".to_string())?,
    };
    if !matches!(kind, 0 | 1 | 2 | 3 | 5) {
        return Err("unsupported activity type".to_string());
    }
    let name = match input.get("name") {
        None | Some(Value::Null) => {
            if application_name.is_empty() || application_name.chars().count() > 128 {
                return Err("invalid name".to_string());
            }
            application_name.to_string()
        }
        Some(value) => {
            let name = value.as_str().ok_or_else(|| "invalid name".to_string())?;
            if name.is_empty() || name.chars().count() > 128 {
                return Err("invalid name".to_string());
            }
            name.to_string()
        }
    };
    let (start_ms, end_ms) = match input.get("timestamps").filter(|value| !value.is_null()) {
        None => (None, None),
        Some(value) => {
            let stamps = value
                .as_object()
                .ok_or_else(|| "invalid timestamps".to_string())?;
            let start = match stamps.get("start") {
                None | Some(Value::Null) => None,
                Some(value) => Some(timestamp_ms(value)?),
            };
            let end = match stamps.get("end") {
                None | Some(Value::Null) => None,
                Some(value) => Some(timestamp_ms(value)?),
            };
            (start, end)
        }
    };
    let (large_image, large_text, small_image, small_text) =
        match input.get("assets").filter(|value| !value.is_null()) {
            None => (None, None, None, None),
            Some(value) => {
                let pictures = value
                    .as_object()
                    .ok_or_else(|| "invalid assets".to_string())?;
                let image = |key: &str| -> Result<Option<String>, String> {
                    match pictures.get(key) {
                        None | Some(Value::Null) => Ok(None),
                        Some(value) => {
                            let text = value
                                .as_str()
                                .ok_or_else(|| "asset must be text".to_string())?;
                            Ok(classify_image(text, assets))
                        }
                    }
                };
                (
                    image("large_image")?,
                    text_field(&Value::Object(pictures.clone()), "large_text")?,
                    image("small_image")?,
                    text_field(&Value::Object(pictures.clone()), "small_text")?,
                )
            }
        };
    let buttons = match input.get("buttons").filter(|value| !value.is_null()) {
        None => Vec::new(),
        Some(value) => {
            let buttons = value
                .as_array()
                .ok_or_else(|| "invalid buttons".to_string())?;
            if buttons.len() > 2 {
                return Err("at most two buttons".to_string());
            }
            let mut parsed = Vec::new();
            for button in buttons {
                let label = button
                    .get("label")
                    .and_then(Value::as_str)
                    .filter(|label| !label.is_empty() && label.chars().count() <= 32)
                    .ok_or_else(|| "invalid button label".to_string())?;
                let url_raw = button
                    .get("url")
                    .and_then(Value::as_str)
                    .ok_or_else(|| "invalid button URL".to_string())?;
                let url = https_url(url_raw).ok_or_else(|| "invalid button URL".to_string())?;
                parsed.push(CustomActivityButtonView {
                    label: label.to_string(),
                    url,
                });
            }
            parsed
        }
    };
    let (party_current, party_max, party_id) =
        match input.get("party").filter(|value| !value.is_null()) {
            None => (None, None, None),
            Some(value) => {
                let id = match value.get("id") {
                    None | Some(Value::Null) => None,
                    Some(id) => {
                        let text = id.as_str().ok_or_else(|| "invalid party id".to_string())?;
                        if text.is_empty() || text.chars().count() > 128 {
                            return Err("invalid party id".to_string());
                        }
                        Some(text.to_string())
                    }
                };
                let (current, max) = match value.get("size") {
                    None | Some(Value::Null) => (None, None),
                    Some(size) => {
                        let pair = size
                            .as_array()
                            .ok_or_else(|| "invalid party size".to_string())?;
                        let current = pair.first().and_then(Value::as_u64);
                        let max = pair.get(1).and_then(Value::as_u64);
                        match (current, max) {
                            (Some(current), Some(max))
                                if max > 0
                                    && current <= max
                                    && current <= u32::MAX as u64
                                    && max <= u32::MAX as u64 =>
                            {
                                (Some(current as u32), Some(max as u32))
                            }
                            _ => return Err("invalid party size".to_string()),
                        }
                    }
                };
                (current, max, id)
            }
        };
    let secrets = match input.get("secrets").filter(|value| !value.is_null()) {
        None => None,
        Some(value) => {
            let source = value
                .as_object()
                .ok_or_else(|| "invalid secrets".to_string())?;
            let mut kept = serde_json::Map::new();
            for key in ["join", "spectate", "match"] {
                if let Some(secret) = source.get(key) {
                    let text = secret
                        .as_str()
                        .filter(|text| !text.is_empty() && text.chars().count() <= 128)
                        .ok_or_else(|| "invalid secret".to_string())?;
                    kept.insert(key.to_string(), json!(text));
                }
            }
            (!kept.is_empty()).then_some(Value::Object(kept))
        }
    };
    let url_field = |key: &str| -> Result<Option<String>, String> {
        match input.get(key) {
            None | Some(Value::Null) => Ok(None),
            Some(value) => {
                let text = value.as_str().ok_or_else(|| format!("invalid {key}"))?;
                if text.len() > 256 {
                    return Err(format!("invalid {key}"));
                }
                Ok(https_url(text))
            }
        }
    };
    let instance = match input.get("instance") {
        None | Some(Value::Null) => None,
        Some(value) => Some(
            value
                .as_bool()
                .ok_or_else(|| "invalid instance".to_string())?,
        ),
    };
    let status_display_type = match input.get("status_display_type") {
        None | Some(Value::Null) => None,
        Some(value) => {
            let number = value
                .as_u64()
                .filter(|number| *number <= 2)
                .ok_or_else(|| "invalid status_display_type".to_string())?;
            Some(number)
        }
    };
    let details = text_field(&Value::Object(input.clone()), "details")?;
    let state = text_field(&Value::Object(input.clone()), "state")?;
    for (label, text) in [("details", &details), ("state", &state)] {
        if let Some(text) = text
            && (text.chars().count() > 128 || text.chars().any(char::is_control))
        {
            return Err(format!("invalid {label}"));
        }
    }
    let draft = CustomActivityView {
        kind: kind as u8,
        name,
        application_id: Some(application),
        details,
        state,
        url: text_field(&Value::Object(input.clone()), "url")?,
        start_ms,
        end_ms,
        large_image,
        large_text,
        small_image,
        small_text,
        buttons,
        party_current,
        party_max,
    };
    let mut extra = serde_json::Map::new();
    if let Some(id) = party_id {
        extra.insert("party_id".to_string(), json!(id));
    }
    if let Some(secrets) = secrets {
        extra.insert("secrets".to_string(), secrets);
    }
    if let Some(instance) = instance {
        extra.insert("instance".to_string(), json!(instance));
    }
    if let Some(url) = url_field("state_url")? {
        extra.insert("state_url".to_string(), json!(url));
    }
    if let Some(url) = url_field("details_url")? {
        extra.insert("details_url".to_string(), json!(url));
    }
    if let Some(display) = status_display_type {
        extra.insert("status_display_type".to_string(), json!(display));
    }
    Ok((draft, Value::Object(extra)))
}

/// Adds the fields the shared custom-activity builder cannot carry (party id, secrets,
/// instance, and the two URL fields) after validating them in `normalize_activity`.
fn with_extra_fields(mut activity: Value, extra: Value) -> Value {
    let Some(extra) = extra.as_object() else {
        return activity;
    };
    for (key, value) in extra {
        match key.as_str() {
            "party_id" => {
                activity["party"]["id"] = value.clone();
            }
            "secrets" | "instance" | "state_url" | "details_url" | "status_display_type" => {
                activity[key] = value.clone();
            }
            _ => {}
        }
    }
    activity
}

async fn resolve_activity(
    ctx: &RpcContext,
    state: &RpcState,
    application: u64,
    application_name: &str,
    input: &Value,
) -> Result<Value, String> {
    // A named (non-id, non-URL) asset needs the application's uploaded-asset list; fetch
    // it once per application and only when such a name is actually present.
    let needs_assets = input
        .get("assets")
        .and_then(Value::as_object)
        .is_some_and(|assets| {
            ["large_image", "small_image"].iter().any(|key| {
                assets
                    .get(*key)
                    .and_then(Value::as_str)
                    .is_some_and(|text| {
                        let text = text.trim();
                        !text.is_empty()
                            && !text.starts_with("mp:")
                            && !snowflake(text)
                            && https_url(text).is_none()
                    })
            })
        });
    let assets = if needs_assets {
        match state.cached_assets(application) {
            Some(AssetLookup::Found(cached)) => Some(cached),
            Some(AssetLookup::Failed) => {
                return Err("application assets temporarily unavailable".to_string());
            }
            None => {
                let fetched =
                    tokio::time::timeout(RESOLVE_WAIT, ctx.rest.application_assets(application))
                        .await
                        .map_err(|_| {
                            state.cache_assets_failure(application);
                            "application assets timed out".to_string()
                        })?
                        .map_err(|error| {
                            state.cache_assets_failure(application);
                            error.to_string()
                        })?;
                let map: Arc<HashMap<String, String>> = Arc::new(fetched.into_iter().collect());
                state.cache_assets(application, map.clone());
                Some(map)
            }
        }
    } else {
        None
    };
    let (draft, extra) =
        normalize_activity(input, application, application_name, assets.as_deref())?;
    // The streaming URL must be HTTPS like every other link the presence carries; a bare
    // or http address from the game is upgraded the same way button URLs are.
    let mut draft = draft;
    if let Some(url) = draft.url.clone() {
        draft.url = https_url(&url).or(Some(url));
    }
    let built = tokio::time::timeout(
        RESOLVE_WAIT,
        resolved_activity_json(&ctx.rest, &ctx.hub, &draft),
    )
    .await
    .map_err(|_| "activity resolution timed out".to_string())?
    .map_err(|error| error.to_string())?;
    Ok(with_extra_fields(built, extra))
}

fn publish(ctx: &RpcContext, state: &RpcState) {
    // A handler that resolves late (after stop) drops its result instead of
    // resurrecting an activity the shutdown already cleared.
    let alive = ctx.alive.lock_recover();
    if !*alive {
        return;
    }
    let shown = state.shown();
    (ctx.publish)(shown);
}

/// One connected game. Reads the handshake, answers READY with the current user, then
/// serves PING/PONG and SET_ACTIVITY until the client closes or disconnects. Leaving —
/// by CLOSE, by EOF, or by an error — always drops this connection's activity.
async fn handle_connection<S>(
    stream: S,
    ctx: Arc<RpcContext>,
    state: Arc<RpcState>,
    connection: u64,
) where
    S: AsyncRead + AsyncWrite + Unpin + Send + 'static,
{
    let (mut input, mut output) = tokio::io::split(stream);
    let mut packets = Packets::default();
    let handshake = async {
        let (opcode, payload) = packets.read(&mut input).await?;
        if opcode != OPCODE_HANDSHAKE {
            return Err("invalid RPC handshake".to_string());
        }
        let value: Value =
            serde_json::from_slice(&payload).map_err(|_| "invalid RPC handshake".to_string())?;
        let version_ok = value
            .get("v")
            .is_some_and(|version| version.as_u64() == Some(1) || version.as_str() == Some("1"));
        let client_id = value
            .get("client_id")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string();
        if !version_ok || !snowflake(&client_id) {
            return Err("invalid RPC handshake".to_string());
        }
        Ok(client_id.parse::<u64>().unwrap_or_default())
    };
    let application = match tokio::time::timeout(HANDSHAKE_WAIT, handshake).await {
        Ok(Ok(application)) => application,
        _ => {
            let _ = send_json(
                &mut output,
                OPCODE_CLOSE,
                &json!({"code": 4000, "message": "Invalid RPC handshake"}),
            )
            .await;
            return;
        }
    };
    let Some(user) = (ctx.user)() else {
        let _ = send_json(
            &mut output,
            OPCODE_CLOSE,
            &json!({"code": 4000, "message": "Not signed in"}),
        )
        .await;
        return;
    };
    let application_name = match tokio::time::timeout(
        RESOLVE_WAIT,
        ctx.rest.rpc_application_name(application),
    )
    .await
    {
        Ok(Ok(name)) => name,
        _ => {
            let _ = send_json(
                &mut output,
                OPCODE_CLOSE,
                &json!({"code": 4000, "message": "Unknown application"}),
            )
            .await;
            return;
        }
    };
    let ready = json!({
        "cmd": "DISPATCH",
        "evt": "READY",
        "nonce": null,
        "data": {
            "v": 1,
            "config": {
                "cdn_host": "cdn.discordapp.com",
                "api_endpoint": "//discord.com/api",
                "environment": "production"
            },
            "user": user.json(),
        },
    });
    if send_json(&mut output, OPCODE_FRAME, &ready).await.is_err() {
        return;
    }

    loop {
        let (opcode, payload) = match packets.read(&mut input).await {
            Ok(packet) => packet,
            Err(_) => break,
        };
        match opcode {
            OPCODE_CLOSE => break,
            OPCODE_PING => {
                if write_frame(&mut output, OPCODE_PONG, &payload)
                    .await
                    .is_err()
                {
                    break;
                }
                continue;
            }
            OPCODE_PONG => continue,
            OPCODE_FRAME => {}
            _ => break,
        }
        let packet: Value = match serde_json::from_slice(&payload) {
            Ok(value) => value,
            Err(_) => {
                if send_json(
                    &mut output,
                    OPCODE_FRAME,
                    &error_frame(&Value::Null, &Value::Null, 4000, "invalid RPC payload"),
                )
                .await
                .is_err()
                {
                    break;
                }
                continue;
            }
        };
        let cmd = packet.get("cmd").cloned().unwrap_or(Value::Null);
        let nonce = packet.get("nonce").cloned().unwrap_or(Value::Null);
        if cmd.as_str() != Some("SET_ACTIVITY") {
            if send_json(
                &mut output,
                OPCODE_FRAME,
                &error_frame(&cmd, &nonce, 4002, "Only SET_ACTIVITY is supported"),
            )
            .await
            .is_err()
            {
                break;
            }
            continue;
        }
        let args = packet.get("args");
        let pid_ok = args
            .and_then(|args| args.get("pid"))
            .and_then(Value::as_u64)
            .is_some_and(|pid| pid > 0);
        let activity = args.and_then(|args| args.get("activity"));
        if !pid_ok || activity.is_none() {
            if send_json(
                &mut output,
                OPCODE_FRAME,
                &error_frame(
                    &cmd,
                    &nonce,
                    4000,
                    if pid_ok {
                        "activity is required (null clears it)"
                    } else {
                        "pid must be a positive integer"
                    },
                ),
            )
            .await
            .is_err()
            {
                break;
            }
            continue;
        }
        let activity = activity.unwrap();
        if activity.is_null() {
            state.set(connection, None);
            publish(&ctx, &state);
            let reply = json!({"cmd": "SET_ACTIVITY", "nonce": nonce, "evt": null, "data": null});
            if send_json(&mut output, OPCODE_FRAME, &reply).await.is_err() {
                break;
            }
            continue;
        }
        match resolve_activity(&ctx, &state, application, &application_name, activity).await {
            Ok(value) => {
                state.set(connection, Some(value.clone()));
                publish(&ctx, &state);
                let reply = json!({
                    "cmd": "SET_ACTIVITY",
                    "nonce": nonce,
                    "evt": null,
                    "data": value,
                });
                if send_json(&mut output, OPCODE_FRAME, &reply).await.is_err() {
                    break;
                }
            }
            Err(message) => {
                if send_json(
                    &mut output,
                    OPCODE_FRAME,
                    &error_frame(&cmd, &nonce, 4000, &message),
                )
                .await
                .is_err()
                {
                    break;
                }
            }
        }
    }

    state.remove(connection);
    publish(&ctx, &state);
}

/// The directory the sockets live in, resolved exactly like the desktop client does:
/// `XDG_RUNTIME_DIR`, `TMPDIR`, `TMP`, `TEMP`, then `/tmp`.
fn ipc_directory() -> PathBuf {
    for variable in ["XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP"] {
        if let Some(value) = std::env::var_os(variable).filter(|value| !value.is_empty()) {
            let path = PathBuf::from(value);
            let trimmed = path.to_string_lossy().trim_end_matches('/').to_string();
            return PathBuf::from(if trimmed.is_empty() { "/" } else { &trimmed });
        }
    }
    PathBuf::from("/tmp")
}

/// Binds a socket with mode `0o600` before exposing it at `path` when possible.
/// On Unix, staging inside a `0o700` sibling directory and linking into place avoids
/// exposing a socket with a looser process umask and refuses to replace existing paths.
fn bind_socket_restricted(path: &Path) -> std::io::Result<tokio::net::UnixListener> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
        if let Some(parent) = path.parent() {
            static STAGE_SEQ: AtomicU64 = AtomicU64::new(0);
            let seq = STAGE_SEQ.fetch_add(1, Ordering::Relaxed);
            let stage_dir = parent.join(format!(".pc-rpc-{}-{seq}", std::process::id()));
            let staged = stage_dir.join("s");
            // macOS `sun_path` holds 104 bytes including NUL; leave headroom.
            if staged.as_os_str().len() < 100
                && std::fs::DirBuilder::new()
                    .mode(0o700)
                    .create(&stage_dir)
                    .is_ok()
            {
                let result = (|| -> std::io::Result<tokio::net::UnixListener> {
                    let listener = tokio::net::UnixListener::bind(&staged)?;
                    std::fs::set_permissions(&staged, std::fs::Permissions::from_mode(0o600))?;
                    std::fs::hard_link(&staged, path)?;
                    Ok(listener)
                })();
                let _ = std::fs::remove_file(&staged);
                let _ = std::fs::remove_dir(&stage_dir);
                match result {
                    Ok(listener) => return Ok(listener),
                    Err(error)
                        if error.kind() == std::io::ErrorKind::AlreadyExists
                            || error.kind() == std::io::ErrorKind::AddrInUse =>
                    {
                        return Err(std::io::Error::new(std::io::ErrorKind::AddrInUse, error));
                    }
                    Err(_) => {
                        // Filesystems without hard links for sockets fall back to direct bind below.
                    }
                }
            }
        }
        let listener = tokio::net::UnixListener::bind(path)?;
        if let Err(error) = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600)) {
            drop(listener);
            let _ = std::fs::remove_file(path);
            return Err(error);
        }
        Ok(listener)
    }
    #[cfg(not(unix))]
    {
        tokio::net::UnixListener::bind(path)
    }
}

/// Binds the first free `discord-ipc-N` socket in the directory. A socket file nobody is
/// listening on any more is stale (its owner died without cleaning up) and is reclaimed;
/// live sockets, symlinks and non-socket files are left alone.
async fn bind_first_free(
    directory: &Path,
) -> Result<(tokio::net::UnixListener, PathBuf), CoreError> {
    for index in 0..10 {
        let path = directory.join(format!("discord-ipc-{index}"));
        match bind_socket_restricted(&path) {
            Ok(listener) => return Ok((listener, path)),
            Err(error) if error.kind() == std::io::ErrorKind::AddrInUse => {
                #[cfg(unix)]
                {
                    use std::os::unix::fs::FileTypeExt;
                    let Ok(metadata) = std::fs::symlink_metadata(&path) else {
                        continue;
                    };
                    if metadata.file_type().is_symlink() || !metadata.file_type().is_socket() {
                        continue;
                    }
                }
                match tokio::time::timeout(PROBE_WAIT, tokio::net::UnixStream::connect(&path)).await
                {
                    Ok(Err(ref error))
                        if error.kind() == std::io::ErrorKind::ConnectionRefused
                            || error.kind() == std::io::ErrorKind::NotFound => {}
                    _ => continue,
                }
                let _ = std::fs::remove_file(&path);
                match bind_socket_restricted(&path) {
                    Ok(listener) => return Ok((listener, path)),
                    Err(_) => continue,
                }
            }
            Err(_) => continue,
        }
    }
    Err(CoreError::InvalidState {
        message: "No free Discord IPC socket".into(),
    })
}

/// A running IPC listener and the task serving it.
pub struct RpcIpcServer {
    stop: tokio::sync::watch::Sender<bool>,
    task: tokio::task::JoinHandle<()>,
    path: PathBuf,
    ctx: Arc<RpcContext>,
}

impl RpcIpcServer {
    async fn start(ctx: Arc<RpcContext>, directory: &Path) -> Result<Self, CoreError> {
        let (listener, path) = bind_first_free(directory).await?;
        let (stop, mut stopped) = tokio::sync::watch::channel(false);
        let state = Arc::new(RpcState::default());
        let next_connection = Arc::new(AtomicU64::new(1));
        let task_ctx = ctx.clone();
        let task = crate::rt().spawn(async move {
            // Accepted connections are owned here, not fire-and-forget: stop joins
            // them all instead of leaving handlers publishing into a dead session.
            let mut connections = tokio::task::JoinSet::new();
            loop {
                tokio::select! {
                    biased;
                    _ = stopped.changed() => break,
                    completed = connections.join_next(), if !connections.is_empty() => {
                        let _ = completed;
                    }
                    accepted = listener.accept() => {
                        let Ok((stream, _)) = accepted else {
                            tokio::time::sleep(Duration::from_millis(200)).await;
                            continue;
                        };
                        if connections.len() >= MAX_CONNECTIONS {
                            drop(stream);
                            continue;
                        }
                        let id = next_connection.fetch_add(1, Ordering::Relaxed);
                        let ctx = task_ctx.clone();
                        let state = state.clone();
                        connections.spawn(handle_connection(stream, ctx, state, id));
                    }
                }
            }
            connections.abort_all();
            while connections.join_next().await.is_some() {}
        });
        Ok(Self {
            stop,
            task,
            path,
            ctx,
        })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Stops listening, removes the socket file, and clears any published activity.
    /// `alive` drops first, so a handler finishing late cannot publish again; the
    /// listener task then aborts and joins every accepted connection it owned.
    pub(crate) fn shutdown(self) -> tokio::task::JoinHandle<()> {
        *self.ctx.alive.lock_recover() = false;
        let _ = self.stop.send(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::FileTypeExt;
            if std::fs::symlink_metadata(&self.path)
                .is_ok_and(|metadata| metadata.file_type().is_socket())
            {
                let _ = std::fs::remove_file(&self.path);
            }
        }
        (self.ctx.publish)(None);
        self.task
    }
}

#[uniffi::export]
impl PaneClient {
    /// Starts the local Rich Presence IPC server if it is not already running and returns
    /// the socket path it owns. Only one PaneCord instance can hold a socket; a second
    /// instance (or the official client) keeps its own index and this one takes the next
    /// free socket, exactly like the desktop client's own ten slots.
    pub fn start_rpc_ipc(&self) -> Result<String, CoreError> {
        self.start_rpc_in(ipc_directory)
    }

    /// Stops the IPC server, removing its socket and clearing the activity it published.
    pub fn stop_rpc_ipc(&self) -> Result<(), CoreError> {
        let _gate = self.rpc_gate.lock_recover();
        if let Some(server) = self.rpc.lock_recover().take() {
            drop(server.shutdown());
        }
        Ok(())
    }
}

impl PaneClient {
    fn start_rpc_in(&self, directory: impl FnOnce() -> PathBuf) -> Result<String, CoreError> {
        // The gate spans check-and-start: two callers racing here must not both bind
        // a socket and leave one orphaned when the second assignment replaces it.
        let _gate = self.rpc_gate.lock_recover();
        if self.shutdown_done.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(CoreError::InvalidState {
                message: "Client is shutting down".into(),
            });
        }
        if let Some(server) = self.rpc.lock_recover().as_ref() {
            return Ok(server.path().to_string_lossy().into_owned());
        }
        let presence = {
            let lifecycle = self.lifecycle.lock_recover();
            let session = lifecycle.session.as_ref().ok_or(CoreError::InvalidState {
                message: "Not connected".into(),
            })?;
            session.presence_commands.clone()
        };
        let rest = self.rest_client()?;
        let account = self.account.clone();
        let user_account = account.clone();
        let publish_account = account.clone();
        let ctx = Arc::new(RpcContext {
            rest,
            hub: self.hub.clone(),
            user: Arc::new(move || RpcUser::current(&user_account)),
            publish: Arc::new(move |value| {
                let id = publish_account.with_snapshot(|snapshot| {
                    snapshot
                        .current_user_id
                        .as_deref()
                        .and_then(|id| id.parse::<u64>().ok())
                });
                if let Some(id) = id {
                    presence.ipc_activity(id, value);
                }
            }),
            alive: Arc::new(Mutex::new(true)),
            owner: None,
        });
        let server = crate::rt().block_on(RpcIpcServer::start(ctx, &directory()))?;
        let path = server.path().to_string_lossy().into_owned();
        *self.rpc.lock_recover() = Some(server);
        Ok(path)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::*;
    use std::sync::Mutex as StdMutex;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    struct Ws;

    #[async_trait::async_trait]
    impl WsTransport for Ws {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            unreachable!("offline RPC fixture must not connect")
        }
    }

    /// Answers the three routes the IPC resolver reads, by URL.
    struct RpcHttp {
        requests: StdMutex<Vec<(String, String)>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for RpcHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests
                .lock()
                .unwrap()
                .push((request.method.clone(), request.url.clone()));
            let value = if request.url.contains("/rpc") {
                json!({"id": "42", "name": "Fixture Game"})
            } else if request.url.contains("/assets") && request.method == "GET" {
                json!([{"id": "111", "name": "cover", "type": 1}, {"id": "222", "name": "logo", "type": 2}])
            } else if request.url.contains("/external-assets") {
                json!([{"url": "https://example.com/cover.png", "external_asset_path": "external/abc/https/example.com/cover.png"}])
            } else {
                json!({})
            };
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&value).unwrap(),
            })
        }
    }

    fn fixture_context(
        published: Arc<StdMutex<Vec<Option<Value>>>>,
    ) -> (Arc<RpcContext>, Arc<RpcHttp>) {
        let http = Arc::new(RpcHttp {
            requests: StdMutex::new(vec![]),
        });
        // The REST client crosses the FFI transport boundary, so build it the way the
        // bridge tests do: through a PaneClient wrapping the fixture transport.
        let pane = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *pane.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            pane.http.clone(),
            "fixture-token".into(),
        )));
        let rest = pane.rest_client().unwrap();
        let ctx = Arc::new(RpcContext {
            rest,
            hub: Arc::new(pc_store::ChangeHub::default()),
            user: Arc::new(|| {
                Some(RpcUser {
                    id: "7".into(),
                    username: "someone".into(),
                    discriminator: "0".into(),
                    avatar: Some("avatarhash".into()),
                    bot: false,
                })
            }),
            publish: Arc::new(move |value| published.lock().unwrap().push(value)),
            alive: Arc::new(Mutex::new(true)),
            owner: Some(pane),
        });
        (ctx, http)
    }

    async fn read_frame<S>(stream: &mut S) -> (u32, Value)
    where
        S: tokio::io::AsyncRead + Unpin,
    {
        let mut header = [0_u8; 8];
        stream.read_exact(&mut header).await.unwrap();
        let opcode = u32::from_le_bytes(header[..4].try_into().unwrap());
        let size = u32::from_le_bytes(header[4..8].try_into().unwrap()) as usize;
        let mut payload = vec![0_u8; size];
        stream.read_exact(&mut payload).await.unwrap();
        (opcode, serde_json::from_slice(&payload).unwrap())
    }

    async fn write_frame<S>(stream: &mut S, opcode: u32, value: &Value)
    where
        S: tokio::io::AsyncWrite + Unpin,
    {
        try_write_frame(stream, opcode, value).await.unwrap();
    }

    async fn try_write_frame<S>(stream: &mut S, opcode: u32, value: &Value) -> std::io::Result<()>
    where
        S: tokio::io::AsyncWrite + Unpin,
    {
        let payload = value.to_string();
        let mut frame = opcode.to_le_bytes().to_vec();
        frame.extend_from_slice(&(payload.len() as u32).to_le_bytes());
        frame.extend_from_slice(payload.as_bytes());
        stream.write_all(&frame).await
    }

    #[test]
    fn normalize_resolves_named_assets_and_external_urls() {
        let assets: HashMap<String, String> = HashMap::from([
            ("cover".to_string(), "111".to_string()),
            ("logo".to_string(), "222".to_string()),
        ]);
        let (draft, _extra) = normalize_activity(
            &json!({
                "state": "In a Group",
                "timestamps": {"start": 1700000000_u64, "end": 1700000300_u64},
                "assets": {"large_image": "cover", "small_image": "logo", "large_text": "Big"},
                "party": {"id": "party-1", "size": [3, 6]},
                "secrets": {"join": "secret"},
                "instance": true,
                "application_id": "999",
                "metadata": {"injected": true}
            }),
            42,
            "Fixture Game",
            Some(&assets),
        )
        .unwrap();
        assert_eq!(draft.name, "Fixture Game");
        assert_eq!(draft.application_id, Some(42));
        assert_eq!(draft.large_image.as_deref(), Some("111"));
        assert_eq!(draft.small_image.as_deref(), Some("222"));
        assert_eq!(draft.start_ms, Some(1_700_000_000_000));
        assert_eq!(draft.party_current, Some(3));
        assert_eq!(draft.party_max, Some(6));

        // An unknown uploaded name is dropped rather than sent as a broken asset.
        let (draft, _) = normalize_activity(
            &json!({"assets": {"large_image": "missing", "small_image": "42"}}),
            42,
            "Fixture Game",
            Some(&assets),
        )
        .unwrap();
        assert_eq!(draft.large_image, None);
        assert_eq!(draft.small_image.as_deref(), Some("42"));

        // Types outside the SET_ACTIVITY set and bad pids' companions are refused.
        for bad in [
            json!({"type": 4}),
            json!({"type": "0"}),
            json!({"state": 42}),
            json!({"details": "x".repeat(129)}),
            json!({"timestamps": {"start": -1}}),
            json!({"party": {"size": [7, 6]}}),
            json!({"buttons": [{"label": "x", "url": "javascript:alert(1)"}]}),
        ] {
            assert!(
                normalize_activity(&bad, 42, "Fixture Game", None).is_err(),
                "{bad}"
            );
        }
    }

    #[tokio::test]
    async fn a_socket_pair_session_handshakes_sets_and_clears_activity() {
        let published = Arc::new(StdMutex::new(Vec::new()));
        let (ctx, http) = fixture_context(published.clone());
        let state = Arc::new(RpcState::default());
        let (mut client, server) = tokio::net::UnixStream::pair().unwrap();
        let served = tokio::spawn(handle_connection(server, ctx, state, 1));

        write_frame(
            &mut client,
            OPCODE_HANDSHAKE,
            &json!({"v": 1, "client_id": "42"}),
        )
        .await;
        let (opcode, ready) = tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
            .await
            .unwrap();
        assert_eq!(opcode, OPCODE_FRAME, "first frame was {ready}");
        assert_eq!(ready["cmd"], "DISPATCH");
        assert_eq!(ready["evt"], "READY");
        assert_eq!(ready["data"]["user"]["id"], "7");
        assert_eq!(ready["data"]["user"]["username"], "someone");
        assert_eq!(ready["data"]["config"]["environment"], "production");

        // PING is answered with a PONG carrying the same payload.
        let mut ping = Vec::new();
        ping.extend_from_slice(&OPCODE_PING.to_le_bytes());
        ping.extend_from_slice(&4_u32.to_le_bytes());
        ping.extend_from_slice(b"ping");
        client.write_all(&ping).await.unwrap();
        let mut header = [0_u8; 8];
        client.read_exact(&mut header).await.unwrap();
        assert_eq!(
            u32::from_le_bytes(header[..4].try_into().unwrap()),
            OPCODE_PONG
        );
        let mut payload = [0_u8; 4];
        client.read_exact(&mut payload).await.unwrap();
        assert_eq!(&payload, b"ping");

        write_frame(
            &mut client,
            OPCODE_FRAME,
            &json!({
                "cmd": "SET_ACTIVITY",
                "nonce": "n1",
                "args": {"pid": 4242, "activity": {
                    "state": "In a Group",
                    "timestamps": {"start": 1700000000_u64},
                    "assets": {"large_image": "cover", "large_text": "Big"},
                    "secrets": {"join": "abc"},
                }},
            }),
        )
        .await;
        let (_opcode, reply) =
            tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
                .await
                .unwrap();
        assert_eq!(reply["cmd"], "SET_ACTIVITY");
        assert_eq!(reply["nonce"], "n1");
        assert!(reply["evt"].is_null());
        assert_eq!(reply["data"]["name"], "Fixture Game");
        assert_eq!(reply["data"]["application_id"], "42");
        assert_eq!(reply["data"]["assets"]["large_image"], "111");
        assert_eq!(reply["data"]["secrets"]["join"], "abc");
        {
            let seen = published.lock().unwrap();
            let last = seen.last().and_then(|value| value.clone()).unwrap();
            assert_eq!(last["name"], "Fixture Game");
        }

        // An external image URL goes through the media proxy and back as an mp: key.
        write_frame(
            &mut client,
            OPCODE_FRAME,
            &json!({
                "cmd": "SET_ACTIVITY",
                "nonce": "n2",
                "args": {"pid": 4242, "activity": {
                    "assets": {"large_image": "https://example.com/cover.png"},
                }},
            }),
        )
        .await;
        let (_opcode, reply) =
            tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
                .await
                .unwrap();
        assert_eq!(
            reply["data"]["assets"]["large_image"],
            "mp:external/abc/https/example.com/cover.png"
        );

        // Unknown commands are refused but keep the connection (and activity) alive.
        write_frame(
            &mut client,
            OPCODE_FRAME,
            &json!({"cmd": "GET_GUILD", "nonce": "n3", "args": {"guild_id": "1"}}),
        )
        .await;
        let (_opcode, reply) =
            tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
                .await
                .unwrap();
        assert_eq!(reply["evt"], "ERROR");
        assert_eq!(reply["data"]["code"], 4002);

        // A null activity clears it.
        write_frame(
            &mut client,
            OPCODE_FRAME,
            &json!({"cmd": "SET_ACTIVITY", "nonce": "n4", "args": {"pid": 4242, "activity": null}}),
        )
        .await;
        let (_opcode, reply) =
            tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
                .await
                .unwrap();
        assert!(reply["data"].is_null());
        assert!(
            published
                .lock()
                .unwrap()
                .last()
                .is_some_and(|value| value.is_none())
        );

        // Setting again and then disconnecting clears on the way out too.
        write_frame(
            &mut client,
            OPCODE_FRAME,
            &json!({
                "cmd": "SET_ACTIVITY", "nonce": "n5",
                "args": {"pid": 4242, "activity": {"state": "again"}},
            }),
        )
        .await;
        let _ = tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
            .await
            .unwrap();
        drop(client);
        tokio::time::timeout(Duration::from_secs(5), served)
            .await
            .unwrap()
            .unwrap();
        assert!(
            published
                .lock()
                .unwrap()
                .last()
                .is_some_and(|value| value.is_none())
        );

        let requests = http.requests.lock().unwrap();
        assert!(
            requests
                .iter()
                .any(|r| r.1.ends_with("/oauth2/applications/42/rpc"))
        );
        assert!(
            requests
                .iter()
                .any(|r| r.1.ends_with("/oauth2/applications/42/assets"))
        );
        assert!(
            requests
                .iter()
                .any(|r| r.1.ends_with("/applications/42/external-assets"))
        );
    }

    #[tokio::test]
    async fn a_bad_handshake_is_closed_with_code_4000() {
        let published = Arc::new(StdMutex::new(Vec::new()));
        let (ctx, _http) = fixture_context(published);
        let state = Arc::new(RpcState::default());
        let (mut client, server) = tokio::net::UnixStream::pair().unwrap();
        let served = tokio::spawn(handle_connection(server, ctx, state, 1));
        write_frame(
            &mut client,
            OPCODE_HANDSHAKE,
            &json!({"v": 1, "client_id": "not-a-number"}),
        )
        .await;
        let (opcode, close) = tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
            .await
            .unwrap();
        assert_eq!(opcode, OPCODE_CLOSE);
        assert_eq!(close["code"], 4000);
        drop(client);
        tokio::time::timeout(Duration::from_secs(5), served)
            .await
            .unwrap()
            .unwrap();
    }

    #[tokio::test]
    async fn two_rpc_starts_share_one_listener_until_client_shutdown() {
        struct PendingSocket;
        #[async_trait::async_trait]
        impl WsTransport for PendingSocket {
            async fn connect(
                &self,
                _: String,
                _: Vec<HttpHeader>,
                _: u32,
            ) -> Result<Arc<WsConnectionHandle>, TransportError> {
                std::future::pending().await
            }
        }
        let directory = PathBuf::from("/tmp").join(format!("pc-start-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: String::new(),
            },
            Arc::new(RpcHttp {
                requests: StdMutex::new(vec![]),
            }),
            Arc::new(PendingSocket),
        );
        client.start("fixture".into()).unwrap();
        let barrier = Arc::new(std::sync::Barrier::new(2));
        let start = || {
            let client = client.clone();
            let directory = directory.clone();
            let barrier = barrier.clone();
            tokio::task::spawn_blocking(move || {
                barrier.wait();
                client.start_rpc_in(|| directory).unwrap()
            })
        };
        let (one, two) = tokio::join!(start(), start());
        let path = one.unwrap();
        assert_eq!(path, two.unwrap());
        assert_eq!(std::fs::read_dir(&directory).unwrap().count(), 1);
        client.stop_rpc_ipc().unwrap();
        assert!(!Path::new(&path).exists());
        // Pause inside the start critical section before binding. A concurrent
        // stop must wait for that listener and remove the path it created.
        let (entered, entered_rx) = tokio::sync::oneshot::channel();
        let (release, wait) = std::sync::mpsc::channel();
        let starting = tokio::task::spawn_blocking({
            let client = client.clone();
            let directory = directory.clone();
            move || {
                client.start_rpc_in(|| {
                    entered.send(()).unwrap();
                    wait.recv().unwrap();
                    directory
                })
            }
        });
        entered_rx.await.unwrap();
        assert!(client.rpc_gate.try_lock().is_err());
        let stopping = tokio::task::spawn_blocking({
            let client = client.clone();
            move || {
                release.send(()).unwrap();
                client.stop_rpc_ipc()
            }
        });
        let previous = starting.await.unwrap().unwrap();
        stopping.await.unwrap().unwrap();
        assert!(!Path::new(&previous).exists());
        let path = tokio::task::spawn_blocking({
            let client = client.clone();
            let directory = directory.clone();
            move || client.start_rpc_in(|| directory)
        })
        .await
        .unwrap()
        .unwrap();
        let retained = client.clone();
        let mut connection = tokio::net::UnixStream::connect(&path).await.unwrap();
        client.shutdown(false).await;
        assert!(retained.start_rpc_in(|| directory.clone()).is_err());
        assert!(!Path::new(&path).exists());
        assert!(matches!(connection.read(&mut [0; 1]).await, Ok(0) | Err(_)));
        std::fs::remove_dir(directory).unwrap();
    }

    #[tokio::test]
    async fn shutdown_stops_accepted_connections_and_nothing_publishes_after() {
        let published = Arc::new(StdMutex::new(Vec::new()));
        let (ctx, _http) = fixture_context(published.clone());
        let directory = PathBuf::from("/tmp").join(format!(
            "pcrpcstop{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos() % 1_000_000)
                .unwrap_or_default()
        ));
        std::fs::create_dir_all(&directory).unwrap();
        let server = RpcIpcServer::start(ctx, &directory).await.unwrap();
        let mut client = tokio::net::UnixStream::connect(server.path())
            .await
            .unwrap();
        write_frame(
            &mut client,
            OPCODE_HANDSHAKE,
            &json!({"v": 1, "client_id": "42"}),
        )
        .await;
        let _ = tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
            .await
            .unwrap();
        write_frame(
            &mut client,
            OPCODE_FRAME,
            &json!({
                "cmd": "SET_ACTIVITY", "nonce": "n1",
                "args": {"pid": 4242, "activity": {"state": "live"}},
            }),
        )
        .await;
        let _ = tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
            .await
            .unwrap();
        assert!(
            published
                .lock()
                .unwrap()
                .last()
                .is_some_and(|value| value.is_some()),
            "the activity should be published before shutdown"
        );

        let path = server.path().to_path_buf();
        server.shutdown().await.unwrap();
        assert!(!path.exists(), "shutdown removes its socket file");

        // The accepted connection is gone with the server...
        let mut buf = [0_u8; 8];
        let read = tokio::time::timeout(Duration::from_secs(5), client.read(&mut buf)).await;
        assert!(
            matches!(read, Ok(Ok(0)) | Err(_)),
            "expected EOF after shutdown, got {read:?}"
        );
        // ...and the final clear is the last word: no late handler publish follows it.
        tokio::time::sleep(Duration::from_millis(300)).await;
        let seen = published.lock().unwrap();
        assert!(
            seen.last().is_some_and(|value| value.is_none()),
            "last publish must be the shutdown clear, got {seen:?}"
        );
        let _ = std::fs::remove_dir_all(directory);
    }

    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn binding_skips_live_sockets_and_reclaims_stale_ones() {
        use std::os::unix::fs::PermissionsExt;
        // Unix socket paths are length-limited, so keep the directory short.
        let directory = PathBuf::from("/tmp").join(format!(
            "pcrpc{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos() % 1_000_000)
                .unwrap_or_default()
        ));
        std::fs::create_dir_all(&directory).unwrap();
        let published = Arc::new(StdMutex::new(Vec::new()));
        // Socket 0 is live (bound by this test process), socket 1 is a stale socket.
        let live = tokio::net::UnixListener::bind(directory.join("discord-ipc-0")).unwrap();
        let stale = tokio::net::UnixListener::bind(directory.join("discord-ipc-1")).unwrap();
        drop(stale);

        let (ctx, _http) = fixture_context(published);
        let server = RpcIpcServer::start(ctx, &directory).await.unwrap();
        assert!(server.path().ends_with("discord-ipc-1"));
        let mode = std::fs::metadata(server.path())
            .unwrap()
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o600);

        // A real client can connect to the bound socket and complete a handshake.
        let mut client = tokio::net::UnixStream::connect(server.path())
            .await
            .unwrap();
        write_frame(
            &mut client,
            OPCODE_HANDSHAKE,
            &json!({"v": 1, "client_id": "42"}),
        )
        .await;
        let (_opcode, ready) =
            tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
                .await
                .unwrap();
        assert_eq!(ready["evt"], "READY");
        drop(client);
        drop(live);

        let path = server.path().to_path_buf();
        server.shutdown().await.unwrap();
        assert!(!path.exists(), "shutdown removes its socket file");
        std::fs::remove_dir_all(&directory).unwrap();
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn binding_skips_symlinks_and_regular_files_without_removing_them() {
        use std::os::unix::fs::PermissionsExt;
        let directory = PathBuf::from("/tmp").join(format!(
            "pcrpcsym-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos() % 1_000_000)
                .unwrap_or_default()
        ));
        std::fs::create_dir_all(&directory).unwrap();
        let target = directory.join("target");
        std::fs::write(&target, b"keep").unwrap();
        let link = directory.join("discord-ipc-0");
        std::os::unix::fs::symlink(&target, &link).unwrap();
        let regular = directory.join("discord-ipc-1");
        std::fs::write(&regular, b"not-a-socket").unwrap();

        let published = Arc::new(StdMutex::new(Vec::new()));
        let (ctx, _http) = fixture_context(published);
        let server = RpcIpcServer::start(ctx, &directory).await.unwrap();
        assert!(server.path().ends_with("discord-ipc-2"));
        let mode = std::fs::metadata(server.path())
            .unwrap()
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o600);
        assert!(
            std::fs::symlink_metadata(&link)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        assert_eq!(std::fs::read(&regular).unwrap(), b"not-a-socket");

        server.shutdown().await.unwrap();
        std::fs::remove_dir_all(&directory).unwrap();
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn binding_skips_permission_denied_socket_without_removing_it() {
        use std::os::unix::fs::PermissionsExt;
        let directory = PathBuf::from("/tmp").join(format!(
            "pcrpcperm-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos() % 1_000_000)
                .unwrap_or_default()
        ));
        std::fs::create_dir_all(&directory).unwrap();
        let locked = directory.join("discord-ipc-0");
        let _live = tokio::net::UnixListener::bind(&locked).unwrap();
        std::fs::set_permissions(&locked, std::fs::Permissions::from_mode(0o000)).unwrap();

        // Non-root receives PermissionDenied and must leave the socket untouched.
        if let Err(error) = tokio::net::UnixStream::connect(&locked).await
            && error.kind() == std::io::ErrorKind::PermissionDenied
        {
            let published = Arc::new(StdMutex::new(Vec::new()));
            let (ctx, _http) = fixture_context(published);
            let server = RpcIpcServer::start(ctx, &directory).await.unwrap();
            assert!(server.path().ends_with("discord-ipc-1"));
            assert!(std::fs::symlink_metadata(&locked).is_ok());
            server.shutdown().await.unwrap();
        }
        std::fs::remove_dir_all(&directory).unwrap();
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn connection_cap_rejects_excess_clients_and_recovers_slot() {
        let directory = PathBuf::from("/tmp").join(format!(
            "pcrpccap-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos() % 1_000_000)
                .unwrap_or_default()
        ));
        std::fs::create_dir_all(&directory).unwrap();
        let published = Arc::new(StdMutex::new(Vec::new()));
        let (ctx, _http) = fixture_context(published);
        let server = RpcIpcServer::start(ctx, &directory).await.unwrap();
        let path = server.path().to_path_buf();

        let mut clients = Vec::with_capacity(MAX_CONNECTIONS);
        for _ in 0..MAX_CONNECTIONS {
            let mut client = tokio::net::UnixStream::connect(&path).await.unwrap();
            write_frame(
                &mut client,
                OPCODE_HANDSHAKE,
                &json!({"v": 1, "client_id": "42"}),
            )
            .await;
            let (_op, ready) =
                tokio::time::timeout(Duration::from_secs(5), read_frame(&mut client))
                    .await
                    .unwrap();
            assert_eq!(ready["evt"], "READY");
            clients.push(client);
        }

        // One over the cap gets closed immediately without a READY frame.
        let mut extra = tokio::net::UnixStream::connect(&path).await.unwrap();
        let mut buf = [0_u8; 8];
        let n = tokio::time::timeout(Duration::from_secs(2), extra.read(&mut buf))
            .await
            .expect("excess connection must be closed promptly")
            .unwrap();
        assert_eq!(n, 0);

        // Releasing one slot allows a new client to complete handshake.
        drop(clients.pop());
        let mut accepted = false;
        for _ in 0..20 {
            let mut replacement = tokio::net::UnixStream::connect(&path).await.unwrap();
            // Until the slot is free the server hangs up, which can also fail this write.
            let sent = try_write_frame(
                &mut replacement,
                OPCODE_HANDSHAKE,
                &json!({"v": 1, "client_id": "42"}),
            )
            .await;
            let mut header = [0_u8; 8];
            if sent.is_ok()
                && let Ok(Ok(8)) = tokio::time::timeout(
                    Duration::from_secs(2),
                    replacement.read_exact(&mut header),
                )
                .await
            {
                accepted = true;
                break;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        assert!(accepted, "slot release must let a new client connect");

        drop(clients);
        server.shutdown().await.unwrap();
        std::fs::remove_dir_all(&directory).unwrap();
    }

    #[tokio::test]
    async fn write_frame_timeout_fires_on_stalled_stream() {
        struct PendingWrite;
        impl AsyncWrite for PendingWrite {
            fn poll_write(
                self: std::pin::Pin<&mut Self>,
                _cx: &mut std::task::Context<'_>,
                _buf: &[u8],
            ) -> std::task::Poll<std::io::Result<usize>> {
                std::task::Poll::Pending
            }
            fn poll_flush(
                self: std::pin::Pin<&mut Self>,
                _cx: &mut std::task::Context<'_>,
            ) -> std::task::Poll<std::io::Result<()>> {
                std::task::Poll::Pending
            }
            fn poll_shutdown(
                self: std::pin::Pin<&mut Self>,
                _cx: &mut std::task::Context<'_>,
            ) -> std::task::Poll<std::io::Result<()>> {
                std::task::Poll::Pending
            }
        }
        let mut stream = PendingWrite;
        let err =
            write_frame_with_timeout(&mut stream, OPCODE_PING, b"hi", Duration::from_millis(20))
                .await
                .unwrap_err();
        assert_eq!(err, "RPC write timed out");
    }

    #[tokio::test]
    async fn assets_cache_is_bounded_and_negative_caches_failures() {
        struct FailingAssetsHttp {
            asset_calls: StdMutex<u32>,
        }
        #[async_trait::async_trait]
        impl HttpTransport for FailingAssetsHttp {
            async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
                if request.url.ends_with("/assets") {
                    *self.asset_calls.lock().unwrap() += 1;
                    return Ok(HttpResponse {
                        status: 500,
                        headers: vec![],
                        body: b"{}".to_vec(),
                    });
                }
                Ok(HttpResponse {
                    status: 200,
                    headers: vec![],
                    body: serde_json::to_vec(&json!({"name": "Fixture Game"})).unwrap(),
                })
            }
        }

        let state = RpcState::default();
        for app in 1..=(MAX_ASSET_APPS as u64 + 10) {
            state.cache_assets(app, Arc::new(HashMap::new()));
        }
        assert!(state.assets.lock_recover().entries.len() <= MAX_ASSET_APPS);
        assert!(state.cached_assets(1).is_none(), "oldest entry evicted");
        assert!(state.cached_assets(MAX_ASSET_APPS as u64 + 10).is_some());
        // Expired negative-cache entry returns None and is purged.
        state.assets.lock_recover().insert(
            777,
            AssetCacheEntry::Failed(Instant::now() + Duration::from_millis(50)),
        );
        let now = Instant::now();
        assert!(matches!(
            state.assets.lock_recover().get(777, now),
            Some(AssetLookup::Failed)
        ));
        assert!(
            state
                .assets
                .lock_recover()
                .get(777, now + Duration::from_secs(1))
                .is_none()
        );

        let http = Arc::new(FailingAssetsHttp {
            asset_calls: StdMutex::new(0),
        });
        let pane = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *pane.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            pane.http.clone(),
            "fixture-token".into(),
        )));
        let rest = pane.rest_client().unwrap();
        let ctx = Arc::new(RpcContext {
            rest,
            hub: Arc::new(pc_store::ChangeHub::default()),
            user: Arc::new(|| None),
            publish: Arc::new(|_| {}),
            alive: Arc::new(Mutex::new(true)),
            owner: Some(pane),
        });
        let activity = json!({"assets": {"large_image": "logo"}});
        assert!(
            resolve_activity(&ctx, &state, 999, "Game", &activity)
                .await
                .is_err()
        );
        assert!(
            resolve_activity(&ctx, &state, 999, "Game", &activity)
                .await
                .is_err()
        );
        assert_eq!(
            *http.asset_calls.lock().unwrap(),
            1,
            "failure must be negative-cached"
        );
    }
}
