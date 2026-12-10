//! Reporting a user or a message to Discord Trust & Safety.
//!
//! The official client walks a server-provided questionnaire (`GET /reporting/menu/{type}`,
//! variable `Reports V3`): every node carries a header, optional child choices that lead to
//! the next node, optional input elements, and a button (`next`, `submit`, `done`, `cancel`).
//! Submitting posts the visited node ids (`breadcrumbs`), the menu `variant`/`version`, and
//! the values of the elements the menu marked `should_submit_data`
//! (`POST /reporting/{type}`). A menu that cannot be loaded or understood falls back to the
//! older reasons API (`GET /report`, `POST /report`), which needs only one reason id.
//!
//! Field names here follow Discord Userdoccers' Reports topic, which documents both APIs.
//! Nothing about a report is recorded by this client: the caller's sheet holds the answers,
//! and a successful submission returns only Discord's report id.

use std::collections::BTreeMap;

use serde_json::{Value, json};

use crate::{Error, HttpClient, validate_id};

/// The two report menu types this client offers. A menu type outside this set is refused
/// before the transport, because it goes into both request paths.
const MENU_TYPES: [&str; 2] = ["user", "message"];

/// Who (or what) is being reported. Exactly one shape is used per menu type: a user report
/// names `user_id`, a message report names `channel_id` and `message_id` (and the guild,
/// outside direct messages).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ReportTarget {
    pub user_id: Option<u64>,
    pub channel_id: Option<u64>,
    pub message_id: Option<u64>,
    pub guild_id: Option<u64>,
}

impl ReportTarget {
    fn validate(&self, kind: &str) -> Result<(), Error> {
        match kind {
            "user" => {
                let user = self.user_id.ok_or(Error::InvalidId)?;
                validate_id(user)?;
                if self.channel_id.is_some() || self.message_id.is_some() {
                    // A user report with message fields would be read as a message report.
                    return Err(Error::InvalidId);
                }
            }
            "message" => {
                let channel = self.channel_id.ok_or(Error::InvalidId)?;
                let message = self.message_id.ok_or(Error::InvalidId)?;
                validate_id(channel)?;
                validate_id(message)?;
                if self.user_id.is_some() {
                    return Err(Error::InvalidId);
                }
            }
            _ => return Err(Error::InvalidName),
        }
        if let Some(guild) = self.guild_id {
            validate_id(guild)?;
        }
        Ok(())
    }
}

/// One choice on a node: its display name and the node it leads to. The wire form is a
/// two-element array `[name, target_node_id]`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReportChild {
    pub name: String,
    pub target_node_id: i64,
}

/// One selectable dropdown option.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReportDropdownOption {
    pub value: String,
    pub label: String,
}

/// One input element on a node. Only the fields the element's type carries are filled;
/// the rest stay empty so the caller can render by `kind`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ReportElement {
    pub name: String,
    /// The wire `type`: `checkbox`, `dropdown`, `free_text`, `text`, `message_preview`, …
    pub kind: String,
    pub should_submit_data: bool,
    /// Checkbox rows as sent by Discord: `[name, label, description?]`.
    pub checkbox_options: Vec<Vec<String>>,
    pub dropdown_title: Option<String>,
    pub dropdown_options: Vec<ReportDropdownOption>,
    pub free_text_title: Option<String>,
    pub free_text_subtitle: Option<String>,
    pub free_text_placeholder: Option<String>,
    pub free_text_rows: Option<u32>,
    pub free_text_character_limit: Option<u32>,
    pub free_text_pattern: Option<String>,
    pub text_header: Option<String>,
    pub text_body: Option<String>,
}

/// One questionnaire node.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ReportNode {
    pub id: i64,
    pub key: String,
    pub header: String,
    pub subheader: Option<String>,
    pub info: Option<String>,
    /// Set on a submission node: the report type Discord records for this path.
    pub report_type: Option<String>,
    pub children: Vec<ReportChild>,
    pub elements: Vec<ReportElement>,
    /// `next`, `submit`, `done`, or `cancel`.
    pub button_type: Option<String>,
    pub button_target: Option<i64>,
    pub is_auto_submit: bool,
    pub is_multi_select_required: bool,
}

