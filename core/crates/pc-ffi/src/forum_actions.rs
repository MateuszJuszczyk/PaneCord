use crate::*;
#[derive(Clone, uniffi::Record)]
pub struct ForumTagView {
    pub id: u64,
    pub name: String,
    pub moderated: bool,
}
#[derive(Clone, uniffi::Record)]
pub struct ForumDetailsView {
    pub channel: u64,
    pub guild: u64,
    pub require_tag: bool,
    pub tags: Vec<ForumTagView>,
}
fn action_error(
    error: pc_http::thread_actions::ThreadActionError,
    hub: &pc_store::ChangeHub,
) -> CoreError {
    match error {
        pc_http::thread_actions::ThreadActionError::Http(error) => rest_error(error, hub),
        _ => CoreError::InvalidState {
            message: "Invalid forum request".into(),
        },
    }
}
#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    pub async fn forum_details(
        &self,
        guild: u64,
        channel: u64,
    ) -> Result<ForumDetailsView, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            let d = rest
                .forum_details(channel)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if d.guild_id.0 != guild {
                return Err(CoreError::InvalidState {
                    message: "Forum guild mismatch".into(),
                });
            }
            Ok(ForumDetailsView {
                channel,
                guild,
                require_tag: d.flags & 16 != 0,
                tags: d
                    .available_tags
                    .into_iter()
                    .map(|t| ForumTagView {
                        id: t.id.0,
                        name: t.name,
                        moderated: t.moderated,
                    })
                    .collect(),
            })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
    pub async fn create_forum_post(
        &self,
        guild: u64,
        channel: u64,
        name: String,
        content: String,
        tags: Vec<u64>,
    ) -> Result<AccountChannel, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            let d = rest
                .forum_details(channel)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if d.guild_id.0 != guild
                || (d.flags & 16 != 0 && tags.is_empty())
                || tags.iter().any(|id| {
                    !d.available_tags
                        .iter()
                        .any(|t| t.id.0 == *id && !t.moderated)
                })
            {
                return Err(CoreError::InvalidState {
                    message: "Forum tags or guild are invalid".into(),
                });
            }
            let post = rest
                .create_forum_post(channel, &name, &content, &tags)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if post.id.0 == 0
                || post.parent_id.map(|p| p.0) != Some(channel)
                || post.guild_id.is_some_and(|g| g.0 != guild)
                || u8::from(post.kind) != 11
            {
                return Err(CoreError::InvalidState {
                    message: "Invalid forum post response; refresh before trying again".into(),
                });
            }
            Ok(post.into())
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    struct Http {
        requests: Mutex<Vec<HttpRequest>>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for Http {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = if request.method == "GET" {
                serde_json::json!({"id":"1","guild_id":"2","type":15,"flags":16,"available_tags":[{"id":"7","name":"Help","moderated":false},{"id":"8","name":"Staff","moderated":true}]})
            } else {
                assert_eq!(request.method, "POST");
                assert!(request.url.ends_with("/channels/1/threads"));
                let body: serde_json::Value =
                    serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
                assert_eq!(body["message"]["content"], "First message");
                assert_eq!(
                    body["message"]["allowed_mentions"],
                    serde_json::json!({"parse":[]})
                );
                assert_eq!(body["applied_tags"], serde_json::json!(["7"]));
                serde_json::json!({"id":"3","guild_id":"2","parent_id":"1","type":11,"name":"Topic","thread_metadata":{"archived":false}})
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
            unreachable!("offline forum fixture must not connect")
        }
    }
    #[tokio::test]
    async fn bridge_validates_metadata_before_one_post_and_returns_server_thread() {
        let http = Arc::new(Http {
            requests: Mutex::new(vec![]),
        });
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http.clone(),
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        let details = client.forum_details(2, 1).await.unwrap();
        assert!(details.require_tag);
        assert!(details.tags[1].moderated);
        for (guild, tags) in [(9, vec![7]), (2, vec![]), (2, vec![8]), (2, vec![99])] {
            assert!(
                client
                    .create_forum_post(guild, 1, "Topic".into(), "First message".into(), tags)
                    .await
                    .is_err()
            );
        }
        let result = client
            .create_forum_post(2, 1, "Topic".into(), "First message".into(), vec![7])
            .await
            .unwrap();
        assert_eq!(result.id, 3);
        assert_eq!(result.thread_archived, Some(false));
        assert_eq!(
            http.requests
                .lock()
                .unwrap()
                .iter()
                .filter(|r| r.method == "POST")
                .count(),
            1
        );
    }
}
