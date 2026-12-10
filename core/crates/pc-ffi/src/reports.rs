//! Reporting a user or a message: the questionnaire menu, its submission, and the older
//! reasons fallback. See `pc_http::reports` for the wire shapes.

use std::collections::BTreeMap;

use crate::{CoreError, PaneClient};

/// Who is being reported: a user (`kind` "user", `user_id` set) or a message (`kind`
/// "message", `channel_id` and `message_id` set, `guild_id` outside direct messages).
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ReportTargetView {
    pub user_id: Option<u64>,
    pub channel_id: Option<u64>,
    pub message_id: Option<u64>,
    pub guild_id: Option<u64>,
}

impl From<&ReportTargetView> for pc_http::reports::ReportTarget {
    fn from(value: &ReportTargetView) -> Self {
        Self {
            user_id: value.user_id,
            channel_id: value.channel_id,
            message_id: value.message_id,
            guild_id: value.guild_id,
        }
    }
}

/// One choice on a questionnaire node and the node it leads to.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReportChildView {
    pub name: String,
    pub target_node_id: i64,
}

/// One selectable dropdown option.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReportDropdownOptionView {
    pub value: String,
    pub label: String,
}

/// One input element on a node. Only the fields its `kind` carries are filled.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ReportElementView {
    pub name: String,
    pub kind: String,
    pub should_submit_data: bool,
    /// Checkbox rows as `[name, label, description?]`.
    pub checkbox_options: Vec<Vec<String>>,
    pub dropdown_title: Option<String>,
    pub dropdown_options: Vec<ReportDropdownOptionView>,
    pub free_text_title: Option<String>,
    pub free_text_subtitle: Option<String>,
    pub free_text_placeholder: Option<String>,
    pub free_text_rows: Option<u32>,
    pub free_text_character_limit: Option<u32>,
    pub free_text_pattern: Option<String>,
    pub text_header: Option<String>,
    pub text_body: Option<String>,
}

fn project_element(value: pc_http::reports::ReportElement) -> ReportElementView {
    ReportElementView {
        name: value.name,
        kind: value.kind,
        should_submit_data: value.should_submit_data,
        checkbox_options: value.checkbox_options,
        dropdown_title: value.dropdown_title,
        dropdown_options: value
            .dropdown_options
            .into_iter()
            .map(|option| ReportDropdownOptionView {
                value: option.value,
                label: option.label,
            })
            .collect(),
        free_text_title: value.free_text_title,
        free_text_subtitle: value.free_text_subtitle,
        free_text_placeholder: value.free_text_placeholder,
        free_text_rows: value.free_text_rows,
        free_text_character_limit: value.free_text_character_limit,
        free_text_pattern: value.free_text_pattern,
        text_header: value.text_header,
        text_body: value.text_body,
    }
}

/// One questionnaire node.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ReportNodeView {
    pub id: i64,
    pub key: String,
    pub header: String,
    pub subheader: Option<String>,
    pub info: Option<String>,
    pub report_type: Option<String>,
    pub children: Vec<ReportChildView>,
    pub elements: Vec<ReportElementView>,
    /// `next`, `submit`, `done`, or `cancel`.
    pub button_type: Option<String>,
    pub button_target: Option<i64>,
    pub is_auto_submit: bool,
    pub is_multi_select_required: bool,
}

fn project_node(key: &i64, value: &pc_http::reports::ReportNode) -> (i64, ReportNodeView) {
    (
        *key,
        ReportNodeView {
            id: value.id,
            key: value.key.clone(),
            header: value.header.clone(),
            subheader: value.subheader.clone(),
            info: value.info.clone(),
            report_type: value.report_type.clone(),
            children: value
                .children
                .iter()
                .map(|child| ReportChildView {
                    name: child.name.clone(),
                    target_node_id: child.target_node_id,
                })
                .collect(),
            elements: value
                .elements
                .iter()
                .cloned()
                .map(project_element)
                .collect(),
            button_type: value.button_type.clone(),
            button_target: value.button_target,
            is_auto_submit: value.is_auto_submit,
            is_multi_select_required: value.is_multi_select_required,
        },
    )
}

/// One node of a questionnaire, keyed by its id. UniFFI has no map with an integer key,
/// so the nodes travel as sorted entries.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ReportNodeEntryView {
    pub id: i64,
    pub node: ReportNodeView,
}

/// The whole questionnaire for one report type.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ReportMenuView {
    pub name: String,
    pub variant: String,
    pub version: String,
    pub language: Option<String>,
    pub root_node_id: i64,
    pub success_node_id: Option<i64>,
    pub fail_node_id: Option<i64>,
    pub nodes: Vec<ReportNodeEntryView>,
}

fn project_menu(menu: pc_http::reports::ReportMenu) -> ReportMenuView {
    let nodes: BTreeMap<i64, ReportNodeView> = menu
        .nodes
        .iter()
        .map(|(key, value)| project_node(key, value))
        .collect();
    ReportMenuView {
        name: menu.name,
        variant: menu.variant,
        version: menu.version,
        language: menu.language,
        root_node_id: menu.root_node_id,
        success_node_id: menu.success_node_id,
        fail_node_id: menu.fail_node_id,
        nodes: nodes
            .into_iter()
            .map(|(id, node)| ReportNodeEntryView { id, node })
            .collect(),
    }
}

/// One collected element value: `value` for dropdown and free-text elements, `rows` for
/// checkbox elements.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ReportElementValueView {
    pub name: String,
    pub value: Option<String>,
    pub rows: Vec<Vec<String>>,
}

