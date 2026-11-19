use crate::*;

fn prune_error(error: pc_http::prune::PruneError, hub: &pc_store::ChangeHub) -> CoreError {
    match error {
        pc_http::prune::PruneError::Http(error) => rest_error(error, hub),
        _ => CoreError::InvalidState {
            message: "Invalid prune request".into(),
        },
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// How many members a prune would remove, without removing anyone.
    pub async fn prune_count(
        &self,
        guild: u64,
        days: u16,
        roles: Vec<u64>,
    ) -> Result<u64, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.prune_count(guild, days, &roles)
                .await
                .map_err(|e| prune_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Removes the inactive members. Returns the removed count when Discord computed it.
    pub async fn begin_prune(
        &self,
        guild: u64,
        days: u16,
        compute_count: bool,
        roles: Vec<u64>,
    ) -> Result<Option<u64>, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.begin_prune(guild, days, compute_count, &roles)
                .await
                .map_err(|e| prune_error(e, &hub))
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
                serde_json::json!({"pruned":4})
            } else {
                let body: serde_json::Value =
                    serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
                assert_eq!(body["days"], 7);
                assert_eq!(body["compute_prune_count"], true);
                assert_eq!(body["include_roles"], serde_json::json!(["9"]));
                serde_json::json!({"pruned":2})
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
            unreachable!("offline prune fixture must not connect")
        }
    }
    fn client() -> (Arc<PaneClient>, Arc<Http>) {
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
        (client, http)
    }
    #[tokio::test]
    async fn counts_and_prunes_through_the_bridge() {
        let (client, http) = client();
        assert_eq!(client.prune_count(5, 7, vec![]).await.unwrap(), 4);
        assert_eq!(
            client.begin_prune(5, 7, true, vec![9]).await.unwrap(),
            Some(2)
        );
        assert_eq!(http.requests.lock().unwrap().len(), 2);
    }
    #[tokio::test]
    async fn rejects_out_of_range_input_before_the_transport() {
        let (client, http) = client();
        assert!(client.prune_count(5, 0, vec![]).await.is_err());
        assert!(client.begin_prune(5, 31, true, vec![]).await.is_err());
        assert!(client.begin_prune(0, 7, true, vec![]).await.is_err());
        assert!(client.begin_prune(5, 7, true, vec![0]).await.is_err());
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
