//! Compose one opcode 3 from independent account settings, sidebar edits and the local game.
use pc_account::{AccountState, OwnPresence};
use pc_gateway::PresenceCommand;
use pc_model::locks::LockRecover;
use serde_json::{Value, json};
use std::sync::{Arc, Mutex};
use tokio::sync::watch;

use crate::{CoreError, PaneClient};

pub(crate) struct SessionPresence {
    sender: watch::Sender<Option<PresenceCommand>>,
    desired: Mutex<Desired>,
}

#[derive(Default)]
struct Desired {
    account: Option<String>,
    configured: OwnPresence,
    manual_status: Option<String>,
    manual_custom: Option<Option<Value>>,
    game: Option<(String, String)>,
    /// The user's own Rich Presence, which replaces the detected game while it is set.
    custom_activity: Option<(String, Value)>,
    /// A game publishing over the local RPC IPC socket. It replaces the detected game
    /// while set, but stays below an explicit custom activity, so the settings-pane
    /// presence and a connecting game never fight over the same slot.
    ipc_activity: Option<(String, Value)>,
    /// Linked/local Spotify playback. Unlike the slots above it coexists with the game or
    /// custom activity, and it is not gated by the current-game sharing preference: its own
    /// switches are the connection's `show_activity`, the app's Spotify toggle and Invisible.
    spotify: Option<(String, Value)>,
    sharing: bool,
}

impl SessionPresence {
    pub(crate) fn new(sender: watch::Sender<Option<PresenceCommand>>) -> Arc<Self> {
        Arc::new(Self {
            sender,
            desired: Mutex::default(),
        })
    }

    pub(crate) fn settings(
        &self,
        account: &AccountState,
        status_edited: bool,
        custom_edited: bool,
    ) {
        let mut d = self.desired.lock_recover();
        let (id, configured, sharing) = account.presence_preferences();
        if d.account.is_some() && d.account != id {
            *d = Desired::default();
            self.sender.send_replace(None);
        }
        if status_edited || (d.account.is_some() && configured.status != d.configured.status) {
            d.manual_status = None;
        }
        if custom_edited || (d.account.is_some() && configured.custom != d.configured.custom) {
            d.manual_custom = None;
        }
        d.account = id;
        d.configured = configured;
        d.sharing = sharing;
        self.publish(&d);
    }

    fn publish(&self, d: &Desired) {
        let status = d
            .manual_status
            .as_ref()
            .or(d.configured.status.as_ref())
            .map(String::as_str);
        let status = match status {
            Some("offline" | "invisible") => "invisible",
            Some(status @ ("online" | "idle" | "dnd")) => status,
            _ => {
                self.sender
                    .send_if_modified(|previous| previous.take().is_some());
                return;
            }
        };
        let mut activities = Vec::new();
        let visible = d.sharing && status != "invisible";
        let owned = |id: &String| d.account.as_ref() == Some(id);
        if let Some((id, custom)) = &d.custom_activity
            && visible
            && owned(id)
        {
            activities.push(custom.clone());
        } else if let Some((id, ipc)) = &d.ipc_activity
            && visible
            && owned(id)
        {
            activities.push(ipc.clone());
        } else if let Some((id, game)) = &d.game
            && visible
            && owned(id)
        {
            activities.push(json!({"type":0,"name":game}));
        }
        let mut spotify = None;
        if status != "invisible"
            && let Some((id, activity)) = &d.spotify
            && owned(id)
        {
            spotify = Some(activity.clone());
            activities.push(activity.clone());
        }
        let has_game = !activities.is_empty();
        let manual = d.manual_status.is_some() || d.manual_custom.is_some();
        let custom = d.manual_custom.clone().unwrap_or_else(|| {
            let custom = d.configured.custom.as_ref()?;
            let mut value = json!({"type":4,"name":"Custom Status"});
            if let Some(text) = &custom.state {
                value["state"] = json!(text);
            }
            if let Some(emoji) = &custom.emoji {
                value["emoji"] = json!({"name":emoji.name,"id":emoji.id});
                if let Some(animated) = emoji.animated {
                    value["emoji"]["animated"] = json!(animated);
                }
            }
            Some(value)
        });
        activities.extend(custom);
        // Keep the whole opcode 3 within Discord's 4 KiB sending limit: linked listening is
        // secondary when the combined activities would overflow it, so it is dropped for
        // this update while the game, custom activity and custom status stay.
        if let Some(activity) = &spotify {
            let packet =
                json!({"op":3,"d":{"status":status,"since":0,"activities":activities,"afk":false}});
            if packet.to_string().len() > 4096 {
                activities.retain(|candidate| candidate != activity);
            }
        }
        let command = PresenceCommand {
            status: status.to_owned(),
            afk: false,
            activities,
        };
        self.sender.send_if_modified(|previous| {
            if (!manual && !has_game && previous.is_none()) || previous.as_ref() == Some(&command) {
                return false;
            }
            *previous = Some(command);
            true
        });
    }

