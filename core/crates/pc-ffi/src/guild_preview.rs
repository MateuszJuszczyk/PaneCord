use crate::*;

/// One emoji in a guild preview. A unicode emoji carries no id, so both fields stay
/// optional.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct PreviewEmojiView {
    pub id: Option<u64>,
    pub name: Option<String>,
    pub animated: bool,
    pub available: bool,
}

/// One sticker in a guild preview. `format_type` is Discord's small enum (1 PNG, 2 APNG,
/// 3 Lottie, 4 GIF).
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct PreviewStickerView {
    pub id: u64,
    pub name: String,
    pub description: Option<String>,
    pub tags: Option<String>,
    pub format_type: Option<u64>,
    pub available: bool,
}

/// A guild's public preview, readable for a guild the account is not in.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct GuildPreviewView {
    pub id: u64,
    pub name: String,
    pub icon: Option<String>,
    pub splash: Option<String>,
    pub discovery_splash: Option<String>,
    pub description: Option<String>,
    pub features: Vec<String>,
    pub emojis: Vec<PreviewEmojiView>,
    pub stickers: Vec<PreviewStickerView>,
    pub approximate_member_count: Option<u64>,
    pub approximate_presence_count: Option<u64>,
}

fn project_preview(value: pc_http::guild_preview::GuildPreview) -> GuildPreviewView {
    GuildPreviewView {
        id: value.id.0,
        name: value.name,
        icon: value.icon,
        splash: value.splash,
        discovery_splash: value.discovery_splash,
        description: value.description,
        features: value.features,
        emojis: value
            .emojis
            .into_iter()
            .map(|emoji| PreviewEmojiView {
                id: emoji.id.map(|id| id.0),
                name: emoji.name,
                animated: emoji.animated,
                available: emoji.available,
            })
            .collect(),
        stickers: value
            .stickers
            .into_iter()
            .map(|sticker| PreviewStickerView {
                id: sticker.id.0,
                name: sticker.name,
                description: sticker.description,
                tags: sticker.tags,
                format_type: sticker.format_type,
                available: sticker.available,
            })
            .collect(),
        approximate_member_count: value.approximate_member_count,
        approximate_presence_count: value.approximate_presence_count,
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// A guild's public preview, or `None` when the guild is not previewable.
    pub async fn guild_preview(&self, guild: u64) -> Result<Option<GuildPreviewView>, CoreError> {
        let rest = self.rest_client()?;
        let hub = self.hub.clone();
        rt().spawn(async move {
            rest.guild_preview(guild)
                .await
                .map(|preview| preview.map(project_preview))
                .map_err(|e| rest_error(e, &hub))
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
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
            unreachable!("offline preview fixture must not connect")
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

    struct PreviewHttp {
        status: u16,
        requests: Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for PreviewHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let value = serde_json::json!({
                "id": "197038439483310086",
                "name": "Discord Testers",
                "icon": "abc",
                "description": "The official place to report bugs.",
                "features": ["DISCOVERABLE"],
                "approximate_member_count": 60814,
                "approximate_presence_count": 20005,
                "emojis": [
                    {"id": "1234", "name": "wave", "animated": true, "available": true},
                    {"id": null, "name": "smile"}
                ],
                "stickers": [
                    {"id": "5678", "name": "hello", "tags": "wave",
                     "format_type": 1, "available": true}
                ]
            });
            self.requests.lock().unwrap().push(request);
            Ok(HttpResponse {
                status: self.status,
                headers: vec![],
                body: serde_json::to_vec(&value).unwrap(),
            })
        }
    }

    #[tokio::test]
    async fn preview_projects_every_field() {
        let http = Arc::new(PreviewHttp {
            status: 200,
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        let preview = client
            .guild_preview(197038439483310086)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(preview.id, 197038439483310086);
        assert_eq!(preview.name, "Discord Testers");
        assert_eq!(preview.icon.as_deref(), Some("abc"));
        assert_eq!(preview.splash, None);
        assert_eq!(preview.features, vec!["DISCOVERABLE"]);
        assert_eq!(preview.approximate_member_count, Some(60814));
        assert_eq!(preview.approximate_presence_count, Some(20005));
        assert_eq!(
            preview.emojis,
            vec![
                PreviewEmojiView {
                    id: Some(1234),
                    name: Some("wave".into()),
                    animated: true,
                    available: true,
                },
                PreviewEmojiView {
                    id: None,
                    name: Some("smile".into()),
                    animated: false,
                    available: false,
                },
            ]
        );
        assert_eq!(
            preview.stickers,
            vec![PreviewStickerView {
                id: 5678,
                name: "hello".into(),
                description: None,
                tags: Some("wave".into()),
                format_type: Some(1),
                available: true,
            }]
        );
        let requests = http.requests.lock().unwrap();
        assert_eq!(
            requests[0].url,
            "https://discord.com/api/v9/guilds/197038439483310086/preview"
        );
    }

    #[tokio::test]
    async fn a_missing_guild_projects_to_none() {
        let http = Arc::new(PreviewHttp {
            status: 404,
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http, Arc::new(Ws));
        assert_eq!(client.guild_preview(5).await.unwrap(), None);
    }

    #[tokio::test]
    async fn a_zero_guild_is_rejected_before_the_transport() {
        let http = Arc::new(PreviewHttp {
            status: 200,
            requests: Mutex::new(vec![]),
        });
        let client = client_with_http(http.clone(), Arc::new(Ws));
        assert!(client.guild_preview(0).await.is_err());
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