/// The whole questionnaire for one report type.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ReportMenu {
    pub name: String,
    pub variant: String,
    pub version: String,
    pub language: Option<String>,
    pub root_node_id: i64,
    pub success_node_id: Option<i64>,
    pub fail_node_id: Option<i64>,
    pub nodes: BTreeMap<i64, ReportNode>,
}

impl ReportMenu {
    pub fn node(&self, id: i64) -> Option<&ReportNode> {
        self.nodes.get(&id)
    }
}

/// One value collected from an element, in the shape the submission expects for its type:
/// checkbox rows are the selected `[name, label, description?]` rows, dropdown and
/// free-text values are a single string.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ReportElementValue {
    pub name: String,
    pub value: Option<String>,
    pub rows: Vec<Vec<String>>,
}

/// One reason from the older reasons API.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReportReason {
    pub reason: i64,
    pub label: String,
    pub description: String,
}

fn text(value: &Value, key: &str) -> Option<String> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::to_string)
        .filter(|text| !text.is_empty())
}

fn element(value: &Value) -> ReportElement {
    let name = value
        .get("name")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let kind = value
        .get("type")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let should_submit_data = value
        .get("should_submit_data")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let data = value.get("data").cloned().unwrap_or(Value::Null);
    let mut parsed = ReportElement {
        name,
        kind: kind.clone(),
        should_submit_data,
        ..Default::default()
    };
    match kind.as_str() {
        "checkbox" => {
            if let Some(rows) = data.as_array() {
                let mut options = Vec::new();
                for row in rows.iter().take(64) {
                    let Some(row) = row.as_array() else { continue };
                    let texts: Vec<String> = row
                        .iter()
                        .map(|cell| cell.as_str().unwrap_or_default().to_string())
                        .collect();
                    // A row below two cells has no name to submit; keep only usable rows.
                    if texts.len() >= 2 && !texts[0].is_empty() {
                        options.push(texts);
                    }
                }
                parsed.checkbox_options = options;
            }
        }
        "dropdown" => {
            parsed.dropdown_title = text(&data, "title");
            if let Some(options) = data.get("options").and_then(Value::as_array) {
                parsed.dropdown_options = options
                    .iter()
                    .take(64)
                    .filter_map(|option| {
                        Some(ReportDropdownOption {
                            value: option.get("value")?.as_str()?.to_string(),
                            label: option
                                .get("label")
                                .and_then(Value::as_str)
                                .unwrap_or_default()
                                .to_string(),
                        })
                    })
                    .collect();
            }
        }
        "free_text" => {
            parsed.free_text_title = text(&data, "title");
            parsed.free_text_subtitle = text(&data, "subtitle");
            parsed.free_text_placeholder = text(&data, "placeholder");
            parsed.free_text_rows = data.get("rows").and_then(Value::as_u64).map(|n| n as u32);
            parsed.free_text_character_limit = data
                .get("character_limit")
                .and_then(Value::as_u64)
                .map(|n| n as u32);
            parsed.free_text_pattern = text(&data, "pattern");
        }
        "text" => {
            parsed.text_header = text(&data, "header");
            parsed.text_body = text(&data, "body");
        }
        _ => {}
    }
    parsed
}

fn node(id: i64, value: &Value) -> ReportNode {
    let children = value
        .get("children")
        .and_then(Value::as_array)
        .map(|children| {
            children
                .iter()
                .take(64)
                .filter_map(|child| {
                    let parts = child.as_array()?;
                    Some(ReportChild {
                        name: parts.first()?.as_str()?.to_string(),
                        target_node_id: parts.get(1)?.as_i64()?,
                    })
                })
                .collect()
        })
        .unwrap_or_default();
    let elements = value
        .get("elements")
        .and_then(Value::as_array)
        .map(|elements| elements.iter().take(32).map(element).collect())
        .unwrap_or_default();
    let button = value.get("button");
    ReportNode {
        id,
        key: text(value, "key").unwrap_or_default(),
        header: text(value, "header").unwrap_or_default(),
        subheader: text(value, "subheader"),
        info: text(value, "info"),
        report_type: text(value, "report_type"),
        children,
        elements,
        button_type: button.and_then(|button| text(button, "type")),
        button_target: button
            .and_then(|button| button.get("target"))
            .and_then(Value::as_i64),
        is_auto_submit: value
            .get("is_auto_submit")
            .and_then(Value::as_bool)
            .unwrap_or(false),
        is_multi_select_required: value
            .get("is_multi_select_required")
            .and_then(Value::as_bool)
            .unwrap_or(false),
    }
}

