//! Guild membership screening. See docs/membership-screening.md.
use crate::{Error, HttpClient};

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
        .is_some_and(|d| d.chars().count() > MAX_DESCRIPTION || has_control(d))
    {
        return false;
    }
    screening.form_fields.iter().all(|field| {
        let label = field.label.trim();
        if label.is_empty() || field.label.chars().count() > MAX_LABEL || has_control(&field.label)
        {
            return false;
        }
        if field
            .placeholder
            .as_ref()
            .is_some_and(|p| p.chars().count() > MAX_PLACEHOLDER || has_control(p))
        {
            return false;
        }
        if field.choices.len() > MAX_CHOICES
            || field.choices.iter().any(|c| {
                c.trim().is_empty() || c.chars().count() > MAX_PLACEHOLDER || has_control(c)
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
}
