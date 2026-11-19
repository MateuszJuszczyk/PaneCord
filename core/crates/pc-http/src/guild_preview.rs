//! The public preview of a guild. See docs/guild-preview.md.
use crate::{Error, HttpClient};

/// One emoji the preview lists. A guild emoji always has an id, but a unicode emoji in the
/// same array does not, so both fields stay optional rather than failing the read.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PreviewEmoji {
    pub id: Option<pc_model::Snowflake>,
    pub name: Option<String>,
    pub animated: bool,
    pub available: bool,
}

/// One sticker the preview lists. `format_type` is Discord's small enum (1 PNG, 2 APNG,
/// 3 Lottie, 4 GIF), kept as a number because the client renders what it can.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PreviewSticker {
    pub id: pc_model::Snowflake,
    pub name: String,
    pub description: Option<String>,
    pub tags: Option<String>,
    pub format_type: Option<u64>,
    pub available: bool,
}

/// A guild's public preview. Discord answers this for a guild the account is not in, as
/// long as the guild is discoverable, so it is the only way to look before joining.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct GuildPreview {
    pub id: pc_model::Snowflake,
    pub name: String,
    pub icon: Option<String>,
    pub splash: Option<String>,
    pub discovery_splash: Option<String>,
    pub description: Option<String>,
    pub features: Vec<String>,
    pub emojis: Vec<PreviewEmoji>,
    pub stickers: Vec<PreviewSticker>,
    pub approximate_member_count: Option<u64>,
    pub approximate_presence_count: Option<u64>,
}

fn text(value: &serde_json::Value, key: &str) -> Option<String> {
    value
        .get(key)
        .and_then(serde_json::Value::as_str)
        .map(str::to_string)
}

fn flag(value: &serde_json::Value, key: &str) -> bool {
    value
        .get(key)
        .and_then(serde_json::Value::as_bool)
        .unwrap_or(false)
}

fn emoji(value: &serde_json::Value) -> PreviewEmoji {
    PreviewEmoji {
        id: value
            .get("id")
            .and_then(serde_json::Value::as_str)
            .and_then(|id| id.parse::<u64>().ok())
            .map(pc_model::Snowflake),
        name: text(value, "name"),
        animated: flag(value, "animated"),
        available: flag(value, "available"),
    }
}

/// A sticker without an id or a name cannot be rendered or identified, so it is skipped.
fn sticker(value: &serde_json::Value) -> Option<PreviewSticker> {
    Some(PreviewSticker {
        id: pc_model::Snowflake(value.get("id")?.as_str()?.parse::<u64>().ok()?),
        name: text(value, "name")?,
        description: text(value, "description"),
        tags: text(value, "tags"),
        format_type: value.get("format_type").and_then(serde_json::Value::as_u64),
        available: flag(value, "available"),
    })
}

fn preview(value: &serde_json::Value) -> Option<GuildPreview> {
    Some(GuildPreview {
        id: pc_model::Snowflake(value.get("id")?.as_str()?.parse::<u64>().ok()?),
        name: text(value, "name")?,
        icon: text(value, "icon"),
        splash: text(value, "splash"),
        discovery_splash: text(value, "discovery_splash"),
        description: text(value, "description"),
        features: value
            .get("features")
            .and_then(serde_json::Value::as_array)
            .map(|list| {
                list.iter()
                    .filter_map(serde_json::Value::as_str)
                    .map(str::to_string)
                    .collect()
            })
            .unwrap_or_default(),
        emojis: value
            .get("emojis")
            .and_then(serde_json::Value::as_array)
            .map(|list| list.iter().map(emoji).collect())
            .unwrap_or_default(),
        stickers: value
            .get("stickers")
            .and_then(serde_json::Value::as_array)
            .map(|list| list.iter().filter_map(sticker).collect())
            .unwrap_or_default(),
        approximate_member_count: value
            .get("approximate_member_count")
            .and_then(serde_json::Value::as_u64),
        approximate_presence_count: value
            .get("approximate_presence_count")
            .and_then(serde_json::Value::as_u64),
    })
}

