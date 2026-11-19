use crate::*;
use pc_http::screening::{
    MembershipScreening, ScreeningAnswer, ScreeningField, ScreeningFieldType, ScreeningSubmission,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ScreeningFieldKind {
    Terms,
    TextInput,
}

#[derive(Clone, uniffi::Record)]
pub struct ScreeningFieldView {
    pub kind: ScreeningFieldKind,
    pub label: String,
    pub required: bool,
    pub placeholder: Option<String>,
    pub choices: Vec<String>,
}

#[derive(Clone, uniffi::Record)]
pub struct MembershipScreeningView {
    pub version: u64,
    pub description: Option<String>,
    pub fields: Vec<ScreeningFieldView>,
}

/// One answer to the screening form. Discord keys the submission by the field's label.
#[derive(Clone, uniffi::Record)]
pub struct ScreeningAnswerView {
    pub label: String,
    pub value: String,
}

fn kind(kind: ScreeningFieldKind) -> ScreeningFieldType {
    match kind {
        ScreeningFieldKind::Terms => ScreeningFieldType::Terms,
        ScreeningFieldKind::TextInput => ScreeningFieldType::TextInput,
    }
}

fn project(screening: MembershipScreening) -> MembershipScreeningView {
    MembershipScreeningView {
        version: screening.version,
        description: screening.description,
        fields: screening
            .form_fields
            .into_iter()
            .map(|f| ScreeningFieldView {
                kind: match f.field_type {
                    ScreeningFieldType::Terms => ScreeningFieldKind::Terms,
                    ScreeningFieldType::TextInput => ScreeningFieldKind::TextInput,
                },
                label: f.label,
                required: f.required,
                placeholder: f.placeholder,
                choices: f.choices,
            })
            .collect(),
    }
}

fn screening_error(
    error: pc_http::screening::ScreeningError,
    hub: &pc_store::ChangeHub,
) -> CoreError {
    match error {
        pc_http::screening::ScreeningError::Http(error) => rest_error(error, hub),
        _ => CoreError::InvalidState {
            message: "Invalid membership screening".into(),
        },
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    pub async fn membership_screening(
        &self,
        guild: u64,
    ) -> Result<MembershipScreeningView, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.membership_screening(guild)
                .await
                .map(project)
                .map_err(|e| screening_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Replaces the whole form; Discord has no partial update for this route.
    pub async fn modify_membership_screening(
        &self,
        guild: u64,
        description: Option<String>,
        fields: Vec<ScreeningFieldView>,
    ) -> Result<MembershipScreeningView, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            let screening = MembershipScreening {
                version: 0,
                description,
                form_fields: fields
                    .into_iter()
                    .map(|f| ScreeningField {
                        field_type: kind(f.kind),
                        label: f.label,
                        required: f.required,
                        placeholder: f.placeholder,
                        choices: f.choices,
                    })
                    .collect(),
            };
            rest.modify_membership_screening(guild, &screening)
                .await
                .map(project)
                .map_err(|e| screening_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }

    /// Submit this member's answers to the screening form. Discord answers `204`, so the
    /// caller learns only that the form was accepted.
    pub async fn submit_membership_screening(
        &self,
        guild: u64,
        version: u64,
        answers: Vec<ScreeningAnswerView>,
    ) -> Result<(), CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            let submission = ScreeningSubmission {
                version,
                answers: answers
                    .into_iter()
                    .map(|a| ScreeningAnswer {
                        label: a.label,
                        value: a.value,
                    })
                    .collect(),
            };
            rest.submit_membership_screening(guild, &submission)
                .await
                .map_err(|e| screening_error(e, &hub))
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
                serde_json::json!({"version":2,"description":"Read this","form_fields":[{"field_type":"TERMS","label":"I agree","required":true},{"field_type":"TEXT_INPUT","label":"Why?","required":false,"placeholder":"Short","choices":["a"]}]})
            } else if request.url.ends_with("/requests/@me") {
                // The submission route answers 204 with no body.
                self.requests.lock().unwrap().push(request);
                return Ok(HttpResponse {
                    status: 204,
                    headers: vec![],
                    body: vec![],
                });
            } else {
                let body: serde_json::Value =
                    serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
                assert_eq!(body["description"], "Updated");
                assert_eq!(body["form_fields"][0]["field_type"], "TERMS");
                serde_json::json!({"version":3,"description":"Updated","form_fields":[{"field_type":"TERMS","label":"I agree","required":true}]})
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
            unreachable!("offline screening fixture must not connect")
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
    async fn reads_and_replaces_the_form_through_the_bridge() {
        let (client, http) = client();
        let read = client.membership_screening(5).await.unwrap();
        assert_eq!(read.version, 2);
        assert_eq!(read.fields.len(), 2);
        assert_eq!(read.fields[0].kind, ScreeningFieldKind::Terms);
        assert_eq!(read.fields[1].choices, vec!["a"]);
        let written = client
            .modify_membership_screening(
                5,
                Some("Updated".into()),
                vec![ScreeningFieldView {
                    kind: ScreeningFieldKind::Terms,
                    label: "I agree".into(),
                    required: true,
                    placeholder: None,
                    choices: vec![],
                }],
            )
            .await
            .unwrap();
        assert_eq!(written.version, 3);
        assert_eq!(written.fields.len(), 1);
        assert_eq!(http.requests.lock().unwrap().len(), 2);
    }
    #[tokio::test]
    async fn a_submission_reaches_the_requests_route() {
        let (client, http) = client();
        client
            .submit_membership_screening(
                5,
                2,
                vec![ScreeningAnswerView {
                    label: "I agree".into(),
                    value: "true".into(),
                }],
            )
            .await
            .unwrap();
        {
            let sent = http.requests.lock().unwrap();
            assert_eq!(sent.len(), 1);
            assert_eq!(sent[0].method, "PUT");
            assert_eq!(
                sent[0].url,
                "https://discord.com/api/v9/guilds/5/requests/@me"
            );
            assert_eq!(
                serde_json::from_slice::<serde_json::Value>(sent[0].body.as_ref().unwrap())
                    .unwrap(),
                serde_json::json!({"form_fields": {"I agree": "true"}, "version": 2})
            );
        }
        // A zero guild, a zero version and an empty answer list are all refused.
        assert!(
            client
                .submit_membership_screening(
                    0,
                    2,
                    vec![ScreeningAnswerView {
                        label: "a".into(),
                        value: "b".into()
                    }]
                )
                .await
                .is_err()
        );
        assert!(
            client
                .submit_membership_screening(
                    5,
                    0,
                    vec![ScreeningAnswerView {
                        label: "a".into(),
                        value: "b".into()
                    }]
                )
                .await
                .is_err()
        );
        assert!(
            client
                .submit_membership_screening(5, 2, vec![])
                .await
                .is_err()
        );
        assert_eq!(http.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn an_empty_form_is_rejected_before_the_transport() {
        let (client, http) = client();
        assert!(
            client
                .modify_membership_screening(5, None, vec![])
                .await
                .is_err()
        );
        assert!(client.membership_screening(0).await.is_err());
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
