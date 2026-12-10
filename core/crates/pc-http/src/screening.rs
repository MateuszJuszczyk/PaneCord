//! Guild membership screening. See docs/membership-screening.md.
use crate::{Error, HttpClient, grapheme_count};

#[derive(Debug, thiserror::Error)]
pub enum ScreeningError {
    #[error("invalid membership screening input")]
    InvalidInput,
    #[error(transparent)]
    Http(#[from] Error),
}

/// One row of the screening form. Discord only accepts these two kinds.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum ScreeningFieldType {
    Terms,
    TextInput,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct ScreeningField {
    pub field_type: ScreeningFieldType,
    pub label: String,
    #[serde(default)]
    pub required: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub placeholder: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub choices: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct MembershipScreening {
    #[serde(default)]
    pub version: u64,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub form_fields: Vec<ScreeningField>,
}

const MAX_FIELDS: usize = 5;
const MAX_LABEL: usize = 45;
const MAX_DESCRIPTION: usize = 300;
const MAX_PLACEHOLDER: usize = 100;
const MAX_CHOICES: usize = 10;
/// Discord documents no ceiling for a screening answer, so this is a client-side bound that
/// keeps a pasted wall of text out of the request body.
const MAX_ANSWER: usize = 1000;

/// One answer to the screening form. Discord keys the submission by the field's label, so
/// the label is the identity here too.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct ScreeningAnswer {
    pub label: String,
    pub value: String,
}

/// One member's answers to the screening form, plus the form version they answered.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct ScreeningSubmission {
    pub version: u64,
    pub answers: Vec<ScreeningAnswer>,
}

/// A submission is accepted when it answers at least one field, names each field once, and
/// carries the version it was built against — Discord rejects a stale version rather than
/// silently applying it.
fn valid_submission(submission: &ScreeningSubmission) -> bool {
    if submission.version == 0
        || submission.answers.is_empty()
        || submission.answers.len() > MAX_FIELDS
    {
        return false;
    }
    let mut seen: Vec<&str> = Vec::with_capacity(submission.answers.len());
    submission.answers.iter().all(|answer| {
        let label = answer.label.trim();
        if label.is_empty()
            || grapheme_count(&answer.label) > MAX_LABEL
            || has_control(&answer.label)
            || grapheme_count(&answer.value) > MAX_ANSWER
            || seen.contains(&label)
        {
            return false;
        }
        seen.push(label);
        true
    })
}

fn has_control(value: &str) -> bool {
    value.chars().any(|c| c.is_control() && c != '\n')
}

/// Shape rules Discord enforces on the form. A `TERMS` row is a checkbox with no
/// placeholder or choices; a `TEXT_INPUT` row may carry either.
fn valid(screening: &MembershipScreening) -> bool {
    if screening.form_fields.is_empty() || screening.form_fields.len() > MAX_FIELDS {
        return false;
    }
    if screening
        .description
        .as_ref()
        .is_some_and(|d| grapheme_count(d) > MAX_DESCRIPTION || has_control(d))
    {
        return false;
    }
    screening.form_fields.iter().all(|field| {
        let label = field.label.trim();
        if label.is_empty() || grapheme_count(label) > MAX_LABEL || has_control(&field.label) {
            return false;
        }
        if field
            .placeholder
            .as_ref()
            .is_some_and(|p| grapheme_count(p) > MAX_PLACEHOLDER || has_control(p))
        {
            return false;
        }
        if field.choices.len() > MAX_CHOICES
            || field.choices.iter().any(|c| {
                c.trim().is_empty() || grapheme_count(c) > MAX_PLACEHOLDER || has_control(c)
            })
        {
            return false;
        }
        match field.field_type {
            ScreeningFieldType::Terms => field.placeholder.is_none() && field.choices.is_empty(),
            ScreeningFieldType::TextInput => true,
        }
    })
}

impl HttpClient {
    pub async fn membership_screening(
        &self,
        guild: u64,
    ) -> Result<MembershipScreening, ScreeningError> {
        if guild == 0 {
            return Err(ScreeningError::InvalidInput);
        }
        Ok(self
            .request("GET", format!("/guilds/{guild}/member-verification"), None)
            .await?)
    }

    /// Replaces the whole form. Discord has no partial update for this route, so
    /// the caller must send every field it wants to keep.
    pub async fn modify_membership_screening(
        &self,
        guild: u64,
        screening: &MembershipScreening,
    ) -> Result<MembershipScreening, ScreeningError> {
        if guild == 0 || !valid(screening) {
            return Err(ScreeningError::InvalidInput);
        }
        let body = serde_json::json!({
            "description": screening.description,
            "form_fields": screening.form_fields,
        });
        Ok(self
            .request_once(
                "PATCH",
                format!("/guilds/{guild}/member-verification"),
                Some(body.to_string().into_bytes()),
            )
            .await?)
    }

