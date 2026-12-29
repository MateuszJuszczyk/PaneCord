//! Guild-level notification settings. See docs/guild-notifications.md.
use crate::*;

/// One guild's notification settings. `known` distinguishes a guild whose settings were
/// never received from one that simply has every field at its default.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildNotificationSettingsView {
    pub known: bool,
    pub message_notifications: Option<u64>,
    pub muted: Option<bool>,
    pub mute_config: Option<ChannelMuteConfig>,
    pub suppress_everyone: Option<bool>,
    pub suppress_roles: Option<bool>,
    pub mobile_push: Option<bool>,
    /// How many channels carry their own override, so the sheet can say so without
    /// listing them.
    pub channel_override_count: u64,
}

fn project_guild_notifications(
    snapshot: &pc_account::AccountSnapshot,
    guild: u64,
) -> GuildNotificationSettingsView {
    let settings = snapshot.guild_notifications.get(&guild.to_string());
    GuildNotificationSettingsView {
        known: settings.is_some(),
        message_notifications: settings.and_then(|g| g.message_notifications.map(|v| v.raw())),
        muted: settings.and_then(|g| g.muted),
        mute_config: settings
            .and_then(|g| g.mute_config.as_ref())
            .map(|c| ChannelMuteConfig {
                selected_time_window: c.selected_time_window,
                end_time: c.end_time.clone(),
            }),
        suppress_everyone: settings.and_then(|g| g.suppress_everyone),
        suppress_roles: settings.and_then(|g| g.suppress_roles),
        mobile_push: settings.and_then(|g| g.mobile_push),
        channel_override_count: settings
            .map(|g| g.channel_overrides.len() as u64)
            .unwrap_or(0),
    }
}

/// One channel override, as the sidebar and the menus need it.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NotificationOverrideView {
    pub channel_id: u64,
    pub muted: bool,
    /// When a timed mute ends, in Unix milliseconds. `None` means until turned off.
    pub muted_until_ms: Option<i64>,
    pub message_notifications: Option<u64>,
    /// Picked for the channel list, which matters while the guild lists only picked channels.
    pub opted_in: bool,
}

/// Every stored notification choice of one guild; guild 0 is direct and group messages.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct NotificationScopeView {
    pub guild_id: u64,
    pub muted: bool,
    pub muted_until_ms: Option<i64>,
    pub message_notifications: Option<u64>,
    pub suppress_everyone: bool,
    pub suppress_roles: bool,
    pub mobile_push: Option<bool>,
    /// The account lists only the channels it opted in to.
    pub opt_in_channels: bool,
    pub hide_muted_channels: bool,
    pub channels: Vec<NotificationOverrideView>,
}

fn mute_end_ms(config: Option<&pc_account::ChannelMuteConfig>) -> Option<i64> {
    let end = config?.end_time.as_deref()?;
    let end = time::OffsetDateTime::parse(end, &time::format_description::well_known::Rfc3339);
    i64::try_from(end.ok()?.unix_timestamp_nanos() / 1_000_000).ok()
}

fn project_notification_scopes(
    snapshot: &pc_account::AccountSnapshot,
) -> Vec<NotificationScopeView> {
    snapshot
        .guild_notifications
        .iter()
        .filter_map(|(guild, settings)| {
            Some(NotificationScopeView {
                guild_id: guild.parse().ok()?,
                muted: settings.muted == Some(true),
                muted_until_ms: mute_end_ms(settings.mute_config.as_ref()),
                message_notifications: settings.message_notifications.map(|v| v.raw()),
                suppress_everyone: settings.suppress_everyone == Some(true),
                suppress_roles: settings.suppress_roles == Some(true),
                mobile_push: settings.mobile_push,
                opt_in_channels: settings.opt_in_channels == Some(true),
                hide_muted_channels: settings.hide_muted_channels == Some(true),
                channels: settings
                    .channel_overrides
                    .iter()
                    .filter_map(|(channel, c)| {
                        Some(NotificationOverrideView {
                            channel_id: channel.parse().ok()?,
                            muted: c.muted == Some(true),
                            muted_until_ms: mute_end_ms(c.mute_config.as_ref()),
                            message_notifications: c.message_notifications.map(|v| v.raw()),
                            opted_in: c.opted_in,
                        })
                    })
                    .collect(),
            })
        })
        .collect()
}

/// The signed-in account's server-wide permission bits in one guild.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildPermissionsView {
    pub guild_id: u64,
    pub bits: u64,
}

