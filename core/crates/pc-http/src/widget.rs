//! Guild widget settings and the public widget payload. See docs/guild-widget.md.
use crate::{Error, HttpClient};
use pc_model::Snowflake;

#[derive(Debug, thiserror::Error)]
pub enum WidgetError {
    #[error("invalid widget input")]
    InvalidInput,
    #[error(transparent)]
    Http(#[from] Error),
}

/// The widget settings a guild can change. `channel_id` is the invite channel the
/// public widget points at; Discord clears it when the widget is disabled.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildWidgetSettings {
    pub enabled: bool,
    pub channel_id: Option<Snowflake>,
}

/// One channel the public widget advertises.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WidgetChannel {
    pub id: Snowflake,
    pub name: String,
    pub position: i64,
}

/// One member the public widget advertises. The payload carries no id, only a name.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WidgetMember {
    pub username: String,
    pub status: Option<String>,
    pub avatar_url: Option<String>,
}

/// The anonymous payload served by `GET /guilds/{guild}/widget.json`. It is what an
/// embedded widget shows, so it carries no ids beyond the channels.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildWidget {
    pub name: String,
    pub instant_invite: Option<String>,
    pub presence_count: u64,
    pub channels: Vec<WidgetChannel>,
    pub members: Vec<WidgetMember>,
}

fn settings(value: &serde_json::Value) -> GuildWidgetSettings {
    GuildWidgetSettings {
        enabled: value
            .get("enabled")
            .and_then(serde_json::Value::as_bool)
            .unwrap_or(false),
        channel_id: value
            .get("channel_id")
            .and_then(serde_json::Value::as_str)
            .and_then(|id| id.parse::<u64>().ok())
            .filter(|id| *id != 0)
            .map(Snowflake),
    }
}

