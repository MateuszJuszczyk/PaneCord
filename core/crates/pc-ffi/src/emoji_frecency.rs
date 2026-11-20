//! The account's frequently used emoji. See docs/emoji-frecency.md.
use crate::*;

/// The account's two emoji rankings, most used first, plus the version a save has to send
/// back.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct EmojiFrecencyView {
    /// Keys used in messages.
    pub messages: Vec<String>,
    /// Keys used as reactions.
    pub reactions: Vec<String>,
    /// Discord's data version for the entire settings blob, not a ranking version.
    pub version: u64,
}

fn project_frecency(frecency: pc_http::emoji_frecency::EmojiFrecency) -> EmojiFrecencyView {
    EmojiFrecencyView {
        messages: frecency.messages,
        reactions: frecency.reactions,
        version: frecency.version,
    }
}

/// Milliseconds since the Unix epoch, or zero when the clock is before it. A zero timestamp
/// only makes the new use look old, which is the safe direction.
fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |since| since.as_millis() as u64)
}

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// The account's frequently used emoji, read from the settings blob rather than from the
    /// gateway, so a ranking built on another device is visible without a reconnect.
    pub async fn emoji_frecency(&self) -> Result<EmojiFrecencyView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        rt().spawn(async move {
            rest.emoji_frecency()
                .await
                .map(project_frecency)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::InvalidState {
            message: "emoji frecency read did not finish".into(),
        })?
    }

    /// Record one use of `key`, as a message emoji or as a reaction, and return the rankings
    /// Discord confirmed. The save re-reads the blob first and rewrites only this entry, so a
    /// concurrent change elsewhere is kept.
    pub async fn record_emoji_use(
        &self,
        key: String,
        reaction: bool,
    ) -> Result<EmojiFrecencyView, CoreError> {
        let rest = self.rest_client()?;
        let changes = self.hub.clone();
        let kind = if reaction {
            pc_http::emoji_frecency::EmojiUse::Reaction
        } else {
            pc_http::emoji_frecency::EmojiUse::Message
        };
        let now = now_ms();
        rt().spawn(async move {
            rest.record_emoji_use(&key, kind, now)
                .await
                .map(project_frecency)
                .map_err(|error| rest_error(error, &changes))
        })
        .await
        .map_err(|_| CoreError::InvalidState {
            message: "emoji frecency save did not finish".into(),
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

    fn entry(key: &str, total: u32, score: i32) -> Vec<u8> {
        let mut item = Vec::new();
        varint(1 << 3, &mut item);
        varint(u64::from(total), &mut item);
        varint(4 << 3, &mut item);
        varint(i64::from(score) as u64, &mut item);
        let mut wire = Vec::new();
        message(1, key.as_bytes(), &mut wire);
        message(2, &item, &mut wire);
        wire
    }

    /// A blob with a version, a GIF-favourites field this client does not model, and both
    /// rankings, so a save has something to keep and something to replace.
    fn blob(
        version: u64,
        messages: &[(&str, u32, i32)],
        reactions: &[(&str, u32, i32)],
    ) -> Vec<u8> {
        let mut wire = vec![10, 2, 24, version as u8];
        message(3, &[10, 3, b'g', b'i', b'f'], &mut wire);
        let mut subtree = Vec::new();
        for (key, total, score) in messages {
            message(1, &entry(key, *total, *score), &mut subtree);
        }
        message(6, &subtree, &mut wire);
        let mut subtree = Vec::new();
        for (key, total, score) in reactions {
            message(1, &entry(key, *total, *score), &mut subtree);
        }
        message(13, &subtree, &mut wire);
        wire
    }

    struct FrecencyHttp {
        requests: Mutex<Vec<HttpRequest>>,
        wire: Mutex<Vec<u8>>,
    }

    /// The top-level field numbers a wire carries, so a patch can replace one subtree and
    /// keep the rest — which is what Discord does with a `settings-proto` write.
    fn field_numbers(wire: &[u8]) -> Vec<u64> {
        let mut numbers = Vec::new();
        let mut at = 0usize;
        while at < wire.len() {
            let mut cursor = &wire[at..];
            let tag = read_varint(&mut cursor).unwrap();
            let number = tag >> 3;
            let start = at;
            at = wire.len() - cursor.len();
            match tag & 7 {
                0 => {
                    let mut cursor = &wire[at..];
                    read_varint(&mut cursor).unwrap();
                    at = wire.len() - cursor.len();
                }
                2 => {
                    let mut cursor = &wire[at..];
                    let length = read_varint(&mut cursor).unwrap() as usize;
                    at = wire.len() - cursor.len() + length;
                }
                _ => break,
            }
            numbers.push((number, start, at));
        }
        numbers.into_iter().map(|(number, ..)| number).collect()
    }

    fn read_varint(input: &mut &[u8]) -> Option<u64> {
        let mut value = 0u64;
        for shift in (0..70).step_by(7) {
            let byte = *input.first()?;
            *input = &input[1..];
            value |= u64::from(byte & 0x7f) << shift;
            if byte & 0x80 == 0 {
                return Some(value);
            }
        }
        None
    }

    /// Keep every top-level field the patch does not name, then append the patch.
    fn merge(wire: &[u8], patch: &[u8]) -> Vec<u8> {
        let replaced = field_numbers(patch);
        let mut merged = Vec::new();
        let mut at = 0usize;
        while at < wire.len() {
            let start = at;
            let mut cursor = &wire[at..];
            let tag = read_varint(&mut cursor).unwrap();
            at = wire.len() - cursor.len();
            match tag & 7 {
                0 => {
                    let mut cursor = &wire[at..];
                    read_varint(&mut cursor).unwrap();
                    at = wire.len() - cursor.len();
                }
                2 => {
                    let mut cursor = &wire[at..];
                    let length = read_varint(&mut cursor).unwrap() as usize;
                    at = wire.len() - cursor.len() + length;
                }
                _ => break,
            }
            if !replaced.contains(&(tag >> 3)) {
                merged.extend_from_slice(&wire[start..at]);
            }
        }
        merged.extend_from_slice(patch);
        merged
    }

    #[async_trait::async_trait]
    impl HttpTransport for FrecencyHttp {
        async fn send(&self, request: HttpRequest) -> Result<HttpResponse, TransportError> {
            let method = request.method.clone();
            let body = request.body.clone();
            self.requests.lock().unwrap().push(request);
            if method == "PATCH" {
                let body: serde_json::Value =
                    serde_json::from_slice(body.as_ref().unwrap()).unwrap();
                let patch = STANDARD.decode(body["settings"].as_str().unwrap()).unwrap();
                let mut wire = self.wire.lock().unwrap();
                *wire = merge(&wire, &patch);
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
            unreachable!("offline frecency fixture must not connect")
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
    async fn the_rankings_round_trip_through_the_settings_blob() {
        let http = Arc::new(FrecencyHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, &[("joy", 3, 10)], &[("tada", 1, 5)])),
        });
        let client = client_with(http.clone());
        let base = client.emoji_frecency().await.unwrap();
        assert_eq!(base.version, 9);
        assert_eq!(base.messages, ["joy"]);
        assert_eq!(base.reactions, ["tada"]);

        let saved = client.record_emoji_use("wave".into(), false).await.unwrap();
        assert_eq!(saved.version, 9);
        assert_eq!(saved.messages, ["wave", "joy"]);
        assert_eq!(saved.reactions, ["tada"]);

        let requests = http.requests.lock().unwrap();
        assert_eq!(requests.len(), 3);
        assert_eq!(requests[2].method, "PATCH");
        assert_eq!(
            requests[2].url,
            "https://discord.com/api/v9/users/@me/settings-proto/2"
        );
        let body: serde_json::Value =
            serde_json::from_slice(requests[2].body.as_ref().unwrap()).unwrap();
        assert_eq!(body["required_data_version"], 9);
        // The GIF field is untouched by omission.
        let patch = STANDARD.decode(body["settings"].as_str().unwrap()).unwrap();
        assert!(!patch.windows(5).any(|w| w == [10, 3, b'g', b'i', b'f']));
    }

    #[tokio::test]
    async fn a_reaction_use_lands_in_the_reaction_ranking() {
        let http = Arc::new(FrecencyHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, &[("joy", 3, 10)], &[])),
        });
        let client = client_with(http.clone());
        let saved = client.record_emoji_use("tada".into(), true).await.unwrap();
        assert_eq!(saved.reactions, ["tada"]);
        assert_eq!(saved.messages, ["joy"]);
    }

    #[tokio::test]
    async fn an_unusable_key_is_refused() {
        let http = Arc::new(FrecencyHttp {
            requests: Mutex::new(vec![]),
            wire: Mutex::new(blob(9, &[], &[])),
        });
        let client = client_with(http.clone());
        let error = client
            .record_emoji_use(String::new(), false)
            .await
            .unwrap_err();
        assert!(matches!(error, CoreError::InvalidState { .. }));
        assert!(http.requests.lock().unwrap().is_empty());
    }
}