/// The guild id a settings response reports, as a number.
fn settings_guild_id(value: &serde_json::Value) -> Option<u64> {
    value.get("guild_id").and_then(|v| {
        v.as_str()
            .and_then(|s| s.parse::<u64>().ok())
            .or_else(|| v.as_u64())
    })
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Server-wide permissions, so a menu can offer only what Discord would accept.
    pub fn guild_permissions(&self) -> Vec<GuildPermissionsView> {
        self.account
            .current_user_guild_permissions()
            .into_iter()
            .filter_map(|(guild, bits)| {
                Some(GuildPermissionsView {
                    guild_id: guild.parse().ok()?,
                    bits,
                })
            })
            .collect()
    }

    /// The notification choices the gateway has projected, without a request.
    pub fn notification_scopes(&self) -> Vec<NotificationScopeView> {
        self.account.with_snapshot(project_notification_scopes)
    }

    /// Read one guild's notification settings from the server and fold them into the
    /// account, so the sheet always opens on fresh values.
    pub async fn read_guild_notifications(
        &self,
        guild: u64,
    ) -> Result<GuildNotificationSettingsView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let value = rest
                .read_guild_notifications(guild)
                .await
                .map_err(|error| rest_error(error, &changes))?;
            if settings_guild_id(&value) != Some(guild) {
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
            Ok(account.with_snapshot(|s| project_guild_notifications(s, guild)))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Modify only the supplied guild-wide notification fields.
    #[allow(clippy::too_many_arguments)]
    pub async fn update_guild_notifications(
        &self,
        guild: u64,
        message_notifications: Option<u64>,
        muted: Option<bool>,
        mute_config: Option<ChannelMuteConfig>,
        clear_mute_config: bool,
        suppress_everyone: Option<bool>,
        suppress_roles: Option<bool>,
        mobile_push: Option<bool>,
    ) -> Result<GuildNotificationSettingsView, CoreError> {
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
                .update_guild_notifications(
                    guild,
                    pc_http::guild_notifications::GuildNotificationPatch {
                        message_notifications: message_notifications
                            .map(pc_account::NotificationLevel::from_raw),
                        muted,
                        mute_config: mute_config.map(channel_mute_config),
                        clear_mute_config,
                        suppress_everyone,
                        suppress_roles,
                        mobile_push,
                    },
                )
                .await
                .map_err(|error| rest_error(error, &changes))?;
            if settings_guild_id(&value) != Some(guild) {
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
            Ok(account.with_snapshot(|s| project_guild_notifications(s, guild)))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    struct SettingsHttp {
        requests: Mutex<Vec<HttpRequest>>,
        guild_id: &'static str,
    }

    #[async_trait::async_trait]
    impl HttpTransport for SettingsHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = serde_json::json!({
                "guild_id": self.guild_id,
                "message_notifications": 1,
                "muted": true,
                "mute_config": {"selected_time_window": 3600, "end_time": "2024-05-01T12:00:00+00:00"},
                "suppress_everyone": true,
                "suppress_roles": false,
                "mobile_push": false,
                "channel_overrides": [{"channel_id": "9", "muted": true}, {"channel_id": "10"}]
            });
            self.requests.lock().unwrap().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&value).unwrap(),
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
            unreachable!("offline settings fixture must not connect")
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
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
    }

    #[tokio::test]
    async fn guild_notifications_round_trip_through_the_account() {
        let http = Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
            guild_id: "5",
        });
        let client = client_with(http.clone());
        let read = client.read_guild_notifications(5).await.unwrap();
        assert!(read.known);
        assert_eq!(read.message_notifications, Some(1));
        assert_eq!(read.muted, Some(true));
        assert_eq!(
            read.mute_config,
            Some(ChannelMuteConfig {
                selected_time_window: 3600,
                end_time: Some("2024-05-01T12:00:00+00:00".into()),
            })
        );
        assert_eq!(read.suppress_everyone, Some(true));
        assert_eq!(read.suppress_roles, Some(false));
        assert_eq!(read.mobile_push, Some(false));
        assert_eq!(read.channel_override_count, 2);

        let written = client
            .update_guild_notifications(
                5,
                Some(2),
                Some(false),
                None,
                false,
                Some(false),
                Some(true),
                Some(true),
            )
            .await
            .unwrap();
        // The fixture answers with the same body, so the projection is unchanged.
        assert_eq!(written.message_notifications, Some(1));

        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(requests[0].method, "GET");
        assert!(requests[0].url.ends_with("/users/@me/guilds/5/settings"));
        assert_eq!(requests[1].method, "PATCH");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "message_notifications": 2,
                "muted": false,
                "suppress_everyone": false,
                "suppress_roles": true,
                "mobile_push": true
            })
        );
    }

    #[tokio::test]
    async fn a_mismatched_or_invalid_guild_settings_response_is_rejected() {
        let http = Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
            guild_id: "6",
        });
        let client = client_with(http.clone());
        assert!(matches!(
            client.read_guild_notifications(5).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client
                .update_guild_notifications(5, None, None, None, false, None, None, None)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        // A level above 3 is rejected before any transport call.
        assert!(matches!(
            client
                .update_guild_notifications(5, Some(4), None, None, false, None, None, None)
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        // Only the read reached the transport: the empty patch and the out-of-range level
        // were both refused locally.
        assert_eq!(http.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn clearing_the_window_sends_an_explicit_null() {
        let http = Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
            guild_id: "5",
        });
        let client = client_with(http.clone());
        client
            .update_guild_notifications(5, None, Some(false), None, true, None, None, None)
            .await
            .unwrap();
        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"muted": false, "mute_config": null})
        );
    }

    #[tokio::test]
    async fn a_window_and_a_clear_at_once_are_rejected_before_the_transport() {
        let http = Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
            guild_id: "5",
        });
        let client = client_with(http.clone());
        assert!(matches!(
            client
                .update_guild_notifications(
                    5,
                    None,
                    None,
                    Some(ChannelMuteConfig {
                        selected_time_window: 60,
                        end_time: None,
                    }),
                    true,
                    None,
                    None,
                    None,
                )
                .await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
