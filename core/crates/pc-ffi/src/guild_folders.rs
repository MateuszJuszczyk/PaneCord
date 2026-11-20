//! Writing the account's server folders. See docs/guild-folders.md.
use crate::*;

/// One entry of the guild rail: a folder when `id` is set, otherwise a single server
/// shown outside any folder.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildFolderView {
    pub id: Option<u64>,
    pub guild_ids: Vec<u64>,
    pub name: Option<String>,
    pub color: Option<u32>,
}

/// The whole rail layout, in the order it is drawn.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct GuildFolderLayoutView {
    pub folders: Vec<GuildFolderView>,
    /// Discord's data version for the entire settings blob, not a folder version. A save
    /// sends it back so Discord can refuse a write built on a stale read.
    pub version: u64,
}

fn project_layout(layout: pc_http::guild_folders::GuildFolderLayout) -> GuildFolderLayoutView {
    GuildFolderLayoutView {
        folders: layout
            .folders
            .into_iter()
            .map(|folder| GuildFolderView {
                id: folder.id,
                guild_ids: folder.guild_ids,
                name: folder.name,
                color: folder.color,
            })
            .collect(),
        version: layout.version,
    }
}

fn unproject_entry(folder: GuildFolderView) -> pc_http::guild_folders::GuildFolderEntry {
    pc_http::guild_folders::GuildFolderEntry {
        id: folder.id,
        guild_ids: folder.guild_ids,
        name: folder.name,
        color: folder.color,
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// The account's server folders, read from the settings blob rather than from the
    /// gateway, so a folder edited on another device is visible without a reconnect.
    pub async fn guild_folders(&self) -> Result<GuildFolderLayoutView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.guild_folder_layout()
                .await
                .map(project_layout)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::InvalidState {
            message: "folder read did not finish".into(),
        })?
    }

    /// Replace the folder entries, keeping every other account setting.
    ///
    /// `base` is the layout the caller edited. The save re-reads the blob first and
    /// refuses when the folders moved since, so a stale edit cannot overwrite a change
    /// made elsewhere. The returned layout is what Discord confirmed.
    pub async fn save_guild_folders(
        &self,
        base: GuildFolderLayoutView,
        folders: Vec<GuildFolderView>,
    ) -> Result<GuildFolderLayoutView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let next = pc_http::guild_folders::GuildFolderLayout {
            folders: folders.into_iter().map(unproject_entry).collect(),
            version: base.version,
        };
        let base = pc_http::guild_folders::GuildFolderLayout {
            folders: base.folders.into_iter().map(unproject_entry).collect(),
            version: base.version,
        };
        rt().spawn(async move {
            rest.save_guild_folder_layout(&base, next)
                .await
                .map(project_layout)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::InvalidState {
            message: "folder save did not finish".into(),
        })?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{Engine as _, engine::general_purpose::STANDARD};
    use std::sync::Mutex;

    fn varint(mut value: u64, out: &mut Vec<u8>) {
        while value >= 128 {
            out.push(value as u8 | 0x80);
            value >>= 7;
        }
        out.push(value as u8);
    }

    fn message(number: u64, value: &[u8], out: &mut Vec<u8>) {
        varint(number << 3 | 2, out);
        varint(value.len() as u64, out);
        out.extend_from_slice(value);
    }

    fn integer_wrapper(number: u64, value: u64, out: &mut Vec<u8>) {
        let mut wrapper = vec![8];
        varint(value, &mut wrapper);
        message(number, &wrapper, out);
    }

    fn entry(id: u64, guilds: &[u64], name: &str) -> Vec<u8> {
        let mut entry = Vec::new();
        let ids: Vec<u8> = guilds.iter().flat_map(|id| id.to_le_bytes()).collect();
        message(1, &ids, &mut entry);
        integer_wrapper(2, id, &mut entry);
        let mut wrapper = Vec::new();
        message(1, name.as_bytes(), &mut wrapper);
        message(3, &wrapper, &mut entry);
        entry
    }

    /// A settings blob carrying one folder, so a save has something to replace.
    fn blob(version: u64, entries: &[Vec<u8>]) -> Vec<u8> {
        let mut wire = vec![10, 2, 24, version as u8];
        let mut subtree = Vec::new();
        for entry in entries {
            message(1, entry, &mut subtree);
        }
        message(14, &subtree, &mut wire);
        wire
    }

    struct FoldersHttp {
        requests: Mutex<Vec<HttpRequest>>,
        wire: Mutex<Vec<u8>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for FoldersHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let method = request.method.clone();
            let body = request.body.clone();
            self.requests.lock().unwrap().push(request);
            if method == "PATCH" {
                let body: serde_json::Value =
                    serde_json::from_slice(body.as_ref().unwrap()).unwrap();
                let patch = STANDARD.decode(body["settings"].as_str().unwrap()).unwrap();
                let mut wire = self.wire.lock().unwrap();
                // Keep the version field and swap in the patched folder subtree.
                wire.truncate(4);
                wire.extend(patch);
            }
            let value = serde_json::json!({
                "settings": STANDARD.encode(self.wire.lock().unwrap().as_slice()),
                "out_of_date": false,
            });
            Ok(HttpResponse {
                status: 200,
                headers: vec![],
                body: serde_json::to_vec(&value).unwrap(),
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
            unreachable!("offline folder fixture must not connect")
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

    #[tokio::test]
    async fn folders_round_trip_through_the_settings_blob() {
        let http = Arc::new(FoldersHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, &[entry(5, &[1, 2], "Projects")])),
        });
        let client = client_with(http.clone());
        let base = client.guild_folders().await.unwrap();
        assert_eq!(base.version, 9);
        assert_eq!(
            base.folders,
            vec![GuildFolderView {
                id: Some(5),
                guild_ids: vec![1, 2],
                name: Some("Projects".into()),
                color: None,
            }]
        );

        let saved = client
            .save_guild_folders(
                base.clone(),
                vec![GuildFolderView {
                    id: Some(5),
                    guild_ids: vec![1, 2],
                    name: Some("Work".into()),
                    color: Some(0x0058_65f2),
                }],
            )
            .await
            .unwrap();
        assert_eq!(saved.version, 9);
        assert_eq!(saved.folders[0].name.as_deref(), Some("Work"));
        assert_eq!(saved.folders[0].color, Some(0x0058_65f2));

        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert_eq!(requests[2].method, "PATCH");
        assert_eq!(
            requests[2].url,
            "https://discord.com/api/v9/users/@me/settings-proto/1"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[2].body.as_ref().unwrap()).unwrap();
        assert_eq!(body["required_data_version"], 9);
    }

    #[tokio::test]
    async fn a_stale_base_is_refused_rather_than_overwriting() {
        let http = Arc::new(FoldersHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, &[entry(5, &[1, 2], "Projects")])),
        });
        let client = client_with(http.clone());
        let stale = GuildFolderLayoutView {
            folders: vec![GuildFolderView {
                id: Some(5),
                guild_ids: vec![1],
                name: Some("Projects".into()),
                color: None,
            }],
            version: 9,
        };
        let error = client
            .save_guild_folders(stale.clone(), stale.folders.clone())
            .await
            .unwrap_err();
        assert!(matches!(error, CoreError::InvalidState { .. }));
        // Only the re-read reached the transport; nothing was written.
        assert_eq!(http.requests.lock().unwrap().len(), 1);
    }
}
