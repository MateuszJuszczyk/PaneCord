use crate::*;
use pc_model::locks::LockRecover;

/// One voice region. `id` is the token Discord puts in `rtc_region`; `name` is the label the
/// client shows.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct VoiceRegionView {
    pub id: String,
    pub name: String,
    pub optimal: bool,
    pub deprecated: bool,
    pub custom: bool,
    pub primary: bool,
}

fn project_region(value: pc_http::voice_regions::VoiceRegion) -> VoiceRegionView {
    VoiceRegionView {
        id: value.id,
        name: value.name,
        optimal: value.optimal,
        deprecated: value.deprecated,
        custom: value.custom,
        primary: value.primary,
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Every voice region Discord offers.
    pub async fn voice_regions(&self) -> Result<Vec<VoiceRegionView>, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.voice_regions()
                .await
                .map(|list| list.into_iter().map(project_region).collect())
                .map_err(|e| rest_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// The regions a guild may pick from.
    pub async fn guild_voice_regions(&self, guild: u64) -> Result<Vec<VoiceRegionView>, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.guild_voice_regions(guild)
                .await
                .map(|list| list.into_iter().map(project_region).collect())
                .map_err(|e| rest_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Sets a channel's RTP region. `None` clears it, which lets Discord pick the closest
    /// region for each call.
    pub async fn set_channel_region(
        &self,
        channel: u64,
        region: Option<String>,
    ) -> Result<AccountChannel, CoreError> {
        let epoch = self.navigation.snapshot().epoch;
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let updated = rt()
            .spawn(async move {
                rest.set_channel_region(channel, region.as_deref())
                    .await
                    .map_err(|error| rest_error(error, &changes))
            })
            .await
            .map_err(|_| CoreError::Cancelled)??;
        let guild = updated.guild_id.map(|id| id.0);
        let _barrier = self.projection_barrier.lock_recover();
        let lifecycle = self.lifecycle.lock_recover();
        if lifecycle.closed || self.navigation.snapshot().epoch != epoch {
            return Err(CoreError::Cancelled);
        }
        if let Some(guild) = guild {
            let _ = self.account.apply_dispatch(
                "CHANNEL_UPDATE",
                serde_json::to_value(&updated).unwrap_or_default(),
            );
            self.hub.push(pc_store::Change::ChannelsChanged { guild });
        }
        Ok(updated.into())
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
            unreachable!("offline regions fixture must not connect")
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
        *client.rest.lock_recover() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
    }

    struct RegionsHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for RegionsHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = if request.method == "PATCH" {
                serde_json::json!({
                    "id": "5", "type": 2, "guild_id": "1", "name": "Voice",
                    "rtc_region": "us-east"
                })
            } else {
                serde_json::json!([
                    {"id": "us-east", "name": "US East", "optimal": true,
                     "deprecated": false, "custom": false, "primary": true},
                    {"id": "rotating", "name": "Rotating", "deprecated": true}
                ])
            };
            self.requests.lock_recover().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&value).unwrap(),
            })
        }
    }

    #[tokio::test]
    async fn regions_project_every_field() {
        let http = Arc::new(RegionsHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        assert_eq!(
            client.voice_regions().await.unwrap(),
            vec![
                VoiceRegionView {
                    id: "us-east".into(),
                    name: "US East".into(),
                    optimal: true,
                    deprecated: false,
                    custom: false,
                    primary: true,
                },
                VoiceRegionView {
                    id: "rotating".into(),
                    name: "Rotating".into(),
                    optimal: false,
                    deprecated: true,
                    custom: false,
                    primary: false,
                },
            ]
        );
        assert_eq!(client.guild_voice_regions(5).await.unwrap().len(), 2);
        let requests = http.requests.lock_recover();
        assert_eq!(requests[0].url, "https://discord.com/api/v9/voice/regions");
        assert_eq!(
            requests[1].url,
            "https://discord.com/api/v9/guilds/5/regions"
        );
    }

    #[tokio::test]
    async fn setting_a_region_patches_the_channel() {
        let http = Arc::new(RegionsHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        let channel = client
            .set_channel_region(5, Some("us-east".into()))
            .await
            .unwrap();
        assert_eq!(channel.id, 5);
        let requests = http.requests.lock_recover();
        assert_eq!(requests[0].method, "PATCH");
        assert_eq!(requests[0].url, "https://discord.com/api/v9/channels/5");
    }

    #[tokio::test]
    async fn an_unsafe_region_is_rejected_before_the_transport() {
        let http = Arc::new(RegionsHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        assert!(
            client
                .set_channel_region(5, Some("US East".into()))
                .await
                .is_err()
        );
        assert!(http.requests.lock_recover().is_empty());
    }
}
