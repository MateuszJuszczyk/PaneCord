//! Component interactions and modal submits. See docs/interaction-modals.md.
//!
//! Discord's client-side `POST /interactions` accepts a component press (type 3) and a
//! modal submit (type 5) without an interaction id or token, the same way the slash
//! command path already posts type 2. Both routes return the callback body, which the
//! caller classifies.
use crate::{Error, HttpClient};
use pc_model::Snowflake;

/// Discord's ceiling for one `custom_id`.
pub const MAX_CUSTOM_ID: usize = 100;
/// Discord's ceiling for the values one select sends back.
pub const MAX_SELECT_VALUES: usize = 25;
/// Discord's ceiling for the text inputs one modal carries.
pub const MAX_MODAL_INPUTS: usize = 5;
/// Discord's ceiling for the text one modal input holds.
pub const MAX_MODAL_VALUE: usize = 4000;

#[derive(Debug, thiserror::Error)]
pub enum InteractionError {
    #[error("invalid interaction input")]
    InvalidInput,
    #[error(transparent)]
    Http(#[from] Error),
}

/// The component kinds a press can come from. The numbers are Discord's component types.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ComponentKind {
    Button,
    StringSelect,
    UserSelect,
    RoleSelect,
    MentionableSelect,
    ChannelSelect,
}

impl ComponentKind {
    /// The component type Discord expects in `data.component_type`.
    pub fn wire(self) -> u8 {
        match self {
            ComponentKind::Button => 2,
            ComponentKind::StringSelect => 3,
            ComponentKind::UserSelect => 5,
            ComponentKind::RoleSelect => 6,
            ComponentKind::MentionableSelect => 7,
            ComponentKind::ChannelSelect => 8,
        }
    }

    /// The kind for one component type, or nil for a type this build cannot press.
    pub fn from_wire(value: u8) -> Option<Self> {
        match value {
            2 => Some(ComponentKind::Button),
            3 => Some(ComponentKind::StringSelect),
            5 => Some(ComponentKind::UserSelect),
            6 => Some(ComponentKind::RoleSelect),
            7 => Some(ComponentKind::MentionableSelect),
            8 => Some(ComponentKind::ChannelSelect),
            _ => None,
        }
    }

    /// True for the kinds that send a value list back.
    pub fn is_select(self) -> bool {
        self != ComponentKind::Button
    }
}

/// One filled-in text input of a modal submit.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ModalInput {
    pub custom_id: String,
    pub value: String,
}

fn valid_custom_id(custom_id: &str) -> bool {
    !custom_id.is_empty() && custom_id.chars().count() <= MAX_CUSTOM_ID
}

fn validate_ids(
    application: u64,
    guild: Option<u64>,
    channel: u64,
) -> Result<(), InteractionError> {
    if application == 0 || channel == 0 || guild == Some(0) {
        return Err(InteractionError::InvalidInput);
    }
    Ok(())
}

impl HttpClient {
    /// Press one button or pick one select option on a message. A button sends no values;
    /// a select sends the values the user picked, which may be empty when its minimum is
    /// zero.
    #[allow(clippy::too_many_arguments)]
    pub async fn message_component_interaction(
        &self,
        application: u64,
        guild: Option<u64>,
        channel: u64,
        message: u64,
        custom_id: &str,
        kind: ComponentKind,
        values: Vec<String>,
    ) -> Result<serde_json::Value, InteractionError> {
        validate_ids(application, guild, channel)?;
        if message == 0 || !valid_custom_id(custom_id) {
            return Err(InteractionError::InvalidInput);
        }
        if kind == ComponentKind::Button && !values.is_empty() {
            return Err(InteractionError::InvalidInput);
        }
        if values.len() > MAX_SELECT_VALUES
            || values
                .iter()
                .any(|value| value.is_empty() || value.chars().count() > MAX_CUSTOM_ID)
        {
            return Err(InteractionError::InvalidInput);
        }
        let mut data = serde_json::Map::new();
        data.insert("component_type".into(), kind.wire().into());
        data.insert("custom_id".into(), custom_id.into());
        if !values.is_empty() {
            data.insert("values".into(), serde_json::json!(values));
        }
        let mut body = serde_json::Map::new();
        body.insert("type".into(), 3.into());
        body.insert("application_id".into(), application.to_string().into());
        if let Some(guild) = guild {
            body.insert("guild_id".into(), guild.to_string().into());
        }
        body.insert("channel_id".into(), channel.to_string().into());
        body.insert("message_id".into(), message.to_string().into());
        body.insert("data".into(), serde_json::Value::Object(data));
        Ok(self
            .request(
                "POST",
                "/interactions".into(),
                Some(serde_json::Value::Object(body).to_string().into_bytes()),
            )
            .await?)
    }

