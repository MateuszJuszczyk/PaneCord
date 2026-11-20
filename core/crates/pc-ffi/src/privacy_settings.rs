//! Writing the account's messaging privacy. See docs/privacy-settings.md.
use crate::*;

/// The two messaging-privacy facts the client can change, plus the version a save has to
/// send back.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PrivacySettingsView {
    /// True when message requests from strangers are filtered.
    pub filter_requests: Option<bool>,
    /// The servers whose message requests skip the filter.
    pub unfiltered_guilds: Vec<u64>,
    /// Discord's data version for the entire settings blob, not a privacy version. A save
    /// sends it back so Discord can refuse a write built on a stale read.
    pub version: u64,
}

fn project_privacy(settings: pc_http::privacy_settings::PrivacySettings) -> PrivacySettingsView {
    PrivacySettingsView {
        filter_requests: settings.filter_requests,
        unfiltered_guilds: settings.unfiltered_guilds,
        version: settings.version,
    }
}

fn unproject_privacy(settings: PrivacySettingsView) -> pc_http::privacy_settings::PrivacySettings {
    pc_http::privacy_settings::PrivacySettings {
        filter_requests: settings.filter_requests,
        unfiltered_guilds: settings.unfiltered_guilds,
        version: settings.version,
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// The account's messaging privacy, read from the settings blob rather than from the
    /// gateway, so a change made on another device is visible without a reconnect.
    pub async fn privacy_settings(&self) -> Result<PrivacySettingsView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.privacy_settings()
                .await
                .map(project_privacy)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::InvalidState {
            message: "privacy read did not finish".into(),
        })?
    }

    /// Replace the messaging privacy, keeping every other account setting.
    ///
    /// `base` is what the caller edited. The save re-reads the blob first and refuses when
    /// the privacy moved since, so a stale edit cannot overwrite a change made elsewhere.
    /// The returned settings are what Discord confirmed.
    pub async fn save_privacy_settings(
        &self,
        base: PrivacySettingsView,
        filter_requests: Option<bool>,
        unfiltered_guilds: Vec<u64>,
    ) -> Result<PrivacySettingsView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let next = pc_http::privacy_settings::PrivacySettings {
            filter_requests,
            unfiltered_guilds,
            version: base.version,
        };
        let base = unproject_privacy(base);
        rt().spawn(async move {
            rest.save_privacy_settings(&base, next)
                .await
                .map(project_privacy)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::InvalidState {
            message: "privacy save did not finish".into(),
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

    /// A settings blob with a status field and a privacy subtree, so a save has something
    /// to keep and something to replace.
    fn blob(version: u64, filter: bool, guilds: &[u64]) -> Vec<u8> {
        let mut wire = vec![10, 2, 24, version as u8];
        message(11, &[10, 3, b'o', b'f', b'f'], &mut wire);
        let mut subtree = Vec::new();
        let packed: Vec<u8> = guilds.iter().flat_map(|id| id.to_le_bytes()).collect();
        message(16, &packed, &mut subtree);
        integer_wrapper(17, u64::from(filter), &mut subtree);
        message(8, &subtree, &mut wire);
        wire
    }

    struct PrivacyHttp {
        requests: Mutex<Vec<HttpRequest>>,
        wire: Mutex<Vec<u8>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for PrivacyHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let method = request.method.clone();
            let body = request.body.clone();
            self.requests.lock().unwrap().push(request);
            if method == "PATCH" {
                let body: serde_json::Value =
                    serde_json::from_slice(body.as_ref().unwrap()).unwrap();
                let patch = STANDARD.decode(body["settings"].as_str().unwrap()).unwrap();
                let mut wire = self.wire.lock().unwrap();
                // Keep the version field and swap in the patched privacy subtree.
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
            unreachable!("offline privacy fixture must not connect")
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
    async fn privacy_round_trips_through_the_settings_blob() {
        let http = Arc::new(PrivacyHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, true, &[1, 2])),
        });
        let client = client_with(http.clone());
        let base = client.privacy_settings().await.unwrap();
        assert_eq!(base.version, 9);
        assert_eq!(base.filter_requests, Some(true));
        assert_eq!(base.unfiltered_guilds, vec![1, 2]);

        let saved = client
            .save_privacy_settings(base.clone(), Some(false), vec![1, 2, 3])
            .await
            .unwrap();
        assert_eq!(saved.version, 9);
        assert_eq!(saved.filter_requests, Some(false));
        assert_eq!(saved.unfiltered_guilds, vec![1, 2, 3]);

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
        // The status is untouched by omission.
        let patch = STANDARD.decode(body["settings"].as_str().unwrap()).unwrap();
        assert!(!patch.windows(5).any(|w| w == [10, 3, b'o', b'f', b'f']));
    }

    #[tokio::test]
    async fn a_stale_base_is_refused_rather_than_overwriting() {
        let http = Arc::new(PrivacyHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, true, &[1, 2])),
        });
        let client = client_with(http.clone());
        let stale = PrivacySettingsView {
            filter_requests: Some(false),
            unfiltered_guilds: vec![1, 2],
            version: 9,
        };
        let error = client
            .save_privacy_settings(stale, Some(true), vec![1, 2])
            .await
            .unwrap_err();
        assert!(matches!(error, CoreError::InvalidState { .. }));
        // Only the re-read reached the transport; nothing was written.
        assert_eq!(http.requests.lock().unwrap().len(), 1);
    }
}