fn parse_menu(body: &Value) -> Result<ReportMenu, Error> {
    let root_node_id = body
        .get("root_node_id")
        .and_then(Value::as_i64)
        .ok_or(Error::InvalidResponse)?;
    let raw_nodes = body
        .get("nodes")
        .and_then(Value::as_object)
        .ok_or(Error::InvalidResponse)?;
    if raw_nodes.is_empty() || raw_nodes.len() > 512 {
        return Err(Error::InvalidResponse);
    }
    let mut nodes = BTreeMap::new();
    for (key, value) in raw_nodes {
        let Ok(id) = key.parse::<i64>() else { continue };
        nodes.insert(id, node(id, value));
    }
    if !nodes.contains_key(&root_node_id) {
        return Err(Error::InvalidResponse);
    }
    // A node whose header Discord did not send cannot be shown; drop it rather than
    // presenting an empty question. The root is exempt from nothing: without it the
    // walk cannot start, which the check above already refused.
    nodes.retain(|_, node| !node.header.is_empty());
    if !nodes.contains_key(&root_node_id) {
        return Err(Error::InvalidResponse);
    }
    Ok(ReportMenu {
        name: text(body, "name").unwrap_or_default(),
        variant: text(body, "variant").unwrap_or_default(),
        version: text(body, "version").unwrap_or_else(|| "1.0".to_string()),
        language: text(body, "language"),
        root_node_id,
        success_node_id: body.get("success_node_id").and_then(Value::as_i64),
        fail_node_id: body.get("fail_node_id").and_then(Value::as_i64),
        nodes,
    })
}

fn report_id(body: &Value) -> Result<String, Error> {
    body.get("report_id")
        .or_else(|| body.get("id"))
        .and_then(Value::as_str)
        .filter(|id| !id.is_empty() && id.len() <= 32 && id.bytes().all(|b| b.is_ascii_digit()))
        .map(str::to_string)
        .ok_or(Error::InvalidResponse)
}

/// One walked questionnaire, ready to submit.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ReportSubmission {
    pub version: String,
    pub variant: String,
    pub language: Option<String>,
    /// Visited node ids, root first and submission node last.
    pub breadcrumbs: Vec<i64>,
    pub elements: Vec<ReportElementValue>,
}

impl HttpClient {
    /// The questionnaire for one report type (`GET /reporting/menu/{type}`). Discord
    /// localizes the node texts from the request locale.
    pub async fn report_menu(&self, kind: &str) -> Result<ReportMenu, Error> {
        if !MENU_TYPES.contains(&kind) {
            return Err(Error::InvalidName);
        }
        let body: Value = self
            .request("GET", format!("/reporting/menu/{kind}"), None)
            .await?;
        let menu = parse_menu(&body)?;
        if !menu.name.is_empty() && menu.name != kind {
            return Err(Error::InvalidResponse);
        }
        Ok(menu)
    }