/// One walked questionnaire, ready to submit.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct ReportSubmissionView {
    /// The menu type: "user" or "message".
    pub kind: String,
    pub target: ReportTargetView,
    pub version: String,
    pub variant: String,
    pub language: Option<String>,
    pub breadcrumbs: Vec<i64>,
    pub elements: Vec<ReportElementValueView>,
}

/// One reason from the older reasons API.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ReportReasonView {
    pub reason: i64,
    pub label: String,
    pub description: String,
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// The reporting questionnaire for `kind` ("user" or "message").
    pub async fn report_menu(&self, kind: String) -> Result<ReportMenuView, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        crate::rt()
            .spawn(async move {
                rest.report_menu(&kind)
                    .await
                    .map(project_menu)
                    .map_err(|error| crate::rest_error(error, &hub))
            })
            .await
            .map_err(|_| CoreError::Cancelled)?
    }

    /// Submits a walked questionnaire and returns Discord's report id.
    pub async fn submit_report(
        &self,
        submission: ReportSubmissionView,
    ) -> Result<String, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        let elements: Vec<pc_http::reports::ReportElementValue> = submission
            .elements
            .into_iter()
            .map(|element| pc_http::reports::ReportElementValue {
                name: element.name,
                value: element.value,
                rows: element.rows,
            })
            .collect();
        let kind = submission.kind;
        let target = submission.target;
        crate::rt()
            .spawn(async move {
                rest.submit_report(
                    &kind,
                    (&target).into(),
                    &pc_http::reports::ReportSubmission {
                        version: submission.version,
                        variant: submission.variant,
                        language: submission.language,
                        breadcrumbs: submission.breadcrumbs,
                        elements,
                    },
                )
                .await
                .map_err(|error| crate::rest_error(error, &hub))
            })
            .await
            .map_err(|_| CoreError::Cancelled)?
    }

    /// The older reasons list for one target, used when the questionnaire cannot load.
    pub async fn report_reasons(
        &self,
        target: ReportTargetView,
    ) -> Result<Vec<ReportReasonView>, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        crate::rt()
            .spawn(async move {
                rest.report_reasons((&target).into())
                    .await
                    .map(|reasons| {
                        reasons
                            .into_iter()
                            .map(|reason| ReportReasonView {
                                reason: reason.reason,
                                label: reason.label,
                                description: reason.description,
                            })
                            .collect()
                    })
                    .map_err(|error| crate::rest_error(error, &hub))
            })
            .await
            .map_err(|_| CoreError::Cancelled)?
    }

    /// Creates a report by older-API reason id and returns Discord's report id.
    pub async fn create_report_with_reason(
        &self,
        target: ReportTargetView,
        reason: i64,
    ) -> Result<String, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        crate::rt()
            .spawn(async move {
                rest.create_report_with_reason((&target).into(), reason)
                    .await
                    .map_err(|error| crate::rest_error(error, &hub))
            })
            .await
            .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::*;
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
            unreachable!("offline reports fixture must not connect")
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

    struct ReportsHttp {
        requests: Mutex<Vec<(String, String)>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for ReportsHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            self.requests
                .lock()
                .unwrap()
                .push((request.method.clone(), request.url.clone()));
            let value = if request.url.contains("/reporting/menu/user") {
                serde_json::json!({
                    "name": "user", "variant": "3", "version": "1.0", "language": "en",
                    "root_node_id": 1, "success_node_id": 2, "fail_node_id": 3,
                    "nodes": {
                        "1": {"id": 1, "key": "ROOT", "header": "What's happening?",
                              "children": [["Harassment", 2]], "elements": [],
                              "button": {"type": "next", "target": null}},
                        "2": {"id": 2, "key": "SUCCESS", "header": "Report submitted",
                              "elements": [], "children": [],
                              "button": {"type": "done", "target": null}}
                    }
                })
            } else if request.method == "POST" && request.url.ends_with("/reporting/user") {
                serde_json::json!({"report_id": "777"})
            } else {
                serde_json::json!([{"reason": 1, "label": "Harassment", "description": "Mean."}])
            };
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&value).unwrap(),
            })
        }
    }

    #[tokio::test]
    async fn the_menu_submission_and_reasons_project_through_the_bridge() {
        let http = Arc::new(ReportsHttp {
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));

        let menu = client.report_menu("user".into()).await.unwrap();
        assert_eq!(menu.variant, "3");
        assert_eq!(menu.root_node_id, 1);
        assert_eq!(menu.nodes.len(), 2);
        assert_eq!(menu.nodes[0].node.header, "What's happening?");
        assert_eq!(menu.nodes[0].node.children[0].target_node_id, 2);

        let id = client
            .submit_report(ReportSubmissionView {
                kind: "user".into(),
                target: ReportTargetView {
                    user_id: Some(7),
                    channel_id: None,
                    message_id: None,
                    guild_id: None,
                },
                version: "1.0".into(),
                variant: "3".into(),
                language: Some("en".into()),
                breadcrumbs: vec![1, 2],
                elements: vec![],
            })
            .await
            .unwrap();
        assert_eq!(id, "777");

        let reasons = client
            .report_reasons(ReportTargetView {
                user_id: Some(7),
                channel_id: None,
                message_id: None,
                guild_id: None,
            })
            .await
            .unwrap();
        assert_eq!(reasons[0].label, "Harassment");

        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert_eq!(
            requests[0].1,
            "https://discord.com/api/v9/reporting/menu/user"
        );
        assert_eq!(requests[1].1, "https://discord.com/api/v9/reporting/user");
        assert_eq!(requests[2].1, "https://discord.com/api/v9/report?user_id=7");
    }
}
