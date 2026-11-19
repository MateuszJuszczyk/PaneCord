use crate::*;

fn interaction_error(
    error: pc_http::interactions::InteractionError,
    hub: &pc_store::ChangeHub,
) -> CoreError {
    match error {
        pc_http::interactions::InteractionError::Http(error) => rest_error(error, hub),
        _ => CoreError::InvalidState {
            message: "Invalid interaction request".into(),
        },
    }
}

/// The component kinds a press can come from.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum ComponentKind {
    Button,
    StringSelect,
    UserSelect,
    RoleSelect,
    MentionableSelect,
    ChannelSelect,
}

impl From<ComponentKind> for pc_http::interactions::ComponentKind {
    fn from(value: ComponentKind) -> Self {
        match value {
            ComponentKind::Button => Self::Button,
            ComponentKind::StringSelect => Self::StringSelect,
            ComponentKind::UserSelect => Self::UserSelect,
            ComponentKind::RoleSelect => Self::RoleSelect,
            ComponentKind::MentionableSelect => Self::MentionableSelect,
            ComponentKind::ChannelSelect => Self::ChannelSelect,
        }
    }
}

/// One filled-in text input of a modal submit.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ModalInputView {
    pub custom_id: String,
    pub value: String,
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Press one button or pick one select option on a message. A button sends no values;
    /// a select sends the values the user picked. The callback body comes back as compact
    /// JSON, the same shape `invoke_application_command` returns.
    #[allow(clippy::too_many_arguments)]
    pub async fn message_component_interaction(
        &self,
        application: u64,
        guild: Option<u64>,
        channel: u64,
        message: u64,
        custom_id: String,
        kind: ComponentKind,
        values: Vec<String>,
    ) -> Result<String, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.message_component_interaction(
                application,
                guild,
                channel,
                message,
                &custom_id,
                kind.into(),
                values,
            )
            .await
            .map(|body| body.to_string())
            .map_err(|e| interaction_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Submit one filled-in modal. Each input becomes its own action row, which is the
    /// shape Discord's modal submit expects.
    pub async fn submit_modal(
        &self,
        application: u64,
        guild: Option<u64>,
        channel: u64,
        custom_id: String,
        inputs: Vec<ModalInputView>,
    ) -> Result<String, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            let inputs = inputs
                .into_iter()
                .map(|input| pc_http::interactions::ModalInput {
                    custom_id: input.custom_id,
                    value: input.value,
                })
                .collect();
            rest.submit_modal(application, guild, channel, &custom_id, inputs)
                .await
                .map(|body| body.to_string())
                .map_err(|e| interaction_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    struct InteractionHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for InteractionHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests.lock().unwrap().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&serde_json::json!({
                    "type": 4,
                    "data": {"content": "done", "flags": 64}
                }))
                .unwrap(),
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
            unreachable!("offline interaction fixture must not connect")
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
    async fn component_and_modal_calls_reach_the_interactions_route() {
        let http = Arc::new(InteractionHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with(http.clone());
        let body = client
            .message_component_interaction(
                5,
                Some(9),
                10,
                11,
                "vote:yes".into(),
                ComponentKind::Button,
                vec![],
            )
            .await
            .unwrap();
        assert!(body.contains("\"content\":\"done\""));
        let body = client
            .submit_modal(
                5,
                None,
                10,
                "report".into(),
                vec![ModalInputView {
                    custom_id: "reason".into(),
                    value: "spam".into(),
                }],
            )
            .await
            .unwrap();
        assert!(body.contains("\"content\":\"done\""));

        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        for request in requests.iter() {
            assert_eq!(request.method, "POST");
            assert!(request.url.ends_with("/interactions"));
        }
        let press: serde_json::Value =
            serde_json::from_slice(requests[0].body.as_ref().unwrap()).unwrap();
        assert_eq!(press["type"], serde_json::json!(3));
        assert_eq!(press["data"]["component_type"], serde_json::json!(2));
        assert_eq!(press["data"]["custom_id"], serde_json::json!("vote:yes"));
        assert_eq!(press["message_id"], serde_json::json!("11"));
        let modal: serde_json::Value =
            serde_json::from_slice(requests[1].body.as_ref().unwrap()).unwrap();
        assert_eq!(modal["type"], serde_json::json!(5));
        assert_eq!(modal["data"]["custom_id"], serde_json::json!("report"));
        assert_eq!(
            modal["data"]["components"],
            serde_json::json!([{
                "type": 1,
                "components": [{"type": 4, "custom_id": "reason", "value": "spam"}]
            }])
        );
        assert!(modal.get("guild_id").is_none());
    }

    #[tokio::test]
    async fn invalid_interaction_input_is_rejected_before_transport() {
        let http = Arc::new(InteractionHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with(http.clone());
        assert!(
            client
                .message_component_interaction(
                    5,
                    None,
                    10,
                    0,
                    "a".into(),
                    ComponentKind::Button,
                    vec![]
                )
                .await
                .is_err()
        );
        assert!(
            client
                .submit_modal(5, None, 10, "m".into(), vec![])
                .await
                .is_err()
        );
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
