use crate::{Error, HttpClient, validate_id};
use serde::{Deserialize, Deserializer, Serialize};

const MAX_BIO: usize = 190;
const MAX_PRONOUNS: usize = 40;
const MAX_RGB: u32 = 0xff_ffff;
const MAX_PROFILE_RESPONSE: usize = 256 * 1024;
const PATCH_PATH: &str = "/users/@me/profile";
const READ_SUFFIX: &str =
    "/profile?with_mutual_guilds=false&with_mutual_friends=false&with_mutual_friends_count=false";

pub(crate) fn exceeds_response_limit(path: &str, len: usize) -> bool {
    len > MAX_PROFILE_RESPONSE
        && (path == PATCH_PATH || (path.starts_with("/users/") && path.ends_with(READ_SUFFIX)))
}

#[derive(Debug, Default, Serialize)]
pub struct AccountProfilePatch {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub bio: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pronouns: Option<String>,
    /// Outer `None` leaves the color alone. Inner `None` writes JSON null.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub accent_color: Option<Option<u32>>,
}

pub struct AccountProfile {
    pub bio: String,
    pub pronouns: String,
    pub accent_color: Option<u32>,
    pub can_edit_accent_color: bool,
    pub banner: Option<String>,
}

#[derive(Deserialize)]
struct ProfileResponse {
    user: ProfileUser,
    user_profile: ProfileFields,
}

#[derive(Deserialize)]
struct ProfileUser {
    id: pc_model::Snowflake,
    #[serde(default)]
    bot: bool,
    #[serde(flatten)]
    fields: ProfileFields,
}

#[derive(Deserialize)]
struct ProfileFields {
    guild_id: Option<pc_model::Snowflake>,
    bio: Option<String>,
    pronouns: Option<String>,
    #[serde(default, deserialize_with = "present_color")]
    accent_color: Option<Option<u32>>,
    banner: Option<String>,
}

fn present_color<'de, D: Deserializer<'de>>(value: D) -> Result<Option<Option<u32>>, D::Error> {
    Option::deserialize(value).map(Some)
}

fn valid_text(value: &str, max: usize, multiline: bool) -> bool {
    value.len() <= max * 4
        && value.chars().count() <= max
        && value
            .chars()
            .all(|c| !c.is_control() || (multiline && matches!(c, '\n' | '\r' | '\t')))
}

impl HttpClient {
    /// A fresh global profile for the authenticated account, with no mutual data.
    pub async fn current_profile(&self, user: u64) -> Result<AccountProfile, Error> {
        validate_id(user)?;
        let response: ProfileResponse = self
            .request_once("GET", format!("/users/{user}{READ_SUFFIX}"), None)
            .await?;
        let fields = response.user_profile;
        if response.user.id.0 != user || response.user.bot || fields.guild_id.is_some() {
            return Err(Error::InvalidResponse);
        }
        let user_fields = response.user.fields;
        let bio = fields.bio.or(user_fields.bio).unwrap_or_default();
        let pronouns = fields
            .pronouns
            .or(user_fields.pronouns)
            .ok_or(Error::InvalidResponse)?;
        let color = fields.accent_color.or(user_fields.accent_color);
        if !valid_text(&bio, MAX_BIO, true)
            || !valid_text(&pronouns, MAX_PRONOUNS, false)
            || color.flatten().is_some_and(|rgb| rgb > MAX_RGB)
        {
            return Err(Error::InvalidResponse);
        }
        Ok(AccountProfile {
            bio,
            pronouns,
            accent_color: color.flatten(),
            can_edit_accent_color: color.is_some(),
            banner: fields.banner.or(user_fields.banner),
        })
    }

