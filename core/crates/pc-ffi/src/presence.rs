//! Compose one opcode 3 from independent account settings, sidebar edits and the local game.
use pc_account::{AccountState, OwnPresence};
use pc_gateway::PresenceCommand;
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
        let mut d = self.desired.lock().unwrap();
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
        } else if let Some((id, game)) = &d.game
            && visible
            && owned(id)
        {
            activities.push(json!({"type":0,"name":game}));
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
        let mut d = self.desired.lock().unwrap();
        d.manual_status = Some(status);
        d.manual_custom = Some(custom);
        self.publish(&d);
    }

    fn game(&self, account: u64, name: Option<String>) {
        let mut d = self.desired.lock().unwrap();
        let id = account.to_string();
        if d.account.as_ref().is_some_and(|connected| connected != &id) {
            return;
        }
        d.game = name.map(|name| (id, name));
        self.publish(&d);
    }

    fn custom_activity(&self, account: u64, activity: Option<Value>) {
        let mut d = self.desired.lock().unwrap();
        let id = account.to_string();
        if d.account.as_ref().is_some_and(|connected| connected != &id) {
            return;
        }
        d.custom_activity = activity.map(|activity| (id, activity));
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
                // Reject a bad draft before any request is made.
                let urls = external_images(&draft)?;
                activity_json(&draft, &urls)?;
                let resolved = if urls.is_empty() {
                    Vec::new()
                } else {
                    let rest = self.rest_client()?;
                    let changes = self.hub.clone();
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
                Some(activity_json(&draft, &resolved)?)
            }
            None => None,
        };
        let session = self.lifecycle.lock().unwrap();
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
        let session = self.lifecycle.lock().unwrap();
        let session = session.session.as_ref().ok_or(CoreError::InvalidState {
            message: "Not connected".into(),
        })?;
        session.presence_commands.game(account, name);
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
}