    pub(crate) fn manual(&self, status: String, custom: Option<Value>) {
        let mut d = self.desired.lock_recover();
        d.manual_status = Some(status);
        d.manual_custom = Some(custom);
        self.publish(&d);
    }

    fn game(&self, account: u64, name: Option<String>) {
        let mut d = self.desired.lock_recover();
        let id = account.to_string();
        if d.account.as_ref().is_some_and(|connected| connected != &id) {
            return;
        }
        d.game = name.map(|name| (id, name));
        self.publish(&d);
    }

    fn custom_activity(&self, account: u64, activity: Option<Value>) {
        let mut d = self.desired.lock_recover();
        let id = account.to_string();
        if d.account.as_ref().is_some_and(|connected| connected != &id) {
            return;
        }
        d.custom_activity = activity.map(|activity| (id, activity));
        self.publish(&d);
    }

    pub(crate) fn ipc_activity(&self, account: u64, activity: Option<Value>) {
        let mut d = self.desired.lock().unwrap();
        let id = account.to_string();
        if d.account.as_ref().is_some_and(|connected| connected != &id) {
            return;
        }
        d.ipc_activity = activity.map(|activity| (id, activity));
        self.publish(&d);
    }

    fn spotify(&self, account: u64, activity: Option<Value>) {
        let mut d = self.desired.lock_recover();
        let id = account.to_string();
        if d.account.as_ref().is_some_and(|connected| connected != &id) {
            return;
        }
        d.spotify = activity.map(|activity| (id, activity));
        self.publish(&d);
    }
}

/// The most one custom activity may take of the 4 KiB gateway packet.
const MAX_CUSTOM_ACTIVITY_BYTES: usize = 3 * 1024;

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CustomActivityButtonView {
    pub label: String,
    pub url: String,
}

/// A Rich Presence the user wrote themselves. Images are either an asset key registered with
/// the application or an HTTPS URL, which needs an application id to be resolved.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct CustomActivityView {
    /// 0 playing, 1 streaming, 2 listening, 3 watching, 5 competing.
    pub kind: u8,
    pub name: String,
    pub application_id: Option<u64>,
    pub details: Option<String>,
    pub state: Option<String>,
    /// Streaming only.
    pub url: Option<String>,
    /// Milliseconds since the Unix epoch.
    pub start_ms: Option<i64>,
    pub end_ms: Option<i64>,
    pub large_image: Option<String>,
    pub large_text: Option<String>,
    pub small_image: Option<String>,
    pub small_text: Option<String>,
    pub buttons: Vec<CustomActivityButtonView>,
    pub party_current: Option<u32>,
    pub party_max: Option<u32>,
}

fn invalid_activity(message: &str) -> CoreError {
    CoreError::InvalidState {
        message: message.to_owned(),
    }
}

fn bounded(value: Option<&str>, max: usize) -> Result<Option<&str>, CoreError> {
    let Some(value) = value.map(str::trim).filter(|value| !value.is_empty()) else {
        return Ok(None);
    };
    if value.chars().count() > max || value.chars().any(char::is_control) {
        return Err(invalid_activity("A Rich Presence field is too long"));
    }
    Ok(Some(value))
}

fn web_url(value: &str) -> bool {
    value.starts_with("https://")
        && value.len() <= pc_http::profile_extras::MAX_EXTERNAL_URL
        && !value.chars().any(|c| c.is_control() || c.is_whitespace())
}