    /// Submit one member's answers to the screening form. Discord answers `204`, so the
    /// caller learns only that the form was accepted.
    pub async fn submit_membership_screening(
        &self,
        guild: u64,
        submission: &ScreeningSubmission,
    ) -> Result<(), ScreeningError> {
        if guild == 0 || !valid_submission(submission) {
            return Err(ScreeningError::InvalidInput);
        }
        // Discord keys the answers by label, so the list becomes an object.
        let fields: serde_json::Map<String, serde_json::Value> = submission
            .answers
            .iter()
            .map(|answer| (answer.label.clone(), serde_json::json!(answer.value)))
            .collect();
        let body = serde_json::json!({
            "form_fields": serde_json::Value::Object(fields),
            "version": submission.version,
        });
        let _: serde_json::Value = self
            .request(
                "PUT",
                format!("/guilds/{guild}/requests/@me"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    fn field(kind: ScreeningFieldType, label: &str) -> ScreeningField {
        ScreeningField {
            field_type: kind,
            label: label.into(),
            required: true,
            placeholder: None,
            choices: Vec::new(),
        }
    }

    #[test]
    fn shared_screening_fixture_matches_rust_validators() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/validation-cases.json");
        let fixture: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        for case in fixture["cases"].as_array().unwrap() {
            let rule = case["rule"].as_str().unwrap();
            if !rule.starts_with("screening_") {
                continue;
            }
            let input = case["input"].as_str().unwrap();
            let expected = case["valid"].as_bool().unwrap();
            let text_field = |label: &str| ScreeningField {
                field_type: ScreeningFieldType::TextInput,
                label: label.into(),
                required: true,
                placeholder: None,
                choices: Vec::new(),
            };
            let form =
                |description: Option<String>, fields: Vec<ScreeningField>| MembershipScreening {
                    version: 0,
                    description,
                    form_fields: fields,
                };
            let actual = match rule {
                "screening_label" => valid(&form(None, vec![text_field(input)])),
                "screening_description" => {
                    valid(&form(Some(input.into()), vec![text_field("Name")]))
                }
                "screening_placeholder" => valid(&form(
                    None,
                    vec![ScreeningField {
                        placeholder: Some(input.into()),
                        ..text_field("Name")
                    }],
                )),
                "screening_choice" => valid(&form(
                    None,
                    vec![ScreeningField {
                        choices: vec![input.into()],
                        ..text_field("Name")
                    }],
                )),
                "screening_answer_label" => valid_submission(&ScreeningSubmission {
                    version: 1,
                    answers: vec![ScreeningAnswer {
                        label: input.into(),
                        value: "ok".into(),
                    }],
                }),
                "screening_answer_value" => valid_submission(&ScreeningSubmission {
                    version: 1,
                    answers: vec![ScreeningAnswer {
                        label: "Name".into(),
                        value: input.into(),
                    }],
                }),
                other => panic!("unknown screening validation rule {other}"),
            };
            assert_eq!(actual, expected, "{rule} disagrees");
        }
    }

    #[tokio::test]
    async fn reads_and_replaces_the_form() {
        let (c, f) = client(vec![
            response(
                200,
                json!({"version":3,"description":"Read this","form_fields":[{"field_type":"TERMS","label":"I agree","required":true},{"field_type":"TEXT_INPUT","label":"Why?","required":false,"placeholder":"Short answer","choices":["a","b"]}]}),
                &[],
            ),
            response(
                200,
                json!({"version":4,"form_fields":[{"field_type":"TERMS","label":"I agree","required":true}]}),
                &[],
            ),
        ]);
        let read = c.membership_screening(5).await.unwrap();
        assert_eq!(read.version, 3);
        assert_eq!(read.form_fields.len(), 2);
        assert_eq!(read.form_fields[0].field_type, ScreeningFieldType::Terms);
        assert_eq!(read.form_fields[1].choices, vec!["a", "b"]);
        let written = c
            .modify_membership_screening(
                5,
                &MembershipScreening {
                    version: 0,
                    description: None,
                    form_fields: vec![field(ScreeningFieldType::Terms, "I agree")],
                },
            )
            .await
            .unwrap();
        assert_eq!(written.version, 4);
        let requests = f.requests.lock().unwrap();
        assert_eq!(requests.len(), 2);
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/member-verification"
        );
        assert_eq!(requests[1].1.method, "PATCH");
        let body: serde_json::Value =
            serde_json::from_slice(requests[1].1.body.as_ref().unwrap()).unwrap();
        assert_eq!(
            body,
            json!({"description":null,"form_fields":[{"field_type":"TERMS","label":"I agree","required":true}]})
        );
    }

    #[tokio::test]
    async fn rejects_a_malformed_form_before_the_transport() {
        let (c, f) = client(vec![]);
        let terms_with_choices = ScreeningField {
            choices: vec!["a".into()],
            ..field(ScreeningFieldType::Terms, "I agree")
        };
        let cases = vec![
            MembershipScreening {
                version: 0,
                description: None,
                form_fields: vec![],
            },
            MembershipScreening {
                version: 0,
                description: None,
                form_fields: (0..6)
                    .map(|i| field(ScreeningFieldType::Terms, &format!("f{i}")))
                    .collect(),
            },
            MembershipScreening {
                version: 0,
                description: None,
                form_fields: vec![field(ScreeningFieldType::Terms, " ")],
            },
            MembershipScreening {
                version: 0,
                description: None,
                form_fields: vec![field(ScreeningFieldType::Terms, &"a".repeat(46))],
            },
            MembershipScreening {
                version: 0,
                description: None,
                form_fields: vec![field(ScreeningFieldType::Terms, "bad\u{7}")],
            },
            MembershipScreening {
                version: 0,
                description: None,
                form_fields: vec![terms_with_choices],
            },
            MembershipScreening {
                version: 0,
                description: Some("d".repeat(301)),
                form_fields: vec![field(ScreeningFieldType::Terms, "I agree")],
            },
            MembershipScreening {
                version: 0,
                description: None,
                form_fields: vec![ScreeningField {
                    placeholder: Some("p".repeat(101)),
                    ..field(ScreeningFieldType::TextInput, "Why?")
                }],
            },
            MembershipScreening {
                version: 0,
                description: None,
                form_fields: vec![ScreeningField {
                    choices: (0..11).map(|i| format!("c{i}")).collect(),
                    ..field(ScreeningFieldType::TextInput, "Why?")
                }],
            },
        ];
        for case in cases {
            assert!(matches!(
                c.modify_membership_screening(5, &case).await,
                Err(ScreeningError::InvalidInput)
            ));
        }
        assert!(matches!(
            c.membership_screening(0).await,
            Err(ScreeningError::InvalidInput)
        ));
        assert!(matches!(
            c.modify_membership_screening(
                0,
                &MembershipScreening {
                    version: 0,
                    description: None,
                    form_fields: vec![field(ScreeningFieldType::Terms, "I agree")],
                }
            )
            .await,
            Err(ScreeningError::InvalidInput)
        ));
        assert!(f.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_newline_is_allowed_in_the_description() {
        let (c, _f) = client(vec![response(
            200,
            json!({"version":1,"form_fields":[{"field_type":"TERMS","label":"ok"}]}),
            &[],
        )]);
        c.modify_membership_screening(
            5,
            &MembershipScreening {
                version: 0,
                description: Some("line one\nline two".into()),
                form_fields: vec![field(ScreeningFieldType::Terms, "ok")],
            },
        )
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn a_submission_uses_the_expected_wire_contract() {
        let (c, f) = client(vec![response(204, json!(null), &[])]);
        c.submit_membership_screening(
            5,
            &ScreeningSubmission {
                version: 3,
                answers: vec![
                    ScreeningAnswer {
                        label: "I agree".into(),
                        value: "true".into(),
                    },
                    ScreeningAnswer {
                        label: "Why?".into(),
                        value: "Because".into(),
                    },
                ],
            },
        )
        .await
        .unwrap();
        let requests = f.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "PUT");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/requests/@me"
        );
        // Discord keys the answers by label, so the list becomes an object.
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"form_fields": {"I agree": "true", "Why?": "Because"}, "version": 3})
        );
    }

    #[tokio::test]
    async fn an_invalid_submission_never_reaches_the_transport() {
        let (c, f) = client(vec![]);
        let answer = |label: &str, value: &str| ScreeningAnswer {
            label: label.into(),
            value: value.into(),
        };
        let cases = [
            // A zero guild.
            (
                0,
                ScreeningSubmission {
                    version: 1,
                    answers: vec![answer("a", "b")],
                },
            ),
            // No answers at all.
            (
                5,
                ScreeningSubmission {
                    version: 1,
                    answers: vec![],
                },
            ),
            // A zero version, which Discord would reject as stale.
            (
                5,
                ScreeningSubmission {
                    version: 0,
                    answers: vec![answer("a", "b")],
                },
            ),
            // An empty label.
            (
                5,
                ScreeningSubmission {
                    version: 1,
                    answers: vec![answer("  ", "b")],
                },
            ),
            // A label over the ceiling.
            (
                5,
                ScreeningSubmission {
                    version: 1,
                    answers: vec![answer(&"a".repeat(46), "b")],
                },
            ),
            // The same label twice, which would collide in the object.
            (
                5,
                ScreeningSubmission {
                    version: 1,
                    answers: vec![answer("a", "b"), answer("a", "c")],
                },
            ),
            // An answer over the ceiling.
            (
                5,
                ScreeningSubmission {
                    version: 1,
                    answers: vec![answer("a", &"b".repeat(1001))],
                },
            ),
            // More answers than the form can hold.
            (
                5,
                ScreeningSubmission {
                    version: 1,
                    answers: (0..6).map(|i| answer(&format!("f{i}"), "v")).collect(),
                },
            ),
        ];
        for (guild, submission) in cases {
            assert!(
                matches!(
                    c.submit_membership_screening(guild, &submission).await,
                    Err(ScreeningError::InvalidInput)
                ),
                "{submission:?} should be rejected"
            );
        }
        assert!(f.requests.lock().unwrap().is_empty());
    }
}
