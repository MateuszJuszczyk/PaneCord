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
        if let Some((id, game)) = &d.game
            && d.sharing
            && d.account.as_ref() == Some(id)
            && status != "invisible"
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
