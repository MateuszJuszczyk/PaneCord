//! Voice regions and a channel's RTP region. See docs/voice-regions.md.
use crate::{Error, HttpClient};

/// One voice region. `id` is the token Discord puts in `rtc_region`; `name` is the label the
/// client shows. `optimal` marks the region Discord measured as closest to the account.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct VoiceRegion {
    pub id: String,
    pub name: String,
    pub optimal: bool,
    pub deprecated: bool,
    pub custom: bool,
    pub primary: bool,
}

/// A region id is a lowercase token that goes into a JSON body, so anything outside the set
/// Discord uses is refused rather than escaped.
pub(crate) fn validate_region(region: &str) -> Result<(), Error> {
    if region.is_empty()
        || region.len() > 64
        || !region
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
    {
        return Err(Error::InvalidName);
    }
    Ok(())
}

fn region(value: &serde_json::Value) -> Option<VoiceRegion> {
    let flag = |key: &str| {
        value
            .get(key)
            .and_then(serde_json::Value::as_bool)
            .unwrap_or(false)
    };
    Some(VoiceRegion {
        id: value.get("id")?.as_str()?.to_string(),
        name: value
            .get("name")
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default()
            .to_string(),
        optimal: flag("optimal"),
        deprecated: flag("deprecated"),
        custom: flag("custom"),
        primary: flag("primary"),
    })
}

fn regions(body: &serde_json::Value) -> Result<Vec<VoiceRegion>, Error> {
    let list = body.as_array().ok_or(Error::InvalidResponse)?;
    Ok(list.iter().filter_map(region).collect())
}

impl HttpClient {
    /// Every voice region Discord offers. A malformed entry is skipped rather than failing
    /// the whole read, since one bad row should not hide the rest.
    pub async fn voice_regions(&self) -> Result<Vec<VoiceRegion>, Error> {
        let body: serde_json::Value = self
            .request("GET", "/voice/regions".to_string(), None)
            .await?;
        regions(&body)
    }

    /// The regions a guild may pick from. Discord answers a subset of the global list, so a
    /// guild that restricts its regions does not offer the rest.
    pub async fn guild_voice_regions(&self, guild: u64) -> Result<Vec<VoiceRegion>, Error> {
        crate::validate_id(guild)?;
        let body: serde_json::Value = self
            .request("GET", format!("/guilds/{guild}/regions"), None)
            .await?;
        regions(&body)
    }

    /// Sets a channel's RTP region. `None` clears it, which lets Discord pick the closest
    /// region for each call; `Some` pins the channel to that region.
    pub async fn set_channel_region(
        &self,
        channel: u64,
        region: Option<&str>,
    ) -> Result<pc_model::Channel, Error> {
        crate::validate_id(channel)?;
        if let Some(region) = region {
            validate_region(region)?;
        }
        let mut body = serde_json::Map::new();
        body.insert(
            "rtc_region".into(),
            match region {
                Some(region) => serde_json::Value::String(region.to_string()),
                None => serde_json::Value::Null,
            },
        );
        self.request(
            "PATCH",
            format!("/channels/{channel}"),
            Some(serde_json::Value::Object(body).to_string().into_bytes()),
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    fn region_payload() -> serde_json::Value {
        json!([
            {"id": "us-east", "name": "US East", "optimal": true, "deprecated": false,
             "custom": false, "primary": true},
            {"id": "rotating", "name": "Rotating", "optimal": false, "deprecated": true,
             "custom": false, "primary": false},
            {"name": "no id"}
        ])
    }

    #[tokio::test]
    async fn reads_every_region_field_and_skips_a_row_without_an_id() {
        let (c, f) = client(vec![response(200, region_payload(), &[])]);
        let regions = c.voice_regions().await.unwrap();
        assert_eq!(regions.len(), 2);
        assert_eq!(
            regions[0],
            VoiceRegion {
                id: "us-east".into(),
                name: "US East".into(),
                optimal: true,
                deprecated: false,
                custom: false,
                primary: true,
            }
        );
        assert!(regions[1].deprecated);
        assert!(!regions[1].optimal);
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/voice/regions"
        );
        assert_eq!(requests[0].1.method, "GET");
    }

    #[tokio::test]
    async fn a_guild_reads_its_own_subset() {
        let (c, f) = client(vec![response(200, region_payload(), &[])]);
        let regions = c.guild_voice_regions(5).await.unwrap();
        assert_eq!(regions.len(), 2);
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/5/regions"
        );
    }

    #[tokio::test]
    async fn a_non_array_body_is_an_invalid_response() {
        let (c, _f) = client(vec![response(200, json!({"regions": []}), &[])]);
        assert!(matches!(
            c.voice_regions().await,
            Err(Error::InvalidResponse)
        ));
    }

    #[tokio::test]
    async fn setting_a_region_sends_only_that_field() {
        let (c, f) = client(vec![response(
            200,
            json!({"id": "5", "type": 2, "guild_id": "1", "name": "Voice", "rtc_region": "us-east"}),
            &[],
        )]);
        let channel = c.set_channel_region(5, Some("us-east")).await.unwrap();
        assert_eq!(channel.id, pc_model::Snowflake(5));
        let requests = f.requests.lock().unwrap();
        assert_eq!(requests[0].1.url, "https://discord.com/api/v9/channels/5");
        assert_eq!(requests[0].1.method, "PATCH");
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        assert_eq!(body, json!({"rtc_region": "us-east"}));
    }

    #[tokio::test]
    async fn clearing_a_region_sends_an_explicit_null() {
        let (c, f) = client(vec![response(
            200,
            json!({"id": "5", "type": 2, "guild_id": "1", "name": "Voice"}),
            &[],
        )]);
        c.set_channel_region(5, None).await.unwrap();
        let requests = f.requests.lock().unwrap();
        let body: serde_json::Value =
            serde_json::from_slice(requests[0].1.body.as_deref().unwrap()).unwrap();
        // An absent key would leave the region alone, so clearing has to send null.
        assert_eq!(body, json!({"rtc_region": null}));
    }

    #[tokio::test]
    async fn rejects_a_zero_channel_or_an_unsafe_region_before_the_transport() {
        let (c, f) = client(vec![]);
        assert!(matches!(
            c.set_channel_region(0, Some("us-east")).await,
            Err(Error::InvalidId)
        ));
        for region in ["", "US-East", "us east", "us/east", "us_east"] {
            assert!(matches!(
                c.set_channel_region(5, Some(region)).await,
                Err(Error::InvalidName)
            ));
        }
        assert!(
            c.set_channel_region(5, Some(&"a".repeat(65)))
                .await
                .is_err()
        );
        assert!(f.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn rejects_a_zero_guild_before_the_transport() {
        let (c, f) = client(vec![]);
        assert!(matches!(
            c.guild_voice_regions(0).await,
            Err(Error::InvalidId)
        ));
        assert!(f.requests.lock().unwrap().is_empty());
    }
}
