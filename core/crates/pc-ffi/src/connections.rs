use crate::*;

/// One connected account. `kind` is Discord's `type`; `id` is the account id on that
/// service, not a snowflake, so both stay strings.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ConnectionView {
    pub id: String,
    pub name: String,
    pub kind: String,
    pub revoked: Option<bool>,
    pub verified: Option<bool>,
    pub friend_sync: Option<bool>,
    pub show_activity: Option<bool>,
    pub two_way_link: Option<bool>,
    /// 0 is shown to everyone, 1 is hidden.
    pub visibility: Option<u64>,
}

fn project_connection(value: pc_http::connections::Connection) -> ConnectionView {
    ConnectionView {
        id: value.id,
        name: value.name,
        kind: value.kind,
        revoked: value.revoked,
        verified: value.verified,
        friend_sync: value.friend_sync,
        show_activity: value.show_activity,
        two_way_link: value.two_way_link,
        visibility: value.visibility,
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// The account's connected accounts.
    pub async fn user_connections(&self) -> Result<Vec<ConnectionView>, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.user_connections()
                .await
                .map(|list| list.into_iter().map(project_connection).collect())
                .map_err(|e| rest_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// The session-only Spotify bearer for a linked Spotify connection, used by the app's
    /// own playback polling. It is returned to the caller only and never stored.
    pub async fn spotify_access_token(&self, connection_id: String) -> Result<String, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.spotify_access_token(&connection_id)
                .await
                .map_err(|e| rest_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// The browser authorization address for a new connection of this type. The provider
    /// flow finishes on a `discord.com` callback page in the browser; the caller opens
    /// this URL there and refreshes the connection list when the user returns.
    pub async fn connection_authorize_url(&self, kind: String) -> Result<String, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.connection_authorize_url(&kind)
                .await
                .map_err(|e| rest_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Removes one connected account. Discord answers 204 with no body.
    pub async fn delete_user_connection(&self, kind: String, id: String) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.delete_user_connection(&kind, &id)
                .await
                .map_err(|e| rest_error(e, &hub))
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
            unreachable!("offline connections fixture must not connect")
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

    struct ConnectionsHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for ConnectionsHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = if request.method == "DELETE" {
                serde_json::json!(null)
            } else {
                serde_json::json!([{
                    "id": "abc-1",
                    "name": "someone",
                    "type": "github",
                    "revoked": false,
                    "verified": true,
                    "friend_sync": true,
                    "show_activity": false,
                    "two_way_link": true,
                    "visibility": 1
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

    #[tokio::test]
    async fn connections_project_every_field_and_delete_by_type_and_id() {
        let http = Arc::new(ConnectionsHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        assert_eq!(
            client.user_connections().await.unwrap(),
            vec![ConnectionView {
                id: "abc-1".into(),
                name: "someone".into(),
                kind: "github".into(),
                revoked: Some(false),
                verified: Some(true),
                friend_sync: Some(true),
                show_activity: Some(false),
                two_way_link: Some(true),
                visibility: Some(1),
            }]
        );
        client
            .delete_user_connection("github".into(), "abc-1".into())
            .await
            .unwrap();
        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/users/@me/connections"
        );
        assert_eq!(
            requests[1].url,
            "https://discord.com/api/v9/users/@me/connections/github/abc-1"
        );
        assert_eq!(requests[1].method, "DELETE");
    }

    struct TokenHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for TokenHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock().unwrap().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&serde_json::json!({
                    "access_token": "synthetic-spotify-token"
                }))
                .unwrap(),
            })
        }
    }

    #[tokio::test]
    async fn a_spotify_token_is_read_from_the_connection_route() {
        let http = Arc::new(TokenHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        assert_eq!(
            client
                .spotify_access_token("synthetic_123".into())
                .await
                .unwrap(),
            "synthetic-spotify-token"
        );
        {
            let requests = http.requests.lock().unwrap();
            assert_eq!(
                requests[0].url,
                "https://discord.com/api/v9/users/@me/connections/spotify/synthetic_123/access-token"
            );
            assert_eq!(requests[0].method, "GET");
        }
        assert!(
            client
                .spotify_access_token("../other".into())
                .await
                .is_err()
        );
        assert_eq!(http.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn an_unknown_type_is_rejected_before_the_transport() {
        let http = Arc::new(ConnectionsHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        assert!(
            client
                .delete_user_connection("notaservice".into(), "abc".into())
                .await
                .is_err()
        );
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