fn widget(value: &serde_json::Value) -> GuildWidget {
    let text = |key: &str| {
        value
            .get(key)
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default()
            .to_owned()
    };
    GuildWidget {
        name: text("name"),
        instant_invite: value
            .get("instant_invite")
            .and_then(serde_json::Value::as_str)
            .filter(|invite| !invite.is_empty())
            .map(str::to_owned),
        presence_count: value
            .get("presence_count")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(0),
        channels: value
            .get("channels")
            .and_then(serde_json::Value::as_array)
            .map(|channels| {
                channels
                    .iter()
                    .filter_map(|channel| {
                        Some(WidgetChannel {
                            id: channel
                                .get("id")
                                .and_then(serde_json::Value::as_str)
                                .and_then(|id| id.parse::<u64>().ok())
                                .filter(|id| *id != 0)
                                .map(Snowflake)?,
                            name: channel
                                .get("name")
                                .and_then(serde_json::Value::as_str)
                                .unwrap_or_default()
                                .to_owned(),
                            position: channel
                                .get("position")
                                .and_then(serde_json::Value::as_i64)
                                .unwrap_or(0),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default(),
        members: value
            .get("members")
            .and_then(serde_json::Value::as_array)
            .map(|members| {
                members
                    .iter()
                    .filter_map(|member| {
                        let username = member
                            .get("username")
                            .and_then(serde_json::Value::as_str)
                            .filter(|name| !name.is_empty())?;
                        Some(WidgetMember {
                            username: username.to_owned(),
                            status: member
                                .get("status")
                                .and_then(serde_json::Value::as_str)
                                .map(str::to_owned),
                            avatar_url: member
                                .get("avatar_url")
                                .and_then(serde_json::Value::as_str)
                                .filter(|url| !url.is_empty())
                                .map(str::to_owned),
                        })
                    })
                    .collect()
            })
            .unwrap_or_default(),
    }
}

impl HttpClient {
    /// The guild's widget settings. Requires `MANAGE_GUILD`.
    pub async fn guild_widget_settings(
        &self,
        guild: u64,
    ) -> Result<GuildWidgetSettings, WidgetError> {
        if guild == 0 {
            return Err(WidgetError::InvalidInput);
        }
        let body: serde_json::Value = self
            .request("GET", format!("/guilds/{guild}/widget"), None)
            .await?;
        Ok(settings(&body))
    }

    /// Enables or disables the widget and picks its invite channel. A disabled widget
    /// cannot name a channel, so the channel is dropped in that case.
    pub async fn modify_guild_widget(
        &self,
        guild: u64,
        enabled: bool,
        channel: Option<u64>,
    ) -> Result<GuildWidgetSettings, WidgetError> {
        if guild == 0 || channel == Some(0) {
            return Err(WidgetError::InvalidInput);
        }
        let channel = if enabled { channel } else { None };
        let body: serde_json::Value = self
            .request(
                "PATCH",
                format!("/guilds/{guild}/widget"),
                Some(
                    serde_json::json!({
                        "enabled": enabled,
                        "channel_id": channel.map(|id| id.to_string()),
                    })
                    .to_string()
                    .into_bytes(),
                ),
            )
            .await?;
        Ok(settings(&body))
    }

    /// The anonymous widget payload. Discord serves it without authentication, but the
    /// client still sends its token because it goes through the same transport.
    pub async fn guild_widget(&self, guild: u64) -> Result<GuildWidget, WidgetError> {
        if guild == 0 {
            return Err(WidgetError::InvalidInput);
        }
        let body: serde_json::Value = self
            .request("GET", format!("/guilds/{guild}/widget.json"), None)
            .await?;
        Ok(widget(&body))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    #[tokio::test]
    async fn widget_settings_use_the_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(200, json!({"enabled": true, "channel_id": "5"}), &[]),
            response(200, json!({"enabled": false, "channel_id": null}), &[]),
        ]);
        assert_eq!(
            client.guild_widget_settings(9).await.unwrap(),
            GuildWidgetSettings {
                enabled: true,
                channel_id: Some(Snowflake(5))
            }
        );
        assert_eq!(
            client.modify_guild_widget(9, false, Some(5)).await.unwrap(),
            GuildWidgetSettings::default()
        );
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/9/widget"
        );
        assert_eq!(requests[1].1.method, "PATCH");
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/guilds/9/widget"
        );
        // A disabled widget cannot name a channel, so the channel is dropped.
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"enabled": false, "channel_id": null})
        );
    }

    #[tokio::test]
    async fn widget_input_is_validated_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.guild_widget_settings(0).await,
            Err(WidgetError::InvalidInput)
        ));
        assert!(matches!(
            client.modify_guild_widget(0, true, None).await,
            Err(WidgetError::InvalidInput)
        ));
        assert!(matches!(
            client.modify_guild_widget(9, true, Some(0)).await,
            Err(WidgetError::InvalidInput)
        ));
        assert!(matches!(
            client.guild_widget(0).await,
            Err(WidgetError::InvalidInput)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn the_public_widget_payload_is_read_without_inventing_fields() {
        let (client, fake) = client(vec![response(
            200,
            json!({
                "id": "9",
                "name": "PaneCord",
                "instant_invite": "abc",
                "presence_count": 12,
                "channels": [
                    {"id": "5", "name": "general", "position": 0},
                    {"id": "0", "name": "bad", "position": 1},
                    {"name": "no id", "position": 2}
                ],
                "members": [
                    {"id": "0", "username": "jordan", "status": "online",
                     "avatar_url": "https://cdn.discordapp.com/avatars/1/a.png"},
                    {"id": "0", "status": "online"},
                    {"id": "0", "username": ""}
                ]
            }),
            &[],
        )]);
        let widget = client.guild_widget(9).await.unwrap();
        assert_eq!(widget.name, "PaneCord");
        assert_eq!(widget.instant_invite.as_deref(), Some("abc"));
        assert_eq!(widget.presence_count, 12);
        assert_eq!(widget.channels.len(), 1);
        assert_eq!(widget.channels[0].id, Snowflake(5));
        assert_eq!(widget.channels[0].name, "general");
        assert_eq!(widget.members.len(), 1);
        assert_eq!(widget.members[0].username, "jordan");
        assert_eq!(widget.members[0].status.as_deref(), Some("online"));
        assert_eq!(
            fake.requests.lock().unwrap()[0].1.url,
            "https://discord.com/api/v9/guilds/9/widget.json"
        );
    }

    #[tokio::test]
    async fn an_empty_widget_payload_reads_as_defaults() {
        let (client, _) = client(vec![response(200, json!({}), &[])]);
        assert_eq!(
            client.guild_widget(9).await.unwrap(),
            GuildWidget::default()
        );
    }
}
