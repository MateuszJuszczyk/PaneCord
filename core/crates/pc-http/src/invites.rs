//! Channel and guild invites. See docs/invites.md.
use crate::{Error, HttpClient, MAX_INVITE_AGE_SECONDS, MAX_INVITE_USES};
use pc_model::Snowflake;

#[derive(Debug, thiserror::Error)]
pub enum InviteError {
    #[error("invalid invite input")]
    InvalidInput,
    #[error(transparent)]
    Http(#[from] Error),
}

/// One invite as the management routes return it. `uses` and `max_uses` are counts;
/// `max_uses` of zero means unlimited, and `max_age` of zero means the invite never
/// expires.
#[derive(Clone, Debug, PartialEq)]
pub struct ChannelInvite {
    pub code: String,
    pub guild_id: Option<Snowflake>,
    pub channel_id: Snowflake,
    pub inviter: Option<pc_model::User>,
    pub uses: u64,
    pub max_uses: u64,
    pub max_age: u64,
    pub temporary: bool,
    pub created_at: Option<String>,
    pub expires_at: Option<String>,
}

fn invite(value: &serde_json::Value) -> Option<ChannelInvite> {
    let text = |key: &str| {
        value
            .get(key)
            .and_then(serde_json::Value::as_str)
            .filter(|text| !text.is_empty())
            .map(str::to_owned)
    };
    let id = |key: &str| {
        value
            .get(key)
            .and_then(serde_json::Value::as_str)
            .and_then(|id| id.parse::<u64>().ok())
            .filter(|id| *id != 0)
            .map(Snowflake)
    };
    Some(ChannelInvite {
        code: text("code")?,
        guild_id: id("guild_id"),
        channel_id: id("channel_id")?,
        inviter: value
            .get("inviter")
            .and_then(|inviter| serde_json::from_value(inviter.clone()).ok()),
        uses: value
            .get("uses")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(0),
        max_uses: value
            .get("max_uses")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(0),
        max_age: value
            .get("max_age")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(0),
        temporary: value
            .get("temporary")
            .and_then(serde_json::Value::as_bool)
            .unwrap_or(false),
        created_at: text("created_at"),
        expires_at: text("expires_at"),
    })
}

fn invites(value: &serde_json::Value) -> Vec<ChannelInvite> {
    value
        .as_array()
        .map(|list| list.iter().filter_map(invite).collect())
        .unwrap_or_default()
}

fn validate(channel: u64, max_age: u32, max_uses: u32) -> Result<(), InviteError> {
    if channel == 0 || max_age > MAX_INVITE_AGE_SECONDS || max_uses > MAX_INVITE_USES {
        return Err(InviteError::InvalidInput);
    }
    Ok(())
}

impl HttpClient {
    /// Create one invite for a channel. `max_age` is in seconds and `max_uses` is a
    /// count; zero means never expires and unlimited respectively. `unique` asks Discord
    /// for a fresh code even when an equivalent invite already exists.
    pub async fn create_channel_invite(
        &self,
        channel: u64,
        max_age: u32,
        max_uses: u32,
        temporary: bool,
        unique: bool,
    ) -> Result<ChannelInvite, InviteError> {
        validate(channel, max_age, max_uses)?;
        let body = serde_json::json!({
            "max_age": max_age,
            "max_uses": max_uses,
            "temporary": temporary,
            "unique": unique,
        });
        let value: serde_json::Value = self
            .request(
                "POST",
                format!("/channels/{channel}/invites"),
                Some(body.to_string().into_bytes()),
            )
            .await?;
        invite(&value).ok_or(InviteError::Http(Error::InvalidResponse))
    }

    /// Every invite that points at one channel.
    pub async fn channel_invites(&self, channel: u64) -> Result<Vec<ChannelInvite>, InviteError> {
        if channel == 0 {
            return Err(InviteError::InvalidInput);
        }
        let value: serde_json::Value = self
            .request("GET", format!("/channels/{channel}/invites"), None)
            .await?;
        Ok(invites(&value))
    }

    /// Every invite in one guild.
    pub async fn guild_invites(&self, guild: u64) -> Result<Vec<ChannelInvite>, InviteError> {
        if guild == 0 {
            return Err(InviteError::InvalidInput);
        }
        let value: serde_json::Value = self
            .request("GET", format!("/guilds/{guild}/invites"), None)
            .await?;
        Ok(invites(&value))
    }

