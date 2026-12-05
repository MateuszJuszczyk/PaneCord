//! Server settings. See docs/guild-settings.md.
use crate::*;

/// One server's settings, as the gateway and the settings route report them. Every
/// field is optional because a guild payload may omit any of them.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct GuildSettingsView {
    pub id: u64,
    pub name: String,
    pub owner_id: Option<u64>,
    pub icon_url: Option<String>,
    pub banner_url: Option<String>,
    pub splash_url: Option<String>,
    pub description: Option<String>,
    /// 0 none, 1 low, 2 medium, 3 high, 4 highest.
    pub verification_level: Option<u8>,
    /// 0 all messages, 1 only mentions.
    pub default_message_notifications: Option<u8>,
    /// 0 disabled, 1 members without roles, 2 all members.
    pub explicit_content_filter: Option<u8>,
    pub afk_channel_id: Option<u64>,
    pub afk_timeout: Option<u32>,
    pub system_channel_id: Option<u64>,
    /// Bit 0 suppresses join notifications, bit 1 boost notifications.
    pub system_channel_flags: Option<u8>,
    /// 0 none, 1 elevated.
    pub mfa_level: Option<u8>,
    pub preferred_locale: Option<String>,
    pub features: Vec<String>,
}

/// One server-settings update. Only the supplied fields change; the `clear_` flags
/// exist because a UniFFI record cannot express a doubly optional field.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct GuildPatchView {
    pub name: Option<String>,
    /// A base64 data URI.
    pub icon: Option<String>,
    pub clear_icon: bool,
    pub banner: Option<String>,
    pub clear_banner: bool,
    pub splash: Option<String>,
    pub clear_splash: bool,
    pub description: Option<String>,
    pub clear_description: bool,
    pub verification_level: Option<u8>,
    pub default_message_notifications: Option<u8>,
    pub explicit_content_filter: Option<u8>,
    pub afk_channel_id: Option<u64>,
    pub clear_afk_channel: bool,
    pub afk_timeout: Option<u32>,
    pub system_channel_id: Option<u64>,
    pub clear_system_channel: bool,
    pub system_channel_flags: Option<u8>,
    pub mfa_level: Option<u8>,
    pub preferred_locale: Option<String>,
}

/// A doubly optional field: the clear flag wins, then the value, then "leave alone".
fn clearing<T>(value: Option<T>, clear: bool) -> Option<Option<T>> {
    if clear { Some(None) } else { value.map(Some) }
}

fn guild_patch(view: GuildPatchView) -> pc_http::GuildPatch {
    pc_http::GuildPatch {
        name: view.name,
        icon: clearing(view.icon, view.clear_icon),
        banner: clearing(view.banner, view.clear_banner),
        splash: clearing(view.splash, view.clear_splash),
        description: clearing(view.description, view.clear_description),
        verification_level: view.verification_level,
        default_message_notifications: view.default_message_notifications,
        explicit_content_filter: view.explicit_content_filter,
        afk_channel_id: clearing(view.afk_channel_id, view.clear_afk_channel),
        afk_timeout: view.afk_timeout,
        system_channel_id: clearing(view.system_channel_id, view.clear_system_channel),
        system_channel_flags: view.system_channel_flags,
        mfa_level: view.mfa_level,
        preferred_locale: view.preferred_locale,
    }
}

/// A guild asset hash becomes a CDN URL; anything that is not a hash is dropped.
fn guild_asset(kind: &str, guild: u64, hash: Option<&str>) -> Option<String> {
    let hash = hash.filter(|h| asset_hash(h))?;
    Some(format!(
        "https://cdn.discordapp.com/{kind}/{guild}/{hash}.webp?size=256"
    ))
}

fn project_guild_settings(
    snapshot: &pc_account::AccountSnapshot,
    guild: u64,
) -> Option<GuildSettingsView> {
    let stored = snapshot.guilds.get(&guild.to_string())?;
    Some(GuildSettingsView {
        id: guild,
        name: stored.name.clone().unwrap_or_default(),
        owner_id: stored.owner_id.as_deref().and_then(|id| id.parse().ok()),
        icon_url: guild_asset("icons", guild, stored.icon.as_deref()),
        banner_url: guild_asset("banners", guild, stored.banner.as_deref()),
        splash_url: guild_asset("splashes", guild, stored.splash.as_deref()),
        description: stored.description.clone(),
        verification_level: stored.verification_level.map(|v| v as u8),
        default_message_notifications: stored.default_message_notifications.map(|v| v as u8),
        explicit_content_filter: stored.explicit_content_filter.map(|v| v as u8),
        afk_channel_id: stored
            .afk_channel_id
            .as_deref()
            .and_then(|id| id.parse().ok()),
        afk_timeout: stored.afk_timeout.map(|v| v as u32),
        system_channel_id: stored
            .system_channel_id
            .as_deref()
            .and_then(|id| id.parse().ok()),
        system_channel_flags: stored.system_channel_flags.map(|v| v as u8),
        mfa_level: stored.mfa_level.map(|v| v as u8),
        preferred_locale: stored.preferred_locale.clone(),
        features: stored.features.clone().unwrap_or_default(),
    })
}

