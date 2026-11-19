use crate::*;

fn invite_error(error: pc_http::invites::InviteError, hub: &pc_store::ChangeHub) -> CoreError {
    match error {
        pc_http::invites::InviteError::Http(error) => rest_error(error, hub),
        _ => CoreError::InvalidState {
            message: "Invalid invite request".into(),
        },
    }
}

/// One invite as the management routes return it. `max_uses` of zero means unlimited and
/// `max_age` of zero means the invite never expires.
#[derive(Clone, uniffi::Record)]
pub struct ChannelInviteView {
    pub code: String,
    pub guild_id: Option<u64>,
    pub channel_id: u64,
    pub inviter: Option<AccountUser>,
    pub uses: u64,
    pub max_uses: u64,
    pub max_age: u64,
    pub temporary: bool,
    pub created_at: Option<String>,
    pub expires_at: Option<String>,
}

fn project_invite(value: pc_http::invites::ChannelInvite) -> ChannelInviteView {
    ChannelInviteView {
        code: value.code,
        guild_id: value.guild_id.map(|id| id.0),
        channel_id: value.channel_id.0,
        inviter: value.inviter.map(AccountUser::from),
        uses: value.uses,
        max_uses: value.max_uses,
        max_age: value.max_age,
        temporary: value.temporary,
        created_at: value.created_at,
        expires_at: value.expires_at,
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Create one invite for a channel. `max_age` is in seconds and `max_uses` is a
    /// count; zero means never expires and unlimited respectively.
    pub async fn create_channel_invite(
        &self,
        channel: u64,
        max_age: u32,
        max_uses: u32,
        temporary: bool,
        unique: bool,
    ) -> Result<ChannelInviteView, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.create_channel_invite(channel, max_age, max_uses, temporary, unique)
                .await
                .map(project_invite)
                .map_err(|e| invite_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Every invite that points at one channel.
    pub async fn channel_invites(&self, channel: u64) -> Result<Vec<ChannelInviteView>, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.channel_invites(channel)
                .await
                .map(|list| list.into_iter().map(project_invite).collect())
                .map_err(|e| invite_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Every invite in one guild.
    pub async fn guild_invites(&self, guild: u64) -> Result<Vec<ChannelInviteView>, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.guild_invites(guild)
                .await
                .map(|list| list.into_iter().map(project_invite).collect())
                .map_err(|e| invite_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Revoke one invite by its code.
    pub async fn delete_invite(&self, code: String) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.delete_invite(&code)
                .await
                .map_err(|e| invite_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    struct InviteHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for InviteHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = if request.method == "DELETE" {
                serde_json::json!(null)
            } else if request.method == "POST" {
                serde_json::json!({
                    "code": "abc123", "guild_id": "9", "channel_id": "5",
                    "inviter": {"id": "1", "username": "jordan"},
                    "uses": 0, "max_uses": 10, "max_age": 3600, "temporary": false
                })
            } else {
                serde_json::json!([{
                    "code": "abc123", "guild_id": "9", "channel_id": "5",
                    "uses": 2, "max_uses": 0, "max_age": 0, "temporary": true
                }])
            };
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
            unreachable!("offline invite fixture must not connect")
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
    async fn invite_calls_project_the_inviter_and_the_counts() {
        let http = Arc::new(InviteHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with(http.clone());
        let created = client
            .create_channel_invite(5, 3600, 10, false, true)
            .await
            .unwrap();
        assert_eq!(created.code, "abc123");
        assert_eq!(created.guild_id, Some(9));
        assert_eq!(created.channel_id, 5);
        assert_eq!(created.inviter.as_ref().map(|u| u.id), Some(1));
        assert_eq!(
            created.inviter.as_ref().map(|u| u.username.as_str()),
            Some("jordan")
        );
        assert_eq!(created.max_uses, 10);
        assert!(!created.temporary);

        let channel = client.channel_invites(5).await.unwrap();
        assert_eq!(channel.len(), 1);
        assert_eq!(channel[0].uses, 2);
        assert!(channel[0].temporary);
        assert!(channel[0].inviter.is_none());

        assert_eq!(client.guild_invites(9).await.unwrap().len(), 1);
        client.delete_invite("abc123".into()).await.unwrap();

        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 4);
        assert_eq!(requests[0].method, "POST");
        assert!(requests[0].url.ends_with("/channels/5/invites"));
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"max_age": 3600, "max_uses": 10, "temporary": false, "unique": true})
        );
        assert!(requests[1].url.ends_with("/channels/5/invites"));
        assert!(requests[2].url.ends_with("/guilds/9/invites"));
        assert_eq!(requests[3].method, "DELETE");
        assert!(requests[3].url.ends_with("/invites/abc123"));
    }

    #[tokio::test]
    async fn invalid_invite_input_is_rejected_before_transport() {
        let http = Arc::new(InviteHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with(http.clone());
        assert!(matches!(
            client.create_channel_invite(0, 0, 0, false, false).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.channel_invites(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.guild_invites(0).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(matches!(
            client.delete_invite("x".into()).await,
            Err(CoreError::InvalidState { .. })
        ));
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