    /// Submits a walked questionnaire (`POST /reporting/{type}`) and returns the report id.
    pub async fn submit_report(
        &self,
        kind: &str,
        target: ReportTarget,
        submission: &ReportSubmission,
    ) -> Result<String, Error> {
        target.validate(kind)?;
        let version = &submission.version;
        let breadcrumbs = &submission.breadcrumbs;
        if version.is_empty()
            || version.len() > 32
            || breadcrumbs.is_empty()
            || breadcrumbs.len() > 32
        {
            return Err(Error::InvalidResponse);
        }
        let mut elements_json = serde_json::Map::new();
        for element in &submission.elements {
            if element.name.is_empty() || element.name.len() > 128 {
                return Err(Error::InvalidResponse);
            }
            if !element.rows.is_empty() {
                elements_json.insert(
                    element.name.clone(),
                    Value::Array(
                        element
                            .rows
                            .iter()
                            .map(|row| Value::Array(row.iter().map(|cell| json!(cell)).collect()))
                            .collect(),
                    ),
                );
            } else if let Some(value) = &element.value {
                elements_json.insert(element.name.clone(), json!(value));
            }
        }
        let mut body = json!({
            "version": version,
            "variant": submission.variant,
            "name": kind,
            "language": submission.language.as_deref().unwrap_or("en"),
            "breadcrumbs": breadcrumbs,
            "elements": Value::Object(elements_json),
        });
        if let Some(user) = target.user_id {
            body["reported_user_id"] = json!(user.to_string());
        }
        if let Some(channel) = target.channel_id {
            body["channel_id"] = json!(channel.to_string());
        }
        if let Some(message) = target.message_id {
            body["message_id"] = json!(message.to_string());
        }
        if let Some(guild) = target.guild_id {
            body["guild_id"] = json!(guild.to_string());
        }
        let answer: Value = self
            .request(
                "POST",
                format!("/reporting/{kind}"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        report_id(&answer)
    }

    /// The older reasons list for one target (`GET /report?user_id=…` or
    /// `?channel_id=…&message_id=…`). Used when the questionnaire cannot be loaded.
    pub async fn report_reasons(&self, target: ReportTarget) -> Result<Vec<ReportReason>, Error> {
        let kind = if target.user_id.is_some() {
            "user"
        } else {
            "message"
        };
        target.validate(kind)?;
        let query = if let Some(user) = target.user_id {
            format!("user_id={user}")
        } else {
            format!(
                "channel_id={}&message_id={}",
                target.channel_id.unwrap_or_default(),
                target.message_id.unwrap_or_default()
            )
        };
        let body: Value = self
            .request("GET", format!("/report?{query}"), None)
            .await?;
        let entries = body.as_array().ok_or(Error::InvalidResponse)?;
        if entries.len() > 128 {
            return Err(Error::InvalidResponse);
        }
        let mut reasons = Vec::new();
        for entry in entries {
            let (Some(reason), Some(label)) = (
                entry.get("reason").and_then(Value::as_i64),
                entry.get("label").and_then(Value::as_str),
            ) else {
                continue;
            };
            if label.is_empty() || label.chars().count() > 256 {
                continue;
            }
            reasons.push(ReportReason {
                reason,
                label: label.to_string(),
                description: entry
                    .get("description")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_string(),
            });
        }
        Ok(reasons)
    }

    /// Creates a report by reason id (`POST /report`) and returns the report id.
    pub async fn create_report_with_reason(
        &self,
        target: ReportTarget,
        reason: i64,
    ) -> Result<String, Error> {
        let kind = if target.user_id.is_some() {
            "user"
        } else {
            "message"
        };
        target.validate(kind)?;
        if reason < 0 {
            return Err(Error::InvalidResponse);
        }
        let mut body = json!({ "reason": reason });
        if let Some(user) = target.user_id {
            body["user_id"] = json!(user.to_string());
        }
        if let Some(channel) = target.channel_id {
            body["channel_id"] = json!(channel.to_string());
        }
        if let Some(message) = target.message_id {
            body["message_id"] = json!(message.to_string());
        }
        let answer: Value = self
            .request(
                "POST",
                "/report".to_string(),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        report_id(&answer)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};

    fn submission() -> ReportSubmission {
        ReportSubmission {
            version: "1.0".into(),
            variant: "3".into(),
            language: None,
            breadcrumbs: vec![1],
            elements: vec![],
        }
    }

    fn menu_body() -> Value {
        json!({
            "name": "user",
            "variant": "3",
            "version": "1.0",
            "language": "en",
            "root_node_id": 1,
            "success_node_id": 9,
            "fail_node_id": 10,
            "nodes": {
                "1": {
                    "id": 1, "key": "ROOT", "header": "What's happening?",
                    "children": [["Harassment", 2], ["Spam", 3]],
                    "elements": [], "button": {"type": "next", "target": null},
                    "is_auto_submit": false
                },
                "2": {
                    "id": 2, "key": "SUBMIT", "header": "Report summary",
                    "subheader": "Review before submitting.",
                    "elements": [
                        {"name": "details", "type": "free_text", "should_submit_data": true,
                         "data": {"title": "Details", "placeholder": "Tell us more", "rows": 3, "character_limit": 800}},
                        {"name": "preview", "type": "user_preview", "should_submit_data": false, "data": null}
                    ],
                    "children": [],
                    "button": {"type": "submit", "target": null},
                    "report_type": "harassment", "is_auto_submit": false
                },
                "3": {
                    "id": 3, "key": "AUTO", "header": "Report summary", "elements": [],
                    "children": [], "button": {"type": "submit", "target": null},
                    "report_type": "spam", "is_auto_submit": true
                },
                "9": {
                    "id": 9, "key": "SUCCESS", "header": "Report submitted", "elements": [],
                    "children": [], "button": {"type": "done", "target": null}
                }
            }
        })
    }

    #[tokio::test]
    async fn the_menu_parses_nodes_children_and_elements() {
        let (c, f) = client(vec![response(200, menu_body(), &[])]);
        let menu = c.report_menu("user").await.unwrap();
        assert_eq!(menu.root_node_id, 1);
        assert_eq!(menu.success_node_id, Some(9));
        let root = menu.node(1).unwrap();
        assert_eq!(root.header, "What's happening?");
        assert_eq!(
            root.children,
            vec![
                ReportChild {
                    name: "Harassment".into(),
                    target_node_id: 2
                },
                ReportChild {
                    name: "Spam".into(),
                    target_node_id: 3
                },
            ]
        );
        let submit = menu.node(2).unwrap();
        assert_eq!(submit.button_type.as_deref(), Some("submit"));
        assert_eq!(submit.report_type.as_deref(), Some("harassment"));
        let free = submit
            .elements
            .iter()
            .find(|e| e.kind == "free_text")
            .unwrap();
        assert_eq!(free.name, "details");
        assert!(free.should_submit_data);
        assert_eq!(free.free_text_character_limit, Some(800));
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/reporting/menu/user"
        );
        assert_eq!(requests[0].1.method, "GET");
    }

    #[tokio::test]
    async fn a_menu_for_another_type_or_without_the_root_is_refused() {
        let mut wrong = menu_body();
        wrong["name"] = json!("message");
        let (c, _f) = client(vec![response(200, wrong, &[])]);
        assert!(matches!(
            c.report_menu("user").await,
            Err(Error::InvalidResponse)
        ));

        let mut rootless = menu_body();
        rootless["root_node_id"] = json!(77);
        let (c, _f) = client(vec![response(200, rootless, &[])]);
        assert!(matches!(
            c.report_menu("user").await,
            Err(Error::InvalidResponse)
        ));

        let (c, f) = client(vec![]);
        assert!(matches!(
            c.report_menu("guild").await,
            Err(Error::InvalidName)
        ));
        assert!(f.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_submission_carries_the_breadcrumbs_and_the_target() {
        let (c, f) = client(vec![response(200, json!({"report_id": "424242"}), &[])]);
        let id = c
            .submit_report(
                "user",
                ReportTarget {
                    user_id: Some(7),
                    ..Default::default()
                },
                &ReportSubmission {
                    version: "1.0".into(),
                    variant: "3".into(),
                    language: Some("en".into()),
                    breadcrumbs: vec![1, 2],
                    elements: vec![ReportElementValue {
                        name: "details".into(),
                        value: Some("Repeated insults".into()),
                        rows: vec![],
                    }],
                },
            )
            .await
            .unwrap();
        assert_eq!(id, "424242");
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/reporting/user"
        );
        assert_eq!(requests[0].1.method, "POST");
        let body: Value = serde_json::from_slice(&requests[0].1.body.clone().unwrap()).unwrap();
        assert_eq!(body["breadcrumbs"], json!([1, 2]));
        assert_eq!(body["variant"], "3");
        assert_eq!(body["reported_user_id"], "7");
        assert_eq!(body["elements"]["details"], "Repeated insults");
    }

    #[tokio::test]
    async fn a_message_submission_names_the_channel_and_message() {
        let (c, f) = client(vec![response(200, json!({"report_id": "9"}), &[])]);
        c.submit_report(
            "message",
            ReportTarget {
                channel_id: Some(11),
                message_id: Some(12),
                guild_id: Some(13),
                ..Default::default()
            },
            &ReportSubmission {
                version: "1.0".into(),
                variant: "5".into(),
                language: None,
                breadcrumbs: vec![3],
                elements: vec![ReportElementValue {
                    name: "kinds".into(),
                    value: None,
                    rows: vec![vec!["spam".into(), "Spam".into()]],
                }],
            },
        )
        .await
        .unwrap();
        let requests = f.requests.lock().unwrap();
        let body: Value = serde_json::from_slice(&requests[0].1.body.clone().unwrap()).unwrap();
        assert_eq!(body["channel_id"], "11");
        assert_eq!(body["message_id"], "12");
        assert_eq!(body["guild_id"], "13");
        assert_eq!(body["elements"]["kinds"], json!([["spam", "Spam"]]));
        assert_eq!(body["language"], "en");
    }

    #[tokio::test]
    async fn mixed_up_targets_are_refused_before_the_transport() {
        let (c, f) = client(vec![]);
        // A user report must not carry message fields, and vice versa.
        assert!(
            c.submit_report(
                "user",
                ReportTarget {
                    user_id: Some(7),
                    channel_id: Some(11),
                    ..Default::default()
                },
                &submission(),
            )
            .await
            .is_err()
        );
        assert!(
            c.submit_report(
                "message",
                ReportTarget {
                    user_id: Some(7),
                    ..Default::default()
                },
                &submission(),
            )
            .await
            .is_err()
        );
        assert!(
            c.submit_report(
                "user",
                ReportTarget {
                    user_id: Some(0),
                    ..Default::default()
                },
                &submission(),
            )
            .await
            .is_err()
        );
        assert!(f.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn reasons_are_read_and_a_report_is_created_by_reason() {
        let (c, f) = client(vec![
            response(
                200,
                json!([
                    {"reason": 2, "label": "Spam or Phishing Links", "description": "Fake links."},
                    {"reason": "x", "label": "broken"},
                    {"label": "no reason"}
                ]),
                &[],
            ),
            response(200, json!({"id": "555"}), &[]),
        ]);
        let reasons = c
            .report_reasons(ReportTarget {
                user_id: Some(7),
                ..Default::default()
            })
            .await
            .unwrap();
        assert_eq!(reasons.len(), 1);
        assert_eq!(reasons[0].reason, 2);
        assert_eq!(reasons[0].label, "Spam or Phishing Links");

        let id = c
            .create_report_with_reason(
                ReportTarget {
                    user_id: Some(7),
                    ..Default::default()
                },
                2,
            )
            .await
            .unwrap();
        assert_eq!(id, "555");
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/report?user_id=7"
        );
        assert_eq!(requests[1].1.url, "https://discord.com/api/v9/report");
        let body: Value = serde_json::from_slice(&requests[1].1.body.clone().unwrap()).unwrap();
        assert_eq!(body["user_id"], "7");
        assert_eq!(body["reason"], 2);
    }

    #[tokio::test]
    async fn message_reasons_use_the_channel_and_message_query() {
        let (c, f) = client(vec![response(200, json!([]), &[])]);
        c.report_reasons(ReportTarget {
            channel_id: Some(11),
            message_id: Some(12),
            ..Default::default()
        })
        .await
        .unwrap();
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/report?channel_id=11&message_id=12"
        );
    }
}