#[uniffi::export]
impl PaneClient {
    /// The server settings the account already knows, or nil for a guild it has never
    /// seen. This reads the projection, so it never touches the network.
    pub fn guild_settings(&self, guild: u64) -> Option<GuildSettingsView> {
        self.account
            .with_snapshot(|s| project_guild_settings(s, guild))
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Update only the supplied server settings and fold the answer into the account.
    pub async fn modify_guild(
        &self,
        guild: u64,
        patch: GuildPatchView,
    ) -> Result<GuildSettingsView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let account = self.account.clone();
        rt().spawn(async move {
            let value = rest
                .modify_guild(guild, guild_patch(patch))
                .await
                .map_err(|error| rest_error(error, &changes))?;
            account
                .apply_dispatch("GUILD_UPDATE", value)
                .map_err(|_| CoreError::InvalidState {
                    message: "invalid guild settings response".into(),
                })?;
            changes.push(pc_store::Change::AccountInvalidated);
            account
                .with_snapshot(|s| project_guild_settings(s, guild))
                .ok_or(CoreError::InvalidState {
                    message: "invalid guild settings response".into(),
                })
        })
        .await
        .map_err(|_| CoreError::Cancelled)?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    /// Answers the PATCH with the guild the request asked for, so the fold is observable.
    struct SettingsHttp {
        requests: Mutex<Vec<HttpRequest>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for SettingsHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let body: serde_json::Value = request
                .body
                .as_ref()
                .and_then(|b| serde_json::from_slice(b).ok())
                .unwrap_or(serde_json::json!({}));
            let mut guild = serde_json::json!({
                "id": "5",
                "name": "Server",
                "owner_id": "1",
                "icon": "abc",
                "banner": "def",
                "splash": "ghi",
                "description": "A place",
                "verification_level": 2,
                "default_message_notifications": 1,
                "explicit_content_filter": 2,
                "afk_channel_id": "7",
                "afk_timeout": 300,
                "system_channel_id": "8",
                "system_channel_flags": 3,
                "mfa_level": 1,
                "preferred_locale": "en-GB",
                "features": ["COMMUNITY"]
            });
            if let (Some(target), Some(source)) = (guild.as_object_mut(), body.as_object()) {
                for (key, value) in source {
                    // Discord turns an uploaded image into a hash; the fixture does the same
                    // so the projection has something it can build a URL from.
                    let value = match value.as_str() {
                        Some(text) if text.starts_with("data:") => {
                            serde_json::json!(format!("{key}hash"))
                        }
                        _ => value.clone(),
                    };
                    target.insert(key.clone(), value);
                }
            }
            self.requests.lock().unwrap().push(request);
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&guild).unwrap(),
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
            unreachable!("offline guild settings fixture must not connect")
        }
    }

    fn client_with(http: Arc<dyn HttpTransport>) -> Arc<PaneClient> {
        let client = PaneClient::new(
            ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            http,
            Arc::new(Ws),
        );
        *client.rest.lock().unwrap() = Some(Arc::new(pc_http::HttpClient::new(
            client.http.clone(),
            "fixture-token".into(),
        )));
        client
    }

    /// A client whose account already knows guild 5.
    fn seeded_client(http: Arc<dyn HttpTransport>) -> Arc<PaneClient> {
        let client = client_with(http);
        client
            .account
            .apply_ready(serde_json::json!({
                "user": {"id": "1", "username": "me"},
                "guilds": [{
                    "id": "5", "name": "Server", "owner_id": "1",
                    "icon": "abc", "banner": "def", "splash": "ghi",
                    "description": "A place",
                    "verification_level": 2, "default_message_notifications": 1,
                    "explicit_content_filter": 2, "afk_channel_id": "7",
                    "afk_timeout": 300, "system_channel_id": "8",
                    "system_channel_flags": 3, "mfa_level": 1,
                    "preferred_locale": "en-GB", "features": ["COMMUNITY"]
                }]
            }))
            .unwrap();
        client
    }

    #[test]
    fn the_projection_carries_every_setting_and_builds_the_asset_urls() {
        let client = seeded_client(Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
        }));
        let settings = client.guild_settings(5).unwrap();
        assert_eq!(settings.id, 5);
        assert_eq!(settings.name, "Server");
        assert_eq!(settings.owner_id, Some(1));
        assert_eq!(
            settings.icon_url.as_deref(),
            Some("https://cdn.discordapp.com/icons/5/abc.webp?size=256")
        );
        assert_eq!(
            settings.banner_url.as_deref(),
            Some("https://cdn.discordapp.com/banners/5/def.webp?size=256")
        );
        assert_eq!(
            settings.splash_url.as_deref(),
            Some("https://cdn.discordapp.com/splashes/5/ghi.webp?size=256")
        );
        assert_eq!(settings.description.as_deref(), Some("A place"));
        assert_eq!(settings.verification_level, Some(2));
        assert_eq!(settings.default_message_notifications, Some(1));
        assert_eq!(settings.explicit_content_filter, Some(2));
        assert_eq!(settings.afk_channel_id, Some(7));
        assert_eq!(settings.afk_timeout, Some(300));
        assert_eq!(settings.system_channel_id, Some(8));
        assert_eq!(settings.system_channel_flags, Some(3));
        assert_eq!(settings.mfa_level, Some(1));
        assert_eq!(settings.preferred_locale.as_deref(), Some("en-GB"));
        assert_eq!(settings.features, vec!["COMMUNITY".to_owned()]);
    }

    #[test]
    fn an_unknown_guild_projects_nothing() {
        let client = seeded_client(Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
        }));
        assert!(client.guild_settings(9).is_none());
    }

    #[test]
    fn a_non_hash_asset_is_dropped_rather_than_turned_into_a_url() {
        let client = client_with(Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
        }));
        client
            .account
            .apply_ready(serde_json::json!({
                "user": {"id": "1"},
                "guilds": [{"id": "5", "name": "Server", "icon": "not a hash", "banner": ""}]
            }))
            .unwrap();
        let settings = client.guild_settings(5).unwrap();
        assert_eq!(settings.icon_url, None);
        assert_eq!(settings.banner_url, None);
    }

    #[tokio::test]
    async fn a_patch_sends_only_the_supplied_fields_and_folds_the_answer() {
        let http = Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
        });
        let client = seeded_client(http.clone());
        let updated = client
            .modify_guild(
                5,
                GuildPatchView {
                    name: Some("Renamed".into()),
                    banner: Some("data:image/png;base64,AAA".into()),
                    clear_splash: true,
                    afk_channel_id: Some(9),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        assert_eq!(updated.name, "Renamed");
        assert_eq!(
            updated.banner_url.as_deref(),
            Some("https://cdn.discordapp.com/banners/5/bannerhash.webp?size=256")
        );
        assert_eq!(updated.splash_url, None);
        assert_eq!(updated.afk_channel_id, Some(9));
        // A field the patch did not mention survives the fold.
        assert_eq!(updated.verification_level, Some(2));
        assert_eq!(updated.preferred_locale.as_deref(), Some("en-GB"));

        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 1);
        assert_eq!(requests[0].method, "PATCH");
        assert!(requests[0].url.ends_with("/guilds/5"));
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({
                "name": "Renamed",
                "banner": "data:image/png;base64,AAA",
                "splash": null,
                "afk_channel_id": "9"
            })
        );
    }

    #[tokio::test]
    async fn a_clear_flag_wins_over_a_supplied_value() {
        let http = Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
        });
        let client = seeded_client(http.clone());
        client
            .modify_guild(
                5,
                GuildPatchView {
                    icon: Some("data:image/png;base64,AAA".into()),
                    clear_icon: true,
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        let requests = http.requests.lock().unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(requests[0].body.as_ref().unwrap())
                .unwrap(),
            serde_json::json!({"icon": null})
        );
    }

    #[tokio::test]
    async fn an_empty_patch_is_rejected_before_the_transport() {
        let http = Arc::new(SettingsHttp {
            requests: Mutex::new(vec![]),
        });
        let client = seeded_client(http.clone());
        assert!(
            client
                .modify_guild(5, GuildPatchView::default())
                .await
                .is_err()
        );
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
