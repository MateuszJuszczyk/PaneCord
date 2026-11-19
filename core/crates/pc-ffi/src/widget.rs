use crate::*;

fn widget_error(error: pc_http::widget::WidgetError, hub: &pc_store::ChangeHub) -> CoreError {
    match error {
        pc_http::widget::WidgetError::Http(error) => rest_error(error, hub),
        _ => CoreError::InvalidState {
            message: "Invalid widget request".into(),
        },
    }
}

/// The widget settings a guild can change.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct GuildWidgetSettingsView {
    pub enabled: bool,
    /// The invite channel the public widget points at, or nil when none is set.
    pub channel_id: Option<u64>,
}

/// One channel the public widget advertises.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WidgetChannelView {
    pub id: u64,
    pub name: String,
    pub position: i64,
}

/// One member the public widget advertises. The payload carries no id, only a name.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WidgetMemberView {
    pub username: String,
    pub status: Option<String>,
    pub avatar_url: Option<String>,
}

/// The anonymous payload served by the public widget endpoint.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct GuildWidgetView {
    pub name: String,
    pub instant_invite: Option<String>,
    pub presence_count: u64,
    pub channels: Vec<WidgetChannelView>,
    pub members: Vec<WidgetMemberView>,
}

fn project_widget_settings(value: pc_http::widget::GuildWidgetSettings) -> GuildWidgetSettingsView {
    GuildWidgetSettingsView {
        enabled: value.enabled,
        channel_id: value.channel_id.map(|id| id.0),
    }
}

fn project_widget(value: pc_http::widget::GuildWidget) -> GuildWidgetView {
    GuildWidgetView {
        name: value.name,
        instant_invite: value.instant_invite,
        presence_count: value.presence_count,
        channels: value
            .channels
            .into_iter()
            .map(|channel| WidgetChannelView {
                id: channel.id.0,
                name: channel.name,
                position: channel.position,
            })
            .collect(),
        members: value
            .members
            .into_iter()
            .map(|member| WidgetMemberView {
                username: member.username,
                status: member.status,
                avatar_url: member.avatar_url,
            })
            .collect(),
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// The guild's widget settings. Requires `MANAGE_GUILD`.
    pub async fn guild_widget_settings(
        &self,
        guild: u64,
    ) -> Result<GuildWidgetSettingsView, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.guild_widget_settings(guild)
                .await
                .map(project_widget_settings)
                .map_err(|e| widget_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Enables or disables the widget and picks its invite channel.
    pub async fn modify_guild_widget(
        &self,
        guild: u64,
        enabled: bool,
        channel: Option<u64>,
    ) -> Result<GuildWidgetSettingsView, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.modify_guild_widget(guild, enabled, channel)
                .await
                .map(project_widget_settings)
                .map_err(|e| widget_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// The anonymous widget payload, which is what an embedded widget shows.
    pub async fn guild_widget(&self, guild: u64) -> Result<GuildWidgetView, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.guild_widget(guild)
                .await
                .map(project_widget)
                .map_err(|e| widget_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    struct Ws;

    #[async_trait::async_trait]
    impl WsTransport for Ws {
        async fn connect(
            &self,
            _: String,
            _: Vec<HttpHeader>,
            _: u32,
        ) -> Result<Arc<WsConnectionHandle>, TransportError> {
            unreachable!("offline widget fixture must not connect")
        }
    }

    fn client_with_http(http: Arc<dyn HttpTransport>, ws: Arc<dyn WsTransport>) -> Arc<PaneClient> {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http,
            ws,
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
    }

    struct WidgetHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for WidgetHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = if request.url.ends_with("/widget.json") {
                serde_json::json!({
                    "name": "PaneCord",
                    "instant_invite": "abc",
                    "presence_count": 3,
                    "channels": [{"id": "5", "name": "general", "position": 0}],
                    "members": [{"id": "0", "username": "jordan", "status": "online"}]
                })
            } else if request.method == "PATCH" {
                serde_json::json!({"enabled": true, "channel_id": "5"})
            } else {
                serde_json::json!({"enabled": false, "channel_id": null})
            };
            self.requests.lock().unwrap().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&value).unwrap(),
            })
        }
    }

    #[tokio::test]
    async fn widget_calls_project_settings_and_the_public_payload() {
        let http = Arc::new(WidgetHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        assert_eq!(
            client.guild_widget_settings(9).await.unwrap(),
            GuildWidgetSettingsView {
                enabled: false,
                channel_id: None
            }
        );
        assert_eq!(
            client.modify_guild_widget(9, true, Some(5)).await.unwrap(),
            GuildWidgetSettingsView {
                enabled: true,
                channel_id: Some(5)
            }
        );
        let widget = client.guild_widget(9).await.unwrap();
        assert_eq!(widget.name, "PaneCord");
        assert_eq!(widget.instant_invite.as_deref(), Some("abc"));
        assert_eq!(widget.presence_count, 3);
        assert_eq!(widget.channels.len(), 1);
        assert_eq!(widget.channels[0].id, 5);
        assert_eq!(widget.members.len(), 1);
        assert_eq!(widget.members[0].username, "jordan");
        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert_eq!(requests[0].method, "GET");
        assert!(requests[0].url.ends_with("/guilds/9/widget"));
        assert_eq!(requests[1].method, "PATCH");
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[1].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"enabled": true, "channel_id": "5"})
        );
        assert!(requests[2].url.ends_with("/guilds/9/widget.json"));
    }

    #[tokio::test]
    async fn a_zero_guild_is_rejected_before_transport() {
        let http = Arc::new(WidgetHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        assert!(matches!(
            client.guild_widget_settings(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.guild_widget(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