    /// Submit one filled-in modal. Each input becomes its own action row, which is the
    /// shape Discord's modal submit expects.
    pub async fn submit_modal(
        &self,
        application: u64,
        guild: Option<u64>,
        channel: u64,
        custom_id: &str,
        inputs: Vec<ModalInput>,
    ) -> Result<serde_json::Value, InteractionError> {
        validate_ids(application, guild, channel)?;
        if !valid_custom_id(custom_id) || inputs.is_empty() || inputs.len() > MAX_MODAL_INPUTS {
            return Err(InteractionError::InvalidInput);
        }
        let mut seen = std::collections::HashSet::new();
        for input in &inputs {
            if !valid_custom_id(&input.custom_id)
                || input.value.chars().count() > MAX_MODAL_VALUE
                || !seen.insert(input.custom_id.as_str())
            {
                return Err(InteractionError::InvalidInput);
            }
        }
        let rows: Vec<serde_json::Value> = inputs
            .iter()
            .map(|input| {
                serde_json::json!({
                    "type": 1,
                    "components": [{
                        "type": 4,
                        "custom_id": input.custom_id,
                        "value": input.value,
                    }],
                })
            })
            .collect();
        let mut body = serde_json::Map::new();
        body.insert("type".into(), 5.into());
        body.insert("application_id".into(), application.to_string().into());
        if let Some(guild) = guild {
            body.insert("guild_id".into(), guild.to_string().into());
        }
        body.insert("channel_id".into(), channel.to_string().into());
        body.insert(
            "data".into(),
            serde_json::json!({ "custom_id": custom_id, "components": rows }),
        );
        Ok(self
            .request(
                "POST",
                "/interactions".into(),
                Some(serde_json::Value::Object(body).to_string().into_bytes()),
            )
            .await?)
    }
}