/// The URLs among a draft's images, in the order `activity_json` consumes the answers.
fn external_images(draft: &CustomActivityView) -> Result<Vec<String>, CoreError> {
    let urls: Vec<String> = [&draft.large_image, &draft.small_image]
        .into_iter()
        .filter_map(|image| image.as_deref().map(str::trim))
        .filter(|image| image.contains("://"))
        .map(str::to_owned)
        .collect();
    if !urls.is_empty() {
        if draft.application_id.unwrap_or(0) == 0 {
            return Err(invalid_activity("Image URLs need an application ID"));
        }
        if !urls
            .iter()
            .all(|url| pc_http::profile_extras::external_image_url(url))
        {
            return Err(invalid_activity("Images must be HTTPS URLs"));
        }
    }
    Ok(urls)
}

/// Builds the wire activity, replacing each image URL with the resolved key.
fn activity_json(draft: &CustomActivityView, resolved: &[String]) -> Result<Value, CoreError> {
    if !matches!(draft.kind, 0..=3 | 5) {
        return Err(invalid_activity("Unknown activity type"));
    }
    let name = bounded(Some(&draft.name), 128)?
        .ok_or_else(|| invalid_activity("An activity needs a name"))?;
    let mut value = json!({"type": draft.kind, "name": name});
    if let Some(id) = draft.application_id.filter(|id| *id != 0) {
        value["application_id"] = json!(id.to_string());
    }
    for (key, field) in [("details", &draft.details), ("state", &draft.state)] {
        if let Some(text) = bounded(field.as_deref(), 128)? {
            value[key] = json!(text);
        }
    }
    if draft.kind == 1 {
        let url = bounded(draft.url.as_deref(), 512)?
            .filter(|url| web_url(url))
            .ok_or_else(|| invalid_activity("Streaming needs an HTTPS stream URL"))?;
        value["url"] = json!(url);
    }
    let times = [("start", draft.start_ms), ("end", draft.end_ms)];
    for (key, time) in times {
        if let Some(time) = time {
            if time <= 0 {
                return Err(invalid_activity("Invalid timestamp"));
            }
            value["timestamps"][key] = json!(time);
        }
    }
    if matches!((draft.start_ms, draft.end_ms), (Some(start), Some(end)) if end <= start) {
        return Err(invalid_activity("The end time must follow the start time"));
    }
    let mut next = resolved.iter();
    for (key, image, text_key, text) in [
        (
            "large_image",
            &draft.large_image,
            "large_text",
            &draft.large_text,
        ),
        (
            "small_image",
            &draft.small_image,
            "small_text",
            &draft.small_text,
        ),
    ] {
        let Some(image) = bounded(image.as_deref(), 512)? else {
            continue;
        };
        let image = if image.contains("://") {
            next.next()
                .ok_or_else(|| invalid_activity("An image could not be resolved"))?
                .as_str()
        } else {
            image
        };
        value["assets"][key] = json!(image);
        if let Some(text) = bounded(text.as_deref(), 128)? {
            value["assets"][text_key] = json!(text);
        }
    }
    if draft.buttons.len() > 2 {
        return Err(invalid_activity("A Rich Presence has at most two buttons"));
    }
    let mut labels = Vec::new();
    let mut urls = Vec::new();
    for button in &draft.buttons {
        let label = bounded(Some(&button.label), 32)?;
        let url = bounded(Some(&button.url), 512)?;
        match (label, url) {
            (None, None) => {}
            (Some(label), Some(url)) if web_url(url) => {
                labels.push(label);
                urls.push(url);
            }
            _ => return Err(invalid_activity("A button needs a label and an HTTPS link")),
        }
    }
    if !labels.is_empty() {
        value["buttons"] = json!(labels);
        value["metadata"]["button_urls"] = json!(urls);
    }
    if let (Some(current), Some(max)) = (draft.party_current, draft.party_max) {
        if current == 0 || current > max {
            return Err(invalid_activity(
                "Party size must be between 1 and its maximum",
            ));
        }
        value["party"] = json!({"size": [current, max]});
    }
    if value.to_string().len() > MAX_CUSTOM_ACTIVITY_BYTES {
        return Err(invalid_activity("The Rich Presence is too large"));
    }
    Ok(value)
}

