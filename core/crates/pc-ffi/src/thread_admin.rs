//! Standalone thread creation and explicit lock operations.
use crate::*;

fn action_error(
    error: pc_http::thread_actions::ThreadActionError,
    hub: &pc_store::ChangeHub,
) -> CoreError {
    match error {
        pc_http::thread_actions::ThreadActionError::Http(error) => rest_error(error, hub),
        _ => invalid(),
    }
}
fn invalid() -> CoreError {
    CoreError::InvalidState {
        message: "Invalid thread context or request; refresh before trying again".into(),
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    pub async fn create_standalone_thread(
        &self,
        guild: u64,
        parent: u64,
        name: String,
        private: bool,
        invitable: bool,
    ) -> Result<AccountChannel, CoreError> {
        if guild == 0
            || parent == 0
            || name.trim().is_empty()
            || !(1..=100).contains(&name.chars().count())
        {
            return Err(invalid());
        }
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            let context = rest
                .thread_context(parent)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if context.guild_id.map(|v| v.0) != Some(guild) || context.kind != 0 {
                return Err(invalid());
            }
            let kind = if private {
                pc_http::thread_actions::NewThreadKind::Private { invitable }
            } else {
                pc_http::thread_actions::NewThreadKind::Public
            };
            let thread = rest
                .create_thread(parent, kind, &name, None, None)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if thread.id.0 == 0
                || thread.parent_id.map(|v| v.0) != Some(parent)
                || thread.guild_id.is_some_and(|v| v.0 != guild)
                || u8::from(thread.kind) != if private { 12 } else { 11 }
            {
                return Err(invalid());
            }
            Ok(thread.into())
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    pub async fn set_thread_locked(
        &self,
        guild: u64,
        parent: u64,
        thread: u64,
        locked: bool,
    ) -> Result<(), CoreError> {
        if guild == 0 || parent == 0 || thread == 0 {
            return Err(invalid());
        }
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            let context = rest
                .thread_context(thread)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if context.guild_id.map(|v| v.0) != Some(guild)
                || context.parent_id.map(|v| v.0) != Some(parent)
                || ![10, 11, 12].contains(&context.kind)
            {
                return Err(invalid());
            }
            let result = rest
                .lock_thread(thread, locked)
                .await
                .map_err(|e| action_error(e, &hub))?;
            if result.id.0 != thread
                || result.parent_id.map(|v| v.0) != Some(parent)
                || result.guild_id.is_some_and(|v| v.0 != guild)
                || u8::from(result.kind) != context.kind
            {
                return Err(invalid());
            }
            Ok(())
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
            let value = if request.method == "GET" && request.url.ends_with("/channels/1") {
                serde_json::json!({"id":"1","guild_id":"2","type":0})
            } else if request.method == "POST" {
                assert!(request.url.ends_with("/channels/1/threads"));
                let body: serde_json::Value =
                    serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
                assert_eq!(body["name"], "Discussion");
                serde_json::json!({"id":"3","guild_id":"2","parent_id":"1","type":body["type"],"name":"Discussion","thread_metadata":{"archived":false}})
            } else {
                if request.method == "PATCH" {
                    let body: serde_json::Value =
                        serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
                    assert!(body["locked"].is_boolean());
                    assert_eq!(body.as_object().unwrap().len(), 1);
                }
                serde_json::json!({"id":"3","guild_id":"2","parent_id":"1","type":12,"name":"Discussion"})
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
            unreachable!("offline thread fixture")
        }
    }
    #[tokio::test]
    async fn creation_and_lock_bridge_validate_context_and_return_confirmed_kind() {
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
        assert!(
            client
                .create_standalone_thread(9, 1, "Discussion".into(), false, false)
                .await
                .is_err()
        );
        for private in [false, true] {
            let thread = client
                .create_standalone_thread(2, 1, "Discussion".into(), private, true)
                .await
                .unwrap();
            assert_eq!(thread.kind, if private { 12 } else { 11 });
        }
        assert!(client.set_thread_locked(9, 1, 3, true).await.is_err());
        assert!(client.set_thread_locked(2, 9, 3, true).await.is_err());
        client.set_thread_locked(2, 1, 3, true).await.unwrap();
        client.set_thread_locked(2, 1, 3, false).await.unwrap();
        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.iter().filter(|r| r.method == "POST").count(), 2);
        assert_eq!(requests.iter().filter(|r| r.method == "PATCH").count(), 2);
    }
}
