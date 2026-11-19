//! Guild-level notification settings. See docs/guild-notifications.md.
use crate::{ChannelMuteConfig, Error, HttpClient};
use pc_account::NotificationLevel;

/// The guild-wide fields of one guild's settings. A field stays `None` until the caller
/// supplies it, so a patch only ever sends what changed.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildNotificationPatch {
    pub message_notifications: Option<NotificationLevel>,
    pub muted: Option<bool>,
    pub mute_config: Option<ChannelMuteConfig>,
    /// Send `"mute_config": null`, which is how Discord clears a stored window. `mute_config`
    /// alone cannot express it, because `None` there means "leave the field out".
    pub clear_mute_config: bool,
    pub suppress_everyone: Option<bool>,
    pub suppress_roles: Option<bool>,
    pub mobile_push: Option<bool>,
}

impl GuildNotificationPatch {
    /// The JSON body for `PATCH /users/@me/guilds/{guild}/settings`. An empty patch is
    /// rejected rather than sent, because Discord would answer with the unchanged object
    /// and the caller would have no way to tell a no-op from a success.
    pub fn body(&self) -> Result<serde_json::Value, Error> {
        let mut fields = serde_json::Map::new();
        if let Some(level) = self.message_notifications {
            fields.insert("message_notifications".into(), level.raw().into());
        }
        if let Some(value) = self.muted {
            fields.insert("muted".into(), value.into());
        }
        if self.clear_mute_config && self.mute_config.is_some() {
            return Err(Error::InvalidGuildSettings);
        }
        if self.clear_mute_config {
            fields.insert("mute_config".into(), serde_json::Value::Null);
        } else if let Some(config) = &self.mute_config {
            if config
                .end_time
                .as_ref()
                .is_some_and(|end| end.is_empty() || end.chars().any(char::is_control))
            {
                return Err(Error::InvalidGuildSettings);
            }
            fields.insert(
                "mute_config".into(),
                serde_json::json!({
                    "selected_time_window": config.selected_time_window,
                    "end_time": config.end_time,
                }),
            );
        }
        if let Some(value) = self.suppress_everyone {
            fields.insert("suppress_everyone".into(), value.into());
        }
        if let Some(value) = self.suppress_roles {
            fields.insert("suppress_roles".into(), value.into());
        }
        if let Some(value) = self.mobile_push {
            fields.insert("mobile_push".into(), value.into());
        }
        if fields.is_empty() {
            return Err(Error::InvalidGuildSettings);
        }
        Ok(serde_json::Value::Object(fields))
    }
}

impl HttpClient {
    /// The account's settings for one guild: notification level, mute state, mention
    /// suppression and mobile push. The response also carries the channel overrides, which
    /// the caller folds into its own projection.
    pub async fn read_guild_notifications(&self, guild: u64) -> Result<serde_json::Value, Error> {
        if guild == 0 {
            return Err(Error::InvalidId);
        }
        self.request("GET", format!("/users/@me/guilds/{guild}/settings"), None)
            .await
    }

    /// Modify only the supplied guild-wide fields. Returns the updated settings JSON.
    pub async fn update_guild_notifications(
        &self,
        guild: u64,
        patch: GuildNotificationPatch,
    ) -> Result<serde_json::Value, Error> {
        if guild == 0 {
            return Err(Error::InvalidId);
        }
        let body = patch.body()?;
        self.request(
            "PATCH",
            format!("/users/@me/guilds/{guild}/settings"),
            Some(body.to_string().into_bytes()),
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    fn settings() -> serde_json::Value {
        json!({
            "guild_id": "5",
            "message_notifications": 1,
            "muted": false,
            "mute_config": null,
            "suppress_everyone": false,
            "suppress_roles": false,
            "mobile_push": true,
            "channel_overrides": [{"channel_id": "9", "muted": true}]
        })
    }

    #[tokio::test]
    async fn guild_notifications_use_the_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(200, settings(), &[]),
            response(200, settings(), &[]),
        ]);
        let read = client.read_guild_notifications(5).await.unwrap();
        assert_eq!(read["message_notifications"], json!(1));
        let written = client
            .update_guild_notifications(
                5,
                GuildNotificationPatch {
                    message_notifications: Some(NotificationLevel::Nothing),
                    muted: Some(true),
                    mute_config: Some(ChannelMuteConfig {
                        selected_time_window: 3600,
                        end_time: Some("2024-05-01T12:00:00+00:00".into()),
                    }),
                    clear_mute_config: false,
                    suppress_everyone: Some(true),
                    suppress_roles: Some(false),
                    mobile_push: Some(false),
                },
            )
            .await
            .unwrap();
        assert_eq!(written["guild_id"], json!("5"));
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "GET");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/users/@me/guilds/5/settings"
        );
        assert_eq!(requests[1].1.method, "PATCH");
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/users/@me/guilds/5/settings"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].1.body.as_ref().unwrap())
                .unwrap(),
            json!({
                "message_notifications": 2,
                "muted": true,
                "mute_config": {"selected_time_window": 3600, "end_time": "2024-05-01T12:00:00+00:00"},
                "suppress_everyone": true,
                "suppress_roles": false,
                "mobile_push": false
            })
        );
    }

    #[tokio::test]
    async fn a_partial_guild_patch_sends_only_the_supplied_fields() {
        let (client, fake) = client(vec![response(200, settings(), &[])]);
        client
            .update_guild_notifications(
                5,
                GuildNotificationPatch {
                    mobile_push: Some(false),
                    ..GuildNotificationPatch::default()
                },
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"mobile_push": false})
        );
    }

    #[tokio::test]
    async fn invalid_guild_notification_input_is_rejected_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.read_guild_notifications(0).await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .update_guild_notifications(0, GuildNotificationPatch::default())
                .await,
            Err(Error::InvalidId)
        ));
        assert!(matches!(
            client
                .update_guild_notifications(5, GuildNotificationPatch::default())
                .await,
            Err(Error::InvalidGuildSettings)
        ));
        assert!(matches!(
            client
                .update_guild_notifications(
                    5,
                    GuildNotificationPatch {
                        mute_config: Some(ChannelMuteConfig {
                            selected_time_window: 60,
                            end_time: Some(String::new()),
                        }),
                        ..GuildNotificationPatch::default()
                    }
                )
                .await,
            Err(Error::InvalidGuildSettings)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
}

#[cfg(test)]
mod clear_window_tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    fn settings() -> serde_json::Value {
        json!({"guild_id": "5", "muted": false, "mute_config": null})
    }

    #[tokio::test]
    async fn a_cleared_mute_window_is_sent_as_an_explicit_null() {
        let (client, fake) = client(vec![response(200, settings(), &[])]);
        client
            .update_guild_notifications(
                5,
                GuildNotificationPatch {
                    muted: Some(false),
                    clear_mute_config: true,
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"muted": false, "mute_config": null})
        );
    }

    #[tokio::test]
    async fn a_window_and_a_clear_at_once_are_rejected() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client
                .update_guild_notifications(
                    5,
                    GuildNotificationPatch {
                        mute_config: Some(ChannelMuteConfig::default()),
                        clear_mute_config: true,
                        ..Default::default()
                    },
                )
                .await,
            Err(Error::InvalidGuildSettings)
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }
}