    /// Write only the requested fields, once, and confirm them from the global profile.
    pub async fn modify_current_profile(
        &self,
        user: u64,
        patch: AccountProfilePatch,
    ) -> Result<AccountProfile, Error> {
        validate_id(user)?;
        if (patch.bio.is_none() && patch.pronouns.is_none() && patch.accent_color.is_none())
            || patch
                .bio
                .as_deref()
                .is_some_and(|bio| !valid_text(bio, MAX_BIO, true))
            || patch
                .pronouns
                .as_deref()
                .is_some_and(|p| !valid_text(p, MAX_PRONOUNS, false))
            || patch
                .accent_color
                .flatten()
                .is_some_and(|rgb| rgb > MAX_RGB)
        {
            return Err(Error::InvalidProfile);
        }
        let body = serde_json::to_vec(&patch).map_err(|_| Error::InvalidProfile)?;
        let _: serde::de::IgnoredAny = self
            .request_once("PATCH", PATCH_PATH.into(), Some(body))
            .await?;
        let saved = self.current_profile(user).await?;
        if patch.bio.is_some_and(|bio| bio != saved.bio)
            || patch.pronouns.is_some_and(|p| p != saved.pronouns)
            || patch
                .accent_color
                .is_some_and(|color| !saved.can_edit_accent_color || color != saved.accent_color)
        {
            return Err(Error::InvalidResponse);
        }
        Ok(saved)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::{Value, json};

    #[tokio::test]
    async fn profile_edit_reads_only_global_data_and_confirms_a_sparse_clear() {
        let initial = json!({
            "user": { "id": "42", "bio": "old", "accent_color": 0xff_ffff },
            "user_profile": { "pronouns": "they/them", "accent_color": 0x123456 }
        });
        let saved = json!({
            "user": { "id": "42", "bio": "old", "accent_color": 0x123456 },
            "user_profile": { "bio": "", "pronouns": "they/them", "accent_color": null }
        });
        let (client, transport) = client(vec![
            response(200, initial, &[]),
            response(200, saved["user_profile"].clone(), &[]),
            response(200, saved, &[]),
        ]);
        let initial = client.current_profile(42).await.unwrap();
        assert_eq!(initial.bio, "old");
        assert_eq!(initial.accent_color, Some(0x123456));
        let saved = client
            .modify_current_profile(
                42,
                AccountProfilePatch {
                    bio: Some(String::new()),
                    accent_color: Some(None),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        assert!(saved.bio.is_empty());
        assert_eq!(saved.pronouns, "they/them");
        assert!(saved.can_edit_accent_color);
        assert_eq!(saved.accent_color, None);

        let requests = transport.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        for index in [0, 2] {
            assert_eq!(requests[index].1.method, "GET");
            assert_eq!(
                requests[index].1.url,
                format!("https://discord.com/api/v9/users/42{READ_SUFFIX}")
            );
        }
        let patch = &requests[1].1;
        assert_eq!(patch.method, "PATCH");
        assert_eq!(patch.url, format!("https://discord.com/api/v9{PATCH_PATH}"));
        assert!(
            patch
                .headers
                .iter()
                .any(|header| header.name == "Authorization")
        );
        assert_eq!(
            serde_json::from_slice::<Value>(patch.body.as_deref().unwrap()).unwrap(),
            json!({"bio": "", "accent_color": null})
        );
    }

    #[tokio::test]
    async fn profile_edit_rejects_bad_reads_and_unconfirmed_writes() {
        let empty = json!({"user":{"id":"42"},"user_profile":{"pronouns":""}});
        let (client, transport) = client(vec![
            response(200, empty.clone(), &[]),
            response(200, json!({"user":{"id":"42"}}), &[]),
            response(
                200,
                json!({"user":{"id":"43"},"user_profile":{"pronouns":""}}),
                &[],
            ),
            response(
                200,
                json!({"user":{"id":"42"},"user_profile":{"pronouns":"","guild_id":"33"}}),
                &[],
            ),
            response(
                200,
                json!({"user":{"id":"42"},"user_profile":{"pronouns":""},"other":"x".repeat(MAX_PROFILE_RESPONSE)}),
                &[],
            ),
            response(200, json!({"pronouns":"new"}), &[]),
            response(200, empty, &[]),
            response(429, json!({"retry_after":0.01}), &[]),
        ]);
        let loaded = client.current_profile(42).await.unwrap();
        assert!(!loaded.can_edit_accent_color);
        for _ in 0..4 {
            assert!(matches!(
                client.current_profile(42).await,
                Err(Error::InvalidResponse)
            ));
        }
        for invalid in [
            AccountProfilePatch::default(),
            AccountProfilePatch {
                bio: Some("🦀".repeat(MAX_BIO + 1)),
                ..Default::default()
            },
            AccountProfilePatch {
                pronouns: Some("they\nthem".into()),
                ..Default::default()
            },
            AccountProfilePatch {
                accent_color: Some(Some(MAX_RGB + 1)),
                ..Default::default()
            },
        ] {
            assert!(matches!(
                client.modify_current_profile(42, invalid).await,
                Err(Error::InvalidProfile)
            ));
        }
        let pronunciation = || AccountProfilePatch {
            pronouns: Some("new".into()),
            ..Default::default()
        };
        assert!(matches!(
            client.modify_current_profile(42, pronunciation()).await,
            Err(Error::InvalidResponse)
        ));
        assert!(matches!(
            client.modify_current_profile(42, pronunciation()).await,
            Err(Error::RateLimited { .. })
        ));
        assert_eq!(transport.requests.lock().unwrap().len(), 8);
    }
}