    /// Revoke one invite by its code.
    pub async fn delete_invite(&self, code: &str) -> Result<(), InviteError> {
        crate::validate_invite_code(code)?;
        let _: serde_json::Value = self
            .request("DELETE", format!("/invites/{code}"), None)
            .await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    fn one_invite() -> serde_json::Value {
        json!({
            "code": "abc123",
            "guild_id": "9",
            "channel_id": "5",
            "inviter": {"id": "1", "username": "jordan"},
            "uses": 2,
            "max_uses": 10,
            "max_age": 3600,
            "temporary": true,
            "created_at": "2026-11-19T10:00:00Z",
            "expires_at": "2026-11-19T11:00:00Z"
        })
    }

    #[tokio::test]
    async fn invite_management_uses_the_expected_wire_contract() {
        let (client, fake) = client(vec![
            response(200, one_invite(), &[]),
            response(200, json!([one_invite()]), &[]),
            response(200, json!([one_invite()]), &[]),
            response(200, json!(null), &[]),
        ]);
        let created = client
            .create_channel_invite(5, 3600, 10, true, true)
            .await
            .unwrap();
        assert_eq!(created.code, "abc123");
        assert_eq!(created.guild_id, Some(Snowflake(9)));
        assert_eq!(created.channel_id, Snowflake(5));
        assert_eq!(created.uses, 2);
        assert_eq!(created.max_uses, 10);
        assert_eq!(created.max_age, 3600);
        assert!(created.temporary);
        assert_eq!(created.inviter.as_ref().map(|u| u.id.0), Some(1));
        assert_eq!(client.channel_invites(5).await.unwrap().len(), 1);
        assert_eq!(client.guild_invites(9).await.unwrap().len(), 1);
        client.delete_invite("abc123").await.unwrap();
        let requests = fake.requests.lock().unwrap();
        assert_eq!(requests[0].1.method, "POST");
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/channels/5/invites"
        );
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].1.body.as_ref().unwrap())
                .unwrap(),
            json!({"max_age": 3600, "max_uses": 10, "temporary": true, "unique": true})
        );
        assert_eq!(
            requests[1].1.url,
            "https://discord.com/api/v9/channels/5/invites"
        );
        assert_eq!(
            requests[2].1.url,
            "https://discord.com/api/v9/guilds/9/invites"
        );
        assert_eq!(requests[3].1.method, "DELETE");
        assert_eq!(
            requests[3].1.url,
            "https://discord.com/api/v9/invites/abc123"
        );
    }

    #[tokio::test]
    async fn invite_input_is_validated_before_transport() {
        let (client, fake) = client(vec![]);
        assert!(matches!(
            client.create_channel_invite(0, 0, 0, false, false).await,
            Err(InviteError::InvalidInput)
        ));
        assert!(matches!(
            client
                .create_channel_invite(5, MAX_INVITE_AGE_SECONDS + 1, 0, false, false)
                .await,
            Err(InviteError::InvalidInput)
        ));
        assert!(matches!(
            client
                .create_channel_invite(5, 0, MAX_INVITE_USES + 1, false, false)
                .await,
            Err(InviteError::InvalidInput)
        ));
        assert!(matches!(
            client.channel_invites(0).await,
            Err(InviteError::InvalidInput)
        ));
        assert!(matches!(
            client.guild_invites(0).await,
            Err(InviteError::InvalidInput)
        ));
        assert!(matches!(
            client.delete_invite("x").await,
            Err(InviteError::Http(Error::InvalidInviteCode))
        ));
        assert!(fake.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn an_invite_without_a_code_or_channel_is_dropped() {
        let (client, _) = client(vec![response(
            200,
            json!([
                {"channel_id": "5"},
                {"code": "abc123"},
                {"code": "def456", "channel_id": "0"},
                {"code": "ghi789", "channel_id": "6", "guild_id": "not-a-number"}
            ]),
            &[],
        )]);
        let list = client.channel_invites(5).await.unwrap();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].code, "ghi789");
        assert_eq!(list[0].guild_id, None);
        assert_eq!(list[0].uses, 0);
        assert!(!list[0].temporary);
    }

    #[tokio::test]
    async fn a_create_without_a_code_is_an_invalid_response() {
        let (client, _) = client(vec![response(200, json!({"channel_id": "5"}), &[])]);
        assert!(matches!(
            client.create_channel_invite(5, 0, 0, false, false).await,
            Err(InviteError::Http(Error::InvalidResponse))
        ));
    }
}