/// The application a message's components belong to: the id of the user that authored it.
/// A webhook message has no application, so it cannot carry a pressable component.
pub fn component_application(author: Snowflake) -> Option<Snowflake> {
    (author.0 != 0).then_some(author)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    fn body(fake: &crate::tests::Fake, index: usize) -> serde_json::Value {
        let requests = fake.requests.lock().unwrap();
        serde_json::from_slice(requests[index].1.body.as_ref().unwrap()).unwrap()
    }

    #[tokio::test]
    async fn a_button_press_uses_the_expected_wire_contract() {
        let (client, fake) = client(vec![response(200, json!({"type": 4, "data": {}}), &[])]);
        client
            .message_component_interaction(
                5,
                Some(9),
                10,
                11,
                "vote:yes",
                ComponentKind::Button,
                vec![],
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(requests[0].1.url, "https://discord.com/api/v9/interactions");
        drop(requests);
        assert_eq!(
            body(&fake, 0),
            json!({
                "type": 3,
                "application_id": "5",
                "guild_id": "9",
                "channel_id": "10",
                "message_id": "11",
                "data": {"component_type": 2, "custom_id": "vote:yes"},
            })
        );
    }

    #[tokio::test]
    async fn a_select_pick_carries_its_values_and_omits_an_absent_guild() {
        let (client, fake) = client(vec![response(200, json!({"type": 4, "data": {}}), &[])]);
        client
            .message_component_interaction(
                5,
                None,
                10,
                11,
                "pick",
                ComponentKind::StringSelect,
                vec!["a".into(), "b".into()],
            )
            .await
            .unwrap();
        let sent = body(&fake, 0);
        assert_eq!(sent["data"]["component_type"], json!(3));
        assert_eq!(sent["data"]["values"], json!(["a", "b"]));
        assert!(sent.get("guild_id").is_none());
    }

    #[tokio::test]
    async fn every_select_kind_maps_to_its_component_type() {
        for (kind, wire) in [
            (ComponentKind::Button, 2),
            (ComponentKind::StringSelect, 3),
            (ComponentKind::UserSelect, 5),
            (ComponentKind::RoleSelect, 6),
            (ComponentKind::MentionableSelect, 7),
            (ComponentKind::ChannelSelect, 8),
        ] {
            assert_eq!(kind.wire(), wire);
            assert_eq!(ComponentKind::from_wire(wire), Some(kind));
        }
        assert_eq!(ComponentKind::from_wire(1), None);
        assert_eq!(ComponentKind::from_wire(4), None);
        assert_eq!(ComponentKind::from_wire(9), None);
        assert!(!ComponentKind::Button.is_select());
        assert!(ComponentKind::ChannelSelect.is_select());
    }

    #[tokio::test]
    async fn a_component_press_rejects_bad_input_before_transport() {
        let (client, fake) = client(vec![]);
        let long = "x".repeat(MAX_CUSTOM_ID + 1);
        let cases = [
            client
                .message_component_interaction(0, None, 10, 11, "a", ComponentKind::Button, vec![])
                .await,
            client
                .message_component_interaction(
                    5,
                    Some(0),
                    10,
                    11,
                    "a",
                    ComponentKind::Button,
                    vec![],
                )
                .await,
            client
                .message_component_interaction(5, None, 0, 11, "a", ComponentKind::Button, vec![])
                .await,
            client
                .message_component_interaction(5, None, 10, 0, "a", ComponentKind::Button, vec![])
                .await,
            client
                .message_component_interaction(5, None, 10, 11, "", ComponentKind::Button, vec![])
                .await,
            client
                .message_component_interaction(
                    5,
                    None,
                    10,
                    11,
                    &long,
                    ComponentKind::Button,
                    vec![],
                )
                .await,
            client
                .message_component_interaction(
                    5,
                    None,
                    10,
                    11,
                    "a",
                    ComponentKind::Button,
                    vec!["x".into()],
                )
                .await,
            client
                .message_component_interaction(
                    5,
                    None,
                    10,
                    11,
                    "a",
                    ComponentKind::StringSelect,
                    vec!["".into()],
                )
                .await,
            client
                .message_component_interaction(
                    5,
                    None,
                    10,
                    11,
                    "a",
                    ComponentKind::StringSelect,
                    vec!["x".into(); MAX_SELECT_VALUES + 1],
                )
                .await,
        ];
        for case in cases {
            assert!(matches!(case, Err(InteractionError::InvalidInput)));
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_modal_submit_uses_the_expected_wire_contract() {
        let (client, fake) = client(vec![response(200, json!({"type": 4, "data": {}}), &[])]);
        client
            .submit_modal(
                5,
                Some(9),
                10,
                "report",
                vec![
                    ModalInput {
                        custom_id: "reason".into(),
                        value: "spam".into(),
                    },
                    ModalInput {
                        custom_id: "detail".into(),
                        value: "".into(),
                    },
                ],
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.url, "https://discord.com/api/v9/interactions");
        drop(requests);
        assert_eq!(
            body(&fake, 0),
            json!({
                "type": 5,
                "application_id": "5",
                "guild_id": "9",
                "channel_id": "10",
                "data": {
                    "custom_id": "report",
                    "components": [
                        {"type": 1, "components": [{"type": 4, "custom_id": "reason", "value": "spam"}]},
                        {"type": 1, "components": [{"type": 4, "custom_id": "detail", "value": ""}]},
                    ],
                },
            })
        );
    }

    #[tokio::test]
    async fn a_modal_submit_rejects_bad_input_before_transport() {
        let (client, fake) = client(vec![]);
        let input = |id: &str| ModalInput {
            custom_id: id.into(),
            value: "v".into(),
        };
        let long = "x".repeat(MAX_CUSTOM_ID + 1);
        let cases = [
            client
                .submit_modal(0, None, 10, "m", vec![input("a")])
                .await,
            client
                .submit_modal(5, Some(0), 10, "m", vec![input("a")])
                .await,
            client.submit_modal(5, None, 0, "m", vec![input("a")]).await,
            client.submit_modal(5, None, 10, "", vec![input("a")]).await,
            client
                .submit_modal(5, None, 10, &long, vec![input("a")])
                .await,
            client.submit_modal(5, None, 10, "m", vec![]).await,
            client
                .submit_modal(5, None, 10, "m", vec![input("a"); MAX_MODAL_INPUTS + 1])
                .await,
            client
                .submit_modal(5, None, 10, "m", vec![input("a"), input("a")])
                .await,
            client
                .submit_modal(
                    5,
                    None,
                    10,
                    "m",
                    vec![ModalInput {
                        custom_id: "a".into(),
                        value: "x".repeat(MAX_MODAL_VALUE + 1),
                    }],
                )
                .await,
        ];
        for case in cases {
            assert!(matches!(case, Err(InteractionError::InvalidInput)));
        }
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[test]
    fn a_component_needs_an_authoring_application() {
        assert_eq!(component_application(Snowflake(5)), Some(Snowflake(5)));
        assert_eq!(component_application(Snowflake(0)), None);
    }
}