/// One Spotify track as the app decoded it from playback. The core owns the wire shape:
/// `party.id` is derived from the signed-in account, so playback for another user can
/// never be published through this record.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct SpotifyActivityView {
    /// Spotify's track id, sent as `sync_id` (22 base-62 characters).
    pub track_id: String,
    /// The track title, sent as `details`.
    pub title: String,
    /// The track's artists, sent joined as `state`.
    pub artists: Vec<String>,
    /// The album name, sent as the large asset's text.
    pub album: Option<String>,
    /// The 40-hexadecimal album-cover id from Spotify's CDN, sent as `spotify:<id>`.
    pub album_image_id: Option<String>,
    /// The album's Spotify id, sent in the activity metadata when valid.
    pub album_id: Option<String>,
    /// The artists' Spotify ids, sent in the activity metadata when valid.
    pub artist_ids: Vec<String>,
    /// The player's current context URI (playlist, album, …), sent in the metadata.
    pub context_uri: Option<String>,
    /// Milliseconds since the Unix epoch.
    pub start_ms: i64,
    pub end_ms: i64,
}

fn spotify_text(value: &str) -> Option<String> {
    let cleaned: String = value
        .chars()
        .filter(|c| !c.is_control())
        .take(128)
        .collect();
    let cleaned = cleaned.trim();
    (!cleaned.is_empty()).then(|| cleaned.to_owned())
}

fn spotify_id(value: &str) -> bool {
    value.len() == 22 && value.bytes().all(|b| b.is_ascii_alphanumeric())
}

fn spotify_image_id(value: &str) -> bool {
    value.len() == 40 && value.bytes().all(|b| b.is_ascii_hexdigit())
}

/// Builds the Listening to Spotify activity a client publishes: type 2 with flags 48
/// (SYNC | PLAY), the account-derived party, and metadata when usable ids were decoded.
/// No `application_id`, `platform` or `session_id` is sent: the reference Spotify
/// activity carries none, and Discord assigns the session id to what it receives.
fn spotify_activity_json(account: &str, view: &SpotifyActivityView) -> Result<Value, CoreError> {
    if !spotify_id(&view.track_id)
        || view.start_ms <= 0
        || view.end_ms <= view.start_ms
        || !account.bytes().all(|b| b.is_ascii_digit())
        || account.is_empty()
    {
        return Err(invalid_activity("Invalid Spotify track"));
    }
    let title =
        spotify_text(&view.title).ok_or_else(|| invalid_activity("Invalid Spotify track"))?;
    let artists = view
        .artists
        .iter()
        .take(5)
        .map(|artist| artist.replace(';', ""))
        .collect::<Vec<_>>()
        .join("; ");
    let artists =
        spotify_text(&artists).ok_or_else(|| invalid_activity("Invalid Spotify track"))?;
    let mut assets = serde_json::Map::new();
    if let Some(id) = view
        .album_image_id
        .as_deref()
        .filter(|id| spotify_image_id(id))
    {
        assets.insert("large_image".into(), json!(format!("spotify:{id}")));
    }
    if let Some(album) = view.album.as_deref().and_then(spotify_text) {
        assets.insert("large_text".into(), json!(album));
    }
    let artist_ids: Vec<&str> = view
        .artist_ids
        .iter()
        .take(5)
        .map(String::as_str)
        .filter(|id| spotify_id(id))
        .collect();
    let album_id = view.album_id.as_deref().filter(|id| spotify_id(id));
    let context_uri = view.context_uri.as_deref().filter(|uri| {
        uri.starts_with("spotify:")
            && uri.len() <= 128
            && !uri.chars().any(|c| c.is_control() || c.is_whitespace())
    });
    let mut metadata = serde_json::Map::new();
    if let Some(id) = album_id {
        metadata.insert("album_id".into(), json!(id));
    }
    if !artist_ids.is_empty() {
        metadata.insert("artist_ids".into(), json!(artist_ids));
    }
    if let Some(uri) = context_uri {
        metadata.insert("context_uri".into(), json!(uri));
    }
    metadata.insert("type".into(), json!("track"));
    let mut value = json!({
        "type": 2,
        "name": "Spotify",
        "details": title,
        "state": artists,
        "sync_id": view.track_id,
        "timestamps": {"start": view.start_ms, "end": view.end_ms},
        "party": {"id": format!("spotify:{account}")},
        "flags": 48,
        "metadata": Value::Object(metadata),
    });
    if !assets.is_empty() {
        value["assets"] = Value::Object(assets);
    }
    if value.to_string().len() > MAX_CUSTOM_ACTIVITY_BYTES {
        return Err(invalid_activity("The Spotify activity is too large"));
    }
    Ok(value)
}

