//! The account's voice idle timeout. See docs/voice-settings.md.
use crate::*;

/// The one voice fact the client can change, plus the version a save has to send back.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VoiceSettingsView {
    /// Seconds of inactivity after which Discord disconnects the account from voice, or nil
    /// when the account has never set one.
    pub idle_timeout: Option<u32>,
    /// Discord's data version for the entire settings blob, not a voice version. A save
    /// sends it back so Discord can refuse a write built on a stale read.
    pub version: u64,
}

fn project_voice(settings: pc_http::voice_settings::VoiceSettings) -> VoiceSettingsView {
    VoiceSettingsView {
        idle_timeout: settings.idle_timeout,
        version: settings.version,
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// The account's voice idle timeout, read from the settings blob rather than from the
    /// gateway, so a change made on another device is visible without a reconnect.
    pub async fn voice_settings(&self) -> Result<VoiceSettingsView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.voice_settings()
                .await
                .map(project_voice)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::InvalidState {
            message: "voice settings read did not finish".into(),
        })?
    }

    /// Replace the voice idle timeout, keeping every other account setting.
    ///
    /// `base` is the timeout the caller read. The save re-reads the blob first and refuses
    /// when the timeout moved since, so a stale edit cannot overwrite a change made
    /// elsewhere. The returned settings are what Discord confirmed.
    pub async fn save_voice_idle_timeout(
        &self,
        base: Option<u32>,
        seconds: u32,
    ) -> Result<VoiceSettingsView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.set_voice_idle_timeout(base, seconds)
                .await
                .map(project_voice)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::InvalidState {
            message: "voice settings save did not finish".into(),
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

    /// A settings blob with a status field and a voice subtree carrying another switch, so
    /// a save has something to keep and something to replace.
    fn blob(version: u64, timeout: Option<u32>) -> Vec<u8> {
        let mut wire = vec![10, 2, 24, version as u8];
        message(11, &[10, 3, b'o', b'f', b'f'], &mut wire);
        let mut subtree = Vec::new();
        integer_wrapper(2, 1, &mut subtree);
        if let Some(seconds) = timeout {
            integer_wrapper(6, u64::from(seconds), &mut subtree);
        }
        message(5, &subtree, &mut wire);
        wire
    }

    struct VoiceHttp {
        requests: Mutex<Vec<HttpRequest>>,
        wire: Mutex<Vec<u8>>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for VoiceHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let method = request.method.clone();
            let body = request.body.clone();
            self.requests.lock().unwrap().push(request);
            if method == "PATCH" {
                let body: serde_json::Value =
                    serde_json::from_slice(body.as_ref().unwrap()).unwrap();
                let patch = STANDARD.decode(body["settings"].as_str().unwrap()).unwrap();
                let mut wire = self.wire.lock().unwrap();
                // Keep the version and status fields, swap in the patched voice subtree.
                wire.truncate(11);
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
            unreachable!("offline voice fixture must not connect")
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
    async fn the_idle_timeout_round_trips_through_the_settings_blob() {
        let http = Arc::new(VoiceHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, Some(300))),
        });
        let client = client_with(http.clone());
        let base = client.voice_settings().await.unwrap();
        assert_eq!(base.version, 9);
        assert_eq!(base.idle_timeout, Some(300));

        let saved = client
            .save_voice_idle_timeout(base.idle_timeout, 900)
            .await
            .unwrap();
        assert_eq!(saved.version, 9);
        assert_eq!(saved.idle_timeout, Some(900));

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
        let http = Arc::new(VoiceHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, Some(300))),
        });
        let client = client_with(http.clone());
        let error = client.save_voice_idle_timeout(None, 900).await.unwrap_err();
        assert!(matches!(error, CoreError::InvalidState { .. }));
        // Only the re-read reached the transport; nothing was written.
        assert_eq!(http.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn a_timeout_outside_the_range_is_refused() {
        let http = Arc::new(VoiceHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, None)),
        });
        let client = client_with(http.clone());
        let error = client.save_voice_idle_timeout(None, 30).await.unwrap_err();
        assert!(matches!(error, CoreError::InvalidState { .. }));
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