impl HttpClient {
    /// A guild's public preview, or `None` when the guild is not previewable — Discord
    /// answers 404 for a guild that is not discoverable and for one that does not exist,
    /// and the two are not distinguishable from here.
    pub async fn guild_preview(&self, guild: u64) -> Result<Option<GuildPreview>, Error> {
        crate::validate_id(guild)?;
        let body = crate::not_found_is_none(
            self.request("GET", format!("/guilds/{guild}/preview"), None)
                .await,
        )?;
        match body {
            None => Ok(None),
            Some(value) => preview(&value).map(Some).ok_or(Error::InvalidResponse),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::{client, response};
    use serde_json::json;

    fn payload() -> serde_json::Value {
        json!({
            "id": "197038439483310086",
            "name": "Discord Testers",
            "icon": "f64c9f81bb0d4ee969aaf7b4a5a6f40a",
            "splash": null,
            "discovery_splash": "1c9d5e1b1a1a4a1e8f0e0d0c0b0a0908",
            "description": "The official place to report bugs.",
            "features": ["DISCOVERABLE", "COMMUNITY"],
            "approximate_member_count": 60814,
            "approximate_presence_count": 20005,
            "emojis": [
                {"id": "1234", "name": "wave", "animated": true, "available": true},
                {"id": null, "name": "smile", "animated": false, "available": true}
            ],
            "stickers": [
                {"id": "5678", "name": "hello", "description": "a wave",
                 "tags": "wave", "format_type": 1, "available": true},
                {"name": "no id", "format_type": 1}
            ]
        })
    }

    #[tokio::test]
    async fn reads_every_preview_field() {
        let (c, f) = client(vec![response(200, payload(), &[])]);
        let preview = c.guild_preview(197038439483310086).await.unwrap().unwrap();
        assert_eq!(preview.id, pc_model::Snowflake(197038439483310086));
        assert_eq!(preview.name, "Discord Testers");
        assert_eq!(
            preview.icon.as_deref(),
            Some("f64c9f81bb0d4ee969aaf7b4a5a6f40a")
        );
        assert_eq!(preview.splash, None);
        assert_eq!(
            preview.discovery_splash.as_deref(),
            Some("1c9d5e1b1a1a4a1e8f0e0d0c0b0a0908")
        );
        assert_eq!(
            preview.description.as_deref(),
            Some("The official place to report bugs.")
        );
        assert_eq!(preview.features, vec!["DISCOVERABLE", "COMMUNITY"]);
        assert_eq!(preview.approximate_member_count, Some(60814));
        assert_eq!(preview.approximate_presence_count, Some(20005));
        assert_eq!(preview.emojis.len(), 2);
        assert_eq!(preview.emojis[0].id, Some(pc_model::Snowflake(1234)));
        assert!(preview.emojis[0].animated);
        // A unicode emoji carries no id, and that is not an error.
        assert_eq!(preview.emojis[1].id, None);
        assert_eq!(preview.emojis[1].name.as_deref(), Some("smile"));
        // The sticker without an id is skipped, the valid one is kept.
        assert_eq!(preview.stickers.len(), 1);
        assert_eq!(preview.stickers[0].id, pc_model::Snowflake(5678));
        assert_eq!(preview.stickers[0].format_type, Some(1));
        let requests = f.requests.lock().unwrap();
        assert_eq!(
            requests[0].1.url,
            "https://discord.com/api/v9/guilds/197038439483310086/preview"
        );
        assert_eq!(requests[0].1.method, "GET");
    }

    #[tokio::test]
    async fn a_missing_guild_is_none_rather_than_an_error() {
        let (c, _f) = client(vec![response(
            404,
            json!({"message": "Unknown Guild"}),
            &[],
        )]);
        assert_eq!(c.guild_preview(5).await.unwrap(), None);
    }

    #[tokio::test]
    async fn a_body_without_an_id_or_name_is_an_invalid_response() {
        let (c, _f) = client(vec![response(200, json!({"name": "no id"}), &[])]);
        assert!(matches!(
            c.guild_preview(5).await,
            Err(Error::InvalidResponse)
        ));
        let (c, _f) = client(vec![response(200, json!({"id": "5"}), &[])]);
        assert!(matches!(
            c.guild_preview(5).await,
            Err(Error::InvalidResponse)
        ));
    }

    #[tokio::test]
    async fn absent_optional_arrays_and_counts_stay_empty() {
        let (c, _f) = client(vec![response(200, json!({"id": "5", "name": "Bare"}), &[])]);
        let preview = c.guild_preview(5).await.unwrap().unwrap();
        assert!(preview.features.is_empty());
        assert!(preview.emojis.is_empty());
        assert!(preview.stickers.is_empty());
        assert_eq!(preview.approximate_member_count, None);
        assert_eq!(preview.icon, None);
    }

    #[tokio::test]
    async fn rejects_a_zero_guild_before_the_transport() {
        let (c, f) = client(vec![]);
        assert!(matches!(c.guild_preview(0).await, Err(Error::InvalidId)));
        assert!(f.requests.lock().unwrap().is_empty());
    }
}