/// Builds the wire activity for one draft, resolving image URLs through Discord's media
/// proxy first. Shared by the settings-pane custom presence and the local RPC IPC server,
/// so both publish through exactly the same validation. A bad draft is rejected before
/// any request is made.
pub(crate) async fn resolved_activity_json(
    rest: &Arc<pc_http::HttpClient>,
    hub: &Arc<pc_store::ChangeHub>,
    draft: &CustomActivityView,
) -> Result<Value, CoreError> {
    let urls = external_images(draft)?;
    activity_json(draft, &urls)?;
    let resolved = if urls.is_empty() {
        Vec::new()
    } else {
        let rest = rest.clone();
        let changes = hub.clone();
        let application = draft.application_id.unwrap_or_default();
        crate::rt()
            .spawn(async move {
                rest.external_assets(application, &urls)
                    .await
                    .map_err(|error| crate::rest_error(error, &changes))
            })
            .await
            .map_err(|_| CoreError::Cancelled)??
    };
    activity_json(draft, &resolved)
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Only macOS registry rules and their public game titles cross the bridge.
    pub async fn mac_game_catalog(
        &self,
    ) -> Result<std::collections::HashMap<String, String>, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        crate::rt()
            .spawn(async move {
                rest.mac_game_catalog()
                    .await
                    .map_err(|error| crate::rest_error(error, &changes))
            })
            .await
            .map_err(|_| CoreError::Cancelled)?
    }

    /// Shows the user's own Rich Presence in place of the detected game, or stops with
    /// `None`. Image URLs are resolved through Discord first.
    pub async fn set_custom_activity(
        &self,
        account: u64,
        activity: Option<CustomActivityView>,
    ) -> Result<(), CoreError> {
        let value = match activity {
            Some(draft) => {
                let rest = self.rest_client()?;
                Some(resolved_activity_json(&rest, &self.hub, &draft).await?)
            }
            None => None,
        };
        let session = self.lifecycle.lock_recover();
        let session = session.session.as_ref().ok_or(CoreError::InvalidState {
            message: "Not connected".into(),
        })?;
        session.presence_commands.custom_activity(account, value);
        Ok(())
    }

    /// Only the game's display name crosses the native boundary.
    pub fn set_detected_game(&self, account: u64, name: Option<String>) -> Result<(), CoreError> {
        if name.as_deref().is_some_and(|s| {
            s.trim().is_empty()
                || s.chars().count() > 128
                || s.contains(['/', '\\'])
                || s.chars().any(char::is_control)
        }) {
            return Err(CoreError::InvalidState {
                message: "Invalid game name".into(),
            });
        }
        let session = self.lifecycle.lock_recover();
        let session = session.session.as_ref().ok_or(CoreError::InvalidState {
            message: "Not connected".into(),
        })?;
        session.presence_commands.game(account, name);
        Ok(())
    }

    /// Publishes one decoded Spotify track alongside the game/custom activity, or clears
    /// the Spotify slot with `None`. The party owner is the signed-in account itself.
    pub fn set_spotify_activity(
        &self,
        account: u64,
        activity: Option<SpotifyActivityView>,
    ) -> Result<(), CoreError> {
        let value = activity
            .as_ref()
            .map(|view| spotify_activity_json(&account.to_string(), view))
            .transpose()?;
        let session = self.lifecycle.lock_recover();
        let session = session.session.as_ref().ok_or(CoreError::InvalidState {
            message: "Not connected".into(),
        })?;
        session.presence_commands.spotify(account, value);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{Engine, engine::general_purpose::STANDARD};

    #[test]
    fn a_custom_activity_replaces_the_detected_game_and_invisible_hides_it() {
        let account = AccountState::default();
        account
            .apply_ready(json!({
                "user":{"id":"1"}, "sessions":[{"session_id":"all","status":"online"}],
                "user_settings":{"status":"online","show_current_game":true}
            }))
            .unwrap();
        let (sender, rx) = pc_gateway::presence_commands();
        let presence = SessionPresence::new(sender);
        presence.settings(&account, false, false);
        presence.game(1, Some("Chess".into()));
        let custom = json!({"type":3,"name":"Films"});
        presence.custom_activity(2, Some(custom.clone()));
        let activities = || rx.borrow().clone().unwrap().activities;
        assert_eq!(activities(), [json!({"type":0,"name":"Chess"})]);
        presence.custom_activity(1, Some(custom.clone()));
        assert_eq!(activities().as_slice(), std::slice::from_ref(&custom));
        presence.manual("invisible".into(), None);
        assert!(activities().is_empty());
        presence.manual("online".into(), None);
        assert_eq!(activities(), [custom]);
        presence.custom_activity(1, None);
        assert_eq!(activities(), [json!({"type":0,"name":"Chess"})]);
    }

    #[test]
    fn an_ipc_activity_replaces_the_game_but_not_an_explicit_custom_activity() {
        let account = AccountState::default();
        account
            .apply_ready(json!({
                "user":{"id":"1"}, "sessions":[{"session_id":"all","status":"online"}],
                "user_settings":{"status":"online","show_current_game":true}
            }))
            .unwrap();
        let (sender, rx) = pc_gateway::presence_commands();
        let presence = SessionPresence::new(sender);
        presence.settings(&account, false, false);
        presence.game(1, Some("Chess".into()));
        let activities = || rx.borrow().clone().unwrap().activities;
        let ipc = json!({"type":0,"name":"RPC Game","application_id":"42"});
        presence.ipc_activity(1, Some(ipc.clone()));
        assert_eq!(activities().as_slice(), std::slice::from_ref(&ipc));
        // An explicit settings-pane presence still wins over a connecting game.
        let custom = json!({"type":3,"name":"Films"});
        presence.custom_activity(1, Some(custom.clone()));
        assert_eq!(activities().as_slice(), std::slice::from_ref(&custom));
        presence.custom_activity(1, None);
        assert_eq!(activities().as_slice(), std::slice::from_ref(&ipc));
        // Clearing on disconnect falls back to the detected game, and another
        // account's IPC activity is never published.
        presence.ipc_activity(2, Some(ipc.clone()));
        presence.ipc_activity(1, None);
        assert_eq!(activities(), [json!({"type":0,"name":"Chess"})]);
        // Invisible hides the IPC activity like every other game slot.
        presence.ipc_activity(1, Some(ipc));
        presence.manual("invisible".into(), None);
        assert!(activities().is_empty());
    }

    #[test]
    fn a_custom_activity_builds_the_wire_shape_and_rejects_bad_drafts() {
        let draft = CustomActivityView {
            kind: 0,
            name: " My app ".into(),
            application_id: Some(42),
            details: Some("Details".into()),
            state: Some("".into()),
            start_ms: Some(1000),
            end_ms: Some(2000),
            large_image: Some("https://example.com/a.png".into()),
            large_text: Some("big".into()),
            small_image: Some("registered_key".into()),
            buttons: vec![CustomActivityButtonView {
                label: "Site".into(),
                url: "https://example.com".into(),
            }],
            party_current: Some(1),
            party_max: Some(4),
            ..Default::default()
        };
        let urls = external_images(&draft).unwrap();
        assert_eq!(urls, ["https://example.com/a.png"]);
        assert_eq!(
            activity_json(&draft, &["mp:external/a".into()]).unwrap(),
            json!({
                "type":0,"name":"My app","application_id":"42","details":"Details",
                "timestamps":{"start":1000,"end":2000},
                "assets":{"large_image":"mp:external/a","large_text":"big","small_image":"registered_key"},
                "buttons":["Site"],"metadata":{"button_urls":["https://example.com"]},
                "party":{"size":[1,4]}
            })
        );
        let broken = |edit: fn(&mut CustomActivityView)| {
            let mut copy = draft.clone();
            copy.large_image = None;
            edit(&mut copy);
            activity_json(&copy, &[]).is_err()
        };
        assert!(broken(|d| d.name = "  ".into()));
        assert!(broken(|d| d.kind = 4));
        assert!(broken(|d| d.kind = 1));
        assert!(broken(|d| d.end_ms = Some(500)));
        assert!(broken(|d| d.details = Some("x".repeat(129))));
        assert!(broken(|d| d.buttons[0].url = "javascript:alert(1)".into()));
        assert!(broken(|d| d.party_current = Some(5)));
        let mut no_app = draft.clone();
        no_app.application_id = None;
        assert!(external_images(&no_app).is_err());
    }

    #[test]
    fn detected_game_composes_with_settings_and_manual_presence() {
        let account = AccountState::default();
        account.apply_ready(json!({
            "user":{"id":"1"}, "sessions":[{"session_id":"all","status":"online"}],
            "user_settings":{"status":"dnd","custom_status":{"text":"Busy","emoji_name":"wave","emoji_id":"123"},"show_current_game":true}
        })).unwrap();
        let (sender, rx) = pc_gateway::presence_commands();
        let presence = SessionPresence::new(sender);
        presence.settings(&account, false, false);
        assert!(rx.borrow().is_none());
        presence.game(2, Some("Someone else's game".into()));
        assert!(rx.borrow().is_none());
        presence.game(1, Some("Chess".into()));
        let command = || rx.borrow().clone().unwrap();
        let game = json!({"type":0,"name":"Chess"});
        let custom = json!({"type":4,"name":"Custom Status","state":"Busy","emoji":{"name":"wave","id":"123"}});
        assert_eq!(command().status, "dnd");
        assert_eq!(command().activities, [game.clone(), custom.clone()]);
        presence.game(1, None);
        assert_eq!(command().activities, [custom]);
        let edited = json!({"type":4,"name":"Custom Status","state":"Editing"});
        presence.manual("idle".into(), Some(edited.clone()));
        presence.game(1, Some("Chess".into()));
        presence.settings(&account, false, false);
        assert_eq!(command().status, "idle");
        assert_eq!(command().activities, [game, edited.clone()]);
        presence.manual("invisible".into(), Some(edited.clone()));
        assert_eq!(
            command().activities.as_slice(),
            std::slice::from_ref(&edited)
        );
        // A sparse account settings-proto change disables sharing without touching the sidebar status.
        let settings = STANDARD.encode([0x5a, 2, 0x1a, 0]);
        account
            .apply_dispatch(
                "USER_SETTINGS_PROTO_UPDATE",
                json!({"settings":{"type":1,"proto":settings}}),
            )
            .unwrap();
        presence.settings(&account, false, false);
        presence.manual("online".into(), Some(edited.clone()));
        assert_eq!(command().activities, [edited]);
        account
            .apply_dispatch(
                "USER_SETTINGS_UPDATE",
                json!({"status":"idle","custom_status":null}),
            )
            .unwrap();
        presence.settings(&account, true, true);
        assert_eq!(command().status, "idle");
        assert!(command().activities.is_empty());
    }

    fn synthetic_track() -> SpotifyActivityView {
        SpotifyActivityView {
            track_id: "0123456789abcdefghijkl".into(),
            title: "Synthetic track".into(),
            artists: vec!["Synthetic artist".into(), "Second; artist".into()],
            album: Some("Synthetic album".into()),
            album_image_id: Some("ab67616d0000b2730123456789abcdef01234567".into()),
            album_id: Some("0123456789abcdefghijkl".into()),
            artist_ids: vec!["0123456789abcdefghijkl".into(), "not-valid".into()],
            context_uri: Some("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M".into()),
            start_ms: 1_800_000_000_000,
            end_ms: 1_800_000_150_000,
        }
    }

    #[test]
    fn a_spotify_track_builds_the_listening_wire_shape() {
        assert_eq!(
            spotify_activity_json("1", &synthetic_track()).unwrap(),
            json!({
                "type":2,"name":"Spotify",
                "details":"Synthetic track",
                "state":"Synthetic artist; Second artist",
                "sync_id":"0123456789abcdefghijkl",
                "timestamps":{"start":1_800_000_000_000_i64,"end":1_800_000_150_000_i64},
                "assets":{
                    "large_image":"spotify:ab67616d0000b2730123456789abcdef01234567",
                    "large_text":"Synthetic album"
                },
                "party":{"id":"spotify:1"},
                "flags":48,
                "metadata":{
                    "album_id":"0123456789abcdefghijkl",
                    "artist_ids":["0123456789abcdefghijkl"],
                    "context_uri":"spotify:playlist:37i9dQZF1DXcBWIGoYBM5M",
                    "type":"track"
                }
            })
        );
        // An unusable cover id is dropped, never sent, and the track still publishes.
        let mut bare = synthetic_track();
        bare.album_image_id = Some("../../secret".into());
        bare.album = None;
        bare.album_id = None;
        bare.artist_ids.clear();
        bare.context_uri = None;
        let wire = spotify_activity_json("1", &bare).unwrap();
        assert!(wire.get("assets").is_none());
        assert_eq!(wire["metadata"], json!({"type": "track"}));
        let broken = |edit: fn(&mut SpotifyActivityView)| {
            let mut copy = synthetic_track();
            edit(&mut copy);
            spotify_activity_json("1", &copy).is_err()
        };
        assert!(broken(|d| d.track_id = "short".into()));
        assert!(broken(|d| d.track_id = "../invalid".into()));
        assert!(broken(|d| d.title = "  ".into()));
        assert!(broken(|d| d.artists.clear()));
        assert!(broken(|d| d.end_ms = d.start_ms));
        assert!(broken(|d| d.start_ms = 0));
        assert!(spotify_activity_json("someone", &synthetic_track()).is_err());
        assert!(spotify_activity_json("", &synthetic_track()).is_err());
    }

    #[test]
    fn spotify_coexists_with_game_custom_activity_and_custom_status() {
        let account = AccountState::default();
        account
            .apply_ready(json!({
                "user":{"id":"1"}, "sessions":[{"session_id":"all","status":"online"}],
                "user_settings":{"status":"online","custom_status":{"text":"Busy"},"show_current_game":true}
            }))
            .unwrap();
        let (sender, rx) = pc_gateway::presence_commands();
        let presence = SessionPresence::new(sender);
        presence.settings(&account, false, false);
        let activities = || rx.borrow().clone().unwrap().activities;
        let spotify = spotify_activity_json("1", &synthetic_track()).unwrap();
        let custom_status = json!({"type":4,"name":"Custom Status","state":"Busy"});
        // Another account's playback is never published, and clearing nothing is a no-op.
        presence.spotify(2, Some(spotify.clone()));
        assert!(rx.borrow().is_none());
        presence.spotify(1, Some(spotify.clone()));
        assert_eq!(activities(), [spotify.clone(), custom_status.clone()]);
        presence.game(1, Some("Chess".into()));
        let game = json!({"type":0,"name":"Chess"});
        assert_eq!(
            activities(),
            [game.clone(), spotify.clone(), custom_status.clone()]
        );
        // The user's own Rich Presence takes the game slot; Spotify stays beside it.
        let custom = json!({"type":3,"name":"Films"});
        presence.custom_activity(1, Some(custom.clone()));
        assert_eq!(
            activities(),
            [custom.clone(), spotify.clone(), custom_status.clone()]
        );
        presence.custom_activity(1, None);
        // Pausing clears only the Spotify slot.
        presence.spotify(1, None);
        assert_eq!(activities(), [game, custom_status.clone()]);
        // Invisible hides Spotify and the game.
        presence.spotify(1, Some(spotify));
        presence.manual("invisible".into(), None);
        assert!(activities().is_empty());
        presence.manual("online".into(), None);
        assert_eq!(activities().len(), 2);
        assert_eq!(activities()[1]["name"], "Spotify");
        // Turning game sharing off does not hide Spotify: it has its own switches.
        account
            .apply_dispatch("USER_SETTINGS_UPDATE", json!({"show_current_game": false}))
            .unwrap();
        presence.settings(&account, false, false);
        assert_eq!(activities().len(), 1);
        assert_eq!(activities()[0]["name"], "Spotify");
    }

    #[test]
    fn an_oversized_combined_presence_drops_only_spotify() {
        let account = AccountState::default();
        account
            .apply_ready(json!({
                "user":{"id":"1"}, "sessions":[{"session_id":"all","status":"online"}],
                "user_settings":{"status":"online","show_current_game":true}
            }))
            .unwrap();
        let (sender, rx) = pc_gateway::presence_commands();
        let presence = SessionPresence::new(sender);
        presence.settings(&account, false, false);
        let custom = json!({"type":0,"name":"Big","details":"d".repeat(3500)});
        presence.custom_activity(1, Some(custom.clone()));
        presence.spotify(
            1,
            Some(spotify_activity_json("1", &synthetic_track()).unwrap()),
        );
        let activities = rx.borrow().clone().unwrap().activities;
        assert_eq!(activities, [custom]);
    }
}
